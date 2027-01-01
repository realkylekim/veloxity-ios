#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VXMandarinG2PWSession VXMandarinG2PWSession;
VXMandarinG2PWSession *VXMandarinG2PWOpen(const char *path, size_t labelCount);
void VXMandarinG2PWClose(VXMandarinG2PWSession *model);
// The caller owns the padded [batch, width] ids and [batch, labelCount]
// masks/probabilities for this synchronous CPU run. No buffers are retained.
int VXMandarinG2PWRun(VXMandarinG2PWSession *model, size_t batch, size_t width,
                     size_t labelCount, int64_t *ids, const int64_t *lengths,
                     int64_t *characters, int64_t *positions, float *masks, float *probabilities);

#ifdef __cplusplus
}
#endif
