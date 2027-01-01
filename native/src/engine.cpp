#include "decoder.h"
#include "output.h"
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <deque>
#include <mutex>
#include <optional>
#include <thread>

using Clock = std::chrono::steady_clock;

namespace {

struct Track {
    std::string path;
    int64_t token{};
};

// Where a track begins in the stream that is going out.
struct Mark {
    uint64_t at{};      // stream frame
    Track track;
    double from{};      // track time heard at `at`
    LcInfo info{};
    bool untouched{};   // the decoder hands the samples over as they are in the file
};

struct Meter {
    uint64_t end{};     // stream frame just after this block
    float powerL{}, powerR{}, peakL{}, peakR{};
};

constexpr double kAhead = 8.0;       // seconds decoded in advance: files in a cloud folder take a moment to arrive
constexpr double kMeterBlock = 0.01;

} // namespace

struct LcEngine {
    enum class Kind { play, next, pause, resume, seek, stop, release };
    struct Command { Kind kind; Track track; double seconds{}; bool paused{}; };

    LcEngine() { worker_ = std::thread([this] { run(); }); }
    ~LcEngine() {
        { std::lock_guard l(m_); quit_ = true; }
        cv_.notify_all();
        worker_.join();
    }

    void post(Command c) {
        {
            std::lock_guard l(m_);
            // Only the newest of a run of seeks matters, and a new track makes everything before it moot.
            if (c.kind == Kind::seek && !commands_.empty() && commands_.back().kind == Kind::seek) commands_.pop_back();
            if (c.kind == Kind::play || c.kind == Kind::stop) commands_.clear();
            if (c.kind == Kind::play) { state_ = LC_OPENING; error_ = LC_OK; ended_ = 0; }
            commands_.push_back(std::move(c));
        }
        cv_.notify_all();
    }

    void configure(OutConfig c) { std::lock_guard l(m_); config_ = std::move(c); }
    void volume(float v) { std::lock_guard l(m_); volume_ = v; volumeChanged_ = true; }
    void state(LcState* s);
    void levels(LcLevels* v);

private:
    void run();
    void handle(const Command& c);
    void begin(const Track& t, double start, bool paused);
    LcError openDevice(Decoder& d);
    bool fits(const Decoder& d);
    void closeDevice();
    void fail(LcError e);
    void finish();
    void seek(double seconds);
    void changeNext(const Track& t);
    void advance();
    bool pump();
    void prime();
    bool go();
    void meter(const int32_t* s, int frames);
    void to16(int32_t* s, int frames);
    void snapshot();
    void restream(Mark from, bool play);
    std::pair<const Mark*, double> heard() const;  // with m_ held

    std::mutex m_;
    std::condition_variable cv_;
    std::thread worker_;

    // Shared, under m_.
    std::deque<Command> commands_;
    bool quit_{}, volumeChanged_{};
    OutConfig config_;
    float volume_{1};
    std::optional<Track> next_;
    std::vector<Mark> marks_;
    LcPlayState state_{LC_STOPPED};
    LcError error_{LC_OK};
    int64_t ended_{};
    int hr_{}, underruns_{}, bufferFrames_{};
    OutFormat format_{};
    std::string deviceName_;
    bool device_{}, exclusive_{};
    uint64_t snapFrames_{}, queued_{};
    Clock::time_point snapTime_{};
    std::vector<Meter> meters_ = std::vector<Meter>(2048);
    uint64_t meterCount_{};

    // Worker only.
    Ring ring_{size_t(1) << 21};  // 8 s up to 192 kHz, and as much as fits above
    std::unique_ptr<Output> out_{makeOutput()};
    std::unique_ptr<Decoder> dec_;
    Track decoding_;
    bool drained_{};                    // the decoder is done and nothing follows yet
    std::unique_ptr<Decoder> after_;    // follows, but needs the device reopened
    Track afterTrack_;
    OutConfig opened_;
    std::vector<int32_t> block_ = std::vector<int32_t>(4096 * 2);
    int blockHave_{}, blockSent_{};
    uint32_t seed_{0x12345677u};
    Meter building_{};
    int buildingFrames_{};
};

// What is audible right now.
std::pair<const Mark*, double> LcEngine::heard() const {
    if (marks_.empty()) return {nullptr, 0};
    uint64_t p = marks_.front().at;
    if (device_) {
        p = snapFrames_;
        if (state_ == LC_PLAYING && p > 0) {  // nothing to extrapolate during the lead-in
            const double age = std::chrono::duration<double>(Clock::now() - snapTime_).count();
            p += uint64_t(std::clamp(age, 0.0, 0.05) * format_.rate);
        }
        p = std::min(p, queued_);
    }
    const Mark* k = &marks_.front();
    for (const Mark& x : marks_) if (x.at <= p) k = &x;
    const double t = k->from + (device_ && format_.rate ? double(p - std::min(p, k->at)) / format_.rate : 0);
    return {k, k->info.duration > 0 ? std::min(t, k->info.duration) : t};
}

