# Keep this downstream target local to the checkout. Never replace the host compiler.
BLOOD_REV := 0d07ddcf89721ce27cff19f8a346029fc0f28937
ARM_BLOOD := build/arm/blood

$(ARM_BLOOD): toolchain/armv6.patch toolchain/build.mk
	mkdir -p build/arm
	test -d build/arm/source/.git || git clone --quiet --depth 1 --branch v0.0.22 https://github.com/anomalyco/blood.git build/arm/source
	test "$$(git -C build/arm/source rev-parse HEAD)" = "$(BLOOD_REV)"
	rm -rf build/arm/src
	git clone --quiet --local build/arm/source build/arm/src
	git -C build/arm/src apply "$(abspath toolchain/armv6.patch)"
	cd build/arm/src && blood load --stage-only . && blood build --dev blood.drive.main -o ../blood
