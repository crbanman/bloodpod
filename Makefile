SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := verify
include toolchain/build.mk
include toolchain/uboot.mk

# Clang 18 expands Blood's short target name differently from the emitted IR.
ARM_TRIPLE := armv6kz-unknown-none-eabi
ARM := --target=$(ARM_TRIPLE) -mcpu=arm1176jzf-s -marm -mfloat-abi=soft
ARM_APP := --target=$(ARM_TRIPLE) -mcpu=arm1176jzf-s -marm -mfloat-abi=softfp -mfpu=vfp
BOARD := arch/arm/n72ap
ifneq ($(wildcard .local/qemu/usr/bin/qemu-system-arm),)
QEMU ?= env LD_LIBRARY_PATH=.local/qemu/usr/lib/x86_64-linux-gnu .local/qemu/usr/bin/qemu-system-arm
endif
ifneq ($(wildcard .local/gdb/usr/bin/gdb-multiarch),)
GDB ?= env LD_LIBRARY_PATH=.local/gdb/usr/lib/x86_64-linux-gnu .local/gdb/usr/bin/gdb-multiarch --data-directory=.local/gdb/usr/share/gdb
endif
QEMU ?= qemu-system-arm
GDB ?= gdb-multiarch

.PHONY: verify test deploy kernel fit smoke uboot-smoke recovery-smoke toolchain-test

verify: test smoke companion
	cd companion && blood check && blood lint
	cd apps && blood check && blood lint
	blood check
	blood lint
	git diff --check $$(git hash-object -t tree /dev/null) --

test: registry
	blood test
	cd companion && blood test
	cd apps && blood test
	bash tests/deploy.sh
	python3 tests/diagnostics.py

.PHONY: companion deck
companion:
	mkdir -p build
	cd companion && blood build -o ../build/bloodpod-deck

deck: companion
	python3 -I tools/bloodpod.py deck

# Send the complete boot image to U-Boot.
deploy: verify
	mkdir -p build/symbols
	id=$$(LC_ALL=C readelf -n build/bloodpod.elf | awk '/Build ID:/ {print $$3}'); \
	    test "$${#id}" = 16; cp build/bloodpod.elf "build/symbols/$$id.elf"
ifdef FMSS_DIR
ifndef TOUCH_DIR
	$(error FMSS_DIR requires TOUCH_DIR for the private FIT)
endif
endif
ifdef TOUCH_DIR
	umask 077; work=$$(mktemp -d /tmp/bloodpod-touch.XXXXXXXX); \
	trap 'rm -rf "$$work"' EXIT; \
	python3 tools/touch_fit.py "$(TOUCH_DIR)" "$$work" "$(FMSS_DIR)"; \
	bash tools/deploy.sh "$$work/bloodpod.itb"
else
	bash tools/deploy.sh
endif

toolchain-test: $(ARM_BLOOD)
	cd build/arm/src && blood test compiler/codegen/target_spec_tests.blood compiler/codegen/target_profile_tests.blood compiler/drive_core/target_tests.blood
	cd build/arm/src && blood test compiler/llvm/llvm_p0_tls_cone_tests.blood -k "ARMv6 export cones" -k "closed-bundle cones"
	cd build/arm/src && blood test compiler/emit/cc_tests.blood -k "propagate through emit_target_cpu_attrs"

# Seal just the intrinsic declarations from the pinned checkout. The full
# hosted sysroot brings runtime code and has a different compiler identity.
build/arm/casts/sysroot.k2: $(ARM_BLOOD) Makefile
	rm -rf build/arm/casts build/arm/intrinsics
	mkdir -p build/arm/intrinsics/std
	echo 'Workspace { members: ["std"] }' > build/arm/intrinsics/workspace.blood
	echo 'Package { name: "std", trust: .Std, batches: [ Batch { name: "std", include: ["std/*.blood"] } ] }' > build/arm/intrinsics/std/package.blood
	grep -E '^pub fn std\.((u[0-9]+\.to_u[0-9]+|u32\.to_i32|i32\.to_u32|(u32|i32)\.to_f(32|64)|f(32|64)\.to_(u32|i32|f32|f64))\(.* = @intrinsic\("cast"\)|f(32|64)\.(to_bits|from_bits)\(.* = @intrinsic\("bitcast"\)|f(32|64)\.(sqrt|abs)\(.* = @intrinsic\("f(32|64)_(sqrt|abs)"\));$$' build/arm/src/std/num.blood > build/arm/intrinsics/std/num.blood
	cd build/arm/intrinsics && BLOOD_STD_STORE=0 ../blood build --std-store ../casts

