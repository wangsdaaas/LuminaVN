#include "TLGDecoder.h"
#include "CompressionBridge.h"
#include <stdlib.h>
#include <string.h>

static uint32_t read_u32_le(const uint8_t *p) {
    return (uint32_t)p[0]
         | ((uint32_t)p[1] << 8)
         | ((uint32_t)p[2] << 16)
         | ((uint32_t)p[3] << 24);
}

bool lumina_is_tlg(const uint8_t *data, size_t len) {
    if (!data || len < 11) return false;
    return memcmp(data, "TLG0.0\0sds\x1a", 11) == 0
        || memcmp(data, "TLG5.0\0raw\x1a", 11) == 0
        || memcmp(data, "TLG6.0\0raw\x1a", 11) == 0;
}

static int tlg5_decompress_slide(
    uint8_t *out,
    size_t outLimit,
    const uint8_t *in,
    size_t inSize,
    uint8_t *text,
    int initialR
) {
    int r = initialR;
    unsigned int flags = 0;
    const uint8_t *inEnd = in + inSize;
    uint8_t *outEnd = out + outLimit;

    while (in < inEnd && out < outEnd) {
        if (((flags >>= 1) & 256) == 0) {
            if (in >= inEnd) break;
            flags = (*in++) | 0xFF00u;
        }
        if (flags & 1) {
            if (in + 2 > inEnd) break;
            int mpos = (int)in[0] | (((int)(in[1] & 0x0F)) << 8);
            int mlen = ((int)(in[1] & 0xF0) >> 4) + 3;
            in += 2;
            if (mlen == 18) {
                if (in >= inEnd) break;
                mlen += (int)(*in++);
            }
            while (mlen-- > 0 && out < outEnd) {
                uint8_t c = text[mpos++ & 4095];
                *out++ = c;
                text[r++ & 4095] = c;
            }
        } else {
            if (in >= inEnd) break;
            uint8_t c = *in++;
            *out++ = c;
            text[r++ & 4095] = c;
        }
    }
    return r & 4095;
}

