// Drives the public lc_* API against the simulated DAC. Prints measured numbers; FAIL marks an unmet expectation.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <audioclient.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <functional>
#include <string>
#include <vector>
#include "lcengine.h"
#include "sim.h"

static LcEngine* E;
static int fails;
static void ok(const char* name, bool c) { printf("  %s %s\n", c ? "ok  " : "FAIL", name); if (!c) fails++; fflush(stdout); }
static LcState st() { LcState s; lc_state(E, &s); return s; }
static bool until(const std::function<bool()>& f, double secs = 8) {
    const double end = sim::now() + secs;
    while (sim::now() < end) { if (f()) return true; Sleep(2); }
    return false;
}
static bool state(int want, double secs = 8) { return until([&] { return st().state == want; }, secs); }
static void show(const char* tag) {
    const LcState s = st(); const auto x = sim::stats();
    printf("    [%s] state=%d err=%d hr=%08x pos=%.3f out=%d/%d/%d excl=%d | held=%d live=%d inits=%d\n", tag, s.state, s.error, unsigned(s.hresult), s.position,
           s.outRate, s.outValidBits, s.outContainerBits, s.outExclusive, x.held, x.liveInitialized, x.inits);
    fflush(stdout);
}
static std::vector<int32_t> ref(const char* name) {
    FILE* f = fopen((std::string(name) + ".raw").c_str(), "rb");
    fseek(f, 0, SEEK_END); const long n = ftell(f); rewind(f);
    std::vector<int32_t> v(size_t(n) / 4);
    if (fread(v.data(), 4, v.size(), f) != v.size()) exit(2);
    fclose(f);
    return v;
}
static void output(const char* dev = "dac", int excl = 1, int buf = 40, int lead = 250) { lc_set_output(E, dev, excl, buf, excl ? 0 : 1, lead); }
static void fresh() {
    if (E) lc_destroy(E);
    sim::script(0) = {}; sim::script(1) = {};
    sim::plug(0, true); sim::plug(1, true);
    sim::clearCapture();
    E = lc_create();
    output();
}
static bool playing(const char* path, double start = 0, int token = 1) {
    lc_play(E, path, start, token, 0);
    return state(LC_PLAYING);
}
static bool freed() { return sim::stats().liveInitialized == 0 && sim::stats().held < 0; }
static void stopAll() { lc_stop(E); until([] { return st().state == LC_STOPPED && st().outRate == 0; }); }
// Compares capture[from...] with src[at...] for n frames; returns the first differing frame or -1.
static long diff(const std::vector<int32_t>& cap, size_t from, const std::vector<int32_t>& src, size_t at, size_t n) {
    if ((from + n) * 2 > cap.size() || (at + n) * 2 > src.size()) return -2;
    for (size_t i = 0; i < n * 2; ++i) if (cap[from * 2 + i] != src[at * 2 + i]) return long(i / 2);
    return -1;
}
static size_t zeros(const std::vector<int32_t>& c, size_t from) { size_t i = from; while (i * 2 < c.size() && !c[i * 2] && !c[i * 2 + 1]) ++i; return i - from; }

