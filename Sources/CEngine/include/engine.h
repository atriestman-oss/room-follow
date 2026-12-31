#pragma once
#include <CoreAudio/CoreAudioTypes.h>
#include <stdbool.h>
#include <stdint.h>

// Two rooms, two clocks.
//
// The main room's speaker keeps time. Everything for the other room goes through a ring buffer and a
// resampler that follows the other speaker's own clock, so the buffer neither runs dry nor fills up, however
// long it plays.
//
// rf_main and rf_other run on real-time audio threads: no locks, no memory allocation, no waiting.
// All sound is stereo, interleaved, 32-bit float.

typedef struct rf_engine rf_engine;
typedef struct rf_mic rf_mic;

// `target` is how many frames to keep in the ring. More survives a busier Mac, less arrives sooner.
rf_engine *rf_create(double main_rate, double other_rate, uint32_t target);
void rf_destroy(rf_engine *);

// 0 is the main room, 1 the other room.
void rf_set_position(rf_engine *, float position);
void rf_set_main_volume(rf_engine *, float gain);
// Nobody plays the other room's sound right now, so don't collect it.
void rf_set_alone(rf_engine *, bool alone);
// Voice (false): one room at a time, handed over at the same syllable.
// Music (true): both rooms in time with each other, with an equal-power crossfade.
void rf_set_music(rf_engine *, bool music);
// How quickly to follow the other clock. To be set before the first sound. 1 is normal. 0.1 keeps the delay steadier
// when the other side takes its sound in uneven bites, which echo removal needs.
void rf_set_haste(rf_engine *, float haste);
// To be set before the first sound, too. rf_other_abl then never gives total silence, but at least a whisper of
// noise at -68 dB, quieter than any room.
void rf_set_whisper(rf_engine *, bool whispers);
// How many frames later than the main speaker the other one is heard.
void rf_set_align_frames(rf_engine *, uint32_t frames);

void rf_main(rf_engine *, const float *in, float *out, uint32_t frames);
void rf_other(rf_engine *, float *out, uint32_t frames);
// The same, for Core Audio's buffer lists.
void rf_main_abl(rf_engine *, const AudioBufferList *in, AudioBufferList *out);
void rf_other_abl(rf_engine *, AudioBufferList *out);

typedef struct {
  uint64_t underruns, overruns;
  double fill, ppm;  // frames in the ring, and how far the other clock is off, in parts per million
  float level;
  uint32_t delay;  // frames the main room is held back at the moment
} rf_stats;
rf_stats rf_get_stats(rf_engine *);

// Pause holds the sound, for up to 3 minutes, and carries on with the same word.
void rf_enable_hold(rf_engine *);
void rf_set_paused(rf_engine *, bool paused);
double rf_hold_lag(rf_engine *);  // seconds behind live

// Copies the captured sound to `monitor` as it comes in, for the transcript.
void rf_set_monitor(rf_engine *, rf_mic *monitor);
// Copies what the speakers get to `played`, for echo removal. May change while running. NULL: no copy.
void rf_set_played(rf_engine *, rf_engine *played);

#include "mic.h"
