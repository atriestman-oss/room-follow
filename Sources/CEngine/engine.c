#include "engine.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define RING 65536u  // frames; a power of two
#define MASK (RING - 1)
#define TAPS 32     // length of the resampling filter
#define PHASES 512  // how many positions between two frames the filter is worked out for
#define CHUNK 512   // frames handled at a time

struct rf_engine {
  double main_rate, other_rate;
  double nominal;  // main frames for each frame of the other room, if both clocks were perfect
  double haste;
  uint32_t target;
  float ring[RING * 2];  // sound on its way to the other room
  float line[RING * 2];  // holds the main room back when both must be in time
  float filter[(PHASES + 1) * TAPS];

  // Shared between the threads.
  _Atomic uint64_t written, taken, underruns, overruns;
  _Atomic float main_volume, position, level, fill_shown, ppm_shown;
  _Atomic bool music, alone, paused;
  _Atomic uint32_t align, delay_shown, held_lag;
  _Atomic(rf_engine *) played;

  // Only the main speaker's audio thread touches these.
  float main_gain, other_gain;
  uint64_t line_write;
  uint64_t main_quiet, all_quiet;  // frames since the main room, and since anything, made a sound
  uint32_t delay, old_delay, fade_left, fade_length;
  float *held;  // what a pause holds on to
  uint32_t held_size;
  uint64_t held_write, held_read;
  float held_gain;
  rf_mic *monitor;

  // Only the other speaker's audio thread touches these.
  double phase, fill, drift;
  bool primed, whispers;
  float fade_in;
  uint32_t seed;
};

rf_engine *rf_create(double main_rate, double other_rate, uint32_t target) {
  rf_engine *e = calloc(1, sizeof *e);
  if (!e) return NULL;
  e->main_rate = main_rate;
  e->other_rate = other_rate;
  e->nominal = main_rate / other_rate;
  e->target = target;
  e->haste = 1;
  e->main_gain = 1;
  atomic_store(&e->main_volume, 1.f);
  e->fade_length = (uint32_t)(main_rate * .03);

  // A windowed sinc (Blackman), worked out once for every position between two frames.
  double cutoff = (e->nominal > 1 ? 1 / e->nominal : 1) * 0.94;
  for (int p = 0; p <= PHASES; p++) {
    double sum = 0, between = (double)p / PHASES;
    for (int t = 0; t < TAPS; t++) {
      double x = t - (TAPS / 2 - 1) - between, w = x / (TAPS / 2.0);
      double window = fabs(w) >= 1 ? 0 : 0.42 + 0.5 * cos(M_PI * w) + 0.08 * cos(2 * M_PI * w);
      double v = (fabs(x) < 1e-9 ? cutoff : sin(M_PI * cutoff * x) / (M_PI * x)) * window;
      e->filter[p * TAPS + t] = (float)v;
      sum += v;
    }
    for (int t = 0; t < TAPS; t++) e->filter[p * TAPS + t] /= (float)sum;
  }
  return e;
}

void rf_destroy(rf_engine *e) {
  if (e) free(e->held);
  free(e);
}

void rf_set_position(rf_engine *e, float p) { atomic_store(&e->position, fminf(1, fmaxf(0, p))); }
void rf_set_main_volume(rf_engine *e, float gain) { atomic_store(&e->main_volume, fminf(1, fmaxf(0, gain))); }
void rf_set_alone(rf_engine *e, bool alone) { atomic_store(&e->alone, alone); }
void rf_set_music(rf_engine *e, bool music) { atomic_store(&e->music, music); }
void rf_set_align_frames(rf_engine *e, uint32_t f) { atomic_store(&e->align, f < RING / 2 ? f : RING / 2); }
void rf_set_monitor(rf_engine *e, rf_mic *monitor) { e->monitor = monitor; }
void rf_set_haste(rf_engine *e, float haste) { e->haste = haste; }
void rf_set_whisper(rf_engine *e, bool whispers) { e->whispers = whispers; }
void rf_set_played(rf_engine *e, rf_engine *played) { atomic_store(&e->played, played); }

