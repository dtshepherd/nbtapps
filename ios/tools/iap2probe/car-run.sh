#!/bin/sh
# SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
# Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
#
# car-run.sh: one run of the chip probe on a head unit, over an SSH control socket that is already open.
#
#   SOCK=/tmp/nbt.sock HOST=root@ADDRESS sh car-run.sh LABEL
#
# LABEL names the state the car is in for this run (stopped, idle, session); the output is kept in
# build/car-LABEL-TIME.txt. It copies the probe into the OMAP side's RAM folder (/dev/shmem: nothing is written
# to flash, and a reboot clears it), runs the compiled probe if build/acpprobe is there, runs the shell one when
# the compiled one is missing or did not pass, notes which programs are running, and removes its copies.
#
# Not run against a car yet: the paths (/net/hu-omap, /dev/shmem) are as the CarPlay package's own scripts use.
set -u
: "${SOCK:?set SOCK to the control socket}" "${HOST:?set HOST to root@ADDRESS}"
here=$(cd "$(dirname "$0")" && pwd)
label=${1:-run}
mkdir -p "$here/build"
out="$here/build/car-$label-$(date +%H%M%S).txt"
omap=/net/hu-omap
dir=$omap/dev/shmem

car() { ssh -S "$SOCK" "$HOST" "$@"; }
put() { car "cat > $dir/$2 && chmod 755 $dir/$2" < "$1"; }

{
    echo "== $label, $(date)"
    echo "== the chip's node"
    car "ls -l $omap/dev/i2c/i2c_1/ 2>&1" </dev/null
    echo "== programs that may hold the chip or the iAP link"
    car "on -f $omap pidin arg 2>&1 | grep -i -E 'carplay|iap|ipod|acp|i2c|nbt'" </dev/null
    status=1
    if [ -f "$here/build/acpprobe" ]; then
        echo "== compiled probe"
        put "$here/build/acpprobe" acpprobe && car "on -f $omap $dir/acpprobe" </dev/null
        status=$?
        echo "== exit $status"
    fi
    if [ $status -ne 0 ]; then
        echo "== shell probe"
        put "$here/acpprobe.sh" acpprobe.sh && car "on -f $omap sh $dir/acpprobe.sh" </dev/null
        status=$?
        echo "== exit $status"
    fi
    car "rm -f $dir/acpprobe $dir/acpprobe.sh" </dev/null
    echo "== done, exit $status"
} 2>&1 | tee "$out"
echo "kept in $out"
