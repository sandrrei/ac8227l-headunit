/*
 * flasher.c - minimal "update-binary" for the stock AOSP recovery of the
 * AC8227L head unit.
 *
 * The stock recovery has no shell, so a normal script-based update-binary
 * cannot run. This static ARM program is executed by the recovery as
 *
 *     update-binary <api-version> <command-pipe-fd> <path-to-zip> [...]
 *
 * It looks for a STORED (uncompressed) entry named "system.img" in the zip,
 * checks it is an ext4 image, writes it to the ANDROID (= system) partition,
 * and verifies the written data with the CRC32 from the zip directory.
 *
 * Build:  arm-linux-gnueabihf-gcc -static -O2 -Wall -o update-binary flasher.c
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/fs.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

#define ENTRY_NAME   "system.img"
#ifndef TARGET_PATH
#define TARGET_PATH  "/dev/block/platform/soc/11230000.mmc/by-name/ANDROID"
#endif
#define TARGET_NAME  "ANDROID"
#define CHUNK        (1024 * 1024)

static FILE *cmd_pipe;

/* ------------------------------------------------------------ recovery UI */
static void ui(const char *fmt, ...)
{
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (cmd_pipe) {
        fprintf(cmd_pipe, "ui_print %s\n", buf);
        fprintf(cmd_pipe, "ui_print\n");
        fflush(cmd_pipe);
    }
    fprintf(stderr, "%s\n", buf);
}

static void set_progress(double frac)
{
    if (cmd_pipe) {
        fprintf(cmd_pipe, "set_progress %.3f\n", frac);
        fflush(cmd_pipe);
    }
}

static int fail(const char *what)
{
    ui("ERROR: %s (%s)", what, errno ? strerror(errno) : "-");
    ui("Nothing more will be written. Installation aborted.");
    return 1;
}

/* ------------------------------------------------------------------ CRC32 */
static uint32_t crc_table[256];

static void crc_init(void)
{
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t c = i;
        for (int k = 0; k < 8; k++)
            c = (c & 1) ? 0xEDB88320u ^ (c >> 1) : c >> 1;
        crc_table[i] = c;
    }
}

static uint32_t crc_update(uint32_t crc, const uint8_t *p, size_t n)
{
    crc = ~crc;
    while (n--)
        crc = crc_table[(crc ^ *p++) & 0xff] ^ (crc >> 8);
    return ~crc;
}

/* ------------------------------------------------------------ little-endian */
static uint16_t le16(const uint8_t *p) { return p[0] | (p[1] << 8); }
static uint32_t le32(const uint8_t *p)
{
    return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24);
}

static int pread_full(int fd, void *buf, size_t n, off_t off)
{
    uint8_t *b = buf;
    while (n) {
        ssize_t r = pread(fd, b, n, off);
        if (r <= 0) {
            if (r < 0 && errno == EINTR) continue;
            return -1;
        }
        b += r; n -= r; off += r;
    }
    return 0;
}

static int write_full(int fd, const void *buf, size_t n)
{
    const uint8_t *b = buf;
    while (n) {
        ssize_t w = write(fd, b, n);
        if (w <= 0) {
            if (w < 0 && errno == EINTR) continue;
            return -1;
        }
        b += w; n -= w;
    }
    return 0;
}

/* --------------------------------------------------------------- zip entry */
struct entry {
    off_t    data_off;
    uint32_t size;
    uint32_t crc;
};

static int find_entry(int zfd, const char *name, struct entry *e)
{
    struct stat st;
    if (fstat(zfd, &st) < 0) return -1;

    /* End Of Central Directory: 22 bytes + comment (<= 65535) */
    size_t tail = st.st_size < 65557 ? (size_t)st.st_size : 65557;
    uint8_t *t = malloc(tail);
    if (!t || pread_full(zfd, t, tail, st.st_size - tail) < 0) { free(t); return -1; }

    long eocd = -1;
    for (long i = (long)tail - 22; i >= 0; i--) {
        if (le32(t + i) == 0x06054b50 && i + 22 + le16(t + i + 20) == (long)tail) {
            eocd = i;
            break;
        }
    }
    if (eocd < 0) { free(t); errno = EINVAL; return -1; }

    uint32_t cd_size = le32(t + eocd + 12);
    uint32_t cd_off  = le32(t + eocd + 16);
    uint16_t count   = le16(t + eocd + 10);
    free(t);
    if (cd_off == 0xFFFFFFFFu || cd_size == 0xFFFFFFFFu) { errno = EOVERFLOW; return -1; }

    uint8_t *cd = malloc(cd_size);
    if (!cd || pread_full(zfd, cd, cd_size, cd_off) < 0) { free(cd); return -1; }

    size_t p = 0;
    int found = 0;
    for (uint16_t i = 0; i < count && p + 46 <= cd_size; i++) {
        if (le32(cd + p) != 0x02014b50) break;
        uint16_t method = le16(cd + p + 10);
        uint32_t crc    = le32(cd + p + 16);
        uint32_t csize  = le32(cd + p + 20);
        uint32_t usize  = le32(cd + p + 24);
        uint16_t nlen   = le16(cd + p + 28);
        uint16_t elen   = le16(cd + p + 30);
        uint16_t clen   = le16(cd + p + 32);
        uint32_t lho    = le32(cd + p + 42);
        if (nlen == strlen(name) && memcmp(cd + p + 46, name, nlen) == 0) {
            if (method != 0 || csize != usize || usize == 0xFFFFFFFFu) {
                free(cd); errno = ENOTSUP; return -1;   /* must be STORED, no zip64 */
            }
            uint8_t lh[30];
            if (pread_full(zfd, lh, 30, lho) < 0 || le32(lh) != 0x04034b50) {
                free(cd); errno = EINVAL; return -1;
            }
            e->data_off = (off_t)lho + 30 + le16(lh + 26) + le16(lh + 28);
            e->size = usize;
            e->crc = crc;
            found = 1;
            break;
        }
        p += 46 + nlen + elen + clen;
    }
    free(cd);
    if (!found) { errno = ENOENT; return -1; }
    return 0;
}

