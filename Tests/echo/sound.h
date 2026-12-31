#pragma once
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <numbers>
#include <random>
#include <string>
#include <vector>

// Everything the check needs to make up a room: speech, a speaker, echoes, noise, and ways to measure the
// result. Sound is mono, 48 kHz, -1..1.

using Sound = std::vector<float>;
using Complex = std::complex<double>;
constexpr int kRate = 48000;
constexpr double kPi = std::numbers::pi;
extern char **environ;

inline double Db(double power) { return 10 * log10(power + 1e-20); }
inline float Gain(double db) { return static_cast<float>(pow(10, db / 20)); }

inline Sound operator+(Sound a, const Sound &b) {
  for (size_t i = 0; i < a.size(); i++) a[i] += b[i];
  return a;
}
inline Sound operator*(Sound a, float gain) {
  for (float &v : a) v *= gain;
  return a;
}
inline Sound Part(const Sound &x, double from, double to) {
  const size_t a = static_cast<size_t>(from * kRate), b = std::min(x.size(), static_cast<size_t>(to * kRate));
  return Sound(x.begin() + a, x.begin() + b);
}

// Mean power, in dB below full scale.
inline double Level(const Sound &x) {
  double sum = 0;
  for (float v : x) sum += static_cast<double>(v) * v;
  return Db(sum / std::max<size_t>(1, x.size()));
}

// The levels of all pieces of 50 ms, quietest first.
inline std::vector<double> Pieces(const Sound &x) {
  std::vector<double> levels;
  for (size_t i = 0; i + kRate / 20 <= x.size(); i += kRate / 20) {
    levels.push_back(Level(Sound(x.begin() + i, x.begin() + i + kRate / 20)));
  }
  std::sort(levels.begin(), levels.end());
  return levels;
}

// Makes speech as loud as asked, counting only the moments somebody speaks.
inline Sound Speak(Sound x, double level) {
  const auto pieces = Pieces(x);
  const double loud = pieces[pieces.size() * 98 / 100];
  double sum = 0;
  int count = 0;
  for (double p : pieces) {
    if (p > loud - 35) sum += pow(10, p / 10), count++;
  }
  return x * Gain(level - Db(sum / count));
}

inline void Fft(std::vector<Complex> &a, bool back = false) {
  const size_t n = a.size();
  for (size_t i = 1, j = 0; i < n; i++) {
    size_t bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) std::swap(a[i], a[j]);
  }
  thread_local std::vector<std::vector<Complex>> tables(32);
  auto &turn = tables[__builtin_ctzll(n)];
  if (turn.empty()) {
    for (size_t k = 0; k < n / 2; k++) turn.push_back(std::polar(1.0, -2 * kPi * k / n));
  }
  for (size_t len = 2; len <= n; len <<= 1) {
    for (size_t i = 0; i < n; i += len) {
      for (size_t k = 0; k < len / 2; k++) {
        const Complex t = turn[k * (n / len)], w(t.real(), back ? -t.imag() : t.imag());
        const Complex u = a[i + k], v = a[i + k + len / 2];
        const Complex r(v.real() * w.real() - v.imag() * w.imag(), v.real() * w.imag() + v.imag() * w.real());
        a[i + k] = u + r;
        a[i + k + len / 2] = u - r;
      }
    }
  }
  if (back) {
    for (Complex &v : a) v /= static_cast<double>(n);
  }
}

inline Sound Convolve(const Sound &x, const Sound &h) {
  size_t n = 32768;
  while (n < 2 * h.size()) n *= 2;
  const size_t step = n - h.size() + 1;
  std::vector<Complex> filter(h.begin(), h.end());
  filter.resize(n);
  Fft(filter);
  Sound y(x.size());
  for (size_t at = 0; at < x.size(); at += step) {
    std::vector<Complex> a(n);
    for (size_t i = 0; i < step && at + i < x.size(); i++) a[i] = x[at + i];
    Fft(a);
    for (size_t i = 0; i < n; i++) a[i] *= filter[i];
    Fft(a, true);
    for (size_t i = 0; i < n && at + i < x.size(); i++) y[at + i] += static_cast<float>(a[i].real());
  }
  return y;
}

// The usual second-order filters from the Audio EQ Cookbook.
inline Sound Pass(const Sound &x, double hz, bool high) {
  const double w = 2 * kPi * hz / kRate, c = cos(w), a = sin(w) / std::numbers::sqrt2, z = 1 + a;
  const double edge = (high ? 1 + c : 1 - c) / z, b0 = edge / 2, b1 = high ? -edge : edge;
  const double a1 = -2 * c / z, a2 = (1 - a) / z;
  double x1 = 0, x2 = 0, y1 = 0, y2 = 0;
  Sound y;
  for (double v : x) {
    const double out = b0 * (v + x2) + b1 * x1 - a1 * y1 - a2 * y2;
    x2 = x1, x1 = v, y2 = y1, y1 = out;
    y.push_back(static_cast<float>(out));
  }
  return y;
}

