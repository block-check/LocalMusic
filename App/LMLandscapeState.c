#include "LMLandscapeState.h"
void LMLandscapeRequestClose(LMLandscapeState *state, bool manual) {
    if (state->finished) return;
    state->requested = true;
    state->manual = state->manual || manual;
}
bool LMLandscapeBeginDismissal(LMLandscapeState *state, bool stablePresenter) {
    if (!state->ready || !state->requested || state->dismissing || state->finished || !stablePresenter) return false;
    state->dismissing = true;
    return true;
}
void LMLandscapeFinishDismissal(LMLandscapeState *state) {
    state->ready = false; state->dismissing = false; state->finished = true;
}
