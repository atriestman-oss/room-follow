# Development

- [Setting up](#setting-up)
- [Tests](#tests)
- [Working on the iPhone app without a Mac's worth of speakers](#working-on-the-iphone-app-without-a-macs-worth-of-speakers)
- [Pictures of the window](#pictures-of-the-window)
- [Testing Claude's buttons](#testing-claudes-buttons)
- [Finding out what went wrong](#finding-out-what-went-wrong)
- [Style](#style)
- [Settings of your own](#settings-of-your-own)
- [A new version](#a-new-version)

## Setting up

You need macOS 26 and Xcode 26. There is nothing else to install.

```sh
swift build        # builds everything
./build.sh         # makes the app, in the folder build
```

`swift run RoomFollow --help` lists what the app can do on the command line.

A copy of the app that you built yourself has its own ID, so it asks for its own permissions. Sign in to Xcode with an Apple ID
(a free one is enough), or macOS asks again after every build.

Only one Room Follow runs at a time, because two would take the microphone away from each other. So quit the one you have
installed before you open the one you are working on. Otherwise you only see the window of the first.

## Tests

```sh
swift test --parallel
```

This takes a few minutes, touches no microphone and makes no sound. Voices come from macOS's own speech. The tests for
recognizing voices need the voice model, which `./build.sh` gets. Without it they are skipped.

| Tests | What they make sure of |
| --- | --- |
| `EngineTests` | The buffer neither runs dry nor over when two clocks differ, and rooms change without clicks |
| `EchoTests` | Claude's voice is taken out in a simulated living room, and yours is left alone |
| `GateTests` | The noise gate lets voices through from their first syllable, and Claude can still remove its own echo |
| `VoiceTests` | It tells people apart, and tells Claude which friend has talked, but never the wrong one |
| `MicPickerTests` | It finds a working microphone, whatever the others do, and a muted one stays muted until you click |
| `ListeningTests` | A microphone is open while somebody listens, and closed when nobody does |
| `ChoosingTests` | What you pick in macOS stays, and what macOS has switched by itself is told from it |
| `RoomsTests` | Which speaker belongs to which room, and in which room somebody is |
| `CallTests`, `WaitingMessagesTests` | When to press Claude's buttons, and when not to |
| `LinkTests` | The connection to the iPhone, to two of them, and to one that is back after a gap in the Wi-Fi |
| `SettingsTests` | Nothing but its switch turns it on, and drawing pictures of the window leaves your settings alone |
| `RealSoundTests` | One microphone after the other, and who listens, in macOS's real sound system. Skipped unless you ask for it, see below |

`Tests/Simulations` has the simulated clocks, rooms and Wi-Fi they use, in C, so that minutes take a moment.

All of that is simulated. If you change how microphones open and close, also run the tests that use real devices. They only play
into BlackHole and only listen to that, so you hear nothing, but nothing else should be using BlackHole at that moment:

```sh
RF_REAL=1 swift test --filter RealSoundTests
```

If you change something in `Sources/CEcho`, run `Tests/echo/run.sh` as well. It listens to many more rooms, voices and
delays than the tests do, and says for each how much of the echo is left. [Its own page](../Tests/echo/README.md) says more.

## Working on the iPhone app without a Mac's worth of speakers

`--demo` pretends to be a Mac with two rooms and a conversation. It prints the link that a QR code would hold.

```sh
swift run RoomFollow --demo
```

Open `Phone/RoomFollowPhone.xcodeproj`, run the app in the simulator, and give it that link:

```sh
xcrun simctl openurl booted "roomfollow://pair?h=localhost&p=8795&k=sample"
```

Add `new`, `idle`, `bare`, `two`, `away`, `carry`, `picked` or `off` after `--demo` for other situations. `Demo.swift` says what
they are.

The simulator can also start connected and on a certain screen, for pictures:

```sh
SIMCTL_CHILD_ROOM_FOLLOW_LINK="roomfollow://pair?h=localhost&p=8795&k=sample" \
SIMCTL_CHILD_ROOM_FOLLOW_SCREEN=transcript \
xcrun simctl launch booted io.github.atriestman-oss.room-follow.simulator
```

What the simulator can't show is sound in the background, Bluetooth speakers and echo. That takes an iPhone:
`./build.sh iphone`.

## Pictures of the window

Draws the Mac's window with made-up content into a file, without opening it. Handy for a pull request.

```sh
swift run RoomFollow --snapshot window.png call
```

Instead of `call`, it also knows `new`, `two`, `away`, `picked`, `off` and `rooms`.

## Testing Claude's buttons

```sh
Tests/buttons/run.sh
```

This presses real buttons in two stand-ins for Claude: invisible windows with a long chat, the same buttons and the same kind
of log. The real Claude is left alone. macOS asks once whether your terminal may control the Mac, and the Mac has to stay
unlocked for the 1 to 2 minutes it takes. Run it when you change something in `Sources/RoomFollow/Claude`. GitHub's own test
machines can't.

## Finding out what went wrong

`~/Library/Logs/Room Follow.log` gets a line whenever something happens, and one every 5 seconds while it is on:

```
2026-01-01T20:15:07Z in=Living room mic=iPhone open=true gate=-46 echo=412ms/-31dB dropouts=0 overruns=0 fill=4611 ppm=23 mic-gaps=0 restarts=1
```

| Part | Meaning |
| --- | --- |
| `open` | sound is getting through to Claude |
| `echo` | how late Claude's voice comes back, and how much of it is taken out |
| `dropouts`, `overruns` | the buffer for the other room ran dry or over. Both should stay where they are |
| `fill` | frames in that buffer, should stay near 4096 to 4700 |
| `ppm` | how far the other speaker's clock is off, in millionths |
| `mic-gaps` | the microphone skipped something |

If the sound is choppy but `dropouts` doesn't grow, the problem is behind Room Follow, most likely Bluetooth.

## Style

- Plain words, in the app and in the code. A name should say what a thing is to the person who uses it.
- Comments say why, not what.
- The formatters that come with Xcode decide about spaces. CI checks it.

```sh
swift format --in-place --recursive Package.swift Sources/RoomFollow Tests Phone Resources
xcrun clang-format -i Sources/CEngine/*.c Sources/CEngine/include/*.h Tests/Simulations/*.c Tests/Simulations/include/*.h \
  Sources/CEcho/*.cc Sources/CEcho/*.h Sources/CEcho/include/*.h Tests/echo/*.cc Tests/echo/*.h
```

`Sources/CEcho/webrtc` stays the way it comes from WebRTC.

- Code that runs on an audio thread (`rf_main`, `rf_other`, `rf_mic_process`) never locks, waits or allocates memory.
- An older iPhone app has to work with a newer Mac app, and the other way around. Add to the state, but don't rename what is
  there.

## Settings of your own

`Local.xcconfig`, next to `Config.xcconfig`, is for your developer team, certificate or app ID. Git ignores it.

## A new version

1. Move what is under *Not released yet* in [CHANGELOG.md](../CHANGELOG.md) to a new version, and set `MARKETING_VERSION` in
   `Config.xcconfig` to the same number.
2. Try it for real: a call, both rooms, the iPhone locked.
3. Merge, then tag it: `git tag v1.1.0 && git push --tags`. GitHub makes the release, with the notes from the changelog and
   the names of everybody who helped.
