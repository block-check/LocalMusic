#ifndef LM_PLAYER_LAYOUT_H
#define LM_PLAYER_LAYOUT_H

/* Shared by portrait UIKit placement and the offline layout preview renderer.
 * Coordinates are points in the player view, excluding navigation/tool bars. */
typedef struct { float x, y, width, height; } LMPlayerRect;
typedef struct {
    LMPlayerRect cover, title, artist, progress, repeat, time, wave, status, like, done, loading;
    float contentHeight;
} LMPlayerLayout;
LMPlayerLayout LMPlayerLayoutMake(float width, float height);
LMPlayerLayout LMPlayerLayoutMakeLandscape(float width, float height);

#endif
