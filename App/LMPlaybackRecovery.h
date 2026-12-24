#ifndef LM_PLAYBACK_RECOVERY_H
#define LM_PLAYBACK_RECOVERY_H

#include <stdbool.h>

/* User intent survives a transport failure, but never an explicit pause.
 * One inactive/active transition authorizes at most one recovery attempt. */
typedef struct {
    bool wantsPlayback;
    bool inactive;
    bool stalled;
    bool interrupted;
    bool resumeAfterInterruption;
    bool foregroundCheckPending;
} LMPlaybackRecovery;

void LMPlaybackRecoveryPlay(LMPlaybackRecovery *state);
void LMPlaybackRecoveryPause(LMPlaybackRecovery *state);
void LMPlaybackRecoveryInactive(LMPlaybackRecovery *state);
void LMPlaybackRecoveryStalled(LMPlaybackRecovery *state);
bool LMPlaybackRecoveryActivate(LMPlaybackRecovery *state, bool hasSelection,
                               bool preparing, bool failed, bool running);
/* running means healthy output; a positive nominal AVPlayer rate with an empty
 * buffer is not sufficient. The UIKit caller supplies the combined condition. */
bool LMPlaybackRecoveryTakeReadyCheck(LMPlaybackRecovery *state, bool hasSelection,
                                    bool needsRecovery);
/* Observe playback across a grace interval. A transient empty-buffer flag or
 * stale stalled notification must not restart audio whose clock is advancing. */
bool LMPlaybackRecoveryNeedsRecovery(bool preparing, bool failed, bool stalled,
                                   bool emptyBuffer, bool paused, double before, double after);
void LMPlaybackRecoveryInterruptionBegan(LMPlaybackRecovery *state, bool wasPlaying);
bool LMPlaybackRecoveryInterruptionEnded(LMPlaybackRecovery *state, bool shouldResume);

#endif
