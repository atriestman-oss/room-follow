// Stand-in for WebRTC's header. Logging would allocate memory on the audio thread, so nothing is logged.
#pragma once

namespace webrtc {

enum LoggingSeverity { LS_VERBOSE, LS_INFO, LS_WARNING, LS_ERROR, LS_NONE };

struct NoLog {
  template <class T> const NoLog &operator<<(const T &) const { return *this; }
};

}  // namespace webrtc

#define RTC_LOG(severity) \
  while (false) ::webrtc::NoLog()
#define RTC_LOG_V(severity) \
  while (false && (severity)) ::webrtc::NoLog()
