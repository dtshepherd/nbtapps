# Design: a link over Wi-Fi (authenticated TCP)

Status: proposal. Nothing in `headunit/` has been changed for it. The iOS side of the transport already exists
(`NBTLink/Sources/NBTLink/TCPLink.swift`) and is what the port is tested with against the bench agent.

## The problem

The agent takes links over Bluetooth serial (RFCOMM) only. iOS gives an app no API for RFCOMM, so an iPhone
needs another way to reach the agent. Wi-Fi is the one transport iOS lets a sideloaded app use freely.

Two things stand in the way, and they are separate:

1. **Reachability.** A phone on the car's Wi-Fi has to be able to open a TCP connection that ends at the agent.
2. **Trust.** Today's link relies on Bluetooth for secrecy and for keeping others out. A TCP link has neither.

## Reachability

What is known, and from where:

| Car | Wi-Fi | What a phone can reach | Source |
| --- | --- | --- | --- |
| iDrive 5/6 (built-in hotspot) | the car's own | TCP 80, 8082 and 8100 and UDP 53 only; the firewall is not changed by the CarPlay package | CarPlay project notes |
| iDrive 4 with a USB Wi-Fi adapter | run by `nbt-wifi`, a program of the CarPlay package | TCP 8100 only, ended inside `nbt-wifi` and handed to a local socket | CarPlay project notes |
| iDrive 4 with no adapter | none | nothing | |

On iDrive 4 the head unit has no driver for the adapter. `nbt-wifi` drives it over USB and contains its own TCP/IP
stack (lwIP), so the phone talks to `nbt-wifi`, not to the head unit's network stack. It accepts port 8100 for
Android Auto and passes every other frame to the CarPlay program, which has a second stack of its own. Nothing a
phone sends reaches an ordinary socket on the head unit.

So the agent cannot simply listen on a port. Each kind of car needs one of:

- **A. A forwarded port in `nbt-wifi`** (iDrive 4 with adapter). `nbt-wifi` gains a second listener, say TCP 8101,
  and relays each connection to `127.0.0.1:PORT`, where the agent listens. This is a change to the CarPlay
  package (GPL-3.0, a separate project): a small patch there, proposed to its maintainers. The agent's side is
  only a loopback listener, so no GPL code enters the agent.
- **B. A firewall rule** (iDrive 5/6). The agent listens on the hotspot's address and a rule lets the port in.
  The CarPlay project deliberately does not touch the firewall; whether NBTApps should is the maintainer's call.
  Reusing 8082 or 8100 would clash with CarPlay and Android Auto.
- **C. A relay inside a port that is already open.** The program that owns 8100 or 8082 recognizes an NBTApps
  connection by its first four bytes (`NBTL`) and hands it to the agent. No firewall change, but again a change
  in the CarPlay package.

All three make the link depend on the CarPlay package being installed and its Wi-Fi being up. On a car with
neither there is no Wi-Fi to use, and this design does not help.

**Open questions for the car** (none checked yet):

- Does the phone keep the car's Wi-Fi joined when no CarPlay or Android Auto session is running?
- On iDrive 4, does `nbt-wifi` keep the access point up when no session is running, and for how long?
- Can iOS reach a port on that network while CarPlay holds it? (It should: the app only needs the Local Network
  permission, already declared in `Config/Info.plist`.)

## Trust

### What the link has today

- `hello`, then `auth`: both sides prove with HMAC-SHA256 that they hold the pairing key, over fresh nonces and
  the hashes of both `hello` payloads.
- `pairing.issue {code}`: the phone sends the six digits from the car's screen and the agent **returns the
  32-byte pairing key in the clear**.
- After `auth`, frames carry a CRC32 and nothing else.

On Bluetooth serial this is sound, because the Bluetooth link is encrypted between the paired phone and the car.
The agent's own notes on `--debug-tcp` say what it means on TCP: whoever can read or change the bytes can act as
a paired phone and install a package. That listener is compiled out of the head unit's build for this reason.

On a hotspot, "whoever" is every device that knows the Wi-Fi password: passengers' phones, and a CarPlay or
Android Auto dongle.

### What a TCP link needs

