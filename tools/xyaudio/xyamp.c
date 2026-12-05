/* xyamp - drive the XYAuto /dev/mygpio audio controls (reimplementation of the
 * ioctls used by libSerial_key.so: ampctrlonoff, setmt3561mute, setAMPrange, accpoweron). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>

#define DEV "/dev/mygpio"
#define XY_AMP_CTRL_ON    0x40045555u  /* ampctrlonoff(1) */
#define XY_AMP_CTRL_OFF   0x40045556u  /* ampctrlonoff(!=1) */
#define XY_MT3561_MUTE    0x40045569u  /* setmt3561mute(1) */
#define XY_MT3561_UNMUTE  0x4004556Au  /* setmt3561mute(0) */
#define XY_AMP_RANGE      0xC0045570u  /* setAMPrange(v), arg by value, max 100 */
#define XY_ACC_POWERON    0xC004557Cu  /* accpoweron() */

static int doioctl(unsigned long cmd, long arg, int byval) {
    int v = (int)arg, fd = open(DEV, O_RDWR | O_NONBLOCK);
    if (fd < 0) { perror("open " DEV); return 1; }
    int r = byval ? ioctl(fd, cmd, arg) : ioctl(fd, cmd, &v);
    printf("ioctl(0x%08lx, %s%ld) = %d\n", cmd, byval ? "" : "&", arg, r);
    if (r < 0) perror("ioctl");
    close(fd);
    return r < 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: xyamp amp <0|1> | mute <0|1> | range <0-100> | accon | init\n");
        return 2;
    }
    const char *c = argv[1]; long v = argc > 2 ? strtol(argv[2], 0, 0) : 0;
    if (!strcmp(c, "amp"))   return doioctl(v == 1 ? XY_AMP_CTRL_ON : XY_AMP_CTRL_OFF, v, 0);
    if (!strcmp(c, "mute"))  return doioctl(v == 1 ? XY_MT3561_MUTE : XY_MT3561_UNMUTE, v, 0);
    if (!strcmp(c, "range")) return doioctl(XY_AMP_RANGE, v > 100 ? 100 : v, 1);
    if (!strcmp(c, "accon")) return doioctl(XY_ACC_POWERON, 0, 0);
    if (!strcmp(c, "init")) { /* stock boot sequence (NewkeypadMonitor, ACC on) */
        int e = 0;
        e |= doioctl(XY_ACC_POWERON, 0, 0);
        e |= doioctl(XY_AMP_CTRL_OFF, 0, 0);   /* Settings "Amp_Power" default 0 */
        e |= doioctl(XY_AMP_RANGE, argc > 2 ? v : 100, 1);
        e |= doioctl(XY_MT3561_UNMUTE, 0, 0);
        return e;
    }
    fprintf(stderr, "unknown command\n"); return 2;
}
