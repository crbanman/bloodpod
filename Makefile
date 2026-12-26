SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := verify
include toolchain/build.mk

ARM := --target=armv6-none-eabi -mcpu=arm1176jzf-s -marm -mfloat-abi=soft
BOARD := arch/arm/n72ap
ifneq ($(wildcard .local/qemu/usr/bin/qemu-system-arm),)
QEMU ?= env LD_LIBRARY_PATH=.local/qemu/usr/lib/x86_64-linux-gnu .local/qemu/usr/bin/qemu-system-arm
endif
ifneq ($(wildcard .local/gdb/usr/bin/gdb-multiarch),)
GDB ?= env LD_LIBRARY_PATH=.local/gdb/usr/lib/x86_64-linux-gnu .local/gdb/usr/bin/gdb-multiarch --data-directory=.local/gdb/usr/share/gdb
endif
QEMU ?= qemu-system-arm
GDB ?= gdb-multiarch

.PHONY: verify test kernel fit smoke toolchain-test

verify: test smoke
	blood check
	blood lint
	git diff --check $$(git hash-object -t tree /dev/null) --

test:
	blood test

toolchain-test: $(ARM_BLOOD)
	cd build/arm/src && blood test compiler/codegen/target_spec_tests.blood compiler/codegen/target_profile_tests.blood compiler/drive_core/target_tests.blood

kernel: $(ARM_BLOOD)
	# Only the host tests have access to std. Build the exports without any hosted entry.
	rm -rf build/pkg build/ir build/obj
	mkdir -p build/pkg build/obj
	tar --exclude='*_tests.blood' -cf - package.blood kernel | tar -xf - -C build/pkg
	cd build/pkg && BLOOD_STD_STORE=0 ../arm/blood --db ../arm/kernel-store build bloodpod \
	    --target armv6-none-eabi --cdylib --emit-ir -o ../ir
	grep -Fxq 'target: armv6kz-unknown-none-eabi' build/ir/MANIFEST.txt
	cd build/obj && clang $(ARM) -Werror=override-module -O2 -ffreestanding -ffunction-sections -fdata-sections -c ../ir/*.ll
	clang $(ARM) -c $(BOARD)/start.S -o build/obj/start.o
	ld.lld -m armelf --gc-sections -T $(BOARD)/kernel.ld build/obj/*.o -o build/bloodpod.elf

ifneq ($(wildcard .local/fit-tools/usr/bin/mkimage),)
fit: private export PATH := $(CURDIR)/.local/fit-tools/usr/bin:$(PATH)
fit: private export LD_LIBRARY_PATH := $(CURDIR)/.local/fit-tools/usr/lib/x86_64-linux-gnu
endif
fit: kernel
	objcopy -I elf32-little -O binary build/bloodpod.elf build/bloodpod.bin
	dtc -I dts -O dtb -o build/n72ap.dtb $(BOARD)/n72ap.dts
	cp $(BOARD)/bloodpod.its build/
	cd build && SOURCE_DATE_EPOCH=0 mkimage -q -f bloodpod.its bloodpod.itb
	test $$(stat -c %s build/bloodpod.itb) -le $$((16 * 1024 * 1024))
	test "$$(fdtget build/bloodpod.itb /configurations default)" = n72ap
	test "$$(fdtget build/bloodpod.itb /configurations/n72ap kernel)" = kernel
	test "$$(fdtget build/bloodpod.itb /configurations/n72ap fdt)" = board
	test "$$(fdtget build/bloodpod.itb /images/kernel os)" = linux
	test "$$(fdtget build/bloodpod.itb /images/kernel arch)" = arm
	for prop in load entry; do \
	    addr=$$(fdtget -tx build/bloodpod.itb /images/kernel $$prop); \
	    test "$$(printf '%08x' 0x$$addr)" = "$$(nm build/bloodpod.elf | awk '$$3 == "_start" {print $$1}')"; \
	done
	dumpimage -T flat_dt -p 0 -o build/kernel.raw build/bloodpod.itb >/dev/null
	dumpimage -T flat_dt -p 1 -o build/board.dtb build/bloodpod.itb >/dev/null
	cmp build/bloodpod.bin build/kernel.raw
	cmp build/n72ap.dtb build/board.dtb

smoke: fit
	rm -f build/{frame,marker,restored}.xrgb build/qemu.sock
	# Flat RAM also covers the CLCD and timer addresses seeded by GDB.
	$(QEMU) -machine none -cpu arm1176 -m 1G -nodefaults -display none -S \
	    -chardev socket,path=build/qemu.sock,server=on,wait=off,id=debug -gdb chardev:debug \
	    -device loader,file=build/kernel.raw,addr=0x08010000,force-raw=on,cpu-num=0 & pid=$$!; \
	trap 'kill "$$pid" 2>/dev/null || true; wait "$$pid" || true; rm -f build/qemu.sock' EXIT; \
	for n in {1..100}; do [[ ! -S build/qemu.sock ]] || break; sleep 0.02; done; \
	timeout -k 1s 10s $(GDB) -nx -batch build/bloodpod.elf -x tests/boot.gdb
	sha256sum -c tests/frame.sha256
	cmp build/frame.xrgb build/restored.xrgb
