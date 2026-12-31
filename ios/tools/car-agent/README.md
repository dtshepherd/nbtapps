# A test agent on the car, for one SSH session

For trying the iOS app or `nbtprobe` against a real head unit before a phone has any way to reach one. The agent
is started by hand over SSH from the head unit's RAM, and this Mac reaches it through the SSH connection.

Not run against a car yet.

## What is different about this agent

`headunit/build/agent-debugtcp/nbtagent` is the agent with its test bench's TCP link compiled in. The source
refuses that for a head unit, on purpose: the link is not protected (a pairing key crosses it in the clear, its
frames carry no MAC). This build lets it through for one use: the link listens on the head unit's own loopback
(the agent still refuses any other address), and only the SSH connection reaches it. Never install this build,
never leave it running, never publish it.

It trusts the official package key only, like a released agent: no test keys.

## Building it

Needs the `qnx650-sdk` image and a license folder for `qcc` (`QNX_LICENSE_DIR`). After `make agent` in the image
(see `headunit/README.md`):

    cd headunit && mkdir -p build/agent-debugtcp
    sed 's/ || defined(NBT_DEBUG_TCP) || / || /' agent/nbtagent.cpp > build/agent-debugtcp/nbtagent.cpp

and, in the image, the `nbtagent` line of the Makefile with `-Iagent -DNBT_DEBUG_TCP`, that copy as the source and
`build/agent-debugtcp/nbtagent` as the output. Nothing under `agent/` changes.

## At the car

With SSH enabled and the control socket open (`SOCK`, `HOST` set, as in `PLAN.md`):

    sh tools/car-agent/car-agent.sh start
    sh tools/car-agent/car-agent.sh pair      # prints the code
    # in the simulator: the app's Test bench entry (127.0.0.1:7144), pair with the code
    sh tools/car-agent/car-agent.sh stop

## What it does and does not touch

- `--root` on a folder in RAM: the agent keeps every file of its own there, remounts nothing, restarts nothing.
  `stop` removes the folder; a reboot clears it too.
- Bluetooth is off, so the phone app's ordinary link is not offered and the car's Bluetooth is left alone.
- **A package's hooks are not confined by `--root`.** An install started through this agent runs the package's
  scripts as root on the real head unit. Look at the head unit (info, checks, pairing, the catalogue's list) and
  install nothing through it unless that is what is meant.
- What has to be true and is not known: that the processor SSH lands on has `libcpp.so.4`, and that the car's
  SSH server allows a forwarded port. `start` says which failed.
