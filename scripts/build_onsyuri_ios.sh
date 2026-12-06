#!/usr/bin/env bash
set -euo pipefail

# Builds native iOS ARM64 static libraries for:
# - SDL2 (patched for UIWindowScene on iOS 13+ / SwiftUI compatibility)
# - SDL2_image (Apple ImageIO backend)
# - SDL2_ttf (vendored FreeType)
# - SDL2_mixer (built-in stb_vorbis + dr_mp3 + WAV)
# - Lua 5.4
# - OnscripterYuri (upstream C++ engine, Metal via SDL2 Renderer, safe C++ exit unwind)

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="${ROOT_DIR}/.thirdparty_build"
OUT_DIR="${ROOT_DIR}/LuminaVN/Vendor/OnsYuri"
OUT_INC="${OUT_DIR}/include"
OUT_LIB="${OUT_DIR}/lib"

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_MIN="16.0"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

echo "==> Building OnscripterYuri iOS ARM64 dependencies"
echo "    SDK: ${SDK_PATH}"
echo "    OUT: ${OUT_DIR}"

mkdir -p "${WORK_DIR}/src" "${WORK_DIR}/build" "${OUT_INC}" "${OUT_LIB}"

COMMON_CMAKE_ARGS=(
  -G Ninja
  -DCMAKE_SYSTEM_NAME=iOS
  -DCMAKE_OSX_SYSROOT="${SDK_PATH}"
  -DCMAKE_OSX_ARCHITECTURES=arm64
  -DCMAKE_OSX_DEPLOYMENT_TARGET="${IOS_MIN}"
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_INSTALL_PREFIX="${OUT_DIR}"
  -DCMAKE_PREFIX_PATH="${OUT_DIR}"
  -DCMAKE_FIND_ROOT_PATH="${OUT_DIR}"
  -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH
  -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH
  -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH
  -DBUILD_SHARED_LIBS=OFF
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5
)

clone_if_needed() {
  local repo="$1"
  local branch="$2"
  local dest="$3"
  local extra="${4:-}"
  if [ ! -d "${dest}" ]; then
    echo "==> Cloning ${repo} (${branch})"
    git clone --depth 1 --branch "${branch}" ${extra} "${repo}" "${dest}"
  fi
}

# 1. SDL2
clone_if_needed "https://github.com/libsdl-org/SDL.git" "release-2.30.11" "${WORK_DIR}/src/SDL"

# Patch SDL_uikitwindow.m to bind UIWindow to active UIWindowScene (critical for SwiftUI iOS 16-26)
python3 - "${WORK_DIR}/src/SDL/src/video/uikit/SDL_uikitwindow.m" <<'PYEOF'
import sys
p = sys.argv[1]
txt = open(p, encoding='utf-8').read()
marker = 'uiwindow = [[SDL_uikitwindow alloc] initWithFrame:data.uiscreen.bounds];'
patch = '''uiwindow = [[SDL_uikitwindow alloc] initWithFrame:data.uiscreen.bounds];
        if (@available(iOS 13.0, *)) {
            UIWindowScene *activeScene = nil;
            for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                if ([scene isKindOfClass:[UIWindowScene class]]) {
                    UIWindowScene *ws = (UIWindowScene *)scene;
                    if (ws.activationState == UISceneActivationStateForegroundActive) {
                        activeScene = ws;
                        break;
                    }
                    if (!activeScene) activeScene = ws;
                }
            }
            if (activeScene) {
                uiwindow.windowScene = activeScene;
                uiwindow.frame = activeScene.coordinateSpace.bounds;
            }
            uiwindow.windowLevel = UIWindowLevelNormal + 1;
        }'''
if 'activeScene' not in txt:
    assert marker in txt, f"Marker not found in {p}"
    txt = txt.replace(marker, patch, 1)
    open(p, 'w', encoding='utf-8').write(txt)
    print("Patched SDL_uikitwindow.m for UIWindowScene.")
PYEOF

# Patch SDL_coreaudio.m:
# 1) Explicit AVAudioSessionCategoryPlayback must not force DuckOthers
# 2) Use at least 4 AudioQueue buffers (~170ms cushion) instead of 2 to prevent underrun pops
python3 - "${WORK_DIR}/src/SDL/src/audio/coreaudio/SDL_coreaudio.m" <<'PYEOF'
import sys
p = sys.argv[1]
txt = open(p, encoding='utf-8').read()
old_duck = '''        if (category == AVAudioSessionCategoryPlayback ||
            category == AVAudioSessionCategoryPlayAndRecord) {
            options |= AVAudioSessionCategoryOptionDuckOthers;
        }'''
new_duck = '''        if ((category == AVAudioSessionCategoryPlayback && (options & AVAudioSessionCategoryOptionMixWithOthers)) ||
            category == AVAudioSessionCategoryPlayAndRecord) {
            options |= AVAudioSessionCategoryOptionDuckOthers;
        }'''
if 'options & AVAudioSessionCategoryOptionMixWithOthers' not in txt:
    assert old_duck in txt, f"DuckOthers block not found in {p}"
    txt = txt.replace(old_duck, new_duck, 1)

old_nbuf = '    int i, numAudioBuffers = 2;'
new_nbuf = '    int i, numAudioBuffers = 4;'
if new_nbuf not in txt:
    assert old_nbuf in txt, f"numAudioBuffers marker not found in {p}"
    txt = txt.replace(old_nbuf, new_nbuf, 1)

open(p, 'w', encoding='utf-8').write(txt)
print("Patched SDL_coreaudio.m (exclusive playback + 4 AudioQueue buffers).")
PYEOF

# Patch SDL_audiocvt.c so SDL_ResampleAudioStream preserves exact 64-bit fractional phase across chunks
# (Fixes 44100Hz->48000Hz OGG/MP3 streaming BGM crackle/static at Vorbis packet boundaries on iOS CoreAudio)
python3 - "${WORK_DIR}/src/SDL/src/audio/SDL_audiocvt.c" <<'PYEOF'
import sys
p = sys.argv[1]
txt = open(p, encoding='utf-8').read().replace('\r\n', '\n')

if 'SDL_ResampleAudioWithPhase' not in txt:
    old_fn = '''static int SDL_ResampleAudioStream(SDL_AudioStream *stream, const void *_inbuf, const int inbuflen, void *_outbuf, const int outbuflen)
{
    const Uint8 *inbufend = ((const Uint8 *)_inbuf) + inbuflen;
    const float *inbuf = (const float *)_inbuf;
    float *outbuf = (float *)_outbuf;
    const int chans = (int)stream->pre_resample_channels;
    const int inrate = stream->src_rate;
    const int outrate = stream->dst_rate;
    const int paddingsamples = stream->resampler_padding_samples;
    const int paddingbytes = paddingsamples * sizeof(float);
    float *lpadding = (float *)stream->resampler_state;
    const float *rpadding = (const float *)inbufend; /* we set this up so there are valid padding samples at the end of the input buffer. */
    const int cpy = SDL_min(inbuflen, paddingbytes);
    int retval;

    SDL_assert(inbuf != ((const float *)outbuf)); /* SDL_AudioStreamPut() shouldn't allow in-place resamples. */

    retval = SDL_ResampleAudio(chans, inrate, outrate, lpadding, rpadding, inbuf, inbuflen, outbuf, outbuflen);

    /* update our left padding with end of current input, for next run. */
    SDL_memcpy((lpadding + paddingsamples) - (cpy / sizeof(float)), inbufend - cpy, cpy);
    return retval;
}

static void SDL_ResetAudioStreamResampler(SDL_AudioStream *stream)
{
    /* set all the padding to silence. */
    const int len = stream->resampler_padding_samples;
    SDL_memset(stream->resampler_state, '\\0', len * sizeof(float));
}'''

    new_fn = '''static int SDL_ResampleAudioWithPhase(const int chans, const int inrate, const int outrate,
                                      const float *lpadding, const float *rpadding,
                                      const float *inbuf, const int inbuflen,
                                      float *outbuf, const int outbuflen,
                                      Sint64 *phase_io)
{
    const int paddinglen = ResamplerPadding(inrate, outrate);
    const int framelen = chans * (int)sizeof(float);
    const int inframes = inbuflen / framelen;
    const Sint64 total_num = (Sint64)inframes * (Sint64)outrate;
    Sint64 phase = phase_io ? *phase_io : 0;
    int wantedoutframes = 0;
    if (phase < total_num) {
        wantedoutframes = (int)((total_num - phase + inrate - 1) / inrate);
    }
    const int maxoutframes = outbuflen / framelen;
    const int outframes = SDL_min(wantedoutframes, maxoutframes);
    float *dst = outbuf;
    int i, j, chan;

    for (i = 0; i < outframes; i++) {
        const Sint64 num = phase + (Sint64)i * (Sint64)inrate;
        const int srcindex = (int)(num / outrate);
        const int srcfraction = (int)(num % outrate);
        const float interpolation1 = ((float)srcfraction) / ((float)outrate);
        const int filterindex1 = ((Sint32)srcfraction) * RESAMPLER_SAMPLES_PER_ZERO_CROSSING / outrate;
        const float interpolation2 = 1.0f - interpolation1;
        const int filterindex2 = ((Sint32)(outrate - srcfraction)) * RESAMPLER_SAMPLES_PER_ZERO_CROSSING / outrate;

        for (chan = 0; chan < chans; chan++) {
            float outsample = 0.0f;

            for (j = 0; (filterindex1 + (j * RESAMPLER_SAMPLES_PER_ZERO_CROSSING)) < RESAMPLER_FILTER_SIZE; j++) {
                const int filt_ind = filterindex1 + j * RESAMPLER_SAMPLES_PER_ZERO_CROSSING;
                const int srcframe = srcindex - j;
                const float insample = (srcframe < 0) ? lpadding[((paddinglen + srcframe) * chans) + chan] : inbuf[(srcframe * chans) + chan];
                outsample += (float)(insample * (ResamplerFilter[filt_ind] + (interpolation1 * ResamplerFilterDifference[filt_ind])));
            }

            for (j = 0; (filterindex2 + (j * RESAMPLER_SAMPLES_PER_ZERO_CROSSING)) < RESAMPLER_FILTER_SIZE; j++) {
                const int filt_ind = filterindex2 + j * RESAMPLER_SAMPLES_PER_ZERO_CROSSING;
                const int srcframe = srcindex + 1 + j;
                const float insample = (srcframe >= inframes) ? rpadding[((srcframe - inframes) * chans) + chan] : inbuf[(srcframe * chans) + chan];
                outsample += (float)(insample * (ResamplerFilter[filt_ind] + (interpolation2 * ResamplerFilterDifference[filt_ind])));
            }

            *(dst++) = outsample;
        }
    }

    if (phase_io) {
        Sint64 next_phase = phase + (Sint64)outframes * (Sint64)inrate - total_num;
        *phase_io = next_phase < 0 ? 0 : next_phase;
    }

    return outframes * chans * (int)sizeof(float);
}

static int SDL_ResampleAudioStream(SDL_AudioStream *stream, const void *_inbuf, const int inbuflen, void *_outbuf, const int outbuflen)
{
    const Uint8 *inbufend = ((const Uint8 *)_inbuf) + inbuflen;
    const float *inbuf = (const float *)_inbuf;
    float *outbuf = (float *)_outbuf;
    const int chans = (int)stream->pre_resample_channels;
    const int inrate = stream->src_rate;
    const int outrate = stream->dst_rate;
    const int paddingsamples = stream->resampler_padding_samples;
    const int paddingbytes = paddingsamples * (int)sizeof(float);
    const size_t pad_aligned = ((size_t)paddingbytes + 7) & ~(size_t)7;
    float *lpadding = (float *)stream->resampler_state;
    Sint64 *phase_ptr = (Sint64 *)((Uint8 *)stream->resampler_state + pad_aligned);
    const float *rpadding = (const float *)inbufend;
    const int cpy = SDL_min(inbuflen, paddingbytes);
    int retval;

    SDL_assert(inbuf != ((const float *)outbuf));

    retval = SDL_ResampleAudioWithPhase(chans, inrate, outrate, lpadding, rpadding, inbuf, inbuflen, outbuf, outbuflen, phase_ptr);

    if (cpy >= paddingbytes) {
        SDL_memcpy(lpadding, inbufend - paddingbytes, paddingbytes);
    } else if (cpy > 0) {
        SDL_memmove(lpadding, ((Uint8 *)lpadding) + cpy, paddingbytes - cpy);
        SDL_memcpy(((Uint8 *)lpadding) + (paddingbytes - cpy), inbufend - cpy, cpy);
    }
    return retval;
}

static void SDL_ResetAudioStreamResampler(SDL_AudioStream *stream)
{
    const size_t pad_aligned = ((size_t)stream->resampler_padding_samples * sizeof(float) + 7) & ~(size_t)7;
    SDL_memset(stream->resampler_state, '\\0', pad_aligned + sizeof(Sint64));
}'''

    assert old_fn in txt, f"SDL_ResampleAudioStream block not found in {p}"
    txt = txt.replace(old_fn, new_fn, 1)

    old_alloc = 'retval->resampler_state = SDL_calloc(retval->resampler_padding_samples, sizeof(float));'
    new_alloc = 'retval->resampler_state = SDL_calloc(1, (((size_t)retval->resampler_padding_samples * sizeof(float) + 7) & ~(size_t)7) + sizeof(Sint64));'
    assert old_alloc in txt, f"resampler_state alloc not found in {p}"
    txt = txt.replace(old_alloc, new_alloc, 1)

    old_rlen = 'resamplebuflen = ((int)SDL_ceil(frames * stream->rate_incr)) * framesize;'
    new_rlen = 'resamplebuflen = ((int)SDL_ceil(frames * stream->rate_incr) + 2) * framesize;'
    assert old_rlen in txt, f"resamplebuflen marker not found in {p}"
    txt = txt.replace(old_rlen, new_rlen, 1)

    open(p, 'w', encoding='utf-8').write(txt)
    print("Patched SDL_audiocvt.c with phase-continuous SDL_ResampleAudioWithPhase.")
