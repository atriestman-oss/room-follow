// Stand-in for WebRTC's header. The original collects usage statistics; this one collects nothing.
#pragma once

#define RTC_HISTOGRAM_NOTHING(sample) (true ? static_cast<void>(0) : static_cast<void>(sample))
#define RTC_HISTOGRAM_BOOLEAN(name, sample) RTC_HISTOGRAM_NOTHING(sample)
#define RTC_HISTOGRAM_COUNTS_1000(name, sample) RTC_HISTOGRAM_NOTHING(sample)
#define RTC_HISTOGRAM_COUNTS_LINEAR(name, sample, min, max, buckets) RTC_HISTOGRAM_NOTHING(sample)
#define RTC_HISTOGRAM_ENUMERATION(name, sample, boundary) RTC_HISTOGRAM_NOTHING(sample)
