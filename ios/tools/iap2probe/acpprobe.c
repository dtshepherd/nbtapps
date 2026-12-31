/* SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
 * Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
 *
 * acpprobe: the first stage of the iAP2 link test. It asks one question on a head unit: can a program other than
 * the car's own use the Apple authentication chip, which an iAP2 link to an iPhone cannot be made without?
 *
 * It reads the chip's versions and its certificate, has it sign a challenge, and says how long each took. It
 * changes nothing on the head unit, and it does not talk to a phone. See ../../DESIGN-iAP2.md, "Test program".
 *
 *   acpprobe [NODE]        NODE is the chip's device, /dev/i2c/i2c_1/acp when not given (NBT Evo, the OMAP side)
 *   acpprobe --self-test   runs against a stand-in for the chip in this program: for a machine with no chip
 *
 * Exit status: 0 the chip signed, 1 it could not be used, 2 usage.
 *
 * The chip is read as Apple's coprocessor is on any accessory: a register's number is written, then its bytes are
 * read; the chip does not answer while it is busy, so each step is tried again for a while. Plain C and POSIX
 * calls only, so that it builds with the bare ntoarmv7-gcc of the QNX SDP 6.5.0 as it does on a desk.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

#define REG_DEVICE_VERSION 0x00 /* then firmware version, protocol major, protocol minor */
#define REG_DEVICE_ID 0x04
#define REG_ERROR 0x05
#define REG_CONTROL 0x10
#define REG_SIGNATURE_LENGTH 0x11
#define REG_SIGNATURE 0x12
#define REG_CHALLENGE_LENGTH 0x20
#define REG_CHALLENGE 0x21
#define REG_CERTIFICATE_LENGTH 0x30
#define REG_CERTIFICATE 0x31
#define CERTIFICATE_PAGE 128
#define CERTIFICATE_MAX 1920
#define TRIES 50
#define TRY_GAP_US 10000

static int g_fd = -1;
static int g_fake;

/* The stand-in: enough of the chip for the steps below to be checked on a desk. */
static unsigned char f_reg;
static unsigned char f_status;
static unsigned f_busy;

static ssize_t fake_write(const unsigned char* b, size_t n)
{
    if (f_busy && f_busy--) {
        errno = EIO;
        return -1;
    }
    f_reg = b[0];
    if (n == 2 && f_reg == REG_CONTROL && b[1] == 1) {
        f_status = 0x10;
        f_busy = 3; /* as the chip, which is silent while it signs */
    }
    return (ssize_t)n;
}

static ssize_t fake_read(unsigned char* b, size_t n)
{
    size_t i;
    static const unsigned char version[4] = {0x05, 0x01, 0x02, 0x00};
    for (i = 0; i < n; i++) {
        switch (f_reg) {
        case REG_DEVICE_VERSION: b[i] = version[i & 3]; break;
        case REG_DEVICE_ID: b[i] = (unsigned char)(i == 2 ? 0x02 : 0x00); break;
        case REG_CONTROL: b[i] = f_status; break;
        case REG_SIGNATURE_LENGTH: b[i] = (unsigned char)(i == 0 ? 0 : 128); break;
        case REG_CERTIFICATE_LENGTH: b[i] = (unsigned char)(i == 0 ? 0x03 : 0x8c); break; /* 908 */
        default: b[i] = (unsigned char)(f_reg + i); break;
        }
    }
    return (ssize_t)n;
}

static double now_ms(void)
{
    struct timeval t;
    gettimeofday(&t, 0);
    return t.tv_sec * 1000.0 + t.tv_usec / 1000.0;
}

static int raw_write(const unsigned char* b, size_t n)
{
    int i;
    for (i = 0; i < TRIES; i++) {
        const ssize_t r = g_fake ? fake_write(b, n) : write(g_fd, b, n);
        if (r == (ssize_t)n)
            return 0;
        usleep(TRY_GAP_US);
    }
    return -1;
}

static int reg_read(unsigned reg, unsigned char* out, size_t n)
{
    const unsigned char r = (unsigned char)reg;
    int i;
    if (raw_write(&r, 1))
        return -1;
    for (i = 0; i < TRIES; i++) {
        const ssize_t got = g_fake ? fake_read(out, n) : read(g_fd, out, n);
        if (got == (ssize_t)n)
            return 0;
        usleep(TRY_GAP_US);
    }
    return -1;
}

static int reg_write(unsigned reg, const unsigned char* data, size_t n)
{
    unsigned char b[1 + 64];
    if (n > 64)
        return -1;
    b[0] = (unsigned char)reg;
    memcpy(b + 1, data, n);
    return raw_write(b, n + 1);
}

static int fail(const char* what)
{
    unsigned char e = 0;
    printf("FAILED: %s (errno %d: %s)\n", what, errno, strerror(errno));
    if (reg_read(REG_ERROR, &e, 1) == 0)
        printf("  the chip's error register: 0x%02x\n", e);
    return 1;
}

