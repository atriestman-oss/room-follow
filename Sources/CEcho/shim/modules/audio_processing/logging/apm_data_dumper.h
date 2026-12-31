// Stand-in for WebRTC's header. The original can write internal signals to files; this one never does.
#pragma once
#include <cstddef>
#include <cstdint>
#include <span>

namespace webrtc {

class ApmDataDumper {
 public:
  explicit ApmDataDumper(int) {}
  static constexpr bool IsAvailable() { return false; }
  template <class... T> void DumpRaw(const T &...) const {}
  template <class... T> void DumpWav(const T &...) const {}
};

}  // namespace webrtc