PYEOF

echo "==> Building SDL2..."
cmake -S "${WORK_DIR}/src/SDL" -B "${WORK_DIR}/build/sdl2" \
  "${COMMON_CMAKE_ARGS[@]}" \
  -DSDL_SHARED=OFF \
  -DSDL_STATIC=ON \
  -DSDL_TEST=OFF \
  -DSDL_HIDAPI=OFF
cmake --build "${WORK_DIR}/build/sdl2" -j"${JOBS}"
cmake --install "${WORK_DIR}/build/sdl2"

# 2. SDL2_image (bit-exact stb_image for PNG/JPG + common BMP/GIF/TGA, avoiding ImageIO premultiplied-alpha/ColorSync bugs)
clone_if_needed "https://github.com/libsdl-org/SDL_image.git" "release-2.8.8" "${WORK_DIR}/src/SDL_image"

echo "==> Building SDL2_image (stb_image backend)..."
cmake -S "${WORK_DIR}/src/SDL_image" -B "${WORK_DIR}/build/sdl2_image" \
  "${COMMON_CMAKE_ARGS[@]}" \
  -DSDL2_DIR="${OUT_LIB}/cmake/SDL2" \
  -DSDL2IMAGE_BACKEND_IMAGEIO=OFF \
  -DSDL2IMAGE_BACKEND_STB=ON \
  -DSDL2IMAGE_DEPS_SHARED=OFF \
  -DSDL2IMAGE_AVIF=OFF \
  -DSDL2IMAGE_JXL=OFF \
  -DSDL2IMAGE_TIF=OFF \
  -DSDL2IMAGE_WEBP=OFF \
  -DSDL2IMAGE_SAMPLES=OFF \
  -DSDL2IMAGE_TESTS=OFF
cmake --build "${WORK_DIR}/build/sdl2_image" -j"${JOBS}"
cmake --install "${WORK_DIR}/build/sdl2_image"

# 3. SDL2_ttf (vendored FreeType)
clone_if_needed "https://github.com/libsdl-org/SDL_ttf.git" "release-2.24.0" "${WORK_DIR}/src/SDL_ttf" "--recurse-submodules"

echo "==> Building SDL2_ttf + vendored FreeType..."
cmake -S "${WORK_DIR}/src/SDL_ttf" -B "${WORK_DIR}/build/sdl2_ttf" \
  "${COMMON_CMAKE_ARGS[@]}" \
  -DSDL2_DIR="${OUT_LIB}/cmake/SDL2" \
  -DSDL2TTF_VENDORED=ON \
  -DSDL2TTF_HARFBUZZ=OFF \
  -DSDL2TTF_PLUTOSVG=OFF \
  -DSDL2TTF_SAMPLES=OFF \
  -DFT_DISABLE_PNG=TRUE \
  -DFT_DISABLE_BROTLI=TRUE \
  -DFT_DISABLE_HARFBUZZ=TRUE \
  -DFT_DISABLE_BZIP2=TRUE
cmake --build "${WORK_DIR}/build/sdl2_ttf" -j"${JOBS}"
cmake --install "${WORK_DIR}/build/sdl2_ttf"
# Ensure vendored libfreetype.a is copied into OUT_LIB if install did not place it there
find "${WORK_DIR}/build/sdl2_ttf" -name "libfreetype*.a" -exec cp -f {} "${OUT_LIB}/libfreetype.a" \;

# 4. SDL2_mixer (SDL2 HEAD: libogg + libvorbis/ov_read_float + libopus/opusfile + minimp3 scalar + dr_flac + WAV)
clone_if_needed "https://github.com/libsdl-org/SDL_mixer.git" "SDL2" "${WORK_DIR}/src/SDL_mixer"
git -C "${WORK_DIR}/src/SDL_mixer" submodule update --init --depth 1 external/ogg external/vorbis external/opus external/opusfile

# Patch SDL_mixer:
# 1) mixer.c: Don't hold Mix_LockAudio() across full voice/SE decode for reentrant codecs,
#    and fix checkchunkintegral() frame_width for 32-bit float (AUDIO_F32SYS) chunks!
# 2) utils.c: Support decimal seconds (e.g. LOOPSTART=12.500) in _Mix_ParseTime() so seconds tags
#    are never misparsed as tiny sample counts (which caused 2-3ms buzzing micro-loops!).
# 3) music_ogg.c: Decode Ogg Vorbis directly as native 32-bit float via ov_read_float()
#    (eliminates S16 quantization/clipping & S16->F32 conversion), update section before interleaving,
#    recover cleanly from OV_HOLE, and reject corrupt <0.25s micro-loop tags.
# 4) music_opus.c: Fix upstream loop_end subtraction bug (frames vs bytes), recover from OP_HOLE,
#    and reject <0.25s micro-loop tags.
# 5) music_minimp3.c: Define MINIMP3_NO_SIMD so MP3 uses portable scalar C (no ARM64 NEON glitches).
python3 - \
  "${WORK_DIR}/src/SDL_mixer/src/mixer.c" \
  "${WORK_DIR}/src/SDL_mixer/src/utils.c" \
  "${WORK_DIR}/src/SDL_mixer/src/codecs/music_ogg.c" \
  "${WORK_DIR}/src/SDL_mixer/src/codecs/music_opus.c" \
  "${WORK_DIR}/src/SDL_mixer/src/codecs/music_minimp3.c" <<'PYEOF'
import sys
mixer_p, utils_p, ogg_p, opus_p, mp3_p = sys.argv[1:6]

# 1) mixer.c
mtxt = open(mixer_p, encoding='utf-8').read().replace('\r\n', '\n')
if 'lumina_needs_lock' not in mtxt:
    old_lock = '''    Mix_LockAudio();

    if (interface->Play) {'''
    new_lock = '''    SDL_bool lumina_needs_lock = (interface->api != MIX_MUSIC_OGG &&
                                  interface->api != MIX_MUSIC_OPUS &&
                                  interface->api != MIX_MUSIC_MINIMP3 &&
                                  interface->api != MIX_MUSIC_DRFLAC &&
                                  interface->api != MIX_MUSIC_WAVE);
    if (lumina_needs_lock) {
        Mix_LockAudio();
    }

    if (interface->Play) {'''
    assert old_lock in mtxt, f"Mix_LockAudio marker not found in {mixer_p}"
    mtxt = mtxt.replace(old_lock, new_lock, 1)

    old_unlock = '''    if (music) {
        interface->Delete(music);
    }

    Mix_UnlockAudio();'''
    new_unlock = '''    if (music) {
        interface->Delete(music);
    }

    if (lumina_needs_lock) {
        Mix_UnlockAudio();
    }'''
    assert old_unlock in mtxt, f"Mix_UnlockAudio marker not found in {mixer_p}"
    mtxt = mtxt.replace(old_unlock, new_unlock, 1)

old_chk = '''static int checkchunkintegral(Mix_Chunk *chunk)
{
    int frame_width = 1;

    if ((mixer.format & 0xFF) == 16) frame_width = 2;
    frame_width *= mixer.channels;
    while (chunk->alen % frame_width) chunk->alen--;
    return chunk->alen;
}'''
new_chk = '''static int checkchunkintegral(Mix_Chunk *chunk)
{
    int frame_width = (SDL_AUDIO_BITSIZE(mixer.format) / 8) * mixer.channels;
    if (frame_width < 1) frame_width = 1;
    while (chunk->alen % frame_width) chunk->alen--;
    return chunk->alen;
}'''
if 'SDL_AUDIO_BITSIZE(mixer.format)' not in mtxt:
    assert old_chk in mtxt, f"checkchunkintegral marker not found in {mixer_p}"
    mtxt = mtxt.replace(old_chk, new_chk, 1)
open(mixer_p, 'w', encoding='utf-8').write(mtxt)
print("Patched SDL_mixer mixer.c (non-blocking decode + F32 checkchunkintegral).")

# 2) utils.c
utxt = open(utils_p, encoding='utf-8').read().replace('\r\n', '\n')
old_pt = '''    /* Time is directly expressed as a sample position */
    if (SDL_strchr(time, ':') == NULL) {
        return SDL_strtoll(time, NULL, 10);
    }'''
