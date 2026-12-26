#include "decoder.h"
#include <algorithm>
#include <cmath>
#include <cstring>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
}

namespace {

LcCodecKind kindOf(AVCodecID id, AVSampleFormat fmt) {
    switch (id) {
    case AV_CODEC_ID_DSD_LSBF: case AV_CODEC_ID_DSD_MSBF:
    case AV_CODEC_ID_DSD_LSBF_PLANAR: case AV_CODEC_ID_DSD_MSBF_PLANAR:
        return LC_DSD;
    case AV_CODEC_ID_MP3: case AV_CODEC_ID_AAC: case AV_CODEC_ID_VORBIS: case AV_CODEC_ID_OPUS:
        return LC_LOSSY;
    default: break;
    }
    switch (av_get_packed_sample_fmt(fmt)) {
    case AV_SAMPLE_FMT_FLT: case AV_SAMPLE_FMT_DBL: return LC_LOSSLESS_FLOAT;
    default: return LC_LOSSLESS_INT;
    }
}

int bitsOf(const AVCodecContext* dec, const AVCodecParameters* par) {
    int bits = dec->bits_per_raw_sample ? dec->bits_per_raw_sample : par->bits_per_raw_sample;
    if (bits <= 0) bits = av_get_bytes_per_sample(dec->sample_fmt) * 8;
    return bits;
}

void copy(char* to, size_t cap, const char* from) {
    if (!from) from = "";
    std::strncpy(to, from, cap - 1);
    to[cap - 1] = 0;
}

int openInput(const std::string& path, AVFormatContext** fmt, int* stream, const AVCodec** codec) {
    av_log_set_level(AV_LOG_QUIET);
    if (avformat_open_input(fmt, ("file:" + path).c_str(), nullptr, nullptr) < 0) return -1;
    if (avformat_find_stream_info(*fmt, nullptr) < 0) return -1;
    *stream = av_find_best_stream(*fmt, AVMEDIA_TYPE_AUDIO, -1, -1, codec, 0);
    return *stream < 0 || !*codec ? -1 : 0;
}

int64_t frameCount(const AVFormatContext* fmt, const AVStream* st, int rate) {
    if (st->duration > 0 && st->duration != AV_NOPTS_VALUE)
        return av_rescale_q(st->duration, st->time_base, AVRational{1, rate});
    if (fmt->duration > 0) return av_rescale(fmt->duration, rate, AV_TIME_BASE);
    return 0;
}

const AVStream* coverStream(const AVFormatContext* fmt) {
    const AVStream* any = nullptr;
    for (unsigned i = 0; i < fmt->nb_streams; ++i) {
        const AVStream* st = fmt->streams[i];
        if (!(st->disposition & AV_DISPOSITION_ATTACHED_PIC) || st->attached_pic.size <= 0) continue;
        const auto* comment = av_dict_get(st->metadata, "comment", nullptr, 0);
        if (comment && std::strstr(comment->value, "front")) return st;
        if (!any) any = st;
    }
    return any;
}

} // namespace

Decoder::~Decoder() {
    swr_free(&mix_);
    swr_free(&rate_);
    av_frame_free(&frame_);
    av_packet_free(&pkt_);
    avcodec_free_context(&dec_);
    avformat_close_input(&fmt_);
}