void LcEngine::snapshot() {
    const uint64_t p = out_->played();
    std::lock_guard l(m_);
    snapFrames_ = p;
    snapTime_ = Clock::now();
    underruns_ = out_->underruns();
    // Tracks that are over are forgotten.
    while (marks_.size() > 1 && marks_[1].at <= p) marks_.erase(marks_.begin());
}

void LcEngine::closeDevice() {
    out_->close();
    ring_.clear();
    std::lock_guard l(m_);
    device_ = false;
    format_ = {};
}

void LcEngine::fail(LcError e) {
    const int hr = out_->hresult();
    double at = 0;
    { std::lock_guard l(m_); at = heard().second; }
    closeDevice();
    dec_.reset();
    after_.reset();
    drained_ = false;
    std::lock_guard l(m_);
    if (!marks_.empty()) { marks_.resize(1); marks_[0].at = 0; marks_[0].from = at; }
    state_ = LC_FAILED;
    error_ = e;
    hr_ = hr;
}

// Everything has been heard and nothing follows.
void LcEngine::finish() {
    int64_t last = 0;
    { std::lock_guard l(m_); if (!marks_.empty()) last = marks_.back().track.token; }
    closeDevice();
    dec_.reset();
    drained_ = false;
    std::lock_guard l(m_);
    marks_.clear();
    state_ = LC_STOPPED;
    ended_ = last;
}

bool LcEngine::fits(const Decoder& d) {
    std::lock_guard l(m_);
    return device_ && !out_->lost() && format_.rate == d.rate() && (format_.isFloat || format_.validBits >= d.significantBits()) &&
           opened_.device == config_.device && opened_.exclusive == config_.exclusive && opened_.bufferMs == config_.bufferMs;
}

LcError LcEngine::openDevice(Decoder& d) {
    closeDevice();
    { std::lock_guard l(m_); opened_ = config_; }
    const LcError e = out_->open(opened_, d.rate(), d.significantBits(), &ring_);
    if (e != LC_OK) return e;
    if (!d.resampleTo(out_->format().rate)) { closeDevice(); return LC_E_FORMAT; }
    std::lock_guard l(m_);
    out_->setVolume(volume_);
    device_ = true;
    exclusive_ = opened_.exclusive;
    format_ = out_->format();
    deviceName_ = out_->name();
    bufferFrames_ = out_->bufferFrames();
    hr_ = 0;
    return LC_OK;
}

// Starts the outgoing stream over at `from`, with dec_ already standing there.
void LcEngine::restream(Mark from, bool play) {
    drained_ = false;
    after_.reset();
    blockHave_ = blockSent_ = 0;
    building_ = {};
    buildingFrames_ = 0;
    out_->setEnding(false);
    {
        std::lock_guard l(m_);
        from.at = 0;
        marks_ = {std::move(from)};
        queued_ = snapFrames_ = 0;
        snapTime_ = Clock::now();
        meterCount_ = 0;
    }
    prime();
    if (play && !go()) return;
    std::lock_guard l(m_);
    state_ = play ? LC_PLAYING : LC_PAUSED;
}

void LcEngine::prime() {
    const uint64_t want = std::min<uint64_t>(ring_.capacity() / 2, uint64_t(out_->bufferFrames()) * 3);
    while (ring_.readable() < want && pump()) {}
}

bool LcEngine::go() {
    if (out_->start()) return true;
    fail(out_->lost() ? LC_E_DEVICE_LOST : LC_E_OUTPUT);
    return false;
}

void LcEngine::begin(const Track& t, double start, bool paused) {
    auto d = Decoder::open(t.path);
    if (!d) {
        closeDevice();
        dec_.reset();
        std::lock_guard l(m_);
        marks_ = {Mark{0, t, 0, {}, false}};
        state_ = LC_FAILED;
        error_ = LC_E_FILE;
        return;
    }
    const LcInfo info = d->info();
    if (start <= 0 || start >= info.duration) start = 0;
    { std::lock_guard l(m_); marks_ = {Mark{0, t, start, info, false}}; state_ = LC_OPENING; queued_ = snapFrames_ = 0; }
    // With the same format the device stays open, so the DAC neither relocks nor clicks.
    bool reuse = fits(*d);
    if (reuse) { out_->pause(); out_->reset(); reuse = !out_->lost(); }
    if (!reuse) {
        const LcError e = openDevice(*d);
        if (e != LC_OK) { fail(e); return; }
    }
    if (start > 0) d->seek(start);
    dec_ = std::move(d);
    decoding_ = t;
    restream(Mark{0, t, start, info, dec_->untouched()}, !paused);
}

