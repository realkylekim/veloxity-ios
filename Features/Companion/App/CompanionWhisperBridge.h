#ifndef XYTHERA_COMPANION_WHISPER_BRIDGE_H
#define XYTHERA_COMPANION_WHISPER_BRIDGE_H
#include <stdint.h>
#include "CompanionONNXBridge.h"
#ifdef __cplusplus
extern "C" {
#endif
void *VXCompanionWhisperOpen(const char *modelPath);
void VXCompanionWhisperClose(void *context);
char *VXCompanionWhisperDecode(void *context, const float *samples, int32_t count);

// A BPE token can end inside a UTF-8 sequence. Use byte offsets into the
// complete text, never decode tokens as independent strings.
typedef struct {
    int32_t firstByte;
    int32_t pastByte;
    int32_t startMS;
    int32_t endMS;
    float confidence;
} VXWhisperToken;

typedef struct {
    const char *text;
    const char *language;
    const VXWhisperToken *tokens;
    int32_t count;
} VXWhisperResult;

typedef struct VXWhisperRequest VXWhisperRequest;
VXWhisperRequest *VXWhisperCreate(void);
// Only cancellation may run concurrently with transcribe. The caller owns
// the request and must keep it alive through both calls and result copying.
void VXWhisperCancel(VXWhisperRequest *request);
// A decoder sharing this utterance may install one synchronous abort hook.
// Unbind waits for any concurrent hook before its context can be released.
int32_t VXWhisperIsCancelled(const VXWhisperRequest *request);
int32_t VXWhisperBindCancellation(VXWhisperRequest *request, void (*abortRun)(void *), void *context);
void VXWhisperUnbindCancellation(VXWhisperRequest *request);
void VXWhisperDestroy(VXWhisperRequest *request);
// Returns 0 on success (including silence), 1 if cancelled, -1 on failure.
// The result borrows memory from this single-use request.
int32_t VXWhisperTranscribe(void *context, VXWhisperRequest *request,
                            const float *samples, int32_t count, const char *prompt,
                            int32_t threads, VXWhisperResult *result);
#ifdef __cplusplus
}
#endif
#endif