// A lossy audio codec, as on Bluetooth: noise in every band, `level` dB louder than the sound in that band.
inline Sound Codec(const Sound &x, double level) {
  constexpr int n = 2048;
  std::mt19937 random(9);
  std::normal_distribution<double> normal;
  Sound y = x;
  for (size_t at = 0; at + n <= x.size(); at += n / 2) {
    std::vector<Complex> a(n), noise(n);
    for (int i = 0; i < n; i++) a[i] = x[at + i] * sin(kPi * (i + .5) / n);
    Fft(a);
    for (int low = 1; low < n / 2;) {
      const int high = std::min(n / 2, std::max(low + 4, low * 118 / 100));
      double power = 0;
      for (int k = low; k < high; k++) power += std::norm(a[k]);
      const double size = sqrt(power / (high - low) / 2) * Gain(level);
      for (int k = low; k < high; k++) {
        noise[k] = Complex(normal(random), normal(random)) * size;
        noise[n - k] = std::conj(noise[k]);
      }
      low = high;
    }
    Fft(noise, true);
    for (int i = 0; i < n; i++) y[at + i] += static_cast<float>(noise[i].real() * sin(kPi * (i + .5) / n));
  }
  return y;
}

// A small speaker: no deep bass, little above 12 kHz, and a bit squashed when it gets loud.
inline Sound Speaker(const Sound &x) {
  Sound y = Pass(Pass(x, 120, true), 12000, false);
  float top = 0;
  for (float v : y) top = std::max(top, fabsf(v));
  for (float &v : y) v = tanhf(v / top * .8f) * top / .8f;
  return y;
}

// The straight way from the speaker to the phone, then echoes from all over the room that fade by 60 dB
// within `seconds`. All echoes together are `loud` dB louder than the straight sound.
inline Sound Room(double seconds, double loud, int seed) {
  std::mt19937 random(seed);
  std::normal_distribution<double> normal;
  Sound h(static_cast<size_t>(seconds * 1.1 * kRate));
  double power = 0;
  for (size_t i = kRate / 400; i < h.size(); i++) {
    h[i] = static_cast<float>(normal(random) * exp(-6.91 * i / (seconds * kRate)));
    power += static_cast<double>(h[i]) * h[i];
  }
  h = h * static_cast<float>(sqrt(pow(10, loud / 10) / power));
  h[0] = 1;
  return h;
}

// Noise like that of a quiet room and a small microphone.
inline Sound Noise(size_t n, double level, int seed) {
  std::mt19937 random(seed);
  std::normal_distribution<float> normal;
  Sound x(n);
  float y = 0;
  for (float &v : x) v = y = .7f * y + normal(random);
  return x * Gain(level - Level(x));
}

// Reads x at a moving place. `where` gives the place in samples for each sample that comes out.
template <class Where> Sound Read(const Sound &x, Where where) {
  constexpr int reach = 16, steps = 512;
  static const std::vector<float> table = [] {
    std::vector<float> t;
    for (int s = 0; s <= steps; s++) {
      for (int j = 1 - reach; j <= reach; j++) {
        const double u = j - static_cast<double>(s) / steps, sinc = u == 0 ? 1 : sin(kPi * u) / (kPi * u);
        t.push_back(static_cast<float>(sinc * (.5 + .5 * cos(kPi * u / (reach + .5)))));
      }
    }
    return t;
  }();
  Sound y(x.size());
  for (size_t i = 0; i < y.size(); i++) {
    const double at = where(static_cast<double>(i));
    const long whole = static_cast<long>(floor(at));
    if (whole < reach || whole + reach >= static_cast<long>(x.size())) continue;
    const float *w = &table[std::lround((at - whole) * steps) * 2 * reach];
    for (int j = 0; j < 2 * reach; j++) y[i] += w[j] * x[whole + 1 - reach + j];
  }
  return y;
}