static uint8_t *decode_tlg5(
    const uint8_t *data,
    size_t len,
    int32_t *outWidth,
    int32_t *outHeight
) {
    if (len < 24) return NULL;
    size_t pos = 11;
    int colors = data[pos++];
    if (colors != 3 && colors != 4) return NULL;

    uint32_t width = read_u32_le(data + pos); pos += 4;
    uint32_t height = read_u32_le(data + pos); pos += 4;
    uint32_t blockheight = read_u32_le(data + pos); pos += 4;

    if (width == 0 || height == 0 || blockheight == 0 || width > 16384 || height > 16384) {
        return NULL;
    }

    uint32_t blockcount = (height - 1) / blockheight + 1;
    if (pos + (size_t)blockcount * 4 > len) return NULL;
    pos += (size_t)blockcount * 4; // skip block sizes table

    size_t pixelBytes = (size_t)width * (size_t)height * 4;
    uint8_t *rgba = (uint8_t *)calloc(1, pixelBytes);
    if (!rgba) return NULL;

    uint8_t text[4096];
    memset(text, 0, sizeof(text));
    int r = 0;

    size_t planeSize = (size_t)width * (size_t)blockheight + 16;
    uint8_t *planes[4] = {NULL, NULL, NULL, NULL};
    for (int c = 0; c < colors; c++) {
        planes[c] = (uint8_t *)calloc(1, planeSize);
        if (!planes[c]) {
            for (int k = 0; k < c; k++) free(planes[k]);
            free(rgba);
            return NULL;
        }
    }

    uint8_t *prevLine = (uint8_t *)calloc(1, (size_t)width * 4);
    if (!prevLine) {
        for (int c = 0; c < colors; c++) free(planes[c]);
        free(rgba);
        return NULL;
    }

    for (uint32_t yBlk = 0; yBlk < height; yBlk += blockheight) {
        uint32_t linesInBlock = (yBlk + blockheight > height) ? (height - yBlk) : blockheight;
        size_t expectedPlaneBytes = (size_t)width * (size_t)linesInBlock;

        for (int c = 0; c < colors; c++) {
            if (pos + 5 > len) goto cleanup_fail;
            uint8_t mark = data[pos++];
            uint32_t size = read_u32_le(data + pos); pos += 4;
            if (pos + size > len) goto cleanup_fail;

            if (mark == 0) {
                r = tlg5_decompress_slide(planes[c], expectedPlaneBytes, data + pos, size, text, r);
            } else {
                size_t copyLen = size < expectedPlaneBytes ? size : expectedPlaneBytes;
                memcpy(planes[c], data + pos, copyLen);
            }
            pos += size;
        }

        for (uint32_t ly = 0; ly < linesInBlock; ly++) {
            uint32_t y = yBlk + ly;
            uint8_t *dst = rgba + (size_t)y * (size_t)width * 4;
            const uint8_t *pB = planes[0] + (size_t)ly * width;
            const uint8_t *pG = planes[1] + (size_t)ly * width;
            const uint8_t *pR = planes[2] + (size_t)ly * width;
            const uint8_t *pA = (colors == 4) ? (planes[3] + (size_t)ly * width) : NULL;

            uint8_t pr = 0, pg = 0, pb = 0, pa = 0;
            for (uint32_t x = 0; x < width; x++) {
                uint8_t g = pG[x];
                uint8_t b = (uint8_t)(pB[x] + g);
                uint8_t rCh = (uint8_t)(pR[x] + g);
                pr = (uint8_t)(pr + rCh);
                pg = (uint8_t)(pg + g);
                pb = (uint8_t)(pb + b);

                uint8_t outR = (uint8_t)(prevLine[x * 4 + 0] + pr);
                uint8_t outG = (uint8_t)(prevLine[x * 4 + 1] + pg);
                uint8_t outB = (uint8_t)(prevLine[x * 4 + 2] + pb);
                uint8_t outA = 255;
                if (pA) {
                    pa = (uint8_t)(pa + pA[x]);
                    outA = (uint8_t)(prevLine[x * 4 + 3] + pa);
                }
                dst[x * 4 + 0] = outR;
                dst[x * 4 + 1] = outG;
                dst[x * 4 + 2] = outB;
                dst[x * 4 + 3] = outA;
            }
            memcpy(prevLine, dst, (size_t)width * 4);
        }
    }

    free(prevLine);
    for (int c = 0; c < colors; c++) free(planes[c]);
    *outWidth = (int32_t)width;
    *outHeight = (int32_t)height;
    return rgba;

cleanup_fail:
    free(prevLine);
    for (int c = 0; c < colors; c++) free(planes[c]);
    free(rgba);
    return NULL;
}

/* ==================== TLG6 Decoder ==================== */

#define TLG6_W_BLOCK_SIZE 8
#define TLG6_H_BLOCK_SIZE 8
#define TLG6_GOLOMB_N_COUNT 4
#define TLG6_LEADING_ZERO_TABLE_BITS 12
#define TLG6_LEADING_ZERO_TABLE_SIZE (1 << TLG6_LEADING_ZERO_TABLE_BITS)

static uint8_t tlg6_leading_zero_table[TLG6_LEADING_ZERO_TABLE_SIZE];
static int8_t tlg6_golomb_bit_length_table[TLG6_GOLOMB_N_COUNT * 2 * 128][TLG6_GOLOMB_N_COUNT];
static bool tlg6_tables_ready = false;

static void tlg6_init_tables(void) {
    if (tlg6_tables_ready) return;

    for (int i = 0; i < TLG6_LEADING_ZERO_TABLE_SIZE; i++) {
        int cnt = 0;
        int j = 1;
        while (j != TLG6_LEADING_ZERO_TABLE_SIZE && !(i & j)) {
            j <<= 1;
            cnt++;
        }
        cnt++;
        if (j == TLG6_LEADING_ZERO_TABLE_SIZE) cnt = 0;
        tlg6_leading_zero_table[i] = (uint8_t)cnt;
    }

    static const short compressed[TLG6_GOLOMB_N_COUNT][9] = {
        {3, 7, 15, 27, 63, 108, 223, 448, 130},
        {3, 5, 13, 24, 51, 95, 192, 384, 257},
        {2, 5, 12, 21, 39, 86, 155, 320, 384},
        {2, 3, 9, 18, 33, 61, 129, 258, 511},
    };

    for (int n = 0; n < TLG6_GOLOMB_N_COUNT; n++) {
        int a = 0;
        for (int i = 0; i < 9; i++) {
            for (int j = 0; j < compressed[n][i]; j++) {
                if (a < TLG6_GOLOMB_N_COUNT * 2 * 128) {
                    tlg6_golomb_bit_length_table[a++][n] = (int8_t)i;
                }
            }
        }
    }

    tlg6_tables_ready = true;
}

