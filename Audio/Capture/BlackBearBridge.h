#pragma once
#include <stddef.h>
#include <stdint.h>
#include "../../Features/Companion/App/CompanionWhisperBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VXBlackBearSession VXBlackBearSession;
typedef struct {
    int32_t token;
    float confidence;
} VXBlackBearFrame;
VXBlackBearSession *VXBlackBearOpen(const char *path);
void VXBlackBearClose(VXBlackBearSession *model);
size_t VXBlackBearResample(const float *mono16, size_t count, float *mono24, size_t capacity);
// One 12-second recognition window at most. Returns the frame count, -1 on
// invalid output/inference failure and -2 when the owning request cancels.
int32_t VXBlackBearRun(VXBlackBearSession *model, const float *mono16, size_t count,
                       VXWhisperRequest *request, VXBlackBearFrame *frames, size_t capacity);
#ifdef __cplusplus
}
#endif