// How well speech can be understood, 0 to 1: STOI, by Taal, Hendriks, Heusdens and Jensen, 2011. 0.75 is like
// speech in noise that is just as loud; from 0.9 on, people understand everything.
inline double Understood(const Sound &clean, const Sound &heard) {
  constexpr int n = 256, hop = 128, bands = 15, span = 30;
  auto at_10k = [](const Sound &x) {
    const Sound low = Pass(Pass(x, 4700, false), 4700, false);
    Sound y;
    for (double t = 0; t + 1 < low.size(); t += kRate / 10000.) {
      const size_t i = static_cast<size_t>(t);
      y.push_back(low[i] + (low[i + 1] - low[i]) * static_cast<float>(t - i));
    }
    return y;
  };
  const Sound x = at_10k(clean), y = at_10k(heard);
  std::array<double, n> window;
  for (int i = 0; i < n; i++) window[i] = .5 - .5 * cos(2 * kPi * (i + 1) / (n + 1));

  // Only moments with speech count: what is 40 dB below the loudest moment is cut out.
  std::vector<double> energy;
  for (size_t at = 0; at + n <= x.size(); at += hop) {
    double sum = 0;
    for (int i = 0; i < n; i++) sum += pow(x[at + i] * window[i], 2);
    energy.push_back(sum);
  }
  const double least = *std::max_element(energy.begin(), energy.end()) * 1e-4;
  std::vector<double> a(x.size() + n), b(x.size() + n);
  size_t kept = 0;
  for (size_t f = 0; f < energy.size(); f++) {
    if (energy[f] <= least) continue;
    for (int i = 0; i < n; i++) {
      a[kept * hop + i] += x[f * hop + i] * window[i];
      b[kept * hop + i] += y[f * hop + i] * window[i];
    }
    kept++;
  }

  std::vector<std::array<double, bands>> p, q;
  for (size_t f = 0; f + 1 < kept; f++) {
    std::vector<Complex> z(512);
    for (int i = 0; i < n; i++) z[i] = Complex(a[f * hop + i] * window[i], b[f * hop + i] * window[i]);
    Fft(z);
    p.emplace_back(), q.emplace_back();
    for (int band = 0; band < bands; band++) {
      const double middle = 150 * pow(2, band / 3.), low = middle * pow(2, -1 / 6.), high = middle * pow(2, 1 / 6.);
      double sum_p = 0, sum_q = 0;
      for (long k = std::lround(low * .0512); k < std::lround(high * .0512); k++) {
        sum_p += std::norm((z[k] + std::conj(z[512 - k])) * .5);
        sum_q += std::norm((z[k] - std::conj(z[512 - k])) * .5);
      }
      p.back()[band] = sqrt(sum_p), q.back()[band] = sqrt(sum_q);
    }
  }

  double total = 0;
  long count = 0;
  for (size_t f = span; f <= p.size(); f++) {
    for (int band = 0; band < bands; band++) {
      double pp = 0, qq = 0;
      for (size_t i = f - span; i < f; i++) pp += pow(p[i][band], 2), qq += pow(q[i][band], 2);
      const double same = sqrt(pp / (qq + 1e-30));
      std::array<double, span> u, v;
      double mean_u = 0, mean_v = 0;
      for (int i = 0; i < span; i++) {
        u[i] = p[f - span + i][band];
        v[i] = std::min(same * q[f - span + i][band], u[i] * (1 + pow(10, .75)));
        mean_u += u[i] / span, mean_v += v[i] / span;
      }
      double uv = 0, uu = 0, vv = 0;
      for (int i = 0; i < span; i++) {
        uv += (u[i] - mean_u) * (v[i] - mean_v);
        uu += pow(u[i] - mean_u, 2), vv += pow(v[i] - mean_v, 2);
      }
      total += uv / (sqrt(uu * vv) + 1e-30);
      count++;
    }
  }
  return count ? total / count : 0;
}

// Speech from the Mac's own voices. Only writes a file, plays nothing.
inline Sound Say(const std::string &folder, const std::string &voice, const std::string &text) {
  const std::string file = folder + "/" + voice + ".wav";
  const char *say[] = {
      "say",        "-v",   voice.c_str(), "-o", file.c_str(), "--file-format=WAVE", "--data-format=LEI16@48000",
      text.c_str(), nullptr};
  // Now and then, `say` writes its file but never ends. If nothing happens for 20 seconds, start again.
  bool done = false, stuck = true;
  for (int tries = 0; tries < 5 && stuck; tries++) {
    pid_t id;
    if (posix_spawn(&id, "/usr/bin/say", nullptr, nullptr, const_cast<char **>(say), environ) != 0) break;
    stuck = false;
    int status = 0, quiet = 0;
    for (off_t size = 0; waitpid(id, &status, WNOHANG) == 0; usleep(100000)) {
      struct stat now = {};
      stat(file.c_str(), &now);
      quiet = now.st_size == size ? quiet + 1 : 0;
      size = now.st_size;
      if (quiet == 200) stuck = true, kill(id, SIGKILL);
    }
    done = !stuck && status == 0;
  }
  Sound x;
  FILE *f = done ? fopen(file.c_str(), "rb") : nullptr;
  if (!f) {
    fprintf(stderr, "The voice %s could not be made.\n", voice.c_str());
    exit(2);
  }
  char id[4];
  uint32_t size;
  fseek(f, 12, SEEK_SET);
  while (fread(id, 1, 4, f) == 4 && fread(&size, 4, 1, f) == 1) {
    if (memcmp(id, "data", 4) == 0) {
      std::vector<int16_t> data(size / 2);
      data.resize(fread(data.data(), 2, data.size(), f));
      for (int16_t v : data) x.push_back(v / 32768.f);
      break;
    }
    fseek(f, size + (size & 1), SEEK_CUR);
  }
  fclose(f);
  remove(file.c_str());
  return x;
}