static void tlg6_decode_golomb_values(
    int8_t *pixelbuf,
    int pixelCount,
    const uint8_t *bitPool,
    size_t bitPoolSize,
    bool isFirst
) {
    int n = TLG6_GOLOMB_N_COUNT - 1;
    int a = 0;
    int bitPos = 1;
    bool zero = (bitPoolSize > 0) ? ((bitPool[0] & 1) == 0) : true;
    const uint8_t *bp = bitPool;
    const uint8_t *bpEnd = bitPool + bitPoolSize;
    int8_t *limit = pixelbuf + pixelCount * 4;

    while (pixelbuf < limit) {
        int count;
        {
            uint32_t t = 0;
            if (bp + 4 <= bpEnd) {
                t = read_u32_le(bp) >> bitPos;
            } else {
                uint8_t tmp[4] = {0, 0, 0, 0};
                size_t rem = (bp < bpEnd) ? (size_t)(bpEnd - bp) : 0;
                if (rem > 4) rem = 4;
                if (rem > 0) memcpy(tmp, bp, rem);
                t = read_u32_le(tmp) >> bitPos;
            }
            int b = tlg6_leading_zero_table[t & (TLG6_LEADING_ZERO_TABLE_SIZE - 1)];
            int bitCount = b;
            while (!b) {
                bitCount += TLG6_LEADING_ZERO_TABLE_BITS;
                bitPos += TLG6_LEADING_ZERO_TABLE_BITS;
                bp += bitPos >> 3;
                bitPos &= 7;
                if (bp >= bpEnd) break;
                uint32_t t2 = 0;
                if (bp + 4 <= bpEnd) {
                    t2 = read_u32_le(bp) >> bitPos;
                } else {
                    uint8_t tmp[4] = {0, 0, 0, 0};
                    size_t rem = (size_t)(bpEnd - bp);
                    if (rem > 4) rem = 4;
                    memcpy(tmp, bp, rem);
                    t2 = read_u32_le(tmp) >> bitPos;
                }
                b = tlg6_leading_zero_table[t2 & (TLG6_LEADING_ZERO_TABLE_SIZE - 1)];
                bitCount += b;
                if (bitCount > 24) break;
            }
            bitPos += b;
            bp += bitPos >> 3;
            bitPos &= 7;

            bitCount--;
            count = 1 << bitCount;
            if (bitCount > 0) {
                uint32_t t3 = 0;
                if (bp + 4 <= bpEnd) {
                    t3 = read_u32_le(bp) >> bitPos;
                } else if (bp < bpEnd) {
                    uint8_t tmp[4] = {0, 0, 0, 0};
                    size_t rem = (size_t)(bpEnd - bp);
                    if (rem > 4) rem = 4;
                    memcpy(tmp, bp, rem);
                    t3 = read_u32_le(tmp) >> bitPos;
                }
                count += (int)(t3 & ((1u << bitCount) - 1u));
                bitPos += bitCount;
                bp += bitPos >> 3;
                bitPos &= 7;
            }
        }

        if (zero) {
            if (isFirst) {
                for (int i = 0; i < count && pixelbuf < limit; i++) {
                    *(uint32_t *)pixelbuf = 0;
                    pixelbuf += 4;
                }
            } else {
                pixelbuf += count * 4;
            }
        } else {
            for (int i = 0; i < count && pixelbuf < limit; i++) {
                int bitCount;
                int b;
                uint32_t t = 0;
                if (bp + 4 <= bpEnd) {
                    t = read_u32_le(bp) >> bitPos;
                } else if (bp < bpEnd) {
                    uint8_t tmp[4] = {0, 0, 0, 0};
                    size_t rem = (size_t)(bpEnd - bp);
                    if (rem > 4) rem = 4;
                    memcpy(tmp, bp, rem);
                    t = read_u32_le(tmp) >> bitPos;
                }
                if (t) {
                    b = tlg6_leading_zero_table[t & (TLG6_LEADING_ZERO_TABLE_SIZE - 1)];
                    bitCount = b;
                    while (!b) {
                        bitCount += TLG6_LEADING_ZERO_TABLE_BITS;
                        bitPos += TLG6_LEADING_ZERO_TABLE_BITS;
                        bp += bitPos >> 3;
                        bitPos &= 7;
                        if (bp >= bpEnd) break;
                        uint32_t t2 = 0;
                        if (bp + 4 <= bpEnd) {
                            t2 = read_u32_le(bp) >> bitPos;
                        } else {
                            uint8_t tmp[4] = {0, 0, 0, 0};
                            size_t rem = (size_t)(bpEnd - bp);
                            if (rem > 4) rem = 4;
                            memcpy(tmp, bp, rem);
                            t2 = read_u32_le(tmp) >> bitPos;
                        }
                        b = tlg6_leading_zero_table[t2 & (TLG6_LEADING_ZERO_TABLE_SIZE - 1)];
                        bitCount += b;
                        if (bitCount > 24) break;
                    }
                    bitCount--;
                } else {
                    bp += 5;
                    bitCount = (bp - 1 < bpEnd) ? bp[-1] : 0;
                    bitPos = 0;
                    t = (bp + 4 <= bpEnd) ? read_u32_le(bp) : 0;
                    b = 0;
                }

                int idx = (a < TLG6_GOLOMB_N_COUNT * 2 * 128) ? a : (TLG6_GOLOMB_N_COUNT * 2 * 128 - 1);
                int k = tlg6_golomb_bit_length_table[idx][n];
                int v = (bitCount << k) + (int)((t >> b) & ((1u << k) - 1u));
                int sign = (v & 1) - 1;
                v >>= 1;
                a += v;
                int8_t val = (int8_t)(((v ^ sign) + sign + 1));
                if (isFirst) {
                    *(uint32_t *)pixelbuf = (uint8_t)val;
                } else {
                    *pixelbuf = val;
                }
                pixelbuf += 4;

                bitPos += b + k;
                bp += bitPos >> 3;
                bitPos &= 7;

                if (--n < 0) {
                    a >>= 1;
                    n = TLG6_GOLOMB_N_COUNT - 1;
                }
            }
        }
        zero = !zero;
    }
}

