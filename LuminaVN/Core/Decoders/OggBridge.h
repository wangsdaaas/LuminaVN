#ifndef OggBridge_h
#define OggBridge_h

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns true if stb_vorbis OGG decoding was compiled in.
bool lumina_ogg_decoder_available(void);

/// Decodes an OGG Vorbis file in memory into a complete PCM RIFF/WAV buffer playable by AVAudioPlayer.
/// Caller owns returned buffer and must release with lumina_free_buffer().
uint8_t * _Nullable lumina_ogg_decode_to_wav(
    const uint8_t * _Nonnull oggData,
    size_t oggLen,
    size_t * _Nonnull outWavLen
);

#ifdef __cplusplus
}
#endif

#endif /* OggBridge_h */
