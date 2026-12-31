// Stand-in for WebRTC's header. Field trials switch experiments on and off from a server; here all are off.
#pragma once

namespace webrtc {

class FieldTrialsView {
 public:
  bool IsEnabled(const char *) const { return false; }
};

}  // namespace webrtc
