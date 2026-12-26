// Lossless Companion audio engine, C ABI.
// Decoding is done by a minimal FFmpeg build, output by WASAPI (exclusive or shared).
// Everything that touches audio runs on native threads, so the UI process can never stall it.
#pragma once
#include <stdint.h>

#ifdef _WIN32
#define LC_API extern "C" __declspec(dllexport)
#else
#define LC_API extern "C" __attribute__((visibility("default")))
#endif

#pragma pack(push, 8)

enum LcCodecKind : int32_t { LC_LOSSLESS_INT = 0, LC_LOSSLESS_FLOAT = 1, LC_LOSSY = 2, LC_DSD = 3 };

struct LcInfo {
    double duration;
    int64_t totalFrames;
    int32_t sampleRate;
    int32_t bits;          // meaningful bits of the source, 0 for lossy
    int32_t channels;
    int32_t kind;          // LcCodecKind
    int32_t bitrate;       // bits per second, 0 when unknown
    int32_t hasCover;
    char codec[24];
    char container[24];
};

enum LcPlayState : int32_t { LC_STOPPED = 0, LC_OPENING = 1, LC_PLAYING = 2, LC_PAUSED = 3, LC_FAILED = 4 };

enum LcError : int32_t {
    LC_OK = 0,
    LC_E_FILE = 1,              // cannot open or decode the file
    LC_E_NO_DEVICE = 2,
    LC_E_DEVICE_IN_USE = 3,
    LC_E_EXCLUSIVE_DENIED = 4,  // "allow applications to take exclusive control" is off
    LC_E_FORMAT = 5,            // the device takes no format that keeps every bit
    LC_E_DEVICE_LOST = 6,
    LC_E_OUTPUT = 7,
};

struct LcState {
    int32_t state;         // LcPlayState
    int32_t error;         // LcError
    int64_t token;         // caller's id of the track being heard
    int64_t endedToken;    // last track that played to its end with nothing after it, 0 otherwise
    double position;
    double duration;
    int32_t srcRate;
    int32_t srcBits;
    int32_t srcKind;
    int32_t srcChannels;
    int32_t outRate;
    int32_t outValidBits;
    int32_t outContainerBits;
    int32_t outExclusive;
    int32_t resampled;     // 1 when the rate had to be converted
    int32_t bitPerfect;    // 1 when every source sample reaches the device unchanged
    int32_t bufferFrames;
    int32_t underruns;
    int32_t hresult;
    int32_t deviceGeneration; // changes whenever Windows reports a device change
    int32_t nextQueued;    // 1 when the following track is already decoded into the same stream
    int32_t reserved;
    char device[256];      // UTF-8
};

struct LcLevels {
    float rmsL, rmsR;      // linear, 0..1 full scale, what is being heard now
    float peakL, peakR;
};

struct LcDevice {
    char id[512];
    char name[256];
    int32_t isDefault;
    int32_t reserved;
};

#pragma pack(pop)

typedef struct LcEngine LcEngine;
typedef void (*LcTagFn)(void* ctx, const char* key, const char* value);

LC_API int32_t lc_version();

// --- files ---------------------------------------------------------------------------------
LC_API int32_t lc_probe(const char* path, LcInfo* info, LcTagFn tags, void* ctx);
// Copies the embedded cover. Returns its size; call with cap 0 to ask for the size.
LC_API int32_t lc_cover(const char* path, uint8_t* out, int32_t cap);
// Decodes the first and the last stretch, so a truncated or damaged file is caught when scanning.
LC_API int32_t lc_check(const char* path);
// Loudness for the waveform and the VU reference: one RMS and one peak per channel every 50 ms,
// a byte each (0 = silence, 1..255 = -90..0 dBFS). `out` receives four planes one after the other:
// rmsL, rmsR, peakL, peakR, each `cap` long. Returns the number of windows, or -1.
LC_API int32_t lc_loudness(const char* path, uint8_t* out, int32_t cap, const volatile int32_t* cancel);
// Decodes everything and hashes the samples, for bit-exactness checks. md5 is 16 bytes in the
// FLAC convention (interleaved little endian at the source width). Returns frames, or -1.
LC_API int64_t lc_md5(const char* path, uint8_t* md5, uint8_t* storedFlacMd5, const volatile int32_t* cancel);

// --- devices -------------------------------------------------------------------------------
LC_API int32_t lc_devices(LcDevice* out, int32_t cap);
// Bit i set: rate i of {44.1, 48, 88.2, 96, 176.4, 192, 352.8, 384, 705.6, 768} kHz works in
// exclusive mode at `bits` or wider.
LC_API int32_t lc_device_rates(const char* id, int32_t bits);

// --- playback ------------------------------------------------------------------------------
LC_API LcEngine* lc_create();
LC_API void lc_destroy(LcEngine*);
// Takes effect the next time the device is opened.
LC_API void lc_set_output(LcEngine*, const char* deviceId, int32_t exclusive, int32_t bufferMs,
                          int32_t allowConversion, int32_t leadInMs);
LC_API void lc_play(LcEngine*, const char* path, double start, int64_t token, int32_t paused);
// The track to continue into without a gap. An empty path clears it.
LC_API void lc_set_next(LcEngine*, const char* path, int64_t token);
LC_API void lc_pause(LcEngine*);
LC_API void lc_resume(LcEngine*);
LC_API void lc_seek(LcEngine*, double seconds);
LC_API void lc_stop(LcEngine*);
// Lets go of the device but keeps the place, so another app can use it while paused.
LC_API void lc_release(LcEngine*);
// Shared mode only. Exclusive output never touches the samples.
LC_API void lc_set_volume(LcEngine*, float linear);
LC_API void lc_state(LcEngine*, LcState*);
LC_API void lc_levels(LcEngine*, LcLevels*);
