#include "decoder.h"
#include "output.h"
#include <cmath>
#include <cstring>

extern "C" {
#include <libavutil/md5.h>
#include <libavutil/mem.h>
}

LC_API int32_t lc_version() { return 1; }

LC_API int32_t lc_probe(const char* path, LcInfo* info, LcTagFn tags, void* ctx) { return Decoder::probe(path, *info, tags, ctx); }
LC_API int32_t lc_cover(const char* path, uint8_t* out, int32_t cap) { return Decoder::cover(path, out, cap); }
LC_API int32_t lc_devices(LcDevice* out, int32_t cap) { return outputDevices(out, cap); }
LC_API int32_t lc_device_rates(const char* id, int32_t bits) { return outputRates(id ? id : "", bits); }

LC_API int32_t lc_check(const char* path) {
    constexpr int kProbe = 4096;
    auto d = Decoder::open(path);
    if (!d) return LC_E_FILE;
    std::vector<int32_t> block(kProbe * 2);
    const int n = int(std::min<int64_t>(kProbe, d->totalFrames()));
    if (n <= 0 || d->read(block.data(), n) != n) return LC_E_FILE;
    if (!d->seek(double(d->totalFrames() - n) / d->rate())) return LC_E_FILE;
    return d->read(block.data(), n) == n ? LC_OK : LC_E_FILE;
}

LC_API int32_t lc_loudness(const char* path, uint8_t* out, int32_t cap, const volatile int32_t* cancel) {
    constexpr double kWindow = 0.05;
    auto d = Decoder::open(path);
    if (!d) return -1;
    auto encode = [](double linear) -> uint8_t {
        if (linear <= 0) return 0;
        const double db = 20 * std::log10(linear);
        return db <= -90 ? 0 : uint8_t(std::min(255.0, std::round((std::min(db, 0.0) + 90) / 90 * 255)));
    };
    // The edges come from the absolute position, so rates that do not divide evenly never drift.
    auto edge = [&](int i) { return llround(double(i + 1) * d->rate() * kWindow); };
    std::vector<int32_t> block(8192 * 2);
    double sum[2]{}, top[2]{};
    int64_t at = 0, next = edge(0);
    int window = 0, held = 0;
    auto flush = [&] {
        if (window < cap) for (int c = 0; c < 2; ++c) {
            out[c * cap + window] = encode(std::sqrt(sum[c] / std::max(held, 1)));
            out[(c + 2) * cap + window] = encode(top[c]);
        }
        sum[0] = sum[1] = top[0] = top[1] = 0;
        held = 0;
        next = edge(++window);
    };
    while (const int n = d->read(block.data(), 8192)) {
        if (cancel && *cancel) return -1;
        for (int i = 0; i < n; ++i) {
            for (int c = 0; c < 2; ++c) {
                const double v = block[size_t(i) * 2 + size_t(c)] / 2147483648.0;
                sum[c] += v * v;
                top[c] = std::max(top[c], std::fabs(v));
            }
            ++held;
            if (++at >= next) flush();
        }
    }
    if (held) flush();
    return window > 0 ? std::min(window, cap) : -1;
}

LC_API int64_t lc_md5(const char* path, uint8_t* md5, uint8_t* stored, const volatile int32_t* cancel) {
    auto d = Decoder::open(path);
    if (!d || !d->untouched()) return -1;
    if (stored && !d->flacMd5(stored)) std::memset(stored, 0, 16);
    AVMD5* h = av_md5_alloc();
    av_md5_init(h);
    const int ch = d->info().channels, bits = d->info().bits, bytes = (bits + 7) / 8;
    std::vector<int32_t> block(8192 * 2);
    std::vector<uint8_t> packed(8192 * 2 * 4);
    int64_t frames = 0;
    while (const int n = d->read(block.data(), 8192)) {
        if (cancel && *cancel) { av_free(h); return -1; }
        uint8_t* o = packed.data();
        for (int i = 0; i < n; ++i) for (int c = 0; c < ch; ++c) {
            const int32_t v = block[size_t(i) * 2 + size_t(c)] >> (32 - bits);
            for (int b = 0; b < bytes; ++b) *o++ = uint8_t(v >> (8 * b));
        }
        av_md5_update(h, packed.data(), size_t(o - packed.data()));
        frames += n;
    }
    av_md5_final(h, md5);
    av_free(h);
    return d->failed() ? -1 : frames;
}