// The capture without the silence played after the last sample, before the device was closed.
static std::vector<int32_t> trimmed(std::vector<int32_t> c) {
    size_t n = c.size() / 2;
    while (n && !c[n * 2 - 2] && !c[n * 2 - 1]) --n;
    printf("    trailing silence %zu frames\n", c.size() / 2 - n);
    c.resize(n * 2);
    return c;
}
static void s1() {
    printf("1. play takes, stop/release/destroy free\n");
    const char* files[] = {"a44.flac", "c96.flac", "d192.flac"};
    const int rate[] = {44100, 96000, 192000}, bits[] = {16, 24, 24};
    for (int i = 0; i < 3; ++i) {
        fresh();
        ok("playing", playing(files[i]));
        auto x = sim::stats(); const LcState s = st();
        printf("    %s -> %d %d/%d\n", files[i], s.outRate, s.outValidBits, s.outContainerBits);
        ok("DAC held by one client, format as source", x.held == 0 && x.liveInitialized == 1 && s.outRate == rate[i] && s.outValidBits == bits[i] && s.outContainerBits == bits[i] && s.bitPerfect);
        double worst[3] = {};
        for (int how = 0; how < 3; ++how) for (int k = 0; k < 10; ++k) {
            if (!playing(files[i])) { ok("restart", false); return; }
            Sleep(30 + k * 7);
            const double t = sim::now();
            if (how == 0) lc_stop(E); else if (how == 1) lc_release(E); else { lc_destroy(E); E = nullptr; }
            if (!until([] { return freed(); }, 3)) { ok("freed", false); return; }
            worst[how] = std::max(worst[how], (sim::stats().freedAt - t) * 1000);
            if (how == 2) { E = lc_create(); output(); }
        }
        printf("    freed after (worst of 10): stop %.2f ms, release %.2f ms, destroy %.2f ms\n", worst[0], worst[1], worst[2]);
        ok("no leaked client objects", sim::stats().objects == 0);
    }
    // stop while the worker is busy retrying a device in use
    fresh(); sim::script(0).busyUntil = 1e18;
    lc_play(E, "a44.flac", 0, 1, 0); Sleep(30);
    const double t = sim::now(); lc_stop(E); state(LC_STOPPED);
    printf("    stop while waiting on a busy DAC: STOPPED after %.0f ms\n", (sim::now() - t) * 1000);
    ok("nothing held", freed());
}

static void s2() {
    printf("2. pause keeps, release frees, resume continues\n");
    const char* files[] = {"a44.flac", "c96.flac", "d192.flac"}; const char* names[] = {"a44", "c96", "d192"};
    const int rate[] = {44100, 96000, 192000};
    for (int i = 0; i < 3; ++i) for (int fromPause = 1; fromPause >= 0; --fromPause) {
        fresh(); const auto src = ref(names[i]); const size_t lead = size_t(rate[i]) / 4;
        playing(files[i]); Sleep(800);
        if (fromPause) { lc_pause(E); state(LC_PAUSED); Sleep(150); ok("pause keeps the DAC", sim::stats().held == 0); }
        lc_release(E); until([] { return freed() && st().state == LC_PAUSED && st().outRate == 0; });
        const double pos = st().position; const size_t n1 = sim::captured(0);
        Sleep(100);
        ok("released, paused, position kept", freed() && std::fabs(st().position - double(n1 - lead) / rate[i]) < .05);
        lc_resume(E); state(LC_PLAYING); ok("resume takes it again", sim::stats().held == 0);
        until([] { return st().state == LC_STOPPED; });
        const auto cap = trimmed(sim::capture(0));
        const size_t heard = n1 - lead;
        const long d1 = diff(cap, lead, src, 0, heard);
        const size_t z = zeros(cap, n1); const size_t rest = cap.size() / 2 - n1 - z;
        const long shift = long(src.size() / 2) - long(heard) - long(rest);   // >0 lost, <0 repeated
        const long d2 = diff(cap, n1 + z, src, src.size() / 2 - rest, rest);
        printf("    %s release from %s: pos %.5f, before=%zu after=%zu lead=%zu, lost(+)/repeated(-)=%ld frames, mismatch %ld/%ld\n",
               names[i], fromPause ? "pause" : "play", pos, heard, rest, z, shift, d1, d2);
        ok("sample exact across release", d1 == -1 && d2 == -1 && shift == 0);
        ok("freed at end", freed());
    }
    fresh(); const auto src = ref("c96");
    playing("c96.flac"); Sleep(500); lc_release(E); until([] { return freed(); });
    lc_seek(E, 1.5); until([] { return std::fabs(st().position - 1.5) < .001; }, 2);
    ok("seek while released: position 1.5, DAC still free", std::fabs(st().position - 1.5) < .001 && freed() && st().state == LC_PAUSED);
    sim::clearCapture(); lc_resume(E); until([] { return st().state == LC_STOPPED && sim::stats().liveInitialized == 0; });
    const auto cap = trimmed(sim::capture(0)); const size_t z = zeros(cap, 0);
    ok("resume after seek is sample exact from 1.5 s", z == 24000 && cap.size() / 2 - z == src.size() / 2 - 144000 && diff(cap, z, src, 144000, cap.size() / 2 - z) == -1);
}

