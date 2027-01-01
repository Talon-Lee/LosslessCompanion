#ifdef _WIN32
#include "output.h"
#include <algorithm>
#include <mutex>
#include <thread>

#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <initguid.h>
#include <windows.h>
#include <audioclient.h>
#include <audiopolicy.h>
#include <avrt.h>
#include <functiondiscoverykeys_devpkey.h>
#include <mmdeviceapi.h>
#include <ksmedia.h>
#include <propsys.h>

namespace {

template <class T> class Ref {
public:
    Ref() = default;
    ~Ref() { reset(); }
    Ref(const Ref&) = delete;
    Ref& operator=(const Ref&) = delete;
    T* operator->() const { return p_; }
    T* get() const { return p_; }
    T** put() { reset(); return &p_; }
    void** putVoid() { reset(); return reinterpret_cast<void**>(&p_); }
    explicit operator bool() const { return p_ != nullptr; }
    void reset() { if (p_) { p_->Release(); p_ = nullptr; } }
private:
    T* p_{};
};


std::string narrow(const wchar_t* w) {
    if (!w) return {};
    const int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
    std::string s(size_t(std::max(n - 1, 0)), 0);
    if (n > 1) WideCharToMultiByte(CP_UTF8, 0, w, -1, s.data(), n, nullptr, nullptr);
    return s;
}
std::wstring widen(const std::string& s) {
    const int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
    std::wstring w(size_t(std::max(n - 1, 0)), 0);
    if (n > 1) MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, w.data(), n);
    return w;
}

const IID kEnumeratorIid = __uuidof(IMMDeviceEnumerator);

bool enumerator(Ref<IMMDeviceEnumerator>& e) {
    return SUCCEEDED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, kEnumeratorIid, e.putVoid()));
}

HRESULT findDevice(IMMDeviceEnumerator* e, const std::string& id, Ref<IMMDevice>& dev) {
    return id.empty() ? e->GetDefaultAudioEndpoint(eRender, eConsole, dev.put()) : e->GetDevice(widen(id).c_str(), dev.put());
}

std::string friendlyName(IMMDevice* dev) {
    Ref<IPropertyStore> props;
    if (FAILED(dev->OpenPropertyStore(STGM_READ, props.put()))) return {};
    PROPVARIANT v;
    PropVariantInit(&v);
    std::string s;
    if (SUCCEEDED(props->GetValue(PKEY_Device_FriendlyName, &v)) && v.vt == VT_LPWSTR) s = narrow(v.pwszVal);
    PropVariantClear(&v);
    return s;
}

WAVEFORMATEXTENSIBLE wave(int rate, int valid, int container, bool isFloat = false) {
    WAVEFORMATEXTENSIBLE w{};
    w.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
    w.Format.nChannels = 2;
    w.Format.nSamplesPerSec = DWORD(rate);
    w.Format.wBitsPerSample = WORD(container);
    w.Format.nBlockAlign = WORD(container / 8 * 2);
    w.Format.nAvgBytesPerSec = DWORD(rate) * w.Format.nBlockAlign;
    w.Format.cbSize = 22;
    w.Samples.wValidBitsPerSample = WORD(valid);
    w.dwChannelMask = SPEAKER_FRONT_LEFT | SPEAKER_FRONT_RIGHT;
    w.SubFormat = isFloat ? KSDATAFORMAT_SUBTYPE_IEEE_FLOAT : KSDATAFORMAT_SUBTYPE_PCM;
    return w;
}

struct Bits { int valid, container; };

// Widening is lossless (the extra low bits are zero), so wider is always acceptable. Narrower is
// only offered when the caller allows conversion.
std::vector<Bits> bitsFor(int source, bool allowConversion) {
    std::vector<Bits> list;
    if (source <= 16) list = {{16, 16}, {24, 32}, {24, 24}, {32, 32}, {16, 32}, {16, 24}};
    else if (source <= 24) list = {{24, 32}, {24, 24}, {32, 32}};
    else list = {{32, 32}};
    if (allowConversion && source > 24) { list.push_back({24, 32}); list.push_back({24, 24}); }
    if (allowConversion && source > 16) list.push_back({16, 16});
    return list;
}

