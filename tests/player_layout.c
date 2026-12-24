#include "LMPlayerLayout.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>

static float end(LMPlayerRect r) { return r.x + r.width; }
static void check(float width, float height) {
    LMPlayerLayout p = LMPlayerLayoutMake(width, height);
    assert(p.progress.x == width - end(p.progress));
    assert(p.progress.width == width - 16);
    assert(fabsf(p.time.x + p.time.width / 2 - width / 2) < .001f);
    assert(p.progress.y + p.progress.height <= p.repeat.y);
    assert(p.repeat.width >= 44 && p.repeat.height >= 44);
    assert(p.wave.height >= 44 && p.wave.width >= 44);
    assert(end(p.repeat) <= p.loading.x && end(p.loading) <= p.time.x);
    assert(p.loading.width == 20 && p.loading.height == 20);
    assert(end(p.repeat) <= p.time.x && end(p.time) <= p.wave.x);
    assert(p.time.y >= p.repeat.y && p.time.y + p.time.height <= p.repeat.y + p.repeat.height);
    assert(p.status.y >= p.repeat.y + p.repeat.height);
    assert(p.contentHeight >= p.status.y + p.status.height);
    assert(p.cover.x >= 0 && end(p.cover) <= width);
    assert(p.cover.y + p.cover.height <= p.title.y);
    assert(p.title.y + p.title.height <= p.artist.y);
    assert(p.artist.y + p.artist.height <= p.progress.y);
    if (height >= 336) assert(p.repeat.y + p.repeat.height <= height);
}
int main(void) {
    for (unsigned w = 240; w <= 768; w += 8)
        for (unsigned h = 280; h <= 1024; h += 8) check((float)w, (float)h);
    check(320,372); check(320,392); check(320,416);
    LMPlayerLayout invalid = LMPlayerLayoutMake(NAN, NAN);
    LMPlayerLayout normal = LMPlayerLayoutMake(320,392);
    assert(invalid.cover.width == normal.cover.width && invalid.time.x == normal.time.x);
    LMPlayerLayout landscape = LMPlayerLayoutMakeLandscape(480,320);
    assert(landscape.cover.x == 16 && landscape.cover.width == landscape.cover.height);
    assert(landscape.cover.y >= 0 && landscape.cover.y + landscape.cover.height <= 320);
    assert(landscape.progress.x == landscape.title.x && end(landscape.progress) <= 480);
    assert(landscape.wave.width == 0 && landscape.wave.height == 0);
    assert(landscape.time.y >= landscape.progress.y);
    assert(landscape.like.x == landscape.done.x && landscape.like.width == landscape.done.width);
    assert(landscape.like.y >= landscape.done.y + landscape.done.height);
    puts("player layout assertions passed"); return 0;
}
