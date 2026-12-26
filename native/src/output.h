#pragma once
#include "lcengine.h"
#include <algorithm>
#include <atomic>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

// Lock-free ring of stereo int32 frames, one writer and one reader.
class Ring {
public:
    explicit Ring(size_t frames) {
        size_t n = 1;
        while (n < frames) n <<= 1;
        data_.resize(n * 2);
        mask_ = n - 1;
    }
    size_t capacity() const { return mask_ + 1; }
    size_t readable() const { return size_t(w_.load(std::memory_order_acquire) - r_.load(std::memory_order_relaxed)); }
    size_t writable() const { return capacity() - size_t(w_.load(std::memory_order_relaxed) - r_.load(std::memory_order_acquire)); }
    size_t write(const int32_t* in, size_t frames) {
        frames = std::min(frames, writable());
        const uint64_t w = w_.load(std::memory_order_relaxed);
        for (size_t done = 0; done < frames;) {
            const size_t at = size_t(w + done) & mask_, n = std::min(frames - done, capacity() - at);
            std::memcpy(&data_[at * 2], in + done * 2, n * 8);
            done += n;
        }
        w_.store(w + frames, std::memory_order_release);
        return frames;
    }
    size_t read(int32_t* out, size_t frames) {
        frames = std::min(frames, readable());
        const uint64_t r = r_.load(std::memory_order_relaxed);
        for (size_t done = 0; done < frames;) {
            const size_t at = size_t(r + done) & mask_, n = std::min(frames - done, capacity() - at);
            std::memcpy(out + done * 2, &data_[at * 2], n * 8);
            done += n;
        }
        r_.store(r + frames, std::memory_order_release);
        return frames;
    }
    // Only while neither side is running.
    void clear() { r_.store(0); w_.store(0); }

private:
    std::vector<int32_t> data_;
    size_t mask_{};
    alignas(64) std::atomic<uint64_t> w_{0};
    alignas(64) std::atomic<uint64_t> r_{0};
};

struct OutFormat {
    int rate{}, validBits{}, containerBits{};
    bool isFloat{};
};

struct OutConfig {
    std::string device;      // empty: the Windows default
    bool exclusive{true};
    int bufferMs{40};
    bool allowConversion{true};
    int leadInMs{0};
};

// Pulls from the ring on its own real-time thread.
class Output {
public:
    virtual ~Output() = default;
    // Picks the format. `bits` is how many bits the source needs; anything narrower is refused
    // unless conversion is allowed.
    virtual LcError open(const OutConfig& cfg, int rate, int bits, Ring* ring) = 0;
    virtual bool start() = 0;
    virtual void pause() = 0;
    // Drops everything queued and starts counting from zero again. Only while paused.
    virtual void reset() = 0;
    virtual void close() = 0;
    // Frames taken from the ring that have reached the converter.
    virtual uint64_t played() = 0;
    virtual void setVolume(float) {}
    virtual bool lost() const { return false; }

    const OutFormat& format() const { return format_; }
    const std::string& name() const { return name_; }
    int bufferFrames() const { return bufferFrames_; }
    int underruns() const { return underruns_.load(); }
    int hresult() const { return hr_.load(); }
    void setEnding(bool v) { ending_.store(v); }

protected:
    OutFormat format_{};
    std::string name_;
    int bufferFrames_{};
    std::atomic<int> underruns_{0};
    std::atomic<int> hr_{0};
    std::atomic<bool> ending_{false};  // running dry is expected, do not count it
};

// Every thread that uses an Output holds one of these.
class AudioThread {
public:
    AudioThread();
    ~AudioThread();
private:
    long hr_{};
};

std::unique_ptr<Output> makeOutput();
int outputDevices(LcDevice* out, int cap);
int outputRates(const std::string& id, int bits);
int deviceGeneration();

inline constexpr int kRates[] = {44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000, 705600, 768000};

// Rates to try when the source rate is not available: whole multiples up first (the easiest filter),
// then the nearest higher rate, then downwards.
std::vector<int> ratesFor(int source, bool allowConversion);

// ring frames -> device bytes. The signal is in the top bits, so every integer case is a plain shift.
void packFrames(const int32_t* in, int frames, const OutFormat& f, uint8_t* out);
