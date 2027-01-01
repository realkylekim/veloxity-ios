#ifndef XYTHERA_COMPANION_ONNX_H
#define XYTHERA_COMPANION_ONNX_H
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct VXMotionGraph VXMotionGraph;
typedef struct VXMotionRun VXMotionRun;
typedef struct {
    const char *name;
    int32_t kind;
    const int64_t *shape;
    size_t rank;
} VXMotionPort;
typedef struct {
    const int64_t *shape;
    size_t rank;
    const float *floats;
    const int64_t *integers;
    size_t count;
} VXMotionOutput;

// Port descriptions borrow session storage. A run owns input tensors and
// output buffers. The owner must keep the session alive until all runs end.
VXMotionGraph *VXMotionOpen(const char *path);
void VXMotionClose(VXMotionGraph *graph);
size_t VXMotionCount(const VXMotionGraph *graph, bool outputs);
VXMotionPort VXMotionDescribe(const VXMotionGraph *graph, bool outputs, size_t index);

VXMotionRun *VXMotionBegin(VXMotionGraph *graph);
void VXMotionEnd(VXMotionRun *run);
bool VXMotionFeed(VXMotionRun *run, const int64_t *shape, size_t rank,
                  const float *floats, const int64_t *integers, size_t count);
bool VXMotionInvoke(VXMotionRun *run);
VXMotionOutput VXMotionRead(const VXMotionRun *run, size_t index);
// The only method permitted to race inference.
void VXMotionCancel(VXMotionRun *run);
const char *VXMotionLastError(void);

#ifdef __cplusplus
}
#endif
#endif