static void s3() {
    printf("3. end of queue frees; song change\n");
    const auto a = ref("a44"), b = ref("b44"), c = ref("c96"), d = ref("d192");
    fresh(); sim::clearCapture(); const auto i0 = sim::stats().inits;
    playing("a44.flac", 0, 1); lc_set_next(E, "b44.wav", 2);
    until([] { return st().token == 2; }); ok("no reopen across same format", sim::stats().inits == i0 + 1);
    until([] { return st().state == LC_STOPPED; });
    const double ended = sim::now(); const auto cap = trimmed(sim::capture(0));
    ok("end of last song frees the DAC", freed() && st().endedToken == 2);
    std::vector<int32_t> both(a); both.insert(both.end(), b.begin(), b.end());
    const long m = diff(cap, 11025, both, 0, both.size() / 2);
    printf("    captured %zu, expected %zu, first mismatch %ld, freed %.0f ms before state seen\n", cap.size() / 2, both.size() / 2 + 11025, m, (ended - sim::stats().freedAt) * 1000);
    ok("gapless bit exact", m == -1 && cap.size() / 2 == both.size() / 2 + 11025);

    const char* pairs[][2] = {{"a44", "c96"}, {"c96", "d192"}, {"d192", "a44"}};
    for (auto& p : pairs) {
        fresh(); const int before = sim::stats().inits, ov = sim::stats().overlaps;
        const auto x = ref(p[0]), y = ref(p[1]);
        playing((std::string(p[0]) + ".flac").c_str(), 0, 1); lc_set_next(E, (std::string(p[1]) + ".flac").c_str(), 2);
        until([] { return st().state == LC_STOPPED; }, 12);
        const auto cp = trimmed(sim::capture(0));
        const size_t l1 = zeros(cp, 0), at = l1 + x.size() / 2, l2 = zeros(cp, at);
        printf("    %s->%s: opens %d, max live %d, overlaps %d, lead %zu/%zu, captured %zu of %zu\n", p[0], p[1], sim::stats().inits - before,
               sim::stats().maxLive, sim::stats().overlaps - ov, l1, l2, cp.size() / 2, at + l2 + y.size() / 2);
        ok("one reopen, never two, both bit exact", sim::stats().inits - before == 2 && sim::stats().maxLive == 1 && diff(cp, l1, x, 0, x.size() / 2) == -1 &&
           diff(cp, at + l2, y, 0, y.size() / 2) == -1 && cp.size() / 2 == at + l2 + y.size() / 2 && freed());
    }
    fresh(); const int before = sim::stats().inits;
    playing("a44.flac", 0, 1); Sleep(300); lc_play(E, "b44.wav", 0, 2, 0); until([] { return st().token == 2 && st().state == LC_PLAYING; });
    ok("lc_play same format does not reopen", sim::stats().inits == before + 1);
    lc_play(E, "c96.flac", 0, 3, 0); until([] { return st().token == 3 && st().state == LC_PLAYING; });
    ok("lc_play other rate reopens once", sim::stats().inits == before + 2 && sim::stats().maxLive == 1);
    stopAll();
    fresh(); sim::script(0).alignOnce = true;
    ok("BUFFER_SIZE_NOT_ALIGNED handled (buffer 40 ms)", playing("a44.flac") && sim::stats().liveInitialized == 1);
    printf("    frames=%d\n", st().bufferFrames);
    stopAll(); ok("freed", freed());
}