/* ------------------------------------------------------------ target check */
static int check_target(const char *path)
{
#ifdef HOST_TEST
    ui("Target: %s (host test, check skipped)", path);
    return 0;
#endif
    char real[PATH_MAX], uevent[PATH_MAX + 64], line[256];
    if (!realpath(path, real)) return -1;
    const char *dev = strrchr(real, '/');
    dev = dev ? dev + 1 : real;
    snprintf(uevent, sizeof(uevent), "/sys/class/block/%s/uevent", dev);
    FILE *f = fopen(uevent, "r");
    if (!f) return -1;
    int ok = 0;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "PARTNAME=", 9) == 0) {
            line[strcspn(line, "\r\n")] = 0;
            ok = strcmp(line + 9, TARGET_NAME) == 0;
        }
    }
    fclose(f);
    ui("Target: %s -> %s (%s)", path, real, ok ? "PARTNAME OK" : "PARTNAME MISMATCH");
    if (!ok) errno = EINVAL;
    return ok ? 0 : -1;
}

/* ------------------------------------------------------------------- main */
int main(int argc, char **argv)
{
    if (argc >= 3)
        cmd_pipe = fdopen(atoi(argv[2]), "wb");
    if (argc < 4) {
        fprintf(stderr, "usage: %s <api> <fd> <zip>\n", argv[0]);
        return 1;
    }
    crc_init();
    errno = 0;

    ui("AC8227L system image flasher");
    ui("Package: %s", argv[3]);

    int zfd = open(argv[3], O_RDONLY);
    if (zfd < 0) return fail("cannot open package");

    struct entry e;
    if (find_entry(zfd, ENTRY_NAME, &e) < 0)
        return fail("system.img not found (must be stored, uncompressed)");
    ui("system.img: %u bytes, crc32 %08x", e.size, e.crc);

    /* sanity: ext4 superblock magic 0xEF53 at 1024 + 56 */
    uint8_t magic[2];
    if (pread_full(zfd, magic, 2, e.data_off + 1024 + 56) < 0 || le16(magic) != 0xEF53) {
        errno = EINVAL;
        return fail("image is not a raw ext4 filesystem (sparse? use simg2img)");
    }

    /* check the payload CRC before touching the partition */
    ui("Checking package data...");
    {
        uint8_t *tmp = malloc(CHUNK);
        if (!tmp) return fail("out of memory");
        uint32_t c = 0;
        for (uint64_t done = 0; done < e.size; ) {
            size_t n = (e.size - done) < CHUNK ? (size_t)(e.size - done) : CHUNK;
            if (pread_full(zfd, tmp, n, e.data_off + done) < 0) return fail("read from package failed");
            c = crc_update(c, tmp, n);
            done += n;
        }
        free(tmp);
        if (c != e.crc) { errno = EIO; return fail("package data corrupted (crc mismatch)"); }
        ui("Package data OK.");
    }

    if (check_target(TARGET_PATH) < 0)
        return fail("target partition check failed");

    int out = open(TARGET_PATH, O_RDWR);
    if (out < 0) return fail("cannot open target partition");

    int zero = 0;
    ioctl(out, BLKROSET, &zero);   /* clear read-only flag if set */

    uint64_t psize = 0;
    if (ioctl(out, BLKGETSIZE64, &psize) < 0) {
#ifdef HOST_TEST
        struct stat tst; fstat(out, &tst); psize = tst.st_size;
#else
        return fail("cannot get partition size");
#endif
    }
    if (e.size > psize) { errno = EFBIG; return fail("image larger than partition"); }
    ui("Partition size: %llu bytes", (unsigned long long)psize);

    uint8_t *buf = malloc(CHUNK);
    if (!buf) return fail("out of memory");

    /* ---- write ---- */
    ui("Writing...");
    uint32_t crc = 0;
    for (uint64_t done = 0; done < e.size; ) {
        size_t n = (e.size - done) < CHUNK ? (size_t)(e.size - done) : CHUNK;
        if (pread_full(zfd, buf, n, e.data_off + done) < 0) return fail("read from package failed");
        crc = crc_update(crc, buf, n);
        if (write_full(out, buf, n) < 0) return fail("write to partition failed");
        done += n;
        set_progress(0.5 * done / e.size);
    }
    if (crc != e.crc) { errno = EIO; return fail("package data corrupted (crc mismatch)"); }
    if (fsync(out) < 0) return fail("fsync failed");
    ioctl(out, BLKFLSBUF, 0);      /* drop cached blocks so we read the device */
    close(out);

    /* ---- verify ---- */
    ui("Verifying...");
    out = open(TARGET_PATH, O_RDONLY);
    if (out < 0) return fail("cannot reopen partition");
    crc = 0;
    for (uint64_t done = 0; done < e.size; ) {
        size_t n = (e.size - done) < CHUNK ? (size_t)(e.size - done) : CHUNK;
        if (pread_full(out, buf, n, done) < 0) return fail("read-back failed");
        crc = crc_update(crc, buf, n);
        done += n;
        set_progress(0.5 + 0.5 * done / e.size);
    }
    close(out);
    if (crc != e.crc) { errno = EIO; return fail("VERIFY FAILED - written data differs"); }

    ui("Verify OK (crc32 %08x).", crc);
    ui("Done.");
    set_progress(1.0);
    return 0;
}
