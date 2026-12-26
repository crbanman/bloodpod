# Plans

Keep only unfinished work. Remove each line when it lands. Put the reasons for lasting
constraints in the architecture notes.

## Handheld hardware

- **Storage.** Verify repeatable read-only NAND page reads and error correction on the 4 KiB variant. Identify the translation format before mapping iOS partitions.

## Remaining hardware checks

- Trace why a completed DFU transfer occasionally returns to U-Boot until the same image is sent again.
- After a hardware reset from a hung kernel, load a replacement FIT over USB and confirm it boots.

## Deferred

- **Deeper sleep.** Investigate peripheral suspend and wake sources beyond the timer. Measure screen-off current when a meter is available.
- **RAM-only loader entry.** The test iPod has an OS picker. A path for unmodified early boards remains open.
- **Flash writes.** Revisit after verifying read-only partition mapping and a tested recovery path.
- **Heap and general-purpose multitasking.** Revisit when fixed buffers or a single foreground program become limiting.
