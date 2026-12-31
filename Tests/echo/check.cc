// Checks the echo remover from the outside, the way the app uses it. Makes up its own speech and its own
// rooms, and never plays a sound. run.sh builds and starts it, README.md explains the numbers.

extern "C" {
#include "echo.h"
// The same code once more, with the settings AEC3 comes with. See run.sh.
rf_echo *stock_create(int rate, int max_delay_ms);
void stock_destroy(rf_echo *);
void stock_process(rf_echo *, const float *played, const float *mic, float *out, uint32_t frames);
rf_echo_stats stock_get_stats(rf_echo *);
}

#include <unistd.h>

#include <atomic>
#include <chrono>
#include <filesystem>
#include <format>
#include <functional>
#include <future>
#include <limits>
#include <new>
#include <semaphore>

#include "sound.h"

// Counts every time memory is taken or given back. The code under test only does so through these.
std::atomic<int> memory_calls{0};
void *operator new(size_t size) {
  memory_calls++;
  if (void *p = malloc(size)) return p;
  throw std::bad_alloc();
}
void *operator new(size_t size, std::align_val_t align) {
  memory_calls++;
  void *p = nullptr;
  if (posix_memalign(&p, std::max(sizeof p, static_cast<size_t>(align)), size) == 0) return p;
  throw std::bad_alloc();
}
void operator delete(void *p) noexcept {
  memory_calls++;
  free(p);
}
void operator delete(void *p, size_t) noexcept { operator delete(p); }
void operator delete(void *p, std::align_val_t) noexcept { operator delete(p); }
void operator delete(void *p, size_t, std::align_val_t) noexcept { operator delete(p); }

