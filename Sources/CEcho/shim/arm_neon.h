// WebRTC's NEON code includes this header on Intel Macs too, where it does not exist and nothing needs it.
#pragma once
#if defined(__aarch64__)
#include_next <arm_neon.h>
#endif
