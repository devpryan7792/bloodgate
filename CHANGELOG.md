# Changelog

All notable changes to BloodGate are documented in this file.

## [0.1.0] - 2026-12-30

First complete release: the full M0–M6 milestone plan plus M7 polish.

### Added

- `bloodgate.core` (pure, `caps: []`): workflow/task/run identifiers, `Cap`
  enum, arena-indexed DAG with deterministic lexicographic Kahn validation
  (INV-1), and the pure `apply_event` left-fold shared by live runs and
  offline replay (INV-4, INV-5).
- `bloodgate.policy` (pure, `caps: []`): monotonic capability ceilings
  (`task.caps ⊆ workflow.declared_caps ⊆ policy.ceiling`, INV-2),
  `strict_default()` policy, and `diff_caps()`.
- `bloodgate.journal` (`caps: [.Fs]`): pure CRC32-C (Castagnoli,
  RFC vector verified), textual `BG1|seq|crc|json` WAL codec, appends
  synced with `fsync` (`SyncMode.Stable`), and torn-tail-vs-interior
  corruption recovery (INV-7).
- `bloodgate.runtime` (`caps: [.Fs, .Clock, .Random, .Scheduler]`):
  deterministic built-in handlers (`noop`, `transform`, `emit`,
  `fail_once`, `always_fail`), overflow-safe exponential backoff,
  write-ahead intent loop (INV-3), crash recovery via `TaskInterrupted`,
  skip cascades, and zero-handler offline replay.
- `bloodgate.verify` (test-only): exhaustive `Model<S, A>` proof of
  P1–P6 on the diamond workflow (`.Proved`, anti-vacuity via
  `ReachTracker`), 7 shrinking properties × 200 trials, and 3
  `verify.breaks` mutation tests (all mutants killed).
- `apps/bloodgate` CLI: `validate`, `plan`, `run`, `replay`, `inspect`,
  `version` verbs with `--policy`, `--wal`, `--run-id`, `--json` flags
  and stable exit codes 0–6. `scripts/smoke.sh` covers the full matrix.
- CI workflow (`.github/workflows/ci.yml`) installing pinned Blood
  0.0.28 with SHA-256 verification, running check/test/lint/build/smoke.

### Notes

- Deviations from the original design docs are recorded as ADR-008
  through ADR-011 in `docs/DECISIONS.md` (linear arena lookup instead of
  `SecureMap`, plain functions over `std.sys` services, virtual-time
  retry stepping, manual CLI argument parsing).
- ADR-007 is resolved: `@derive(std.Json)` encodes unit variants as bare
  strings (`"Clock"`) and struct variants as `{"Variant": {...}}`, and
  `std.sys.Fs` provides `sync`/`Stable` fsync — examples unchanged.
