#include <stdbool.h>
#include <stdint.h>
// The header is plain C, for Swift.
extern "C" {
#include "include/echo.h"
}

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <numbers>
#include <optional>
#include <utility>

#include "api/audio/echo_canceller3_config.h"
#include "modules/audio_processing/aec3/block.h"
#include "modules/audio_processing/aec3/block_processor.h"
#include "modules/audio_processing/aec3/echo_remover.h"
#include "modules/audio_processing/aec3/render_delay_buffer.h"
#include "modules/audio_processing/aec3/render_delay_controller.h"

#include "leftover.h"

// AEC3 takes blocks of 64 samples at 16 kHz, 4 ms each. This file cuts sound of any length into such blocks,
// keeps what lies above 8 kHz aside, and puts it all back together.

namespace {

using webrtc::Block;
using webrtc::EchoCanceller3Config;

constexpr int kBlock = 64;
constexpr int kMaxRatio = 3;     // 48 kHz is 3 times 16 kHz
constexpr int kReach = 29;       // half the length of the band filter, in samples at 16 kHz
constexpr float kFull = 32768;   // AEC3 counts loudness like 16-bit sound
constexpr float kPilot = 16384;  // see Cancel

// The check program builds this file a second time without our settings and our estimate, to compare.
#ifdef RF_ECHO_STOCK
constexpr bool kTuned = false;
#else
constexpr bool kTuned = true;
#endif

EchoCanceller3Config Settings(int max_delay_ms) {
  EchoCanceller3Config c;
  // Each search filter covers 128 ms of delay and starts 96 ms after the one before it. 2 ms are in reserve.
  c.delay.num_filters = 1 + std::max(0, max_delay_ms + 32 - 128 + 95) / 96;
  if (kTuned) {
    // A room rings for longer than the 52 ms AEC3 is made for.
    c.filter.refined.length_blocks = c.filter.coarse.length_blocks = 40;
    // Somebody who talks at the same time has to come through whole: notice them sooner, stay with them
    // through the gaps between words, and let go of their high sounds at once.
    c.suppressor.dominant_nearend_detection.trigger_threshold = 4;
    c.suppressor.dominant_nearend_detection.hold_duration = 100;
    auto &talking = c.suppressor.nearend_tuning;
    talking.mask_hf.enr_transparent = .5f;
    talking.mask_hf.enr_suppress = 1;
    talking.max_inc_factor = 16;
  }
  EchoCanceller3Config::Validate(&c);
  return c;
}

// AEC3's own search for the delay. Passes on what it finds.
class DelayWatch final : public webrtc::RenderDelayController {
public:
  DelayWatch(const EchoCanceller3Config &c, int rate, std::atomic<int> *blocks, Leftover *leftover)
      : search_(webrtc::RenderDelayController::Create(c, rate, 1)), blocks_(blocks), leftover_(leftover) {}
  void Reset(bool forget) override {
    if (forget) blocks_->store(-1);
    search_->Reset(forget);
  }
  void LogRenderCall() override { search_->LogRenderCall(); }
  std::optional<webrtc::DelayEstimate> GetDelay(const webrtc::DownsampledRenderBuffer &played, size_t delay,
                                                const Block &mic) override {
    auto found = search_->GetDelay(played, delay, mic);
    const int blocks = found ? static_cast<int>(found->delay) : -1;
    if (found && blocks != blocks_->load()) {
      blocks_->store(blocks);
      leftover_->Restart();
    }
    return found;
  }
  bool HasClockdrift() const override { return search_->HasClockdrift(); }

private:
  const std::unique_ptr<webrtc::RenderDelayController> search_;
  std::atomic<int> *const blocks_;
  Leftover *const leftover_;
};

// In eight lanes, so that the compiler can use the processor's vector unit.
float Dot(const float *a, const float *b, int n) {
  float lane[8] = {}, sum = 0;
  int i = 0;
  for (; i + 8 <= n; i += 8) {
    for (int k = 0; k < 8; k++) lane[k] += a[i + k] * b[i + k];
  }
  for (; i < n; i++) sum += a[i] * b[i];
  for (float v : lane) sum += v;
  return sum;
}

float Energy(const Block &b) {
  auto x = b.View(0, 0);
  return Dot(x.data(), x.data(), kBlock);
}

// Turns sound into its part below 7.5 kHz, at 16 kHz, and back. What gets lost on the way is everything
// above, so adding the difference back in gives exactly the original. WebRTC's own way of splitting 48 kHz
// does not: speech comes out of it with an error only 15 dB below the speech itself, even when there is no
// echo to remove.
class Bands {
public:
  explicit Bands(int ratio) : ratio_(ratio), late_(2 * kReach * ratio) {
    const double cut = 7500 / 8000. / ratio;
    double sum = 0;
    for (int i = 0; i <= late_; i++) {
      const double x = i - late_ / 2, edge = x / (late_ / 2 + 1);
      const double sinc = x == 0 ? cut : sin(std::numbers::pi * cut * x) / (std::numbers::pi * x);
      sum += down_[i] = static_cast<float>(sinc * Bessel(5.65 * sqrt(1 - edge * edge)));
    }
    for (int i = 0; i <= late_; i++) down_[i] = static_cast<float>(down_[i] / sum);
    // The same filter in `ratio` parts, back to front: one for each place between two samples at 16 kHz.
    for (int part = 0; part < ratio; part++) {
      for (int i = 0; i <= 2 * kReach; i++) {
        const int k = part + ratio * i;
        up_[part][2 * kReach - i] = k <= late_ ? down_[k] * ratio : 0;
      }
    }
  }

