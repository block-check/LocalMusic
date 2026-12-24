#include "LMPlaybackRecovery.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    LMPlaybackRecovery state = {0};
    /* Restored paused sessions and healthy playback never start on unlock. */
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, false, false, false));
    assert(!state.wantsPlayback);
    LMPlaybackRecoveryPlay(&state);
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, false, false, false));
    assert(state.wantsPlayback);

    /* A stale stall must not replace an already running item, while an old
     * running item does not prevent recovering preparation of a newer choice. */
    LMPlaybackRecoveryStalled(&state);
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, false, false, true));
    assert(!state.stalled && !state.foregroundCheckPending);
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, true, false, true));
    assert(state.foregroundCheckPending);

    /* Ready with no rate after wake gets one delayed check, not a retry loop. */
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, false, false, false));
    assert(state.foregroundCheckPending);
    assert(LMPlaybackRecoveryTakeReadyCheck(&state, true, true));
    assert(!LMPlaybackRecoveryTakeReadyCheck(&state, true, true));
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, false, false, false));
    assert(!LMPlaybackRecoveryTakeReadyCheck(&state, true, false));
    assert(!state.foregroundCheckPending); /* normal resumption cancels recovery */
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, false, false, false));
    LMPlaybackRecoveryPause(&state);
    assert(!LMPlaybackRecoveryTakeReadyCheck(&state, true, true));
    LMPlaybackRecoveryPlay(&state);
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, false, false, false));
    LMPlaybackRecoveryPlay(&state); /* a new explicit selection */
    assert(!LMPlaybackRecoveryTakeReadyCheck(&state, true, true));
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, false, false, false));
    LMPlaybackRecoveryInactive(&state); /* locked again before delayed check */
    assert(!LMPlaybackRecoveryTakeReadyCheck(&state, true, true));
    assert(!LMPlaybackRecoveryActivate(&state, true, false, false, false));
    assert(!LMPlaybackRecoveryTakeReadyCheck(&state, false, true));

    /* The latest selected preparation can be superseded once after suspension. */
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, true, false, false));
    assert(LMPlaybackRecoveryTakeReadyCheck(&state, true, true));
    assert(!LMPlaybackRecoveryActivate(&state, true, true, false, false));
    LMPlaybackRecoveryInactive(&state);
    assert(LMPlaybackRecoveryActivate(&state, true, false, true, false));
    assert(!LMPlaybackRecoveryActivate(&state, true, false, true, false));
    LMPlaybackRecoveryStalled(&state);
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, false, false, false));
    assert(LMPlaybackRecoveryTakeReadyCheck(&state, true, true));

    /* Pausing during buffering, or losing the selected queue, forbids recovery. */
    LMPlaybackRecoveryInactive(&state);
    LMPlaybackRecoveryPause(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, true, true, false));
    LMPlaybackRecoveryPlay(&state);
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, false, true, true, false));

    /* Interruption state is independent of foreground state. */
    LMPlaybackRecoveryInterruptionBegan(&state, true);
    LMPlaybackRecoveryInactive(&state);
    assert(!LMPlaybackRecoveryActivate(&state, true, true, true, false));
    LMPlaybackRecoveryInterruptionBegan(&state, false);
    assert(LMPlaybackRecoveryInterruptionEnded(&state, true));
    assert(state.wantsPlayback && !state.interrupted);
    assert(!LMPlaybackRecoveryInterruptionEnded(&state, true));
    assert(state.wantsPlayback); /* unmatched End must not erase a later Play */

    LMPlaybackRecoveryInterruptionBegan(&state, true);
    assert(!LMPlaybackRecoveryInterruptionEnded(&state, false));
    assert(!state.wantsPlayback);
    LMPlaybackRecoveryInterruptionBegan(&state, false);
    assert(!LMPlaybackRecoveryInterruptionEnded(&state, true));
    LMPlaybackRecoveryPlay(&state);
    LMPlaybackRecoveryInterruptionBegan(&state, true);
    LMPlaybackRecoveryPause(&state);
    assert(!LMPlaybackRecoveryInterruptionEnded(&state, true));
    assert(!state.wantsPlayback);

    /* A new explicit selection cancels old interruption eligibility. */
    LMPlaybackRecoveryInterruptionBegan(&state, true);
    LMPlaybackRecoveryPlay(&state);
    assert(!LMPlaybackRecoveryInterruptionEnded(&state, true));
    assert(state.wantsPlayback);

    /* Foreground empty-buffer and stale stall flags cannot cut advancing audio. */
    assert(!LMPlaybackRecoveryNeedsRecovery(false, false, true, true, false, 10, 12));
    assert(!LMPlaybackRecoveryNeedsRecovery(false, false, false, true, false, 10, 10.1));
    assert(!LMPlaybackRecoveryNeedsRecovery(false, false, true, true, false, 20, 2));
    assert(LMPlaybackRecoveryNeedsRecovery(false, false, true, true, false, 10, 10));
    assert(LMPlaybackRecoveryNeedsRecovery(true, false, false, false, false, 10, 10));
    assert(LMPlaybackRecoveryNeedsRecovery(true, false, false, false, false, 10, 12));
    assert(LMPlaybackRecoveryNeedsRecovery(false, true, false, false, false, 10, 12));
    assert(!LMPlaybackRecoveryNeedsRecovery(false, false, false, false, false, 10, 10));
    /* Exercise every foreground decision combination in the shipped policy. */
    for (unsigned flags = 0; flags < 256; ++flags) {
        LMPlaybackRecovery s = {0};
        s.inactive = (flags & 1) != 0;
        s.wantsPlayback = (flags & 2) != 0;
        s.interrupted = (flags & 4) != 0;
        s.stalled = (flags & 8) != 0;
        bool selected = (flags & 16) != 0;
        bool preparing = (flags & 32) != 0;
        bool failed = (flags & 64) != 0;
        bool running = (flags & 128) != 0;
        bool expected = s.inactive && s.wantsPlayback && !s.interrupted && selected && failed;
        assert(LMPlaybackRecoveryActivate(&s, selected, preparing, failed, running) == expected);
        assert(!s.inactive);
        assert(!LMPlaybackRecoveryActivate(&s, selected, preparing, failed, running));
    }
    puts("playback recovery lifecycle assertions passed");
    return 0;
}
