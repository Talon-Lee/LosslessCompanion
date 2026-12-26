#!/bin/bash
# Builds lcaudio for Linux (tests) and Windows. native/ffmpeg.sh linux and win64 come first; its results are in native/ffmpeg, or in $FF.
set -e
cd "$(dirname "$0")"
FF=${FF:-$PWD/ffmpeg}
SRC="src/decoder.cpp src/engine.cpp src/files.cpp src/output_common.cpp src/output_null.cpp src/output_wasapi.cpp"
FLAGS="-std=c++20 -O2 -Wall -Wextra -Wno-missing-field-initializers -fvisibility=hidden"
mkdir -p out
build() {
  case $1 in
  linux) g++ $FLAGS -fPIC -shared $SRC -I"$FF/ff-linux/out/include" -L"$FF/ff-linux/out/lib" -Wl,--exclude-libs,ALL -Wl,-Bsymbolic \
      -lavformat -lavcodec -lswresample -lavutil -lm -lpthread -o out/liblcaudio.so ;;
  win) x86_64-w64-mingw32-g++-posix $FLAGS -Wno-cast-function-type -shared $SRC -I"$FF/ff-win64/out/include" -L"$FF/ff-win64/out/lib" \
      -lavformat -lavcodec -lswresample -lavutil -lole32 -loleaut32 -lavrt -luuid -lksuser -lbcrypt -lpropsys -static -s -o out/lcaudio.dll ;;
  esac
}
if [ -n "$1" ]; then build $1; else build linux & A=$!; build win & B=$!; wait $A; wait $B; fi
ls -la out
