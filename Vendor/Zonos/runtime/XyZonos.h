#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// PCM is borrowed, mono Float32 at 44,100 Hz. Return 1 to continue or 0 to
// cancel. The callback runs synchronously on the caller of xyz_speak.
typedef int32_t (*XYZPCM)(void *context, const float *mono, int32_t count);

// Pass verified local model paths. gpu=1 requests Metal with CPU fallback.
// One caller at a time per handle, except xyz_cancel. Close only after speak
// returns. Error buffers are optional, NUL terminated and caller owned.
void *xyz_open(const char *backbone, const char *zac, const char *steer,
               int32_t gpu, char *error, int32_t capacity);
int32_t xyz_uses_metal(void *handle);
void xyz_cancel(void *handle);
void xyz_close(void *handle);

// Text is normalized upstream. Options JSON accepts controls, spans (Unicode
// scalar [start,end) offsets and controls), rate (UTF-8 bytes/sec), loudness
// (LUFS), fmax (Hz), seed, maxFrames, temperature, cfg, spanRate (frames per
// scalar), language (lowercase ISO 639-1) and endPause (bool). With pause
// rows, qualifying short texts are held until LACI confirms a prefix cut
// and use global steering only. Otherwise endPause requests a native ~250ms
// pause when supported. Returns 0 for success, 1 for cancellation, -1 for error.
int32_t xyz_speak(void *handle, const char *text, const char *embeddingPath,
                  const char *optionsJSON, XYZPCM callback, void *context,
                  char *error, int32_t capacity);
#ifdef __cplusplus
}
#endif
