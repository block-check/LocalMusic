#include "LMPlayerLayout.h"

static float minimum(float a, float b) { return a < b ? a : b; }
static float maximum(float a, float b) { return a > b ? a : b; }
static LMPlayerRect rect(float x, float y, float width, float height) {
    LMPlayerRect result = {x, y, width, height}; return result;
}
LMPlayerLayout LMPlayerLayoutMake(float width, float height) {
    /* Comparisons also reject NaN without a platform math dependency. */
    if (!(width >= 240 && width <= 2048)) width = 320;
    if (!(height >= 120 && height <= 4096)) height = 392;
    float cover = minimum(width - 32, maximum(160, height - 176));
    float y = cover + 12, row = y + 116;
    float timeWidth = minimum(140, width - 180);
    LMPlayerLayout layout = {0};
    layout.cover = rect((width - cover) / 2, 8, cover, cover);
    layout.title = rect(8, y, width - 16, 40);
    layout.artist = rect(8, y + 40, width - 16, 44);
    layout.progress = rect(8, y + 88, width - 16, 24);
    layout.repeat = rect(8, row, 44, 44);
    layout.time = rect((width - timeWidth) / 2, row + 12, timeWidth, 20);
    layout.loading = rect(61, row + 12, 20, 20);
    layout.wave = rect(width - 88, row, 80, 44);
    layout.status = rect(8, row + 48, width - 16, 32);
    layout.contentHeight = layout.status.y + layout.status.height + 8;
    return layout;
}
LMPlayerLayout LMPlayerLayoutMakeLandscape(float width, float height) {
    if (!(width >= 320 && width <= 4096)) width = 480;
    if (!(height >= 160 && height <= 2048)) height = 320;
    float cover = maximum(0, minimum(height - 64, width * .47f - 32));
    float x = cover + 32, right = maximum(0, width - x - 16);
    float top = minimum(maximum(48, (height - 256) / 2), maximum(0, height - 256));
    LMPlayerLayout layout = {0};
    layout.cover = rect(16, (height - cover) / 2, cover, cover);
    layout.title = rect(x, top, right, 72);
    layout.artist = rect(x, top + 74, right, 40);
    layout.progress = rect(x, top + 116, right, 32);
    layout.time = rect(x, top + 146, right, 20);
    layout.done = rect(width - 76, 0, 68, 44);
    layout.loading = rect(x, 8, 20, 20);
    layout.like = rect(width - 76, top + 212, 68, 44);
    layout.contentHeight = height;
    return layout;
}
