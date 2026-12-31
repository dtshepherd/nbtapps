#!/bin/sh
# SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
# Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
# Builds acpprobe for the head unit (QNX 6.5.0, armv7le) in the QNX SDP 6.5.0 Docker image, the one made with
# https://github.com/tom-pryor/qnx650-docker, and for this machine, where it runs its self-test.
#
# usage: ./build.sh        # -> build/acpprobe (head unit), build/acpprobe-host (this machine)
#
# Environment:
#   QNX_IMAGE  Docker image with the SDP (default: qnx650-sdk). The bare ntoarmv7-gcc is used, which checks no
#              QNX licence, so no licence folder is mounted.
set -eu
cd "$(dirname "$0")"
image=${QNX_IMAGE:-qnx650-sdk}
mkdir -p build

cc -std=c99 -Wall -Wextra -pedantic -D_DEFAULT_SOURCE -o build/acpprobe-host acpprobe.c
build/acpprobe-host --self-test

if ! docker image inspect "$image" >/dev/null 2>&1; then
    echo "build.sh: Docker image '$image' not found (set QNX_IMAGE); built for this machine only" >&2
    exit 1
fi
docker run --rm -u "$(id -u):$(id -g)" -v "$PWD":/src "$image" \
    sh -c 'ntoarmv7-gcc -Wall -Wextra -O1 -o build/acpprobe acpprobe.c && ntoarmv7-strip build/acpprobe'
ls -l build/acpprobe
echo "Copy build/acpprobe to the head unit (the OMAP side) and run it there as root."