APP ?= dashboard
APPS := $(shell python3 tools/registry.py names)
.PHONY: registry
registry:
	python3 tools/registry.py generate

.PHONY: app run-app install-app FORCE
app: build/$(APP).app

run-app install-app: app
	python3 -I tools/bloodpod.py $@ build/$(APP).app

# Compile just one package. Keep its build files separate from the kernel.
build/%.app: build/arm/casts/sysroot.k2 FORCE | registry
	[[ '$*' =~ ^[a-z][a-z0-9_]*$$ && -f apps/$*/package.blood ]]
	rm -rf build/apps/$*
	mkdir -p build/apps/$*/obj
	cd apps && BLOOD_CPU=-mfpu=vfp BLOOD_STD_STORE=$(abspath build/arm/casts) ../build/arm/blood --db ../build/arm/$*-apps-store build $* \
	    --target armv6-none-eabi --cdylib --emit-ir -o ../build/apps/$*/ir
	opt=$$(python3 tools/registry.py opt $*); \
	cd build/apps/$*/obj && clang $(ARM_APP) -Werror=override-module -$$opt -ffreestanding -ffunction-sections -fdata-sections -c ../ir/*.ll
	clang $(ARM) -c $(BOARD)/app.S -o build/apps/$*/obj/app.o
	clang $(ARM) -c $(BOARD)/memset.S -o build/apps/$*/obj/memset.o
	ld.lld -m armelf --gc-sections $$(python3 tools/registry.py link $*) -T $(BOARD)/app.ld build/apps/$*/obj/*.o -o $@.elf
	objcopy -I elf32-little -O binary -j .image $@.elf build/apps/$*/image
	python3 tools/registry.py pack $*