std::unique_ptr<Decoder> Decoder::open(const std::string& path, std::string* why) {
    auto fail = [&](const char* text) { if (why) *why = text; return nullptr; };
    std::unique_ptr<Decoder> d(new Decoder);
    const AVCodec* codec{};
    if (openInput(path, &d->fmt_, &d->stream_, &codec) < 0) return fail("open");
    AVStream* st = d->fmt_->streams[d->stream_];
    for (unsigned i = 0; i < d->fmt_->nb_streams; ++i)
        if (int(i) != d->stream_) d->fmt_->streams[i]->discard = AVDISCARD_ALL;
    d->dec_ = avcodec_alloc_context3(codec);
    if (!d->dec_ || avcodec_parameters_to_context(d->dec_, st->codecpar) < 0) return fail("codec");
    d->dec_->pkt_timebase = st->time_base;
    d->dec_->thread_count = 1;
    if (avcodec_open2(d->dec_, codec, nullptr) < 0) return fail("codec");
    d->pkt_ = av_packet_alloc();
    d->frame_ = av_frame_alloc();

    // Some decoders know their real format only after the first frame.
    if (!d->fill()) return fail("decode");

    LcInfo& in = d->info_;
    in.sampleRate = d->dec_->sample_rate;
    in.channels = d->dec_->ch_layout.nb_channels;
    in.kind = kindOf(codec->id, d->dec_->sample_fmt);
    in.bits = in.kind == LC_LOSSY ? 0 : in.kind == LC_DSD ? 1 : bitsOf(d->dec_, st->codecpar);
    in.totalFrames = frameCount(d->fmt_, st, in.sampleRate);
    in.duration = in.sampleRate ? double(in.totalFrames) / in.sampleRate : 0;
    in.bitrate = int(st->codecpar->bit_rate > 0 ? st->codecpar->bit_rate : d->fmt_->bit_rate);
    copy(in.codec, sizeof in.codec, avcodec_get_name(codec->id));
    copy(in.container, sizeof in.container, d->fmt_->iformat->name);
    if (in.sampleRate <= 0 || in.channels <= 0) return fail("format");
    d->outRate_ = in.sampleRate;
    d->total_ = in.totalFrames;
    d->significantBits_ = in.kind == LC_LOSSLESS_INT ? (in.bits <= 16 ? 16 : in.bits <= 24 ? 24 : 32) : 24;
    d->untouched_ = in.kind == LC_LOSSLESS_INT && in.channels <= 2;
    return d;
}

bool Decoder::fill() {
    while (!flushed_) {
        const int got = avcodec_receive_frame(dec_, frame_);
        if (got == 0) {
            take(frame_);
            av_frame_unref(frame_);
            if (bufPos_ * 2 < buf_.size()) return true;
            continue;
        }
        if (got == AVERROR_EOF) { flushed_ = true; break; }
        if (got != AVERROR(EAGAIN)) { failed_ = true; return false; }
        if (eof_) { avcodec_send_packet(dec_, nullptr); continue; }
        const int r = av_read_frame(fmt_, pkt_);
        if (r < 0) {
            eof_ = true;
            if (r != AVERROR_EOF && !avio_feof(fmt_->pb)) failed_ = true;
            avcodec_send_packet(dec_, nullptr);
            continue;
        }
        // A damaged packet is skipped; the decoder resynchronises on the next one.
        if (pkt_->stream_index == stream_) avcodec_send_packet(dec_, pkt_);
        av_packet_unref(pkt_);
    }
    // Whatever the rate converter still holds belongs to the end of the track.
    if (rate_) {
        const int room = swr_get_out_samples(rate_, 0);
        if (room > 0) {
            std::vector<float> tail(size_t(room) * 2);
            uint8_t* out[1] = {reinterpret_cast<uint8_t*>(tail.data())};
            const int n = swr_convert(rate_, out, room, nullptr, 0);
            if (n > 0) { dither(tail.data(), tail.data() + 1, 2, n); swr_free(&rate_); return true; }
        }
        swr_free(&rate_);
    }
    return false;
}

// Float material is brought to 24 bits with TPDF dither: +-1 LSB, triangular, before rounding.
void Decoder::dither(const float* l, const float* r, int step, int frames) {
    auto noise = [this] {
        seed_ = seed_ * 1664525u + 1013904223u; const uint32_t a = seed_ >> 8;
        seed_ = seed_ * 1664525u + 1013904223u; const uint32_t b = seed_ >> 8;
        return (double(a) - double(b)) / 16777216.0;
    };
    auto quant = [&](float v) {
        const double s = std::floor(double(v) * 8388608.0 + noise() + 0.5);
        return int32_t(std::clamp(s, -8388608.0, 8388607.0)) * 256;
    };
    const size_t base = buf_.size();
    buf_.resize(base + size_t(frames) * 2);
    int32_t* out = buf_.data() + base;
    for (int i = 0; i < frames; ++i, l += step, r += step) { *out++ = quant(*l); *out++ = quant(*r); }
}

