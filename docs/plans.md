# Plans

Keep only unfinished work. Remove each line when it lands. Put the reasons for lasting
constraints in the architecture notes.

## Next

1. **Memory diagnostics.** Account for reserved and available RAM, measure peak stack use and detect stack overruns.
2. **Memory protection.** Build page tables, enable the MMU and verify kernel permissions and stack guard pages.

## Handheld hardware

- **Power.** Read battery level and charging state, then verify sleep and wake on the iPod.
- **Display.** Control backlight brightness and support efficient full-frame and partial updates.
- **USB.** Transfer arbitrary data to and from bounded RAM buffers and handle interrupted transfers.
- **Storage.** Identify the storage hardware and layout using read-only probes.
- **Audio.** Initialize the audio hardware and play a PCM sample through the headphone jack.

## Kernel and shell

- **Scheduling.** Add monotonic deadlines and schedule work without blocking input or USB.
- **Input.** Unify touch and button events. Reserve system gestures and route other input to the foreground screen.
- **Shell.** Show system status and manage switching between foreground screens and Home.
- **Execution control.** Run a built-in user-mode program, preempt a busy loop and return to Home after a user fault.

## Remaining hardware checks

- Trace why a completed DFU transfer occasionally returns to U-Boot until the same image is sent again.
- After a hardware reset from a hung kernel, load a replacement FIT over USB and confirm it boots.

## Deferred

- **RAM-only loader entry.** The test iPod has an OS picker. A path for unmodified early boards remains open.
- **Flash writes.** Early units can use a different storage layout. Revisit after read-only identification and a tested recovery path.
- **Heap and general-purpose multitasking.** Revisit when fixed buffers or a single foreground program become limiting.