  // There and back takes this many samples.
  int late() const { return late_; }

  // x: a block, right after the late() samples before it.
  void Down(const float *x, float *low) const {
    for (int i = 0; i < kBlock; i++) low[i] = Dot(down_, x + i * ratio_ + ratio_ - 1, late_ + 1);
  }

  // low: a block, right after the 2 * kReach + 1 samples before it.
  void Up(const float *low, float *x) const {
    for (int i = 1; i <= kBlock * ratio_; i++) x[i - 1] = Dot(up_[i % ratio_], low + i / ratio_, 2 * kReach + 1);
  }

private:
  static double Bessel(double x) {
    double sum = 1, term = 1;
    for (int k = 1; k < 40; k++) sum += term *= (x / 2 / k) * (x / 2 / k);
    return sum;
  }

  const int ratio_, late_;
  float down_[2 * kReach * kMaxRatio + 1];
  float up_[kMaxRatio][2 * kReach + 1];
};

// While this exists, numbers far too small to hear count as zero. Some processors need a hundred times longer
// for such numbers.
class NoTinyNumbers {
public:
  NoTinyNumbers() : before_(Get()) { Set(before_ | kFlush); }
  ~NoTinyNumbers() { Set(before_); }
  NoTinyNumbers(const NoTinyNumbers &) = delete;
  NoTinyNumbers &operator=(const NoTinyNumbers &) = delete;

private:
#if defined(__aarch64__)
  static constexpr uint64_t kFlush = 1 << 24;
  static uint64_t Get() {
    uint64_t v;
    asm volatile("mrs %0, fpcr" : "=r"(v));
    return v;
  }
  static void Set(uint64_t v) { asm volatile("msr fpcr, %0" : : "r"(v)); }
#else
  static constexpr uint64_t kFlush = 0x8040;
  static uint64_t Get() { return __builtin_ia32_stmxcsr(); }
  static void Set(uint64_t v) { __builtin_ia32_ldmxcsr(static_cast<unsigned>(v)); }
#endif
  const uint64_t before_;
};

// Compares the microphone before and after, only while an echo is due.
class Meter {
public:
  void Add(float played, float before, float after, int delay) {
    played_[at_ = (at_ + 1) % played_.size()] = played;
    float due = 0;
    for (int i = 0; i < 16; i++) due = std::max(due, played_[(at_ + played_.size() - delay - i) % played_.size()]);
    if (due < kBlock * 100.f * 100.f) return;
    before_ += (before - before_) / 500;
    after_ += (after - after_) / 500;
  }
  float Removed() const { return 10 * log10f((before_ + 1) / (after_ + 1)); }

private:
  std::array<float, 512> played_ = {};
  size_t at_ = 0;
  float before_ = 0, after_ = 0;
};

void Shift(float *x, int old, int size) { memmove(x, x + size, old * sizeof(float)); }

// Anything that is not a sensible sample would stay in AEC3's memory for good.
float Sane(float x) { return fabsf(x) < 16 ? x : 0; }

}  // namespace

struct rf_echo {
  rf_echo(int rate, int max_delay_ms);
  void Cancel(bool clipped);
  void Run();

  const int ratio, size;  // `size` samples are one block
  const Bands bands;
  Leftover leftover;
  std::unique_ptr<webrtc::BlockProcessor> aec;  // uses `leftover`
  Block far, near;
  Meter meter;
  std::atomic<int> delay{-1};
  std::atomic<float> removed{0};

  int at = 0;      // how much of the next block is there
  float gain = 1;  // for the sound above 8 kHz
  // The block being filled, after the samples the filters still need from before it.
  float played[(2 * kReach + kBlock) * kMaxRatio] = {}, mic[(2 * kReach + kBlock) * kMaxRatio] = {};
  float mic_low[2 * kReach + 1 + kBlock] = {}, out_low[2 * kReach + 1 + kBlock] = {};
  float high[kBlock * kMaxRatio] = {};  // the sound above 8 kHz of the block before
  float done[kBlock * kMaxRatio] = {};  // what goes out next
};