static unsigned rnd = 12345;
static int roll(int n) { rnd = rnd * 1664525u + 1013904223u; return int((rnd >> 16) % unsigned(n)); }
static void s4() {
    printf("4. random commands, seed 12345\n");
    fresh();
    const char* files[] = {"a44.flac", "b44.wav", "c96.flac", "d192.flac", "long44.flac", "nope.flac"};
    int stuck = 0, notFreed = 0, stops = 0; double slowest = 0;
    for (int i = 0; i < 1500; ++i) {
        const int op = roll(10);
        if (op == 0 || op == 1) lc_play(E, files[roll(6)], roll(20) / 10.0, i + 1, roll(4) == 0);
        else if (op == 2) lc_stop(E);
        else if (op == 3) lc_seek(E, roll(45) / 10.0);
        else if (op == 4) lc_set_next(E, roll(5) ? files[roll(5)] : "", i + 100000);
        else if (op == 5) lc_pause(E);
        else if (op == 6) lc_resume(E);
        else if (op == 7) lc_release(E);
        else if (op == 8) lc_play(E, files[4], 0, i + 1, 0);
        else { LcLevels v; lc_levels(E, &v); }
        const int w = roll(10);
        if (w > 3) Sleep(DWORD(w == 9 ? 60 + roll(120) : roll(12)));
        if (i % 25 == 24) {
            const double t = sim::now(); lc_stop(E); stops++;
            if (!until([] { return st().state == LC_STOPPED && st().outRate == 0; }, 3)) stuck++;
            slowest = std::max(slowest, sim::now() - t);
            if (!freed()) notFreed++;
        }
        if (sim::stats().liveInitialized > 1) notFreed++;
    }
    const auto x = sim::stats();
    printf("    1500 ops, %d stops: stuck %d, not freed %d, overlaps %d, max live %d, slowest stop %.0f ms, inits %d\n", stops, stuck, notFreed, x.overlaps, x.maxLive, slowest * 1000, x.inits);
    ok("alive after storm", playing("a44.flac"));
    lc_destroy(E); E = nullptr;
    ok("never stuck, no leak", !stuck && !notFreed && !x.overlaps && x.maxLive == 1 && sim::stats().objects == 0 && freed());
}

static void recover(const char* tag) {
    lc_resume(E); Sleep(700); show((std::string(tag) + ": after lc_resume").c_str());
    lc_play(E, "a44.flac", 1.0, 9, 0); Sleep(500); show((std::string(tag) + ": after lc_play").c_str());
}
static void report(const char* tag) { show(tag); printf("      DAC free: %s\n", freed() ? "yes" : "NO"); }
static void s5() {
    printf("5. scripted failures\n");
    for (int ms : {100, 250, 600}) {
        fresh(); sim::script(0).busyUntil = sim::now() + ms / 1000.0;
        const double t = sim::now(); lc_play(E, "a44.flac", 0, 1, 0);
        until([] { return st().state == LC_PLAYING || st().state == LC_FAILED; });
        printf("    5a Initialize busy %d ms: after %.0f ms\n", ms, (sim::now() - t) * 1000); show("busy");
        if (st().state == LC_FAILED) { report("failed"); Sleep(500); recover("busy gone"); }
    }
    fresh(); sim::script(0).busyUntil = 1e18; const double t0 = sim::now(); lc_play(E, "a44.flac", 0, 1, 0); state(LC_FAILED);
    printf("    5b busy forever: failed after %.0f ms\n", (sim::now() - t0) * 1000); report("5b");
    for (int ms : {100, 250}) {
        fresh(); sim::script(0).formatBusyUntil = sim::now() + ms / 1000.0;
        const double t = sim::now(); lc_play(E, "a44.flac", 0, 1, 0);
        until([] { return st().state == LC_PLAYING || st().state == LC_FAILED; });
        printf("    5c IsFormatSupported DEVICE_IN_USE for %d ms: result after %.0f ms\n", ms, (sim::now() - t) * 1000); report("5c");
    }
    fresh(); playing("a44.flac"); Sleep(700); double t = sim::now(); sim::plug(0, false); state(LC_FAILED, 5);
    printf("    5d unplug while playing: FAILED after %.0f ms\n", (sim::now() - t) * 1000); report("5d");
    sim::plug(0, true); recover("5d replug");

    fresh(); playing("long44.flac"); Sleep(700); lc_pause(E); state(LC_PAUSED); sim::plug(0, false); Sleep(500); report("5e unplugged while paused");
    sim::plug(0, true); lc_resume(E); Sleep(700); report("5e replug, lc_resume");
    lc_resume(E); Sleep(300); report("5e second lc_resume");

    fresh(); playing("long44.flac"); Sleep(700); lc_pause(E); state(LC_PAUSED); sim::plug(0, false); Sleep(100); sim::plug(0, true);
    lc_play(E, "a44.flac", 0, 7, 0); Sleep(700); report("5f unplug+replug while paused, then lc_play (same format)");
    lc_play(E, "a44.flac", 0, 8, 0); Sleep(700); report("5f second lc_play");

    fresh(); playing("long44.flac"); Sleep(700); lc_pause(E); state(LC_PAUSED); sim::plug(0, false); sim::plug(0, true);
    lc_seek(E, 5); Sleep(300); report("5g unplug+replug while paused, lc_seek"); lc_resume(E); Sleep(500); report("5g then lc_resume");

    fresh(); playing("long44.flac"); Sleep(700); lc_pause(E); state(LC_PAUSED); sim::plug(0, false); lc_release(E); Sleep(200); report("5h unplugged while paused, lc_release");
    sim::plug(0, true); lc_resume(E); Sleep(600); report("5h replug, resume");

    fresh(); playing("long44.flac"); Sleep(700); t = sim::now(); sim::script(0).events = false; state(LC_FAILED, 5);
    printf("    5i events stop: FAILED after %.0f ms\n", (sim::now() - t) * 1000); report("5i");
    sim::script(0).events = true; recover("5i woke");

    fresh(); playing("long44.flac"); Sleep(700); lc_pause(E); state(LC_PAUSED); sim::script(0).events = false; Sleep(2500); sim::script(0).events = true;
    lc_resume(E); Sleep(500); report("5j events stop and return while paused, resume");

    fresh(); sim::script(0).allowExclusive = false; lc_play(E, "a44.flac", 0, 1, 0); state(LC_FAILED); report("5k exclusive not allowed");
    sim::script(0).allowExclusive = true; recover("5k allowed");

    for (long hr : {long(E_FAIL), long(AUDCLNT_E_DEVICE_INVALIDATED)}) {
        fresh(); sim::script(0).startFails = hr; lc_play(E, "a44.flac", 0, 1, 0); state(LC_FAILED); report("5l Start fails");
        sim::script(0).startFails = 0; recover("5l fixed");
    }
    fresh(); playing("long44.flac"); Sleep(700); lc_pause(E); state(LC_PAUSED); sim::script(0).startFails = E_FAIL; lc_resume(E); state(LC_FAILED); report("5m Start fails on resume");

    fresh(); playing("long44.flac"); Sleep(1000); lc_pause(E); state(LC_PAUSED); lc_release(E); until([] { return freed(); });
    sim::script(0).busyUntil = 1e18; const double at = st().position; lc_resume(E); state(LC_FAILED); report("5n resume after release, DAC busy");
    printf("      position before %.3f after %.3f\n", at, st().position);
    sim::script(0).busyUntil = 0; lc_resume(E); Sleep(600); report("5n DAC free again, lc_resume");
    lc_play(E, "long44.flac", st().position, 5, 0); Sleep(500); report("5n lc_play at kept position");
}

