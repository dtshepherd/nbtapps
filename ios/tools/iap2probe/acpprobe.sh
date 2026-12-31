#!/bin/sh
# SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
# Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
#
# acpprobe.sh: acpprobe.c as a shell script, for a head unit when there is no QNX compiler at hand. It asks the
# same question: can a program other than the car's own use the Apple authentication chip?
#
# It reads the chip's versions and its certificate's length, and has it sign a fixed challenge. It writes nothing
# to the head unit but two small files in its work folder, and it does not talk to a phone.
#
#   sh acpprobe.sh [NODE]       NODE is the chip's device, /dev/i2c/i2c_1/acp when not given (the OMAP side)
#   sh acpprobe.sh --self-test  checks the script's own plumbing against a file, on any machine
#
# Exit status: 0 the chip signed, 1 it could not be used, 2 the head unit's shell lacks a tool this needs.
#
# It needs: a shell with $(( )) arithmetic (QNX's ksh has it), dd, and od or hexdump. printf is used where there
# is one, and ksh's own print otherwise. A step the chip does not answer is tried again, a second apart where the
# head unit's sleep takes whole seconds only, so a run can take a minute. Weaker than the C program in one way: a
# failure here may be the shell's and not the chip's. A pass is a pass.

NODE=/dev/i2c/i2c_1/acp
WORK=${TMPDIR:-/tmp}/acpprobe.$$
SELF=0
case "${1:-}" in
    --self-test) SELF=1 ;;
    -*) echo "usage: sh acpprobe.sh [NODE | --self-test]" >&2; exit 2 ;;
    "") ;;
    *) NODE=$1 ;;
esac

have() { command -v "$1" >/dev/null 2>&1; }

have dd || { echo "NEEDS: dd is not on this head unit"; exit 2; }
if have od; then
    hex() { od -An -tx1 | tr -d ' \n\t'; }
elif have hexdump; then
    hex() { hexdump -v -e '1/1 "%02x"'; }
else
    echo "NEEDS: neither od nor hexdump is on this head unit"; exit 2
fi
# One byte, given as a number, to standard output.
if have printf && [ -z "${ACPPROBE_NO_PRINTF:-}" ]; then
    byte() { printf "\\$(printf '%03o' "$1")"; }
elif (print -n x) >/dev/null 2>&1; then
    byte() { print -n "\\0$(($1 / 64))$(($1 / 8 % 8))$(($1 % 8))"; }
else
    echo "NEEDS: neither printf nor ksh's print is here"; exit 2
fi
if sleep 0.05 2>/dev/null; then nap() { sleep 0.05; }; TRIES=50; else nap() { sleep 1; }; TRIES=5; fi

mkdir -p "$WORK" || exit 2
trap 'exec 3>&- 2>/dev/null; rm -rf "$WORK"' 0

# reg_write REG [BYTE...]: one write of the register's number and the bytes after it. Tried again while it fails.
reg_write() {
    n=$#
    : > "$WORK/out"
    for b in "$@"; do byte "$b" >> "$WORK/out"; done
    t=0
    while [ $t -lt $TRIES ]; do
        dd if="$WORK/out" bs=$n count=1 2>/dev/null >&3 && return 0
        nap; t=$((t + 1))
    done
    return 1
}

# reg_read REG COUNT: the register's bytes, as hex, in $got. Tried again while the chip gives fewer.
reg_read() {
    reg_write "$1" || return 1
    t=0
    while [ $t -lt $TRIES ]; do
        got=$(dd bs=$2 count=1 2>/dev/null <&3 | hex)
        [ ${#got} -eq $(($2 * 2)) ] && return 0
        nap; t=$((t + 1))
    done
    return 1
}

# The byte at place $2 (from 0) of the hex text $1, as a number.
# Worked out a digit at a time: shells differ in how they take a hex number.
digit() { case $1 in [0-9]) echo $1 ;; a) echo 10 ;; b) echo 11 ;; c) echo 12 ;; d) echo 13 ;; e) echo 14 ;; f) echo 15 ;; esac; }
at() {
    hi=$(echo "$1" | cut -c$(($2 * 2 + 1)))
    lo=$(echo "$1" | cut -c$(($2 * 2 + 2)))
    echo $(( $(digit $hi) * 16 + $(digit $lo) ))
}

