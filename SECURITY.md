# Security

Please [report a security problem in private](https://github.com/atriestman-oss/room-follow/security/advisories/new). This is a
hobby project, so please allow a few days for an answer. Only the newest version gets fixes.

## What Room Follow can do on your Mac

- Capture the sound of Claude, or of everything if you turn that on
- Listen to your microphone while another app listens to it, or while its window is open, and decide what Claude hears
- Press buttons in other apps, if you allow it in the Accessibility settings. It only uses that in Claude, for calls, *Send now*
  and choosing the microphone.
- Accept connections on port 8793 from your home network

## What to know

- Whoever has the key from the QR code can hear what the iPhone app can hear, and control the same things. The connection is
  encrypted with that key (TLS 1.2 with a pre-shared key). **More**, **Disconnect all iPhones** makes a new one.
- The iPhone keeps the key in its Keychain. The Mac keeps it in Room Follow's preferences, where other programs of the same user
  can read it. Moving it to the Keychain is on the list.
- Room Follow doesn't run in macOS's sandbox, because capturing sound from another app and pressing its buttons isn't possible
  from there.
- `build.sh` downloads one thing, the voice model, from one fixed version on Hugging Face, and checks it against
  `Resources/voice-model.sha256`.
