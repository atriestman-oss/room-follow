#include "mic.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define RING (1u << 19)  // frames remembered: about 11 seconds
#define MASK (RING - 1)
#define CHUNK 256
#define SILENCE 1e-7f  // -140 dB. No real microphone is ever that quiet

enum { NOTHING, OPEN, CLOSE };

struct rf_mic {
  double rate;
  float ring[RING];

  // Shared between the threads.
  _Atomic uint64_t heard, sounds, open_from;
  _Atomic int command, lag;
  _Atomic float gain, level, soft;
  _Atomic(const rf_cleaner *) cleaner;
  _Atomic(const rf_words *) words;

  // Only the audio thread touches these.
  bool open;
  uint64_t read;
  float hard_gain, soft_gain;
  float last_in, last_out;  // the rumble filter
  float room;               // how loud the room is when nobody talks
  const rf_words *saying;
  uint32_t said;
  rf_mic *monitor;
};

rf_mic *rf_mic_create(double rate) {
  rf_mic *m = calloc(1, sizeof *m);
  if (!m) return NULL;
  m->rate = rate;
  m->room = .002f;
  atomic_store(&m->gain, 1.f);
  atomic_store(&m->soft, -1.f);
  return m;
}

void rf_mic_destroy(rf_mic *m) { free(m); }
void rf_mic_set_gain(rf_mic *m, float gain) { atomic_store(&m->gain, gain); }
void rf_mic_set_monitor(rf_mic *m, rf_mic *monitor) { m->monitor = monitor; }
void rf_mic_set_cleaner(rf_mic *m, const rf_cleaner *c) { atomic_store(&m->cleaner, c); }
void rf_mic_say(rf_mic *m, const rf_words *words) { atomic_store(&m->words, words); }
void rf_mic_soft(rf_mic *m, float gain) { atomic_store(&m->soft, gain); }
void rf_mic_close(rf_mic *m) { atomic_store(&m->command, CLOSE); }
void rf_mic_open(rf_mic *m, uint64_t from) {
  atomic_store(&m->open_from, from);
  atomic_store(&m->command, OPEN);
}

uint64_t rf_mic_now(rf_mic *m) { return atomic_load(&m->heard); }
double rf_mic_lag(rf_mic *m) { return atomic_load(&m->lag) / m->rate; }
float rf_mic_level(rf_mic *m) { return atomic_load(&m->level); }
uint64_t rf_mic_sounds(rf_mic *m) { return atomic_load(&m->sounds); }

bool rf_mic_copy(rf_mic *m, uint64_t from, uint32_t n, float *out) {
  uint64_t heard = atomic_load_explicit(&m->heard, memory_order_acquire);
  if (from + n > heard || heard - from > RING - 8192) return false;
  for (uint32_t i = 0; i < n; i++) out[i] = m->ring[(from + i) & MASK];
  return true;
}

static float loudest(rf_mic *m, uint64_t from, uint32_t n) {
  float peak = 0;
  for (uint32_t i = 0; i < n; i++) peak = fmaxf(peak, fabsf(m->ring[(from + i) & MASK]));
  return peak;
}

// Takes out rumble below 70 Hz, applies the volume, and rounds off peaks instead of clipping them.
static float listen(rf_mic *m, const float *in, uint64_t at, uint32_t n) {
  float gain = atomic_load(&m->gain), keep = (float)exp(-2 * M_PI * 70 / m->rate), sum = 0;
  for (uint32_t i = 0; i < n; i++) {
    float y = keep * (m->last_out + in[i] - m->last_in);
    m->last_in = in[i];
    m->last_out = y;
    y *= gain;
    if (fabsf(y) > .8f) y = copysignf(.8f + .2f * tanhf((fabsf(y) - .8f) / .2f), y);
    m->ring[(at + i) & MASK] = y;
    sum += y * y;
  }
  return sqrtf(sum / (n ? n : 1));
}

