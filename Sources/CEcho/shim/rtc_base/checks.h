// Stand-in for WebRTC's header, without abseil.
//
// RTC_CHECK always runs. RTC_DCHECK runs only when RF_ECHO_CHECKS is defined, as Tests/echo does for one of
// its runs; otherwise the condition is compiled but never evaluated.
#pragma once
#include <cstdio>
#include <cstdlib>
#include <string>

#include "rtc_base/numerics/safe_compare.h"

namespace webrtc {

[[noreturn]] inline void CheckFailed(const char *file, int line, const char *what) {
  fprintf(stderr, "%s:%d: check failed: %s\n", file, line, what);
  abort();
}

}  // namespace webrtc

#define RTC_CHECK(ok) ((ok) ? static_cast<void>(0) : ::webrtc::CheckFailed(__FILE__, __LINE__, #ok))
#define RTC_CHECK_EQ(a, b) RTC_CHECK(::webrtc::SafeEq((a), (b)))
#define RTC_CHECK_LT(a, b) RTC_CHECK(::webrtc::SafeLt((a), (b)))

#ifdef RF_ECHO_CHECKS
#define RTC_DCHECK_IS_ON 1
#define RTC_DCHECK(ok) RTC_CHECK(ok)
#else
#define RTC_DCHECK_IS_ON 0
#define RTC_DCHECK(ok) (true ? static_cast<void>(0) : static_cast<void>(ok))
#endif

#define RTC_DCHECK_EQ(a, b) RTC_DCHECK(::webrtc::SafeEq((a), (b)))
#define RTC_DCHECK_NE(a, b) RTC_DCHECK(::webrtc::SafeNe((a), (b)))
#define RTC_DCHECK_LT(a, b) RTC_DCHECK(::webrtc::SafeLt((a), (b)))
#define RTC_DCHECK_LE(a, b) RTC_DCHECK(::webrtc::SafeLe((a), (b)))
#define RTC_DCHECK_GT(a, b) RTC_DCHECK(::webrtc::SafeGt((a), (b)))
#define RTC_DCHECK_GE(a, b) RTC_DCHECK(::webrtc::SafeGe((a), (b)))
#define RTC_DCHECK_NOTREACHED() RTC_DCHECK(false)
