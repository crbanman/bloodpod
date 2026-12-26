# Plans

Keep only unfinished work. Remove each line when it lands. Put the reasons for lasting
constraints in the architecture notes.

## Next

### First frame on the iPod
- Confirm a compatible N72 U-Boot setup and a reliable return to iOS on the early board.
- During an approved RAM-only boot, check the loader handoff and compare the panel with both emulator frames. Confirm the square keeps blinking and return to iOS.

## Deferred

- **Flash writes.** Early units can use a different storage layout. Revisit after read-only identification and a tested recovery path.
- **Heap and tasks.** The first frame needs neither. Add them when a driver needs dynamic storage or concurrent work.