void LcEngine::seek(double seconds) {
    Mark k;
    bool playing;
    {
        std::lock_guard l(m_);
        const Mark* h = heard().first;
        if (!h || state_ == LC_FAILED || state_ == LC_STOPPED) return;
        k = *h;
        playing = state_ == LC_PLAYING;
        if (k.info.duration > 0) seconds = std::clamp(seconds, 0.0, std::max(0.0, k.info.duration - 0.05));
        k.from = seconds;
        // The decoder may already be in the following track. That one goes back to being "next".
        if (k.track.token != decoding_.token && dec_) next_ = decoding_;
        else if (after_) next_ = afterTrack_;
        if (!device_) { k.at = 0; marks_ = {k}; return; }
    }
    if (!dec_ || k.track.token != decoding_.token) {
        dec_ = Decoder::open(k.track.path);
        decoding_ = k.track;
        if (!dec_ || !dec_->resampleTo(out_->format().rate)) { fail(LC_E_FILE); return; }
    }
    out_->pause();
    out_->reset();
    if (!dec_->seek(seconds)) { fail(LC_E_FILE); return; }
    restream(k, playing);
}

void LcEngine::changeNext(const Track& t) {
    double at = -1;
    {
        std::lock_guard l(m_);
        const Mark* h = heard().first;
        const bool ahead = h && device_ && dec_ && h->track.token != decoding_.token;
        if (ahead && decoding_.token == t.token) { next_.reset(); return; }
        if (after_ && afterTrack_.token == t.token) return;
        if (ahead) at = heard().second;
    }
    if (after_) { after_.reset(); drained_ = true; }
    // The old next track is already on its way out: take the stream back to where the ear is.
    if (at >= 0) seek(at);
    std::lock_guard l(m_);
    if (t.path.empty()) next_.reset(); else next_ = t;
}

// The current file is done: continue into the next one if there is one.
void LcEngine::advance() {
    Track t;
    {
        std::lock_guard l(m_);
        if (!next_) { drained_ = true; return; }
        t = *next_;
        next_.reset();
    }
    auto d = Decoder::open(t.path);
    if (!d) { drained_ = true; return; }  // reported when the caller tries to play it
    if (!fits(*d)) {
        // A resampled stream keeps its rate when the next track had the same source rate.
        const bool sameSource = dec_ && dec_->info().sampleRate == d->info().sampleRate && dec_->rate() != dec_->info().sampleRate;
        if (!sameSource || !d->resampleTo(dec_->rate()) || !fits(*d)) {
            after_ = std::move(d);
            afterTrack_ = t;
            drained_ = true;
            return;
        }
    }
    drained_ = false;
    out_->setEnding(false);
    std::lock_guard l(m_);
    marks_.push_back(Mark{queued_, t, 0, d->info(), d->untouched()});
    dec_ = std::move(d);
    decoding_ = t;
}

void LcEngine::to16(int32_t* s, int frames) {
    for (int i = 0; i < frames * 2; ++i) {
        seed_ = seed_ * 1664525u + 1013904223u; const int64_t a = seed_ >> 16;
        seed_ = seed_ * 1664525u + 1013904223u; const int64_t b = seed_ >> 16;
        const int64_t v = (int64_t(s[i]) + (a - b) + 32768) >> 16;
        s[i] = int32_t(std::clamp<int64_t>(v, -32768, 32767) * 65536);
    }
}

// Called with frames about to be queued at queued_.
void LcEngine::meter(const int32_t* s, int frames) {
    const int size = std::max(1, int(out_->format().rate * kMeterBlock));
    std::vector<Meter> done;
    uint64_t at = queued_;
    for (int i = 0; i < frames; ++i) {
        const float l = float(s[i * 2]) / 2147483648.f, r = float(s[i * 2 + 1]) / 2147483648.f;
        building_.powerL += l * l; building_.powerR += r * r;
        building_.peakL = std::max(building_.peakL, std::fabs(l)); building_.peakR = std::max(building_.peakR, std::fabs(r));
        if (++buildingFrames_ == size) {
            building_.end = at + uint64_t(i) + 1;
            building_.powerL /= float(size); building_.powerR /= float(size);
            done.push_back(building_);
            building_ = {};
            buildingFrames_ = 0;
        }
    }
    std::lock_guard l(m_);
    for (const Meter& x : done) meters_[meterCount_++ % meters_.size()] = x;
}