new_pt = '''    /* Time is directly expressed as a sample position (or decimal seconds if '.' present) */
    if (SDL_strchr(time, ':') == NULL) {
        if (SDL_strchr(time, '.') != NULL) {
            double sec = SDL_atof(time);
            return (sec < 0.0) ? -1 : (Sint64)(sec * (double)samplerate_hz);
        }
        return SDL_strtoll(time, NULL, 10);
    }'''
if "SDL_strchr(time, '.') != NULL" not in utxt:
    assert old_pt in utxt, f"_Mix_ParseTime marker not found in {utils_p}"
    utxt = utxt.replace(old_pt, new_pt, 1)
    open(utils_p, 'w', encoding='utf-8').write(utxt)
    print("Patched SDL_mixer utils.c decimal-second _Mix_ParseTime handling.")

# 3) music_ogg.c (pure float ov_read_float + OV_HOLE recovery + safe loop tags)
otxt = open(ogg_p, encoding='utf-8').read().replace('\r\n', '\n')
if 'ov_read_float' not in otxt:
    old_struct_fn = '    long (*ov_read)(OggVorbis_File *vf,char *buffer,int length, int bigendianp,int word,int sgned,int *bitstream);'
    new_struct_fn = (
        '    long (*ov_read)(OggVorbis_File *vf,char *buffer,int length, int bigendianp,int word,int sgned,int *bitstream);\n'
        '    long (*ov_read_float)(OggVorbis_File *vf,float ***pcm_channels,int samples,int *bitstream);'
    )
    assert old_struct_fn in otxt, f"ov_read struct field not found in {ogg_p}"
    otxt = otxt.replace(old_struct_fn, new_struct_fn, 1)

    old_load_fn = '        FUNCTION_LOADER(ov_read, long (*)(OggVorbis_File *,char *,int,int,int,int,int *))'
    new_load_fn = (
        '        FUNCTION_LOADER(ov_read, long (*)(OggVorbis_File *,char *,int,int,int,int,int *))\n'
        '        FUNCTION_LOADER(ov_read_float, long (*)(OggVorbis_File *,float ***,int,int *))'
    )
    assert old_load_fn in otxt, f"ov_read FUNCTION_LOADER not found in {ogg_p}"
    otxt = otxt.replace(old_load_fn, new_load_fn, 1)

    old_upd = '''    music->stream = SDL_NewAudioStream(AUDIO_S16SYS, (Uint8)vi->channels, (int)vi->rate,
                                       music_spec.format, music_spec.channels, music_spec.freq);
    if (!music->stream) {
        SDL_free(music->buffer);
        music->buffer      = NULL;
        music->buffer_size = 0;
        return -1;
    }

    new_buffer_size = music_spec.samples * (int)sizeof(Sint16) * vi->channels;'''
    new_upd = '''#ifdef OGG_USE_TREMOR
    music->stream = SDL_NewAudioStream(AUDIO_S16SYS, (Uint8)vi->channels, (int)vi->rate,
                                       music_spec.format, music_spec.channels, music_spec.freq);
#else
    music->stream = SDL_NewAudioStream(AUDIO_F32SYS, (Uint8)vi->channels, (int)vi->rate,
                                       music_spec.format, music_spec.channels, music_spec.freq);
#endif
    if (!music->stream) {
        SDL_free(music->buffer);
        music->buffer      = NULL;
        music->buffer_size = 0;
        return -1;
    }

#ifdef OGG_USE_TREMOR
    new_buffer_size = music_spec.samples * (int)sizeof(Sint16) * vi->channels;
#else
    new_buffer_size = music_spec.samples * (int)sizeof(float) * vi->channels;
#endif'''
    assert old_upd in otxt, f"OGG_UpdateSection stream/buffer block not found in {ogg_p}"
    otxt = otxt.replace(old_upd, new_upd, 1)

    old_loop_chk = '''    full_length = vorbis.ov_pcm_total(&music->vf, -1);
    if ((music->loop_end > 0) && (music->loop_end <= full_length) &&
        (music->loop_start < music->loop_end)) {
        music->loop = 1;
    }'''
    new_loop_chk = '''    full_length = vorbis.ov_pcm_total(&music->vf, -1);
    if ((music->loop_end > 0) && (music->loop_end <= full_length) &&
        (music->loop_start < music->loop_end) &&
        ((music->loop_end - music->loop_start) >= (rate / 4))) {
        music->loop = 1;
    }'''
    assert old_loop_chk in otxt, f"OGG loop_end check not found in {ogg_p}"
    otxt = otxt.replace(old_loop_chk, new_loop_chk, 1)

    old_get = '''    section = music->section;
#ifdef OGG_USE_TREMOR
    amount = (int)vorbis.ov_read(&music->vf, music->buffer, music->buffer_size, &section);
#else
    amount = (int)vorbis.ov_read(&music->vf, music->buffer, music->buffer_size, SDL_BYTEORDER == SDL_BIG_ENDIAN, (int)sizeof(Sint16), 1, &section);
#endif
    if (amount < 0) {
        return set_ov_error("ov_read", amount);
    }

    if (section != music->section) {
        music->section = section;
        if (OGG_UpdateSection(music) < 0) {
            return -1;
        }
    }

    remap_channels_vorbis_s16((Sint16 *)music->buffer,
                              amount / (int)sizeof(Sint16),
                              music->vi.channels);

    pcmPos = vorbis.ov_pcm_tell(&music->vf);
    if (music->loop && (music->play_count != 1) && (pcmPos >= music->loop_end)) {
        amount -= (int)((pcmPos - music->loop_end) * music->vi.channels) * (int)sizeof(Sint16);'''
    new_get = '''    section = music->section;
#ifdef OGG_USE_TREMOR
    amount = (int)vorbis.ov_read(&music->vf, music->buffer, music->buffer_size, &section);
    if (amount == OV_HOLE) {
        return 0;
    }
    if (amount < 0) {
        return set_ov_error("ov_read", amount);
    }
    if (section != music->section) {
        music->section = section;
        if (OGG_UpdateSection(music) < 0) {
            return -1;
        }
    }
    remap_channels_vorbis_s16((Sint16 *)music->buffer,
                              amount / (int)sizeof(Sint16),
                              music->vi.channels);
#else
    {
        float **pcm = NULL;
        long samples = vorbis.ov_read_float(&music->vf, &pcm, (int)music_spec.samples, &section);
        if (samples == OV_HOLE) {
            return 0;
        }
        if (samples < 0) {
            return set_ov_error("ov_read_float", (int)samples);
        }
        if (section != music->section) {
            music->section = section;
            if (OGG_UpdateSection(music) < 0) {
                return -1;
            }
        }
        if (samples > 0 && pcm != NULL) {
            int ch = music->vi.channels;
            float *dst = (float *)music->buffer;
            int si, sc;
            for (si = 0; si < (int)samples; ++si) {
                for (sc = 0; sc < ch; ++sc) {
                    dst[si * ch + sc] = pcm[sc][si];
                }
            }
            remap_channels_vorbis_flt(dst, (int)samples * ch, ch);
            amount = (int)samples * ch * (int)sizeof(float);
        } else {
            amount = 0;
        }
    }
#endif

    pcmPos = vorbis.ov_pcm_tell(&music->vf);
    if (music->loop && (music->play_count != 1) && (pcmPos >= music->loop_end)) {
#ifdef OGG_USE_TREMOR
        amount -= (int)((pcmPos - music->loop_end) * music->vi.channels) * (int)sizeof(Sint16);
#else
        amount -= (int)((pcmPos - music->loop_end) * music->vi.channels) * (int)sizeof(float);
#endif'''
    assert old_get in otxt, f"OGG_GetSome read block not found in {ogg_p}"
    otxt = otxt.replace(old_get, new_get, 1)
    open(ogg_p, 'w', encoding='utf-8').write(otxt)
    print("Patched SDL_mixer music_ogg.c (native F32 ov_read_float + OV_HOLE + safe loop guard).")

# 4) music_opus.c
ptxt = open(opus_p, encoding='utf-8').read().replace('\r\n', '\n')
if 'samples == OP_HOLE' not in ptxt:
    old_op_loop_chk = '''    full_length = opus.op_pcm_total(music->of, -1);
    if ((music->loop_end > 0) && (music->loop_end <= full_length) &&
        (music->loop_start < music->loop_end)) {
        music->loop = 1;
    }'''
    new_op_loop_chk = '''    full_length = opus.op_pcm_total(music->of, -1);
    if ((music->loop_end > 0) && (music->loop_end <= full_length) &&
        (music->loop_start < music->loop_end) &&
        ((music->loop_end - music->loop_start) >= 12000)) {
        music->loop = 1;
    }'''
    assert old_op_loop_chk in ptxt, f"OPUS loop_end check not found in {opus_p}"
    ptxt = ptxt.replace(old_op_loop_chk, new_op_loop_chk, 1)

    old_op_read = '''    if (samples < 0) {
        return set_op_error("op_read", samples);
    }'''
    new_op_read = '''    if (samples == OP_HOLE) {
        return 0;
    }
    if (samples < 0) {
        return set_op_error("op_read", samples);
    }'''
    assert old_op_read in ptxt, f"OPUS op_read error block not found in {opus_p}"
    ptxt = ptxt.replace(old_op_read, new_op_read, 1)

    old_op_sub = '        samples -= (int)((pcmPos - music->loop_end) * music->op_info->channel_count) * (int)sizeof(Sint16);'
    new_op_sub = '        samples -= (int)(pcmPos - music->loop_end);'
    assert old_op_sub in ptxt, f"OPUS loop_end subtraction bug not found in {opus_p}"
    ptxt = ptxt.replace(old_op_sub, new_op_sub, 1)
    open(opus_p, 'w', encoding='utf-8').write(ptxt)
    print("Patched SDL_mixer music_opus.c (loop_end units fix + OP_HOLE recovery + safe loop guard).")

# 5) music_minimp3.c (disable ARM64 NEON SIMD -> pure portable scalar C)
m3txt = open(mp3_p, encoding='utf-8').read().replace('\r\n', '\n')
if 'MINIMP3_NO_SIMD' not in m3txt:
    old_m3 = '#define MINIMP3_NO_STDIO'
    new_m3 = '#define MINIMP3_NO_STDIO\n#define MINIMP3_NO_SIMD'
    assert old_m3 in m3txt, f"MINIMP3_NO_STDIO not found in {mp3_p}"
    m3txt = m3txt.replace(old_m3, new_m3, 1)
    open(mp3_p, 'w', encoding='utf-8').write(m3txt)
    print("Patched SDL_mixer music_minimp3.c with MINIMP3_NO_SIMD.")
PYEOF

