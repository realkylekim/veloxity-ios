#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VXPrimeModel VXPrimeModel;
typedef struct VXPrimeRequest VXPrimeRequest;

// Swift serializes model access. The only cross-thread call is cancellation
// of the caller's own live request. Output belongs to request until release.
VXPrimeModel *VXPrimeOpen(const char *path);
void VXPrimeClose(VXPrimeModel *model);
VXPrimeRequest *VXPrimeCreateRequest(void);
void VXPrimeCancel(VXPrimeRequest *request);
void VXPrimeRelease(VXPrimeRequest *request);
const float *VXPrimeRender(VXPrimeModel *model, VXPrimeRequest *request,
                           int64_t *phones, int64_t *tones, int64_t *languages,
                           size_t length, int64_t speaker, float durationScale,
                           size_t *sampleCount);

#ifdef __cplusplus
}
#endif