void Decoder::take(AVFrame* f) {
    if (bufPos_ > 0 && bufPos_ * 2 >= buf_.size()) { buf_.clear(); bufPos_ = 0; }
    const int rate = f->sample_rate > 0 ? f->sample_rate : dec_->sample_rate;
    const AVStream* st = fmt_->streams[stream_];
    const int64_t begin = st->start_time == AV_NOPTS_VALUE ? 0 : st->start_time;
    int64_t at = f->best_effort_timestamp == AV_NOPTS_VALUE
        ? nextPts_ : av_rescale_q(f->best_effort_timestamp - begin, st->time_base, AVRational{1, rate});
    int skip = 0, n = f->nb_samples;
    if (skipUntil_ >= 0) {
        if (at + n <= skipUntil_) { nextPts_ = at + n; return; }
        skip = int(std::max<int64_t>(0, skipUntil_ - at));
        skipUntil_ = -1;
    }
    nextPts_ = at + n;
    n -= skip;
    if (n <= 0) return;

    const int ch = f->ch_layout.nb_channels;
    const auto fmt = AVSampleFormat(f->format);
    const bool planar = av_sample_fmt_is_planar(fmt);
    const auto packed = av_get_packed_sample_fmt(fmt);

    std::vector<float> mixed;
    if (ch > 2) {
        if (!mix_) {
            AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;
            swr_alloc_set_opts2(&mix_, &stereo, AV_SAMPLE_FMT_FLT, rate, &f->ch_layout, fmt, rate, 0, nullptr);
            if (!mix_ || swr_init(mix_) < 0) { failed_ = true; return; }
        }
        mixed.resize(size_t(f->nb_samples) * 2);
        uint8_t* out[1] = {reinterpret_cast<uint8_t*>(mixed.data())};
        if (swr_convert(mix_, out, f->nb_samples, const_cast<const uint8_t**>(f->extended_data), f->nb_samples) < 0) return;
    }

    const bool isFloat = ch > 2 || packed == AV_SAMPLE_FMT_FLT || packed == AV_SAMPLE_FMT_DBL;
    auto plane = [&](int c) { return f->extended_data[planar ? std::min(c, ch - 1) : 0]; };
    const int step = planar ? 1 : ch;
    const int right = planar ? 0 : (ch > 1 ? 1 : 0);

    if (rate_ || isFloat) {
        std::vector<float> tmp(size_t(n) * 2);
        if (ch > 2) std::copy_n(mixed.data() + size_t(skip) * 2, size_t(n) * 2, tmp.data());
        else for (int i = 0; i < n; ++i) for (int c = 0; c < 2; ++c) {
            const size_t k = size_t(i + skip) * step + (c ? right : 0);
            const uint8_t* p = plane(c);
            float v = 0;
            switch (packed) {
            case AV_SAMPLE_FMT_U8: v = (p[k] - 128) / 128.f; break;
            case AV_SAMPLE_FMT_S16: v = reinterpret_cast<const int16_t*>(p)[k] / 32768.f; break;
            case AV_SAMPLE_FMT_S32: v = float(reinterpret_cast<const int32_t*>(p)[k] / 2147483648.0); break;
            case AV_SAMPLE_FMT_FLT: v = reinterpret_cast<const float*>(p)[k]; break;
            case AV_SAMPLE_FMT_DBL: v = float(reinterpret_cast<const double*>(p)[k]); break;
            default: break;
            }
            tmp[size_t(i) * 2 + c] = v;
        }
        if (rate_) {
            const int room = swr_get_out_samples(rate_, n);
            std::vector<float> out(size_t(std::max(room, 0)) * 2);
            uint8_t* o[1] = {reinterpret_cast<uint8_t*>(out.data())};
            const uint8_t* in[1] = {reinterpret_cast<const uint8_t*>(tmp.data())};
            const int got = swr_convert(rate_, o, room, in, n);
            if (got > 0) dither(out.data(), out.data() + 1, 2, got);
        } else dither(tmp.data(), tmp.data() + 1, 2, n);
        return;
    }

    const size_t base = buf_.size();
    buf_.resize(base + size_t(n) * 2);
    int32_t* out = buf_.data() + base;
    for (int c = 0; c < 2; ++c) {
        const uint8_t* p = plane(c);
        const size_t first = size_t(skip) * step + (c ? right : 0);
        switch (packed) {
        case AV_SAMPLE_FMT_U8:
            for (int i = 0; i < n; ++i) out[i * 2 + c] = (int32_t(p[first + size_t(i) * step]) - 128) * (1 << 24);
            break;
        case AV_SAMPLE_FMT_S16: {
            const auto* s = reinterpret_cast<const int16_t*>(p) + first;
            for (int i = 0; i < n; ++i) out[i * 2 + c] = int32_t(s[size_t(i) * step]) * 65536;
            break;
        }
        case AV_SAMPLE_FMT_S32: {
            const auto* s = reinterpret_cast<const int32_t*>(p) + first;
            for (int i = 0; i < n; ++i) out[i * 2 + c] = s[size_t(i) * step];
            break;
        }
        default: failed_ = true; return;
        }
    }
}