// AEC3 knows 16 kHz and, in three bands, 48 kHz. 32 kHz passes for 48: AEC3 never sees the upper bands.
rf_echo::rf_echo(int rate, int max_delay_ms)
    : ratio(rate / 16000), size(kBlock * ratio), bands(ratio), far(ratio > 1 ? 3 : 1, 1), near(ratio > 1 ? 3 : 1, 1) {
  const EchoCanceller3Config c = Settings(max_delay_ms);
  const int aec_rate = ratio > 1 ? 48000 : 16000;
  aec = webrtc::BlockProcessor::Create(
      c, aec_rate, 1, 1, std::unique_ptr<webrtc::RenderDelayBuffer>(webrtc::RenderDelayBuffer::Create(c, aec_rate, 1)),
      std::make_unique<DelayWatch>(c, aec_rate, &delay, &leftover),
      webrtc::EchoRemover::Create(webrtc::Environment(), c, aec_rate, 1, 1, kTuned ? &leftover : nullptr));
  // After 1000 blocks AEC3 frees a table it needs no longer. The audio thread is no place for that, so those
  // blocks go through right here: soft noise, just what AEC3 assumes in the beginning anyway.
  uint32_t random = 1;
  for (int n = 0; n < 1002; n++) {
    for (float &v : near.View(0, 0)) {
      random = random * 1664525 + 1013904223;
      v = n < 1000 ? 432 * (random * 0x1p-32f - .5f) : 0;
    }
    Cancel(false);
  }
}

// far, near: one block. Leaves what remains in near, one block late.
void rf_echo::Cancel(bool clipped) {
  const float before = Energy(near), loud = Energy(far);
  // AEC3 decides how loud the upper bands may be. A steady signal in the top band comes back at just that
  // volume.
  if (ratio > 1) std::ranges::fill(near.View(2, 0), kPilot);
  aec->BufferRender(far);
  aec->ProcessCapture(false, clipped, nullptr, &near);
  if (const int blocks = delay.load(); blocks >= 0) {
    meter.Add(loud, before, Energy(near), blocks);
    removed.store(meter.Removed());
  }
}

void rf_echo::Run() {
  constexpr int old = 2 * kReach + 1;
  const int late = ratio > 1 ? bands.late() : 0;
  bool clipped = false;
  for (int i = 0; i < size; i++) clipped |= fabsf(mic[late + i]) >= 32700 / kFull;
  auto x = far.View(0, 0), y = near.View(0, 0);

  if (ratio == 1) {
    for (int i = 0; i < kBlock; i++) x[i] = played[i] * kFull, y[i] = mic[i] * kFull;
    Cancel(clipped);
    for (int i = 0; i < kBlock; i++) done[i] = y[i] / kFull;
    return;
  }

  float low[kBlock * kMaxRatio];
  bands.Down(played, x.data());
  bands.Down(mic, mic_low + old);
  for (int i = 0; i < kBlock; i++) x[i] *= kFull, y[i] = mic_low[old + i] * kFull;
  Cancel(clipped);
  for (int i = 0; i < kBlock; i++) out_low[old + i] = y[i] / kFull;

  bands.Up(out_low, low);
  const float to = near.View(2, 0)[0] / kPilot, step = (to - gain) / size;
  for (int i = 0; i < size; i++) done[i] = low[i] + high[i] * (gain += step);
  gain = to;

  bands.Up(mic_low, low);
  for (int i = 0; i < size; i++) high[i] = mic[i] - low[i];
  Shift(played, late, size);
  Shift(mic, late, size);
  Shift(mic_low, old, kBlock);
  Shift(out_low, old, kBlock);
}

rf_echo *rf_echo_create(int rate, int max_delay_ms) {
  if (rate != 16000 && rate != 32000 && rate != 48000) return nullptr;
  if (max_delay_ms < 1 || max_delay_ms > 1000) return nullptr;
  try {
    NoTinyNumbers here;
    return new rf_echo(rate, max_delay_ms);
  } catch (...) {
    return nullptr;
  }
}

void rf_echo_destroy(rf_echo *e) { delete e; }

void rf_echo_process(rf_echo *e, const float *played, const float *mic, float *out, uint32_t frames) {
  NoTinyNumbers here;
  const int late = e->ratio > 1 ? e->bands.late() : 0;
  for (uint32_t i = 0; i < frames; i++) {
    e->played[late + e->at] = Sane(played[i]);
    e->mic[late + e->at] = Sane(mic[i]);
    out[i] = e->done[e->at];
    if (++e->at == e->size) {
      e->Run();
      e->at = 0;
    }
  }
}

rf_echo_stats rf_echo_get_stats(rf_echo *e) {
  const int blocks = e->delay.load();
  if (blocks < 0) return {0, 0, false};
  return {blocks * 4.f, e->removed.load(), true};
}
