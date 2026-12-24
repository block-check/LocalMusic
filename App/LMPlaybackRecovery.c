#include "LMPlaybackRecovery.h"
#include <math.h>

void LMPlaybackRecoveryPlay(LMPlaybackRecovery *state) {
    state->wantsPlayback = true;
    state->stalled = false;
    state->interrupted = false;
    state->resumeAfterInterruption = false;
    state->foregroundCheckPending = false;
}
void LMPlaybackRecoveryPause(LMPlaybackRecovery *state) {
    state->wantsPlayback = false;
    state->resumeAfterInterruption = false;
    state->foregroundCheckPending = false;
}
void LMPlaybackRecoveryInactive(LMPlaybackRecovery *state) { state->inactive = true; state->foregroundCheckPending = false; }
void LMPlaybackRecoveryStalled(LMPlaybackRecovery *state) { state->stalled = true; }
bool LMPlaybackRecoveryActivate(LMPlaybackRecovery *state, bool hasSelection,
                               bool preparing, bool failed, bool running) {
    if (!state->inactive) return false;
    if (running) state->stalled = false;
    bool recover = state->inactive && state->wantsPlayback && !state->interrupted &&
        hasSelection && failed;
    state->foregroundCheckPending = state->wantsPlayback && !state->interrupted &&
        hasSelection && (preparing || state->stalled || !running) && !recover;
    state->inactive = false;
    return recover;
}
bool LMPlaybackRecoveryNeedsRecovery(bool preparing, bool failed, bool stalled,
                                   bool emptyBuffer, bool paused, double before, double after) {
    bool advancing = isfinite(before) && isfinite(after) && fabs(after - before) > .05;
    return failed || preparing || (!advancing && (stalled || emptyBuffer || paused));
}
bool LMPlaybackRecoveryTakeReadyCheck(LMPlaybackRecovery *state, bool hasSelection,
                                    bool needsRecovery) {
    bool recover = state->foregroundCheckPending && state->wantsPlayback &&
        !state->interrupted && !state->inactive && hasSelection && needsRecovery;
    state->foregroundCheckPending = false;
    return recover;
}
void LMPlaybackRecoveryInterruptionBegan(LMPlaybackRecovery *state, bool wasPlaying) {
    /* A duplicate Began notification must not replace the first eligibility. */
    if (!state->interrupted) state->resumeAfterInterruption = wasPlaying;
    state->interrupted = true;
    state->wantsPlayback = false;
    state->foregroundCheckPending = false;
}
bool LMPlaybackRecoveryInterruptionEnded(LMPlaybackRecovery *state, bool shouldResume) {
    if (!state->interrupted) return false;
    bool resume = state->interrupted && state->resumeAfterInterruption && shouldResume;
    state->interrupted = false;
    state->resumeAfterInterruption = false;
    state->wantsPlayback = resume;
    return resume;
}
