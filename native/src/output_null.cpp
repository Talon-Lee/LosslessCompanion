// A device that is only a clock. Used on Linux for tests, and it can write what it was given
// (LC_NULL_CAPTURE=path, raw device bytes) so the tests can compare bits.
#ifndef _WIN32
#include "output.h"
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <mutex>
#include <thread>

namespace {
class NullOutput final : public Output {
public:
    ~NullOutput() override { close(); }
    LcError open(const OutConfig& cfg, int rate, int bits, Ring* ring) override {
        close();
        ring_ = ring;
        const char* max = std::getenv("LC_NULL_MAXRATE");
        const int limit = max ? std::atoi(max) : 768000;
        if (const char* e = std::getenv("LC_NULL_ERROR")) return LcError(std::atoi(e));
        for (int r : ratesFor(rate, cfg.allowConversion)) if (r <= limit) {
            format_ = {r, bits <= 16 ? 16 : bits <= 24 ? 24 : 32, bits <= 16 ? 16 : bits <= 24 ? 24 : 32, false};
            name_ = "Null DAC";
            bufferFrames_ = std::max(64, r * cfg.bufferMs / 1000);
            const char* s = std::getenv("LC_NULL_SPEED");
            speed_ = s ? std::atof(s) : 1;
            if (const char* path = std::getenv("LC_NULL_CAPTURE")) if (!file_) file_ = std::fopen(path, "wb");
            quit_ = false;
            thread_ = std::thread([this] { run(); });
            return LC_OK;
        }
        return LC_E_FORMAT;
    }
    bool start() override { std::lock_guard l(m_); running_ = true; cv_.notify_all(); return true; }
    void pause() override { std::unique_lock l(m_); running_ = false; cv_.wait(l, [this] { return !busy_; }); if (file_) std::fflush(file_); }
    void reset() override { played_ = 0; ring_->clear(); }
    void close() override {
        if (thread_.joinable()) { { std::lock_guard l(m_); quit_ = true; running_ = false; cv_.notify_all(); } thread_.join(); }
        if (file_) std::fflush(file_);
        played_ = 0;
    }
    uint64_t played() override { return played_.load(); }

private:
    void run() {
        std::vector<int32_t> buf(size_t(bufferFrames_) * 2);
        std::vector<uint8_t> bytes(size_t(bufferFrames_) * 8);
        auto next = std::chrono::steady_clock::now();
        for (;;) {
            {
                std::unique_lock l(m_);
                busy_ = false; cv_.notify_all();
                if (!running_ && !quit_) { cv_.wait(l, [this] { return running_ || quit_; }); next = std::chrono::steady_clock::now(); }
                if (quit_) return;
                busy_ = true;
            }
            const size_t n = ring_->read(buf.data(), size_t(bufferFrames_));
            if (n < size_t(bufferFrames_) && !ending_) underruns_++;
            if (n && file_) { packFrames(buf.data(), int(n), format_, bytes.data()); std::fwrite(bytes.data(), size_t(format_.containerBits / 8 * 2), n, file_); }
            next += std::chrono::nanoseconds(int64_t(1e9 * bufferFrames_ / format_.rate / speed_));
            std::this_thread::sleep_until(next);
            played_ += n;
        }
    }
    Ring* ring_{};
    std::thread thread_;
    std::mutex m_;
    std::condition_variable cv_;
    bool running_{}, quit_{}, busy_{};
    double speed_{1};
    std::atomic<uint64_t> played_{0};
    static inline std::FILE* file_{};
};
} // namespace

AudioThread::AudioThread() = default;
AudioThread::~AudioThread() = default;
std::unique_ptr<Output> makeOutput() { return std::make_unique<NullOutput>(); }
int outputDevices(LcDevice* out, int cap) {
    if (cap > 0) { std::memset(out, 0, sizeof *out); std::strcpy(out->id, "null"); std::strcpy(out->name, "Null DAC"); out->isDefault = 1; }
    return 1;
}
int outputRates(const std::string&, int) { return 0x3FF; }
int deviceGeneration() { return 0; }
#endif