bool Decoder::resampleTo(int rate) {
    if (rate == outRate_) return true;
    AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;
    SwrContext* s{};
    swr_alloc_set_opts2(&s, &stereo, AV_SAMPLE_FMT_FLT, rate, &stereo, AV_SAMPLE_FMT_FLT, info_.sampleRate, 0, nullptr);
    if (!s) return false;
    // A long Kaiser window: images and aliases stay below the 24-bit floor, passband flat to 0.95.
    av_opt_set_int(s, "filter_size", 256, 0);
    av_opt_set_int(s, "phase_shift", 10, 0);
    av_opt_set_int(s, "exact_rational", 1, 0);
    av_opt_set_int(s, "linear_interp", 0, 0);
    av_opt_set_int(s, "internal_sample_fmt", AV_SAMPLE_FMT_DBLP, 0);
    av_opt_set_int(s, "filter_type", SWR_FILTER_TYPE_KAISER, 0);
    av_opt_set_double(s, "kaiser_beta", 14.0, 0);
    av_opt_set_double(s, "cutoff", 0.95, 0);
    if (swr_init(s) < 0) { swr_free(&s); return false; }
    const double here = double(cursor_) / outRate_;
    swr_free(&rate_);
    rate_ = s;
    outRate_ = rate;
    total_ = av_rescale(info_.totalFrames, rate, info_.sampleRate);
    untouched_ = false;
    significantBits_ = 24;
    return seek(here);
}

bool Decoder::seek(double seconds) {
    const AVStream* st = fmt_->streams[stream_];
    const int64_t target = std::max<int64_t>(0, llround(seconds * info_.sampleRate));
    const int64_t begin = st->start_time == AV_NOPTS_VALUE ? 0 : st->start_time;
    int64_t ts = begin + av_rescale_q(target, AVRational{1, info_.sampleRate}, st->time_base);
    // Lossy codecs need a few frames of run-up before their output is right.
    if (info_.kind == LC_LOSSY) ts -= av_rescale_q(info_.sampleRate / 5, AVRational{1, info_.sampleRate}, st->time_base);
    // FFmpeg finds the borders of FLAC blocks by following a chain of headers. With only the last few in view it can take music for a header, and the end comes out as noise.
    if (const auto* par = st->codecpar; par->codec_id == AV_CODEC_ID_FLAC && par->extradata_size >= 4 && info_.totalFrames > 0) {
        const int64_t block = std::max(4096, par->extradata[2] << 8 | par->extradata[3]);
        ts = std::min(ts, begin + av_rescale_q(info_.totalFrames - 40 * block, AVRational{1, info_.sampleRate}, st->time_base));
    }
    if (av_seek_frame(fmt_, stream_, std::max(ts, begin), AVSEEK_FLAG_BACKWARD) < 0 &&
        avformat_seek_file(fmt_, stream_, INT64_MIN, std::max(ts, begin), INT64_MAX, 0) < 0) return false;
    avcodec_flush_buffers(dec_);
    if (rate_) { swr_close(rate_); if (swr_init(rate_) < 0) return false; }
    buf_.clear();
    bufPos_ = 0;
    eof_ = flushed_ = failed_ = false;
    skipUntil_ = target;
    nextPts_ = target;
    cursor_ = av_rescale(target, outRate_, info_.sampleRate);
    return true;
}

