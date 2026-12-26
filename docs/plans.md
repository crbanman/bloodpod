# Plans

Keep only unfinished work. Remove each line when it lands. Put the reasons for lasting
constraints in the architecture notes.

## Handheld hardware

- **Storage.** Select the latest valid VSVFL contexts and verify bad-block remapping for vendor 0x110012. Then resolve YAFTL logical pages read-only and compare the partition map with iOS.

## Remaining hardware checks

- Trace why a completed DFU transfer occasionally returns to U-Boot until the same image is sent again.
- After a hardware reset from a hung kernel, load a replacement FIT over USB and confirm it boots.

## Deferred

- **Deeper sleep.** Investigate peripheral suspend and wake sources beyond the timer. Measure screen-off current when a meter is available.
- **RAM-only loader entry.** The test iPod has an OS picker. A path for unmodified early boards remains open.
- **Flash writes.** Revisit after verifying read-only partition mapping and a tested recovery path.
- **Heap and general-purpose multitasking.** Revisit when fixed buffers or a single foreground program become limiting.
