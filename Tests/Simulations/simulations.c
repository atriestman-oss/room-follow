#include "simulations.h"
#include "engine.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define BLOCK 512

static double random_share(void) { return rand() / (double)RAND_MAX; }

// Fits the best sine near 1 kHz. What is left over, compared with the whole, in dB.
static double noise(const float *x, int n, double rate) {
  double best = 1e9, best_hz = 1000;
  for (int pass = 0; pass < 3; pass++) {
    double span = pass == 0 ? 1 : pass == 1 ? .05 : .003, center = best_hz;
    for (int k = -40; k <= 40; k++) {
      double hz = center + span * k / 40, ss = 0, cc = 0, sc = 0, xs = 0, xc = 0, xx = 0;
      for (int i = 0; i < n; i++) {
        double a = 2 * M_PI * hz * i / rate, s = sin(a), c = cos(a);
        ss += s * s;
        cc += c * c;
        sc += s * c;
        xs += x[i] * s;
        xc += x[i] * c;
        xx += x[i] * x[i];
      }
      double d = ss * cc - sc * sc, a = (xs * cc - xc * sc) / d, b = (xc * ss - xs * sc) / d;
      double rest = (xx - a * xs - b * xc) / xx;
      if (rest < best) {
        best = rest;
        best_hz = hz;
      }
    }
  }
  return 10 * log10(best);
}

sim_clocks sim_two_clocks(double ppm, double seconds) {
  const double rate = 44100, other_rate = rate * (1 + ppm * 1e-6);
  enum { KEEP = 8192 };
  static float kept[KEEP];
  rf_engine *e = rf_create(rate, rate, 2048);
  rf_set_position(e, 1);
  float in[BLOCK * 2], out[BLOCK * 2];
  double main_time = 0, other_time = .013, main_late = 0, other_late = 0, drift = 0;
  long sent = 0, played = 0, total = (long)(seconds * other_rate);
  int got = 0;
  while (played < total) {
    if (main_time + main_late < other_time + other_late) {
      for (int i = 0; i < BLOCK; i++, sent++) {
        in[i * 2] = in[i * 2 + 1] = .5f * sinf((float)fmod(2 * M_PI * 1000 * sent / rate, 2 * M_PI));
      }
      rf_main(e, in, out, BLOCK);
      main_time += BLOCK / rate;
      main_late = random_share() * .004;
    } else {
      rf_other(e, out, BLOCK);
      played += BLOCK;
      other_time += BLOCK / other_rate;
      other_late = random_share() * .004;
      if (played > total / 2) drift = fmax(drift, fabs(rf_get_stats(e).fill - (2048 + BLOCK)));
      if (played > total - KEEP - BLOCK) {
        for (int i = 0; i < BLOCK && got < KEEP; i++) kept[got++] = out[i * 2];
      }
    }
  }
  rf_stats s = rf_get_stats(e);
  rf_destroy(e);
  return (sim_clocks){s.underruns, s.overruns, drift, noise(kept, KEEP, rate)};
}

sim_walk sim_walk_out_and_back(void) {
  enum { RATE = 44100, ALIGN = 9000, RING = 2063, BLOCKS = RATE * 12 / BLOCK };
  const long total = (long)BLOCKS * BLOCK;
  rf_engine *e = rf_create(RATE, RATE, 2048);
  rf_set_align_frames(e, ALIGN);
  float in[BLOCK * 2], out[BLOCK * 2], away[BLOCK * 2];
  float *main = calloc(total, sizeof(float)), *other = calloc(total + ALIGN, sizeof(float));
  for (int i = 0; i < BLOCK * 2; i++) in[i] = .5f;
  for (long b = 0; b < BLOCKS; b++) {
    double t = b * BLOCK / (double)RATE;
    rf_set_position(e, t >= 3 && t < 7 ? 1 : 0);
    rf_main(e, in, out, BLOCK);
    rf_other(e, away, BLOCK);
    for (int i = 0; i < BLOCK; i++) {
      long k = b * BLOCK + i, later = k + ALIGN - RING;
      main[k] = out[i * 2];
      if (later >= 0 && later < total + ALIGN) other[later] = away[i * 2];
    }
  }
  double both = 0, sum = 0;
  for (long k = 0; k < total; k++) {
    both += main[k] > .05f && other[k] > .05f && main[k] + other[k] > .6f;
    sum += main[k] + other[k];
  }
  memset(in, 0, sizeof in);
  for (int b = 0; b < 60; b++) {
    rf_main(e, in, out, BLOCK);
    rf_other(e, away, BLOCK);
  }
  uint32_t delay = rf_get_stats(e).delay;
  rf_destroy(e);
  free(main);
  free(other);
  return (sim_walk){both / (RATE / 1000.0), sum / (.5 * total), delay};
}

