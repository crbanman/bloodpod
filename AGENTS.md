# BloodPod

Build a freestanding Blood kernel for N72AP. Keep the path from an edit to a verified
ARM image short. The project owner decides product direction and device operations.

## Route

- Read [the architecture](docs/internals/01_architecture.md) before changing the
  ABI, compiler target or board startup. See the [glossary](docs/internals/00_glossary.md)
  for hardware terms.
- Write kernel logic in [kernel/](kernel/). Use the Blood skill matching
  [the toolchain pin](package.blood), or [read it upstream](https://github.com/anomalyco/blood/blob/v0.0.22/skills/blood/SKILL.md).
  Ask `blood map --sig`, `blood show` and `blood guide ffi` about the current code and ABI.
- [arch/arm/n72ap/](arch/arm/n72ap/) owns the board layout and startup.
  [Makefile](Makefile) owns build and verification. Run `make toolchain-test` for compiler changes.
  Keep CI a thin caller.
  [Setup and diagnostics](docs/operations/00_development.md) cover local tools.

## Invariants

- Keep hardware access explicit. The emulator has no Apple peripherals. A passing
  frame test supports a claim about RAM on an emulated CPU only.
- Use assembly for machine state and ABI handoff. Keep algorithms in Blood.
  The kernel has no host runtime, allocator or OS services. Keep traps fatal and
  let missing symbols fail the link. Never replace a missing service with a success stub.
- Keep ordinary development host-only. The owner authorizes RAM-only BloodPod uploads
  and boots through the verified U-Boot `payload` target, test iPod restarts
  and temporary hardware tests, including peripheral resets and volatile
  register writes. Obtain explicit authorization for persistent changes,
  including storage writes and changes to the picker or boot chain. Keep
  firmware, device IDs, pairing records and dumps outside the repository.
- Give each concept one owner. Change its tests and callers together. Delete superseded
  paths. Record cross-component constraints in docs and local reasons beside the code.

## Workflow

Run `blood test` while editing and `make smoke` for target changes. Finish with
`make verify`. For a bug, show a failing case and its fix. For a changed frame,
review the actual output against the intended pixels before updating the expected hash.

Report the checks run and remaining limits. Use conventional commit titles. Keep
[plans](docs/plans.md) to unfinished work and deliberate deferrals. Remove completed items.
Keep session logs out of the tree. Push or open a PR only on request.
