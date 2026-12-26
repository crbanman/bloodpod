SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

ARM := --target=armv6-none-eabi -mcpu=arm1176jzf-s -marm -mfloat-abi=soft
BOARD := arch/arm/qemu
ifneq ($(wildcard .local/qemu/usr/bin/qemu-system-arm),)
QEMU ?= env LD_LIBRARY_PATH=.local/qemu/usr/lib/x86_64-linux-gnu .local/qemu/usr/bin/qemu-system-arm
endif
QEMU ?= qemu-system-arm

.PHONY: verify test kernel smoke

verify: test smoke
	blood check
	blood lint
	git diff --check $$(git hash-object -t tree /dev/null) --

test:
	blood test

kernel:
	mkdir -p build
	rm -rf build/ir
	BLOOD_CPU=-mno-simd128 blood build main --target wasm32 --emit ir -o build/ir
	# Keep the export's module only. Clang supplies the ARM layout and target attributes.
	module=$$(grep -l '^define .* @paint(' build/ir/*.ll); \
	sed -E '/^target (datalayout|triple) =/d; s/ "(target-cpu|target-features|wasm-export-name)"="[^"]*"//g' "$$module" > build/kernel.ll
	clang $(ARM) -Wno-override-module -O2 -ffreestanding -ffunction-sections -c build/kernel.ll -o build/kernel.o
	clang $(ARM) -c $(BOARD)/start.S -o build/start.o
	ld.lld -m armelf --gc-sections -T $(BOARD)/kernel.ld build/start.o build/kernel.o -o build/bloodpod.elf

smoke: kernel
	rm -f build/ram
	timeout 10s $(QEMU) -machine none,memory-backend=ram -cpu arm1176 -m 4M \
	    -object memory-backend-file,id=ram,size=4M,share=on,mem-path=build/ram \
	    -nodefaults -display none -semihosting-config enable=on,target=native \
	    -device loader,file=build/bloodpod.elf,cpu-num=0
	nm -P -t d build/bloodpod.elf > build/symbols
	dd if=build/ram of=build/frame.xrgb status=none \
	    skip="$$(awk '$$1 == "framebuffer" {print $$3}' build/symbols)B" \
	    count="$$(awk '$$1 == "frame_bytes" {print $$3}' build/symbols)B"
	sha256sum -c $(BOARD)/frame.sha256
