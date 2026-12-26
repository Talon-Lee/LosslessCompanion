#include "output.h"
#include <algorithm>

std::vector<int> ratesFor(int source, bool allowConversion) {
    std::vector<int> list{source};
    if (!allowConversion) return list;
    auto add = [&](int r) { if (std::find(list.begin(), list.end(), r) == list.end()) list.push_back(r); };
    for (int m = 2; m <= 16; m *= 2) for (int r : kRates) if (r == source * m) add(r);
    // Going down by a whole factor keeps the same family (352.8 -> 176.4 -> 88.2).
    for (int m = 2; m <= 16; m *= 2) for (int r : kRates) if (r * m == source && r >= 44100) add(r);
    for (int r : kRates) if (r > source) add(r);
    for (int i = int(std::size(kRates)) - 1; i >= 0; --i) if (kRates[i] < source) add(kRates[i]);
    return list;
}

void packFrames(const int32_t* in, int frames, const OutFormat& f, uint8_t* out) {
    const int n = frames * 2;
    if (f.isFloat) {
        auto* o = reinterpret_cast<float*>(out);
        for (int i = 0; i < n; ++i) o[i] = float(in[i] / 2147483648.0);
    } else if (f.containerBits == 32) {
        std::memcpy(out, in, size_t(n) * 4);
    } else if (f.containerBits == 24) {
        for (int i = 0; i < n; ++i, out += 3) {
            const uint32_t v = uint32_t(in[i]);
            out[0] = uint8_t(v >> 8); out[1] = uint8_t(v >> 16); out[2] = uint8_t(v >> 24);
        }
    } else {
        auto* o = reinterpret_cast<int16_t*>(out);
        for (int i = 0; i < n; ++i) o[i] = int16_t(in[i] >> 16);
    }
}
