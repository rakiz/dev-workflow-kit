Created `DESIGN-d1.md` in the repo copy.

The design covers:

- Atomic snapshot publication and crash recovery
- Concurrent runs and restore-safe retention
- Corrupt-index reconstruction
- Missing/unreadable source behavior
- Hard-link incremental backups and change-detection limits
- Exact grounding in `synccli.py` and `snaputil.py`
- Explicit time, memory, and disk bounds
- A measured **60-second initial-backup budget** for a 20,000-file, ~1.05 GB tree

Validation: all 6 existing tests pass; the safer atomic-copy prototype completed the benchmark tree in **12.640 seconds**.
