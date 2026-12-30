// SPDX-License-Identifier: BSD-2-Clause-Patent
#include "uke_dax_dsp.h"
#include "uke_dax_tables.h"
#include <math.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static inline float sanitize(float x) {
    return isfinite(x) ? x : 0.0f;
}

static inline float db_to_lin(float db) {
    return powf(10.0f, db * 0.05f);
}

static void biquad_identity(UkeBiquad *q) {
    q->b0 = 1.0f; q->b1 = 0.0f; q->b2 = 0.0f; q->a1 = 0.0f; q->a2 = 0.0f;
    q->z1 = 0.0f; q->z2 = 0.0f;
}

static void biquad_highpass(UkeBiquad *q, float fs, float fc, float Q) {
    const float w0 = 2.0f * (float)M_PI * fc / fs;
    const float cs = cosf(w0), sn = sinf(w0);
    const float alpha = sn / (2.0f * Q);
    const float a0 = 1.0f + alpha;
    q->b0 = ((1.0f + cs) * 0.5f) / a0;
    q->b1 = (-(1.0f + cs)) / a0;
    q->b2 = ((1.0f + cs) * 0.5f) / a0;
    q->a1 = (-2.0f * cs) / a0;
    q->a2 = (1.0f - alpha) / a0;
    q->z1 = 0.0f; q->z2 = 0.0f;
}

static void biquad_peaking(UkeBiquad *q, float fs, float fc, float Q, float gain_db) {
    if (fabsf(gain_db) < 0.05f || fc >= fs * 0.46f) { biquad_identity(q); return; }
    const float A = powf(10.0f, gain_db / 40.0f);
    const float w0 = 2.0f * (float)M_PI * fc / fs;
    const float cs = cosf(w0), sn = sinf(w0);
    const float alpha = sn / (2.0f * Q);
    const float a0 = 1.0f + alpha / A;
    q->b0 = (1.0f + alpha * A) / a0;
    q->b1 = (-2.0f * cs) / a0;
    q->b2 = (1.0f - alpha * A) / a0;
    q->a1 = (-2.0f * cs) / a0;
    q->a2 = (1.0f - alpha / A) / a0;
    q->z1 = 0.0f; q->z2 = 0.0f;
}

static void biquad_highshelf(UkeBiquad *q, float fs, float fc, float gain_db) {
    if (fabsf(gain_db) < 0.05f || fc >= fs * 0.46f) { biquad_identity(q); return; }
    const float A = powf(10.0f, gain_db / 40.0f);
    const float w0 = 2.0f * (float)M_PI * fc / fs;
    const float cs = cosf(w0), sn = sinf(w0);
    const float alpha = sn * 0.5f * sqrtf(2.0f);
    const float t = 2.0f * sqrtf(A) * alpha;
    const float a0 = (A + 1.0f) - (A - 1.0f) * cs + t;
    q->b0 = (A * ((A + 1.0f) + (A - 1.0f) * cs + t)) / a0;
    q->b1 = (-2.0f * A * ((A - 1.0f) + (A + 1.0f) * cs)) / a0;
    q->b2 = (A * ((A + 1.0f) + (A - 1.0f) * cs - t)) / a0;
    q->a1 = (2.0f * ((A - 1.0f) - (A + 1.0f) * cs)) / a0;
    q->a2 = ((A + 1.0f) - (A - 1.0f) * cs - t) / a0;
    q->z1 = 0.0f; q->z2 = 0.0f;
}

static inline float biquad_tick(UkeBiquad *q, float x) {
    // Transposed Direct Form II (excellent numerical stability in float32)
    const float y = q->b0 * x + q->z1;
    q->z1 = q->b1 * x - q->a1 * y + q->z2;
    q->z2 = q->b2 * x - q->a2 * y;
    return y;
}

static float band_db(unsigned idx) {
    return (float)kUkeDaxSpeakerBands[idx].gain_q4[0] / 16.0f;
}

