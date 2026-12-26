# Plans

Keep only unfinished work. Remove each line when it lands. Put the reasons for lasting
constraints in the architecture notes.

## Handheld hardware

- **Power.** Investigate deeper CPU sleep, peripheral power management and wake sources. Measure power savings on the iPod.
- **Display.** Support efficient full-frame and partial updates.
- **Storage.** Identify the storage hardware and layout using read-only probes.
- **Audio.** Initialize the audio hardware and play a PCM sample through the headphone jack.

## Remaining hardware checks

- Trace why a completed DFU transfer occasionally returns to U-Boot until the same image is sent again.
- After a hardware reset from a hung kernel, load a replacement FIT over USB and confirm it boots.

## Deferred

- **RAM-only loader entry.** The test iPod has an OS picker. A path for unmodified early boards remains open.
- **Flash writes.** Early units can use a different storage layout. Revisit after read-only identification and a tested recovery path.
- **Heap and general-purpose multitasking.** Revisit when fixed buffers or a single foreground program become limiting.
