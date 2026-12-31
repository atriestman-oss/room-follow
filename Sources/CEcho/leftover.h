#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <span>

#include "api/audio/neural_residual_echo_estimator.h"
#include "modules/audio_processing/aec3/aec3_fft.h"
#include "modules/audio_processing/aec3/block.h"

// AEC3's filter predicts the echo and takes it away, but never all of it. This class says how loud the rest
// is. AEC3 then turns down whatever is not clearly louder than that.
//
// AEC3 has a guess of its own, but that one is always high, to be on the safe side. It takes much of the
// voice of somebody who talks over the speaker for echo. This class looks more closely, at two kinds of rest:
//
// 1. The filter is not right yet, or not right any more because the phone was moved. Then what is left still
//    follows the predicted echo. That can be measured at any time, no matter who talks. See Follow.
//
// 2. A speaker distorts, Bluetooth adds noise, and a room rings on longer than the filter. That is always
//    about the same share of the echo, as long as only the speaker talks. When somebody else does as well,
//    the share jumps up and down with their voice. Only its lowest values, from the gaps in that voice, still
//    tell something about the echo. See Judge.
//
// It goes in where WebRTC has a place for a neural network that does the same job.
class Leftover final : public webrtc::NeuralResidualEchoEstimator {
public:
  using Samples = std::array<float, 64>;   // one block, 4 ms
  using Spectrum = std::array<float, 65>;  // power from 0 to 8 kHz, in steps of 125 Hz

  Leftover() { Reset(); }

  // The echo comes at a new time, so AEC3 starts its filter from zero.
  void Restart() {
    for (Band &b : bands_) {
      b.shares.fill(-1);
      b.lowest_db = b.share_db = kHighestDb;
    }
    alone_ = 1;
    age_ = 0;
  }

  void Reset() override {
    bands_.fill(Band());
    Restart();
  }

  void Estimate(const webrtc::Block &played, std::span<const Samples> mic, std::span<const Samples> left,
                std::span<const Spectrum> echo_power, std::span<const Spectrum>, std::span<const Spectrum> left_power,
                bool, std::span<Spectrum> rest, std::span<Spectrum> rest_unbounded) override {
    // The room rings on for a moment.
    for (size_t k = 0; k < echo_.size(); k++) echo_[k] = std::max(echo_power[0][k], .9f * echo_[k]);
    Follow(mic[0], left[0]);
    Compare(left_power[0]);
    if (block_ % 4 == 0) Judge();
    block_++;

    // Nobody can be cut off while only the speaker talks, so be generous then.
    const float margin = Power(9 * alone_);
    for (int i = 0; i < kBands; i++) {
      const float share = margin * std::max({Power(bands_[i].share_db), moved_, .02f});
      for (int k = kEdges[i]; k < kEdges[i + 1]; k++) rest[0][k] = (share + bins_[k].wrong) * echo_[k];
    }
    rest[0][0] = rest[0][1];

    // AEC3 goes by this one to find out whether somebody else talks.
    rest_unbounded[0] = rest[0];

    float loud = 0;
    for (float v : played.View(0, 0)) loud += v * v;
    if (loud > 64 * 100.f * 100.f) age_++;
  }

  bool IsInitialized() override { return true; }
  webrtc::EchoCanceller3Config::Suppressor
  AdjustConfig(const webrtc::EchoCanceller3Config::Suppressor &c) const override {
    return c;
  }

private:
  static constexpr int kBands = 11, kPast = 150;
  static constexpr int kEdges[kBands + 1] = {1, 3, 5, 7, 9, 12, 16, 21, 27, 35, 45, 65};
  static constexpr int kNoiseBlocks = 3000;  // 12 seconds
  static constexpr float kFaint = 64;        // far below the noise of any microphone
  static constexpr float kHighestDb = 9;

  // 125 Hz.
  struct Bin {
    float left = 0, echo = 0, re = 0, im = 0;  // how loud both are, and how much they have in common
    float follows = 0;                         // this part of what is left follows the predicted echo, 0 to 1
    float wrong = 0;                           // the same, as a share of the predicted echo
  };

  struct Band {
    float left = 0, echo = 0;  // over the last 40 ms or so
    // The smallest `left` of these 12 seconds, and of the 12 before.
    float quietest = 1e9f, quietest_before = 1e9f;
    std::array<float, kPast> shares;  // left / echo. -1: no echo to speak of
    float lowest_db = 0;              // the smallest shares of the last seconds
    float share_db = 0;               // the answer
  };

  static float Db(float power) { return 10 * log10f(power + 1e-9f); }
  static float Power(float db) { return powf(10, db / 10); }

  // The value that p percent of the first n are below.
  template <class Values> static float Percent(Values &values, int n, int p) {
    const auto place = values.begin() + n * p / 100;
    std::nth_element(values.begin(), place, values.begin() + n);
    return *place;
  }

