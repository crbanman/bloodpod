# Plans

Keep only unfinished work. Remove each line when it lands. Put the reasons for lasting
constraints in the architecture notes.

## Next

1. **Event loop.** Add a bounded event queue and migrate drivers incrementally, retaining polling where needed.
2. **System shell.** Build a touch-driven home screen that opens the diagnostics console and lets the user return home.

### Remaining hardware checks
- Trace why a completed DFU transfer occasionally returns to U-Boot until the same image is sent again.
- After a hardware reset from a hung kernel, load a replacement FIT over USB and confirm it boots.

## Deferred

- **RAM-only loader entry.** The test iPod has an OS picker. A path for unmodified early boards remains open.
- **Flash writes.** Early units can use a different storage layout. Revisit after read-only identification and a tested recovery path.
- **Heap and tasks.** The first frame needs neither. Add them when a driver needs dynamic storage or concurrent work.
