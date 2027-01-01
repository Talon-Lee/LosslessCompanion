#!/bin/bash
# Builds the real engine against the simulated DAC and runs it under wine. Usage: dac_sim.sh [scenario ...]
set -e
cd "$(dirname "$0")/.."
FF=${FF:-$PWD/ffmpeg}
OUT=${OUT:-$PWD/out/dacsim}
mkdir -p "$OUT"
python3 - "$OUT" <<'PY'
import sys, subprocess, numpy as np
d = sys.argv[1]
for name, rate, bits, secs in [("a44",44100,16,4),("b44",44100,16,2),("long44",44100,16,30),("c96",96000,24,3),("d192",192000,24,3)]:
    x = np.random.default_rng(len(name)*rate+secs).integers(-(1<<(bits-2)), 1<<(bits-2), size=(rate*secs,2))
    raw = (x << (32-bits)).astype("<i4").tobytes()
    open(f"{d}/{name}.raw","wb").write(raw)
    ext = "wav" if name == "b44" else "flac"
    codec = ["-c:a","pcm_s16le"] if ext == "wav" else ["-c:a","flac","-sample_fmt","s16" if bits==16 else "s32","-bits_per_raw_sample",str(bits)]
    subprocess.run(["ffmpeg","-v","error","-y","-f","s32le","-ar",str(rate),"-ac","2","-i","-",*codec,f"{d}/{name}.{ext}"], input=raw, check=True)
PY
x86_64-w64-mingw32-g++-posix -std=c++20 -O2 -Wno-cast-function-type -I"$FF/ff-win64/out/include" -Isrc \
  src/decoder.cpp src/engine.cpp src/files.cpp src/output_common.cpp test/sim_wasapi.cpp test/sim.cpp test/dac_sim.cpp \
  -L"$FF/ff-win64/out/lib" -lavformat -lavcodec -lswresample -lavutil -lole32 -loleaut32 -lavrt -luuid -lksuser -lbcrypt -lpropsys -lwinmm -static -o "$OUT/dac_sim.exe"
cd "$OUT"
env -i HOME="$HOME" PATH="$PATH" WINEPREFIX="${WINEPREFIX:-$HOME/work/wine-native}" WINEDEBUG=-all wine dac_sim.exe "$@"
