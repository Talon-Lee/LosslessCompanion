#!/bin/bash
# FFmpeg n8.1.4 with nothing but the lossless and common lossy decoders, as static libraries. usage: ffmpeg.sh linux|win64
# Fetches the source on the first run. Everything goes into native/ffmpeg, or into $FF.
set -e
T=$1
FF=${FF:-$(cd "$(dirname "$0")" && pwd)/ffmpeg}
B=$FF/ff-$T; mkdir -p "$B"
[ -d "$FF/ffmpeg" ] || git clone -q --depth 1 --branch n8.1.4 https://github.com/FFmpeg/FFmpeg "$FF/ffmpeg"
cd "$B"
COMMON="--disable-everything --disable-programs --disable-doc --disable-network --disable-avdevice --disable-avfilter --disable-swscale --disable-debug --enable-static --disable-shared --enable-pic --disable-autodetect --enable-protocol=file \
 --enable-demuxer=flac,wav,w64,aiff,mov,mp3,aac,ape,wv,ogg,dsf,iff,caf,tta,tak \
 --enable-decoder=flac,alac,mp3float,aac,ape,wavpack,vorbis,opus,tta,tak,dsd_lsbf,dsd_msbf,dsd_lsbf_planar,dsd_msbf_planar,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,pcm_f64le,pcm_f64be,pcm_u8,pcm_s8 \
 --enable-parser=flac,aac,mpegaudio,vorbis,opus,tak"
if [ $T = win64 ]; then X="--arch=x86_64 --target-os=mingw32 --cross-prefix=x86_64-w64-mingw32- --cc=x86_64-w64-mingw32-gcc-posix --enable-w32threads"; else X="--enable-pthreads"; fi
../ffmpeg/configure $COMMON $X --prefix="$B/out" > conf.log 2>&1 || { tail -5 conf.log; exit 1; }
make -j"$(nproc)" > make.log 2>&1 || { tail -20 make.log; exit 1; }
make install > inst.log 2>&1
ls -la out/lib/*.a
