#include "LMIconLayout.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
static void check(double iw, double ih, double center, double scale) {
    LMIconFrame f = LMNativeIconFrame(44,44,iw,ih,center,scale);
    assert(f.width <= iw && f.height <= ih);
    assert(f.x >= 0 && f.y >= 0 && f.x + f.width <= 44 && f.y + f.height <= 44);
    assert(fabs(f.x*scale-round(f.x*scale)) < 0.000001);
    assert(fabs(f.y*scale-round(f.y*scale)) < 0.000001);
    if (iw <= 44 && ih <= 44) assert(f.width == iw && f.height == ih);
    if (center >= iw/2 && center <= 44-iw/2) assert(fabs(f.x+f.width/2-center) <= 0.5/scale+0.000001);
}
int main(void) {
    /* Real imported normal and Retina Repeat assets, short/long elapsed text. */
    const double sizes[][2] = {{21,16},{20,16},{20.5,16.5},{20,16.5}};
    for (int i=0;i<4;i++) for (int scale=1;scale<=3;scale++)
        for (int textWidth=20;textWidth<=44;textWidth++) check(sizes[i][0],sizes[i][1],44-textWidth/2.0,scale);
    LMIconFrame large = LMNativeIconFrame(44,44,100,80,22,1);
    assert(large.width==44 && large.height<=44);
    LMIconFrame invalid = LMNativeIconFrame(44,44,NAN,16,22,1);
    assert(invalid.width==0 && invalid.height==0);
    check(21,16,-100,1);check(21,16,100,1);
    LMIconFrame fallback = LMNativeIconFrame(44,44,21,16,NAN,NAN);
    assert(isfinite(fallback.x) && fallback.width==21);
    puts("native icon layout assertions passed");return 0;
}
