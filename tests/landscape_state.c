#include "LMLandscapeState.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    LMLandscapeState early = {0};
    LMLandscapeRequestClose(&early, false);
    assert(!LMLandscapeBeginDismissal(&early, true));
    assert(!early.dismissing && early.requested);
    early.ready = true;
    assert(!LMLandscapeBeginDismissal(&early, false));
    assert(!early.dismissing);
    LMLandscapeRequestClose(&early, true);
    assert(early.manual);
    assert(LMLandscapeBeginDismissal(&early, true));
    assert(!LMLandscapeBeginDismissal(&early, true));
    LMLandscapeFinishDismissal(&early);
    assert(early.finished && !early.dismissing);
    assert(!LMLandscapeBeginDismissal(&early, true));
    for (int i = 0; i < 100; ++i) {
        LMLandscapeState state = {0};
        state.ready = true;
        assert(!LMLandscapeBeginDismissal(&state, true));
        LMLandscapeRequestClose(&state, i % 2);
        assert(LMLandscapeBeginDismissal(&state, true));
        assert(state.manual == (i % 2 != 0));
        LMLandscapeFinishDismissal(&state);
        assert(state.finished);
    }
    puts("landscape lifecycle assertions passed");
    return 0;
}
