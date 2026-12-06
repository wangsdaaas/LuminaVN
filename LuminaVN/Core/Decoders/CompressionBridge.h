#ifndef CompressionBridge_h
#define CompressionBridge_h

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Inflate zlib-wrapped data (RFC 1950) or raw deflate (RFC 1951 when rawDeflate == true).
/// Caller owns returned buffer and must release with lumina_free_buffer().
uint8_t * _Nullable lumina_zlib_inflate(
    const uint8_t * _Nonnull input,
    size_t inputLen,
    size_t expectedOutputLen,
    bool rawDeflate,
    size_t * _Nonnull outLen
);

/// Decompress bzip2 stream (used by ONScripter NBZ entries).
/// Caller owns returned buffer and must release with lumina_free_buffer().
uint8_t * _Nullable lumina_bzip2_decompress(
    const uint8_t * _Nonnull input,
    size_t inputLen,
    size_t expectedOutputLen,
    size_t * _Nonnull outLen
);

void lumina_free_buffer(void * _Nullable ptr);

#ifdef __cplusplus
}
#endif

#endif /* CompressionBridge_h */
