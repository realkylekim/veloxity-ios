#ifndef VXZstd_h
#define VXZstd_h
#include <stddef.h>
#include <stdint.h>
/// Unpacks one Zstandard frame (RFC 8878). The result is allocated with malloc and belongs to the caller.
/// Returns 0 when the data is damaged or would grow past `most`.
int vx_zstd_unpack(const uint8_t *_Nonnull src, size_t size, size_t most, uint8_t *_Nullable *_Nonnull out, size_t *_Nonnull length);
#endif
