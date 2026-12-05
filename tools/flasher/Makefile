# Static ARMv7 update-binary for the stock AC8227L recovery.
# Needs: sudo apt install gcc-arm-linux-gnueabihf
CROSS ?= arm-linux-gnueabihf-

update-binary: flasher.c
	$(CROSS)gcc -static -O2 -Wall -Wextra -o $@ $<
	$(CROSS)strip $@

host-test: flasher.c
	gcc -O2 -Wall -DHOST_TEST -DTARGET_PATH='"/tmp/flasher-target.img"' -o flasher-host $<

clean:
	rm -f update-binary flasher-host
.PHONY: clean host-test