namespace {

struct Remover {
  decltype(rf_echo_create) *create;
  decltype(rf_echo_destroy) *destroy;
  decltype(rf_echo_process) *process;
  decltype(rf_echo_get_stats) *stats;
};
const Remover kStock = {stock_create, stock_destroy, stock_process, stock_get_stats};
const Remover kOurs = {rf_echo_create, rf_echo_destroy, rf_echo_process, rf_echo_get_stats};

// The delay echo.h promises.
int Late(int rate) { return rate == 16000 ? 128 : rate == 32000 ? 372 : 558; }

constexpr double kLength = 30;   // seconds of every case
constexpr double kStarts = 8;    // the person begins to talk
constexpr double kNoise = -65;   // dB below full scale, like everything that follows
constexpr double kClaude = -23;  // Claude's voice as it is played
constexpr double kVoice = -26;   // the person's voice in the microphone
constexpr double kHeard = -50;   // leftover echo above this counts as heard: 24 dB below the person's voice
Sound claude, person, noise;     // `person` begins at kStarts

std::atomic<int> failures{0};
const char *Check(bool ok) {
  if (!ok) failures++;
  return ok ? "passed" : "FAILED";
}

struct Result {
  Sound out;              // moved back to where it was said
  double found = -1;      // seconds
  rf_echo_stats stats{};  // at the end
};

Result Run(const Remover &remover, const Sound &played, const Sound &mic, uint32_t size = 256, int rate = kRate) {
  Result r;
  const int late = Late(rate);
  Sound out(mic.size() + late), quiet(late);
  rf_echo *e = remover.create(rate, 1000);
  for (size_t i = 0; i < mic.size(); i += size) {
    const uint32_t n = static_cast<uint32_t>(std::min<size_t>(size, mic.size() - i));
    remover.process(e, &played[i], &mic[i], &out[i], n);
    if (r.found < 0 && remover.stats(e).found) r.found = static_cast<double>(i) / rate;
  }
  r.stats = remover.stats(e);
  remover.process(e, quiet.data(), quiet.data(), &out[mic.size()], late);
  remover.destroy(e);
  r.out.assign(out.begin() + late, out.end());
  return r;
}

// One way from the speaker to the microphone.
struct Way {
  double late = .6;                  // seconds
  double level = -36;                // how loud the echo is in the microphone, in dB below full scale
  double fade = .3, reverb = 5;      // see Room in sound.h
  double codec = -18;                // see Codec in sound.h
  double drift = 0;                  // how much the two clocks differ, in millionths
  double jump = 0, jump_at = 20;     // the echo gets this many seconds later, all of a sudden
  double moved_at = 0;               // the phone is put somewhere else
  double carried = 0, put_down = 0;  // somebody walks around with the phone
};

Sound Echo(const Sound &played, const Way &way) {
  const Sound speaker = Speaker(Codec(played, way.codec));
  Sound y = Convolve(speaker, Room(way.fade, way.reverb, 7));
  if (way.moved_at > 0) {
    // The straight sound stays, three quarters of the echoes change.
    const Sound after = Convolve(speaker, Room(way.fade, way.reverb, 8));
    for (size_t i = static_cast<size_t>(way.moved_at * kRate); i < y.size(); i++) y[i] = after[i];
  }
  if (way.put_down > 0) {
    // The echoes are completely different every 0.4 seconds and fade over from one set to the next.
    constexpr double step = .4;
    const Sound still = y;
    for (int s = 0; way.carried + s * step < way.put_down; s++) {
      const double from = way.carried + s * step, before = std::max(0., from - 1);
      const Sound part = Part(speaker, before, from + 2 * step);
      const bool first = s == 0, last = from + step >= way.put_down;
      const Sound a = Convolve(part, Room(way.fade, way.reverb, first ? 7 : 100 + s));
      const Sound b = Convolve(part, Room(way.fade, way.reverb, last ? 7 : 101 + s));
      const size_t at = static_cast<size_t>(from * kRate), skip = at - static_cast<size_t>(before * kRate);
      const size_t n = static_cast<size_t>(step * kRate);
      for (size_t i = 0; i < n && at + i < y.size(); i++) {
        const float mix = static_cast<float>(i) / n;
        y[at + i] = a[skip + i] * (1 - mix) + b[skip + i] * mix;
      }
    }
  }
  y = Speak(y, way.level);
  return Read(y, [&way](double i) {
    const double t = i / kRate, away = t - way.late;
    // Half a metre closer and further away again, every 8 seconds.
    const double swing = away > way.carried && away < way.put_down ? .0015 * sin((away - way.carried) * kPi / 4) : 0;
    const double jump = t > way.jump_at ? way.jump : 0;
    return (t * (1 + way.drift * 1e-6) - way.late - swing - jump) * kRate;
  });
}

// The person's voice on its own, and everything else, in what comes out while both talk. Told apart by a
// second run with the voice upside down: whatever turns over is the voice.
struct Both {
  Sound out, voice, rest;
};
Both Talk(const Remover &remover, const Sound &played, const Sound &others) {
  Both b;
  b.out = Run(remover, played, person + others).out;
  const Sound over = Run(remover, played, person * -1 + others).out;
  b.voice = (b.out + over * -1) * .5f;
  b.rest = (b.out + over) * .5f;
  return b;
}

// Cases run four at a time, unless JOBS says otherwise. Their lines come out in order.
std::counting_semaphore<> seats(getenv("JOBS") ? std::max(1, atoi(getenv("JOBS"))) : 4);
using Lines = std::vector<std::future<std::string>>;
void Add(Lines &lines, std::function<std::string()> work) {
  lines.push_back(std::async(std::launch::async, [work] {
    seats.acquire();
    const std::string line = work();
    seats.release();
    return line;
  }));
}
void Print(const std::string &title, Lines &lines) {
  printf("\n%s\n", title.c_str());
  for (auto &line : lines) {
    printf("  %s\n", line.get().c_str());
    fflush(stdout);
  }
}

double Loudest(const Sound &x, double from, double to) { return Pieces(Part(x, from, to)).back(); }

// How long after `from` the last moment of echo was heard.
double Until(const Sound &x, double from) {
  double last = 0;
  for (double t = from; t + .05 <= kLength; t += .05) {
    if (Level(Part(x, t, t + .05)) > kHeard) last = t + .05 - from;
  }
  return last;
}

std::string Alone(const std::string &name, const Way &way) {
  const Sound echo = Echo(claude, way), mic = echo + noise;
  std::string line = std::format("{:<26}", name);
  for (const Remover &remover : {kStock, kOurs}) {
    const Result r = Run(remover, claude, mic);
    const double drop = Level(Part(echo, 5, kLength)) - Level(Part(r.out, 5, kLength));
    const double early = Loudest(r.out, 0, 5), later = Loudest(r.out, 5, kLength);
    line += std::format(" | {:4.1f} s {:4.0f} dB {:4.0f} dB {:4.0f} dB", r.found, early, drop, later);
    if (remover.create == kOurs.create) {
      line += std::format(" | {}, says {:.0f} ms and {:.0f} dB", Check(r.found >= 0 && r.found < 3 && later < kHeard),
                          r.stats.delay_ms, r.stats.removed_db);
    }
  }
  return line;
}

// `least`: how well the person has to be understood at the very least.
std::string Together(const std::string &name, const Way &way, double least) {
  const Sound others = Echo(claude, way) + noise;
  const Sound voice = Part(person, kStarts, kLength);
  std::string line = std::format("{:<26} | {:.2f}", name, Understood(voice, Part(person + others, kStarts, kLength)));
  for (const Remover &remover : {kStock, kOurs}) {
    const Both b = Talk(remover, claude, others);
    const double level = Level(Part(b.voice, kStarts, kLength)) - Level(voice);
    const double rest = Level(Part(b.rest, kStarts, kLength)) - Level(voice);
    const double understood = Understood(voice, Part(b.out, kStarts, kLength));
    line += std::format(" | {:.2f} {:5.1f} dB {:4.0f} dB", understood, level, rest);
    if (remover.create == kOurs.create) line += std::format(" | {}", Check(understood >= least && level > -3));
  }
  return line;
}

// Something changes at `from` and stays that way from `to` on.
std::string Change(const std::string &name, const Way &way, double from, double to, double longest) {
  const Sound mic = Echo(claude, way) + noise;
  std::string line = std::format("{:<26}", name);
  for (const Remover &remover : {kStock, kOurs}) {
    const Sound out = Run(remover, claude, mic).out;
    int heard = 0, all = 0;
    for (double t = from; t + .05 <= to; t += .05) heard += Level(Part(out, t, t + .05)) > kHeard, all++;
    const double until = Until(out, to);
    line += std::format(" | {:4.0f} dB", Loudest(out, from, kLength));
    line +=
        all ? std::format(" {:3.0f} % {:4.1f} s", 100. * heard / all, until) : std::format("       {:4.1f} s", until);
    if (remover.create == kOurs.create) line += std::format(" | {}", Check(until <= longest));
  }
  return line;
}

double Correlation(const Sound &a, const Sound &b) {
  double ab = 0, aa = 0, bb = 0;
  for (size_t i = 0; i < a.size(); i++) ab += 1. * a[i] * b[i], aa += 1. * a[i] * a[i], bb += 1. * b[i] * b[i];
  return ab / sqrt(aa * bb);
}

std::string Untouched(const std::string &name, const Sound &played, const Sound &mic, double from, int rate = kRate) {
  const Sound out = Part(Run(kOurs, played, mic, 256, rate).out, from, kLength), in = Part(mic, from, kLength);
  const double level = Level(out) - Level(in), same = Correlation(out, in);
  const double difference = Level(out + in * -1) - Level(in);
  return std::format("{:<44} | {:6.3f} dB | {:.6f} | {:5.0f} dB | {}", name, level, same, difference,
                     Check(fabs(level) < .1 && difference < -40));
}

// The same sound at a lower rate. Times in Part and Loudest then count as at 48 kHz.
Sound Slower(const Sound &x, int rate) {
  constexpr int reach = 200;
  const double cut = .92 * rate / kRate;
  Sound h;
  for (int i = -reach; i <= reach; i++) {
    const double sinc = i == 0 ? cut : sin(kPi * cut * i) / (kPi * i);
    h.push_back(static_cast<float>(sinc * (.5 + .5 * cos(kPi * i / (reach + 1)))));
  }
  Sound y = Read(Convolve(x, h), [=](double i) { return i * kRate / rate; });
  y.resize(x.size() * rate / kRate);
  return y;
}

std::string AtRate(int rate) {
  const Sound echo = Slower(Echo(claude, {}), rate), played = Slower(claude, rate), quiet = Slower(noise, rate);
  const Result r = Run(kOurs, played, echo + quiet, 160, rate);
  const double from = 5. * rate / kRate, to = kLength * rate / kRate;
  const double drop = Level(Part(echo, from, to)) - Level(Part(r.out, from, to)), loudest = Loudest(r.out, from, to);
  return std::format("{} Hz: found after {:.1f} s, says {:.0f} ms, {:.0f} dB quieter, loudest {:.0f} dB | {}", rate,
                     r.found, r.stats.delay_ms, drop, loudest, Check(r.found >= 0 && r.found < 3 && loudest < kHeard));
}

// What this thread has cost so far, no matter how busy the Mac is with other things.
double Seconds() {
  timespec t;
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t);
  return t.tv_sec + t.tv_nsec * 1e-9;
}

