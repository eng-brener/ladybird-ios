/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "InProcess.h"

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <malloc/malloc.h>
#include <os/lock.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/ucontext.h>
#include <unistd.h>

// NB: The functions below are defined in the library of every helper, so what is linked into it calls these rather than
//     those of the system. The headers of the system declare them with attributes of their own, which these match.
//
// When a process ends, the system takes back all that it had. LADYBIRD_REUSE_HELPER, which is for the helper that every
// tab has one of, does the same for a helper here: threads, memory and globals. This works on what the code of the helper
// asks the system for directly, which is why such functions are replaced below. The library then runs the next instance.

#define SYSTEM_FUNCTION(name) ((__typeof__(&name))system_function(&s_keep.system_##name, #name))

extern int main(int argc, char** argv);
extern struct mach_header_64 const __dso_handle;

struct Range {
    uintptr_t start;
    uintptr_t end;
};

struct Thread {
    pthread_t thread;
    atomic_bool is_stopped;
};

enum Phase {
    Phase_Running,
    Phase_Stopping,
    Phase_Quitting,
};

struct ThreadLocalDestructor {
    void (*function)(void*);
    void* object;
    struct ThreadLocalDestructor* next;
};

enum { MaximumThreads = 512,
    MaximumRanges = 8192,
    MaximumKeys = 256,
    MaximumDescriptors = 16384,
    MaximumExitCallbacks = 32 };

// What outlives an instance, unlike the other globals. See restore_globals().
static struct {
    struct LadybirdHelperHost host;
    atomic_bool has_exited;
    atomic_int phase;
    atomic_int quitting_threads;
    atomic_int exit_callback_count;
    _Atomic(void (*)(void)) exit_callbacks[MaximumExitCallbacks];

    // Guards the lists below.
    os_unfair_lock lock;
    struct Thread threads[MaximumThreads];
    size_t thread_count;
    struct Range ranges[MaximumRanges];
    size_t range_count;
    pthread_key_t keys[MaximumKeys];
    size_t key_count;
    atomic_bool descriptors[MaximumDescriptors];
    bool lost_track;

    malloc_zone_t* zone;
    void* initial_data;
    bool needs_initializers;

    // The code that a thread can be stopped in.
    struct Range own_code;
    struct Range system_code[8];

    _Atomic(void*) system_pthread_create;
    _Atomic(void*) system_pthread_key_create;
    _Atomic(void*) system_pthread_key_delete;
    _Atomic(void*) system_mmap;
    _Atomic(void*) system_munmap;
    _Atomic(void*) system_mach_vm_map;
    _Atomic(void*) system_mach_vm_deallocate;
    _Atomic(void*) system_sigaction;
    _Atomic(void*) system_free;
    _Atomic(void*) system_open;
    _Atomic(void*) system_openat;
    _Atomic(void*) system_pipe;
    _Atomic(void*) system_shm_open;
    _Atomic(void*) system_fcntl;
    _Atomic(void*) system_fileport_makefd;
    _Atomic(void*) system_close;
} s_keep __attribute__((section("__DATA,__lb_keep"))) = { .lock = OS_UNFAIR_LOCK_INIT };

static void* system_function(_Atomic(void*)* cache, char const* name)
{
    void* function = atomic_load_explicit(cache, memory_order_relaxed);
    if (!function) {
        function = dlsym(RTLD_NEXT, name);
        atomic_store_explicit(cache, function, memory_order_relaxed);
    }
    return function;
}

// LibIPC calls this, so that others hear of the exit as their connections to the helper end.
void ladybird_call_as_helper_ends(void (*callback)(void));
void ladybird_call_as_helper_ends(void (*callback)(void))
{
    int index = atomic_fetch_add(&s_keep.exit_callback_count, 1);
    if (index < MaximumExitCallbacks)
        atomic_store(&s_keep.exit_callbacks[index], callback);
}

