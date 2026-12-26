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

.PHONY: verify test kernel smoke toolchain-test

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

smoke: kernel
	rm -f build/frame.xrgb build/qemu.sock
	$(QEMU) -machine none -cpu arm1176 -m 256M -nodefaults -display none -S \
	    -chardev socket,path=build/qemu.sock,server=on,wait=off,id=debug -gdb chardev:debug \
	    -device loader,file=build/bloodpod.elf,cpu-num=0 & pid=$$!; \
	trap 'kill "$$pid" 2>/dev/null || true; wait "$$pid" || true; rm -f build/qemu.sock' EXIT; \
	for n in {1..100}; do [[ ! -S build/qemu.sock ]] || break; sleep 0.02; done; \
	timeout -k 1s 10s $(GDB) -nx -batch build/bloodpod.elf -x tests/boot.gdb
	sha256sum -c tests/frame.sha256
