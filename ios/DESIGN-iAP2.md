# Design: a link over iAP2 (Apple's accessory protocol)

Status: proposal. Nothing in `headunit/` has been changed for it. On iOS, `AccessoryLink.swift` is written but
has never met an accessory. The first stage of the test program is in `tools/iap2probe/`.

## The idea

iOS has one way for an app to exchange bytes with a Bluetooth Classic or USB device: the External Accessory
framework. The device speaks iAP2, proves it is licensed with Apple's authentication chip, and declares a
protocol name; an app that lists the same name in its `Info.plist` gets a byte stream (an EA session). The app
already lists `org.nbtapp.link`. The frames of the NBTApps protocol would travel in that stream unchanged, with
the same pairing and `auth` as on Bluetooth serial: the Bluetooth link is encrypted, so nothing in the protocol
changes.

The head unit has an Apple authentication chip (at `/dev/i2c/i2c_1/acp` on the OMAP side, per the CarPlay
project's notes; its certificate ended in 2022 and iPhones still accept it). So in principle the car can be an
accessory that offers `org.nbtapp.link`.

## What is known

From the CarPlay project for these head units (cars-done/NBT-EVO-ID4-AACP, GPL-3.0), read for facts only:

- Its CarPlay program runs its own iAP2 over the car's Bluetooth, with the car's chip, and it works on an F36.
- **An iPhone keeps one iAP2 link per accessory.** BMW's own music program takes it right after pairing. To get
  it, the CarPlay package tells the car's Bluetooth service to drop that program's connection and then connects
  its own serial channel (calls to the car's Bluetooth service, over the head unit's own inter-process messaging).
- The car's Bluetooth service lets only one service be called by phones; the others are published and the car
  calls the phone.
- That program already declares an EA protocol of its own (`com.nbtaa.carplay`) and does not handle its messages.

Not known, and decisive:

- Whether iOS will start an EA session for a protocol that no App Store app claims, from a sideloaded app. It
  should (the match is by the name in `Info.plist`), but it has not been seen.
- Whether the chip can be used by a second program while the first is running, or at all outside CarPlay.
- Whether BMW's music program misbehaves when its link is taken away outside a CarPlay session.

## The single link is the hard part

Whoever holds the iAP2 link owns it for everything: music metadata to the car, CarPlay start-up, and any EA
session. There are three ways to live with that.

### Option 1: bridge through the CarPlay program

The CarPlay program adds `org.nbtapp.link` to its identification and passes the EA session's bytes to the agent
over a local socket.

- For: one iAP2 stack, already working. The smallest amount of new code (a few hundred lines there, a loopback
  listener in the agent).
- Against: only works while the CarPlay program holds the link, so only with that package installed and
  running. It is a change in a GPL project that NBTApps does not control. Wireless CarPlay drops its Bluetooth
  iAP2 link about a second after the session moves to Wi-Fi (seen on an F36), so the bridge would vanish exactly
  when CarPlay is in use, unless the link is kept or the bytes are moved to the Wi-Fi session.

### Option 2: an iAP2 stack in the agent

The agent (or a program of an NBTApps package) speaks iAP2 itself: link layer, identification with
`org.nbtapp.link`, authentication with the chip, EA session.

- For: no dependency on the CarPlay package. Works on a car that has none.
- Against: a fresh implementation is needed (the CarPlay project's code is GPL and cannot be copied into the
  agent; reading it for facts and writing new code is fine). The agent then competes for the one link, so it
  needs rules for giving it up:
  1. **On demand only.** The agent takes the link when the user chooses "Connect iPhone" in the NBTApp menu on
     the car, never at start.
  2. **CarPlay wins.** If the CarPlay package is installed, the agent does not take the link while its program
     runs, and lets go at once when it starts (a state file or a local socket between the two).
  3. **Borrow and return.** The agent takes the link from BMW's music program the way the CarPlay package does,
     and when it is done has the car's Bluetooth service connect that program again, so music metadata returns.
  4. **One user of the chip.** A lock file around every use of the chip, honored by both programs.
- The agent must also speak to the car's Bluetooth service through its router to get a serial channel to the
  phone. That interface is BMW's own; the facts are in the CarPlay project and in the agent's existing code for
  Bluetooth serial (`spp_service.cpp`, `dsi_client.cpp`), which already registers a service there.

Estimated at 2,500 to 3,500 lines for the agent, most of it the iAP2 link layer and control session, and it can
only be proven on a car.

### Option 3: USB

iAP2 over USB (the phone plugged into the car's USB port) is a second link, separate from Bluetooth, and BMW's
own USB iPod support uses it. Not investigated. It would trade the single-link problem for a cable.

## Recommendation

Wi-Fi first (`DESIGN-TCP.md`): all of its unknowns can be settled on the bench, and its protocol work is useful
to the project regardless. iAP2 is the better experience (no Wi-Fi to join, works with no CarPlay package under
option 2) but every unknown above needs a car to answer. The test program below is there to answer them cheaply
before any of it is built.

## Test program

`tools/iap2probe/`, in stages, each a small standalone C program for the head unit that changes nothing there.

### Stage 1: the chip (`acpprobe.c`, written)

Opens the chip, reads its versions and certificate, has it sign a fixed challenge, prints timings. It answers:
can a program other than the car's own use the chip, and is it free when CarPlay is not running?

```
acpprobe                 # on the head unit, as root, on the OMAP side
acpprobe --self-test     # anywhere: runs against a stand-in for the chip
```

Run it three times on the car: with nothing running, with the CarPlay program running but no session, and during
a CarPlay session. Record the output and, on a failure, which programs were running (`pidin`).

State: the self-test passes on a Mac. **It has not been built for the head unit yet.** `tools/iap2probe/build.sh`
does that in the QNX SDP 6.5.0 Docker image, which each developer makes from their own SDP installer with
[tom-pryor/qnx650-docker](https://github.com/tom-pryor/qnx650-docker); the probe uses the bare `ntoarmv7-gcc`,
which needs no QNX license. It has never run on a car.

`acpprobe.sh` is the same probe as a shell script, for a head unit when no QNX compiler is at hand: it needs only
`dd` and `od` or `hexdump` there. It reads the certificate's first page only, and a failure may be the shell's and
not the chip's; a pass is a pass. Its self-test passes under bash, ksh93 and dash on a Mac. Not run on a head
unit, whose shell is another ksh.

The compiled probe builds with `build.sh` (a 32-bit ARM QNX program, 7.5 kB, needing only `libc.so.3`), and
`car-run.sh` runs either on the car over an open SSH socket. See `PLAN.md`.

### Stage 2: the serial channel (not written)

Gets a Bluetooth serial channel to the paired iPhone's iAP2 service from the car's Bluetooth service, logs what
the phone sends first, and gives the channel back. It answers: can the agent get the channel, what happens to
BMW's music program, and does it recover when the channel is returned?

Needs calls to the car's Bluetooth service. The agent's `dsi_client.cpp` and `spp_service.cpp` are the starting
point; the two calls the CarPlay notes name (dropping the music program's connection, then connecting) have to
be added.

### Stage 3: the link (not written)

On that channel: the iAP2 opening bytes, link synchronization, identification that declares `org.nbtapp.link`,
authentication with the chip (stage 1's code), then waits for the iOS app to open an EA session and echoes what
it sends. On the phone, the app's "Car accessories" screen (`AccessoriesView.swift`) shows the accessory and its
protocols, and `AccessoryLink` opens the session.

It answers the first unknown: does iOS give a sideloaded app an EA session for this protocol name?

If stage 3 passes, option 2 is proven possible and its cost is the yield rules above. If it fails at
identification or at the EA session, iAP2 is closed and Wi-Fi is the only route.

## Changes, by component (option 2)

| Component | Change |
| --- | --- |
| Agent | `iap2_link.cpp` (link layer), `iap2_control.cpp` (identification, authentication, EA sessions), `acp.cpp` (the chip, from stage 1), `iap2_service.cpp` (the car's Bluetooth service, the yield rules), a `Link` of kind `iap2` handed to the existing listener code. |
| Plugin | A "Connect iPhone" entry in the NBTApp menu. |
| iOS | Nothing new: `AccessoryLink.swift` and the `Info.plist` entry exist. Remove the two BMW protocol names from `Info.plist` if they turn out not to be needed. |
| Protocol | None. The link is `serial`-like: 4,096-byte frames, the same keep-alive. |