std::atomic<int> gGeneration{0};

class Notifier final : public IMMNotificationClient {
public:
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** out) override {
        if (iid == __uuidof(IUnknown) || iid == __uuidof(IMMNotificationClient)) { *out = this; return S_OK; }
        *out = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return 1; }
    ULONG STDMETHODCALLTYPE Release() override { return 1; }
    HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR, DWORD) override { gGeneration++; return S_OK; }
    HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR) override { gGeneration++; return S_OK; }
    HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR) override { gGeneration++; return S_OK; }
    HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(EDataFlow flow, ERole role, LPCWSTR) override {
        if (flow == eRender && role == eConsole) gGeneration++;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(LPCWSTR, const PROPERTYKEY) override { return S_OK; }
};

void watchDevices() {
    static std::once_flag once;
    std::call_once(once, [] {
        // Lives as long as the process; the enumerator must outlive the registration.
        static Notifier notifier;
        static IMMDeviceEnumerator* e{};
        if (SUCCEEDED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, kEnumeratorIid, reinterpret_cast<void**>(&e))))
            e->RegisterEndpointNotificationCallback(&notifier);
    });
}

LcError errorFor(HRESULT hr) {
    switch (hr) {
    case AUDCLNT_E_DEVICE_IN_USE: return LC_E_DEVICE_IN_USE;
    case AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED: return LC_E_EXCLUSIVE_DENIED;
    case AUDCLNT_E_UNSUPPORTED_FORMAT: return LC_E_FORMAT;
    case AUDCLNT_E_DEVICE_INVALIDATED: return LC_E_DEVICE_LOST;
    case E_NOTFOUND: return LC_E_NO_DEVICE;
    default: return LC_E_OUTPUT;
    }
}

class WasapiOutput final : public Output {
public:
    ~WasapiOutput() override { close(); }

    LcError open(const OutConfig& cfg, int rate, int bits, Ring* ring) override {
        close();
        ring_ = ring;
        cfg_ = cfg;
        underruns_ = 0;
        hr_ = 0;
        watchDevices();
        Ref<IMMDeviceEnumerator> e;
        if (!enumerator(e)) return LC_E_OUTPUT;
        HRESULT hr = findDevice(e.get(), cfg.device, device_);
        if (FAILED(hr)) { hr_ = hr; return LC_E_NO_DEVICE; }
        name_ = friendlyName(device_.get());
        const LcError r = cfg.exclusive ? openExclusive(rate, bits) : openShared(rate);
        if (r != LC_OK) { close(); return r; }

        if (FAILED(hr = client_->GetService(__uuidof(IAudioRenderClient), render_.putVoid())) ||
            FAILED(hr = client_->GetService(__uuidof(IAudioClock), clock_.putVoid()))) { hr_ = hr; close(); return errorFor(hr); }
        clock_->GetFrequency(&clockHz_);
        if (!cfg.exclusive) client_->GetService(__uuidof(ISimpleAudioVolume), volume_.putVoid());
        setVolume(level_);
        scratch_.resize(size_t(bufferFrames_) * 2);
        clearCounters();
        lost_ = false;
        return LC_OK;
    }

    bool start() override {
        if (!client_) return false;
        if (running_) return true;
        // The first buffer is filled before the stream starts, otherwise it opens with a buffer of silence.
        if (!primed_) { feed(true); primed_ = true; }
        const HRESULT hr = client_->Start();
        if (FAILED(hr) && hr != AUDCLNT_E_NOT_STOPPED) { hr_ = hr; if (hr == AUDCLNT_E_DEVICE_INVALIDATED) lost_ = true; return false; }
        running_ = true;
        ResetEvent(stop_);
        thread_ = std::thread([this] { run(); });
        return true;
    }

    void pause() override {
        if (thread_.joinable()) { SetEvent(stop_); thread_.join(); }
        if (client_ && running_) client_->Stop();
        running_ = false;
    }

    void reset() override {
        if (client_ && client_->Reset() == AUDCLNT_E_DEVICE_INVALIDATED) lost_ = true;
        if (ring_) ring_->clear();
        clearCounters();
        primed_ = false;
    }

