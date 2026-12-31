#include "echo.h"
#include "engine.h"
#include "simulations.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { MAC = 44100, PHONE = 48000, BLOCK = 512, PACKET = 480 };

static void clean(void *remover, const float *played, const float *mic, float *out, uint32_t n) {
  rf_echo_process(remover, played, mic, out, n);
}

// What a living room does to a sound: the direct way, and reflections that die down within 0.2 s.
enum { REFLECTIONS = 60 };
static struct {
  double late;
  float loud;
} room[REFLECTIONS];
static void furnish(void) {
  srand(7);
  for (int i = 0; i < REFLECTIONS; i++) {
    room[i].late = i ? .2 * rand() / RAND_MAX : 0;
    float sign = rand() % 2 ? 1 : -1;
    room[i].loud = i ? sign * .12f * (float)exp(-room[i].late / .04) : .3f;
  }
}

double sim_talk_from_the_living_room(sim_living_room s, const float *claude, const float *me, float *heard,
                                     int seconds) {
  furnish();
  const double speaker_rate = MAC * (1 + s.speaker_ppm * 1e-6), phone_rate = PHONE * (1 + s.phone_ppm * 1e-6);
  const long mac_frames = (long)seconds * MAC, phone_frames = (long)seconds * PHONE;
  float *air = calloc(mac_frames + MAC, sizeof(float));  // what the speaker plays, on its own clock

  rf_engine *speakers = rf_create(MAC, MAC, 4096), *to_claude = rf_create(PHONE, PHONE, 4096);
  rf_engine *played = rf_create(MAC, PHONE, 4096);
  rf_mic *mic = rf_mic_create(PHONE), *copy = rf_mic_create(PHONE);
  rf_echo *remover = rf_echo_create(PHONE, 1000);
  rf_cleaner cleaner = {clean, remover, played};
  rf_set_position(speakers, 1);
  rf_set_position(played, 1);
  rf_set_haste(played, s.haste);
  rf_mic_set_monitor(mic, copy);
  rf_mic_soft(mic, 1);
  rf_mic_soft(copy, 1);
  if (s.remover) {
    rf_set_played(speakers, played);
    rf_mic_set_cleaner(mic, &cleaner);
  }

  float in[BLOCK * 2], out[BLOCK * 2], packet[PACKET];
  AudioBufferList from = {1, {{2, sizeof in, in}}}, to = {1, {{2, sizeof out, out}}};
  long sent = 0, aired = 0, recorded = 0, got = 0;
  double next_mac = 0, next_speaker = .004, next_packet = .03, late = 0;
  while (recorded + PACKET <= phone_frames && sent + BLOCK <= mac_frames) {
    if (next_mac <= next_speaker && next_mac <= next_packet) {
      for (int i = 0; i < BLOCK; i++) in[i * 2] = in[i * 2 + 1] = claude[sent + i];
      rf_main_abl(speakers, &from, &to);
      sent += BLOCK;
      next_mac = (double)sent / MAC;
    } else if (next_speaker <= next_packet) {
      rf_other(speakers, out, BLOCK);
      for (int i = 0; i < BLOCK && aired + i < mac_frames; i++) air[aired + i] = out[i * 2];
      aired += BLOCK;
      next_speaker = .004 + aired / speaker_rate;
    } else {
      // The iPhone recorded this a moment ago.
      for (int i = 0; i < PACKET; i++) {
        double t = (recorded + i) / phone_rate - s.speaker_ms / 1000, x = 0;
        for (int r = 0; r < REFLECTIONS; r++) {
          double at = (t - room[r].late) * speaker_rate;
          long whole = (long)floor(at);
          if (whole < 0 || whole + 1 >= aired) continue;
          double part = at - whole;
          x += room[r].loud * (air[whole] * (1 - part) + air[whole + 1] * part);
        }
        packet[i] = (float)x + me[recorded + i] + 2e-4f * (float)(rand() / (double)RAND_MAX - .5);
      }
      rf_mic_feed(mic, to_claude, packet, 1, PACKET);
      // `copy` has exactly what goes to Claude, but only the last seconds of it.
      uint64_t now = rf_mic_now(copy);
      rf_mic_copy(copy, got, (uint32_t)(now - got), heard + got);
      got = (long)now;
      recorded += PACKET;
      double due = (recorded + PACKET) / phone_rate + .015, hiccup = pow(rand() / (double)RAND_MAX, 4) * s.jitter_ms;
      if (recorded % (20 * PHONE) == 0) hiccup = s.stall_ms;
      // Packets never overtake each other. After a long one, the others follow all at once.
      late = due + hiccup / 1000;
      next_packet = late > next_packet ? late : next_packet;
    }
  }
  rf_echo_stats stats = rf_echo_get_stats(remover);
  rf_echo_destroy(remover);
  rf_mic_destroy(mic);
  rf_mic_destroy(copy);
  rf_destroy(speakers);
  rf_destroy(to_claude);
  rf_destroy(played);
  free(air);
  return stats.found ? stats.delay_ms : -1;
}
