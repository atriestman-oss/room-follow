// Stand-in for WebRTC's header. The echo canceller only asks its environment for field trials.
#pragma once
#include "api/field_trials_view.h"

namespace webrtc {

class Environment {
 public:
  const FieldTrialsView &field_trials() const { return trials_; }

 private:
  FieldTrialsView trials_;
};

}  // namespace webrtc
