// Stand-in for WebRTC's header. Apple silicon uses the NEON code. Intel Macs use the plain C++ code: the AVX2
// files need compiler flags of their own, which Swift Package Manager cannot set for single files.
#pragma once

#if defined(__aarch64__)
#define WEBRTC_HAS_NEON
#define WEBRTC_ARCH_ARM_FAMILY
#endif
#define WEBRTC_ARCH_64_BITS
#define WEBRTC_ARCH_LITTLE_ENDIAN
