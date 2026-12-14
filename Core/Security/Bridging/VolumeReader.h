#ifndef VX_VOLUME_READER_H
#define VX_VOLUME_READER_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef int (*VolumeFile)(void *,const uint16_t *,size_t,const uint8_t *,size_t);
void VXUnloadVoice(void);
int16_t *VXVoice(const char *path,int64_t *ids,size_t n,float *style,float speed,size_t *count);
int VXReadVolume(int fd,const uint8_t *password,size_t length,int pim,void *context,VolumeFile receive);
#ifdef __cplusplus
}
#endif

#endif