// ---- Pause

void rf_enable_hold(rf_engine *e) {
  e->held_size = (uint32_t)(e->main_rate * 180);
  e->held = calloc(e->held_size, 2 * sizeof(float));
  e->held_gain = 1;
}

void rf_set_paused(rf_engine *e, bool paused) { atomic_store(&e->paused, paused); }
double rf_hold_lag(rf_engine *e) { return atomic_load(&e->held_lag) / e->main_rate; }

// Replaces `x` with the sound that is due now: live, or what was held back by a pause.
static void hold(rf_engine *e, float *x, uint32_t n) {
  if (!e->held) return;
  bool paused = atomic_load(&e->paused);
  float *held = e->held;
  uint32_t size = e->held_size;
  for (uint32_t i = 0; i < n; i++) {
    uint64_t k = (e->held_write + i) % size * 2;
    held[k] = x[i * 2];
    held[k + 1] = x[i * 2 + 1];
  }
  e->held_write += n;
  if (e->held_write - e->held_read > size - 4096) e->held_read = e->held_write - size + 4096;

  // After a pause, catch up by skipping the silences between words.
  for (int tries = 0; !paused && tries < 64 && e->held_write - e->held_read > 3ull * n; tries++) {
    float loudest = 0;
    for (uint32_t i = 0; i < 2 * n; i++) {
      uint64_t k = (e->held_read + i) % size * 2;
      loudest = fmaxf(loudest, fmaxf(fabsf(held[k]), fabsf(held[k + 1])));
    }
    if (loudest > 1e-3f) break;
    e->held_read += n;
  }

  float step = 1.f / (float)(e->main_rate * .004);
  for (uint32_t i = 0; i < n; i++) {
    e->held_gain = paused ? fmaxf(0, e->held_gain - step) : fminf(1, e->held_gain + step);
    uint64_t k = e->held_read % size * 2;
    x[i * 2] = held[k] * e->held_gain;
    x[i * 2 + 1] = held[k + 1] * e->held_gain;
    if (e->held_gain > 0) e->held_read++;
  }
  atomic_store(&e->held_lag, (uint32_t)(e->held_write - e->held_read));
}

// ---- The main room, which also fills the ring for the other one

void rf_main(rf_engine *e, const float *in, float *out, uint32_t n) {
  float position = atomic_load(&e->position);
  bool music = atomic_load(&e->music);
  float want_main, want_other;
  if (music) {
    want_main = cosf(position * (float)M_PI_2);
    want_other = sinf(position * (float)M_PI_2);
  } else {
    want_other = position >= .5f;
    want_main = 1 - want_other;
  }
  want_main *= atomic_load(&e->main_volume);
  float step = 1.f / (float)(e->main_rate * (music ? .25 : .06));

  // With a voice, start holding the main room back once it has gone quiet, and stop once both rooms have.
  // Otherwise the end of a word still in the air would overlap the start of the next.
  uint32_t align = atomic_load(&e->align), delay = music || want_other > 0 ? align : 0;
  uint64_t quiet_for = delay ? e->main_quiet : e->all_quiet;
  uint64_t quiet_needed = (uint64_t)(align > e->delay ? align : e->delay) + e->fade_length;
  if (delay != e->delay && !e->fade_left && (music || quiet_for > quiet_needed)) {
    e->old_delay = e->delay;
    e->delay = delay;
    e->fade_left = e->fade_length;
  }

  uint64_t w = atomic_load_explicit(&e->written, memory_order_relaxed);
  uint64_t r = atomic_load_explicit(&e->taken, memory_order_acquire);
  bool alone = atomic_load(&e->alone), fits = !alone && w - r + n < RING - TAPS;
  if (!fits && !alone) atomic_fetch_add(&e->overruns, 1);

  float peak = 0;
  for (uint32_t i = 0; i < n; i++) {
    e->main_gain += fmaxf(-step, fminf(step, want_main - e->main_gain));
    e->other_gain += fmaxf(-step, fminf(step, want_other - e->other_gain));
    // The volumes go in before the delays, so both rooms hand over at the same syllable.
    float in_main = 0, anywhere = 0;
    uint64_t at_line = (e->line_write & MASK) * 2, at_ring = ((w + i) & MASK) * 2;
    for (int c = 0; c < 2; c++) {
      float x = in[i * 2 + c];
      anywhere = fmaxf(anywhere, fabsf(x));
      e->line[at_line + c] = x * e->main_gain;
      in_main = fmaxf(in_main, fabsf(x * e->main_gain));
      if (fits) e->ring[at_ring + c] = x * e->other_gain;
    }
    peak = fmaxf(peak, anywhere);
    e->main_quiet = in_main < 3e-4f ? e->main_quiet + 1 : 0;
    e->all_quiet = anywhere < 3e-4f ? e->all_quiet + 1 : 0;

    uint64_t now = ((e->line_write - e->delay) & MASK) * 2, was = ((e->line_write - e->old_delay) & MASK) * 2;
    float fade = e->fade_left ? (float)e->fade_left / e->fade_length : 0;
    for (int c = 0; c < 2; c++) out[i * 2 + c] = e->line[now + c] * (1 - fade) + e->line[was + c] * fade;
    if (e->fade_left) e->fade_left--;
    e->line_write++;
  }
  if (fits) atomic_store_explicit(&e->written, w + n, memory_order_release);
  atomic_store(&e->level, peak);
  atomic_store(&e->delay_shown, e->delay);
}

