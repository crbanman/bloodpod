# Glossary

**N72AP** is Apple's board identifier for the second-generation iPod touch.
The Samsung S5L8720 system on that board contains an ARM1176JZF-S CPU.

**ARMv6** is the 32-bit instruction architecture used here. The ARM1176 CPU model
in QEMU executes those instructions without simulating the rest of the iPod.

**Freestanding** means our program supplies its own startup and runs without a host OS.

**LLVM IR** is the intermediate program Blood emits before native code generation.
An IR module can already contain assumptions about its target.

**Framebuffer** here means a contiguous array of pixels in RAM. In XRGB8888 the word
is 0xXXRRGGBB. The unused high byte is zero for reproducible comparisons.

**Semihosting** lets a guest request operations from the emulator. The QEMU startup
uses it to return an exit status to the test runner.
