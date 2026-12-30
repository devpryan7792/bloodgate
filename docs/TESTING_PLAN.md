# Testing & CI Plan — BloodGate

Every milestone ships with automated tests wired into `blood test`. Nothing merges with failing checks, skipped invariants, or silenced lint warnings.

---

## 1. Test Pyramid

| Layer | Location | Services Provided | Goal |
|---|---|---|---|
| **Pure unit** | `core/tests/`, `policy/tests/`, `journal/tests/crc_tests.blood` | None (`caps: []`) | Exact edge-case validation for IDs, DAG cycles, caps, CRC32-C RFC vector |
| **Virtual-FS integration** | `journal/tests/{codec,replay}_tests.blood` | `std.sys.MemFs` | Codec round-trips, torn-tail truncation, interior corruption, sequence gaps |
| **Deterministic runtime** | `runtime/tests/{runner,crash}_tests.blood` | `MemFs`, `Clock.Test`, `Random.Fixed`, `TaskHandler.Scripted` | Retry backoff math, skip cascades, crash recovery, live == replay equivalence |
| **Formal model check** | `verify/tests/model_tests.blood` | `verify` | Exhaustive BFS proving `P1`–`P6` across all reachable states (`.Proved`) |
| **Property + fuzz** | `verify/tests/property_tests.blood` | `verify`, `std.Tape` | Shrinking counterexamples over random DAGs, policies, WAL slices, fault scripts |
| **Mutation tests** | `verify/tests/mutation_tests.blood` | `verify.breaks` | Prove 3 intentional bugs are killed by the model checker |
| **CLI black-box smoke** | `scripts/smoke.sh` (added in `M6`) | Real compiled binary | Verify exit codes `0`, `1`, `2`, `3`, `4`, `5` and `--json` output shape |

---

## 2. Mandatory Test Case Checklist

### `bloodgate.core`
- [x] `validate_id`: empty, 65 chars, starts with digit, uppercase char, valid `a-z0-9_-`
- [x] `build_dag`: empty workflow, `schema_version != 1`, duplicate ID, self-dependency, dangling dep
- [x] `build_dag`: repeated dep edge is deduplicated (does not break `indegree`)
- [x] `build_dag`: 2-node cycle, 3-node cycle, disconnected component with cycle
- [x] `build_dag`: deterministic lexicographic tie-break (`z` and `a` ready -> `a` always first)
- [x] `apply_event`: full happy diamond run `Created -> Running -> Succeeded`
- [x] `apply_event`: rejects `TaskStarted` on `Succeeded` (`INV-4`)
- [x] `apply_event`: rejects `TaskSucceeded` with wrong attempt number
- [x] `apply_event`: rejects `TaskSkipped` if no dependency is `Failed`/`Skipped`

### `bloodgate.policy`
- [x] `strict_default` allows valid `etl_minimal.json`
- [x] Rejects workflow `declared_caps` exceeding `policy.ceiling`
- [x] Rejects task `caps` missing from `workflow.declared_caps`
- [x] Rejects `denied_task_kinds` (e.g., `"shell"`)
- [x] Enforces `max_tasks` and `max_attempts_per_task`
- [x] `diff_caps` returns deduplicated sorted difference

### `bloodgate.journal`
- [x] `crc32c("123456789") == 0xE3069283` (Castagnoli standard vector)
- [x] `crc32c_hex` always produces 8 uppercase hex characters (leading zeros preserved)
- [x] Encode/decode round-trip for every `WalEvent` variant
- [x] Empty WAL recovers cleanly (`events = []`, `next_seq = 1`)
- [x] Truncated final line (no newline, partial JSON, wrong CRC) drops only tail frame + emits warning
- [x] Corrupted interior line returns `CorruptInteriorFrame` (never skips)
- [x] Sequence gap (`1 -> 3`) and duplicate seq (`1 -> 1`) return `SequenceMismatch`
- [x] Invalid magic prefix (`BG2|...`) returns frame decode error

### `bloodgate.runtime`
- [x] Retry backoff caps at `max_delay_ms` and never overflows when `attempt = 100`
- [x] `TaskStarted` is always flushed before `TaskHandler.exec` runs (`INV-3` spy test)
- [x] `fail_once` executes attempt 1 -> schedules retry -> advances `Clock.Test` -> succeeds attempt 2
- [x] `always_fail` exhausts attempts -> marks all transitive dependents `Skipped` -> run ends `Failed`
- [x] Crash right after `TaskStarted` resumes cleanly with `TaskInterrupted` + retry/fail
- [x] Offline `replay_wal` produces identical `RunSnapshot` to live execution
- [x] Replaying WAL against modified workflow fails with `WorkflowDigestMismatch`

### `bloodgate.verify`
- [x] `Model<S, A>` returns `.Proved` for `P1`–`P6`
- [x] `ReachTracker` asserts all 5 expectations (`.Sometimes` + `.Always`)
- [x] All 7 `verify.property` tests pass >= 200 trials
- [x] All 3 `verify.breaks` mutants are caught

---

## 3. Finish Gate Commands

Run before every commit / PR:

```bash
blood check
blood test
blood lint
blood build apps/bloodgate -o build/bloodgate
```

For deeper randomized verification before tagging a release:

```bash
blood test --seeds 0:500 pkg/bloodgate.verify
blood test --fuzz 30s pkg/bloodgate.verify
```

For performance / allocation sanity (after `M6`):

```bash
blood profile apps/bloodgate --alloc
```

---

## 4. Planned CI Pipeline (`.github/workflows/ci.yml`)

```yaml
name: ci
on: [push, pull_request]
jobs:
  verify:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Install Blood 0.0.28
        run: |
          # Install pinned Blood 0.0.28 + std-store with SHA-256 verification
          # (mirror snippet from ~/.config/opencode/skills/blood/SKILL.md)
      - run: blood check
      - run: blood test
      - run: blood lint
      - run: blood build apps/bloodgate -o build/bloodgate
      - name: CLI smoke checks
        run: |
          ./build/bloodgate validate examples/etl_minimal.json
          ! ./build/bloodgate validate examples/bad_cycle.json
          ! ./build/bloodgate validate examples/bad_escalation.json
```

---

## 5. Flake & Failure Policy

* **Zero flaky tests allowed:** Tests must never touch real wall-clock time, OS randomness, or `/tmp` directly (use `Clock.Test`, `Random.Fixed`, `MemFs`, or linear `std.r#test.TempDir` closed via `defer`).
* **Zero `exit 2` blind spots:** `blood test` exits `2` when a filter matches 0 tests. Always assert exit `0` explicitly.
* **Replay token rule:** If CI reports a `bt1_` token, copy it directly into a regression test (`--replay bt1_...`) before closing the issue.