sim_click sim_music_click(void) {
  enum { RATE = 44100, ALIGN = 9000, RING = 2063 };
  rf_engine *e = rf_create(RATE, RATE, 2048);
  rf_set_music(e, true);
  rf_set_position(e, .5f);
  rf_set_align_frames(e, ALIGN);
  float in[BLOCK * 2], out[BLOCK * 2], away[BLOCK * 2];
  sim_click r = {0};
  long main_at = 0, other_at = 0;
  for (long b = 0; b < 400; b++) {
    memset(in, 0, sizeof in);
    if (b == 300) in[200] = in[201] = 1;
    rf_main(e, in, out, BLOCK);
    rf_other(e, away, BLOCK);
    for (int i = 0; b >= 300 && i < BLOCK; i++) {
      long k = b * BLOCK + i;
      if (fabsf(out[i * 2]) > r.main_level) {
        r.main_level = fabsf(out[i * 2]);
        main_at = k;
      }
      if (fabsf(away[i * 2]) > r.other_level) {
        r.other_level = fabsf(away[i * 2]);
        other_at = k + ALIGN - RING;
      }
    }
  }
  rf_destroy(e);
  r.apart = labs(main_at - other_at);
  return r;
}

// ---- Words are tones, and each has a loudness of its own, so that every one of them can be found again.

static void add_words(float *x, int count, int first, int every, int length, double rate, float base, float step) {
  for (int k = 0; k < count; k++) {
    for (int i = 0; i < length; i++) {
      x[first + k * every + i] += (base + step * k) * sinf((float)(2 * M_PI * 1000 * i / rate));
    }
  }
}

// Counts the 10 ms pieces of each word. Only its steady part counts, not the edges.
static bool find_words(const float *x, int n, int count, float base, float step, int *seen) {
  int last = -1;
  bool in_order = true;
  for (int i = 0; i + 960 < n; i += 480) {
    float half[2] = {0};
    for (int j = 0; j < 960; j++) half[j / 480] = fmaxf(half[j / 480], fabsf(x[i + j]));
    if (half[0] < base * .9f || fabsf(half[0] - half[1]) > step * .2f) continue;
    int k = (int)lroundf((half[0] - base) / step);
    if (k < 0 || k >= count) continue;
    if (!seen[k] && k < last) in_order = false;
    last = k;
    seen[k]++;
  }
  return in_order;
}

sim_pause sim_pause_and_resume(void) {
  enum { RATE = 44100, TOTAL = RATE * 40, WORDS = 40 };
  const double pause = 5.13, resume = 15.13;
  float *in = calloc(TOTAL, sizeof(float)), *out = calloc(TOTAL, sizeof(float));
  add_words(in, WORDS, RATE, RATE * 9 / 10, RATE * 6 / 10, RATE, .1f, .01f);
  rf_engine *e = rf_create(RATE, RATE, 4096);
  rf_enable_hold(e);
  float a[BLOCK * 2], b[BLOCK * 2];
  AudioBufferList from = {1, {{2, sizeof a, a}}}, to = {1, {{2, sizeof b, b}}};
  sim_pause r = {.seconds_to_live = -1};
  for (int at = 0; at + BLOCK <= TOTAL; at += BLOCK) {
    double t = at / (double)RATE;
    rf_set_paused(e, t >= pause && t < resume);
    for (int i = 0; i < BLOCK; i++) a[i * 2] = a[i * 2 + 1] = in[at + i];
    rf_main_abl(e, &from, &to);
    for (int i = 0; i < BLOCK; i++) {
      out[at + i] = b[i * 2];
      if (t > pause + .03 && t < resume) r.loudest_while_paused = fmaxf(r.loudest_while_paused, fabsf(b[i * 2]));
    }
    if (t > resume && r.seconds_to_live < 0 && rf_hold_lag(e) < .05) r.seconds_to_live = t - resume;
  }
  int seen[WORDS] = {0};
  r.in_order = find_words(out, TOTAL, WORDS, .1f, .01f, seen);
  double sent = 0, heard = 0;
  for (int k = 0; k < WORDS; k++) r.words += seen[k] > 20;
  for (int i = 0; i < TOTAL; i++) {
    sent += in[i] * in[i];
    heard += out[i] * out[i];
  }
  r.share = heard / sent;
  rf_destroy(e);
  free(in);
  free(out);
  return r;
}

sim_gate sim_late_opening(void) {
  enum { RATE = 48000, TOTAL = RATE * 14, WORDS = 24, STEP = 256, OPENS = 4 };
  float *in = calloc(TOTAL, sizeof(float)), *out = calloc(TOTAL, sizeof(float));
  for (int i = 0; i < TOTAL; i++) in[i] = .0004f * (float)(random_share() - .5);
  add_words(in, WORDS, RATE, RATE / 2, RATE * 3 / 10, RATE, .1f, .02f);
  rf_mic *m = rf_mic_create(RATE);
  sim_gate r = {.seconds_to_live = -1};
  const int word = RATE + OPENS * RATE / 2, known = word + RATE * 12 / 10;
  for (int t = 0; t + STEP <= TOTAL; t += STEP) {
    if (t <= known && t + STEP > known) rf_mic_open(m, word - RATE / 20);
    rf_mic_process(m, in + t, out + t, STEP);
    double lag = rf_mic_lag(m);
    r.most_behind = fmax(r.most_behind, lag);
    if (r.most_behind > .5 && lag < .02 && r.seconds_to_live < 0) r.seconds_to_live = (t - known) / (double)RATE;
  }
  for (int i = 0; i < word; i++) r.leaked = fmaxf(r.leaked, fabsf(out[i]));
  int seen[WORDS] = {0};
  r.in_order = find_words(out, TOTAL, WORDS, .1f, .02f, seen);
  for (int k = 0; k < WORDS; k++) *(k < OPENS ? &r.before : &r.after) += seen[k] > 5;
  rf_mic_destroy(m);
  free(in);
  free(out);
  return r;
}