echo "==> Building SDL2_mixer (libvorbis + libopus + minimp3 + dr_flac + WAV)..."
cmake -S "${WORK_DIR}/src/SDL_mixer" -B "${WORK_DIR}/build/sdl2_mixer" \
  "${COMMON_CMAKE_ARGS[@]}" \
  -DSDL2_DIR="${OUT_LIB}/cmake/SDL2" \
  -DSDL2MIXER_VENDORED=ON \
  -DSDL2MIXER_DEPS_SHARED=OFF \
  -DSDL2MIXER_VORBIS=VORBISFILE \
  -DSDL2MIXER_OPUS=ON \
  -DSDL2MIXER_MP3=ON \
  -DSDL2MIXER_MP3_MINIMP3=ON \
  -DSDL2MIXER_MP3_MPG123=OFF \
  -DSDL2MIXER_FLAC=ON \
  -DSDL2MIXER_FLAC_DRFLAC=ON \
  -DSDL2MIXER_FLAC_LIBFLAC=OFF \
  -DSDL2MIXER_WAVE=ON \
  -DSDL2MIXER_MOD=OFF \
  -DSDL2MIXER_MIDI=OFF \
  -DSDL2MIXER_WAVPACK=OFF \
  -DSDL2MIXER_GME=OFF \
  -DSDL2MIXER_SAMPLES=OFF \
  -DSDL2MIXER_CMD=OFF \
  -DOPUS_DISABLE_INTRINSICS=ON \
  -DOPUS_BUILD_TESTING=OFF \
  -DOPUS_BUILD_PROGRAMS=OFF \
  -DOPUS_BUILD_FRAMEWORK=OFF \
  -DOPUS_INSTALL_PKG_CONFIG_MODULE=OFF \
  -DOPUS_INSTALL_CMAKE_CONFIG_MODULE=OFF \
  -DBUILD_FRAMEWORK=OFF
cmake --build "${WORK_DIR}/build/sdl2_mixer" -j"${JOBS}"
cmake --install "${WORK_DIR}/build/sdl2_mixer"
# Ensure all vendored codec static libraries are present in OUT_LIB
find "${WORK_DIR}/build/sdl2_mixer" -name "lib*.a" -exec cp -f {} "${OUT_LIB}/" \;

# 5. Lua 5.4.7 static library
clone_if_needed "https://github.com/lua/lua.git" "v5.4.7" "${WORK_DIR}/src/lua"

echo "==> Building Lua 5.4.7..."
mkdir -p "${WORK_DIR}/build/lua" "${OUT_INC}/lua"
CC="$(xcrun --sdk iphoneos --find clang)"
CXX="$(xcrun --sdk iphoneos --find clang++)"
AR="$(xcrun --sdk iphoneos --find ar)"
LUA_CFLAGS=(-arch arm64 -isysroot "${SDK_PATH}" -miphoneos-version-min="${IOS_MIN}" -O2 -DLUA_USE_IOS)