// Ends what stands for the process: the app hears of the exit, and the calling thread stops for good. The other threads
// of the helper wait for work that never comes, until ladybird_reclaim_helper() ends them all.
__attribute__((noreturn)) static void exit_helper(int wait_status)
{
    if (!atomic_exchange(&s_keep.has_exited, true)) {
        for (int i = 0; i < MaximumExitCallbacks; ++i) {
            void (*callback)(void) = atomic_load(&s_keep.exit_callbacks[i]);
            if (callback)
                callback();
        }
        s_keep.host.did_exit(s_keep.host.pid, wait_status);
    }
    for (;;)
        sleep(1000000);
}

void _exit(int status) { exit_helper((status & 0xff) << 8); }
void _Exit(int status) { exit_helper((status & 0xff) << 8); }
void exit(int status) { exit_helper((status & 0xff) << 8); }

pid_t getpid(void) { return s_keep.host.pid; }

int pthread_main_np(void) { return 0; }

// LibGC calls this, see BlockAllocator.cpp.
void* ladybird_take_low_addresses(size_t* size);
void* ladybird_take_low_addresses(size_t* size) { return s_keep.host.take_low_addresses(s_keep.host.pid, size); }

// Signal handlers belong to the whole process, which is the app.
int sigaction(int signal_number, struct sigaction const* restrict action, struct sigaction* restrict old_action)
{
    (void)signal_number;
    (void)action;
    if (old_action)
        *old_action = (struct sigaction) { 0 };
    return 0;
}

void (*signal(int signal_number, void (*handler)(int)))(int)
{
    (void)signal_number;
    (void)handler;
    return SIG_DFL;
}

#ifdef LADYBIRD_REUSE_HELPER

// MARK: - Threads

// Destructors of thread-local variables. dyld would run them on any exit of the thread, even one that comes after the
// memory of the helper is gone.
static _Thread_local struct ThreadLocalDestructor* t_destructors;

void _tlv_atexit(void (*function)(void*), void* object);
void _tlv_atexit(void (*function)(void*), void* object)
{
    struct ThreadLocalDestructor* destructor = malloc(sizeof(*destructor));
    *destructor = (struct ThreadLocalDestructor) { function, object, t_destructors };
    t_destructors = destructor;
}

// Global destructors never run, since the helper never exits normally.
int __cxa_atexit(void (*function)(void*), void* object, void* library);
int __cxa_atexit(void (*function)(void*), void* object, void* library)
{
    (void)function;
    (void)object;
    (void)library;
    return 0;
}

int atexit(void (*function)(void))
{
    (void)function;
    return 0;
}

struct ThreadStart {
    void* (*function)(void*);
    void* argument;
};

static void add_thread(pthread_t thread)
{
    if (s_keep.thread_count == MaximumThreads) {
        s_keep.lost_track = true;
        return;
    }
    struct Thread* entry = &s_keep.threads[s_keep.thread_count++];
    entry->thread = thread;
    atomic_store(&entry->is_stopped, false);
}

static void thread_did_end(void* unused)
{
    (void)unused;
    while (t_destructors) {
        struct ThreadLocalDestructor* destructor = t_destructors;
        t_destructors = destructor->next;
        destructor->function(destructor->object);
        free(destructor);
    }
    os_unfair_lock_lock(&s_keep.lock);
    for (size_t i = 0; i < s_keep.thread_count; ++i) {
        if (!pthread_equal(s_keep.threads[i].thread, pthread_self()))
            continue;
        struct Thread* last = &s_keep.threads[--s_keep.thread_count];
        s_keep.threads[i].thread = last->thread;
        atomic_store(&s_keep.threads[i].is_stopped, atomic_load(&last->is_stopped));
        break;
    }
    os_unfair_lock_unlock(&s_keep.lock);
}

static void* run_thread(void* context)
{
    struct ThreadStart start = *(struct ThreadStart*)context;
    free(context);
    // The thread that made this one lists it before it gives up the lock.
    os_unfair_lock_lock(&s_keep.lock);
    os_unfair_lock_unlock(&s_keep.lock);

    void* result = NULL;
    pthread_cleanup_push(thread_did_end, NULL);
    result = start.function(start.argument);
    pthread_cleanup_pop(1);
    return result;
}

