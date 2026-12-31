#pragma once
#include <stdbool.h>
#include <stdint.h>

// Takes the sound a speaker plays out of what a microphone hears. The work is done by AEC3, the echo
// canceller from WebRTC that Chrome uses. It changes no volumes and removes no noise.
//
// Only one thread at a time may call rf_echo_process. It never waits, and it neither takes nor frees memory.

typedef struct rf_echo rf_echo;

// rate: 16000, 32000 or 48000. max_delay_ms: how late the echo may be, 1 to 1000. NULL if either is anything
// else. Takes some 50 ms, so not on the audio thread.
rf_echo *rf_echo_create(int rate, int max_delay_ms);
void rf_echo_destroy(rf_echo *);

// Mono, -1..1, any number of frames per call. played: what the speaker was given. mic: what the microphone
// heard, just as many frames. The echo of played[i] turns up in mic some 20 to max_delay_ms milliseconds
// later. out: the microphone without the echo, one unbroken stream that is always equally late: 558 frames
// (11.6 ms) at 48000, 372 (11.6 ms) at 32000 and 128 (8 ms) at 16000. out may be the same memory as mic.
void rf_echo_process(rf_echo *, const float *played, const float *mic, float *out, uint32_t frames);

typedef struct {
  float delay_ms;    // how late the echo is, to within some 6 ms
  float removed_db;  // how much quieter the microphone got while the speaker played, over the last few
                     // seconds; less when somebody talks at the same time
  bool found;        // it has locked on to the echo; until then the other two are 0
} rf_echo_stats;

// From any thread.
rf_echo_stats rf_echo_get_stats(rf_echo *);