void rf_mic_process(rf_mic *m, const float *in, float *out, uint32_t n) {
  uint64_t before = atomic_load_explicit(&m->heard, memory_order_relaxed), now = before + n;
  float level = listen(m, in, before, n);
  atomic_store_explicit(&m->heard, now, memory_order_release);
  atomic_store(&m->level, level);
  if (level > SILENCE) atomic_fetch_add(&m->sounds, 1);
  m->room += (level < m->room ? .2f : .0005f) * (level - m->room);

  int command = atomic_exchange(&m->command, NOTHING);
  if (command == CLOSE) m->open = false;
  if (command == OPEN && !m->open) {
    uint64_t from = atomic_load(&m->open_from), oldest = now > RING / 2 ? now - RING / 2 : 0;
    m->read = from < oldest ? oldest : from > before ? before : from;
    m->open = true;
    m->hard_gain = 0;
  }

  float soft = atomic_load(&m->soft);
  if (soft >= 0) {
    uint64_t late = (uint64_t)(m->rate * .16);
    float up = 1.f / (float)(m->rate * .02), down = 1.f / (float)(m->rate * .15);
    for (uint32_t i = 0; i < n; i++) {
      m->soft_gain = m->soft_gain < soft ? fminf(soft, m->soft_gain + up) : fmaxf(soft, m->soft_gain - down);
      out[i] = m->ring[(before + i - late) & MASK] * m->soft_gain;
    }
    m->read = now;
    m->hard_gain = 0;
    atomic_store(&m->lag, 0);
    return;
  }
  m->soft_gain = 0;

  if (!m->open && m->hard_gain <= 0) {
    memset(out, 0, n * sizeof(float));
    m->read = now;
    atomic_store(&m->lag, 0);
    return;
  }
  // Behind? Skip pauses until live again. Words themselves are never sped up or dropped.
  float silence = fmaxf(m->room * 4, .0025f);
  for (int tries = 0; tries < 64 && now - m->read > 2ull * n && loudest(m, m->read, 2 * n) < silence; tries++) {
    m->read += n;
  }
  float step = 1.f / (float)(m->rate * .004);
  for (uint32_t i = 0; i < n; i++) {
    m->hard_gain = m->open ? fminf(1, m->hard_gain + step) : fmaxf(0, m->hard_gain - step);
    out[i] = m->ring[(m->read + i) & MASK] * m->hard_gain;
  }
  m->read += n;
  atomic_store(&m->lag, (int)(now - m->read));
}

// The first channel. A sample that isn't a number would stay in the filters for good.
static void take(float *mono, const float *in, uint32_t channels, uint32_t n) {
  for (uint32_t i = 0; i < n; i++) mono[i] = isfinite(in[i * channels]) ? in[i * channels] : 0;
}

static void say(rf_mic *m, float *out, uint32_t n) {
  const rf_words *words = atomic_load(&m->words);
  if (words != m->saying) m->said = 0;
  m->saying = words;
  if (!words) return;
  for (uint32_t i = 0; i < n && m->said < words->frames; i++) out[i] += words->sound[m->said++];
  if (m->said >= words->frames) atomic_compare_exchange_strong(&m->words, &words, NULL);
}

void rf_mic_feed(rf_mic *m, rf_engine *e, const float *in, uint32_t channels, uint32_t frames) {
  float mono[CHUNK], heard[CHUNK], stereo[CHUNK * 2], unused[CHUNK * 2];
  for (uint32_t at = 0; at < frames; at += CHUNK) {
    uint32_t n = frames - at < CHUNK ? frames - at : CHUNK;
    take(mono, in + at * channels, channels, n);
    const rf_cleaner *cleaner = atomic_load(&m->cleaner);
    if (cleaner) {
      float played[CHUNK], cleaned[CHUNK];
      rf_other(cleaner->played, stereo, n);
      for (uint32_t i = 0; i < n; i++) played[i] = (stereo[2 * i] + stereo[2 * i + 1]) * .5f;
      cleaner->clean(cleaner->context, played, mono, cleaned, n);
      // Where nothing was heard, there was no echo either. And a muted microphone has to look like one.
      float peak = 0;
      for (uint32_t i = 0; i < n; i++) peak = fmaxf(peak, fabsf(mono[i]));
      for (uint32_t i = 0; i < n; i++) mono[i] = peak > SILENCE ? cleaned[i] : 0;
    }
    rf_mic_process(m, mono, heard, n);
    if (m->monitor) rf_mic_process(m->monitor, heard, unused, n);
    say(m, heard, n);
    for (uint32_t i = 0; i < n; i++) stereo[2 * i] = stereo[2 * i + 1] = heard[i];
    rf_main(e, stereo, unused, n);
  }
}

void rf_mic_abl(rf_mic *m, rf_engine *e, const AudioBufferList *in) {
  if (!in || !in->mNumberBuffers || !in->mBuffers[0].mData || !in->mBuffers[0].mNumberChannels) return;
  const AudioBuffer *b = &in->mBuffers[0];
  rf_mic_feed(m, e, b->mData, b->mNumberChannels, b->mDataByteSize / sizeof(float) / b->mNumberChannels);
}

void rf_mic_try_abl(rf_mic *m, const AudioBufferList *in) {
  if (!in || !in->mNumberBuffers || !in->mBuffers[0].mData || !in->mBuffers[0].mNumberChannels) return;
  const AudioBuffer *b = &in->mBuffers[0];
  uint32_t frames = b->mDataByteSize / sizeof(float) / b->mNumberChannels;
  float mono[CHUNK], unused[CHUNK];
  for (uint32_t at = 0; at < frames; at += CHUNK) {
    uint32_t n = frames - at < CHUNK ? frames - at : CHUNK;
    take(mono, (const float *)b->mData + at * b->mNumberChannels, b->mNumberChannels, n);
    rf_mic_process(m, mono, unused, n);
  }
}
