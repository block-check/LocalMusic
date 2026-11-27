#ifndef LM_LANDSCAPE_STATE_H
#define LM_LANDSCAPE_STATE_H
#include <stdbool.h>
/* Closing during presentation is queued, never latched as an active dismissal. */
typedef struct {
    bool ready, requested, manual, dismissing, finished;
} LMLandscapeState;
void LMLandscapeRequestClose(LMLandscapeState *state, bool manual);
bool LMLandscapeBeginDismissal(LMLandscapeState *state, bool stablePresenter);
void LMLandscapeFinishDismissal(LMLandscapeState *state);
#endif
