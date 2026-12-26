# Plans

Keep only unfinished work. Remove each line when it lands. Put the reasons for lasting
constraints in the architecture notes.

## Next

### Restart and reload on the iPod
- On an approved boot, check all four buttons, early cancellation and restart on release. Confirm which OS starts.
- Verify USB reconnect after a reset and the ability to load a replacement image even if the previous kernel hangs.

## Deferred

- **RAM-only loader entry.** The test iPod has an OS picker. A path for unmodified early boards remains open.
- **Flash writes.** Early units can use a different storage layout. Revisit after read-only identification and a tested recovery path.
- **Heap and tasks.** The first frame needs neither. Add them when a driver needs dynamic storage or concurrent work.