static void rebuild_filters(UkeDaxDsp *dsp) {
    const float fs = dsp->sample_rate > 8000.0f ? dsp->sample_rate : (float)UKE_DAX_SAMPLE_RATE;
    for (int ch = 0; ch < 2; ++ch) {
        for (unsigned s = 0; s < UKE_DSP_STAGES; ++s) biquad_identity(&dsp->eq[ch][s]);
    }
    dsp->width = 1.0f;
    dsp->makeup_linear = 1.0f;
    if (dsp->profile == UKE_AUDIO_PROFILE_BYPASS) return;

    const unsigned pi = (unsigned)(dsp->profile - 1);
    const UkeDaxProfileSpec *spec = pi < UKE_DAX_PROFILES ? &kUkeDaxProfiles[pi] : &kUkeDaxProfiles[0];

    // Stage 0..8: Xiaomi Pad 7 20-band speaker optimizer curve condensed into 9 smooth minimum-phase stages:
    //   0: 65 Hz 2nd-order HPF (enforces 47 Hz -13.4 dB micro-speaker excursion protection)
    //   1: 175 Hz upper-bass warmth (bands 1-2: 141 Hz +4.0 dB, 234 Hz +3.0 dB, modulated by vbass_en)
    //   2: 520 Hz lower-mid boxiness cut (bands 3-6: 328..844 Hz avg -5.7 dB)
    //   3: 1313 Hz presence anchor (bands 7-9: ~+0.8 dB)
    //   4: 2250 Hz upper-mid dip (band 10: -5.2 dB)
    //   5: 3900 Hz harshness/resonance notch (bands 11-13: 3000..4688 Hz avg -9.8 dB)
    //   6: 7125 Hz clarity lift (band 15: +3.0 dB)
    //   7: 11250 Hz sibilance tame (band 17: -1.0 dB)
    //   8: 14500 Hz air high-shelf (bands 18-19: +5.4 dB)
    //   9: Profile dialog-enhancer vocal band (2500 Hz, driven by spec->dialog_en & spec->dialog_amt)
    const float bass_gain = spec->vbass_en ? (band_db(1) + band_db(2)) * 0.5f : 0.0f;
    const float mid_cut   = (band_db(3) + band_db(4) + band_db(5) + band_db(6)) * 0.25f;
    const float pres_gain = (band_db(7) + band_db(8) + band_db(9)) / 3.0f;
    const float notch_hi  = (band_db(11) + band_db(12) + band_db(13)) / 3.0f;
    const float air_gain  = (band_db(18) + band_db(19)) * 0.5f;
    const float dialog_db = spec->dialog_en ? ((float)spec->dialog_amt * 0.25f) : (dsp->profile == UKE_AUDIO_PROFILE_VOICE ? 2.5f : 0.0f);

    for (int ch = 0; ch < 2; ++ch) {
        biquad_highpass(&dsp->eq[ch][0], fs, 82.0f, 0.7071f);
        biquad_peaking(&dsp->eq[ch][1], fs, 175.0f, 1.1f, bass_gain);
        biquad_peaking(&dsp->eq[ch][2], fs, 520.0f, 0.9f, mid_cut);
        biquad_peaking(&dsp->eq[ch][3], fs, 1313.0f, 1.4f, pres_gain);
        biquad_peaking(&dsp->eq[ch][4], fs, 2250.0f, 2.0f, band_db(10) * 0.6f);
        biquad_peaking(&dsp->eq[ch][5], fs, 3900.0f, 1.2f, notch_hi);
        biquad_peaking(&dsp->eq[ch][6], fs, 7125.0f, 1.6f, band_db(15));
        biquad_peaking(&dsp->eq[ch][7], fs, 11250.0f, 2.0f, band_db(17));
        biquad_highshelf(&dsp->eq[ch][8], fs, 13875.0f, air_gain * 0.75f);
        biquad_peaking(&dsp->eq[ch][9], fs, 2600.0f, 1.1f, dialog_db);
    }

    // Gentle M/S widening for Movie virtualizer; apply Xiaomi ODM volmax makeup gain to compensate
    // for the 20-band speaker EQ midrange cuts (-5.7 dB @ 520 Hz, -9.8 dB @ 3.9 kHz) and match
    // Android Dolby Atmos loudness (FS19xx hardware thermal/excursion protection + peak limiter guard peaks).
    dsp->width = spec->virt_en ? (1.0f + 0.04f * (float)spec->surround_boost) : 1.0f;
    const float volmax_db = (float)spec->volmax_q4 / 16.0f;
    // Dynamic=+5.0 dB, Movie=+4.0 dB, Voice=+3.0 dB, Music=+2.5 dB (capped at +6.0 dB).
    float target_db = volmax_db;
    if (dsp->profile == UKE_AUDIO_PROFILE_MUSIC && target_db < 2.5f) target_db = 2.5f;
    if (dsp->profile == UKE_AUDIO_PROFILE_VOICE && target_db < 3.0f) target_db = 3.0f;
    const float safe_db = target_db > 6.0f ? 6.0f : (target_db < 0.0f ? 0.0f : target_db);
    dsp->makeup_linear = db_to_lin(safe_db);
}

void uke_dax_init(UkeDaxDsp *dsp, float sample_rate, UkeAudioProfile profile) {
    memset(dsp, 0, sizeof *dsp);
    dsp->sample_rate = sample_rate > 8000.0f ? sample_rate : (float)UKE_DAX_SAMPLE_RATE;
    dsp->rotation = UKE_ROT_0;
    dsp->limiter_ceiling = 0.955f; // -0.4 dBFS ceiling; FS19xx SmartPA handles hardware excursion/thermal protection
    dsp->profile = profile;
    rebuild_filters(dsp);
}

