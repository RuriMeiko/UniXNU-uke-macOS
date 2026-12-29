// SPDX-License-Identifier: BSD-2-Clause-Patent
// Real-time-safe 4-channel speaker DSP core for Xiaomi Pad 7 (48 kHz, zero heap allocations).
// Implements Xiaomi ODM DAX 20-band speaker voicing, sub-bass excursion protection, profile shaping,
// orientation-aware 4-speaker stereo routing (0/90/180/270 deg), and peak regulator/limiter.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    UKE_AUDIO_PROFILE_BYPASS  = 0,
    UKE_AUDIO_PROFILE_DYNAMIC = 1,
    UKE_AUDIO_PROFILE_MOVIE   = 2,
    UKE_AUDIO_PROFILE_MUSIC   = 3,
    UKE_AUDIO_PROFILE_VOICE   = 4,
} UkeAudioProfile;

typedef enum {
    UKE_ROT_0   = 0,   // landscape default: FL+RL = Left, FR+RR = Right
    UKE_ROT_90  = 90,  // portrait CW:  FL+FR = Left, RL+RR = Right
    UKE_ROT_180 = 180, // landscape inverted: FR+RR = Left, FL+RL = Right
    UKE_ROT_270 = 270, // portrait CCW: RL+RR = Left, FL+FR = Right
} UkeAudioRotation;

#define UKE_DSP_STAGES 10u

typedef struct {
    float b0, b1, b2, a1, a2;
    float z1, z2;
} UkeBiquad;

typedef struct {
    float sample_rate;
    UkeAudioProfile profile;
    UkeAudioRotation rotation;
    float width;              // M/S stereo widening multiplier (1.0 = neutral)
    float makeup_linear;      // gentle profile gain compensation
    float limiter_ceiling;    // linear hard ceiling (default 0.891 = -1 dBFS)
    float env[4];             // per-channel peak envelope follower
    UkeBiquad eq[2][UKE_DSP_STAGES]; // stereo voicing cascade before 4-ch matrix
    uint32_t clipped_samples; // telemetry counter
} UkeDaxDsp;

void uke_dax_init(UkeDaxDsp *dsp, float sample_rate, UkeAudioProfile profile);
void uke_dax_set_profile(UkeDaxDsp *dsp, UkeAudioProfile profile);
void uke_dax_set_rotation(UkeDaxDsp *dsp, int degrees);

// Process interleaved stereo float32 input [L, R, ...] into interleaved 4-ch output [FL, FR, RL, RR, ...].
void uke_dax_process_2to4(UkeDaxDsp *dsp, const float *in_stereo, float *out_quad, size_t frames);

// Process interleaved stereo float32 in-place (for 2-ch HAL output paths that mirror into 4 amps in TDM).
void uke_dax_process_stereo(UkeDaxDsp *dsp, float *io_stereo, size_t frames);

#ifdef __cplusplus
}
#endif