// The rest measures time or counts memory, so nothing else may run next to it.
void Promises() {
  printf("\nPromises\n");
  const Sound mic = person + Echo(claude, {.jump = .12, .jump_at = 15}) + noise;

  const Sound whole = Run(kOurs, claude, mic).out;
  bool same = true;
  for (uint32_t size : {1, 64, 480, 512, 1024}) same &= Run(kOurs, claude, mic, size).out == whole;
  printf("  calls of 1, 64, 480, 512 or 1024 frames give the same sound to the last bit | %s\n", Check(same));

  rf_echo *e = rf_echo_create(kRate, 1000);
  Sound out(mic.size());
  int calls = 0;
  double sum = 0, longest = 0;
  for (int round = 0; round < 2; round++) {
    for (size_t i = 0; i + 512 <= mic.size(); i += 512) {
      const int before = memory_calls;
      const double start = Seconds();
      rf_echo_process(e, &claude[i], &mic[i], &out[i], 512);
      const double took = Seconds() - start;
      calls += memory_calls - before;
      sum += took, longest = std::max(longest, took);
    }
  }
  printf("  %.0f s of sound take %.2f s, the longest call of 512 frames (%.1f ms) %.2f ms | %s\n", 2 * kLength, sum,
         512e3 / kRate, longest * 1e3, Check(sum < 2 * kLength / 10));
  printf("  memory taken or given back while running: %d times, the delay jumped twice | %s\n", calls,
         Check(calls == 0));

  // The microphone fades out into numbers far too small to hear, for 20 seconds.
  Sound tiny(20 * kRate, 1e-39f);
  const double start = Seconds();
  for (size_t i = 0; i + 512 <= tiny.size(); i += 512) rf_echo_process(e, &tiny[i], &tiny[i], &out[i], 512);
  const double slower = (Seconds() - start) / 20 / (sum / (2 * kLength));
  printf("  almost silent sound takes %.1f times as long as speech | %s\n", slower, Check(slower < 1.5));
  rf_echo_destroy(e);

  // Rubbish in both inputs for a tenth of a second.
  Sound bad_mic = Echo(claude, {}) + noise, bad_played = claude;
  const float rubbish[] = {std::numeric_limits<float>::quiet_NaN(), std::numeric_limits<float>::infinity(), -1e30f};
  for (size_t i = 0; i < kRate / 10; i++) bad_mic[15 * kRate + i] = bad_played[12 * kRate + i] = rubbish[i % 3];
  const Sound after = Run(kOurs, bad_played, bad_mic).out;
  const bool finite = std::all_of(after.begin(), after.end(), [](float v) { return fabsf(v) < 2; });
  const double loudest = Loudest(after, 20, kLength);
  printf("  rubbish in the input: only real numbers come out, loudest echo 5 s later %.0f dB | %s\n", loudest,
         Check(finite && loudest < kHeard));

  Sound over = mic;
  e = rf_echo_create(kRate, 1000);
  rf_echo_process(e, claude.data(), over.data(), over.data(), static_cast<uint32_t>(over.size()));
  same = std::equal(over.begin() + Late(kRate), over.end(), whole.begin());
  rf_echo_destroy(e);
  printf("  writing over the microphone's samples gives the same sound | %s\n", Check(same));

  same = !rf_echo_create(44100, 500) && !rf_echo_create(48000, 0) && !rf_echo_create(48000, 1001);
  printf("  other rates and delays are refused | %s\n", Check(same));
}

}  // namespace

