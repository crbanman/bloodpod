# Plans

Keep only unfinished work. Remove each line when it lands. Put the reasons for lasting
constraints in the architecture notes.

## Next

### First frame on the iPod
- Confirm which RAM the loader leaves free, the CPU state at entry and the active display address, stride and format on the early board.
- With approval for a RAM-only boot and a way back to iOS, compare the test pattern on the panel with the emulator frame.
- Use the hardware timer to change the pattern so a stale frame cannot pass as a running kernel.

## Deferred

- **Flash writes.** Early units can use a different storage layout. Revisit after read-only identification and a tested recovery path.
- **Heap and tasks.** The first frame needs neither. Add them when a driver needs dynamic storage or concurrent work.
