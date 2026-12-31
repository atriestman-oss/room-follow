# CEcho

Takes the sound a speaker plays out of what a microphone hears. The work is done by AEC3, the echo canceller
from WebRTC that Chrome uses, and with it every app that is built on Chrome. `include/echo.h` is all an app needs
to know.

| | |
| --- | --- |
| `include/echo.h` | The interface, plain C |
| `echo.cc` | Cuts sound into the blocks of 4 ms that AEC3 works on, and holds its settings |
| `leftover.h` | Our own estimate of the echo that AEC3's filter leaves behind |
| `webrtc/` | 125 files from WebRTC, at the same paths as there. **None of them is changed** |
| `shim/` | Small stand-ins for headers those files include but do not really need |

`Tests/echo` checks it in simulated rooms.

## Package.swift

```swift
.target(
  name: "CEcho",
  exclude: ["README.md", "webrtc/LICENSE", "webrtc/PATENTS", "webrtc/common_audio/third_party/ooura/LICENSE"],
  cxxSettings: [.headerSearchPath("shim"), .headerSearchPath("webrtc"), .unsafeFlags(["-O3"])]),
```

The code is C++20, so the package itself needs `cxxLanguageStandard: .cxx20` as its last argument.

## Where it comes from

https://webrtc.googlesource.com/src.git, commit `19576e37870bfe5a0a910a32f98ff411f722f43a`. This is the one
that Chromium 156.0.8078.129 uses, and so does Electron 45.7.0.

Taken from there: AEC3 itself (`modules/audio_processing/aec3`), its settings and interfaces (`api/audio`), the
Fourier transform (`common_audio/third_party/ooura`), a filter (`modules/audio_processing/utility`), and six small
headers from `rtc_base`. Left out: tests, the files for Intel's AVX2, and everything that needs abseil or protocol
buffers.

To update, take the same files from a newer commit and run `Tests/echo/run.sh`.

### Stand-ins

| In `shim/` | What it does instead, and why |
| --- | --- |
| `absl/base/nullability.h` | Two words that only document something. Saves abseil |
| `absl/strings/string_view.h` | The standard `string_view`. Saves abseil |
| `api/environment/environment.h`, `api/field_trials_view.h` | Google's experiments, switched on from a server: all off |
| `modules/audio_processing/logging/apm_data_dumper.h` | Writing internal signals to files: does nothing |
| `rtc_base/checks.h` | `RTC_CHECK` works as in WebRTC, `RTC_DCHECK` only with `RF_ECHO_CHECKS`. Saves abseil |
| `rtc_base/logging.h` | Logging: does nothing. It would allocate memory on the audio thread |
| `rtc_base/system/arch.h` | NEON on Apple silicon, plain C++ on Intel |
| `system_wrappers/include/metrics.h` | Usage statistics: none |
| `arm_neon.h` | Nothing on Intel, where WebRTC includes this header although it does not exist there |

## What is different from AEC3 as it comes

AEC3 is made for calls, where it matters most that no echo is ever heard. If somebody talks while the speaker
plays, it cuts into their voice. Here it is the other way around: you must always be able to interrupt.

**Settings**, all in `echo.cc`:

- It searches for echoes up to 1 second late, instead of half a second.
- Its filter covers 160 ms of a room's echoes, instead of 52.
- It notices somebody who talks at the same time after 16 ms instead of 48, stays with them for 0.4 seconds
  instead of 0.2, and gives their high sounds back at once.

**The estimate in `leftover.h`** replaces AEC3's own guess of how much echo its filter leaves behind. It goes in
where WebRTC has a place for a neural network that does the same job. Google's own network needs a model file,
which is not part of the source, so it is not in here.

**The high sounds** above 8 kHz do not go through WebRTC's own band filters. Those change speech noticeably, even
when there is no echo at all. `echo.cc` splits the sound so that it comes together again exactly.

### What that changes

How well somebody is understood who talks while the speaker plays, from 0 to 1, in the rooms of `Tests/echo`:

| The echo is | In the microphone | AEC3 as it comes | Here |
| --- | --- | --- | --- |
| 20 dB quieter than the voice | 0.98 | 0.92 | 0.99 |
| 10 dB quieter | 0.91 | 0.81 | 0.99 |
| As loud | 0.75 | 0.55 | 0.95 |
| 6 dB louder | 0.61 | 0.48 | 0.87 |

In 40 rooms made up at random it was 0.82 on average instead of 0.72. That has a price in the rooms where the echo
is louder than the voice: while only the speaker plays, short pieces of it could be heard 3 % of the time there,
instead of 1.5 %. In all other rooms it was less than with AEC3 as it comes.

## Good to know

- What comes out is always equally late: 11.6 ms at 48 and 32 kHz, 8 ms at 16 kHz. Nothing is ever dropped,
  repeated or stretched.
- `played` and `mic` have to keep in step. If one of the two skips something, that looks like an echo that comes at
  a new time, and AEC3 has to begin again.
- Volume changes, noise gates and limiters belong after the echo removal, not before it. AEC3 has to learn every
  change anew.
- Finding the echo takes 1 to 2 seconds of sound from the speaker. Until then, and for a second or two after the
  echo comes at a new time, short pieces of it can get through, and somebody who talks at the same time is hard to
  understand.
- No memory is taken or given back while it runs, and nothing waits. AEC3 would free a table after 4 seconds, so
  `rf_echo_create` lets the first 4 seconds pass before it returns. That is what takes it 50 ms.
- Two of WebRTC's own checks would stop the program if they failed (`reverb_frequency_response.cc`,
  `stationarity_estimator.cc`). No sound can make them fail: one compares two lengths that never change, the other
  a noise level that has a lower limit. `echo.cc` leaves out samples that are not numbers or far too loud.

## Licences

| Part | Licence | What it asks for |
| --- | --- | --- |
| WebRTC | `webrtc/LICENSE`, BSD with three clauses | Keep the notice in the source, and show it in the app or its documentation. Don't use Google's name to advertise |
| | `webrtc/PATENTS` | Nothing, but whoever goes to court over patents in this code loses the right to use Google's |
| Fourier transform by Takuya Ooura | `webrtc/common_audio/third_party/ooura/LICENSE` | Nothing, for free and paid use alike. If you change it, say where it comes from |