  // Compares what is left with the predicted echo wave by wave, over the last 40 ms or so.
  void Follow(const Samples &mic, const Samples &left) {
    Samples echo;
    for (size_t i = 0; i < echo.size(); i++) echo[i] = mic[i] - left[i];
    webrtc::FftData a, b;
    fft_.PaddedFft(left, left_before_, webrtc::Aec3Fft::Window::kSqrtHanning, &a);
    fft_.PaddedFft(echo, echo_before_, webrtc::Aec3Fft::Window::kSqrtHanning, &b);
    left_before_ = left;
    echo_before_ = echo;

    // In so short a time, even two sounds that have nothing in common seem to follow each other a bit.
    constexpr float kNew = .1f, kChance = .16f;
    float sum = 0, weights = 0;
    for (size_t k = 0; k < bins_.size(); k++) {
      Bin &x = bins_[k];
      x.left += kNew * (a.re[k] * a.re[k] + a.im[k] * a.im[k] - x.left);
      x.echo += kNew * (b.re[k] * b.re[k] + b.im[k] * b.im[k] - x.echo);
      x.re += kNew * (a.re[k] * b.re[k] + a.im[k] * b.im[k] - x.re);
      x.im += kNew * (a.im[k] * b.re[k] - a.re[k] * b.im[k] - x.im);
      const float both = (x.re * x.re + x.im * x.im) / (x.left * x.echo + 1e-3f);
      x.follows = std::clamp((both - kChance) / (1 - kChance), 0.f, 1.f);
      x.wrong = std::min(8.f, x.follows * x.left / (x.echo + 1e-3f));
      if (k == 0 || x.echo < 1e4f) continue;
      const float weight = 1 / (x.left / x.echo + .02f);
      sum -= weight * x.re / x.echo;
      weights += weight;
    }
    // Right after the phone was moved, the filter takes away an echo that is not there. That echo is then in
    // what is left, upside down, and at all pitches at once.
    moved_ = weights > 0 ? 2 * std::max(0.f, sum / weights - .2f) : 0;
  }

  // Compares the rest of what is left with the predicted echo, by loudness.
  void Compare(const Spectrum &left_power) {
    for (int i = 0; i < kBands; i++) {
      Band &b = bands_[i];
      float left = 0, echo = 0;
      for (int k = kEdges[i]; k < kEdges[i + 1]; k++) {
        left += left_power[k] * (1 - .7f * bins_[k].follows);
        echo += echo_[k];
      }
      b.left += .1f * (left - b.left);
      b.echo += .1f * (echo - b.echo);
      if (block_ % kNoiseBlocks == 0) {
        b.quietest_before = b.quietest;
        b.quietest = b.left;
      }
      b.quietest = std::min(b.quietest, b.left);
      const float noise = std::max(kFaint, std::min(b.quietest, b.quietest_before));
      const bool echo_is_due = b.echo > 6 * noise;
      b.shares[block_ % kPast] = echo_is_due ? std::max(b.left - 1.5f * noise, .1f * noise) / b.echo : -1;
    }
  }

  // Goes through the shares of the last 0.6 seconds.
  void Judge() {
    int all = 0;
    std::array<bool, kBands> known;
    for (int i = 0; i < kBands; i++) {
      Band &b = bands_[i];
      int n = 0;
      for (float share : b.shares) {
        if (share >= 0) one_[n++] = share;
      }
      known[i] = n >= kPast / 5;
      if (!known[i]) {
        // While the speaker is quiet, the two clocks drift apart and people move around. The old value counts
        // less with every second.
        b.lowest_db = std::min(b.lowest_db + .032f, kHighestDb);
        continue;
      }
      // A voice can only add to the share, so every new low is right. In case the echo itself got louder, it
      // rises again by 1 dB a second.
      b.lowest_db = std::min(b.lowest_db + .016f, Db(Percent(one_, n, 20)));
      const float lowest = Power(b.lowest_db);
      for (int j = 0; j < n; j++) all_[all++] = one_[j] / lowest;
    }
    if (all < kBands * kPast / 4) return;

    // Mostly 6 to 9 dB apart when only the speaker talks, and 10 to 30 dB when somebody else does as well. In
    // its first ten seconds the filter still learns, and makes for up to 3 dB more.
    const float high = Db(Percent(all_, all, 88)), apart = high - Db(Percent(all_, all, 12));
    const float limit = 12 + 3 * std::max(0.f, 1 - age_ / 2500.f);
    alone_ = std::clamp((limit - apart) / 2.5f, 0.f, 1.f);
    // A filter that has only just begun makes the shares jump by itself.
    if (age_ < 150) alone_ = 1;
    const float above = alone_ * high + (1 - alone_) * std::min(high, 2.f);
    for (int i = 0; i < kBands; i++) {
      if (known[i]) bands_[i].share_db = std::min(bands_[i].lowest_db + above, kHighestDb);
    }
  }

  webrtc::Aec3Fft fft_;
  std::array<Bin, 65> bins_;
  std::array<Band, kBands> bands_;
  std::array<float, kPast> one_;
  std::array<float, kBands * kPast> all_;
  Spectrum echo_ = {};
  Samples left_before_ = {}, echo_before_ = {};
  unsigned block_ = 0;
  float moved_ = 0;  // 0: the phone is where it was. Else a share of the predicted echo
  float alone_;      // 1: only the speaker talks. 0: somebody else does as well
  int age_;          // how much sound the speaker has played since the filter began, in blocks
};
