#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <initguid.h>
#include <windows.h>
#include <objbase.h>
#include <mmsystem.h>
#include <audioclient.h>
#include <audiopolicy.h>
#include <functiondiscoverykeys_devpkey.h>
#include <mmdeviceapi.h>
#include <ksmedia.h>
#include <propsys.h>
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <deque>
#include <mutex>
#include <set>
#include <thread>
#include "sim.h"

namespace sim {
static std::recursive_mutex gm;
static Script gs[2];
static int gEpoch[2];
static Stats gst;
static std::vector<int32_t> gcap[2];
static const wchar_t* kIds[2] = {L"dac", L"other"};

double now() {
    LARGE_INTEGER n, h;
    QueryPerformanceCounter(&n);
    QueryPerformanceFrequency(&h);
    return double(n.QuadPart) / double(h.QuadPart);
}
struct Client;
static std::set<Client*> gClients;
static Client* gOwner[2];

template <class I> struct Obj : I {
    LONG refs = 1;
    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&refs); }
    ULONG STDMETHODCALLTYPE Release() override {
        std::lock_guard l(gm);
        const LONG r = InterlockedDecrement(&refs);
        if (!r) delete this;
        return ULONG(r);
    }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void** o) override { *o = this; AddRef(); return S_OK; }
    virtual ~Obj() = default;
};

struct Client : Obj<IAudioClient> {
    int dev, epoch;
    bool init = false, excl = false, event = false, running = false;
    WAVEFORMATEXTENSIBLE w{};
    UINT32 frames = 0;
    HANDLE ev = nullptr;
    std::deque<int32_t> q;   // interleaved
    uint64_t consumed = 0;
    double startedAt = 0;
    uint64_t base = 0;
    std::vector<BYTE> pending;
    Client(int d) : dev(d), epoch(gEpoch[d]) { gClients.insert(this); gst.objects++; }
    ~Client() override {
        gClients.erase(this);
        gst.objects--;
        if (init) {
            gst.liveInitialized--;
            (excl ? gst.exclLive : gst.sharedLive)[dev]--;
            if (gOwner[dev] == this) { gOwner[dev] = nullptr; gst.freedAt = now(); }
        }
    }
    bool dead() const { return epoch != gEpoch[dev] || !gs[dev].plugged; }
#define DEAD std::lock_guard l(gm); if (dead()) return AUDCLNT_E_DEVICE_INVALIDATED

    void advance() {
        if (!running) return;
        if (dead()) return;
        if (!gs[dev].events) { startedAt = now(); base = consumed; return; }
        const uint64_t target = base + uint64_t((now() - startedAt) * w.Format.nSamplesPerSec);
        if (target <= consumed) return;
        const uint64_t step = target - consumed;
        const uint64_t have = std::min<uint64_t>(step, q.size() / 2);
        gcap[dev].insert(gcap[dev].end(), q.begin(), q.begin() + long(have * 2));
        q.erase(q.begin(), q.begin() + long(have * 2));
        gst.underrunFrames += int(step - have);
        const bool tick = target / frames != consumed / frames;
        consumed = target;
        if (tick && ev) SetEvent(ev);
    }

