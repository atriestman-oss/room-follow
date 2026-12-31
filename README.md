<img src="docs/images/icon.png" width="96" align="right" alt="">

# Room Follow

Talk with Claude while you walk around at home. Room Follow moves Claude's voice to the speakers in the room you are in, and
lets Claude hear you there.

<p>
  <img src="docs/images/talk.png" width="30%" alt="The iPhone app during a call: Claude talks in the living room">
  <img src="docs/images/transcript.png" width="30%" alt="The live transcript, with the name of whoever is talking">
  <img src="docs/images/mac.png" width="33%" alt="The same controls in a window on the Mac">
</p>

Start a voice call in Claude's Mac app and tap the living room. The call goes on there: Claude comes out of the living room's
speakers and hears you through your iPhone. Tap the bedroom, and it is back at your desk.

Room Follow is a personal project. It isn't made, endorsed or supported by Anthropic.

## What it does

- **One tap moves the call.** Every speaker your Mac can reach has a button: wired, Bluetooth, headphones, and the iPhone
  itself. Both speakers stay in step, so nothing is cut off or said twice.
- **The microphone follows you.** The Mac's own at your desk, the iPhone's in the other room. Only Claude gets it: FaceTime
  and all your other apps keep the microphone you chose for them.
- **Claude doesn't hear itself.** From another room its voice comes back too late for Claude's own echo removal. Room Follow
  takes it out first, with the echo removal that Chrome uses.
- **A noise gate that recognizes speech.** Household noise, such as a dishwasher, doesn't interrupt Claude. A voice does.
- **It can tell voices apart.** Teach it a friend's voice, and the transcript has their name, and Claude is told who has
  talked if you like. Or let Claude answer only you, or only when somebody says "Claude".
- **Pause** stops Claude in the middle of a word and carries on with the same one.
- **A live transcript** on your iPhone, with names. It is made on your Mac and kept nowhere.
- **Calls from your iPhone.** Start one, hang up, and let what you say go in even while Claude is busy. This part needs an
  extra OK from you, see [below](#pressing-claudes-buttons).

## What you need

- A Mac with macOS 26, and Xcode 26 to build the app
- Claude's app for the Mac, with voice
- [BlackHole 2ch](https://existential.audio/blackhole/), a free virtual cable that carries your voice to Claude
- For the iPhone app: an iPhone with iOS 26 and an Apple ID. A free one works, but Apple then lets the app run for only 7
  days until you install it again.

## Install

```sh
brew install blackhole-2ch
git clone https://github.com/atriestman-oss/room-follow.git
cd room-follow
./build.sh install
```

BlackHole may ask you to restart the Mac. The build takes a minute or two, and gets a 29 MB voice model from Hugging Face the
first time. After that, Room Follow is in your Applications folder.

For the iPhone, sign in with your Apple ID in Xcode (Settings, Apple Accounts), connect the iPhone with a cable, and switch
on Developer Mode on it (Settings, Privacy & Security). Then:

```sh
./build.sh iphone
```

## First steps

1. Open Room Follow on your Mac, click **Rooms…** and pick a speaker for each room.
2. Turn it on. Room Follow is off every time you open it. The first time, macOS asks whether it may use the microphone and
   capture sound.
3. In Claude, right-click the microphone button next to the message box and choose **Room Follow Mic for Claude**. Claude
   remembers that. Once Room Follow may [press Claude's buttons](#pressing-claudes-buttons), one click on **Do it for me**
   does the same.
4. Click **Connect iPhone** and scan the code with the iPhone's camera.
5. Start a call in Claude, and tap a room.

## Behavior and limits

- **It runs only when you turn it on.** It never opens by itself, not after a restart either. While it is off, it opens no
  microphone, moves no sound and presses no button by itself. Turn it off or quit it in the middle of a call, and Claude goes
  on with your Mac's own speaker and microphone.
- **Your own choice comes first.** Choose another microphone or speaker in macOS, and Room Follow never changes it back.
  Claude goes along, even in the middle of a call. One click in the window or the iPhone app, and it follows the room again.
- **Only Claude needs its microphone.** While Room Follow is on, other apps see *Room Follow Mic for Claude* in their lists,
  too. A music program like Logic Pro may ask whether to use it. Say no, and it stays with your audio interface.
- **It only listens while Claude does**, or while you look at its window or the iPhone app. The rest of the time no
  microphone is open.
- **Mute stays in effect.** Mute your microphone, and Claude hears nothing. Room Follow doesn't switch to another one until
  you pick it.
- **Open the iPhone app once when a call starts.** iOS doesn't let an app switch on its microphone in the background. After
  that you can lock the iPhone and put it down.
- **If the sound is choppy in the other room,** Bluetooth probably doesn't reach that far. Connect the iPhone to that speaker
  instead of the Mac. The sound takes the Wi-Fi to your iPhone, and the iPhone passes it on.
- **A locked Mac** still plays and listens, but macOS lets no app press buttons on it. **Stay unlocked during calls** in the
  **More** menu keeps the screen from locking by itself while a call is on.
- **To remove it,** quit Room Follow and move it to the Trash. Claude goes back to the Mac's microphone by itself.
- **Switching rooms by itself** is an experiment. It goes by how strong the Bluetooth of your Apple Watch and iPhone is, and
  walls make that a guess. Tapping always works.
- **It is new.** So far it has been used on one Mac with Apple silicon, and turning it off in the middle of a call has only
  been tested without the real Claude. If something goes wrong on yours, the
  [bug form](https://github.com/atriestman-oss/room-follow/issues/new?template=bug.yml) tells you what helps to find it.

## Your privacy

- There is no server, no account and no statistics. Your Mac and your iPhone talk to each other over your home network,
  encrypted with a key from the code you scanned.
- Sound is never saved. The transcript is only in memory, and gone when you quit.
- Voices it has learned are lists of numbers, not recordings.
- The log in `~/Library/Logs/Room Follow.log` says what the app did, never what anyone said.

## Pressing Claude's buttons

If you allow it, Room Follow presses a few buttons in Claude's window for you, the way VoiceOver would: the one that starts a
call, the one that ends it, **Send now**, and, when you click **Do it for me**, the microphone button and its menu. It never
touches anything else, and it needs your OK in macOS's Accessibility settings first. **Send what I say right away** and **One
call at a time** do this without a tap from you, so both are off until you switch them on. Anthropic's
[terms](https://www.anthropic.com/legal/consumer-terms) have rules about automated access. Please read them and decide for
yourself.

## Contributing

Bug reports, ideas and pull requests are welcome, also small ones and first ones. [CONTRIBUTING.md](CONTRIBUTING.md) has the
short version, [Open tasks](docs/open-tasks.md) lists work that is ready to be picked up, [How it works](docs/how-it-works.md)
explains the sound, and [Development](docs/development.md) gets you from a fresh clone to a running test.

## Licence

[MIT](LICENSE). Room Follow uses echo removal from WebRTC and a voice model by the WeSpeaker and pyannote teams, see
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). Claude is a trademark of Anthropic.
