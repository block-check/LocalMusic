#ifndef LM_ICON_LAYOUT_H
#define LM_ICON_LAYOUT_H
typedef struct { double x, y, width, height; } LMIconFrame;
/* Native image size, no enlargement, pixel-snapped placement in the hit area. */
LMIconFrame LMNativeIconFrame(double width, double height, double imageWidth, double imageHeight,
                             double desiredCenterX, double screenScale);
#endif