    void close() override {
        pause();
        volume_.reset();
        clock_.reset();
        render_.reset();
        client_.reset();
        device_.reset();
        primed_ = false;
        clearCounters();
        format_ = {};
    }

    uint64_t played() override {
        if (!clock_ || !clockHz_) return 0;
        UINT64 pos{}, qpc{};
        if (FAILED(clock_->GetPosition(&pos, &qpc))) return lastPlayed_;
        double frames = double(pos) * format_.rate / double(clockHz_);
        if (running_ && qpc) {
            LARGE_INTEGER now, hz;
            QueryPerformanceCounter(&now);
            QueryPerformanceFrequency(&hz);
            const double age = double(now.QuadPart) / double(hz.QuadPart) - double(qpc) / 1e7;
            if (age > 0 && age < 0.1) frames += age * format_.rate;
        }
        const uint64_t silent = silence_.load(), real = audio_.load();
        const uint64_t f = frames > 0 ? uint64_t(frames) : 0;
        uint64_t p = std::min(f > silent ? f - silent : 0, real);
        if (p < lastPlayed_) p = lastPlayed_;  // the clock is smoothed, never let it step back
        return lastPlayed_ = p;
    }

    void setVolume(float v) override { level_ = v; if (volume_) volume_->SetMasterVolume(std::clamp(v, 0.f, 1.f), nullptr); }
    bool lost() const override { return lost_; }

private:
    void clearCounters() { silence_ = 0; audio_ = 0; lastPlayed_ = 0; leadLeft_ = uint64_t(cfg_.leadInMs) * uint64_t(format_.rate) / 1000; }

