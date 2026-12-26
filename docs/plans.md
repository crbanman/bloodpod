# Plans

Keep only unfinished work. Remove each line when it lands. Put the reasons for lasting
constraints in the architecture notes.

## Next

### First frame on the iPod
- Confirm a RAM-only way to start N72 U-Boot on the early board.
- Verify USB reconnect after a reset and the ability to load a replacement image even if the previous kernel hangs.
- On an approved hardware boot, compare both frames with QEMU and confirm the square keeps blinking.

## Deferred

- **Flash writes.** Early units can use a different storage layout. Revisit after read-only identification and a tested recovery path.
- **Heap and tasks.** The first frame needs neither. Add them when a driver needs dynamic storage or concurrent work.