static inline uint32_t make_gt_mask(uint32_t a, uint32_t b) {
    uint32_t tmp2 = ~b;
    uint32_t tmp = ((a & tmp2) + (((a ^ tmp2) >> 1) & 0x7F7F7F7Fu)) & 0x80808080u;
    tmp = ((tmp >> 7) + 0x7F7F7F7Fu) ^ 0x7F7F7F7Fu;
    return tmp;
}

static inline uint32_t packed_bytes_add(uint32_t a, uint32_t b) {
    uint32_t tmp = ((((a & b) << 1) + ((a ^ b) & 0xFEFEFEFEu)) & 0x01010100u);
    return a + b - tmp;
}

static inline uint32_t med2(uint32_t a, uint32_t b, uint32_t c) {
    uint32_t aa_gt_bb = make_gt_mask(a, b);
    uint32_t a_xor_b_and_aa_gt_bb = ((a ^ b) & aa_gt_bb);
    uint32_t aa = a_xor_b_and_aa_gt_bb ^ a;
    uint32_t bb = a_xor_b_and_aa_gt_bb ^ b;
    uint32_t n = make_gt_mask(c, bb);
    uint32_t nn = make_gt_mask(aa, c);
    uint32_t m = ~(n | nn);
    return (n & aa) | (nn & bb) | ((bb & m) - (c & m) + (aa & m));
}

