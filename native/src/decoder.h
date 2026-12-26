#pragma once
#include "lcengine.h"
#include <memory>
#include <string>
#include <vector>

struct AVFormatContext;
struct AVCodecContext;
struct AVPacket;
struct AVFrame;
struct SwrContext;

// One open file, delivering interleaved stereo int32 with the signal in the top bits.
// Integer sources pass through untouched, apart from that shift.
class Decoder {
public:
    static std::unique_ptr<Decoder> open(const std::string& path, std::string* why = nullptr);
    ~Decoder();
    Decoder(const Decoder&) = delete;
    Decoder& operator=(const Decoder&) = delete;

    const LcInfo& info() const { return info_; }
    int rate() const { return outRate_; }
    // Bits that must survive on the way to the device.
    int significantBits() const { return significantBits_; }
    bool untouched() const { return untouched_; }

    // Converts to this rate from here on. Used only when the device cannot run at the source rate.
    bool resampleTo(int rate);
    int read(int32_t* out, int frames);
    bool seek(double seconds);
    // First frame (in output frames) that the next read will return.
    int64_t position() const { return cursor_; }
    int64_t totalFrames() const { return total_; }
    bool failed() const { return failed_; }

    static int probe(const std::string& path, LcInfo& info, LcTagFn tags, void* ctx);
    static int cover(const std::string& path, uint8_t* out, int cap);
    bool flacMd5(uint8_t out[16]) const;

private:
    Decoder() = default;
    bool fill();
    void take(AVFrame* frame);
    void dither(const float* l, const float* r, int step, int frames);

    AVFormatContext* fmt_{};
    AVCodecContext* dec_{};
    AVPacket* pkt_{};
    AVFrame* frame_{};
    SwrContext* mix_{};      // channel mixing for anything but mono and stereo
    SwrContext* rate_{};
    int stream_{-1};
    LcInfo info_{};
    int outRate_{};
    int significantBits_{};
    bool untouched_{};
    bool eof_{}, flushed_{}, failed_{};
    int64_t cursor_{}, total_{};
    int64_t skipUntil_{-1};  // source frame to drop up to after a seek
    int64_t nextPts_{};
    std::vector<int32_t> buf_;
    size_t bufPos_{};
    uint32_t seed_{0x9E3779B9u};
};