int pthread_create(pthread_t* restrict thread, pthread_attr_t const* restrict attributes, void* (*function)(void*), void* restrict argument)
{
    struct ThreadStart* start = malloc(sizeof(*start));
    *start = (struct ThreadStart) { function, argument };
    pthread_t created;
    os_unfair_lock_lock(&s_keep.lock);
    int error = SYSTEM_FUNCTION(pthread_create)(&created, attributes, run_thread, start);
    if (error == 0) {
        add_thread(created);
        *thread = created;
    }
    os_unfair_lock_unlock(&s_keep.lock);
    if (error != 0)
        free(start);
    return error;
}

int pthread_key_create(pthread_key_t* key, void (*destructor)(void*))
{
    int error = SYSTEM_FUNCTION(pthread_key_create)(key, destructor);
    if (error != 0)
        return error;
    os_unfair_lock_lock(&s_keep.lock);
    if (s_keep.key_count == MaximumKeys)
        s_keep.lost_track = true;
    else
        s_keep.keys[s_keep.key_count++] = *key;
    os_unfair_lock_unlock(&s_keep.lock);
    return 0;
}

int pthread_key_delete(pthread_key_t key)
{
    os_unfair_lock_lock(&s_keep.lock);
    for (size_t i = 0; i < s_keep.key_count; ++i) {
        if (s_keep.keys[i] == key) {
            s_keep.keys[i] = s_keep.keys[--s_keep.key_count];
            break;
        }
    }
    os_unfair_lock_unlock(&s_keep.lock);
    return SYSTEM_FUNCTION(pthread_key_delete)(key);
}

// MARK: - Mappings

static void add_range(uintptr_t start, size_t size)
{
    os_unfair_lock_lock(&s_keep.lock);
    if (s_keep.range_count == MaximumRanges)
        s_keep.lost_track = true;
    else
        s_keep.ranges[s_keep.range_count++] = (struct Range) { start, start + size };
    os_unfair_lock_unlock(&s_keep.lock);
}

// NB: This comes before the memory is given back, as another thread of the app can get it right after.
static void remove_range(uintptr_t start, size_t size)
{
    uintptr_t end = start + round_page(size);
    os_unfair_lock_lock(&s_keep.lock);
    for (size_t i = 0; i < s_keep.range_count;) {
        struct Range* range = &s_keep.ranges[i];
        if (range->end <= start || range->start >= end) {
            ++i;
            continue;
        }
        if (range->end > end) {
            struct Range rest = { end, range->end };
            if (range->start < start) {
                if (s_keep.range_count == MaximumRanges)
                    s_keep.lost_track = true;
                else
                    s_keep.ranges[s_keep.range_count++] = rest;
                range->end = start;
            } else {
                *range = rest;
            }
            ++i;
        } else if (range->start < start) {
            range->end = start;
            ++i;
        } else {
            *range = s_keep.ranges[--s_keep.range_count];
        }
    }
    os_unfair_lock_unlock(&s_keep.lock);
}

void* mmap(void* address, size_t size, int protection, int flags, int fd, off_t offset)
{
    // NB: Cells of the garbage collector have to be in the first 32 GiB of the address space, so what is large and can be
    //     elsewhere is, on the devices that have more than that.
    void* result = MAP_FAILED;
    if (!address && size >= 1024 * 1024 && !(flags & MAP_FIXED)) {
        int saved_errno = errno;
        result = SYSTEM_FUNCTION(mmap)((void*)(64ull << 30), size, protection, flags, fd, offset);
        errno = saved_errno;
    }
    if (result == MAP_FAILED)
        result = SYSTEM_FUNCTION(mmap)(address, size, protection, flags, fd, offset);
    // NB: A mapping at a fixed address replaces a part of one that is listed.
    if (result != MAP_FAILED && !(flags & MAP_FIXED))
        add_range((uintptr_t)result, round_page(size));
    return result;
}

int munmap(void* address, size_t size)
{
    remove_range((uintptr_t)address, size);
    return SYSTEM_FUNCTION(munmap)(address, size);
}