static inline uint32_t med(uint32_t a, uint32_t b, uint32_t c, uint32_t v) {
    return packed_bytes_add(med2(a, b, c), v);
}

static inline uint32_t avg(uint32_t a, uint32_t b, uint32_t c, uint32_t v) {
    (void)c;
    return packed_bytes_add((a & b) + (((a ^ b) & 0xFEFEFEFEu) >> 1) + ((a ^ b) & 0x01010101u), v);
}

static inline uint32_t tlg6_color_transform(uint32_t v, int filter) {
    uint8_t b = (uint8_t)(v & 0xFF);
    uint8_t g = (uint8_t)((v >> 8) & 0xFF);
    uint8_t r = (uint8_t)((v >> 16) & 0xFF);
    uint8_t a = (uint8_t)((v >> 24) & 0xFF);

    switch (filter) {
        case 0: break;
        case 1: r += g; b += g; break;
        case 2: g += b; r += g; break;
        case 3: g += r; b += g; break;
        case 4: b += r; g += b; r += g; break;
        case 5: b += r; g += b; break;
        case 6: b += g; break;
        case 7: g += b; break;
        case 8: r += g; break;
        case 9: r += b; g += r; b += g; break;
        case 10: b += r; g += r; break;
        case 11: r += b; g += b; break;
        case 12: r += b; g += r; break;
        case 13: b += g; r += b; g += r; break;
        case 14: g += r; b += g; r += b; break;
        case 15: g += (b << 1); r += (b << 1); break;
        default: break;
    }
    return (uint32_t)b | ((uint32_t)g << 8) | ((uint32_t)r << 16) | ((uint32_t)a << 24);
}

