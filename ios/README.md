# NBTApps for iOS (experimental)

A first port of the phone's side of NBTApps to iOS: the protocol a phone speaks to the head unit's agent, in Swift,
and a small app on top of it. It is not the Android app's equal, and it cannot reach a car yet. See "Reaching a car".

## What is here

| Folder | What it is |
|---|---|
| `NBTLink/` | A Swift package: frames, the strict JSON profile, the peer, `hello`, pairing and `auth`, the keep-alive, channels, file streams, the `blob.fetch` server, jobs, logs, settings and checks; the package format (the strict archive reader and the manifest parser), the signed catalogue, the phone's package store and the dependency resolver; links over TCP and over an External Accessory session. Its tests read `headunit/spec/` and the Android tests' package corpus where they are. `nbtprobe` is the same from a Mac's command line. |
| `NBTApps/`, `NBTApps.xcodeproj` | The app: saved head units, connect, the pairing code, the catalogue, install, update and remove with the agent's plan shown first, a job's progress and log, a package's settings and logs (pulled into a ZIP to share), checks and their fixes, autostart, restart, a console for a package's channel, and any request by hand. |
| `tools/iap2probe/` | The first stage of a test for the iAP2 route: `acpprobe`, which checks on a head unit that the Apple authentication chip can be used. Not yet built for QNX. |
| `DESIGN-TCP.md`, `DESIGN-iAP2.md` | The two ways an iPhone could reach a car, in detail. |

Not ported:

- **SSH and the terminal.** The Android app uses an SSH library (JSch) over a channel of the SSH package. iOS has
  none built in; it needs one added (for example swift-nio-ssh) and a terminal view. The channel it would run over
  works.
- **Adding a catalogue source, pre-release advice, the app's own update, "what's new".** The official catalogue
  only; a package's pre-releases can be switched on per package.
- **Setup and pair-request screens.** They guide Android's Bluetooth pairing, which has no counterpart here.
- **Knock.** See below.

## Background behavior

Android keeps a link alive from a foreground service for as long as a job runs. iOS has nothing like it for a
network or accessory link: an app that leaves the screen is given about half a minute and is then suspended, and
its link dies. What the app does about it:

- It asks for that half minute when a job starts (`beginBackgroundTask`), which covers a small package.
- The agent is built for a phone that goes away. While it is still fetching, it pauses the job and waits; once it
  has everything it installs by itself. When the app comes back to the screen it connects again, asks `job.status`,
  replays the events it missed, and starts a paused job again if it still holds the packages.
- The plan sheet tells the user to keep the app open until the job is done, which is the only sure way.

With a link over an External Accessory session, iOS can keep an app running while the session is open (the
`external-accessory` background mode). That is not switched on, since no such link exists yet. Not tried: a
transfer that outlives the half minute; iOS ending the app outright.

## Knock

On Android the phone can ask the car to dial it: it connects to the agent's Bluetooth service and sends `NBTK`, or
connects to the car's dial-up service. Both are RFCOMM connects, which iOS gives an app no API for, so an iPhone
cannot knock. Nor does it need to in the same way: the knock exists because the car's Bluetooth stack often takes
a link only in the direction car to phone. On either route in the design documents the direction is settled
differently: over Wi-Fi the phone always connects; over iAP2 the car always opens the link, and the user starts
it from the car's menu.

## Trying it

```sh
cd ios/NBTLink && swift test
```

Against the agent on the test bench (Docker), from `headunit/`:

```sh
python3 tools/bench.py agent --root /tmp/hu --test-key tests/keys/test-package.pub --debug-tcp 7144
```

Then, in the iOS Simulator, add a head unit at `127.0.0.1`, port `7144`, or from a Mac:

```sh
swift run nbtprobe 127.0.0.1 7144 --pair CODE
swift run nbtprobe 127.0.0.1 7144 --key TEST-KEY-HEX --install some.nbtpkg --checks --catalogue
```

The code is the one `nbtctl pair` prints, as in `headunit/README.md`.

## Reaching a car

The agent on a car takes a phone's link over Bluetooth serial only: an RFCOMM link to a service UUID of its own
(`spec/protocol/constants.txt`), opened by the phone or by the car. iOS has no API, for any app however it is
installed, that opens or accepts an RFCOMM link: Core Bluetooth is Bluetooth Low Energy, and the External
Accessory framework carries iAP2 sessions with accessories made for iPhone and nothing else. So the Android app's
link cannot be ported, and one of these has to exist on the head unit first:

- **An iAP2 session.** A head unit is an accessory made for iPhone, and a sideloaded app may list any protocol
  name. The agent would have to be given the bytes of such a session by the head unit's own iAP2 software.
  `AccessoryLink` and the app's Car accessories screen are the phone's half; the protocol names in
  `Config/Info.plist` other than `org.nbtapp.link` are guesses.
- **TCP over the car's Wi-Fi.** The agent has a TCP link on the bench only; one for a car needs the frame MAC the
  `DESIGN-TCP.md` describes, since the pairing key would otherwise cross in the clear. `TCPLink` is the phone's half.