// Position against the simulated converter's clock.
struct Track { double maxErr = 0, maxBack = 0, last = -1; int samples = 0; double backAt = 0; int lateBack = 0; bool over = false; };
static void follow(Track& k, double from, double secs, int lead = 11025) {
    const double end = sim::now() + secs;
    while (sim::now() < end) {
        uint64_t f; int rate; const LcState s = st();
        if (s.state != LC_PLAYING) { Sleep(3); continue; }
        if (!sim::clock(0, f, rate)) continue;
        const double truth = from + std::max(0.0, double(f) - double(lead)) / rate;
        k.maxErr = std::max(k.maxErr, std::fabs(s.position - truth));
        if (k.last >= 0 && k.last - s.position > k.maxBack) { k.maxBack = k.last - s.position; k.backAt = k.last; }
        if (k.last >= 0 && k.last - s.position > .001 && truth > from + .02) k.lateBack++;
        if (s.position > s.duration + 1e-9) k.over = true;
        k.last = s.position; k.samples++;
        Sleep(3);
    }
}
static void verdict(const char* tag, const Track& k) {
    printf("    %s: %d samples, max error %.1f ms, max step back %.2f ms, beyond duration %d; worst step was from %.4f s; steps back > 1 ms after lead-in: %d\n", tag, k.samples, k.maxErr * 1000, k.maxBack * 1000, k.over, k.backAt, k.lateBack);
    ok(tag, k.samples > 10 && k.maxErr <= .05 && k.maxBack <= .001 && !k.over);
}
static void s6() {
    printf("6. position\n");
    for (const char* file : {"a44.flac", "c96.flac", "d192.flac"}) {
        fresh(); const int lead = file[0] == 'a' ? 11025 : file[0] == 'c' ? 24000 : 48000;
        Track a; lc_play(E, file, 0, 1, 0); state(LC_PLAYING); follow(a, 0, 1.2, lead); verdict((std::string(file) + " play (incl. 250 ms lead-in)").c_str(), a);
        double worstBack = 0, worstErr = 0;
        for (int i = 0; i < 25; ++i) {
            Sleep(20 + i % 7); const double before = st().position; lc_pause(E); state(LC_PAUSED);
            const double p = st().position; uint64_t f; int r; sim::clock(0, f, r);
            worstBack = std::max(worstBack, before - p); worstErr = std::max(worstErr, std::fabs(p - std::max(0.0, double(f) - lead) / r));
            Sleep(30); lc_resume(E); state(LC_PLAYING); Sleep(5); worstBack = std::max(worstBack, p - st().position);
        }
        printf("    25 pause/resume: paused error %.2f ms, worst step back %.2f ms\n", worstErr * 1000, worstBack * 1000);
        ok("pause/resume position", worstErr < .05 && worstBack < .05);
        lc_seek(E, .5); until([] { return std::fabs(st().position - .5) < .06; });
        Track b; follow(b, .5, .8, lead); verdict("after seek", b);
        lc_seek(E, 100); Sleep(60); printf("    seek 100 s -> %.3f of %.3f\n", st().position, st().duration);
        ok("never beyond duration", st().position <= st().duration);
        stopAll();
    }
    fresh(); Track e; playing("a44.flac"); double maxp = 0; bool back = false; double last = 0, from = 0;
    until([&] { const LcState s = st(); if (s.state == LC_PLAYING) { if (s.position < last - .001) { back = true; from = last; } last = s.position; maxp = std::max(maxp, s.position); } return s.state == LC_STOPPED; }, 8);
    printf("    play to end: max position %.4f of 4, step back %d (from %.4f s)\n", maxp, back, from); ok("end position", maxp <= 4 && !back);
}

