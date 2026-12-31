# What is next

State on 2026-12-31: the phone's side is ported except SSH (see `README.md`), and proven against the bench agent
and in the iOS Simulator. Nothing has run on a car. No route to a car exists yet.

## Before anything else

1. **Hear from the maintainer** on issue 41: which route they would take changes in the agent for
   (`DESIGN-TCP.md`, `DESIGN-iAP2.md`), and whether an `ios/` folder is welcome upstream.
2. **A QNX toolchain.** Nothing here can be built for the head unit without the QNX SDP 6.5.0 image the
   repository's `build.sh` expects (`qnx650-sdk`) and a license file. Find out whether one is at hand.

## On the car, cheap, in this order

Each answers a question that decides a route. None changes the head unit.

1. Build `tools/iap2probe/acpprobe.c` and run it three times: CarPlay program stopped, running idle, in a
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
