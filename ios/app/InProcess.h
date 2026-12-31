/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

// iOS does not let an app start processes, so the app runs Ladybird's helpers inside itself. Each helper is a dynamic
// library with everything it uses linked into it, and each "process" is a copy of the file of that library, which the
// dynamic linker gives globals of its own. Its main() runs on a thread with a large stack.
//
// InProcessHost.cpp is linked into the app. It takes the place of posix_spawn(), kill() and waitpid() for the code that
// is linked with it, so Ladybird's own process management works unchanged: it sees PIDs, exit statuses and SIGCHLD.
//
// InProcessHelper.c is linked into every helper. It takes the place of exit(), getpid() and the like there.

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

struct LadybirdHelperHost {
    int pid;
    // Tells the app that the helper is done. The status is as waitpid() reports it.
    void (*did_exit)(int pid, int wait_status);
    // Gives the helper a part of the low addresses that the app set aside, for the cells of its garbage collector. The
    // app takes it back with the rest that the helper has. Returns null if there is none left.
    void* (*take_low_addresses)(int pid, size_t* size);
};

// Runs the main() of the helper. It never returns.
void ladybird_run_helper(struct LadybirdHelperHost const*, int argc, char** argv);
typedef void (*LadybirdRunHelper)(struct LadybirdHelperHost const*, int argc, char** argv);
#define LADYBIRD_RUN_HELPER_NAME "ladybird_run_helper"

// Takes back all that a helper had once it is done, or stops it if it is not. Returns whether the library can run another
// instance. If not, its threads may still run, and it must stay loaded.
int ladybird_reclaim_helper(void);
typedef int (*LadybirdReclaimHelper)(void);
#define LADYBIRD_RECLAIM_HELPER_NAME "ladybird_reclaim_helper"

// Sets where the helper libraries are and where their copies go. Must be called before the first helper starts.
void ladybird_set_helper_directories(char const* library_directory, char const* copies_directory);

#ifdef __cplusplus
}
#endif