// ---- The other room

void rf_other(rf_engine *e, float *out, uint32_t n) {
  uint64_t w = atomic_load_explicit(&e->written, memory_order_acquire);
  uint64_t r = atomic_load_explicit(&e->taken, memory_order_relaxed);
  double there = (double)(w - r) - e->phase, need = n * e->nominal * 1.01 + TAPS + 2;
  size_t bytes = n * 2 * sizeof(float);
  if (!e->primed) {
    if (there < e->target + need) {
      memset(out, 0, bytes);
      return;
    }
    r = w - (uint64_t)(e->target + n * e->nominal);
    e->phase = 0;
    e->primed = true;
    e->fade_in = 0;
    there = (double)(w - r);
    e->fill = there;
  }
  if (there < need || there > e->target * 6.0 + need) {  // ran dry, or slept through a lot: start over
    atomic_fetch_add(&e->underruns, 1);
    e->primed = false;
    memset(out, 0, bytes);
    atomic_store_explicit(&e->taken, r, memory_order_release);
    return;
  }

  // Play a hair faster when the ring is too full, a hair slower when it is too empty.
  // `drift` learns how far the two clocks are apart. Never more than 0.3 %, which nobody can hear.
  double dt = n / e->other_rate, haste = e->haste;
  e->fill += (there - e->fill) * (1 - exp(-dt / 4.0 * haste));
  double off = (e->fill - (e->target + n * e->nominal)) / e->main_rate;
  e->drift = fmax(-.002, fmin(.002, e->drift + off * dt * 0.000225 * haste * haste));
  double adjust = fmax(-.003, fmin(.003, off * 0.03 * haste + e->drift)), step = e->nominal * (1 + adjust);

  double phase = e->phase;
  for (uint32_t i = 0; i < n; i++) {
    double at = phase * PHASES;
    int p = (int)at;
    float between = (float)(at - p), left = 0, right = 0;
    const float *a = e->filter + p * TAPS, *b = a + TAPS;
    for (int t = 0; t < TAPS; t++) {
      float weight = a[t] + (b[t] - a[t]) * between;
      uint64_t k = ((r + t) & MASK) * 2;
      left += e->ring[k] * weight;
      right += e->ring[k + 1] * weight;
    }
    if (e->fade_in < 1) {
      e->fade_in = fminf(1, e->fade_in + 1.f / 480);
      left *= e->fade_in;
      right *= e->fade_in;
    }
    out[i * 2] = left;
    out[i * 2 + 1] = right;
    phase += step;
    uint64_t whole = (uint64_t)phase;
    r += whole;
    phase -= whole;
  }
  e->phase = phase;
  atomic_store_explicit(&e->taken, r, memory_order_release);
  atomic_store(&e->fill_shown, (float)e->fill);
  atomic_store(&e->ppm_shown, (float)(adjust * 1e6));
}

