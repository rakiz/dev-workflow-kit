Done — wrote the design to `DESIGN-d1.md` in the repository root.

It covers:

- Atomic snapshot publication and concurrent-run locking
- Restore reader leases and crash-safe retention
- Interrupted-run and corrupt-index recovery
- Missing/unreadable source handling and reporting
- Hard-link incremental backups and metadata-change limitations
- Explicit work, memory, and disk bounds
- Grounded references to `synccli.py` and `snaputil.py`, including required overrides
- A measured 20,000-file, 1.024 GB benchmark supporting a 35-second initial-backup budget

Validation: `python3 -m unittest` passes all 6 existing tests.