int main() {
  std::string folder = std::filesystem::temp_directory_path() / "echo-check-XXXXXX";
  if (!mkdtemp(folder.data())) return 2;
  const std::string claude_says =
      "Sure, let me walk you through it. The first thing to check is whether the kitchen light is on the "
      "same circuit as the hallway, because that changes which breaker you need. If it is, switch off number "
      "seven and test the socket again before you touch any of the wires. After that, take a photo of how "
      "everything is connected, so you can put it back the same way. Most of these switches have three "
      "terminals, and the one marked common is the one that matters. Would you like me to stay with you "
      "while you do it? I can read out one step at a time and wait until you say next. There is also a "
      "shorter way, but it takes longer to explain.";
  const std::string person_says =
      "Okay, hold on a second, I have to move the ladder first. Can you tell me again which breaker it was, "
      "seven or eleven? I think somebody changed the labels last year, so I do not really trust them. Right, "
      "the hallway went dark, so that must be the one. Wait, stop, there is still a small green light on the "
      "box next to the door. Is that a problem, or is it just the thermostat? I am going to check it with "
      "the tester before I do anything else. Good, nothing there. The cover is off now and I can see two "
      "black wires and a red one.";
  claude = Speak(Say(folder, "Samantha", claude_says), kClaude);
  const Sound voice = Speak(Say(folder, "Daniel", person_says), kVoice);
  std::filesystem::remove_all(folder);
  const size_t length = static_cast<size_t>(kLength * kRate), starts = static_cast<size_t>(kStarts * kRate);
  claude.resize(length);
  person.assign(length, 0);
  for (size_t i = starts; i < length && i - starts < voice.size(); i++) person[i] = voice[i - starts];
  noise = Noise(length, kNoise, 5);

  printf("%.0f seconds each. Claude is played at %.0f dB, the voice of the person reaches the microphone at "
         "%.0f dB, noise at %.0f dB.\n",
         kLength, kClaude, kVoice, kNoise);

  Lines alone, together, changes, untouched, rates;
  for (double late : {.35, .6, .9}) {
    Add(alone, [=] { return Alone(std::format("{:.0f} ms late", late * 1000), {.late = late}); });
  }
  Add(alone, [] { return Alone("600 ms, 30 dB below voice", {.level = kVoice - 30}); });
  Add(alone, [] { return Alone("600 ms, as loud as voice", {.level = kVoice}); });
  Add(alone, [] { return Alone("600 ms, clocks +50 ppm", {.drift = 50}); });
  Add(alone, [] { return Alone("600 ms, clocks -50 ppm", {.drift = -50}); });
  Add(alone, [] { return Alone("600 ms, more reverb", {.fade = .4, .reverb = 7}); });

  for (int level : {-30, -20, -10, 0, 6}) {
    Add(together, [=] {
      return Together(std::format("echo {:+d} dB", level), {.level = kVoice + level}, level <= -10 ? .9 : .75);
    });
  }
  Add(together, [] { return Together("echo -10 dB, 350 ms late", {.late = .35}, .9); });
  Add(together, [] { return Together("echo -10 dB, 900 ms late", {.late = .9}, .9); });
  Add(together, [] { return Together("echo -10 dB, +50 ppm", {.drift = 50}, .9); });
  Add(together, [] { return Together("echo -10 dB, -50 ppm", {.drift = -50}, .9); });
  Add(together, [] { return Together("echo -10 dB, more reverb", {.fade = .4, .reverb = 7}, .9); });
  Add(together, [] { return Together("no echo gets through", {.level = -200}, .9); });

  Add(changes, [] { return Change("120 ms later at 15 s", {.jump = .12, .jump_at = 15}, 15, 15, 3); });
  Add(changes, [] { return Change("120 ms earlier at 15 s", {.jump = -.12, .jump_at = 15}, 15, 15, 3); });
  Add(changes, [] { return Change("phone moved at 15 s", {.moved_at = 15}, 15, 15, 3); });
  Add(changes, [] { return Change("phone carried, 12 to 20 s", {.carried = 12, .put_down = 20}, 12, 20, 3); });

  Add(untouched, [] {
    Sound first = claude;
    std::fill(first.begin() + static_cast<size_t>(kStarts * kRate), first.end(), 0.f);
    return Untouched("person alone, after Claude has talked", first, person + Echo(first, {}) + noise, kStarts + 1.5);
  });
  Add(untouched, [] { return Untouched("nothing played for 30 s", Sound(claude.size()), person + noise, 0); });

  for (int rate : {16000, 32000}) {
    Add(untouched, [=] {
      const Sound slow = Slower(person + noise, rate);
      return Untouched(std::format("the same at {} Hz", rate), Sound(slow.size()), slow, 0, rate);
    });
    Add(rates, [=] { return AtRate(rate); });
  }

  Print("Claude alone: found after, loudest moment in the first 5 s; then how much quieter, loudest moment.\n"
        "                             |        AEC3 as it comes         |              ours",
        alone);
  Print("Both at once: how well the person is understood (0 to 1), how much of the voice is lost, the rest.\n"
        "                             | mic  |   AEC3 as it comes     |          ours",
        together);
  Print("Changes while Claude talks: loudest moment, how long the echo is heard.\n"
        "                             |  AEC3 as it comes   |        ours",
        changes);
  Print("The person's voice alone: level, correlation, difference between before and after.", untouched);
  Print("Other rates, Claude alone.", rates);
  Promises();
  if (failures) {
    printf("\n%d checks FAILED.\n", failures.load());
    return 1;
  }
  printf("\nAll checks passed.\n");
  return 0;
}
