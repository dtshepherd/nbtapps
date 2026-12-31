#!/bin/sh
# SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
# Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
#
# car-agent.sh: a private test agent on a head unit for one SSH session, reached from this Mac through the SSH
# connection. For trying the iOS app (in the simulator) or nbtprobe against a real head unit before a phone has
# any way to reach one. Not for a car's daily use, and not for publishing: see README.md beside this file.
#
#   SOCK=/tmp/nbt.sock HOST=root@ADDRESS sh car-agent.sh start    copy, start, forward the port
#   ... sh car-agent.sh pair     open the pairing window; prints the code for the app
#   ... sh car-agent.sh log      the agent's log so far
#   ... sh car-agent.sh stop     stop it, drop the forward, remove everything it put there
#
# The agent runs with --root on a folder in the head unit's RAM (/dev/shmem): it remounts nothing, restarts
# nothing and keeps all its files in that folder, which `stop` removes and a reboot clears anyway. Bluetooth is
# off. Its TCP link listens on the head unit's own loopback only; the app reaches it at 127.0.0.1:PORT here.
#
# Not run against a car yet. It runs on the processor SSH lands on; whether that one has the C++ library the
# agent needs (libcpp.so.4) is the first thing `start` finds out.
set -u
: "${SOCK:?set SOCK to the control socket}" "${HOST:?set HOST to root@ADDRESS}"
PORT=${PORT:-7144}
here=$(cd "$(dirname "$0")" && pwd)
hu=$(cd "$here/../../../headunit" && pwd)
agent=$hu/build/agent-debugtcp/nbtagent
ctl=$hu/release/agent/nbtctl
dir=/dev/shmem/nbttest

car() { ssh -S "$SOCK" "$HOST" "$@"; }

case "${1:-}" in
start)
    [ -f "$agent" ] && [ -f "$ctl" ] || { echo "build first: $agent and $ctl" >&2; exit 1; }
    car "test ! -e $dir" </dev/null || { echo "$dir is there already: run stop first" >&2; exit 1; }
    car "mkdir -p $dir/root" </dev/null || exit 1
    car "cat > $dir/nbtagent && chmod 755 $dir/nbtagent" < "$agent" || exit 1
    car "cat > $dir/nbtctl && chmod 755 $dir/nbtctl" < "$ctl" || exit 1
    car "cd $dir && (./nbtagent --root $dir/root --socket $dir/agent.sock --debug-tcp $PORT > $dir/agent.log 2>&1 & echo \$! > $dir/pid); sleep 2; cat $dir/agent.log" </dev/null
    car "kill -0 \$(cat $dir/pid) 2>/dev/null" </dev/null || { echo "the agent did not stay up: see the log above, then run stop" >&2; exit 1; }
    ssh -S "$SOCK" -O forward -L "127.0.0.1:$PORT:127.0.0.1:$PORT" "$HOST" || { echo "the port could not be forwarded" >&2; exit 1; }
    echo "up: the head unit's agent answers at 127.0.0.1:$PORT on this Mac"
    ;;
pair) car "$dir/nbtctl --socket $dir/agent.sock pair" </dev/null ;;
log) car "cat $dir/agent.log" </dev/null ;;
stop)
    ssh -S "$SOCK" -O cancel -L "127.0.0.1:$PORT:127.0.0.1:$PORT" "$HOST" 2>/dev/null
    car "test -f $dir/pid && kill \$(cat $dir/pid) 2>/dev/null; sleep 1; rm -rf $dir; test ! -e $dir && echo removed" </dev/null
    ;;
*) echo "usage: SOCK=... HOST=... sh car-agent.sh start|pair|log|stop" >&2; exit 2 ;;
esac