static void s7() {
    printf("7. lc_set_output while playing\n");
    fresh(); playing("long44.flac", 0, 1); Sleep(500); output("other"); Sleep(500); show("switched to other, still playing");
    lc_pause(E); state(LC_PAUSED); lc_resume(E); state(LC_PLAYING); show("pause/resume");
    lc_seek(E, 3); Sleep(300); show("seek");
    lc_play(E, "a44.flac", 0, 2, 0); Sleep(500); show("next lc_play"); ok("moved to other only", sim::stats().held == 1 && sim::stats().liveInitialized == 1);
    fresh(); playing("long44.flac", 0, 1); Sleep(500); output("dac", 0); Sleep(500); show("switched to shared, still playing");
    lc_release(E); until([] { return freed(); }); lc_resume(E); state(LC_PLAYING); Sleep(200); show("release+resume");
    ok("shared, nothing exclusive", sim::stats().held < 0 && sim::stats().sharedLive[0] == 1);
    lc_play(E, "a44.flac", 0, 2, 0); Sleep(300); output("dac", 1); lc_play(E, "a44.flac", 0, 3, 0); Sleep(500); show("back to exclusive + lc_play"); ok("exclusive again", sim::stats().held == 0 && sim::stats().liveInitialized == 1);
    fresh(); playing("a44.flac", 0, 1); lc_set_next(E, "b44.wav", 2); Sleep(500); output("other");
    until([] { return st().token == 2; }); Sleep(100); show("gapless next already decoded when switched");
    fresh(); playing("long44.flac", 0, 1); Sleep(300); sim::script(1).busyUntil = 1e18; output("other"); lc_play(E, "a44.flac", 0, 2, 0); state(LC_FAILED); report("switch to a busy device, lc_play");
}

int main(int argc, char** argv) {
    const std::pair<const char*, void (*)()> all[] = {{"1", s1}, {"2", s2}, {"3", s3}, {"4", s4}, {"5", s5}, {"6", s6}, {"7", s7}};
    for (auto& [name, f] : all) {
        bool run = argc < 2;
        for (int i = 1; i < argc; ++i) run |= !strcmp(argv[i], name);
        if (run) { f(); fflush(stdout); }
    }
    printf("FAIL lines: %d\n", fails);
    return fails != 0;
}