kern_return_t mach_vm_map(vm_map_t task, mach_vm_address_t* address, mach_vm_size_t size, mach_vm_offset_t mask, int flags, mem_entry_name_port_t object, memory_object_offset_t offset, boolean_t copy, vm_prot_t protection, vm_prot_t maximum_protection, vm_inherit_t inheritance)
{
    kern_return_t result = SYSTEM_FUNCTION(mach_vm_map)(task, address, size, mask, flags, object, offset, copy, protection, maximum_protection, inheritance);
    if (result == KERN_SUCCESS && (flags & VM_FLAGS_ANYWHERE))
        add_range((uintptr_t)*address, round_page(size));
    return result;
}

kern_return_t mach_vm_deallocate(vm_map_t task, mach_vm_address_t address, mach_vm_size_t size)
{
    remove_range((uintptr_t)address, size);
    return SYSTEM_FUNCTION(mach_vm_deallocate)(task, address, size);
}

// MARK: - File descriptors

static int add_descriptor(int fd)
{
    if (fd >= 0 && fd < MaximumDescriptors)
        atomic_store(&s_keep.descriptors[fd], true);
    return fd;
}

int open(char const* path, int flags, ...)
{
    va_list arguments;
    va_start(arguments, flags);
    int mode = (flags & O_CREAT) ? va_arg(arguments, int) : 0;
    va_end(arguments);
    return add_descriptor(SYSTEM_FUNCTION(open)(path, flags, mode));
}

int openat(int directory, char const* path, int flags, ...)
{
    va_list arguments;
    va_start(arguments, flags);
    int mode = (flags & O_CREAT) ? va_arg(arguments, int) : 0;
    va_end(arguments);
    return add_descriptor(SYSTEM_FUNCTION(openat)(directory, path, flags, mode));
}

int shm_open(char const* name, int flags, ...)
{
    va_list arguments;
    va_start(arguments, flags);
    int mode = (flags & O_CREAT) ? va_arg(arguments, int) : 0;
    va_end(arguments);
    return add_descriptor(SYSTEM_FUNCTION(shm_open)(name, flags, mode));
}

int fcntl(int fd, int command, ...)
{
    // NB: Whatever the type of the argument is, it takes one slot of eight bytes.
    va_list arguments;
    va_start(arguments, command);
    void* argument = va_arg(arguments, void*);
    va_end(arguments);
    int result = SYSTEM_FUNCTION(fcntl)(fd, command, argument);
    if (command == F_DUPFD || command == F_DUPFD_CLOEXEC)
        add_descriptor(result);
    return result;
}

int pipe(int fds[2])
{
    int result = SYSTEM_FUNCTION(pipe)(fds);
    if (result == 0) {
        add_descriptor(fds[0]);
        add_descriptor(fds[1]);
    }
    return result;
}

int fileport_makefd(mach_port_t port);
int fileport_makefd(mach_port_t port)
{
    return add_descriptor(SYSTEM_FUNCTION(fileport_makefd)(port));
}

int close(int fd)
{
    // NB: This comes before the number is given back, as another thread of the app can get it right after.
    if (fd >= 0 && fd < MaximumDescriptors)
        atomic_store(&s_keep.descriptors[fd], false);
    return SYSTEM_FUNCTION(close)(fd);
}

// MARK: - Heap

