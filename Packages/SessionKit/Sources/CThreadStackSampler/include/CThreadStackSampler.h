// The paused part of reading another thread's call stack (#7120). Plain C so that nothing between suspending the thread
// and resuming it can allocate, take a lock the paused thread might hold, or call into the Swift runtime, at any
// optimization level. Apple platforms only; see Package.swift.
#ifndef C_THREAD_STACK_SAMPLER_H
#define C_THREAD_STACK_SAMPLER_H

#include <stdint.h>
#include <pthread.h>

/// Writes the return addresses of `thread` into `out`, innermost first: the program counter, the link register, then
/// each saved return address found by walking frame pointers inside the thread's stack. At most `max_frames` are
/// written (at least 2 must fit). Every address is ANDed with `address_mask`, which takes pointer-authentication bits off.
///
/// One read runs at a time in the process: a second caller waits for the first to finish, outside any paused section.
/// The thread is paused only while its registers and stack are read, and nothing in that window calls anything but
/// `thread_get_state`. Returns the number of addresses written; 0 when `thread` is the caller's own thread, when it
/// can't be paused, or on a platform this doesn't support.
int sm_sample_thread_stack(pthread_t thread, uintptr_t *out, int max_frames, uintptr_t address_mask);

#endif