int main(int argc, char** argv)
{
    const char* node = "/dev/i2c/i2c_1/acp";
    unsigned char version[4], id[4], b[2], challenge[32], signature[128];
    static unsigned char certificate[CERTIFICATE_MAX];
    unsigned length, read_so_far, challenge_length, signature_length, i;
    unsigned char status = 0;
    double start;

    if (argc > 2 || (argc == 2 && argv[1][0] == '-' && strcmp(argv[1], "--self-test") != 0)) {
        fprintf(stderr, "usage: acpprobe [NODE | --self-test]\n");
        return 2;
    }
    if (argc == 2 && strcmp(argv[1], "--self-test") == 0)
        g_fake = 1;
    else if (argc == 2)
        node = argv[1];

    if (!g_fake) {
        g_fd = open(node, O_RDWR);
        if (g_fd < 0) {
            printf("FAILED: %s could not be opened (errno %d: %s)\n", node, errno, strerror(errno));
            printf("  EBUSY or EACCES here means another program holds the chip: note which programs run (pidin)\n");
            return 1;
        }
    }
    printf("chip: %s\n", g_fake ? "the stand-in in this program" : node);

    start = now_ms();
    if (reg_read(REG_DEVICE_VERSION, version, 4))
        return fail("the versions could not be read");
    printf("device version 0x%02x (%s), firmware 0x%02x, authentication protocol %u.%u   [%.0f ms]\n", version[0],
           version[0] == 0x03 ? "2.0B" : version[0] == 0x05 ? "2.0C" : version[0] == 0x07 ? "3.0" : "not one this program knows",
           version[1], version[2], version[3], now_ms() - start);
    if (reg_read(REG_DEVICE_ID, id, 4) == 0)
        printf("device id %02x%02x%02x%02x\n", id[0], id[1], id[2], id[3]);

    start = now_ms();
    if (reg_read(REG_CERTIFICATE_LENGTH, b, 2))
        return fail("the certificate's length could not be read");
    length = (unsigned)b[0] << 8 | b[1];
    if (length == 0 || length > CERTIFICATE_MAX) {
        printf("FAILED: a certificate of %u bytes\n", length);
        return 1;
    }
    for (read_so_far = 0; read_so_far < length; read_so_far += CERTIFICATE_PAGE) {
        const unsigned n = length - read_so_far < CERTIFICATE_PAGE ? length - read_so_far : CERTIFICATE_PAGE;
        if (reg_read(REG_CERTIFICATE + read_so_far / CERTIFICATE_PAGE, certificate + read_so_far, n))
            return fail("the certificate could not be read");
    }
    /* Only its size and a check value are printed: the certificate names this one chip. */
    {
        unsigned long check = 5381;
        for (i = 0; i < length; i++)
            check = (check * 33 + certificate[i]) & 0xffffffffUL;
        printf("certificate: %u bytes, check %08lx   [%.0f ms]\n", length, check, now_ms() - start);
    }

    /* A fixed challenge: the point is that the chip signs, not what. 20 bytes for protocol 2 (SHA-1), 32 for 3. */
    challenge_length = version[2] >= 3 ? 32 : 20;
    for (i = 0; i < challenge_length; i++)
        challenge[i] = (unsigned char)(0xA5 ^ i);
    start = now_ms();
    b[0] = 0;
    b[1] = (unsigned char)challenge_length;
    if (reg_write(REG_CHALLENGE_LENGTH, b, 2) || reg_write(REG_CHALLENGE, challenge, challenge_length))
        return fail("the challenge could not be written");
    b[0] = 1; /* start signing */
    if (reg_write(REG_CONTROL, b, 1))
        return fail("signing could not be started");
    for (i = 0; i < 500; i++) {
        if (reg_read(REG_CONTROL, &status, 1) == 0 && ((status & 0x70) == 0x10 || (status & 0x80)))
            break;
        usleep(TRY_GAP_US);
    }
    if ((status & 0x70) != 0x10) {
        printf("FAILED: the chip did not sign: status 0x%02x\n", status);
        return fail("no signature");
    }
    if (reg_read(REG_SIGNATURE_LENGTH, b, 2))
        return fail("the signature's length could not be read");
    signature_length = (unsigned)b[0] << 8 | b[1];
    if (signature_length == 0 || signature_length > sizeof(signature) || reg_read(REG_SIGNATURE, signature, signature_length))
        return fail("the signature could not be read");
    printf("signature: %u bytes over a %u-byte challenge   [%.0f ms]\n", signature_length, challenge_length, now_ms() - start);
    printf("OK: this program can use the chip. An iAP2 link's authentication can be done from here.\n");
    if (g_fd >= 0)
        close(g_fd);
    return 0;
}
