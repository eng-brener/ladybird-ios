/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "InProcess.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <dlfcn.h>
#include <errno.h>
#include <map>
#include <mutex>
#include <pthread.h>
#include <set>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <string>
#include <sys/clonefile.h>
#include <sys/mman.h>
#include <copyfile.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <vector>

static std::vector<std::pair<std::string, int (*)()>> dbg_counters;
static std::atomic<int> dbg_app;
static std::atomic<char> dbg_open[16384];
extern "C" int pipe(int f[2]) { static auto r = (int (*)(int*))dlsym(RTLD_NEXT, "pipe"); int x = r(f); if (!x) { dbg_open[f[0]] = 1; dbg_open[f[1]] = 1; } return x; }
extern "C" int close(int f) { static auto r = (int (*)(int))dlsym(RTLD_NEXT, "close"); if (f >= 0 && f < 16384) dbg_open[f] = 0; return r(f); }
namespace {

// NB: Above every PID that the system uses, so that one of ours is never taken for that of a process.
constexpr pid_t first_helper_pid = 1'000'000;

// WebContent recurses as deep as the stack that the system gives the main thread of a process allows.
constexpr size_t helper_stack_size = 8 * 1024 * 1024;

// A library that is loaded. It has the globals of one helper at a time.
struct Library {
    std::string name;
    LadybirdRunHelper run { nullptr };
    LadybirdReclaimHelper reclaim { nullptr };
};

struct Helper {
    Library library;
    std::vector<std::string> arguments;
    std::vector<char*> argument_pointers;
    LadybirdHelperHost host {};
};

// How long a helper that was killed has to exit by itself.
constexpr auto time_to_exit = std::chrono::seconds(10);

struct AddressRange {
    uintptr_t start;
    size_t size;
};

struct Exit {
    pid_t pid;
    int status;
};

struct State {
    std::mutex mutex;
    std::condition_variable exited;
    std::string library_directory;
    std::string copies_directory;
    pid_t next_pid { first_helper_pid };
    // How many copies of each library were made. The first one is the library itself.
    std::map<std::string, int> copy_counts;
    // The helpers that Ladybird's process management has as running.
    std::set<pid_t> running;
    // The helpers whose library is in use. This is longer than they are running for.
    std::map<pid_t, Helper*> helpers;
    // When to take back what each helper that ended has.
    std::map<pid_t, std::chrono::steady_clock::time_point> to_reclaim;
    std::condition_variable to_reclaim_changed;
    bool has_reclaim_thread { false };
    // The parts of the low addresses that helpers have.
    std::map<pid_t, AddressRange> low_addresses;
    // The libraries that can run another helper.
    std::vector<Library> idle_libraries;
    std::deque<Exit> exits;
    pthread_t main_thread {};
};

State& state()
{
    static auto& state = *new State;
    return state;
}

// The garbage collector of each helper needs addresses in the first 32 GiB, where everything else that the app loads is
// as well. So that there are some for every tab, a range is set aside before the rest takes them.
constexpr size_t megabyte = 1024 * 1024;
constexpr size_t smallest_part_of_low_addresses = 64 * megabyte;
constexpr size_t largest_part_of_low_addresses = 512 * megabyte;
AddressRange s_low_addresses;

__attribute__((constructor)) void set_low_addresses_aside()
{
    constexpr uintptr_t end_of_low_addresses = 31ull << 30;
    for (size_t size = 1024 * megabyte; size >= smallest_part_of_low_addresses; size /= 2) {
        auto* address = mmap(reinterpret_cast<void*>(4ull << 30), size, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (address == MAP_FAILED)
            continue;
        auto start = reinterpret_cast<uintptr_t>(address);
        if (start >= (4ull << 30) && start + size <= end_of_low_addresses) {
            s_low_addresses = { start, size };
            return;
        }
        munmap(address, size);
    }
}

void* take_low_addresses(int pid, size_t* size)
{
    std::lock_guard lock(state().mutex);
    AddressRange largest_gap {};
    std::vector<AddressRange> taken;
    for (auto& [_, range] : state().low_addresses)
        taken.push_back(range);
    taken.push_back({ s_low_addresses.start + s_low_addresses.size, 0 });
    std::sort(taken.begin(), taken.end(), [](auto& a, auto& b) { return a.start < b.start; });
    auto position = s_low_addresses.start;
    for (auto& range : taken) {
        if (range.start - position > largest_gap.size)
            largest_gap = { position, range.start - position };
        position = range.start + range.size;
    }
    if (largest_gap.size < smallest_part_of_low_addresses)
        return nullptr;

    // NB: Each takes a quarter of what is left, so the first tabs get much and there is still something for more of them.
    size_t part = largest_part_of_low_addresses;
    while (part > smallest_part_of_low_addresses && part > largest_gap.size / 4)
        part /= 2;
    state().low_addresses[pid] = { largest_gap.start, part };
    *size = part;
    return reinterpret_cast<void*>(largest_gap.start);
}

void* reclaim_helpers(void*)
{
    pthread_setname_np("Helper reclaim");
    std::unique_lock lock(state().mutex);
    for (;;) {
        auto& to_reclaim = state().to_reclaim;
        auto next = std::min_element(to_reclaim.begin(), to_reclaim.end(), [](auto& a, auto& b) { return a.second < b.second; });
        if (next == to_reclaim.end()) {
            state().to_reclaim_changed.wait(lock);
            continue;
        }
        if (auto time = next->second; time > std::chrono::steady_clock::now()) {
            state().to_reclaim_changed.wait_until(lock, time);
            continue;
        }
        auto it = state().helpers.find(next->first);
        auto pid = next->first;
        auto* helper = it->second;
        to_reclaim.erase(next);
        state().helpers.erase(it);

        { int a = 0; for (auto& x : dbg_open) a += x; fprintf(stderr, "DBG before reclaim of %d: app %d", pid, a); for (auto& c : dbg_counters) fprintf(stderr, " %s %d", c.first.c_str() + 10, c.second()); fprintf(stderr, "\n"); }
        lock.unlock();
        bool can_run_another = helper->library.reclaim() != 0;
        lock.lock();
        if (can_run_another) {
            if (auto range = state().low_addresses.find(pid); range != state().low_addresses.end()) {
                mmap(reinterpret_cast<void*>(range->second.start), range->second.size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0);
                state().low_addresses.erase(range);
            }
            state().idle_libraries.push_back(helper->library);
            delete helper;
        } else if (helper->library.name == "ladybird-render") {
            fprintf(stderr, "Could not take back what a helper had, which stays in use\n");
        }
    }
    return nullptr;
}

void reclaim_later(pid_t pid, std::chrono::steady_clock::duration delay)
{
    std::lock_guard lock(state().mutex);
    if (!state().helpers.contains(pid))
        return;
    auto time = std::chrono::steady_clock::now() + delay;
    auto [it, is_new] = state().to_reclaim.emplace(pid, time);
    if (!is_new)
        it->second = std::min(it->second, time);
    if (!state().has_reclaim_thread) {
        pthread_t thread;
        state().has_reclaim_thread = pthread_create(&thread, nullptr, reclaim_helpers, nullptr) == 0;
        if (state().has_reclaim_thread)
            pthread_detach(thread);
    }
    state().to_reclaim_changed.notify_all();
}

void did_exit(int pid, int status)
{
    pthread_t main_thread;
    {
        std::lock_guard lock(state().mutex);
        if (state().running.erase(pid) == 0)
            return;
        state().exits.push_back({ pid, status });
        main_thread = state().main_thread;
    }
    state().exited.notify_all();
    pthread_kill(main_thread, SIGCHLD);
}

// Called by the helper itself, on one of its threads.
void helper_did_exit(int pid, int status)
{
    did_exit(pid, status);
    reclaim_later(pid, std::chrono::seconds(0));
}

void* run_helper(void* context)
{
    auto& helper = *static_cast<Helper*>(context);
    pthread_setname_np(helper.library.name.c_str());
    // NB: Nothing here may need a destructor, as this thread ends without running them.
    auto& argv = helper.argument_pointers;
    for (auto& argument : helper.arguments)
        argv.push_back(argument.data());
    argv.push_back(nullptr);
    helper.library.run(&helper.host, static_cast<int>(argv.size() - 1), argv.data());
    return nullptr;
}

// The path of a file with the library that is not loaded yet, as loading a file again gives the same library, with the
// globals that it has already.
int path_to_load(std::string const& name, std::string& path)
{
    std::lock_guard lock(state().mutex);
    auto library = state().library_directory + "/" + name + ".dylib";
    if (access(library.c_str(), R_OK) != 0)
        return ENOENT;
    auto copy_index = state().copy_counts[name]++;
    if (copy_index == 0) {
        path = library;
        return 0;
    }
    path = state().copies_directory + "/" + name + "-" + std::to_string(getpid()) + "-" + std::to_string(copy_index) + ".dylib";
    unlink(path.c_str());
    // NB: A copy keeps the signature, which is in the file. A clone takes no space of its own, but only works within a
    //     volume.
    if (clonefile(library.c_str(), path.c_str(), 0) == 0)
        return 0;
    if (copyfile(library.c_str(), path.c_str(), nullptr, COPYFILE_DATA) == 0)
        return 0;
    return errno ? errno : EIO;
}

int find_library(std::string const& name, Library& result)
{
    {
        std::lock_guard lock(state().mutex);
        auto& idle = state().idle_libraries;
        auto it = std::find_if(idle.begin(), idle.end(), [&](auto& library) { return library.name == name; });
        if (it != idle.end()) {
            result = *it;
            idle.erase(it);
            return 0;
        }
    }

    std::string path;
    if (auto error = path_to_load(name, path); error != 0) {
        fprintf(stderr, "Could not find the helper %s: %s\n", name.c_str(), strerror(error));
        return error;
    }
    auto* library = dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL);
    // NB: The file of a copy is not needed by its name once it is mapped.
    if (path.starts_with(state().copies_directory))
        unlink(path.c_str());
    if (!library) {
        fprintf(stderr, "Could not load the helper %s: %s\n", name.c_str(), dlerror());
        return ENOEXEC;
    }
    if (auto f = (int (*)())dlsym(library, "dbg_count")) dbg_counters.push_back({ name, f });
    result = {
        .name = name,
        .run = reinterpret_cast<LadybirdRunHelper>(dlsym(library, LADYBIRD_RUN_HELPER_NAME)),
        .reclaim = reinterpret_cast<LadybirdReclaimHelper>(dlsym(library, LADYBIRD_RECLAIM_HELPER_NAME)),
    };
    return result.run && result.reclaim ? 0 : ENOEXEC;
}

int start_helper(pid_t* pid, char const* executable, char* const argv[])
{
    std::string name = executable;
    if (auto slash = name.rfind('/'); slash != std::string::npos)
        name = name.substr(slash + 1);

    auto* helper = new Helper;
    if (auto error = find_library(name, helper->library); error != 0) {
        delete helper;
        return error;
    }
    for (auto* const* argument = argv; *argument; ++argument)
        helper->arguments.emplace_back(*argument);
    {
        std::lock_guard lock(state().mutex);
        helper->host = { state().next_pid++, helper_did_exit, take_low_addresses };
        state().running.insert(helper->host.pid);
        state().helpers.emplace(helper->host.pid, helper);
    }
    *pid = helper->host.pid;

    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setstacksize(&attributes, helper_stack_size);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INITIATED, 0);
    pthread_t thread;
    auto error = pthread_create(&thread, &attributes, run_helper, helper);
    pthread_attr_destroy(&attributes);
    if (error != 0) {
        std::lock_guard lock(state().mutex);
        state().running.erase(helper->host.pid);
        state().helpers.erase(helper->host.pid);
        state().idle_libraries.push_back(helper->library);
        delete helper;
    }
    return error;
}

}

