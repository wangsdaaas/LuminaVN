#include "CompressionBridge.h"
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

#if __has_include(<bzlib.h>)
#include <bzlib.h>
#define LUMINA_HAS_BZ2 1
#else
#define LUMINA_HAS_BZ2 0
#endif

uint8_t *lumina_zlib_inflate(
    const uint8_t *input,
    size_t inputLen,
    size_t expectedOutputLen,
    bool rawDeflate,
    size_t *outLen
) {
    if (!input || inputLen == 0 || !outLen) {
        if (outLen) *outLen = 0;
        return NULL;
    }

    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    strm.next_in = (Bytef *)input;
    strm.avail_in = (uInt)inputLen;

    int windowBits = rawDeflate ? -MAX_WBITS : MAX_WBITS;
    if (inflateInit2(&strm, windowBits) != Z_OK) {
        *outLen = 0;
        return NULL;
    }

    size_t capacity = expectedOutputLen > 0 ? expectedOutputLen : (inputLen * 4 + 1024);
    if (capacity < 256) capacity = 256;
    uint8_t *buffer = (uint8_t *)malloc(capacity);
    if (!buffer) {
        inflateEnd(&strm);
        *outLen = 0;
        return NULL;
    }

    int status = Z_OK;
    while (status == Z_OK) {
        if (strm.total_out >= capacity) {
            size_t newCap = capacity * 2;
            if (newCap > 512ULL * 1024ULL * 1024ULL) {
                free(buffer);
                inflateEnd(&strm);
                *outLen = 0;
                return NULL;
            }
            uint8_t *grown = (uint8_t *)realloc(buffer, newCap);
            if (!grown) {
                free(buffer);
                inflateEnd(&strm);
                *outLen = 0;
                return NULL;
            }
            buffer = grown;
            capacity = newCap;
        }
        strm.next_out = buffer + strm.total_out;
        strm.avail_out = (uInt)(capacity - strm.total_out);
        status = inflate(&strm, Z_NO_FLUSH);
        if (status == Z_BUF_ERROR && strm.avail_in == 0) {
            break;
        }
    }

    size_t produced = (size_t)strm.total_out;
    inflateEnd(&strm);

    if (status != Z_STREAM_END && produced == 0) {
        free(buffer);
        *outLen = 0;
        return NULL;
    }

    *outLen = produced;
    return buffer;
}

uint8_t *lumina_bzip2_decompress(
    const uint8_t *input,
    size_t inputLen,
    size_t expectedOutputLen,
    size_t *outLen
) {
    if (!input || inputLen == 0 || !outLen) {
        if (outLen) *outLen = 0;
        return NULL;
    }
#if LUMINA_HAS_BZ2
    size_t capacity = expectedOutputLen > 0 ? expectedOutputLen : (inputLen * 4 + 4096);
    if (capacity < 512) capacity = 512;

    for (int attempt = 0; attempt < 5; attempt++) {
        uint8_t *buffer = (uint8_t *)malloc(capacity);
        if (!buffer) {
            *outLen = 0;
            return NULL;
        }
        unsigned int destLen = (unsigned int)capacity;
        int rc = BZ2_bzBuffToBuffDecompress(
            (char *)buffer,
            &destLen,
            (char *)input,
            (unsigned int)inputLen,
            0,
            0
        );
        if (rc == BZ_OK) {
            *outLen = (size_t)destLen;
            return buffer;
        }
        free(buffer);
        if (rc == BZ_OUTBUFF_FULL) {
            capacity *= 2;
            if (capacity > 256ULL * 1024ULL * 1024ULL) break;
        } else {
            break;
        }
    }
#endif
    *outLen = 0;
    return NULL;
}

void lumina_free_buffer(void *ptr) {
    if (ptr) {
        free(ptr);
    }
}
