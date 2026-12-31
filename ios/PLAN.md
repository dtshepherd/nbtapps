# What is next

State on 2026-12-31: the phone's side is ported except SSH (see `README.md`), and proven against the bench agent
and in the iOS Simulator. Nothing has run on a car. No route to a car exists yet.

## Before anything else

1. **Hear from the maintainer** on issue 41: which route they would take changes in the agent for
   (`DESIGN-TCP.md`, `DESIGN-iAP2.md`), and whether an `ios/` folder is welcome upstream.
2. **A QNX toolchain.** The image `build.sh` expects (`qnx650-sdk`) is made with
   [tom-pryor/qnx650-docker](https://github.com/tom-pryor/qnx650-docker) from the QNX SDP 6.5.0 installer ISO,
   which each developer supplies. `acpprobe` needs the image only; agent changes built with `qcc` also need a
   license file, made from a key with that repository's `make-license.sh`. Docker on an Apple silicon Mac runs
   the image's 32-bit x86 tools under emulation (a plain 32-bit container was seen to run; the SDP itself was not).

## On the car, cheap, in this order

Each answers a question that decides a route. None changes the head unit.

1. Run `tools/iap2probe/acpprobe.sh` on the head unit (or build `acpprobe` with `build.sh` where there is a
   QNX image; the SDP 6.5.0 installer is not to be had from QNX Everywhere, which is for 8.x) three times: CarPlay program stopped, running idle, in a
   session. Tells whether the agent could use the Apple chip.
2. With CarPlay idle, check from the iPhone whether the car's Wi-Fi stays joined and what answers on it. Tells
   whether a TCP link has anything to travel over when CarPlay is not in use.
3. Install the app on the iPhone (needs a signing team set in Xcode) and open Car accessories while paired with
   the car over Bluetooth. Tells what the car offers as an accessory today.

## Then, by route

**Wi-Fi (recommended first):** the pairing exchange and the frame MAC in the agent and in `NBTLink`, against
the bench, with spec vectors. No car needed until the reachability piece.

**iAP2:** stages 2 and 3 of the test program, only if step 1 above passes.

## Smaller things left in the port

- SSH and the terminal: pick an SSH library, relay it over the `org.nbtapp.ssh` channel.
- Tests for the blob server, the log pull and the job follower against the stand-in agent in the Swift tests
  (they are proven by hand against the bench agent only).
- A lost link in the middle of a transfer, and the resume after it, has not been tried.
- An IPA for sideloading: needs a signing identity.
