# How it works

Room Follow sits between Claude's Mac app and your speakers and microphones. It uses nothing inside Claude: it takes the
sound Claude plays, and gives Claude a microphone to listen to.

- [Claude's voice, on its way to you](#claudes-voice-on-its-way-to-you)
- [Your voice, on its way to Claude](#your-voice-on-its-way-to-claude)
- [The iPhone](#the-iphone)
- [Calls and their buttons](#calls-and-their-buttons)
- [Messages that wait](#messages-that-wait)
- [Moving by itself](#moving-by-itself)
- [Where to find it in the code](#where-to-find-it-in-the-code)

## Claude's voice, on its way to you

```mermaid
flowchart LR
  claude[Claude] -->|captured by macOS| engine[Sound engine]
  engine --> main[Main room's speaker]
  engine -->|follows its clock| other[Other room's speaker]
  engine -->|Wi-Fi| iphone[iPhone]
  iphone -->|Bluetooth| other
```

macOS lets an app capture what another app plays (a *process tap*) and mute the original. Room Follow does that with Claude,
and plays the sound itself. If it quits or crashes, macOS ends the capture and the sound is back where it was.

**Two speakers have two clocks.** Both may promise 44,100 samples a second, but one plays 44,101 and the other 44,098. After
half an hour, one of them has run out of sound or is far behind. So the main room's speaker keeps time. Sound for the other
room goes into a buffer of about 93 ms, and a resampler takes it out at just the speed that keeps the buffer equally full.
The correction is a few millionths, much too little to hear.

**Both speakers play all the time**, one of them at zero volume. That is why a tap moves Claude at once. A Bluetooth speaker
is heard 150 to 400 ms after a wired one, so moving over happens at the same syllable, not at the same moment: the old room
fades out where the new one takes over.

**Pause** keeps up to 3 minutes of sound and carries on with the same word.

## Your voice, on its way to Claude

```mermaid
flowchart LR
  mac[Mac's microphone] --> pick{Which one<br>works here?}
  iphone[iPhone's microphone] -->|Wi-Fi| pick
  pick --> echo[Echo removal] --> gate[Volume and noise gate] --> own[Room Follow Mic<br>for Claude] --> claude[Claude]
  played[What the speakers play] --> echo
```

Room Follow adds a microphone of its own to macOS. It is called *Room Follow Mic for Claude*, and what comes out of it is up
to the app. Claude is told once to use it, and remembers that. The Mac's own microphone setting stays the way you like it, so
FaceTime and all other apps go on as before.

Only a driver can really add a microphone. BlackHole is one: a virtual cable, where whatever is played into one end comes out
of the other as a microphone. The app's own microphone is BlackHole under another name (an *aggregate device*).

**It is only there while Room Follow is on.** Switch the app off or quit it, and its microphone is gone, even in the middle
of a call. For Claude that is as if somebody had unplugged a headset: it goes on with the Mac's own microphone, and finds
this one again for a later call. Switched off, Room Follow looks whether Claude really does, and says so if not. After a
crash the microphone would stay, and Claude would hear nothing. So a second copy of the app waits for the end of the first
one, and removes it then.

Others notice when it comes. Logic Pro, for example, asks about every new device whether to use it, and whoever says yes has
lost their audio interface. That is why its name says who it is for.

BlackHole has a mute switch and a volume, too. If somebody has muted it, by accident most likely, Claude would hear nothing.
So Room Follow turns it all the way up when a call starts. Muted later, it stays that way, because that may be on purpose,
and Room Follow only says so. And it is still a cable: if another app plays something into BlackHole during a call, Claude
hears that as well.

**No microphone is open unless somebody listens.** macOS says when an app starts to use Room Follow's own one, and whether it
listens or only plays into it. Only if one listens does Room Follow open the real microphone, and a few seconds after the
last one has stopped, `Demand` has it closed again. A music program that uses BlackHole itself has other plans for it, so it
doesn't count. An open window does, because it shows your voice. With a microphone open all day, macOS's orange dot would
never go out, the iPhone's microphone would never be free, and headphones would sound like a phone.

**Your own choice comes first.** macOS says when another microphone or speaker is chosen, but not by whom. `Choosing` works
it out. Room Follow knows what it has chosen itself, and macOS only switches by itself when a device comes or goes, or when
the Mac wakes up. Everything else was you, and in doubt it was you, too. If you pick a microphone, Claude hears you through
that one, even in the middle of a call, until you click **Follow the room again** or go to another room. If you pick a
speaker, Claude moves there.

Room Follow changes the Mac's microphone in one case only. When a Bluetooth speaker connects, macOS may switch to the
microphone inside it, too. As soon as any app listens to that, the speaker sounds like a phone. If it belongs to one of your
rooms and you didn't pick it yourself, Room Follow chooses the one you had before.

**It works only while it is on.** Nothing switches Room Follow on except for the switch in its window and on the iPhone. It
opens switched off, and macOS doesn't open it by itself, not even after a restart. While it is off, it only looks at which
speakers, microphones and calls there are, to show them.

**Which microphone.** Each place has a list of microphones that fit, best first. Four times a second, `MicPicker` looks for
the first one that really sends sound. A better one is first listened to on the side, until it has shown that it works, and
it is open before the last one closes. So Claude is never without ears while headphones are still waking up. One that goes
silent is left alone for a while, and the next one takes over.

Unless you have muted it. A muted microphone goes on sending, but nothing except zeros, and a real one is never that quiet.
Then Room Follow opens no other one: whoever mutes a microphone doesn't want to be heard through the next. Headphones that
connect, a speaker that goes away, even the next call change nothing about that. Only you do: unmute it, unplug it, or click
on another microphone or another room. If a muted one only disappears for a moment, because the Mac has slept for example,
Room Follow waits 5 seconds for it. Zeros from one that has never worked mean nothing, unless you have picked it yourself or
macOS says that it is muted.

**Echo.** Claude removes its own voice from what it hears, but only if the echo comes back whole, always equally late, and
within about half a second. In the main room Room Follow makes sure of that, and leaves the rest to Claude. From another room
the echo takes longer: through the buffer, over Bluetooth, through the air, into the iPhone and back over Wi-Fi. There, Room
Follow removes it with AEC3 from WebRTC, which is what Chrome uses. It compares the microphone with exactly what the speakers
were given.

**The noise gate** opens for sound that is louder than the line you set *and* looks like a voice. On a call it is *soft*: the
sound stays one unbroken stream and is only turned down between words, because Claude's own echo removal needs that. If only
certain voices may get through, it is *hard*: silence until somebody passes, then the sentence from its start.

**Who is talking.** A small neural network turns a second or two of speech into 256 numbers. Two pieces from the same person
point in the same direction, so telling people apart is one multiplication. Learning a voice takes 10 seconds.

Claude itself gets one microphone, however many people there are. So if you want it to, Room Follow says to Claude "That was
Sam", in the pause after Sam has talked. Nobody in the room hears it. It goes by everything they have said since the last
pause, so the longer somebody talks, the surer it gets. It also notices when one person goes on right after another.

It only does that for friends whose voice it has learned, and in doubt it says nothing. It never says that a stranger has
talked. In a real room, with music on for example, your own voice sometimes has little in common with what was learned, and
then Claude would hear that sentence in the middle of yours.

**The transcript** is made on the Mac by macOS itself, from exactly the sound that Claude plays and hears.

## The iPhone

The iPhone app connects to port 8793 on the Mac, over TLS with a key that both sides know. The key is in the QR code. The app
only accepts addresses in a home network, so a prepared link can't send your microphone out into the internet.

Every message is one byte that says what it is, four bytes for the length, and the content:

| Kind | From | Content |
| --- | --- | --- |
| `state` | Mac | Everything the iPhone shows, as JSON, whenever it changes |
| `meter` | Mac | 60 bytes: the spectrum, both volumes, the pitch |
| `claudeSound` | Mac | 10 ms of Claude, 16 bit, mono, 48 kHz |
| `command` | iPhone | Something was tapped, as JSON |
| `micSound` | iPhone | 10 ms of its microphone, the same way |

The iPhone never decides anything. It shows what the Mac says, and tells the Mac what was tapped.

**Two iPhones** can be connected at once, and both show everything. But only one of them plays and listens, or you would hear
Claude twice, and Claude you. It is the one that came first, until somebody chooses *This iPhone* on the other.

**In the background.** iOS doesn't let an app start its microphone there, but lets one go on that is already running. So
while a call is on, and for two minutes after it, the app keeps its microphone ready, and sends nothing until the Mac asks
for it. After a gap in the Wi-Fi it stays ready for a minute.

**Carrying the sound.** Bluetooth from the Mac often doesn't reach the next room. Wi-Fi does. If the iPhone is connected to
the other room's speaker, the Mac notices that it is the same speaker, sends Claude's voice to the iPhone, and the iPhone
plays it there.

A Bluetooth speaker that has disconnected is only connected again if you ask for it, or if the iPhone app says that the
iPhone hasn't taken it.

## Calls and their buttons

macOS says which programs have the microphone open. An open microphone *and* open speakers in Claude means a call.

Claude has no way for other apps to start or end a call. So Room Follow does what VoiceOver does: it asks the window, through
macOS's Accessibility, for a button with a certain name, and presses it. It knows three: *Talk to Claude*, *End call* and
*Send now*. And if you click **Do it for me**, it opens the menu of the button *Dictate*, as a right-click would, and chooses
Room Follow's microphone there. When Claude renames one of them, this stops working until `ClaudeButton.swift` knows the new
name.

Two calls at once hear each other, and both answer. With **One call at a time**, the older one is hung up.

## Messages that wait

What you say while Claude is busy waits until it is done, which can take many minutes. Claude's window has a **Send now**
button for that. With **Send what I say right away**, Room Follow presses it for you.

Claude's own log file says when a spoken message starts to wait, in which chat, and when it went in. It doesn't say what the
message is. `WaitingMessages` reads those lines and decides when to press:

- only in the chat that is showing, in an app that is on a call
- never while Claude is waiting for your answer, because that would count as a no
- only if the button's description says that Claude will go on with its work. If it would stop Claude instead, the message
  stays where it is.

## Moving by itself

An experiment, and off at first. Teach it both rooms, and it remembers how strong the Bluetooth signals of your Apple Watch
and iPhone are in each. After that, `RoomDecider` compares. One reading says little, because a body in between changes a
signal as much as a wall does. So it goes by the middle of the last few, and the more alike the two rooms are, the longer it
takes to make up its mind.

## Where to find it in the code

| Folder | What |
| --- | --- |
| `Sources/CEngine` | The sound engine, in C: buffer, resampler, handover, pause, noise gate |
| `Sources/CEcho` | WebRTC's echo removal, with a small C interface |
| `Sources/RoomFollow/App` | The window, the menu bar, and `Model`, which holds everything they show and does the work |
| `Sources/RoomFollow/Audio` | Speakers and microphones in macOS, voices, and the way to Claude |
| `Sources/RoomFollow/Claude` | Claude's calls, buttons and waiting messages |
| `Sources/RoomFollow/Phone` | The Mac's side of the iPhone app. `Wire.swift` is part of both apps |
| `Sources/RoomFollow/Rooms` | Rooms, their speakers, and moving by itself |
| `Sources/RoomFollow/Transcript` | The live transcript |
| `Sources/RoomFollow/Tools` | What the app can do on the command line |
| `Phone` | The iPhone app |
| `Tests` | Tests, and simulations of rooms, clocks and Wi-Fi |
