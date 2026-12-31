#pragma once
#include <stdbool.h>
#include <stdint.h>

// Plays the engine against made-up clocks and rooms, much faster than real time.

// Two devices whose clocks are `ppm` parts per million apart, each called at slightly uneven times.
typedef struct {
  uint64_t dropouts, overruns;
  double drift;     // frames the buffer strayed from where it should be
  double noise_db;  // what is left of a pure tone's recording without the tone
} sim_clocks;
sim_clocks sim_two_clocks(double ppm, double seconds);

// Somebody walks to the other room and back while Claude talks.
typedef struct {
  double both_ms;     // heard in both rooms at once
  double heard_once;  // share of the speech that is heard exactly once
  uint32_t delay_after_pause;
} sim_walk;
sim_walk sim_walk_out_and_back(void);

// Music plays in both rooms. How many frames apart does a click land?
typedef struct {
  long apart;
  float main_level, other_level;
} sim_click;
sim_click sim_music_click(void);

// 40 words, with a pause of 10 seconds in the middle.
typedef struct {
  float loudest_while_paused;
  int words;
  bool in_order;
  double share;  // of the sound that was heard in the end
  double seconds_to_live;
} sim_pause;
sim_pause sim_pause_and_resume(void);

// 24 words, and the gate opens at the fifth, 1.2 s late, reaching back in time.
typedef struct {
  float leaked;  // loudest sound before the word that opened it
  int before, after;
  bool in_order;
  double seconds_to_live, most_behind;
} sim_gate;
sim_gate sim_late_opening(void);

// Claude talks through a speaker in the living room, and an iPhone there listens. Everything in between is real: both
// clocks, the ring for the other room, packets that arrive unevenly over Wi-Fi, echo removal, and the way to Claude.
typedef struct {
  double speaker_ms;  // from the engine until it is heard, a Bluetooth speaker takes 200 to 400
  double speaker_ppm, phone_ppm;
  double jitter_ms;  // how late a packet can be
  double stall_ms;   // and every 20 seconds, one that takes this long
  bool remover;
  float haste;
} sim_living_room;
// `claude` at 44100 and `me` at 48000 frames a second, `heard` is what arrives at Claude, at 48000. All three are mono
// and `seconds` long. Returns how late the remover thinks the echo is, in ms, or -1 if it never found it.
double sim_talk_from_the_living_room(sim_living_room, const float *claude, const float *me, float *heard, int seconds);
