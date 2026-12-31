#pragma once
#include "engine.h"

// What the microphone hears on its way to Claude: volume, a noise gate, and a memory of the last seconds.
//
// The gate comes in two kinds:
//   soft  One unbroken stream, always 160 ms late, only turned down between words. Claude removes the echo of its own
//         voice by comparing what it plays with what it hears. That only works if the echo arrives whole and always
//         equally late, so this is the one to use on a call.
//   hard  Silence until rf_mic_open, which can reach back in time, so the word that opened it is still heard. It
//         catches up with the present by skipping pauses.

rf_mic *rf_mic_create(double rate);
void rf_mic_destroy(rf_mic *);
void rf_mic_set_gain(rf_mic *, float gain);

void rf_mic_soft(rf_mic *, float gain);     // the soft gate's volume right now; negative turns it off
void rf_mic_open(rf_mic *, uint64_t from);  // a frame number; rf_mic_now() means from now on
void rf_mic_close(rf_mic *);

uint64_t rf_mic_now(rf_mic *);  // frames heard so far
double rf_mic_lag(rf_mic *);    // seconds still to catch up
float rf_mic_level(rf_mic *);
// Goes up with every piece of sound that isn't pure silence. When it stands still while rf_mic_now goes on, the
// microphone is muted or gone.
uint64_t rf_mic_sounds(rf_mic *);
// Copies `frames` frames starting at `from`. False if they are not there yet or no longer there.
bool rf_mic_copy(rf_mic *, uint64_t from, uint32_t frames, float *out);

// Takes Claude's own voice out of the microphone before anything else hears it.
typedef struct {
  void (*clean)(void *context, const float *played, const float *mic, float *out, uint32_t frames);
  void *context;
  rf_engine *played;  // where to get what the speakers were given, see rf_set_played
} rf_cleaner;
// May change while running. NULL: leave the microphone as it is. Keep the old one alive for another second.
void rf_mic_set_cleaner(rf_mic *, const rf_cleaner *);

// Says something to Claude that nobody in the room hears, on top of the microphone.
typedef struct {
  const float *sound;
  uint32_t frames;
} rf_words;
// `words` has to stay where it is until it was said. NULL: be quiet.
void rf_mic_say(rf_mic *, const rf_words *words);

void rf_mic_process(rf_mic *, const float *mono, float *out, uint32_t frames);
void rf_mic_set_monitor(rf_mic *, rf_mic *monitor);  // gets a copy of what Claude hears of the room
void rf_mic_feed(rf_mic *, rf_engine *, const float *in, uint32_t channels, uint32_t frames);
void rf_mic_abl(rf_mic *, rf_engine *, const AudioBufferList *in);
// Only listens, to find out whether a microphone is alive. Passes nothing on.
void rf_mic_try_abl(rf_mic *, const AudioBufferList *in);