fail() {
    echo "FAILED: $1"
    if reg_read 5 1; then echo "  the chip's error register: 0x$got"; fi
    exit 1
}

if [ $SELF -eq 1 ]; then
    # A file stands in: a write of one byte lands on its first byte, and the read that follows takes the next
    # ones. Enough to show that this shell writes single bytes and reads them back as hex; no more than that.
    NODE=$WORK/chip
    for b in 255 5 1 2 0; do byte $b; done > "$NODE"
    exec 3<>"$NODE" || { echo "FAILED: this shell cannot open a file for reading and writing"; exit 1; }
    reg_read 0 4 || { echo "FAILED: the stand-in could not be read"; exit 1; }
    [ "$got" = 05010200 ] || { echo "FAILED: read $got, not 05010200"; exit 1; }
    [ "$(at "$got" 0)" = 5 ] && [ "$(at ffa0 1)" = 160 ] || { echo "FAILED: this shell's arithmetic on hex"; exit 1; }
    [ "$(byte 16 | hex)$(byte 0 | hex)$(byte 255 | hex)" = 1000ff ] || { echo "FAILED: bytes are not written as given"; exit 1; }
    echo "OK: the script's plumbing works in this shell (sleep steps: $TRIES tries)"
    exit 0
fi

# Tried in a shell of its own first: some shells end outright when exec cannot open its file.
( exec 3<>"$NODE" ) 2>/dev/null || {
    echo "FAILED: $NODE could not be opened"
    echo "  if another program holds the chip, note which programs run (pidin)"
    exit 1
}
exec 3<>"$NODE"
echo "chip: $NODE"

reg_read 0 4 || fail "the versions could not be read"
dv=$(at "$got" 0); major=$(at "$got" 2)
case $dv in 3) name=2.0B ;; 5) name=2.0C ;; 7) name=3.0 ;; *) name="not one this script knows" ;; esac
echo "device version $dv ($name), firmware $(at "$got" 1), authentication protocol $major.$(at "$got" 3)"
if reg_read 4 4; then echo "device id $got"; fi

reg_read 48 2 || fail "the certificate's length could not be read"
length=$(( $(at "$got" 0) * 256 + $(at "$got" 1) ))
[ $length -gt 0 ] && [ $length -le 1920 ] || { echo "FAILED: a certificate of $length bytes"; exit 1; }
# Its first page only: enough to show it can be read. The certificate names this one chip, so it is not printed.
first=$length; [ $first -gt 128 ] && first=128
reg_read 49 $first || fail "the certificate could not be read"
echo "certificate: $length bytes, its first $first read"

# A fixed challenge: the point is that the chip signs, not what. 20 bytes for protocol 2 (SHA-1), 32 for 3.
clen=20; [ $major -ge 3 ] && clen=32
set -- 33
i=0
while [ $i -lt $clen ]; do set -- "$@" $(( (165 + i * 7) % 256 )); i=$((i + 1)); done
reg_write 32 0 $clen || fail "the challenge's length could not be written"
reg_write "$@" || fail "the challenge could not be written"
reg_write 16 1 || fail "signing could not be started"
status=0; i=0
while [ $i -lt 20 ]; do
    if reg_read 16 1; then
        status=$(at "$got" 0)
        [ $(( status / 16 % 8 )) -eq 1 ] && break
        [ $status -ge 128 ] && break
    fi
    nap; i=$((i + 1))
done
[ $(( status / 16 % 8 )) -eq 1 ] || fail "the chip did not sign: status $status"
reg_read 17 2 || fail "the signature's length could not be read"
slen=$(( $(at "$got" 0) * 256 + $(at "$got" 1) ))
[ $slen -gt 0 ] && [ $slen -le 128 ] || { echo "FAILED: a signature of $slen bytes"; exit 1; }
reg_read 18 $slen || fail "the signature could not be read"
echo "signature: $slen bytes over a $clen-byte challenge"
echo "OK: a program other than the car's own can use the chip."
exit 0
