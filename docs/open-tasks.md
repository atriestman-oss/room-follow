# Open tasks

Work that is ready to be picked up. To take a task, open an
[issue](https://github.com/atriestman-oss/room-follow/issues/new?template=idea.yml) that names it, so that nobody does the
same work twice. [Development](development.md) shows how to build and test, [How it works](how-it-works.md) explains the parts
that are involved.

Good first tasks:

- [Button names in other languages](#button-names-in-other-languages)
- [The pairing key in the Mac's Keychain](#the-pairing-key-in-the-macs-keychain)
- [Room Follow in other languages](#room-follow-in-other-languages)
- [The right iPhone, when there are two](#the-right-iphone-when-there-are-two)

Larger tasks:

- [Starting a call while Claude's window is out of view](#starting-a-call-while-claudes-window-is-out-of-view)
- [A microphone of its own, without BlackHole](#a-microphone-of-its-own-without-blackhole)

## Button names in other languages

Room Follow finds Claude's buttons by their names: *Talk to Claude*, *End call*, *Send now* and *Dictate*. If Claude runs in
another language, it finds none of them, so starting a call, hanging up, sending on and choosing the microphone don't work.
Moving Claude's voice does.

- Set Claude to your language and look up the names of the four buttons. Xcode's Accessibility Inspector (Xcode, Open
  Developer Tool) shows them.
- Add the names in [`ClaudeButton.swift`](../Sources/RoomFollow/Claude/ClaudeButton.swift). `names` has the two for calls, and
  `microphone` has *Dictate*. *Send now* is matched by the pattern in `named`, and what that button says about itself is in
  `next` and `step`.
- [How it works](how-it-works.md#calls-and-their-buttons) explains what they are for, and
  [Development](development.md#testing-claudes-buttons) how to test them without the real Claude.

The names alone, sent as an issue, are a complete contribution.

## The pairing key in the Mac's Keychain

Whoever has the key from the QR code can connect to Room Follow in your home network. The iPhone keeps it in its Keychain. The
Mac still keeps it in the app's preferences, where any program running under your account could read it.

- Move it into the Mac's Keychain. [`Pairing.swift`](../Phone/App/Pairing.swift) shows how the iPhone does it, and the Mac's
  side is `key` in [`Remote.swift`](../Sources/RoomFollow/Phone/Remote.swift).
- Take over the key that is there, so that nobody has to scan a new code after the update.
- Consider builds without a certificate: macOS may ask for the Keychain again after each of them.

## Room Follow in other languages

Everything in the two apps is in English. The iPhone app is the easier one to start with: Xcode collects its texts into a
String Catalog by itself.

- Add a String Catalog to the iPhone app and translate it into a language you speak well, in words as plain as the English ones.
- Check all three pages in the simulator.
  [Development](development.md#working-on-the-iphone-app-without-a-macs-worth-of-speakers) shows how.
- Texts that come from the Mac, such as the notes about a call, stay in English for now.

## The right iPhone, when there are two

Several iPhones can be connected at once, but only one of them plays and listens: the first that came, until somebody chooses
*This iPhone* on another one. If that one loses the Wi-Fi for longer than a few seconds, the next one steps in, and it keeps
the job when the first is back. If only the first is connected to the other room's speaker, Claude can't get there any more.

- In [`Remote.swift`](../Sources/RoomFollow/Phone/Remote.swift), `count()` takes the first one. Prefer the one that is connected
  to the other room's speaker. Each iPhone tells the Mac its speaker, and `isSameSpeaker` compares two of them.
- The one that somebody has chosen by hand still wins, also after a gap in the Wi-Fi.
- Add a test to `LinkTests`. It has pretend iPhones for this.

## Starting a call while Claude's window is out of view

*Start a call* works while Claude's window is somewhere on the screen. On another desktop, in the Dock or closed, its button
often can't be reached, and Room Follow asks you to open a chat first.

Claude's window describes itself to other apps only after it has been in view. For calls that are already on, Room Follow keeps
it awake, see `keepAwake` and `nudge` in [`ClaudeButton.swift`](../Sources/RoomFollow/Claude/ClaudeButton.swift).

What would solve it is a way that doesn't bring the window to the front or switch desktops while you are doing something else.
An idea without code is welcome, too.

## A microphone of its own, without BlackHole

Claude hears you through a microphone called *Room Follow Mic for Claude*. Only a driver can really add one, so Room Follow
borrows BlackHole, which has to be installed first and may ask for a restart. It also shows up in the list of speakers, where
it isn't needed.

What would solve it is a small audio driver (an *Audio Server Plug-in*) that adds just this one microphone. Apple's
[sample](https://developer.apple.com/documentation/coreaudio/building-an-audio-server-plug-in-and-driver-extension) is a place
to start.

- BlackHole itself is under the GPL 3.0, so its code can't go in here.
- [`OwnMicrophone.swift`](../Sources/RoomFollow/Audio/OwnMicrophone.swift) looks after the microphone, and
  [`MicLine.swift`](../Sources/RoomFollow/Audio/MicLine.swift) plays into it. The rest of the app wouldn't notice the
  difference.
- It has to install and uninstall cleanly, and to work for people who build the app themselves without a paid Apple account. If
  that can't be done, an issue that says why is a useful result, too.
