#ifndef TLGDecoder_h
#define TLGDecoder_h

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Checks whether the buffer starts with a TLG0, TLG5, or TLG6 header.
bool lumina_is_tlg(const uint8_t * _Nonnull data, size_t len);

/// Decodes KiriKiri TLG0 / TLG5 / TLG6 image bytes into tightly packed RGBA8888 pixels.
/// Caller owns returned buffer and must release with lumina_free_buffer().
uint8_t * _Nullable lumina_tlg_decode_rgba(
    const uint8_t * _Nonnull data,
    size_t len,
    int32_t * _Nonnull outWidth,
    int32_t * _Nonnull outHeight
);

#ifdef __cplusplus
}
#endif

#endif /* TLGDecoder_h */