LUA_OBJS=()
for cfile in "${WORK_DIR}/src/lua"/*.c; do
  base="$(basename "${cfile}")"
  case "${base}" in
    lua.c|luac.c|onelua.c|ltests.c) continue ;;
  esac
  obj="${WORK_DIR}/build/lua/${base%.c}.o"
  "${CC}" "${LUA_CFLAGS[@]}" -c "${cfile}" -o "${obj}"
  LUA_OBJS+=("${obj}")
done
"${AR}" rcs "${OUT_LIB}/liblua.a" "${LUA_OBJS[@]}"
cp -f "${WORK_DIR}/src/lua"/*.h "${OUT_INC}/lua/"
cat > "${OUT_INC}/lua/lua.hpp" <<'EOF'
extern "C" {
#include "lua.h"
#include "lualib.h"
#include "lauxlib.h"
}
EOF

# 6. OnscripterYuri C++ static library
clone_if_needed "https://github.com/YuriSizuku/OnscripterYuri.git" "master" "${WORK_DIR}/src/OnscripterYuri"

# Create compatibility header (safe C++ exception unwind instead of process exit())
cat > "${WORK_DIR}/build/LuminaOnsCompat.hpp" <<'EOF'
#pragma once
#include <exception>

struct LuminaOnsExitSignal : public std::exception {
    int code;
    explicit LuminaOnsExitSignal(int c) : code(c) {}
    const char *what() const noexcept override { return "LuminaOnsExitSignal"; }
};

inline void lumina_ons_safe_exit(int code) {
    throw LuminaOnsExitSignal(code);
}
EOF

# Patch OnscripterYuri for iOS virtual mouse support, clean font loading, error capture, runtime stretch toggle, and safe exit()
python3 - "${WORK_DIR}/src/OnscripterYuri/src/onsyuri" <<'PYEOF'
import os, re, sys
src_dir = sys.argv[1]

# 0. Replace direct exit(...) calls in OnscripterYuri .cpp files with lumina_ons_safe_exit(...)
for root_d, _, files in os.walk(src_dir):
    for fn in files:
        if not fn.endswith('.cpp') or fn == 'onscripter_main.cpp':
            continue
        fp = os.path.join(root_d, fn)
        txt = open(fp, encoding='utf-8', errors='replace').read()
        patched = re.sub(r'(?<![A-Za-z0-9_.\->])exit\s*\(', 'lumina_ons_safe_exit(', txt)
        if patched != txt:
            open(fp, 'w', encoding='utf-8').write(patched)
            print("Patched safe exit in", fn)

# 0b. Capture utils::printError output into g_lumina_last_error so exact C++ errors surface on iOS
utils_h_path = os.path.join(src_dir, 'Utils.h')
utils_h = open(utils_h_path, encoding='utf-8', errors='replace').read()
if 'g_lumina_last_error' not in utils_h:
    old_ext = 'extern std::string g_stderrpath;'
    new_ext = 'extern std::string g_stderrpath;\nextern std::string g_lumina_last_error;\nextern std::string g_lumina_last_audio_error;\nextern std::string g_lumina_bgm_xray;\nextern unsigned int g_lumina_ch_gen[64];\nextern unsigned int g_lumina_bgm_restarts;'
    assert old_ext in utils_h, "g_stderrpath not found in Utils.h"
    utils_h = utils_h.replace(old_ext, new_ext, 1)

    old_pe = 'inline void printError(const char *format, ...){\n\t\tva_list ap;\n\t\tva_start(ap, format);'
    new_pe = '''inline void printError(const char *format, ...){
\t\tva_list ap;
\t\tva_start(ap, format);
\t\t{
\t\t\tchar lbuf[1024];
\t\t\tva_list ap_cap;
\t\t\tva_copy(ap_cap, ap);
\t\t\tint n = vsnprintf(lbuf, sizeof(lbuf), format, ap_cap);
\t\t\tva_end(ap_cap);
\t\t\tif (n > 0) {
\t\t\t\tg_lumina_last_error.append(lbuf, (size_t)(n < (int)sizeof(lbuf) ? n : (int)sizeof(lbuf) - 1));
\t\t\t\tif (g_lumina_last_error.size() > 1024) {
\t\t\t\t\tg_lumina_last_error.erase(0, g_lumina_last_error.size() - 1024);
\t\t\t\t}
\t\t\t}
\t\t}'''
    # Handle both LF and CRLF in Utils.h safely
    utils_h_lf = utils_h.replace('\r\n', '\n')
    assert old_pe in utils_h_lf, "printError marker not found in Utils.h"
    utils_h_lf = utils_h_lf.replace(old_pe, new_pe, 1)
    open(utils_h_path, 'w', encoding='utf-8').write(utils_h_lf)
    print("Patched Utils.h to capture printError into g_lumina_last_error.")

# 0c. Fix upstream FontInfo.cpp double-use of SDL_RWops with SDL_TRUE, key cache by path+size, and add clearFontCache()
font_h_path = os.path.join(src_dir, 'FontInfo.h')
font_h = open(font_h_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
if 'clearFontCache' not in font_h:
    marker_fh = '    void *openFont( char *font_file, int ratio1, int ratio2 );'
    assert marker_fh in font_h, "openFont decl not found in FontInfo.h"
    font_h = font_h.replace(
        marker_fh,
        marker_fh + '\n    static void clearFontCache();',
        1
    )
    open(font_h_path, 'w', encoding='utf-8').write(font_h)
    print("Patched FontInfo.h with clearFontCache().")

font_cpp_path = os.path.join(src_dir, 'FontInfo.cpp')
font_cpp = open(font_cpp_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
if 'clearFontCache' not in font_cpp:
    old_fc_struct = '''static struct FontContainer{
    FontContainer *next;
    int size;
    TTF_Font *font[2];'''
    new_fc_struct = '''static struct FontContainer{
    FontContainer *next;
    int size;
    char font_name[1024];
    TTF_Font *font[2];'''
    assert old_fc_struct in font_cpp, "FontContainer struct marker not found in FontInfo.cpp"
    font_cpp = font_cpp.replace(old_fc_struct, new_fc_struct, 1)

    old_fc_ctor = '''        size = 0;
        next = NULL;
        font[0] = font[1] = NULL;'''
    new_fc_ctor = '''        size = 0;
        font_name[0] = '\\0';
        next = NULL;
        font[0] = font[1] = NULL;'''
    assert old_fc_ctor in font_cpp, "FontContainer ctor marker not found in FontInfo.cpp"
    font_cpp = font_cpp.replace(old_fc_ctor, new_fc_ctor, 1)

    # Replace FontInfo::openFont completely with a leak-free, double-free-free implementation
    fn_start = font_cpp.find('void *FontInfo::openFont( char *font_file, int ratio1, int ratio2 )')
    fn_end = font_cpp.find('void FontInfo::setTateyokoMode(', fn_start)
    assert fn_start != -1 and fn_end != -1, "openFont bounds not found in FontInfo.cpp"
    replacement_open_font = '''void FontInfo::clearFontCache()
{
    FontContainer *fc = root_font_container.next;
    while (fc) {
        FontContainer *next = fc->next;
        if (fc->font[0]) { TTF_CloseFont(fc->font[0]); fc->font[0] = NULL; }
        if (fc->font[1]) { TTF_CloseFont(fc->font[1]); fc->font[1] = NULL; }
        delete fc;
        fc = next;
    }
    root_font_container.next = NULL;
    cache_font_file = NULL;
    font_cache = NULL;
    font_cache_size = 0;
}

void *FontInfo::openFont( char *font_file, int ratio1, int ratio2 )
{
    if ( font_file == NULL || font_file[0] == '\\0' ) return NULL;

    int font_size;
    if ( font_size_xy[0] < font_size_xy[1] )
        font_size = font_size_xy[0];
    else
        font_size = font_size_xy[1];
    if ( font_size < 1 ) font_size = 1;

    FontContainer *fc = &root_font_container;
    while( fc->next ){
        if ( fc->next->size == font_size &&
             fc->next->font[0] != NULL &&
             strcmp(fc->next->font_name, font_file) == 0 ) break;
        fc = fc->next;
    }
    if ( !fc->next ){
        int pt_size = font_size * ratio1 / ratio2;
        if ( pt_size < 1 ) pt_size = 1;

        bool useFile = (cache_font_file == NULL || font_cache == NULL || strcmp(cache_font_file, font_file) != 0);
        TTF_Font *f0 = NULL;
        TTF_Font *f1 = NULL;
        if (useFile) {
            f0 = TTF_OpenFont(font_file, pt_size);
            if (f0 != NULL) {
                f1 = TTF_OpenFont(font_file, pt_size);
            }
        } else {
            SDL_RWops *rw0 = SDL_RWFromConstMem(font_cache, font_cache_size);
            if (rw0) f0 = TTF_OpenFontRW(rw0, SDL_TRUE, pt_size);
            if (f0 != NULL) {
                SDL_RWops *rw1 = SDL_RWFromConstMem(font_cache, font_cache_size);
                if (rw1) f1 = TTF_OpenFontRW(rw1, SDL_TRUE, pt_size);
            }
        }

        if (f0 == NULL) {
            utils::printError("Open font[0] failed (%s, size=%d): %s\\n", font_file, pt_size, TTF_GetError());
            return NULL;
        }
        if (f1 == NULL) {
            utils::printError("Open font[1] failed (%s, size=%d): %s\\n", font_file, pt_size, TTF_GetError());
            TTF_CloseFont(f0);
            return NULL;
        }
        TTF_SetFontOutline(f1, 1);

        fc->next = new FontContainer();
        fc->next->size = font_size;
        strncpy(fc->next->font_name, font_file, sizeof(fc->next->font_name) - 1);
        fc->next->font_name[sizeof(fc->next->font_name) - 1] = '\\0';
        fc->next->font[0] = f0;
        fc->next->font[1] = f1;
    }

    ttf_font[0] = (void*)fc->next->font[0];
    ttf_font[1] = (void*)fc->next->font[1];

    return fc->next->font;
}

'''
    font_cpp = font_cpp[:fn_start] + replacement_open_font + font_cpp[fn_end:]
    open(font_cpp_path, 'w', encoding='utf-8').write(font_cpp)
    print("Patched FontInfo.cpp with safe independent TTF_OpenFont and clearFontCache().")

# 1. Enable SDL_MOUSEMOTION / SDL_MOUSEBUTTONDOWN / SDL_MOUSEBUTTONUP / SDL_MOUSEWHEEL on iOS,
#    unconditional F10 stretch toggle (with black-bar clear), and SDL_WINDOWEVENT_SIZE_CHANGED
ev_path = os.path.join(src_dir, 'ONScripter_event.cpp')
ev = open(ev_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
old_guard = '#if !defined(ANDROID) && !defined(IOS) && !defined(WINRT)'
new_guard = '#if !defined(ANDROID) && !defined(WINRT)'
if old_guard in ev:
    ev = ev.replace(old_guard, new_guard, 1)
    print("Patched ONScripter_event.cpp to accept mouse/wheel events on iOS.")

old_keyup_hdr = '    if ( event->type == SDL_KEYUP ){'
new_keyup_hdr = '''    if ( event->type == SDL_KEYUP ){
      if (event->keysym.sym == SDLK_F10) {
        stretch_mode = !stretch_mode;
        fullscreen_mode = true;
        calcRenderRect();
        SDL_SetRenderDrawColor(renderer, 0, 0, 0, 255);
        SDL_RenderClear(renderer);
        repaintCommand();
        return false;
      }'''
if 'stretch_mode = !stretch_mode;' not in ev:
    assert old_keyup_hdr in ev, "SDL_KEYUP block not found in ONScripter_event.cpp"
    ev = ev.replace(old_keyup_hdr, new_keyup_hdr, 1)
    print("Patched ONScripter_event.cpp unconditional F10 stretch toggle.")

old_resize = '''              case SDL_WINDOWEVENT_RESIZED:
                  calcRenderRect();
                  repaintCommand();
                  break;'''
new_resize = '''              case SDL_WINDOWEVENT_SIZE_CHANGED:
              case SDL_WINDOWEVENT_RESIZED:
                  calcRenderRect();
                  SDL_SetRenderDrawColor(renderer, 0, 0, 0, 255);
                  SDL_RenderClear(renderer);
                  repaintCommand();
                  break;'''
if 'SDL_WINDOWEVENT_SIZE_CHANGED' not in ev:
    assert old_resize in ev, "SDL_WINDOWEVENT_RESIZED block not found in ONScripter_event.cpp"
    ev = ev.replace(old_resize, new_resize, 1)
    print("Patched ONScripter_event.cpp SDL_WINDOWEVENT_SIZE_CHANGED handling.")

# Guard ONS_MUSIC_EVENT against stale callbacks when new BGM is already playing, and set exact fadein end volume
old_mus_ev = '''    if ( event.type == ONS_MUSIC_EVENT ){
        if ( music_play_loop_flag ||
             (cd_play_loop_flag && !cdaudio_flag ) ){
            stopBGM( true );
            if (music_file_name){
                playSound(music_file_name, SOUND_MUSIC, true);
                Mix_SetMusicPosition( music_loopback_offset );
            }
            else
                playCDAudio();
        }
        else{
            stopBGM( false );
        }
    }'''
new_mus_ev = '''    if ( event.type == ONS_MUSIC_EVENT ){
        if ( Mix_PlayingMusic() ){
            /* Stale ONS_MUSIC_EVENT from prior track while new BGM is actively playing -> ignore */
        }
        else if ( music_play_loop_flag ||
             (cd_play_loop_flag && !cdaudio_flag ) ){
            g_lumina_bgm_restarts++;
            stopBGM( true );
            if (music_file_name){
                playSound(music_file_name, SOUND_MUSIC, true);
                if (music_loopback_offset > 0.0)
                    Mix_SetMusicPosition( music_loopback_offset );
            }
            else
                playCDAudio();
        }
        else{
            stopBGM( false );
        }
    }'''
if 'g_lumina_bgm_restarts++' not in ev:
    assert old_mus_ev in ev, "ONS_MUSIC_EVENT block not found in ONScripter_event.cpp"
    ev = ev.replace(old_mus_ev, new_mus_ev, 1)
    print("Patched ONScripter_event.cpp ONS_MUSIC_EVENT stale-event guard.")

old_fadein_end = '''        } else {
            if (timer_bgmfade_id) SDL_RemoveTimer( timer_bgmfade_id );
            timer_bgmfade_id = 0;
            mp3fadeout_duration_internal = 0;'''
new_fadein_end = '''        } else {
            Mix_VolumeMusic( music_volume * 104 / 100 );
            if (timer_bgmfade_id) SDL_RemoveTimer( timer_bgmfade_id );
            timer_bgmfade_id = 0;
            mp3fadeout_duration_internal = 0;'''
if 'Mix_VolumeMusic( music_volume * 104 / 100 );' not in ev:
    assert old_fadein_end in ev, "BGM_FADEIN completion block not found in ONScripter_event.cpp"
    ev = ev.replace(old_fadein_end, new_fadein_end, 1)
    print("Patched ONScripter_event.cpp BGM_FADEIN completion volume.")

# Guard ONS_CHUNK_EVENT with per-channel generation + !Mix_Playing so stale events never kill new chunks
old_chunk_ev = '''    else if ( event.type == ONS_CHUNK_EVENT ){ // for processing btntim2 and automode correctly
        if ( wave_sample[event.user.code] ){
            Mix_FreeChunk( wave_sample[event.user.code] );
            wave_sample[event.user.code] = NULL;'''
new_chunk_ev = '''    else if ( event.type == ONS_CHUNK_EVENT ){ // for processing btntim2 and automode correctly
        int ch = event.user.code;
        bool gen_match = (ch < 0 || ch >= 64) ? true : ((size_t)event.user.data1 == (size_t)g_lumina_ch_gen[ch]);
        if ( gen_match && ch >= 0 && !Mix_Playing(ch) && wave_sample[ch] ){
            Mix_FreeChunk( wave_sample[ch] );
            wave_sample[ch] = NULL;'''
if 'gen_match' not in ev:
    assert old_chunk_ev in ev, "ONS_CHUNK_EVENT block not found in ONScripter_event.cpp"
    ev = ev.replace(old_chunk_ev, new_chunk_ev, 1)
    print("Patched ONScripter_event.cpp ONS_CHUNK_EVENT generation guard.")

old_wave_cb = '''extern "C" void waveCallback( int channel )
{
    if (!Mix_Playing(channel)) {
        SDL_Event event;
        event.type = ONS_CHUNK_EVENT;
        event.user.code = channel;
        SDL_PushEvent(&event);
    }
}'''
new_wave_cb = '''extern "C" void waveCallback( int channel )
{
    if (!Mix_Playing(channel)) {
        SDL_Event event;
        SDL_zero(event);
        event.type = ONS_CHUNK_EVENT;
        event.user.code = channel;
        event.user.data1 = (channel >= 0 && channel < 64) ? (void *)(size_t)g_lumina_ch_gen[channel] : NULL;
        SDL_PushEvent(&event);
    }
}'''
if 'g_lumina_ch_gen[channel]' not in ev:
    assert old_wave_cb in ev, "waveCallback block not found in ONScripter_event.cpp"
    ev = ev.replace(old_wave_cb, new_wave_cb, 1)
    print("Patched ONScripter_event.cpp waveCallback generation tag.")

open(ev_path, 'w', encoding='utf-8').write(ev)

# 1b. Fix upstream OnscripterYuri playAVI() iOS loop_flag typo, fix playWave halt/free race,
#     add Mix_LoadMUS_RW(freesrc=1), Mix_VolumeMusic headroom, audio error tracking & BGM X-Ray diagnostics
snd_path = os.path.join(src_dir, 'ONScripter_sound.cpp')
snd = open(snd_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
avi_idx = snd.find('ONScripter::playAVI(')
if avi_idx != -1:
    head = snd[:avi_idx]
    tail = snd[avi_idx:].replace('playVideoIOS(absolute_filename, click_flag, loop_flag);', 'playVideoIOS(absolute_filename, click_flag, false);', 1)
    snd = head + tail
    print("Patched ONScripter_sound.cpp playAVI iOS loop_flag typo.")

old_play_load = '''    unsigned char *buffer;

    if (format & SOUND_MUSIC && 
        length == music_buffer_length &&
        music_buffer ){
        buffer = music_buffer;
    }
    else{
        buffer = new(std::nothrow) unsigned char[length];
        if (buffer == NULL){
            utils::printError("failed to load [%s] because file size [%lu] is too large.\\n", filename, length);
            return SOUND_NONE;
        }
        script_h.cBR->getFile( filename, buffer );
    }
    
    if (format & SOUND_MUSIC){
#if SDL_MIXER_MAJOR_VERSION >= 2
        music_info = Mix_LoadMUS_RW( SDL_RWFromMem( buffer, length ), 0);
#else
        music_info = Mix_LoadMUS_RW(SDL_RWFromMem(buffer, length));
#endif
        if (music_info == NULL) {
            utils::printError("can't load music \\"%s\\": %s\\n", filename, Mix_GetError());
        }
        Mix_VolumeMusic( music_volume );
        if ( music_info && Mix_PlayMusic( music_info, (music_play_loop_flag&&music_loopback_offset==0.0)?-1:0 ) == 0 ){
            music_buffer = buffer;
            music_buffer_length = length;
            return SOUND_MUSIC;
        }
        Mix_HookMusicFinished(musicFinishCallback);
    }'''
new_play_load = '''    unsigned char *buffer;
    static std::string s_lumina_mus_name;
    static int s_lumina_mus_loc = BaseReader::ARCHIVE_TYPE_NONE;
    static size_t s_lumina_mus_actual = 0;
    int lumina_loc = BaseReader::ARCHIVE_TYPE_NONE;
    size_t lumina_actual = (size_t)length;

    if ((format & SOUND_MUSIC) &&
        length == music_buffer_length &&
        music_buffer &&
        filename &&
        s_lumina_mus_name == filename ){
        buffer = music_buffer;
        lumina_loc = s_lumina_mus_loc;
        lumina_actual = s_lumina_mus_actual;
    }
    else{
        buffer = new(std::nothrow) unsigned char[length];
        if (buffer == NULL){
            utils::printError("failed to load [%s] because file size [%lu] is too large.\\n", filename, length);
            return SOUND_NONE;
        }
        lumina_actual = script_h.cBR->getFile( filename, buffer, &lumina_loc );
    }
    
    if (format & SOUND_MUSIC){
#if SDL_MIXER_MAJOR_VERSION >= 2
        music_info = Mix_LoadMUS_RW( SDL_RWFromMem( buffer, length ), 1);
#else
        music_info = Mix_LoadMUS_RW(SDL_RWFromMem(buffer, length));
#endif
        if (music_info == NULL) {
            g_lumina_last_audio_error = Mix_GetError();
            utils::printError("can't load music [%s]: %s\\n", filename, Mix_GetError());
        }
        {
            const char *srcTag = (lumina_loc == BaseReader::ARCHIVE_TYPE_NSA) ? "NSA" :
                                 (lumina_loc == BaseReader::ARCHIVE_TYPE_NS2) ? "NS2" :
                                 (lumina_loc == BaseReader::ARCHIVE_TYPE_SAR) ? "SAR" : "Direct";
            const char *mtype = "NONE";
            if (music_info) {
                switch (Mix_GetMusicType(music_info)) {
                    case MUS_OGG: mtype = "OGG"; break;
                    case MUS_OPUS: mtype = "OPUS"; break;
                    case MUS_MP3: mtype = "MP3"; break;
                    case MUS_WAV: mtype = "WAV"; break;
                    case MUS_FLAC: mtype = "FLAC"; break;
                    case MUS_MID: mtype = "MID"; break;
                    case MUS_MOD: mtype = "MOD"; break;
                    default: mtype = "OTHER"; break;
                }
            }
            char hdrDesc[128];
            hdrDesc[0] = '\\0';
            if (length >= 48 && memcmp(buffer, "OggS", 4) == 0) {
                int off = 27 + (int)buffer[26];
                if (off + 28 <= length && buffer[off] == 1 && memcmp(buffer + off + 1, "vorbis", 6) == 0) {
                    int vch = (int)buffer[off + 11];
                    unsigned int vrate = (unsigned int)buffer[off+12] | ((unsigned int)buffer[off+13]<<8) |
                                         ((unsigned int)buffer[off+14]<<16) | ((unsigned int)buffer[off+15]<<24);
                    int vnom = (int)((unsigned int)buffer[off+20] | ((unsigned int)buffer[off+21]<<8) |
                                     ((unsigned int)buffer[off+22]<<16) | ((unsigned int)buffer[off+23]<<24));
                    snprintf(hdrDesc, sizeof(hdrDesc), "Vorbis %uHz %dch %dk", vrate, vch, vnom / 1000);
                } else if (off + 16 <= length && memcmp(buffer + off, "OpusHead", 8) == 0) {
                    int och = (int)buffer[off + 9];
                    unsigned int orate = (unsigned int)buffer[off+12] | ((unsigned int)buffer[off+13]<<8) |
                                         ((unsigned int)buffer[off+14]<<16) | ((unsigned int)buffer[off+15]<<24);
                    snprintf(hdrDesc, sizeof(hdrDesc), "Opus in=%uHz %dch", orate, och);
                } else {
                    snprintf(hdrDesc, sizeof(hdrDesc), "Ogg(off=%d)", off);
                }
            } else if (length >= 36 && memcmp(buffer, "RIFF", 4) == 0 && memcmp(buffer + 8, "WAVE", 4) == 0) {
                unsigned int wfmt = (unsigned int)buffer[20] | ((unsigned int)buffer[21]<<8);
                unsigned int wch = (unsigned int)buffer[22] | ((unsigned int)buffer[23]<<8);
                unsigned int wrate = (unsigned int)buffer[24] | ((unsigned int)buffer[25]<<8) |
                                     ((unsigned int)buffer[26]<<16) | ((unsigned int)buffer[27]<<24);
                unsigned int wbits = (unsigned int)buffer[34] | ((unsigned int)buffer[35]<<8);
                snprintf(hdrDesc, sizeof(hdrDesc), "WAV fmt=%u %uHz %uch %ub", wfmt, wrate, wch, wbits);
            } else if (length >= 4 && (memcmp(buffer, "ID3", 3) == 0 || (buffer[0] == 0xFF && (buffer[1] & 0xE0) == 0xE0))) {
                snprintf(hdrDesc, sizeof(hdrDesc), "MP3/ID3");
            } else {
                snprintf(hdrDesc, sizeof(hdrDesc), "Raw");
            }
            char hexBuf[32];
            int hn = (length < 8) ? (int)length : 8;
            int hp = 0;
            for (int hi = 0; hi < hn; ++hi) {
                hp += snprintf(hexBuf + hp, sizeof(hexBuf) - (size_t)hp, "%02X", (unsigned int)buffer[hi]);
            }
            hexBuf[hp] = '\\0';
            double dur = music_info ? Mix_MusicDuration(music_info) : -1.0;
            double ls = music_info ? Mix_GetMusicLoopStartTime(music_info) : -1.0;
            double le = music_info ? Mix_GetMusicLoopEndTime(music_info) : -1.0;
            char xbuf[320];
            snprintf(xbuf, sizeof(xbuf),
                "type=%s src=%s len=%zu/%ld [%s] dur=%.1fs loop=%.2f..%.2f hex=%s",
                mtype, srcTag, lumina_actual, length, hdrDesc, dur, ls, le, hexBuf);
            g_lumina_bgm_xray = xbuf;
        }
        Mix_VolumeMusic( music_volume * 104 / 100 );
        Mix_HookMusicFinished(NULL);
        int lumina_loops = (music_play_loop_flag && music_loopback_offset == 0.0) ? -1 : 0;
        if ( music_info && Mix_PlayMusic( music_info, lumina_loops ) == 0 ){
            if (music_buffer && music_buffer != buffer) {
                delete[] music_buffer;
            }
            music_buffer = buffer;
            music_buffer_length = length;
            s_lumina_mus_name = filename ? filename : "";
            s_lumina_mus_loc = lumina_loc;
            s_lumina_mus_actual = lumina_actual;
            if (lumina_loops != -1) {
                Mix_HookMusicFinished(musicFinishCallback);
            }
            return SOUND_MUSIC;
        }
        if (music_info) {
            g_lumina_last_audio_error = Mix_GetError();
            utils::printError("Mix_PlayMusic failed [%s]: %s\\n", filename, Mix_GetError());
            Mix_FreeMusic(music_info);
            music_info = NULL;
        }
        if (buffer == music_buffer) {
            music_buffer = NULL;
            music_buffer_length = 0;
            s_lumina_mus_name.clear();
        }
    }'''
if 'g_lumina_bgm_xray' not in snd:
    assert old_play_load in snd, "playSound music block not found in ONScripter_sound.cpp"
    snd = snd.replace(old_play_load, new_play_load, 1)
    print("Patched ONScripter_sound.cpp with Mix_LoadMUS_RW(freesrc=1), headroom, audio error & BGM X-Ray.")

old_play_wave = '''int ONScripter::playWave(Mix_Chunk *chunk, int format, bool loop_flag, int channel)
{
    if (!chunk) return -1;

    Mix_Pause( channel );
    if      (channel == 0)               Mix_Volume( channel, voice_volume * MIX_MAX_VOLUME / 100 );
    else if (channel == MIX_BGM_CHANNEL) Mix_Volume( channel, music_volume * MIX_MAX_VOLUME / 100 );
    else                                 Mix_Volume( channel, se_volume * MIX_MAX_VOLUME / 100 );

    if ( !(format & SOUND_PRELOAD) )
        Mix_PlayChannel( channel, chunk, loop_flag?-1:0 );

    if ( wave_sample[channel] ) Mix_FreeChunk( wave_sample[channel] );
    wave_sample[channel] = chunk;

    return 0;
}'''
new_play_wave = '''int ONScripter::playWave(Mix_Chunk *chunk, int format, bool loop_flag, int channel)
{
    if (!chunk) return -1;

    Mix_HaltChannel( channel );
    if ( wave_sample[channel] ) {
        Mix_FreeChunk( wave_sample[channel] );
        wave_sample[channel] = NULL;
    }
    if (channel >= 0 && channel < 64) {
        g_lumina_ch_gen[channel]++;
    }
    if      (channel == 0)               Mix_Volume( channel, voice_volume * MIX_MAX_VOLUME / 100 );
    else if (channel == MIX_BGM_CHANNEL) Mix_Volume( channel, music_volume * MIX_MAX_VOLUME / 100 );
    else                                 Mix_Volume( channel, se_volume * MIX_MAX_VOLUME / 100 );

    wave_sample[channel] = chunk;
    if ( !(format & SOUND_PRELOAD) )
        Mix_PlayChannel( channel, chunk, loop_flag?-1:0 );

    return 0;
}'''
if 'Mix_HaltChannel( channel );' not in snd:
    assert old_play_wave in snd, "playWave block not found in ONScripter_sound.cpp"
    snd = snd.replace(old_play_wave, new_play_wave, 1)
    print("Patched ONScripter_sound.cpp playWave halt/free order + channel generation counter.")

old_stop_bgm_halt = '''    if ( music_info ){
        ext_music_play_once_flag = true;
        Mix_HaltMusic();
        Mix_FreeMusic( music_info );
        music_info = NULL;
    }

    if ( midi_info ){
        ext_music_play_once_flag = true;
        Mix_HaltMusic();
        Mix_FreeMusic( midi_info );
        midi_info = NULL;
    }

    if ( !continue_flag ){
        setStr( &music_file_name, NULL );
        music_play_loop_flag = false;
        if (music_buffer){
            delete[] music_buffer;
            music_buffer = NULL;
        }'''
new_stop_bgm_halt = '''    if ( music_info ){
        ext_music_play_once_flag = true;
        Mix_HookMusicFinished(NULL);
        Mix_HaltMusic();
        Mix_FreeMusic( music_info );
        music_info = NULL;
        SDL_FlushEvent(SDL_USEREVENT + 1);
    }

    if ( midi_info ){
        ext_music_play_once_flag = true;
        Mix_HookMusicFinished(NULL);
        Mix_HaltMusic();
        Mix_FreeMusic( midi_info );
        midi_info = NULL;
        SDL_FlushEvent(SDL_USEREVENT + 1);
    }

    if ( !continue_flag ){
        g_lumina_bgm_xray.clear();
        g_lumina_bgm_restarts = 0;
        setStr( &music_file_name, NULL );
        music_play_loop_flag = false;
        if (music_buffer){
            delete[] music_buffer;
            music_buffer = NULL;
        }
        music_buffer_length = 0;'''
if 'SDL_FlushEvent(SDL_USEREVENT + 1);' not in snd:
    assert old_stop_bgm_halt in snd, "stopBGM halt/free block not found in ONScripter_sound.cpp"
    snd = snd.replace(old_stop_bgm_halt, new_stop_bgm_halt, 1)
    print("Patched ONScripter_sound.cpp stopBGM to unhook musicFinishCallback, flush ONS_MUSIC_EVENT, and clear buffer len.")
open(snd_path, 'w', encoding='utf-8').write(snd)

# 1b2. Fix Metal swapchain stale-frame readback bug in ofscopyCommand() & bltCommand() (fixes Ever17 double-layer ghosting!)
cmd_path = os.path.join(src_dir, 'ONScripter_command.cpp')
cmd = open(cmd_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
if 'lumina_metal_ofscopy' not in cmd:
    old_ofscpy = '''int ONScripter::ofscopyCommand()
{
    SDL_Surface *tmp_surface = AnimationInfo::alloc32bitSurface(render_view_rect.w, render_view_rect.h, texture_format);
    SDL_LockSurface(tmp_surface);
    SDL_RenderReadPixels(renderer, &render_view_rect, tmp_surface->format->format, tmp_surface->pixels, tmp_surface->pitch);
    SDL_UnlockSurface(tmp_surface);
    resizeSurface( tmp_surface, accumulation_surface );
    SDL_FreeSurface(tmp_surface);

    return RET_CONTINUE;
}'''
    new_ofscpy = '''int ONScripter::ofscopyCommand()
{
#if defined(IOS)
    /* lumina_metal_ofscopy: On iOS Metal (CAMetalLayer), calling SDL_RenderReadPixels()
       after SDL_RenderPresent() acquires a recycled swapchain drawable from 1-2 frames ago
       (MTLLoadActionDontCare), baking stale dialogue boxes/text into bgcopy!
       Because flushDirect() and bltCommand() maintain accumulation_surface at native resolution,
       accumulation_surface is already the exact, up-to-date offscreen screen copy. */
    return RET_CONTINUE;
#else
    SDL_Surface *tmp_surface = AnimationInfo::alloc32bitSurface(render_view_rect.w, render_view_rect.h, texture_format);
    SDL_LockSurface(tmp_surface);
    SDL_RenderReadPixels(renderer, &render_view_rect, tmp_surface->format->format, tmp_surface->pixels, tmp_surface->pitch);
    SDL_UnlockSurface(tmp_surface);
    resizeSurface( tmp_surface, accumulation_surface );
    SDL_FreeSurface(tmp_surface);

    return RET_CONTINUE;
#endif
}'''
    assert old_ofscpy in cmd, "ofscopyCommand block not found in ONScripter_command.cpp"
    cmd = cmd.replace(old_ofscpy, new_ofscpy, 1)

    old_blt = '''        SDL_Rect src_rect = {sx,sy,sw,sh};
        SDL_Rect dst_rect = {dx,dy,dw,dh};

        if (blt_texture == NULL) {'''
    new_blt = '''        SDL_Rect src_rect = {sx,sy,sw,sh};
        SDL_Rect dst_rect = {dx,dy,dw,dh};

#if defined(IOS)
        SDL_SetSurfaceBlendMode(btndef_info.image_surface, SDL_BLENDMODE_NONE);
        if (sw == dw && sh == dh) {
            SDL_BlitSurface(btndef_info.image_surface, &src_rect, accumulation_surface, &dst_rect);
        } else {
            SDL_BlitScaled(btndef_info.image_surface, &src_rect, accumulation_surface, &dst_rect);
        }
        flushDirect(dst_rect, REFRESH_NONE_MODE);
        dirty_rect.clear();
        return RET_CONTINUE;
#endif

        if (blt_texture == NULL) {'''
    assert old_blt in cmd, "bltCommand block not found in ONScripter_command.cpp"
    cmd = cmd.replace(old_blt, new_blt, 1)

    open(cmd_path, 'w', encoding='utf-8').write(cmd)
    print("Patched ONScripter_command.cpp ofscopyCommand & bltCommand for iOS Metal consistency.")

# 1c. Fix rendering layering/alpha bugs in ONScripter_image.cpp and AnimationInfo.cpp
img_path = os.path.join(src_dir, 'ONScripter_image.cpp')
img = open(img_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
old_load_ret = '''    return ret;
}'''
new_load_ret = '''    if (ret) SDL_SetSurfaceBlendMode(ret, SDL_BLENDMODE_NONE);
    return ret;
}'''
if 'SDL_SetSurfaceBlendMode(ret, SDL_BLENDMODE_NONE)' not in img:
    assert old_load_ret in img, "loadImage return marker not found in ONScripter_image.cpp"
    img = img.replace(old_load_ret, new_load_ret, 1)
    print("Patched ONScripter_image.cpp loadImage blend mode.")

old_mask_blend = '    *dst_buffer = mask_rb | mask_g;\\'
new_mask_blend = '    *dst_buffer = mask_rb | mask_g | 0xff000000;\\'
if old_mask_blend in img:
    img = img.replace(old_mask_blend, new_mask_blend, 1)
    print("Patched ONScripter_image.cpp BLEND_PIXEL_MASK opaque alpha.")

old_ab_const = '        *dst_buffer = mask_rb | mask_g;'
new_ab_const = '        *dst_buffer = mask_rb | mask_g | 0xff000000;'
if old_ab_const in img:
    img = img.replace(old_ab_const, new_ab_const, 1)
    print("Patched ONScripter_image.cpp alphaBlendConst32 opaque alpha.")

old_bg_blit = '    SDL_BlitSurface( bg_info.image_surface, &clip, surface, &clip );'
new_bg_blit = '''    if (bg_info.image_surface) {
        SDL_SetSurfaceBlendMode(bg_info.image_surface, SDL_BLENDMODE_NONE);
        SDL_BlitSurface( bg_info.image_surface, &clip, surface, &clip );
    }'''
if 'SDL_SetSurfaceBlendMode(bg_info.image_surface' not in img:
    assert old_bg_blit in img, "bg_info SDL_BlitSurface marker not found in ONScripter_image.cpp"
    img = img.replace(old_bg_blit, new_bg_blit, 1)
    print("Patched ONScripter_image.cpp refreshSurface bg_info blend mode.")
open(img_path, 'w', encoding='utf-8').write(img)

anim_path = os.path.join(src_dir, 'AnimationInfo.cpp')
anim = open(anim_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
old_set_img = '''    image_surface = surface; // deleteSurface() should be called beforehand
    allocImage(surface->w, surface->h, texture_format);'''
new_set_img = '''    SDL_SetSurfaceBlendMode(surface, SDL_BLENDMODE_NONE);
    image_surface = surface; // deleteSurface() should be called beforehand
    allocImage(surface->w, surface->h, texture_format);'''
if 'SDL_SetSurfaceBlendMode(surface, SDL_BLENDMODE_NONE);' not in anim:
    assert old_set_img in anim, "setImage marker not found in AnimationInfo.cpp"
    anim = anim.replace(old_set_img, new_set_img, 1)
    open(anim_path, 'w', encoding='utf-8').write(anim)
    print("Patched AnimationInfo.cpp setImage blend mode.")

# 2. Ensure ONScripter::quit() is idempotent, clears font cache, destroys SDL_Window cleanly,
#    initialize all SDL_mixer codecs, fix non-SIMD shadow alpha + flushDirect rect clipping, and expose Lumina helpers
ons_h_path = os.path.join(src_dir, 'ONScripter.h')
ons_h = open(ons_h_path, encoding='utf-8', errors='replace').read()
if 'luminaGetDiagnostics' not in ons_h:
    target = 'void setFullscreenMode(int mode=0);'
    inject = '''void setFullscreenMode(int mode=0);
    bool lumina_did_quit = false;
    void luminaQuit();
    void luminaGetOutputSize(int *outW, int *outH);
    SDL_Window *luminaGetSDLWindow();
    void luminaGetDiagnostics(char *outBuf, int bufSize);'''
    assert target in ons_h, "void setFullscreenMode(int mode=0); not found in ONScripter.h"
    ons_h = ons_h.replace(target, inject, 1)
    open(ons_h_path, 'w', encoding='utf-8').write(ons_h)
    print("Patched ONScripter.h with public Lumina helper declarations.")

ons_cpp_path = os.path.join(src_dir, 'ONScripter.cpp')
ons_cpp = open(ons_cpp_path, encoding='utf-8', errors='replace').read().replace('\r\n', '\n')
if 'Mix_OpenAudioDevice(' not in ons_cpp:
    old_open_audio = '''void ONScripter::openAudio(int freq)
{
    Mix_CloseAudio();

    if ( Mix_OpenAudio( (freq<0)?44100:freq, MIX_DEFAULT_FORMAT, MIX_DEFAULT_CHANNELS, DEFAULT_AUDIOBUF ) < 0 ){'''
    new_open_audio = '''void ONScripter::openAudio(int freq)
{
    Mix_CloseAudio();
    Mix_Init(MIX_INIT_OGG | MIX_INIT_MP3 | MIX_INIT_OPUS | MIX_INIT_FLAC);

    if ( Mix_OpenAudioDevice( (freq<0)?48000:freq, AUDIO_F32SYS, MIX_DEFAULT_CHANNELS, 2048, NULL, SDL_AUDIO_ALLOW_FREQUENCY_CHANGE ) < 0 ){'''
    assert old_open_audio in ons_cpp, "openAudio marker not found in ONScripter.cpp"
    ons_cpp = ons_cpp.replace(old_open_audio, new_open_audio, 1)

    old_chan_fin = '        Mix_ChannelFinished( waveCallback );'
    new_chan_fin = '        Mix_ChannelFinished( waveCallback );\n        Mix_MasterVolume(108);'
    assert old_chan_fin in ons_cpp, "Mix_ChannelFinished marker not found in ONScripter.cpp"
    ons_cpp = ons_cpp.replace(old_chan_fin, new_chan_fin, 1)
    print("Patched ONScripter.cpp openAudio for native CoreAudio 48kHz F32SYS + codecs + headroom.")

old_shadow_loop = '''            for ( int j=rect.x ; j<rect.x + rect.w ; j++, buf++ ){
                *buf = (((*buf & fmt->Rmask) >> fmt->Rshift) * color[0] >> 8) << fmt->Rshift |
                    (((*buf & fmt->Gmask) >> fmt->Gshift) * color[1] >> 8) << fmt->Gshift |
                    (((*buf & fmt->Bmask) >> fmt->Bshift) * color[2] >> 8) << fmt->Bshift;
            }'''
new_shadow_loop = '''            for ( int j=rect.x ; j<rect.x + rect.w ; j++, buf++ ){
                *buf = (((*buf & fmt->Rmask) >> fmt->Rshift) * color[0] >> 8) << fmt->Rshift |
                    (((*buf & fmt->Gmask) >> fmt->Gshift) * color[1] >> 8) << fmt->Gshift |
                    (((*buf & fmt->Bmask) >> fmt->Bshift) * color[2] >> 8) << fmt->Bshift |
                    fmt->Amask;
            }'''
if old_shadow_loop in ons_cpp:
    ons_cpp = ons_cpp.replace(old_shadow_loop, new_shadow_loop, 1)
    print("Patched ONScripter.cpp shadowTextDisplay non-SIMD opaque alpha.")

old_flush_upd = '''    refreshSurface(accumulation_surface, &rect, refresh_mode);
    SDL_LockSurface(accumulation_surface);
    int offset = accumulation_surface->pitch * rect.y + rect.x * sizeof(ONSBuf);
    if (offset >= 0) // need to check for update texture
    {
        SDL_UpdateTexture(texture, &rect,
            (unsigned char*)accumulation_surface->pixels + offset,
            accumulation_surface->pitch);
    }'''
new_flush_upd = '''    SDL_Rect upd_rect = rect;
    if (AnimationInfo::doClipping(&upd_rect, &screen_rect)) return;
    refreshSurface(accumulation_surface, &upd_rect, refresh_mode);
    SDL_LockSurface(accumulation_surface);
    int offset = accumulation_surface->pitch * upd_rect.y + upd_rect.x * sizeof(ONSBuf);
    if (offset >= 0)
    {
        SDL_UpdateTexture(texture, &upd_rect,
            (unsigned char*)accumulation_surface->pixels + offset,
            accumulation_surface->pitch);
    }'''
if 'SDL_Rect upd_rect = rect;' not in ons_cpp:
    assert old_flush_upd in ons_cpp, "flushDirect SDL_UpdateTexture marker not found in ONScripter.cpp"
    ons_cpp = ons_cpp.replace(old_flush_upd, new_flush_upd, 1)
    print("Patched ONScripter.cpp flushDirect to clip upd_rect before SDL_UpdateTexture.")

if 'luminaGetDiagnostics' not in ons_cpp:
    old_quit_hdr = 'void ONScripter::quit()\n{'
    new_quit_hdr = 'void ONScripter::quit()\n{\n    if (lumina_did_quit) return;\n    lumina_did_quit = true;\n    Mix_HookMusicFinished(NULL);\n    FontInfo::clearFontCache();'
    if old_quit_hdr in ons_cpp:
        ons_cpp = ons_cpp.replace(old_quit_hdr, new_quit_hdr, 1)
    old_quit = '    SDL_DestroyRenderer(renderer);\n    SDL_Quit();'
    new_quit = '''    if (renderer) { SDL_DestroyRenderer(renderer); renderer = NULL; }
    if (window) { SDL_DestroyWindow(window); window = NULL; }
    SDL_Quit();'''
    if old_quit in ons_cpp:
        ons_cpp = ons_cpp.replace(old_quit, new_quit, 1)
    ons_cpp += '''

void ONScripter::luminaQuit() {
    quit();
}

void ONScripter::luminaGetOutputSize(int *outW, int *outH) {
    if (renderer) {
        int rw = 0, rh = 0;
        if (SDL_GetRendererOutputSize(renderer, &rw, &rh) == 0 && rw > 0 && rh > 0) {
            if (outW) *outW = rw;
            if (outH) *outH = rh;
            return;
        }
    }
    if (outW) *outW = device_width > 0 ? device_width : screen_device_width;
    if (outH) *outH = device_height > 0 ? device_height : screen_device_height;
}

SDL_Window *ONScripter::luminaGetSDLWindow() {
    return window;
}

void ONScripter::luminaGetDiagnostics(char *outBuf, int bufSize) {
    if (!outBuf || bufSize <= 0) return;
    int freq = 0, channels = 0;
    Uint16 fmt = 0;
    int opened = Mix_QuerySpec(&freq, &fmt, &channels);
    const char *drv = SDL_GetCurrentAudioDriver();
    char decs[256];
    decs[0] = '\\0';
    int nd = Mix_GetNumMusicDecoders();
    for (int i = 0; i < nd; ++i) {
        const char *name = Mix_GetMusicDecoder(i);
        if (!name) continue;
        if (strlen(decs) + strlen(name) + 3 < sizeof(decs)) {
            if (decs[0]) strcat(decs, ",");
            strcat(decs, name);
        }
    }
    int visSprites = 0;
    for (int i = 0; i < MAX_SPRITE_NUM; ++i) {
        if (sprite_info[i].image_surface && sprite_info[i].visible) visSprites++;
    }
    char actCh[128];
    actCh[0] = '\\0';
    int totalCh = ONS_MIX_CHANNELS + ONS_MIX_EXTRA_CHANNELS;
    for (int i = 0; i < totalCh; ++i) {
        if (Mix_Playing(i)) {
            char nb[16];
            snprintf(nb, sizeof(nb), "%s%d", actCh[0] ? "," : "", i);
            if (strlen(actCh) + strlen(nb) + 1 < sizeof(actCh)) strcat(actCh, nb);
        }
    }
    double mpos = (music_info && Mix_PlayingMusic()) ? Mix_GetMusicPosition(music_info) : -1.0;
    const char *fmtName = SDL_AUDIO_ISFLOAT(fmt) ? "F32" : "S16";
    snprintf(outBuf, (size_t)bufSize,
        "画布: %dx%d -> 输出 %dx%d (视图 %d,%d %dx%d)\\n"
        "渲染状态: BG=%s | 精灵=%d | windowback=%d | eraseWin=%d | 透明框=%d\\n"
        "音频设备: %s (driver=%s, opened=%d, %dHz %s %dch)\\n"
        "音量: BGM=%d SE=%d Voice=%d | MixPlayingMusic=%d\\n"
        "当前BGM: %s\\n"
        "BGM详情: %s | pos=%.1fs | loopOff=%.1fs | restarts=%u | mixVol=%d/%d\\n"
        "活跃通道: %s | loopbgm=%s,%s\\n"
        "音乐解码器: %s\\n"
        "最近音频错误: %s",
        screen_width, screen_height, device_width, device_height,
        render_view_rect.x, render_view_rect.y, render_view_rect.w, render_view_rect.h,
        bg_info.file_name ? bg_info.file_name : "(无)", visSprites,
        windowback_flag ? 1 : 0, erase_text_window_mode, sentence_font.is_transparent ? 1 : 0,
        audio_open_flag ? "已开启" : "未开启", drv ? drv : "none", opened, freq, fmtName, channels,
        music_volume, se_volume, voice_volume, Mix_PlayingMusic(),
        music_file_name ? music_file_name : "(无)",
        g_lumina_bgm_xray.empty() ? "(无)" : g_lumina_bgm_xray.c_str(), mpos, music_loopback_offset,
        g_lumina_bgm_restarts, Mix_VolumeMusic(-1), Mix_MasterVolume(-1),
        actCh[0] ? actCh : "(无)",
        loop_bgm_name[0] ? loop_bgm_name[0] : "-", loop_bgm_name[1] ? loop_bgm_name[1] : "-",
        decs[0] ? decs : "(无)",
        g_lumina_last_audio_error.empty() ? "(无)" : g_lumina_last_audio_error.c_str());
}
'''
    open(ons_cpp_path, 'w', encoding='utf-8').write(ons_cpp)
    print("Patched ONScripter.cpp quit(), audio init, alpha/rect fixes, and Lumina helpers.")
PYEOF

echo "==> Building OnscripterYuri C++ core..."
mkdir -p "${WORK_DIR}/build/onsyuri" "${OUT_INC}/onsyuri"
ONSYURI_SRC="${WORK_DIR}/src/OnscripterYuri/src/onsyuri"

ONSYURI_FILES=(
  AnimationInfo.cpp
  coding2utf16.cpp
  DirectReader.cpp
  DirtyRect.cpp
  FontInfo.cpp
  gbk2utf16.cpp
  LUAHandler.cpp
  NsaReader.cpp
  ONScripter.cpp
  ONScripter_animation.cpp
  ONScripter_command.cpp
  ONScripter_effect.cpp
  ONScripter_effect_breakup.cpp
  ONScripter_event.cpp
  ONScripter_file.cpp
  ONScripter_file2.cpp
  ONScripter_image.cpp
  ONScripter_lut.cpp
  ONScripter_rmenu.cpp
  ONScripter_sound.cpp
  ONScripter_text.cpp
  Parallel.cpp
  resize_image.cpp
  SarReader.cpp
  ScriptHandler.cpp
  ScriptParser.cpp
  ScriptParser_command.cpp
  sjis2utf16.cpp
  builtin_dll/layer_oldmovie.cpp
  builtin_dll/layer_snow.cpp
  builtin_dll/ONScripter_effect_cascade.cpp
  builtin_dll/ONScripter_effect_trig.cpp
)

ONSYURI_CXXFLAGS=(
  -arch arm64
  -isysroot "${SDK_PATH}"
  -miphoneos-version-min="${IOS_MIN}"
  -std=c++14
  -O2
  -fexceptions
  -Wno-deprecated-declarations
  -Wno-invalid-source-encoding
  -Wno-writable-strings
  -DIOS
  -DUTF8_FILESYSTEM
  -DUSE_LUA
  -DUSE_BUILTIN_LAYER_EFFECTS
  -DENABLE_1BYTE_CHAR
  -DSDL_MAIN_HANDLED
  -I"${ONSYURI_SRC}"
  -I"${OUT_INC}"
  -I"${OUT_INC}/SDL2"
  -I"${OUT_INC}/lua"
  -include "${WORK_DIR}/build/LuminaOnsCompat.hpp"
)

ONSYURI_OBJS=()
for rel in "${ONSYURI_FILES[@]}"; do
  safe_name="${rel//\//_}"
  obj="${WORK_DIR}/build/onsyuri/${safe_name%.cpp}.o"
  "${CXX}" "${ONSYURI_CXXFLAGS[@]}" -c "${ONSYURI_SRC}/${rel}" -o "${obj}"
  ONSYURI_OBJS+=("${obj}")
done
"${AR}" rcs "${OUT_LIB}/libonsyuri.a" "${ONSYURI_OBJS[@]}"

# Copy needed headers for OnsYuriBridge.mm
cp -f "${ONSYURI_SRC}"/*.h "${OUT_INC}/onsyuri/"
cp -f "${WORK_DIR}/build/LuminaOnsCompat.hpp" "${OUT_INC}/onsyuri/"

# Remove libSDL2main.a if installed so SwiftUI @main stays the sole entry point
rm -f "${OUT_LIB}/libSDL2main.a"

# Normalize static library names in case CMake appended -static suffixes
normalize_lib() {
  local want="$1"
  local pattern="$2"
  if [ ! -f "${OUT_LIB}/${want}" ]; then
    local found
    found="$(find "${OUT_LIB}" -maxdepth 1 -name "${pattern}" | head -n 1 || true)"
    if [ -n "${found}" ]; then
      cp -f "${found}" "${OUT_LIB}/${want}"
    fi
  fi
}
normalize_lib "libSDL2.a" "libSDL2*.a"
normalize_lib "libSDL2_image.a" "libSDL2_image*.a"
normalize_lib "libSDL2_ttf.a" "libSDL2_ttf*.a"
normalize_lib "libSDL2_mixer.a" "libSDL2_mixer*.a"
normalize_lib "libfreetype.a" "libfreetype*.a"
normalize_lib "libogg.a" "libogg*.a"
normalize_lib "libvorbis.a" "libvorbis.a"
normalize_lib "libvorbisfile.a" "libvorbisfile*.a"
normalize_lib "libopus.a" "libopus.a"
normalize_lib "libopusfile.a" "libopusfile*.a"

echo "==> Successfully built all OnscripterYuri iOS static libraries:"
ls -lh "${OUT_LIB}"/*.a
