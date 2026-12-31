# NBTApps for iOS (experimental)

A first port of the phone's side of NBTApps to iOS: the protocol a phone speaks to the head unit's agent, in Swift,
and a small app on top of it. It is not the Android app's equal, and it cannot reach a car yet. See "Reaching a car".

## What is here

| Folder | What it is |
|---|---|
| `NBTLink/` | A Swift package: frames, the strict JSON profile, the peer, `hello`, pairing and `auth`, the keep-alive, and channels, with links over TCP and over an External Accessory session. Its tests read `headunit/spec/` where it is. `nbtprobe` is the same from a Mac's command line. |
| `NBTApps/`, `NBTApps.xcodeproj` | The app: saved head units, connect, the pairing code, what the agent says and what is installed, a console for a package's channel, and any request by hand. |

Not here yet: the catalogue, installing (the phone answers no `blob.fetch`), settings, logs, checks, SSH.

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
  plan document describes, since the pairing key would otherwise cross in the clear. `TCPLink` is the phone's half.