// Moves one block towards the ring. False when there is nothing to do right now.
bool LcEngine::pump() {
    if (blockSent_ < blockHave_) {
        const size_t n = ring_.write(block_.data() + size_t(blockSent_) * 2, size_t(blockHave_ - blockSent_));
        blockSent_ += int(n);
        std::lock_guard l(m_);
        queued_ += n;
        return n > 0;
    }
    if (!dec_ || after_) return false;
    if (drained_) {
        bool more;
        { std::lock_guard l(m_); more = next_.has_value(); }
        if (more) advance();
        return more && !drained_;
    }
    if (ring_.readable() > size_t(out_->format().rate * kAhead)) return false;
    blockSent_ = 0;
    blockHave_ = dec_->read(block_.data(), int(block_.size() / 2));
    if (blockHave_ == 0) { advance(); return !drained_; }
    meter(block_.data(), blockHave_);
    const OutFormat& f = out_->format();
    if (!f.isFloat && f.validBits < dec_->significantBits()) to16(block_.data(), blockHave_);
    return true;
}

void LcEngine::handle(const Command& c) {
    switch (c.kind) {
    case Kind::play:
        { std::lock_guard l(m_); next_.reset(); }
        begin(c.track, c.seconds, c.paused);
        break;
    case Kind::next: changeNext(c.track); break;
    case Kind::seek: seek(c.seconds); break;
    case Kind::stop: {
        closeDevice();
        dec_.reset();
        after_.reset();
        drained_ = false;
        std::lock_guard l(m_);
        next_.reset();
        marks_.clear();
        state_ = LC_STOPPED;
        error_ = LC_OK;
        ended_ = 0;
        break;
    }
    case Kind::pause:
        if (state_ != LC_PLAYING) break;
        out_->pause();
        snapshot();
        { std::lock_guard l(m_); state_ = LC_PAUSED; }
        break;
    case Kind::release: {
        if (!device_ || (state_ != LC_PLAYING && state_ != LC_PAUSED)) break;
        out_->pause();
        snapshot();
        {
            std::lock_guard l(m_);
            const auto [k, at] = heard();
            if (k->track.token != decoding_.token) next_ = decoding_;
            else if (after_) next_ = afterTrack_;
            Mark keep = *k;
            keep.at = 0;
            keep.from = at;
            marks_ = {keep};
            state_ = LC_PAUSED;
        }
        dec_.reset();
        after_.reset();
        drained_ = false;
        closeDevice();
        break;
    }
    case Kind::resume: {
        if (state_ != LC_PAUSED) break;
        if (device_) {
            { std::lock_guard l(m_); snapTime_ = Clock::now(); }
            if (out_->start()) { std::lock_guard l(m_); state_ = LC_PLAYING; break; }
            handle({Kind::release, {}});  // unplugged while paused: let the dead client go and open again
        }
        {
            Track t;
            double at;
            { std::lock_guard l(m_); if (marks_.empty()) break; t = marks_[0].track; at = marks_[0].from; }
            begin(t, at, false);
        }
        break;
    }
    }
}

void LcEngine::run() {
    const AudioThread scope;
    for (;;) {
        std::optional<Command> c;
        {
            std::unique_lock l(m_);
            if (commands_.empty() && !quit_) {
                if (state_ == LC_PLAYING) cv_.wait_for(l, std::chrono::milliseconds(6));
                else cv_.wait_for(l, std::chrono::milliseconds(250));
            }
            if (quit_) break;
            if (!commands_.empty()) { c = std::move(commands_.front()); commands_.pop_front(); }
            if (volumeChanged_) { volumeChanged_ = false; out_->setVolume(volume_); }
        }
        if (c) { handle(*c); continue; }
        if (state_ != LC_PLAYING) continue;
        if (out_->lost()) { fail(LC_E_DEVICE_LOST); continue; }
        for (int i = 0; i < 32 && pump(); ++i) {}
        if (dec_ && dec_->failed() && drained_ && queued_ == 0) { fail(LC_E_FILE); continue; }
        out_->setEnding(drained_ && blockSent_ >= blockHave_);
        snapshot();
        if (!drained_ || snapFrames_ < queued_) continue;
        if (!after_) { finish(); continue; }
        // Different format: the last sample has been heard, now the device can change over.
        auto d = std::move(after_);
        const Track t = afterTrack_;
        const LcInfo info = d->info();
        closeDevice();
        { std::lock_guard l(m_); marks_ = {Mark{0, t, 0, info, false}}; state_ = LC_OPENING; queued_ = snapFrames_ = 0; }
        const LcError e = openDevice(*d);
        if (e != LC_OK) { fail(e); continue; }
        dec_ = std::move(d);
        decoding_ = t;
        restream(Mark{0, t, 0, info, dec_->untouched()}, true);
    }
    out_->close();
}