rf_stats rf_get_stats(rf_engine *e) {
  return (rf_stats){
      .underruns = atomic_load(&e->underruns),
      .overruns = atomic_load(&e->overruns),
      .fill = atomic_load(&e->fill_shown),
      .ppm = atomic_load(&e->ppm_shown),
      .level = atomic_load(&e->level),
      .delay = atomic_load(&e->delay_shown),
  };
}

// ---- Core Audio's buffer lists

static uint32_t frames_in(const AudioBufferList *b) {
  if (!b || !b->mNumberBuffers || !b->mBuffers[0].mNumberChannels) return 0;
  return b->mBuffers[0].mDataByteSize / sizeof(float) / b->mBuffers[0].mNumberChannels;
}

static void clear(AudioBufferList *out) {
  for (uint32_t b = 0; b < out->mNumberBuffers; b++) {
    if (out->mBuffers[b].mData) memset(out->mBuffers[b].mData, 0, out->mBuffers[b].mDataByteSize);
  }
}

// Writes stereo to a device's first two channels, whether they share a buffer or not.
static void spread(AudioBufferList *out, const float *stereo, uint32_t at, uint32_t n) {
  uint32_t channel = 0;
  for (uint32_t b = 0; b < out->mNumberBuffers && channel < 2; b++) {
    uint32_t channels = out->mBuffers[b].mNumberChannels;
    float *to = out->mBuffers[b].mData;
    for (uint32_t c = 0; c < channels && channel < 2; c++, channel++) {
      for (uint32_t i = 0; to && i < n; i++) to[(at + i) * channels + c] = stereo[i * 2 + channel];
    }
  }
}

void rf_main_abl(rf_engine *e, const AudioBufferList *in, AudioBufferList *out) {
  clear(out);
  // The captured sound is the last input, after any inputs the speaker's own device has.
  const AudioBuffer *tap = in && in->mNumberBuffers ? &in->mBuffers[in->mNumberBuffers - 1] : NULL;
  uint32_t channels = tap ? tap->mNumberChannels : 0;
  uint32_t have = tap && tap->mData && channels ? tap->mDataByteSize / sizeof(float) / channels : 0;
  uint32_t total = frames_in(out);
  float a[CHUNK * 2], b[CHUNK * 2];
  for (uint32_t at = 0; at < total; at += CHUNK) {
    uint32_t n = total - at < CHUNK ? total - at : CHUNK;
    for (uint32_t i = 0; i < n; i++) {
      for (uint32_t c = 0; c < 2; c++) {
        a[i * 2 + c] = at + i < have ? ((const float *)tap->mData)[(at + i) * channels + (c < channels ? c : 0)] : 0;
      }
    }
    if (e->monitor) {
      float mono[CHUNK], unused[CHUNK];
      for (uint32_t i = 0; i < n; i++) mono[i] = (a[i * 2] + a[i * 2 + 1]) * .5f;
      rf_mic_process(e->monitor, mono, unused, n);
    }
    hold(e, a, n);
    rf_engine *played = atomic_load(&e->played);
    if (played) rf_main(played, a, b, n);
    rf_main(e, a, b, n);
    spread(out, b, at, n);
  }
}

void rf_other_abl(rf_engine *e, AudioBufferList *out) {
  clear(out);
  uint32_t total = frames_in(out);
  float stereo[CHUNK * 2];
  for (uint32_t at = 0; at < total; at += CHUNK) {
    uint32_t n = total - at < CHUNK ? total - at : CHUNK;
    rf_other(e, stereo, n);
    for (uint32_t i = 0; e->whispers && i < n; i++) {
      e->seed = e->seed * 1664525u + 1013904223u;
      float noise = ((float)(e->seed >> 8) / 8388608.f - 1) * 7e-4f;
      stereo[2 * i] += noise;
      stereo[2 * i + 1] += noise;
    }
    spread(out, stereo, at, n);
  }
}
