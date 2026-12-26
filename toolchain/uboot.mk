# Keep the upstream GPL loader separate from the MIT kernel and its FIT.
UBOOT_REV := 1af1ab2e64d7fbe9c68362b38b3ee3d6ac0c6084
UBOOT_SRC := build/uboot/src
UBOOT_OUT := build/uboot/out
RECOVERY_OUT := build/uboot/recovery
UBOOT_MAKE = $(MAKE) -C $(UBOOT_SRC) O=$(abspath $(UBOOT_OUT)) CROSS_COMPILE=arm-none-eabi- SOURCE_DATE_EPOCH=0

.PHONY: uboot-source uboot uboot-recovery
uboot uboot-recovery: private export PATH := $(CURDIR)/.local/ub-tools/bin:$(PATH)
uboot-source:
	test -d $(UBOOT_SRC)/.git || git clone --quiet --depth 1 --branch v1.0.0 https://github.com/n72-linux/u-boot.git $(UBOOT_SRC)
	test "$$(git -C $(UBOOT_SRC) rev-parse HEAD)" = "$(UBOOT_REV)"
	test -z "$$(git -C $(UBOOT_SRC) status --porcelain)"

uboot-recovery recovery-smoke: private UBOOT_OUT := $(RECOVERY_OUT)
uboot uboot-recovery: uboot-source
	+$(UBOOT_MAKE) apple_n72_defconfig
	if [[ $@ == uboot-recovery ]]; then \
	    cd $(UBOOT_OUT); \
	    $(abspath $(UBOOT_SRC))/scripts/kconfig/merge_config.sh -m .config $(abspath $(BOARD)/recovery.config); \
	fi
	+$(UBOOT_MAKE) all
	test -s $(UBOOT_OUT)/u-boot.bin
