#include "CThreadStackSampler.h"

#if defined(__APPLE__) && defined(__arm64__)
#include <mach/mach.h>
#include <mach/thread_act.h>
#include <os/lock.h>

// Taken before the pause and released after it, so two probes never pause the thread at once (#7120). The paused thread
// never takes it: only stack readers do, and none of them waits on anything while it holds it.
static os_unfair_lock sampler_lock = OS_UNFAIR_LOCK_INIT;

int sm_sample_thread_stack(pthread_t thread, uintptr_t *out, int max_frames, uintptr_t address_mask) {
    if (thread == NULL || out == NULL || max_frames < 2) return 0;
    if (pthread_equal(thread, pthread_self())) return 0; // pausing ourselves would never resume
    // Everything that could allocate or lock is done before the pause.
    mach_port_t mach_thread = pthread_mach_thread_np(thread);
    uintptr_t stack_top = (uintptr_t)pthread_get_stackaddr_np(thread);
    uintptr_t stack_bottom = stack_top - (uintptr_t)pthread_get_stacksize_np(thread);
    arm_thread_state64_t state;
    mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
    int found = 0;

    os_unfair_lock_lock(&sampler_lock);
    if (thread_suspend(mach_thread) != KERN_SUCCESS) {
        os_unfair_lock_unlock(&sampler_lock);
        return 0;
    }
    // Paused: only register and stack reads until thread_resume.
    if (thread_get_state(mach_thread, ARM_THREAD_STATE64, (thread_state_t)&state, &count) == KERN_SUCCESS) {
        out[0] = (uintptr_t)arm_thread_state64_get_pc(state) & address_mask;
        out[1] = (uintptr_t)arm_thread_state64_get_lr(state) & address_mask;
        found = 2;
        uintptr_t frame = (uintptr_t)arm_thread_state64_get_fp(state) & address_mask;
        while (found < max_frames && frame % 8 == 0 && frame >= stack_bottom && frame + 16 <= stack_top) {
            const uintptr_t *words = (const uintptr_t *)frame;
            uintptr_t next = words[0] & address_mask;
            uintptr_t return_address = words[1] & address_mask;
            if (return_address == 0) break;
            // The first saved return address is usually lr again; it is one frame, not two.
            if (!(found == 2 && return_address == out[1])) out[found++] = return_address;
            if (next <= frame) break;
            frame = next;
        }
    }
    thread_resume(mach_thread);
    os_unfair_lock_unlock(&sampler_lock);
    return found;
}

#else

int sm_sample_thread_stack(pthread_t thread, uintptr_t *out, int max_frames, uintptr_t address_mask) {
    (void)thread; (void)out; (void)max_frames; (void)address_mask;
    return 0;
}

#endif
