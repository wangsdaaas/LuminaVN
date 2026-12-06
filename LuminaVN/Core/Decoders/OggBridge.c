#include "OggBridge.h"
#include "CompressionBridge.h"
#include <stdlib.h>
#include <string.h>

#if __has_include("ThirdParty/stb_vorbis.c")
#define LUMINA_HAS_STB_VORBIS 1
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#define STB_VORBIS_NO_PUSHDATA_API
#define STB_VORBIS_NO_STDIO
#include "ThirdParty/stb_vorbis.c"
#pragma clang diagnostic pop
#else
#define LUMINA_HAS_STB_VORBIS 0
#endif

static void write_u16_le(uint8_t *dst, uint16_t v) {
    dst[0] = (uint8_t)(v & 0xFF);
    dst[1] = (uint8_t)((v >> 8) & 0xFF);
}

static void write_u32_le(uint8_t *dst, uint32_t v) {
    dst[0] = (uint8_t)(v & 0xFF);
    dst[1] = (uint8_t)((v >> 8) & 0xFF);
    dst[2] = (uint8_t)((v >> 16) & 0xFF);
    dst[3] = (uint8_t)((v >> 24) & 0xFF);
}

bool lumina_ogg_decoder_available(void) {
    return LUMINA_HAS_STB_VORBIS != 0;
}

uint8_t *lumina_ogg_decode_to_wav(
    const uint8_t *oggData,
    size_t oggLen,
    size_t *outWavLen
) {
    if (!oggData || oggLen < 4 || !outWavLen) {
        if (outWavLen) *outWavLen = 0;
        return NULL;
    }

#if LUMINA_HAS_STB_VORBIS
    int channels = 0;
    int sampleRate = 0;
    short *pcm = NULL;
    int samplesPerChannel = stb_vorbis_decode_memory(
        oggData,
        (int)oggLen,
        &channels,
        &sampleRate,
        &pcm
    );
    if (samplesPerChannel <= 0 || !pcm || channels <= 0 || sampleRate <= 0) {
        if (pcm) free(pcm);
        *outWavLen = 0;
        return NULL;
    }

    size_t dataBytes = (size_t)samplesPerChannel * (size_t)channels * sizeof(int16_t);
    size_t totalBytes = 44 + dataBytes;
    uint8_t *wav = (uint8_t *)malloc(totalBytes);
    if (!wav) {
        free(pcm);
        *outWavLen = 0;
        return NULL;
    }

    memcpy(wav + 0, "RIFF", 4);
    write_u32_le(wav + 4, (uint32_t)(totalBytes - 8));
    memcpy(wav + 8, "WAVE", 4);
    memcpy(wav + 12, "fmt ", 4);
    write_u32_le(wav + 16, 16);
    write_u16_le(wav + 20, 1); // PCM
    write_u16_le(wav + 22, (uint16_t)channels);
    write_u32_le(wav + 24, (uint32_t)sampleRate);
    write_u32_le(wav + 28, (uint32_t)(sampleRate * channels * 2));
    write_u16_le(wav + 32, (uint16_t)(channels * 2));
    write_u16_le(wav + 34, 16);
    memcpy(wav + 36, "data", 4);
    write_u32_le(wav + 40, (uint32_t)dataBytes);
    memcpy(wav + 44, pcm, dataBytes);

    free(pcm);
    *outWavLen = totalBytes;
    return wav;
#else
    (void)oggData;
    (void)oggLen;
    *outWavLen = 0;
    return NULL;
#endif
}
