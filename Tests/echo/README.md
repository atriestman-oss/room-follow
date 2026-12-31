# Does the echo removal work?

```sh
Tests/echo/run.sh             # about a minute
Tests/echo/run.sh sanitize    # a few minutes: also stops at any mistake with memory or numbers
JOBS=2 Tests/echo/run.sh      # with two jobs at a time instead of four
```

It plays nothing and opens no microphone. macOS's own voices, Samantha as Claude and Daniel as the person,
are written to files and deleted right away. Everything is built in a temporary folder.

Each case runs twice: once with AEC3 as it comes from WebRTC, and once with our settings and `leftover.h`.

## The rooms

What the speaker plays goes through a lossy codec like Bluetooth's, a small speaker (no deep bass, little above
12 kHz, a bit squashed when it is loud), a room whose echoes take 0.3 to 0.4 seconds to fade by 60 dB, and a
delay. Noise like that of a quiet room and a small microphone comes on top, at -65 dBFS.

## The numbers

- **Loudest moment**: the loudest 50 ms of what is left of the echo, in dBFS. Above -50, which is 24 dB below
  the person's voice, it counts as heard.
- **Understood**: STOI, a standard measure for how well speech can be understood, from 0 to 1. 0.75 is like
  speech in noise that is just as loud. From 0.9 on, people understand everything.
- **How much of the voice is lost**: told apart from the echo by a second run with the voice upside down.
  Whatever turns over is the voice.

What has to be reached:

| | |
| --- | --- |
| Claude alone | Found within 3 seconds, and nothing heard after the first 5 |
| Both at once | Understood 0.9 if the echo is 10 dB quieter than the voice, else 0.75. The voice loses less than 3 dB |
| Delay jumps, phone moves | Nothing heard any more 3 seconds later |
| Person alone | The same volume to within 0.1 dB, and a difference below -40 dB |
| Work | At least 10 times faster than real time. No memory taken or given back while running |

## Results

All checks pass on Apple silicon, and in the version for Intel under Rosetta. Where there is an arrow, it leads
from AEC3 as it comes to ours.

**Claude alone**

| | Found after | Quieter by | Loudest moment in the first 5 s | And after them |
| --- | --- | --- | --- | --- |
| 350 ms late | 1.0 s | 31 dB | -35 → -35 dBFS | -64 → -64 dBFS |
| 600 ms late | 0.8 s | 31 dB | -52 → -57 dBFS | -64 → -65 dBFS |
| 900 ms late | 1.6 s | 31 dB | -57 → -41 dBFS | -64 → -64 dBFS |
| 30 dB quieter than the voice | 1.3 s | 11 dB | -57 → -57 dBFS | -65 → -65 dBFS |
| As loud as the voice | 1.3 s | 40 dB | -40 → -57 dBFS | -61 → -62 dBFS |
| Clocks +50 ppm apart | 0.8 s | 30 → 31 dB | -50 → -57 dBFS | -61 → -65 dBFS |
| Clocks -50 ppm apart | 1.3 s | 30 → 31 dB | -51 → -57 dBFS | -60 → -66 dBFS |
| More reverb | 1.3 s | 31 dB | -48 → -57 dBFS | -62 → -64 dBFS |

What is left in the end is the noise of the room.

**Both at once**

| The echo is | In the microphone | Understood | Voice lost |
| --- | --- | --- | --- |
| 30 dB quieter than the voice | 1.00 | 0.95 → 0.99 | 0.4 → 0.0 dB |
| 20 dB quieter | 0.98 | 0.92 → 0.99 | 0.6 → 0.0 dB |
| 10 dB quieter | 0.91 | 0.81 → 0.99 | 1.4 → 0.0 dB |
| As loud | 0.75 | 0.55 → 0.95 | 5.9 → 0.1 dB |
| 6 dB louder | 0.61 | 0.48 → 0.87 | 9.9 → 0.4 dB |
| 10 dB quieter, 350 ms late | 0.92 | 0.79 → 0.99 | 1.8 → 0.1 dB |
| 10 dB quieter, 900 ms late | 0.91 | 0.81 → 0.99 | 1.3 → 0.0 dB |
| 10 dB quieter, clocks 50 ppm apart | 0.91 | 0.83 → 0.93 | 1.3 → 0.3 dB |
| 10 dB quieter, more reverb | 0.91 | 0.79 → 0.99 | 1.5 → 0.0 dB |

**Changes while Claude talks**: how long the echo is heard

| | AEC3 as it comes | Ours |
| --- | --- | --- |
| It comes 120 ms later | 1.3 s | 0.6 s |
| It comes 120 ms earlier | 2.0 s | 1.7 s |
| The phone is put elsewhere | 0 s | 0 s |
| The phone is carried around for 8 s | 1.5 s | 0 s |

**Everything else**

- Somebody who talks alone comes out as they went in. The difference is 138 dB quieter than their voice.
- 60 seconds of sound take 1.8 seconds of work on Apple silicon. The longest call of 512 frames took 0.6 ms, and
  it has 10.7 ms.
- Calls of 1, 64, 480, 512 and 1024 frames give the same sound to the last bit.
- Samples that are not numbers do no lasting harm.

**With `sanitize`**

Everything is rounded a little differently then, and one check fails: 4.4 to 4.8 seconds after the phone is put
elsewhere, three pieces of 50 ms come through, the loudest at -45 dBFS. With three other background noises there
were none. No mistake with memory or numbers was found.

**Rooms made up at random**

40 rooms that no setting was chosen by: an echo 150 to 950 ms late and anything from 26 dB quieter to 14 dB louder
than the voice, reverb of 0.15 to 0.45 seconds, clocks up to 60 ppm apart, noise from -70 to -50 dBFS, and eleven
voices. The program that makes them up is not in this folder.

| | Understood while both talk | Echo heard while only Claude talks, share of the time |
| --- | --- | --- |
| All rooms | 0.72 → 0.82 | 0.79 → 1.09 % |
| Echo at least 10 dB quieter than the voice | 0.86 → 0.94 | 0.27 → 0.12 % |
| Up to 10 dB quieter | 0.72 → 0.83 | 0.85 → 0.75 % |
| Louder than the voice | 0.51 → 0.64 | 1.45 → 2.99 % |

## What still goes wrong

- In the first 1 to 2 seconds of a call, and after the echo jumps to a new time, short pieces of it get through.
- Now and then, a loud and low vowel is too much for the filter, and a fraction of a second of it gets through.
- The louder the echo is compared with the voice, the worse the person is understood. Where it is louder than the
  voice, turning the speaker down or the phone away from it helps more than any software.