static uint8_t *decode_tlg6(
    const uint8_t *data,
    size_t len,
    int32_t *outWidth,
    int32_t *outHeight
) {
    tlg6_init_tables();
    if (len < 31) return NULL;
    size_t pos = 11;

    uint8_t colors = data[pos++];
    if (colors != 1 && colors != 3 && colors != 4) return NULL;
    uint8_t dataFlag = data[pos++];
    uint8_t colorType = data[pos++];
    uint8_t extGolomb = data[pos++];
    if (dataFlag != 0 || colorType != 0 || extGolomb != 0) return NULL;

    uint32_t width = read_u32_le(data + pos); pos += 4;
    uint32_t height = read_u32_le(data + pos); pos += 4;
    uint32_t maxBitLength = read_u32_le(data + pos); pos += 4;
    (void)maxBitLength;

    if (width == 0 || height == 0 || width > 16384 || height > 16384) return NULL;

    uint32_t xBlockCount = (width - 1) / TLG6_W_BLOCK_SIZE + 1;
    uint32_t yBlockCount = (height - 1) / TLG6_H_BLOCK_SIZE + 1;
    uint32_t mainCount = width / TLG6_W_BLOCK_SIZE;
    uint32_t fraction = width - mainCount * TLG6_W_BLOCK_SIZE;

    if (pos + 4 > len) return NULL;
    uint32_t filterLength = read_u32_le(data + pos); pos += 4;
    if (pos + filterLength > len) return NULL;

    size_t filterTypesSize = (size_t)xBlockCount * (size_t)yBlockCount;
    uint8_t *filterTypes = (uint8_t *)calloc(1, filterTypesSize + 16);
    if (!filterTypes) return NULL;

    // Initialize TLG6 LZSS dictionary
    uint8_t lzssDict[4096];
    uint8_t *dp = lzssDict;
    for (int i = 0; i < 32; i++) {
        for (int j = 0; j < 16; j++) {
            for (int k = 0; k < 4; k++) *dp++ = (uint8_t)i;
            for (int k = 0; k < 4; k++) *dp++ = (uint8_t)j;
        }
    }
    tlg6_init_tables();
    tlg5_decompress_slide(filterTypes, filterTypesSize, data + pos, filterLength, lzssDict, 0);
    pos += filterLength;

    size_t pixelBufLen = (size_t)width * TLG6_H_BLOCK_SIZE;
    uint32_t *pixelBuf = (uint32_t *)calloc(pixelBufLen + 16, sizeof(uint32_t));
    uint32_t *prevLine = (uint32_t *)calloc(width + 8, sizeof(uint32_t));
    uint32_t *curLine = (uint32_t *)calloc(width + 8, sizeof(uint32_t));
    uint8_t *rgba = (uint8_t *)calloc(1, (size_t)width * (size_t)height * 4);

    if (!pixelBuf || !prevLine || !curLine || !rgba) {
        free(filterTypes);
        free(pixelBuf);
        free(prevLine);
        free(curLine);
        free(rgba);
        return NULL;
    }

    uint32_t initColor = (colors == 3) ? 0xFF000000u : 0x00000000u;
    for (uint32_t x = 0; x < width; x++) prevLine[x] = initColor;

    for (uint32_t y = 0; y < height; y += TLG6_H_BLOCK_SIZE) {
        uint32_t ylim = (y + TLG6_H_BLOCK_SIZE > height) ? height : (y + TLG6_H_BLOCK_SIZE);
        int pixelCount = (int)((ylim - y) * width);

        for (uint8_t c = 0; c < colors; c++) {
            if (pos + 4 > len) goto tlg6_fail;
            uint32_t bitLen = read_u32_le(data + pos); pos += 4;
            int method = (int)((bitLen >> 30) & 3);
            bitLen &= 0x3FFFFFFFu;
            size_t byteLen = (bitLen + 7) / 8;
            if (pos + byteLen > len) goto tlg6_fail;

            if (method == 0) {
                tlg6_decode_golomb_values(
                    ((int8_t *)pixelBuf) + c,
                    pixelCount,
                    data + pos,
                    byteLen,
                    c == 0
                );
            } else {
                goto tlg6_fail;
            }
            pos += byteLen;
        }

        const uint8_t *ft = filterTypes + (size_t)(y / TLG6_H_BLOCK_SIZE) * xBlockCount;
        bool skipTypes = (y / TLG6_H_BLOCK_SIZE) & 1;

        for (uint32_t yy = y; yy < ylim; yy++) {
            int dir = (yy & 1) ^ 1;
            int oddSkip = (int)(((ylim - yy - 1) - (yy - y)));
            if (mainCount) {
                int start = ((width < TLG6_W_BLOCK_SIZE) ? (int)width : TLG6_W_BLOCK_SIZE) * (int)(yy - y);
                // Decode line generic
                uint32_t u = 0, up = 0;
                int step = dir ? 1 : -1;
                int blockIdx = dir ? 0 : (int)xBlockCount - 1;
                int x = dir ? 0 : (int)width - 1;

                if (!dir) {
                    start += (int)width - 1;
                }

                // Step through each 8-pixel block
                int p = dir ? 0 : (int)width - 1;
                int bw = 0;
                if (dir) {
                    for (uint32_t bx = 0; bx < xBlockCount; bx++) {
                        int w = (bx == xBlockCount - 1 && fraction > 0) ? (int)fraction : TLG6_W_BLOCK_SIZE;
                        uint8_t f = ft[bx];
                        int predictor = f & 1;
                        int colorFilter = (f >> 1) & 0x0F;
                        int idxBase = (int)((yy - y) * width + bx * TLG6_W_BLOCK_SIZE);
                        for (int i = 0; i < w; i++) {
                            int px = (int)(bx * TLG6_W_BLOCK_SIZE) + i;
                            uint32_t val = tlg6_color_transform(pixelBuf[idxBase + i], colorFilter);
                            uint32_t a = (px > 0) ? curLine[px - 1] : initColor;
                            uint32_t b = prevLine[px];
                            uint32_t c = (px > 0) ? prevLine[px - 1] : initColor;
                            curLine[px] = (predictor == 0) ? med(a, b, c, val) : avg(a, b, c, val);
                        }
                    }
                } else {
                    for (int bx = (int)xBlockCount - 1; bx >= 0; bx--) {
                        int w = ((uint32_t)bx == xBlockCount - 1 && fraction > 0) ? (int)fraction : TLG6_W_BLOCK_SIZE;
                        uint8_t f = ft[bx];
                        int predictor = f & 1;
                        int colorFilter = (f >> 1) & 0x0F;
                        int idxBase = (int)((yy - y) * width + (uint32_t)bx * TLG6_W_BLOCK_SIZE);
                        for (int i = w - 1; i >= 0; i--) {
                            int px = bx * TLG6_W_BLOCK_SIZE + i;
                            uint32_t val = tlg6_color_transform(pixelBuf[idxBase + i], colorFilter);
                            uint32_t a = (px + 1 < (int)width) ? curLine[px + 1] : initColor;
                            uint32_t b = prevLine[px];
                            uint32_t c = (px + 1 < (int)width) ? prevLine[px + 1] : initColor;
                            curLine[px] = (predictor == 0) ? med(a, b, c, val) : avg(a, b, c, val);
                        }
                    }
                }
                (void)u; (void)up; (void)step; (void)blockIdx; (void)x; (void)p; (void)bw; (void)start; (void)oddSkip; (void)skipTypes;
            } else {
                // Width < 8 edge case
                uint8_t f = ft[0];
                int predictor = f & 1;
                int colorFilter = (f >> 1) & 0x0F;
                int idxBase = (int)((yy - y) * width);
                for (uint32_t px = 0; px < width; px++) {
                    uint32_t val = tlg6_color_transform(pixelBuf[idxBase + px], colorFilter);
                    uint32_t a = (px > 0) ? curLine[px - 1] : initColor;
                    uint32_t b = prevLine[px];
                    uint32_t c = (px > 0) ? prevLine[px - 1] : initColor;
                    curLine[px] = (predictor == 0) ? med(a, b, c, val) : avg(a, b, c, val);
                }
            }

            // Write BGRA/Gray to RGBA output
            uint8_t *dst = rgba + (size_t)yy * (size_t)width * 4;
            for (uint32_t x = 0; x < width; x++) {
                uint32_t px = curLine[x];
                if (colors == 1) {
                    uint8_t g = (uint8_t)(px & 0xFF);
                    dst[x * 4 + 0] = g;
                    dst[x * 4 + 1] = g;
                    dst[x * 4 + 2] = g;
                    dst[x * 4 + 3] = 255;
                } else {
                    dst[x * 4 + 0] = (uint8_t)((px >> 16) & 0xFF); // R
                    dst[x * 4 + 1] = (uint8_t)((px >> 8) & 0xFF);  // G
                    dst[x * 4 + 2] = (uint8_t)(px & 0xFF);         // B
                    dst[x * 4 + 3] = (colors == 4) ? (uint8_t)((px >> 24) & 0xFF) : 255;
                }
            }
            memcpy(prevLine, curLine, (size_t)width * sizeof(uint32_t));
        }
    }

    free(filterTypes);
    free(pixelBuf);
    free(prevLine);
    free(curLine);
    *outWidth = (int32_t)width;
    *outHeight = (int32_t)height;
    return rgba;

tlg6_fail:
    free(filterTypes);
    free(pixelBuf);
    free(prevLine);
    free(curLine);
    free(rgba);
    return NULL;
}

uint8_t *lumina_tlg_decode_rgba(
    const uint8_t *data,
    size_t len,
    int32_t *outWidth,
    int32_t *outHeight
) {
    if (!data || len < 11 || !outWidth || !outHeight) return NULL;

    // Unwrap TLG0.0 sds container if present
    if (memcmp(data, "TLG0.0\0sds\x1a", 11) == 0) {
        if (len < 15) return NULL;
        uint32_t rawLen = read_u32_le(data + 11);
        if (15 + (size_t)rawLen > len) return NULL;
        data += 15;
        len = rawLen;
    }

    if (len >= 11 && memcmp(data, "TLG5.0\0raw\x1a", 11) == 0) {
        return decode_tlg5(data, len, outWidth, outHeight);
    }
    if (len >= 11 && memcmp(data, "TLG6.0\0raw\x1a", 11) == 0) {
        return decode_tlg6(data, len, outWidth, outHeight);
    }
    return NULL;
}