    HRESULT activate() {
        return device_->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, client_.putVoid());
    }

    LcError openExclusive(int rate, int bits) {
        HRESULT hr = activate();
        if (FAILED(hr)) { hr_ = hr; return errorFor(hr); }
        REFERENCE_TIME standard{}, minimum{};
        client_->GetDevicePeriod(&standard, &minimum);
        const REFERENCE_TIME wanted = std::clamp<REFERENCE_TIME>(REFERENCE_TIME(cfg_.bufferMs) * 10000, std::max<REFERENCE_TIME>(minimum, 10000), 5000000);
        HRESULT worst = AUDCLNT_E_UNSUPPORTED_FORMAT;
        // Every rate at full depth comes before any rate at reduced depth.
        const std::vector<Bits> full = bitsFor(bits, false), all = bitsFor(bits, cfg_.allowConversion);
        const std::vector<Bits> reduced(all.begin() + long(full.size()), all.end());
        for (const auto& depths : {full, reduced}) for (int r : ratesFor(rate, cfg_.allowConversion)) for (const Bits b : depths) {
            WAVEFORMATEXTENSIBLE w = wave(r, b.valid, b.container);
            for (int attempt = 0; ; ++attempt) {
                hr = client_->IsFormatSupported(AUDCLNT_SHAREMODE_EXCLUSIVE, &w.Format, nullptr);
                if (hr != AUDCLNT_E_DEVICE_IN_USE || attempt == 3) break;
                Sleep(120);
            }
            if (hr == AUDCLNT_E_DEVICE_IN_USE) { hr_ = hr; return errorFor(hr); }
            if (hr != S_OK) { if (hr != AUDCLNT_E_UNSUPPORTED_FORMAT && FAILED(hr)) worst = hr; continue; }
            // Event mode first. A few USB drivers accept the format but not the event, they are polled.
            for (const bool event : {true, false}) {
                hr = initialize(w, wanted, event);
                if (SUCCEEDED(hr)) { format_ = {r, b.valid, b.container, false}; return LC_OK; }
                worst = hr;
                if (hr == AUDCLNT_E_DEVICE_IN_USE || hr == AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED || hr == AUDCLNT_E_DEVICE_INVALIDATED) { hr_ = hr; return errorFor(hr); }
            }
        }
        hr_ = worst;
        return errorFor(worst);
    }

    HRESULT initialize(const WAVEFORMATEXTENSIBLE& w, REFERENCE_TIME period, bool event) {
        for (int attempt = 0; attempt < 4; ++attempt) {
            HRESULT hr = activate();
            if (FAILED(hr)) return hr;
            hr = client_->Initialize(AUDCLNT_SHAREMODE_EXCLUSIVE, event ? AUDCLNT_STREAMFLAGS_EVENTCALLBACK : 0,
                                     event ? period : period * 2, event ? period : 0, &w.Format, nullptr);
            if (hr == AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED) {
                UINT32 frames{};
                client_->GetBufferSize(&frames);
                period = REFERENCE_TIME(10000.0 * 1000 / w.Format.nSamplesPerSec * frames + 0.5);
                if (!event) period = (period + 1) / 2;
                continue;
            }
            if (hr == AUDCLNT_E_INVALID_DEVICE_PERIOD || hr == AUDCLNT_E_BUFFER_SIZE_ERROR) { period = std::max<REFERENCE_TIME>(period / 2, 30000); continue; }
            if (hr == AUDCLNT_E_DEVICE_IN_USE && attempt < 3) { Sleep(120); continue; }  // the last owner may still be letting go
            if (FAILED(hr)) return hr;
            UINT32 frames{};
            client_->GetBufferSize(&frames);
            bufferFrames_ = int(frames);
            event_ = event;
            if (event && FAILED(hr = client_->SetEventHandle(tick_))) return hr;
            return S_OK;
        }
        return AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED;
    }

    LcError openShared(int rate) {
        HRESULT hr = activate();
        if (FAILED(hr)) { hr_ = hr; return errorFor(hr); }
        WAVEFORMATEXTENSIBLE w = wave(rate, 32, 32, true);
        hr = client_->Initialize(AUDCLNT_SHAREMODE_SHARED,
                                 AUDCLNT_STREAMFLAGS_EVENTCALLBACK | 0x80000000u /*AUTOCONVERTPCM*/ | 0x08000000u /*SRC_DEFAULT_QUALITY*/,
                                 REFERENCE_TIME(std::max(cfg_.bufferMs, 40)) * 10000, 0, &w.Format, nullptr);
        if (FAILED(hr)) { hr_ = hr; return errorFor(hr); }
        UINT32 frames{};
        client_->GetBufferSize(&frames);
        bufferFrames_ = int(frames);
        event_ = true;
        if (FAILED(hr = client_->SetEventHandle(tick_))) { hr_ = hr; return errorFor(hr); }
        format_ = {rate, 32, 32, true};
        return LC_OK;
    }

    // One buffer's worth. In event-driven exclusive mode the whole buffer is ours on every tick.
    bool feed(bool first) {
        UINT32 room = UINT32(bufferFrames_);
        if (!first && (!cfg_.exclusive || !event_)) {
            UINT32 padding{};
            const HRESULT hr = client_->GetCurrentPadding(&padding);
            if (FAILED(hr)) return fail(hr);
            room -= std::min(room, padding);
            if (!room) return true;
        }
        BYTE* data{};
        const HRESULT hr = render_->GetBuffer(room, &data);
        if (FAILED(hr)) return hr == AUDCLNT_E_BUFFER_TOO_LARGE ? true : fail(hr);
        const int bytes = format_.containerBits / 8 * 2;
        UINT32 lead = UINT32(std::min<uint64_t>(leadLeft_, room));
        std::memset(data, 0, size_t(lead) * size_t(bytes));
        leadLeft_ -= lead;
        const size_t got = ring_->read(scratch_.data(), room - lead);
        packFrames(scratch_.data(), int(got), format_, data + size_t(lead) * size_t(bytes));
        const UINT32 gap = room - lead - UINT32(got);
        if (gap) {
            std::memset(data + (size_t(lead) + got) * size_t(bytes), 0, size_t(gap) * size_t(bytes));
            if (!ending_) underruns_++;
        }
        audio_ += got;
        // Silence after the last sample must not hold the position back.
        silence_ += lead + (ending_ ? 0 : gap);
        render_->ReleaseBuffer(room, 0);
        return true;
    }

    bool fail(HRESULT hr) { hr_ = hr; lost_ = true; return false; }

    void run() {
        const AudioThread com;
        DWORD task{};
        const HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &task);
        if (mmcss) AvSetMmThreadPriority(mmcss, AVRT_PRIORITY_CRITICAL);
        const HANDLE waits[] = {stop_, tick_};
        const DWORD poll = DWORD(std::max(1, bufferFrames_ * 1000 / format_.rate / 4));
        for (;;) {
            const DWORD w = event_ ? WaitForMultipleObjects(2, waits, FALSE, 2000) : WaitForSingleObject(stop_, poll);
            if (w == WAIT_OBJECT_0) break;
            if (event_ && w == WAIT_TIMEOUT) { fail(AUDCLNT_E_DEVICE_INVALIDATED); break; }
            if (!feed(false)) break;
        }
        if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    }

    OutConfig cfg_{};
    Ring* ring_{};
    Ref<IMMDevice> device_;
    Ref<IAudioClient> client_;
    Ref<IAudioRenderClient> render_;
    Ref<IAudioClock> clock_;
    Ref<ISimpleAudioVolume> volume_;
    UINT64 clockHz_{};
    HANDLE tick_{CreateEventW(nullptr, FALSE, FALSE, nullptr)};
    HANDLE stop_{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
    std::thread thread_;
    std::vector<int32_t> scratch_;
    std::atomic<uint64_t> silence_{0}, audio_{0};
    std::atomic<bool> lost_{false};
    uint64_t lastPlayed_{}, leadLeft_{};
    bool running_{}, primed_{}, event_{true};
    float level_{1};
};

} // namespace

