#ifndef VX_TOR_CORE_H
#define VX_TOR_CORE_H
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
/// False when the app was put together without the Tor library.
bool VXTorPresent(void);
const char *VXTorVersion(void);
/// Starts Tor on a thread of its own and gives a control connection that is already trusted. -1 when it cannot start.
/// Tor can run once in the life of a process.
int VXTorStart(int count, const char *_Nullable const *_Nonnull words);
/// False after Tor has ended.
bool VXTorRunning(void);
#ifdef __cplusplus
}
#endif
#endif
