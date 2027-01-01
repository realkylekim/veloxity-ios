#ifndef VX_VOLUME_READER_H
#define VX_VOLUME_READER_H
#include <stdint.h>
#include "../../../Vendor/Zonos/runtime/XyZonos.h"
#include <stddef.h>
#include "../../../Audio/TTS/MandarinG2PWBridge.h"
#include "../../../Audio/TTS/PrimeTTSBridge.h"
#include "../../../Features/Companion/App/CompanionWhisperBridge.h"
#include "../../../Audio/Capture/BlackBearBridge.h"
#include "../../../Intelligence/Knowledge/VXZstd.h"
#include "../../../Intelligence/Browser/Tor/TorCore.h"
#include "../../../Vendor/Computer/VXLinux.h"
#include "../../../Vendor/Computer/VXShell.h"
#include "../../../Vendor/Computer/VXView.h"
#include "../../../Vendor/Computer/VXDesk.h"
#ifdef __cplusplus
extern "C" {
#endif
typedef int (*VolumeFile)(void *,const uint16_t *,size_t,const uint8_t *,size_t);
void VXUnloadVoice(void);
void VXReleaseStandbyVoice(void);
int16_t *VXVoice(const char *path,int64_t *ids,size_t n,float *style,float speed,size_t *count);
void VXCancelSpeech(uint64_t ticket);
int16_t *VXRenderSpeech(uint64_t ticket,int keepAlternate,const char *path,int64_t *ids,size_t n,float *style,float speed,size_t *count,int64_t *timing);
int16_t *VXVoiceTimed(const char *path,int64_t *ids,size_t n,float *style,float speed,size_t *count,int64_t *timing);
int VXReadVolume(int fd,const uint8_t *password,size_t length,int pim,void *context,VolumeFile receive);
#ifdef __cplusplus
}
#endif

#endif