extern "C" {

void ladybird_set_helper_directories(char const* library_directory, char const* copies_directory)
{
    std::lock_guard lock(state().mutex);
    state().library_directory = library_directory;
    state().copies_directory = copies_directory;
    state().main_thread = pthread_self();
    mkdir(copies_directory, 0700);
}

// NB: These take the place of the functions of the system for everything that is linked into the app.

int posix_spawn(pid_t* __restrict pid, char const* __restrict path, posix_spawn_file_actions_t const*, posix_spawnattr_t const* __restrict, char* const argv[__restrict], char* const[__restrict])
{
    return start_helper(pid, path, argv);
}

int posix_spawnp(pid_t* __restrict pid, char const* __restrict path, posix_spawn_file_actions_t const*, posix_spawnattr_t const* __restrict, char* const argv[__restrict], char* const[__restrict])
{
    return start_helper(pid, path, argv);
}

// The connections of a helper are closed by whoever ends it, which has it exit by itself soon, and from here on nothing
// waits for it. If it is busy with something that does not end, it is stopped after a while.
int kill(pid_t pid, int signal_number)
{
    if (pid < first_helper_pid) {
        if (pid == getpid())
            return raise(signal_number);
        errno = EPERM;
        return -1;
    }
    {
        std::lock_guard lock(state().mutex);
        if (!state().running.contains(pid)) {
            errno = ESRCH;
            return -1;
        }
    }
    if (signal_number == SIGKILL || signal_number == SIGTERM) {
        did_exit(pid, signal_number);
        reclaim_later(pid, time_to_exit);
    }
    return 0;
}

pid_t waitpid(pid_t pid, int* status, int options)
{
    std::unique_lock lock(state().mutex);
    for (;;) {
        auto& exits = state().exits;
        for (auto it = exits.begin(); it != exits.end(); ++it) {
            if (pid != -1 && it->pid != pid)
                continue;
            auto exit = *it;
            exits.erase(it);
            if (status)
                *status = exit.status;
            return exit.pid;
        }
        if (pid == -1 ? state().running.empty() : !state().running.contains(pid)) {
            errno = ECHILD;
            return -1;
        }
        if (options & WNOHANG)
            return 0;
        state().exited.wait(lock);
    }
}
}
