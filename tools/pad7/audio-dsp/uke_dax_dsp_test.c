// SPDX-License-Identifier: BSD-2-Clause-Patent
// Host tests for Xiaomi Pad 7 4-channel DAX audio DSP core.
#include "uke_dax_dsp.h"
#include "uke_dax_tables.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static unsigned gChecks = 0;
#define CHECK(cond) do { \
    ++gChecks; \
    if (!(cond)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond); exit(1); } \
} while (0)

static float measure_tone_db(UkeAudioProfile prof, float freq_hz) {
    UkeDaxDsp dsp;
    uke_dax_init(&dsp, 48000.0f, prof);
    const size_t N = 4800; // 100 ms
    float *in = calloc(N * 2, sizeof(float));
    float *out = calloc(N * 4, sizeof(float));
    const float amp = 0.05f; // -26 dBFS, well below limiter threshold
    for (size_t i = 0; i < N; ++i) {
        const float s = amp * sinf(2.0f * (float)M_PI * freq_hz * (float)i / 48000.0f);
        in[2 * i] = s;
        in[2 * i + 1] = s;
    }
    uke_dax_process_2to4(&dsp, in, out, N);
    // Measure steady-state RMS over second half
    double sum_in = 0.0, sum_out = 0.0;
    for (size_t i = N / 2; i < N; ++i) {
        sum_in += (double)in[2 * i] * in[2 * i];
        sum_out += (double)out[4 * i] * out[4 * i];
    }
    free(in); free(out);
    return (float)(10.0 * log10((sum_out + 1e-18) / (sum_in + 1e-18)));
}

int main(void) {
    // 1. Verify ROM table invariants
    CHECK(UKE_DAX_BANDS == 20u);
    CHECK(kUkeDaxSpeakerBands[0].freq_hz == 47u && kUkeDaxSpeakerBands[0].gain_q4[0] == -214);
    CHECK(kUkeDaxSpeakerBands[1].freq_hz == 141u && kUkeDaxSpeakerBands[1].gain_q4[0] == 64);
    CHECK(kUkeDaxSpeakerBands[12].freq_hz == 3750u && kUkeDaxSpeakerBands[12].gain_q4[0] == -169);
    CHECK(kUkeDaxProfiles[1].virt_en == 1u); // Movie virtualizer enabled

    // 2. Frequency voicing checks (Music profile)
    const float g47   = measure_tone_db(UKE_AUDIO_PROFILE_MUSIC, 47.0f);
    const float g175  = measure_tone_db(UKE_AUDIO_PROFILE_MUSIC, 175.0f);
    const float g3900 = measure_tone_db(UKE_AUDIO_PROFILE_MUSIC, 3900.0f);
    const float g_byp = measure_tone_db(UKE_AUDIO_PROFILE_BYPASS, 1000.0f);
    CHECK(fabsf(g_byp) < 0.01f);       // bypass is unity
    CHECK(g47 < -5.0f);                // 47 Hz sub-bass excursion cut active!
    CHECK(g175 > g47 + 6.0f);          // 175 Hz upper-bass warmer than sub-bass
    CHECK(g3900 < -4.0f);              // 3.9 kHz Xiaomi speaker resonance notch active!

    // 3. Orientation-aware 4-channel routing (FL, FR, RL, RR)
    UkeDaxDsp dsp;
    uke_dax_init(&dsp, 48000.0f, UKE_AUDIO_PROFILE_BYPASS);
    const float lr[2] = {0.5f, -0.25f};
    float q[4] = {0};

    uke_dax_set_rotation(&dsp, 0);
    uke_dax_process_2to4(&dsp, lr, q, 1);
    CHECK(q[0] == 0.5f && q[1] == -0.25f && q[2] == 0.5f && q[3] == -0.25f);

    uke_dax_set_rotation(&dsp, 90);
    uke_dax_process_2to4(&dsp, lr, q, 1);
    CHECK(q[0] == 0.5f && q[1] == 0.5f && q[2] == -0.25f && q[3] == -0.25f);

    uke_dax_set_rotation(&dsp, 180);
    uke_dax_process_2to4(&dsp, lr, q, 1);
    CHECK(q[0] == -0.25f && q[1] == 0.5f && q[2] == -0.25f && q[3] == 0.5f);

    uke_dax_set_rotation(&dsp, 270);
    uke_dax_process_2to4(&dsp, lr, q, 1);
    CHECK(q[0] == -0.25f && q[1] == -0.25f && q[2] == 0.5f && q[3] == 0.5f);

    // 4. Regulator / limiter safety under +24 dB overdrive & NaN/Inf garbage
    uke_dax_init(&dsp, 48000.0f, UKE_AUDIO_PROFILE_MOVIE);
    float hot[2 * 512], out4[4 * 512];
    for (int i = 0; i < 512; ++i) {
        hot[2 * i] = 16.0f * sinf((float)i * 0.1f);
        hot[2 * i + 1] = -16.0f * cosf((float)i * 0.1f);
    }
    hot[10] = NAN; hot[11] = INFINITY; hot[12] = -INFINITY;
    uke_dax_process_2to4(&dsp, hot, out4, 512);
    float peak = 0.0f;
    for (int i = 0; i < 4 * 512; ++i) {
        CHECK(isfinite(out4[i]));
        if (fabsf(out4[i]) > peak) peak = fabsf(out4[i]);
    }
    CHECK(peak <= dsp.limiter_ceiling + 1e-5f);

    // 5. Stereo in-place + 180-deg swap check
    uke_dax_init(&dsp, 48000.0f, UKE_AUDIO_PROFILE_BYPASS);
    uke_dax_set_rotation(&dsp, 180);
    float st[2] = {0.3f, -0.7f};
    uke_dax_process_stereo(&dsp, st, 1);
    CHECK(fabsf(st[0] - (-0.7f)) < 1e-6f && fabsf(st[1] - 0.3f) < 1e-6f);

    printf("PASS pad7 4-ch Xiaomi DAX DSP: %u checks (47Hz=%.1fdB 175Hz=%.1fdB 3.9kHz=%.1fdB peak<=%.3f)\n",
           gChecks, g47, g175, g3900, peak);
    return 0;
}
