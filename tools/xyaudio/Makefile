# Static ARM tools for the AC8227L head unit (run as root on the device).
#   make            -> out/xyamp out/xymcu out/xyadau
CROSS ?= arm-linux-gnueabihf-
CC     = $(CROSS)gcc
STRIP  = $(CROSS)strip
OUT    = out

all: $(OUT)/xyamp $(OUT)/xymcu $(OUT)/xyadau

$(OUT):
	mkdir -p $(OUT)

# glibc static binaries: no dependency on the Android userspace
$(OUT)/xyamp: xyamp.c | $(OUT)
	$(CC) -static -O2 -Wall -o $@ $< && $(STRIP) $@
$(OUT)/xymcu: xymcu.c | $(OUT)
	$(CC) -static -O2 -Wall -o $@ $< && $(STRIP) $@

# xyadau must dlopen the stock bionic libadau.so, so it is a bionic-dynamic
# PIE built without the NDK: own _start, raw syscalls, stub libdl to link against.
ADAU_CFLAGS = -mfloat-abi=softfp -mfpu=vfpv3-d16 -march=armv7-a -fPIC -fno-stack-protector -O1
$(OUT)/libdl.so: stubs.c | $(OUT)
	$(CC) $(ADAU_CFLAGS) -shared -nostdlib -Wl,-soname,libdl.so -o $@ $<
$(OUT)/xyadau: start.S xyadau.c $(OUT)/libdl.so
	$(CC) $(ADAU_CFLAGS) -fPIE -pie -nostdlib -Wl,--dynamic-linker=/system/bin/linker \
	  -Wl,--hash-style=both -Wl,-z,noexecstack -o $@ start.S xyadau.c -L$(OUT) -ldl

clean:
	rm -rf $(OUT)
.PHONY: all clean