void LcEngine::state(LcState* s) {
    std::memset(s, 0, sizeof *s);
    s->deviceGeneration = deviceGeneration();
    std::lock_guard l(m_);
    s->state = state_;
    s->error = error_;
    s->endedToken = ended_;
    s->hresult = hr_;
    s->underruns = underruns_;
    const auto [k, at] = heard();
    if (k) {
        s->token = k->track.token;
        s->position = at;
        s->duration = k->info.duration;
        s->srcRate = k->info.sampleRate;
        s->srcBits = k->info.bits;
        s->srcKind = k->info.kind;
        s->srcChannels = k->info.channels;
    }
    if (!device_) return;
    s->outRate = format_.rate;
    s->outValidBits = format_.validBits;
    s->outContainerBits = format_.containerBits;
    s->outExclusive = exclusive_;
    s->bufferFrames = bufferFrames_;
    s->resampled = k && format_.rate != k->info.sampleRate;
    s->bitPerfect = k && exclusive_ && k->untouched && !format_.isFloat && !s->resampled && format_.validBits >= k->info.bits;
    s->nextQueued = marks_.size() > 1;
    std::strncpy(s->device, deviceName_.c_str(), sizeof s->device - 1);
}

void LcEngine::levels(LcLevels* v) {
    *v = {};
    std::lock_guard l(m_);
    if (state_ != LC_PLAYING || !device_ || !meterCount_) return;
    const double age = std::clamp(std::chrono::duration<double>(Clock::now() - snapTime_).count(), 0.0, 0.05);
    const uint64_t p = std::min(queued_, snapFrames_ + uint64_t(age * format_.rate));
    const uint64_t oldest = meterCount_ > meters_.size() ? meterCount_ - meters_.size() : 0;
    // The two blocks up to the one being heard: 20 ms, a little more than one display frame.
    uint64_t i = meterCount_;
    while (i > oldest + 1 && meters_[(i - 1) % meters_.size()].end > p) --i;
    double pl = 0, pr = 0;
    int n = 0;
    for (uint64_t k = i; k > oldest && n < 2; --k, ++n) {
        const Meter& x = meters_[(k - 1) % meters_.size()];
        pl += x.powerL; pr += x.powerR;
        v->peakL = std::max(v->peakL, x.peakL); v->peakR = std::max(v->peakR, x.peakR);
    }
    if (n) { v->rmsL = float(std::sqrt(pl / n)); v->rmsR = float(std::sqrt(pr / n)); }
}

LC_API LcEngine* lc_create() { return new LcEngine; }
LC_API void lc_destroy(LcEngine* e) { delete e; }
LC_API void lc_set_output(LcEngine* e, const char* id, int32_t exclusive, int32_t bufferMs, int32_t convert, int32_t lead) {
    e->configure({id ? id : "", exclusive != 0, std::clamp(bufferMs, 3, 500), convert != 0, std::clamp(lead, 0, 2000)});
}
LC_API void lc_play(LcEngine* e, const char* path, double start, int64_t token, int32_t paused) {
    e->post({LcEngine::Kind::play, {path ? path : "", token}, start, paused != 0});
}
LC_API void lc_set_next(LcEngine* e, const char* path, int64_t token) { e->post({LcEngine::Kind::next, {path ? path : "", path && *path ? token : 0}}); }
LC_API void lc_pause(LcEngine* e) { e->post({LcEngine::Kind::pause, {}}); }
LC_API void lc_resume(LcEngine* e) { e->post({LcEngine::Kind::resume, {}}); }
LC_API void lc_seek(LcEngine* e, double s) { e->post({LcEngine::Kind::seek, {}, s}); }
LC_API void lc_stop(LcEngine* e) { e->post({LcEngine::Kind::stop, {}}); }
LC_API void lc_release(LcEngine* e) { e->post({LcEngine::Kind::release, {}}); }
LC_API void lc_set_volume(LcEngine* e, float v) { e->volume(v); }
LC_API void lc_state(LcEngine* e, LcState* s) { e->state(s); }
LC_API void lc_levels(LcEngine* e, LcLevels* v) { e->levels(v); }
