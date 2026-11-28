#include "LMIconLayout.h"
#include <math.h>
LMIconFrame LMNativeIconFrame(double width, double height, double imageWidth, double imageHeight,
                             double desiredCenterX, double screenScale) {
    LMIconFrame frame = {0, 0, 0, 0};
    if (!isfinite(width) || !isfinite(height) || !isfinite(imageWidth) || !isfinite(imageHeight) ||
        width <= 0 || height <= 0 || imageWidth <= 0 || imageHeight <= 0) return frame;
    if (!isfinite(screenScale) || screenScale <= 0 || screenScale > 8) screenScale = 1;
    double ratio = fmin(1, fmin(width / imageWidth, height / imageHeight));
    frame.width = imageWidth * ratio; frame.height = imageHeight * ratio;
    if (!isfinite(desiredCenterX)) desiredCenterX = width / 2;
    double x = fmax(0, fmin(width - frame.width, desiredCenterX - frame.width / 2));
    double y = (height - frame.height) / 2;
    frame.x = fmax(0, fmin(floor((width - frame.width) * screenScale) / screenScale, round(x * screenScale) / screenScale));
    frame.y = fmax(0, fmin(floor((height - frame.height) * screenScale) / screenScale, round(y * screenScale) / screenScale));
    return frame;
}