AudioThread::AudioThread() : hr_(CoInitializeEx(nullptr, COINIT_MULTITHREADED)) {}
AudioThread::~AudioThread() { if (SUCCEEDED(hr_)) CoUninitialize(); }
std::unique_ptr<Output> makeOutput() { return std::make_unique<WasapiOutput>(); }

int outputDevices(LcDevice* out, int cap) {
    const AudioThread com;
    Ref<IMMDeviceEnumerator> e;
    if (!enumerator(e)) return 0;
    std::string preferred;
    {
        Ref<IMMDevice> d;
        LPWSTR id{};
        if (SUCCEEDED(e->GetDefaultAudioEndpoint(eRender, eConsole, d.put())) && SUCCEEDED(d->GetId(&id))) { preferred = narrow(id); CoTaskMemFree(id); }
    }
    Ref<IMMDeviceCollection> all;
    if (FAILED(e->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, all.put()))) return 0;
    UINT n{};
    all->GetCount(&n);
    for (UINT i = 0; i < n && int(i) < cap; ++i) {
        Ref<IMMDevice> d;
        LPWSTR id{};
        std::memset(&out[i], 0, sizeof out[i]);
        if (FAILED(all->Item(i, d.put())) || FAILED(d->GetId(&id))) continue;
        const std::string sid = narrow(id), name = friendlyName(d.get());
        CoTaskMemFree(id);
        std::strncpy(out[i].id, sid.c_str(), sizeof out[i].id - 1);
        std::strncpy(out[i].name, name.c_str(), sizeof out[i].name - 1);
        out[i].isDefault = sid == preferred;
    }
    return int(n);
}

int outputRates(const std::string& id, int bits) {
    const AudioThread com;
    Ref<IMMDeviceEnumerator> e;
    Ref<IMMDevice> d;
    Ref<IAudioClient> c;
    if (!enumerator(e) || FAILED(findDevice(e.get(), id, d)) ||
        FAILED(d->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, c.putVoid()))) return 0;
    int mask = 0;
    for (size_t i = 0; i < std::size(kRates); ++i) for (const Bits b : bitsFor(bits, false)) {
        WAVEFORMATEXTENSIBLE w = wave(kRates[i], b.valid, b.container);
        if (c->IsFormatSupported(AUDCLNT_SHAREMODE_EXCLUSIVE, &w.Format, nullptr) == S_OK) { mask |= 1 << i; break; }
    }
    return mask;
}

int deviceGeneration() { return gGeneration.load(); }
#endif