static malloc_zone_t* zone(void)
{
    malloc_zone_t* zone = __atomic_load_n(&s_keep.zone, __ATOMIC_ACQUIRE);
    if (__builtin_expect(zone != NULL, 1))
        return zone;
    malloc_zone_t* created = malloc_create_zone(0, 0);
    malloc_set_zone_name(created, "Ladybird helper");
    malloc_zone_t* expected = NULL;
    if (__atomic_compare_exchange_n(&s_keep.zone, &expected, created, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
        return created;
    malloc_destroy_zone(created);
    return expected;
}

void* malloc(size_t size) { return malloc_zone_malloc(zone(), size); }
void* calloc(size_t count, size_t size) { return malloc_zone_calloc(zone(), count, size); }
void* valloc(size_t size) { return malloc_zone_valloc(zone(), size); }

void free(void* pointer)
{
    if (!pointer)
        return;
    // What functions of the system return is in other zones.
    malloc_zone_t* own = zone();
    if (own->size(own, pointer) != 0)
        malloc_zone_free(own, pointer);
    else
        SYSTEM_FUNCTION(free)(pointer);
}

void* realloc(void* pointer, size_t size)
{
    malloc_zone_t* own = zone();
    if (!pointer)
        return malloc_zone_malloc(own, size);
    if (own->size(own, pointer) != 0)
        return malloc_zone_realloc(own, pointer, size);
    void* moved = malloc_zone_malloc(own, size);
    if (!moved)
        return NULL;
    size_t old_size = malloc_size(pointer);
    memcpy(moved, pointer, old_size < size ? old_size : size);
    SYSTEM_FUNCTION(free)(pointer);
    return moved;
}

int posix_memalign(void** pointer, size_t alignment, size_t size)
{
    if (alignment < sizeof(void*) || (alignment & (alignment - 1)) != 0)
        return EINVAL;
    *pointer = malloc_zone_memalign(zone(), alignment, size);
    return *pointer ? 0 : ENOMEM;
}

void* aligned_alloc(size_t alignment, size_t size)
{
    return malloc_zone_memalign(zone(), alignment < sizeof(void*) ? sizeof(void*) : alignment, size);
}

char* strdup(char const* string)
{
    size_t size = strlen(string) + 1;
    return memcpy(malloc(size), string, size);
}

// The operators of C++, by the names that the compiler gives them.
static void* allocate_or_abort(size_t size, size_t alignment)
{
    void* pointer = alignment ? aligned_alloc(alignment, size) : malloc(size ? size : 1);
    if (!pointer)
        abort();
    return pointer;
}
void* operator_new(size_t) __asm__("__Znwm");
void* operator_new_array(size_t) __asm__("__Znam");
void* operator_new_aligned(size_t, size_t) __asm__("__ZnwmSt11align_val_t");
void* operator_new_array_aligned(size_t, size_t) __asm__("__ZnamSt11align_val_t");
void* operator_new_nothrow(size_t, void const*) __asm__("__ZnwmRKSt9nothrow_t");
void* operator_new_array_nothrow(size_t, void const*) __asm__("__ZnamRKSt9nothrow_t");
void operator_delete(void*) __asm__("__ZdlPv");
void operator_delete_array(void*) __asm__("__ZdaPv");
void operator_delete_sized(void*, size_t) __asm__("__ZdlPvm");
void operator_delete_array_sized(void*, size_t) __asm__("__ZdaPvm");
void operator_delete_aligned(void*, size_t) __asm__("__ZdlPvSt11align_val_t");
void operator_delete_array_aligned(void*, size_t) __asm__("__ZdaPvSt11align_val_t");
void operator_delete_sized_aligned(void*, size_t, size_t) __asm__("__ZdlPvmSt11align_val_t");
void operator_delete_array_sized_aligned(void*, size_t, size_t) __asm__("__ZdaPvmSt11align_val_t");
void* operator_new(size_t size) { return allocate_or_abort(size, 0); }
void* operator_new_array(size_t size) { return allocate_or_abort(size, 0); }
void* operator_new_aligned(size_t size, size_t alignment) { return allocate_or_abort(size, alignment); }
void* operator_new_array_aligned(size_t size, size_t alignment) { return allocate_or_abort(size, alignment); }
void* operator_new_nothrow(size_t size, void const* tag) { return (void)tag, malloc(size); }
void* operator_new_array_nothrow(size_t size, void const* tag) { return (void)tag, malloc(size); }
void operator_delete(void* pointer) { free(pointer); }
void operator_delete_array(void* pointer) { free(pointer); }
void operator_delete_sized(void* pointer, size_t size) { (void)size, free(pointer); }
void operator_delete_array_sized(void* pointer, size_t size) { (void)size, free(pointer); }
void operator_delete_aligned(void* pointer, size_t alignment) { (void)alignment, free(pointer); }
void operator_delete_array_aligned(void* pointer, size_t alignment) { (void)alignment, free(pointer); }
void operator_delete_sized_aligned(void* pointer, size_t size, size_t alignment) { (void)size, (void)alignment, free(pointer); }
void operator_delete_array_sized_aligned(void* pointer, size_t size, size_t alignment) { (void)size, (void)alignment, free(pointer); }

// MARK: - Globals

typedef void (*SectionCallback)(struct section_64 const*, uint8_t* address, void* context);

static intptr_t library_slide(void)
{
    struct load_command const* command = (struct load_command const*)(&__dso_handle + 1);
    for (uint32_t i = 0; i < __dso_handle.ncmds; ++i) {
        struct segment_command_64 const* segment = (struct segment_command_64 const*)command;
        if (command->cmd == LC_SEGMENT_64 && strcmp(segment->segname, SEG_TEXT) == 0)
            return (intptr_t)&__dso_handle - (intptr_t)segment->vmaddr;
        command = (struct load_command const*)((uint8_t const*)command + command->cmdsize);
    }
    abort();
}

static void for_each_section(SectionCallback callback, void* context)
{
    intptr_t slide = library_slide();
    struct load_command const* command = (struct load_command const*)(&__dso_handle + 1);
    for (uint32_t i = 0; i < __dso_handle.ncmds; ++i) {
        if (command->cmd == LC_SEGMENT_64) {
            struct segment_command_64 const* segment = (struct segment_command_64 const*)command;
            struct section_64 const* sections = (struct section_64 const*)(segment + 1);
            for (uint32_t j = 0; j < segment->nsects; ++j)
                callback(&sections[j], (uint8_t*)(sections[j].addr + (uint64_t)slide), context);
        }
        command = (struct load_command const*)((uint8_t const*)command + command->cmdsize);
    }
}

// NB: The rest of what is writable belongs to dyld and the Objective-C runtime, which know the library as loaded still.
static bool is_initialized_data(struct section_64 const* section)
{
    return strncmp(section->segname, SEG_DATA, 16) == 0 && strncmp(section->sectname, SECT_DATA, 16) == 0;
}

static bool is_zeroed_data(struct section_64 const* section)
{
    return strncmp(section->segname, SEG_DATA, 16) == 0 && (section->flags & SECTION_TYPE) == S_ZEROFILL;
}

static void save_section(struct section_64 const* section, uint8_t* address, void* context)
{
    (void)context;
    if (!is_initialized_data(section))
        return;
    s_keep.initial_data = SYSTEM_FUNCTION(mmap)(NULL, section->size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (s_keep.initial_data == MAP_FAILED)
        abort();
    memcpy(s_keep.initial_data, address, section->size);
}

static void restore_section(struct section_64 const* section, uint8_t* address, void* context)
{
    (void)context;
    if (is_initialized_data(section)) {
        memcpy(address, s_keep.initial_data, section->size);
    } else if (is_zeroed_data(section)) {
        // Whole pages are replaced by new ones, which take no memory until something writes to them.
        uintptr_t start = (uintptr_t)address;
        uintptr_t end = start + section->size;
        uintptr_t first_page = round_page(start);
        uintptr_t last_page = trunc_page(end);
        if (first_page >= last_page) {
            memset(address, 0, section->size);
            return;
        }
        memset(address, 0, first_page - start);
        if (SYSTEM_FUNCTION(mmap)((void*)first_page, last_page - first_page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0) == MAP_FAILED)
            memset((void*)first_page, 0, last_page - first_page);
        memset((void*)last_page, 0, end - last_page);
    }
}

// Runs before every other initializer of the library, as this file is the first that is linked into it.
__attribute__((constructor)) static void save_globals(void)
{
    if (!s_keep.initial_data)
        for_each_section(save_section, NULL);
}

static void run_initializers(struct section_64 const* section, uint8_t* address, void* context)
{
    (void)context;
    if ((section->flags & SECTION_TYPE) == S_INIT_FUNC_OFFSETS) {
        uint32_t const* offsets = (uint32_t const*)(void*)address;
        for (size_t i = 0; i < section->size / sizeof(uint32_t); ++i)
            ((void (*)(int, char**))((uint8_t const*)&__dso_handle + offsets[i]))(0, NULL);
    } else if ((section->flags & SECTION_TYPE) == S_MOD_INIT_FUNC_POINTERS) {
        void (*const* functions)(int, char**) = (void (*const*)(int, char**))(void*)address;
        for (size_t i = 0; i < section->size / sizeof(void*); ++i)
            functions[i](0, NULL);
    }
}

// MARK: - Taking everything back

static struct Range code_around(void* function)
{
    Dl_info info;
    if (!function || !dladdr(function, &info))
        return (struct Range) { 0, 0 };
    struct mach_header_64 const* header = info.dli_fbase;
    struct load_command const* command = (struct load_command const*)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; ++i) {
        struct segment_command_64 const* segment = (struct segment_command_64 const*)command;
        if (command->cmd == LC_SEGMENT_64 && strcmp(segment->segname, SEG_TEXT) == 0)
            return (struct Range) { (uintptr_t)header, (uintptr_t)header + segment->vmsize };
        command = (struct load_command const*)((uint8_t const*)command + command->cmdsize);
    }
    return (struct Range) { 0, 0 };
}

static bool contains(struct Range range, uintptr_t address)
{
    return address >= range.start && address < range.end;
}

// Whether the interrupted thread is in code of the helper, or in functions called from there that only wait. Elsewhere it
// can hold a lock that the whole app needs, such as one of malloc().
static bool can_stop_at(ucontext_t const* context)
{
    uintptr_t pc = (uintptr_t)arm_thread_state64_get_pc(context->uc_mcontext->__ss);
    uintptr_t frame = (uintptr_t)arm_thread_state64_get_fp(context->uc_mcontext->__ss);
    if (contains(s_keep.own_code, pc))
        return true;
    // NB: What waits is a leaf function, whose caller is only in the link register.
    uintptr_t next = (uintptr_t)arm_thread_state64_get_lr(context->uc_mcontext->__ss);
    for (int depth = 0; depth < 32; ++depth) {
        bool is_waiting_code = false;
        for (size_t i = 0; i < sizeof(s_keep.system_code) / sizeof(s_keep.system_code[0]); ++i)
            is_waiting_code |= contains(s_keep.system_code[i], pc);
        if (!is_waiting_code)
            return false;
        pc = next;
        if (contains(s_keep.own_code, pc))
            return true;
        if (!frame || (frame & 15) != 0)
            return false;
        next = ((uintptr_t const*)frame)[1];
        frame = ((uintptr_t const*)frame)[0];
    }
    return false;
}

static void on_stop_signal(int signal_number, siginfo_t* info, void* context)
{
    (void)signal_number;
    (void)info;
    int saved_errno = errno;
    if (atomic_load(&s_keep.phase) != Phase_Stopping || !can_stop_at(context))
        return;
    // NB: The list does not change meanwhile, as ladybird_reclaim_helper() holds its lock.
    struct Thread* self = NULL;
    for (size_t i = 0; i < s_keep.thread_count; ++i) {
        if (pthread_equal(s_keep.threads[i].thread, pthread_self()))
            self = &s_keep.threads[i];
    }
    if (!self)
        return;
    atomic_store(&self->is_stopped, true);
    while (atomic_load(&s_keep.phase) == Phase_Stopping)
        usleep(1000);
    if (atomic_load(&s_keep.phase) == Phase_Running) {
        errno = saved_errno;
        return;
    }
    // NB: This leaves out thread_did_end(), which is for threads that end by themselves.
    pthread_self()->__cleanup_stack = NULL;
    pthread_detach(pthread_self());
    atomic_fetch_sub(&s_keep.quitting_threads, 1);
    pthread_exit(NULL);
}

static bool stop_all_threads(void)
{
    for (int attempt = 0; attempt < 1000; ++attempt) {
        size_t stopped_count = 0;
        for (size_t i = 0; i < s_keep.thread_count; ++i) {
            if (atomic_load(&s_keep.threads[i].is_stopped))
                ++stopped_count;
            else
                pthread_kill(s_keep.threads[i].thread, SIGUSR2);
        }
        if (stopped_count == s_keep.thread_count)
            return true;
        usleep(2000);
    }
    return false;
}

__attribute__((visibility("default"))) int ladybird_reclaim_helper(void)
{
    char const* const waiting_functions[] = { "mach_msg", "kevent", "__psynch_cvwait", "pthread_mutex_lock", "sleep", "memmove", "dispatch_semaphore_wait", "_ZNSt3__115this_thread9sleep_forERKNS_6chrono8durationIxNS_5ratioILl1ELl1000000000EEEEE" };
    for (size_t i = 0; i < sizeof(waiting_functions) / sizeof(waiting_functions[0]); ++i)
        s_keep.system_code[i] = code_around(dlsym(RTLD_NEXT, waiting_functions[i]));
    s_keep.own_code = code_around((void*)&ladybird_reclaim_helper);

    struct sigaction action = { .sa_sigaction = on_stop_signal, .sa_flags = SA_SIGINFO | SA_RESTART };
    struct sigaction old_action;
    SYSTEM_FUNCTION(sigaction)(SIGUSR2, &action, &old_action);

    os_unfair_lock_lock(&s_keep.lock);
    atomic_store(&s_keep.phase, Phase_Stopping);
    if (s_keep.lost_track || !stop_all_threads()) {
        // They go on, and what the helper had stays in use for as long as the app runs.
        atomic_store(&s_keep.phase, Phase_Running);
        os_unfair_lock_unlock(&s_keep.lock);
        // NB: A signal can still be on its way, so its handler stays.
        return 0;
    }

    // NB: Deleting the keys keeps the threads from running destructors of the helper.
    for (size_t i = 0; i < s_keep.key_count; ++i)
        SYSTEM_FUNCTION(pthread_key_delete)(s_keep.keys[i]);
    s_keep.key_count = 0;
    atomic_store(&s_keep.quitting_threads, (int)s_keep.thread_count);
    atomic_store(&s_keep.phase, Phase_Quitting);
    while (atomic_load(&s_keep.quitting_threads) > 0)
        usleep(1000);
    s_keep.thread_count = 0;

    for (size_t i = 0; i < s_keep.range_count; ++i)
        SYSTEM_FUNCTION(munmap)((void*)s_keep.ranges[i].start, s_keep.ranges[i].end - s_keep.ranges[i].start);
    s_keep.range_count = 0;
    for (int fd = 0; fd < MaximumDescriptors; ++fd) {
        if (atomic_exchange(&s_keep.descriptors[fd], false))
            SYSTEM_FUNCTION(close)(fd);
    }
    if (s_keep.zone)
        malloc_destroy_zone(s_keep.zone);
    s_keep.zone = NULL;
    for_each_section(restore_section, NULL);

    // NB: The next instance registers them again.
    for (int i = 0; i < MaximumExitCallbacks; ++i)
        atomic_store(&s_keep.exit_callbacks[i], NULL);
    atomic_store(&s_keep.exit_callback_count, 0);
    s_keep.needs_initializers = true;
    atomic_store(&s_keep.has_exited, false);
    atomic_store(&s_keep.phase, Phase_Running);
    os_unfair_lock_unlock(&s_keep.lock);
    return 1;
}

#else

__attribute__((visibility("default"))) int ladybird_reclaim_helper(void)
{
    return 0;
}

#endif

__attribute__((visibility("default"))) void ladybird_run_helper(struct LadybirdHelperHost const* host, int argc, char** argv)
{
    s_keep.host = *host;
#ifdef LADYBIRD_REUSE_HELPER
    os_unfair_lock_lock(&s_keep.lock);
    add_thread(pthread_self());
    os_unfair_lock_unlock(&s_keep.lock);
    if (s_keep.needs_initializers)
        for_each_section(run_initializers, NULL);
#endif
    exit(main(argc, argv));
}
