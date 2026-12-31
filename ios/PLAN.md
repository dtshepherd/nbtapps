# What is next

State on 2026-12-31: the phone's side is ported except SSH (see `README.md`), and proven against the bench agent
and in the iOS Simulator. Nothing has run on a car. No route to a car exists yet.

## Ready

- **The QNX toolchain.** The image `qnx650-sdk` builds on an Apple silicon Mac with
  [tom-pryor/qnx650-docker](https://github.com/tom-pryor/qnx650-docker) from the installer ISO in the archive the
  CarPlay project's development guide names (ISO `qnxsdp-6.5.0-201007091524-dvd.iso`, SHA-256 `c8701b45...5db8`);
  only `qnx_linux_setup.jar` from it is needed. Its 32-bit x86 tools run under Docker's emulation.
- **The chip probe, compiled.** `tools/iap2probe/build.sh` gives `build/acpprobe`: a 32-bit ARM QNX program
  that needs only `libc.so.3`. Built with the bare `ntoarmv7-gcc`, so no QNX license. Not run on a head unit.
- **The chip probe as a shell script** (`acpprobe.sh`), in case the compiled one will not start.
- **`tools/iap2probe/car-run.sh`**: one run on the car over an open SSH socket, output kept in `build/`.

- **The agent, built for the head unit** with `qcc` (`make agent` in the image, a license folder mounted);
  `make agent-check` passes. Not run on a head unit.
- **A test agent for one SSH session** (`tools/car-agent/`): the agent with its bench's TCP link, started from
  RAM and reached through the SSH connection. Not run on a car.

## The first session at the car

SSH comes first: nothing below runs without it. On this car it is opened for one session with the Bavarian SSH
client over the ENET cable ("Enable SSH only"), and a reboot of the head unit closes it. Engine running or a
battery tender. The probe writes to RAM on the head unit only and changes nothing there.

1. Enable SSH, then open the control socket as for the CarPlay package's own scripts:
   `ssh -M -N -f -S /tmp/nbt.sock -o ServerAliveInterval=15 -o HostKeyAlgorithms=+ssh-rsa -m hmac-sha1 root@ADDRESS`
   and `export SOCK=/tmp/nbt.sock HOST=root@ADDRESS`.
2. Run the probe three times, in the state its label names:
   - `sh tools/iap2probe/car-run.sh idle`: CarPlay program running, no phone connected.
   - `sh tools/iap2probe/car-run.sh session`: during a CarPlay session.
   - `sh tools/iap2probe/car-run.sh stopped`: CarPlay program stopped (Start with the car off, or stopped by
     hand). Last, since it disturbs the most.
   A pass in any state says the agent could use the Apple chip; which states pass says how it would have to
   share the chip. Keep the three files from `build/`.
3. While SSH is open, with CarPlay idle: on the iPhone, does the dongle's Wi-Fi stay joined, and what address
   does the phone have? On the head unit: which interfaces and listeners are there (`ifconfig`, `netstat -an`)?
   Tells whether a TCP link has anything to travel over when CarPlay is not in use.
4. Optional, and only once the agent on this car is decided (below): `sh tools/car-agent/car-agent.sh start`,
   then `pair`, and connect the app in the simulator to 127.0.0.1:7144. `stop` when done. Install nothing
   through it: a package's scripts run for real.
5. Reboot the head unit to close SSH, and close the socket (`ssh -S /tmp/nbt.sock -O exit $HOST`).

## A decision before the app can meet the car

**The agent is not on this car.** The app talks to the agent only, so no test of the app against the car is
possible until it is. Two ways:

- The ordinary install (Bavarian client's Install and Pair): permanent, starts with the car.
- A test build started by hand over SSH from RAM, with the bench's TCP listener bound to the head unit's own
  loopback and reached through an SSH port forward. Gone at the next reboot. The app in the simulator, or
  `nbtprobe`, then talks to the real head unit with no Wi-Fi or iAP2 work. Needs the agent built for the head
  unit (so the license above), and the listener is compiled out of head-unit builds on purpose: a private build,
  not for publishing.

Also open: word from the maintainer on issue 41 about which route they would take agent changes for
(`DESIGN-TCP.md`, `DESIGN-iAP2.md`), and whether an `ios/` folder is welcome upstream.

## Without the car

- Install the app on the iPhone (needs a signing team set in Xcode) and open Car accessories while paired with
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