1. **Pairing that does not reveal the key.** Proposal: a key exchange, confirmed by the code on the screen.
   - Both sides make an X25519 key pair for this pairing and exchange public keys (`pairing.begin`).
   - Shared secret `Z` = X25519. `K` = HKDF-SHA256(`Z`, salt = both public keys, info = `"NBTApps pairing v1"`).
   - The phone proves it saw the screen: `pairing.confirm {proof}` with
     `proof` = HMAC-SHA256(`K`, code || both public keys || phone id || head unit id).
   - The agent checks it, answers with its own proof under a different label, and both keep `K` as the pairing
     key. The key never crosses the link.
   - An attacker in the middle has one guess at a six-digit code per pairing window (1 in 1,000,000), the window
     is two minutes and is opened by hand on the car. The agent closes the window after one wrong proof.
   - Primitives: the agent already vendors TweetNaCl (`crypto_scalarmult`) and has HMAC-SHA256; iOS has both in
     CryptoKit. No new dependency on either side.
   - A stricter choice is a PAKE (SPAKE2, or SRP as HomeKit uses), where a wrong guess learns nothing even
     offline. It needs group arithmetic the agent does not have today. Not proposed for a first version.

2. **A session key.** After `auth`, both derive
   `S` = HKDF-SHA256(pairing key, salt = phone nonce || agent nonce, info = `"NBTApps session v1"`), split into
   one key per direction.

3. **A MAC on every frame.** From the frame after `auth` on, each frame's trailer is
   HMAC-SHA256(direction key, 64-bit frame counter || header || payload), cut to 16 bytes, in place of or after
   the CRC32. A frame with a wrong MAC or counter closes the link. This stops injected, altered, replayed and
   reordered frames. `blob.fetch` DATA frames are covered too, although packages are already signed.

4. **Encryption, optional.** With only a MAC, others on the Wi-Fi can read log files, settings and channel
   traffic (for SSH that is still SSH's own encryption). ChaCha20-Poly1305 with the same keys gives secrecy and
   the MAC in one step, and TweetNaCl has XSalsa20-Poly1305 (`crypto_secretbox`), which would do as well. Worth
   deciding at the start, since it changes the frame format once instead of twice.

5. **Capability and negotiation.** The agent lists `link-mac` (and `pairing-exchange`) in `hello`. A TCP listener
   refuses `pairing.issue` and requires the new pairing and the MAC. Bluetooth serial stays as it is, so the
   Android app is not affected.

### What this does not cover

- A phone that is paired can do everything a paired phone can. That is unchanged.
- Denial of service: anyone on the Wi-Fi can open connections. The listener takes one link at a time and drops a
  connection that has not finished `hello` within a few seconds.
- The pairing window is still opened on the car's screen, by hand.

## Changes, by component

### Agent (`headunit/agent/`)

| File | Change |
| --- | --- |
| `link.hpp`, `link.cpp` | A `TcpListener` on loopback (option A, C) or on the hotspot's address (option B), next to the serial one. `kind()` is `tcp`. |
| `frame.cpp`, `frame.hpp` | The MAC trailer, on when the peer has a session key. |
| `peer.cpp` | Frame counters, and closing on a MAC failure. |
| `phones.cpp`, `agent.cpp` | `pairing.begin` / `pairing.confirm`; refusing `pairing.issue` on a TCP link; the session key after `auth`. |
| `protocol_constants.hpp`, `spec/` | The new capability names, methods, and test vectors for the exchange, the key derivation and the framed MAC. |
| `nbtagent.cpp` | `--tcp [ADDRESS:]PORT` in the head unit's build, off unless set. A setting to switch it on. |

Estimated at 600 to 900 lines with tests. The bench (`tools/bench.py`) can run all of it with no car.

### iOS (`ios/NBTLink/`)

`TCPLink.swift` exists. To add: the exchange in `AgentSession.pair`, the session key in `AgentSession.authenticate`,
the MAC in `Frame.swift` and `Peer.swift`, and the spec vectors in the tests. About 300 lines. Discovery of the
head unit's address: the hotspot's gateway address first, then a typed address.

### CarPlay package (option A or C)

One more relayed port in `nbt-wifi`, or the four-byte check in the port's owner. Needs its maintainers' agreement.

## Test plan

1. Bench: the new vectors in `spec/`, replayed by the agent's tests and by the Swift tests, as today.
2. Bench: a third party on the socket (a small proxy that flips a bit, replays a frame, drops a frame) must end
   the link every time.
3. Bench: pairing through that proxy with a wrong code must fail and close the window.
4. Car: join the car's Wi-Fi with CarPlay idle, reach the port, pair, open a channel, install a small package.
5. Car: the same while a CarPlay session is running.

## Order of work

1. Agree the protocol change with the maintainer (the pairing exchange and the MAC are useful to Android over
   TCP as well, for example for a debug build without the test-only listener).
2. Agent and Swift sides against the bench.
3. The reachability piece for one kind of car, starting with whichever the maintainers of the CarPlay package
   will take.