kernel: build/arm/casts/sysroot.k2 $(APPS:%=build/%.app) | registry
	python3 tools/registry.py bundle
	rm -rf build/pkg build/ir build/obj
	mkdir -p build/pkg build/obj
	tar --exclude='*_tests.blood' -cf - package.blood kernel | tar -xf - -C build/pkg
	cd build/pkg && BLOOD_STD_STORE=$(abspath build/arm/casts) ../arm/blood --db ../arm/kernel-store build bloodpod \
	    --target armv6-none-eabi --cdylib --emit-ir -o ../ir
	grep -Fxq 'target: $(ARM_TRIPLE)' build/ir/MANIFEST.txt
	cd build/obj && clang $(ARM) -Werror=override-module -O2 -ffreestanding -ffunction-sections -fdata-sections -c ../ir/*.ll
	clang $(ARM) -c $(BOARD)/start.S -o build/obj/start.o
	clang $(ARM) -c $(BOARD)/memset.S -o build/obj/memset.o
	clang $(ARM) -c $(BOARD)/panic.S -o build/obj/panic.o
	clang $(ARM) -c $(BOARD)/user.S -o build/obj/user.o
	clang $(ARM) -c $(BOARD)/irq.S -o build/obj/irq.o
	clang $(ARM) -c $(BOARD)/spi4.S -o build/obj/spi4.o
	clang $(ARM) -c $(BOARD)/usb.S -o build/obj/usb.o
	ld.lld -m armelf --build-id=fast --gc-sections -T $(BOARD)/kernel.ld build/obj/*.o -o build/bloodpod.elf

ifneq ($(wildcard .local/fit-tools/usr/bin/mkimage),)
deploy fit: private export PATH := $(CURDIR)/.local/fit-tools/usr/bin:$(PATH)
deploy fit: private export LD_LIBRARY_PATH := $(CURDIR)/.local/fit-tools/usr/lib/x86_64-linux-gnu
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

# Run one isolated guest. Flat RAM covers the registers simulated by GDB.
define run_qemu
	rm -f build/$@.sock build/$@.irq
	$(QEMU) -machine none -cpu $(or $(4),arm1176) -m 1G -nodefaults -display none -S \
	    -chardev socket,path=build/$@.sock,server=on,wait=off,id=debug -gdb chardev:debug \
	    $(1) & pid=$$!; \
	trap 'kill "$$pid" 2>/dev/null || true; wait "$$pid" || true; rm -f build/$@.sock build/$@.irq' EXIT; \
	for n in {1..100}; do [[ ! -S build/$@.sock ]] || break; sleep 0.02; done; \
	timeout -k 1s 20s $(GDB) -nx -batch $(2) -ex 'set confirm off' \
	    -ex 'target remote build/$@.sock' $(3)
endef

IRQ_INPUT = -qtest unix:build/smoke.irq,server=on,wait=off -qtest-log /dev/null
RAW_BOOT = -device loader,file=build/kernel.raw,addr=0x08010000,force-raw=on,cpu-num=0
N72_BOOT = -device loader,file=$(UBOOT_OUT)/u-boot.bin,addr=0x0b000000,force-raw=on,cpu-num=0
N72_FIT = -device loader,file=build/bloodpod.itb,addr=0x09000000,force-raw=on

define check_frames
	rm -f $(1)/{frame,marker,restored,controls,power,prompt}.xrgb
	$(call run_qemu,$(2),$(3),$(4) -ex 'cd $(1)' -x $(abspath tests/boot.gdb))
	cd $(1) && sha256sum -c $(abspath tests/frame.sha256) && cmp frame.xrgb restored.xrgb
endef

smoke: fit build/ink.app build/touch.app build/tilt.app build/surge.app build/suture.app build/arena.app build/fpu.app build/poly.app build/synth.app build/fractal.app build/llm.app
	rm -f build/{contact,timeout,home,user-home,pressed,ready,system,assertion,bounds,undefined,abort,svc-overrun,irq-overrun}.xrgb build/{assertion,bounds,screen}.bin build/screen.xrgb
	$(call check_frames,build,$(RAW_BOOT) $(IRQ_INPUT),build/bloodpod.elf,-ex 'set $$uboot = 0')
	cd build && sha256sum -c ../tests/touch.sha256 && cmp frame.xrgb home.xrgb && cmp marker.xrgb user-home.xrgb
	python3 tests/panic.py
	python3 tests/screenshot.py
	# QEMU 10.2 ignores XN on ARMv6. Check the same image with an ARMv7 short-descriptor walker.
	$(call run_qemu,$(RAW_BOOT),build/bloodpod.elf,-ex 'set $$uboot = 0' -ex 'set $$check_fetch = 1' -ex 'cd build' -x ../tests/boot.gdb,cortex-a8)

HANDOFF = -ex 'set $$uboot = 1' -ex 'set $$kernel_size = '$$(stat -c %s build/kernel.raw)

uboot-smoke: uboot fit
	$(call run_qemu,$(N72_BOOT),$(UBOOT_OUT)/u-boot,-x tests/dfu.gdb -ex disconnect)
	rm -f build/uboot/loaded.bin
	$(call check_frames,build/uboot,$(N72_BOOT) $(N72_FIT),build/bloodpod.elf,$(HANDOFF) -x tests/uboot.gdb)
	cmp build/kernel.raw build/uboot/loaded.bin

recovery-smoke: uboot-recovery fit
	rm -f $(UBOOT_OUT)/{received.itb,loaded.bin}
	$(call check_frames,$(UBOOT_OUT),$(N72_BOOT) $(N72_FIT),$(UBOOT_OUT)/u-boot,\
	    $(HANDOFF) -ex 'set $$fit_size = '$$(stat -c %s build/bloodpod.itb) -x tests/recovery.gdb)
	cmp build/bloodpod.itb $(UBOOT_OUT)/received.itb
	cmp build/kernel.raw $(UBOOT_OUT)/loaded.bin