int Decoder::read(int32_t* out, int frames) {
    int done = 0;
    while (done < frames) {
        const size_t have = buf_.size() / 2 - bufPos_;
        if (have == 0) { if (!fill()) break; continue; }
        const int n = int(std::min<size_t>(have, size_t(frames - done)));
        std::memcpy(out + size_t(done) * 2, buf_.data() + bufPos_ * 2, size_t(n) * 8);
        bufPos_ += size_t(n);
        done += n;
    }
    cursor_ += done;
    return done;
}

bool Decoder::flacMd5(uint8_t out[16]) const {
    const auto* par = fmt_->streams[stream_]->codecpar;
    if (par->codec_id != AV_CODEC_ID_FLAC || par->extradata_size < 34) return false;
    const uint8_t* info = par->extradata + (par->extradata_size - 34);
    std::memcpy(out, info + 18, 16);
    for (int i = 0; i < 16; ++i) if (out[i]) return true;
    return false;
}

int Decoder::probe(const std::string& path, LcInfo& info, LcTagFn tags, void* ctx) {
    AVFormatContext* fmt{};
    int stream{};
    const AVCodec* codec{};
    info = {};
    if (openInput(path, &fmt, &stream, &codec) < 0) { avformat_close_input(&fmt); return LC_E_FILE; }
    const AVStream* st = fmt->streams[stream];
    const auto* par = st->codecpar;
    AVCodecContext* dec = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(dec, par);
    const bool opened = avcodec_open2(dec, codec, nullptr) >= 0;
    info.sampleRate = par->sample_rate;
    info.channels = par->ch_layout.nb_channels;
    const auto sf = opened && dec->sample_fmt != AV_SAMPLE_FMT_NONE ? dec->sample_fmt : AVSampleFormat(par->format);
    info.kind = kindOf(codec->id, sf);
    info.bits = info.kind == LC_LOSSY ? 0 : info.kind == LC_DSD ? 1 : bitsOf(dec, par);
    info.totalFrames = info.sampleRate ? frameCount(fmt, st, info.sampleRate) : 0;
    info.duration = info.sampleRate ? double(info.totalFrames) / info.sampleRate : 0;
    info.bitrate = int(par->bit_rate > 0 ? par->bit_rate : fmt->bit_rate);
    info.hasCover = coverStream(fmt) != nullptr;
    copy(info.codec, sizeof info.codec, avcodec_get_name(codec->id));
    copy(info.container, sizeof info.container, fmt->iformat->name);
    if (tags) {
        const AVDictionaryEntry* e{};
        while ((e = av_dict_iterate(fmt->metadata, e))) tags(ctx, e->key, e->value);
        e = nullptr;
        while ((e = av_dict_iterate(st->metadata, e))) tags(ctx, e->key, e->value);
    }
    avcodec_free_context(&dec);
    avformat_close_input(&fmt);
    return info.sampleRate > 0 ? LC_OK : LC_E_FILE;
}

int Decoder::cover(const std::string& path, uint8_t* out, int cap) {
    av_log_set_level(AV_LOG_QUIET);
    AVFormatContext* fmt{};
    if (avformat_open_input(&fmt, ("file:" + path).c_str(), nullptr, nullptr) < 0) return 0;
    int size = 0;
    const AVStream* st = coverStream(fmt);
    if (!st && avformat_find_stream_info(fmt, nullptr) >= 0) st = coverStream(fmt);
    if (st) {
        size = st->attached_pic.size;
        if (out && cap >= size) std::memcpy(out, st->attached_pic.data, size_t(size));
    }
    avformat_close_input(&fmt);
    return size;
}