void uke_dax_set_profile(UkeDaxDsp *dsp, UkeAudioProfile profile) {
    if (dsp->profile == profile) return;
    dsp->profile = profile;
    rebuild_filters(dsp);
}

void uke_dax_set_rotation(UkeDaxDsp *dsp, int degrees) {
    int d = degrees % 360;
    if (d < 0) d += 360;
    if (d >= 45 && d < 135) dsp->rotation = UKE_ROT_90;
    else if (d >= 135 && d < 225) dsp->rotation = UKE_ROT_180;
    else if (d >= 225 && d < 315) dsp->rotation = UKE_ROT_270;
    else dsp->rotation = UKE_ROT_0;
}

static inline float regulate_sample(UkeDaxDsp *dsp, int ch, float x, float atk, float rel) {
    x = sanitize(x);
    const float ax = fabsf(x);
    float env = dsp->env[ch];
    env = (ax > env) ? (atk * env + (1.0f - atk) * ax) : (rel * env + (1.0f - rel) * ax);
    dsp->env[ch] = env;
    const float ceil = dsp->limiter_ceiling;
    if (env > ceil) {
        x *= ceil / env;
    }
    // Hard safety soft-clip guard so single-sample impulses never exceed ceiling
    if (x > ceil) { x = ceil; ++dsp->clipped_samples; }
    else if (x < -ceil) { x = -ceil; ++dsp->clipped_samples; }
    return x;
}

static inline void process_pair(UkeDaxDsp *dsp, float in_l, float in_r, float *out_l, float *out_r) {
    float l = sanitize(in_l), r = sanitize(in_r);
    if (dsp->profile != UKE_AUDIO_PROFILE_BYPASS) {
        for (unsigned s = 0; s < UKE_DSP_STAGES; ++s) {
            l = biquad_tick(&dsp->eq[0][s], l);
            r = biquad_tick(&dsp->eq[1][s], r);
        }
        if (dsp->width != 1.0f) {
            const float mid  = 0.5f * (l + r);
            const float side = 0.5f * (l - r) * dsp->width;
            l = mid + side;
            r = mid - side;
        }
        l *= dsp->makeup_linear;
        r *= dsp->makeup_linear;
    }
    *out_l = l;
    *out_r = r;
}

void uke_dax_process_2to4(UkeDaxDsp *dsp, const float *in_stereo, float *out_quad, size_t frames) {
    const float fs = dsp->sample_rate;
    const float atk = expf(-1.0f / (0.0005f * fs)); // 0.5 ms fast peak attack
    const float rel = expf(-1.0f / (0.0600f * fs)); // 60 ms smooth release
    const bool bypass = (dsp->profile == UKE_AUDIO_PROFILE_BYPASS);

    for (size_t i = 0; i < frames; ++i) {
        float l, r;
        process_pair(dsp, in_stereo[2 * i], in_stereo[2 * i + 1], &l, &r);
        // Orientation-aware 4-speaker routing (physical corners: [0]=FL, [1]=FR, [2]=RL, [3]=RR)
        float q[4];
        switch (dsp->rotation) {
        case UKE_ROT_90:  q[0] = l; q[1] = l; q[2] = r; q[3] = r; break;
        case UKE_ROT_180: q[0] = r; q[1] = l; q[2] = r; q[3] = l; break;
        case UKE_ROT_270: q[0] = r; q[1] = r; q[2] = l; q[3] = l; break;
        case UKE_ROT_0:
        default:          q[0] = l; q[1] = r; q[2] = l; q[3] = r; break;
        }
        if (bypass) {
            for (int c = 0; c < 4; ++c) out_quad[4 * i + c] = q[c];
        } else {
            for (int c = 0; c < 4; ++c) out_quad[4 * i + c] = regulate_sample(dsp, c, q[c], atk, rel);
        }
    }
}

void uke_dax_process_stereo(UkeDaxDsp *dsp, float *io_stereo, size_t frames) {
    const float fs = dsp->sample_rate;
    const float atk = expf(-1.0f / (0.0005f * fs));
    const float rel = expf(-1.0f / (0.0600f * fs));
    const bool bypass = (dsp->profile == UKE_AUDIO_PROFILE_BYPASS);

    for (size_t i = 0; i < frames; ++i) {
        float l, r;
        process_pair(dsp, io_stereo[2 * i], io_stereo[2 * i + 1], &l, &r);
        if (dsp->rotation == UKE_ROT_180) { const float t = l; l = r; r = t; }
        io_stereo[2 * i]     = bypass ? l : regulate_sample(dsp, 0, l, atk, rel);
        io_stereo[2 * i + 1] = bypass ? r : regulate_sample(dsp, 1, r, atk, rel);
    }
}
