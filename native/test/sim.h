// Simulated WASAPI endpoint: exclusivity, reference counts, real-time event clock, captured output.
#pragma once
#include <cstdint>
#include <string>
#include <vector>

namespace sim {
struct Script {
    double busyUntil = 0;        // another program holds the DAC until this time (now() seconds); 1e18 = forever
    double formatBusyUntil = 0;  // IsFormatSupported answers DEVICE_IN_USE until then
    bool plugged = true;
    bool events = true;          // false: the clock and the event stop (sleep)
    bool allowExclusive = true;
    long startFails = 0;         // HRESULT returned by Start()
    bool alignOnce = false;
};
struct Stats {
    int liveInitialized = 0;     // initialized, unreleased IAudioClient objects (any device)
    int maxLive = 0;
    int held = -1;               // device index owned exclusively, -1 none
    int sharedLive[2] = {0, 0};
    int exclLive[2] = {0, 0};
    int inits = 0;               // successful Initialize calls
    int initCalls = 0;
    int overlaps = 0;            // exclusive Initialize attempted while we already hold the device
    int underrunFrames = 0;
    int objects = 0;             // live mock clients, initialized or not
    double freedAt = 0;          // when the exclusive owner last let go
};
double now();
Script& script(int dev);         // 0 = "dac" (default), 1 = "other"
void plug(int dev, bool in);     // unplugging invalidates every client made before
Stats stats();
void lock();
void unlock();
// What reached the converter on a device, stereo, signal in the top bits.
std::vector<int32_t> capture(int dev);
size_t captured(int dev);        // frames
void clearCapture();
// Frames the live stream on `dev` has played since its last Reset, and its rate.
bool clock(int dev, uint64_t& frames, int& rate);
}