    HRESULT STDMETHODCALLTYPE Initialize(AUDCLNT_SHAREMODE mode, DWORD flags, REFERENCE_TIME dur, REFERENCE_TIME, const WAVEFORMATEX* f, LPCGUID) override {
        DEAD;
        gst.initCalls++;
        if (init) return AUDCLNT_E_ALREADY_INITIALIZED;
        std::memcpy(&w, f, sizeof w);
        excl = mode == AUDCLNT_SHAREMODE_EXCLUSIVE;
        event = (flags & AUDCLNT_STREAMFLAGS_EVENTCALLBACK) != 0;
        if (excl && !gs[dev].allowExclusive) return AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED;
        if (excl && gOwner[dev]) { gst.overlaps++; return AUDCLNT_E_DEVICE_IN_USE; }
        if (now() < gs[dev].busyUntil || gOwner[dev]) return AUDCLNT_E_DEVICE_IN_USE;
        frames = UINT32(double(dur) * f->nSamplesPerSec / 1e7 + 0.5);
        if (excl && gs[dev].alignOnce && frames % 128) {
            gs[dev].alignOnce = false;
            frames = (frames / 128 + 1) * 128;
            return AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED;
        }
        init = true;
        gst.inits++;
        gst.liveInitialized++;
        gst.maxLive = std::max(gst.maxLive, gst.liveInitialized);
        (excl ? gst.exclLive : gst.sharedLive)[dev]++;
        if (excl) gOwner[dev] = this;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetBufferSize(UINT32* n) override { DEAD; *n = frames; return S_OK; }
    HRESULT STDMETHODCALLTYPE GetStreamLatency(REFERENCE_TIME* r) override { *r = 0; return S_OK; }
    HRESULT STDMETHODCALLTYPE GetCurrentPadding(UINT32* n) override { DEAD; advance(); *n = UINT32(q.size() / 2); return S_OK; }
    HRESULT STDMETHODCALLTYPE IsFormatSupported(AUDCLNT_SHAREMODE mode, const WAVEFORMATEX* f, WAVEFORMATEX**) override {
        DEAD;
        if (now() < gs[dev].formatBusyUntil) return AUDCLNT_E_DEVICE_IN_USE;
        if (mode != AUDCLNT_SHAREMODE_EXCLUSIVE) return S_OK;
        const auto* x = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(f);
        const DWORD r = f->nSamplesPerSec;
        const bool rate = r == 44100 || r == 48000 || r == 88200 || r == 96000 || r == 176400 || r == 192000 || r == 352800 || r == 384000;
        const int v = x->Samples.wValidBitsPerSample, c = f->wBitsPerSample;
        return rate && f->nChannels == 2 && v == c && (c == 16 || c == 24 || c == 32) ? S_OK : AUDCLNT_E_UNSUPPORTED_FORMAT;
    }
    HRESULT STDMETHODCALLTYPE GetMixFormat(WAVEFORMATEX**) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetDevicePeriod(REFERENCE_TIME* a, REFERENCE_TIME* b) override { DEAD; if (a) *a = 100000; if (b) *b = 30000; return S_OK; }
    HRESULT STDMETHODCALLTYPE Start() override {
        DEAD;
        if (!init) return AUDCLNT_E_NOT_INITIALIZED;
        if (running) return AUDCLNT_E_NOT_STOPPED;
        if (gs[dev].startFails) return HRESULT(gs[dev].startFails);
        if (event && !ev) return AUDCLNT_E_EVENTHANDLE_NOT_SET;
        running = true;
        startedAt = now();
        base = consumed;
        if (ev && gs[dev].events) SetEvent(ev);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Stop() override { DEAD; if (!running) return S_FALSE; advance(); running = false; return S_OK; }
    HRESULT STDMETHODCALLTYPE Reset() override { DEAD; if (running) return AUDCLNT_E_NOT_STOPPED; q.clear(); consumed = base = 0; return S_OK; }
    HRESULT STDMETHODCALLTYPE SetEventHandle(HANDLE h) override { DEAD; ev = h; return S_OK; }
    HRESULT STDMETHODCALLTYPE GetService(REFIID iid, void** out) override;
};

struct Render : Obj<IAudioRenderClient> {
    Client* c;
    Render(Client* c) : c(c) { c->AddRef(); }
    ~Render() override { c->Release(); }
    HRESULT STDMETHODCALLTYPE GetBuffer(UINT32 n, BYTE** data) override {
        std::lock_guard l(gm);
        if (c->dead()) return AUDCLNT_E_DEVICE_INVALIDATED;
        c->advance();
        const size_t queued = c->q.size() / 2;
        if (c->excl && c->event) { if (n != c->frames) return AUDCLNT_E_BUFFER_SIZE_ERROR; if (queued > c->frames) return AUDCLNT_E_BUFFER_TOO_LARGE; }
        else if (queued + n > c->frames) return AUDCLNT_E_BUFFER_TOO_LARGE;
        c->pending.assign(size_t(n) * c->w.Format.nBlockAlign, 0xAA);
        *data = c->pending.data();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE ReleaseBuffer(UINT32 n, DWORD) override {
        std::lock_guard l(gm);
        if (c->dead()) return AUDCLNT_E_DEVICE_INVALIDATED;
        const BYTE* p = c->pending.data();
        const int bytes = c->w.Format.wBitsPerSample / 8;
        const bool flt = c->w.SubFormat.Data1 == WAVE_FORMAT_IEEE_FLOAT;
        for (UINT32 i = 0; i < n * 2; ++i, p += bytes) {
            uint32_t v = 0;
            if (flt) { float f; std::memcpy(&f, p, 4); v = uint32_t(int32_t(std::min(2147483520.0, f * 2147483648.0))); }
            else for (int b = 0; b < bytes; ++b) v |= uint32_t(p[b]) << (32 - 8 * bytes + 8 * b);
            c->q.push_back(int32_t(v));
        }
        return S_OK;
    }
};

struct ClockSvc : Obj<IAudioClock> {
    Client* c;
    ClockSvc(Client* c) : c(c) { c->AddRef(); }
    ~ClockSvc() override { c->Release(); }
    HRESULT STDMETHODCALLTYPE GetFrequency(UINT64* f) override { *f = UINT64(c->w.Format.nSamplesPerSec) * c->w.Format.nBlockAlign; return S_OK; }
    HRESULT STDMETHODCALLTYPE GetPosition(UINT64* pos, UINT64* qpc) override {
        std::lock_guard l(gm);
        if (c->dead()) return AUDCLNT_E_DEVICE_INVALIDATED;
        c->advance();
        *pos = c->consumed * c->w.Format.nBlockAlign;
        if (qpc) *qpc = UINT64(now() * 1e7);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetCharacteristics(DWORD* d) override { *d = 0; return S_OK; }
};

struct Volume : Obj<ISimpleAudioVolume> {
    Client* c;
    Volume(Client* c) : c(c) { c->AddRef(); }
    ~Volume() override { c->Release(); }
    HRESULT STDMETHODCALLTYPE SetMasterVolume(float, LPCGUID) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE GetMasterVolume(float* f) override { *f = 1; return S_OK; }
    HRESULT STDMETHODCALLTYPE SetMute(const BOOL, LPCGUID) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE GetMute(BOOL* b) override { *b = 0; return S_OK; }
};

HRESULT Client::GetService(REFIID iid, void** out) {
    DEAD;
    if (!init) return AUDCLNT_E_NOT_INITIALIZED;
    if (iid == __uuidof(IAudioRenderClient)) *out = static_cast<IAudioRenderClient*>(new Render(this));
    else if (iid == __uuidof(IAudioClock)) *out = static_cast<IAudioClock*>(new ClockSvc(this));
    else if (iid == __uuidof(ISimpleAudioVolume)) *out = static_cast<ISimpleAudioVolume*>(new Volume(this));
    else return E_NOINTERFACE;
    return S_OK;
}

struct Props : Obj<IPropertyStore> {
    HRESULT STDMETHODCALLTYPE GetCount(DWORD* n) override { *n = 0; return S_OK; }
    HRESULT STDMETHODCALLTYPE GetAt(DWORD, PROPERTYKEY*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetValue(REFPROPERTYKEY, PROPVARIANT* v) override {
        v->vt = VT_LPWSTR;
        v->pwszVal = static_cast<wchar_t*>(CoTaskMemAlloc(32));
        wcscpy(v->pwszVal, L"Sim DAC");
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetValue(REFPROPERTYKEY, REFPROPVARIANT) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE Commit() override { return S_OK; }
};

struct Device : Obj<IMMDevice> {
    int dev;
    Device(int d) : dev(d) {}
    HRESULT STDMETHODCALLTYPE Activate(REFIID, DWORD, PROPVARIANT*, void** out) override {
        std::lock_guard l(gm);
        if (!gs[dev].plugged) { *out = nullptr; return AUDCLNT_E_DEVICE_INVALIDATED; }
        *out = static_cast<IAudioClient*>(new Client(dev));
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE OpenPropertyStore(DWORD, IPropertyStore** p) override { *p = new Props; return S_OK; }
    HRESULT STDMETHODCALLTYPE GetId(LPWSTR* id) override { *id = static_cast<wchar_t*>(CoTaskMemAlloc(32)); wcscpy(*id, kIds[dev]); return S_OK; }
    HRESULT STDMETHODCALLTYPE GetState(DWORD* s) override { *s = gs[dev].plugged ? DEVICE_STATE_ACTIVE : DEVICE_STATE_UNPLUGGED; return S_OK; }
};

struct Collection : Obj<IMMDeviceCollection> {
    HRESULT STDMETHODCALLTYPE GetCount(UINT* n) override { *n = 2; return S_OK; }
    HRESULT STDMETHODCALLTYPE Item(UINT i, IMMDevice** d) override { *d = new Device(int(i)); return S_OK; }
};

static IMMNotificationClient* gNotify;
struct Enumerator : Obj<IMMDeviceEnumerator> {
    HRESULT STDMETHODCALLTYPE EnumAudioEndpoints(EDataFlow, DWORD, IMMDeviceCollection** c) override { *c = new Collection; return S_OK; }
    HRESULT STDMETHODCALLTYPE GetDefaultAudioEndpoint(EDataFlow, ERole, IMMDevice** d) override { *d = new Device(0); return S_OK; }
    HRESULT STDMETHODCALLTYPE GetDevice(LPCWSTR id, IMMDevice** d) override {
        for (int i = 0; i < 2; ++i) if (!wcscmp(id, kIds[i])) { *d = new Device(i); return S_OK; }
        return E_NOTFOUND;
    }
    HRESULT STDMETHODCALLTYPE RegisterEndpointNotificationCallback(IMMNotificationClient* n) override { gNotify = n; return S_OK; }
    HRESULT STDMETHODCALLTYPE UnregisterEndpointNotificationCallback(IMMNotificationClient*) override { return S_OK; }
};

static void ticker() {
    for (;;) {
        Sleep(1);
        std::lock_guard l(gm);
        for (Client* c : gClients) c->advance();
    }
}

Script& script(int d) { return gs[d]; }
void plug(int d, bool in) {
    {
        std::lock_guard l(gm);
        gs[d].plugged = in;
        if (!in) { gEpoch[d]++; if (gOwner[d]) { gOwner[d] = nullptr; gst.freedAt = now(); } }
    }
    if (gNotify) gNotify->OnDeviceStateChanged(kIds[d], in ? DEVICE_STATE_ACTIVE : DEVICE_STATE_UNPLUGGED);
}
Stats stats() {
    std::lock_guard l(gm);
    Stats s = gst;
    s.held = gOwner[0] ? 0 : gOwner[1] ? 1 : -1;
    return s;
}
void lock() { gm.lock(); }
void unlock() { gm.unlock(); }
std::vector<int32_t> capture(int d) { std::lock_guard l(gm); return gcap[d]; }
size_t captured(int d) { std::lock_guard l(gm); return gcap[d].size() / 2; }
void clearCapture() { std::lock_guard l(gm); gcap[0].clear(); gcap[1].clear(); }
bool clock(int d, uint64_t& frames, int& rate) {
    std::lock_guard l(gm);
    for (Client* c : gClients) if (c->dev == d && c->init && !c->dead()) {
        c->advance();
        frames = c->consumed;
        rate = int(c->w.Format.nSamplesPerSec);
        return true;
    }
    return false;
}
} // namespace sim

extern "C" HRESULT SimCoCreateInstance(REFCLSID, IUnknown*, DWORD, REFIID, void** out) {
    static std::once_flag once;
    std::call_once(once, [] { timeBeginPeriod(1); std::thread(sim::ticker).detach(); });
    *out = static_cast<IMMDeviceEnumerator*>(new sim::Enumerator);
    return S_OK;
}
