# Plans

Keep only unfinished work. Remove each line when it lands. Put the reasons for lasting
constraints in the architecture notes.

## Next

### USB diagnostics
- Stream a bounded kernel log to the host, starting with touch errors and recovery.
- Trace intermittent Zephyr2 length errors (`4014`) against data-ready timing and frame sequence.
- Allow the host to request a restart into the picker while BloodPod is responsive.

### Remaining hardware checks
- After a hardware reset from a hung kernel, load a replacement FIT over USB and confirm it boots.

## Deferred

- **RAM-only loader entry.** The test iPod has an OS picker. A path for unmodified early boards remains open.
- **Flash writes.** Early units can use a different storage layout. Revisit after read-only identification and a tested recovery path.
- **Heap and tasks.** The first frame needs neither. Add them when a driver needs dynamic storage or concurrent work.
