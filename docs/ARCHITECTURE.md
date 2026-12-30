# Architecture Specification — BloodGate

## 1. System Purpose & Position in Portfolio

BloodGate is a single-node, deterministic, capability-sandboxed DAG workflow engine written in **Blood `v0.0.28`**.

| Concern | Kurogane (Rust) | BloodGate (Blood) |
|---|---|---|
| Isolation layer | Linux kernel (Landlock, Seccomp-BPF, EROFS, Wayland proxy) | Language & compiler (`caps`, `Dep.caps`, `Grant`, `needs`/`provide`) |
| Failure containment | Unprivileged child PIDs reaped by static PID 1 | Pure state machine + append-only WAL + `errdefer`/typed `fails` |
| Verification | Headless QEMU boot + protocol invariance tests | `pkg/verify` exhaustive `Model<S, A>` BFS + shrinking property tests |
| Replayability | Deterministic boot from immutable EROFS image | Deterministic execution from append-only `WalEvent` log + fake clocks |

## 2. Workspace Layout & Package Graph

Each boundary gets its own `package.blood` matching its namespace and folder (`blood guide style`):

```text
bloodgate/
├── workspace.blood              # Pins toolchain: "0.0.28", lists all members
├── AGENTS.md                    # OpenCode instructions
├── opencode.json                # Loads AGENTS.md + INTERN_GUIDE.md + Blood skill
├── docs/                        # Complete specification suite
├── examples/                    # Valid and intentionally-invalid workflow JSON files
├── pkg/
│   ├── bloodgate.core/          # caps: []  (pure, Wasm-ready)
│   │   ├── package.blood
│   │   ├── src/
│   │   │   ├── ids.blood        # WorkflowId, TaskId, RunId, AttemptNo
│   │   │   ├── errors.blood     # CoreError enum (typed failures)
│   │   │   ├── dag.blood        # Arena-indexed DAG, topological sort, cycle check
│   │   │   ├── state.blood      # TaskState, RunState, transition() pure fn
│   │   │   └── event.blood      # WalEvent enum, WorkflowSpec, TaskSpec (@derive Json)
│   │   └── tests/
│   │       ├── dag_tests.blood
│   │       └── state_tests.blood
│   │
│   ├── bloodgate.policy/        # caps: []  (pure, Wasm-ready)
│   │   ├── package.blood
│   │   ├── src/
│   │   │   ├── cap.blood        # Cap enum, CapSet bitmask/set helpers
│   │   │   ├── policy.blood     # PolicySpec, CeilingVerdict, Denial
│   │   │   └── check.blood      # validate_workflow_caps(), diff_caps()
│   │   └── tests/
│   │       └── policy_tests.blood
│   │
│   ├── bloodgate.journal/       # caps: [.Fs]
│   │   ├── package.blood
│   │   ├── src/
│   │   │   ├── crc.blood        # Pure CRC32-C (Castagnoli) table/calc
│   │   │   ├── codec.blood      # Frame encode/decode (JSONL + length + CRC32-C)
│   │   │   ├── store.blood      # WalStore service + Fs / MemFs layers
│   │   │   └── replay.blood     # Load, truncate torn tail, fold -> RunSnapshot
│   │   └── tests/
│   │       ├── crc_tests.blood
│   │       ├── codec_tests.blood
│   │       └── replay_tests.blood
│   │
│   ├── bloodgate.runtime/       # caps: [.Fs, .Clock, .Random, .Scheduler]
│   │   ├── package.blood
│   │   ├── src/
│   │   │   ├── handler.blood    # TaskHandler service + Deterministic/Scripted layers
│   │   │   ├── retry.blood      # Deterministic backoff computation (uses Clock)
│   │   │   ├── runner.blood     # Step loop: select ready -> Intent -> exec -> Commit
│   │   │   └── replayer.blood   # Offline replay engine verifying log determinism
│   │   └── tests/
│   │       ├── runner_tests.blood
│   │       └── crash_tests.blood
│   │
│   └── bloodgate.verify/        # caps: [], test_deps: [verify]
│       ├── package.blood
│       └── tests/
│           ├── model_tests.blood      # Model<S, A> BFS exploration
│           ├── property_tests.blood   # Shrinking property tests
│           └── mutation_tests.blood   # verify.breaks() catching seeded bugs
│
└── apps/
    └── bloodgate/               # caps: [.Fs, .Clock, .Random, .Scheduler, .Stdio, .Env]
        ├── package.blood        # entry: "bloodgate.main"
        └── src/
            ├── main.blood       # CLI dispatch (@derive(cli.Command))
            ├── commands.blood   # validate, plan, run, replay, inspect
            └── format.blood     # Human + JSON output formatting
```

### Dependency Direction (Strict Acyclic)

```text
  bloodgate.core       (no deps)
        ▲
        ├──────────────────────────────┐
        │                              │
  bloodgate.policy              bloodgate.journal
  (deps: core)                  (deps: core)
        ▲                              ▲
        └──────────────┬───────────────┘
                       │
               bloodgate.runtime
               (deps: core, policy, journal)
                       ▲
          ┌────────────┴────────────┐
          │                         │
   apps/bloodgate           bloodgate.verify
   (deps: core, policy,     (test_deps: verify,
    journal, runtime)        core, policy, journal)
```

No upward or circular imports are permitted. `apps/bloodgate` is the **only** member allowed to `provide { std.sys.Host }`.

## 3. Core Architectural Invariants

Every change to any package must preserve these 7 invariants:

1. **INV-1 · Acyclic Execution Graph:** A workflow with a cycle, duplicate `TaskId`, or dangling dependency edge is rejected by `bloodgate.core` *before* any policy check or journal write.
2. **INV-2 · Monotonic Capability Ceiling:** For every task `t` in workflow `w` under policy `p`, `t.caps ⊆ w.declared_caps ⊆ p.ceiling`. A task may never acquire a capability not granted by both its enclosing workflow and the active policy.
3. **INV-3 · Write-Ahead Intent Ordering:** No task handler may execute for attempt `(task_id, attempt)` unless `TaskStarted` for that exact pair is already flushed to the journal.
4. **INV-4 · No Double Commit:** Once `TaskSucceeded` is recorded for a `TaskId`, no subsequent `TaskStarted`, `TaskFailed`, or `TaskSucceeded` event may apply to that `TaskId`.
5. **INV-5 · Single-Owner State Folding:** `RunSnapshot` is strictly a pure left-fold (`fold(snapshot, event) -> snapshot`) over validated `WalEvent`s. Live execution and offline replay call the **exact same** `apply_event` function.
6. **INV-6 · Deterministic Time & Entropy:** `bloodgate.core` and `bloodgate.policy` never read clocks or RNG. `bloodgate.runtime` reads timestamps and jitter values **only** through `std.sys.Clock` and `std.rand.Random` services, and persists them in the `WalEvent` payload.
7. **INV-7 · Safe Torn-Tail Recovery:** A truncated or CRC-mismatched **final** frame in a WAL is quarantined/ignored deterministically. A corrupted **interior** frame (followed by later valid frames) is a hard `JournalError.CorruptInteriorFrame` — never silently skipped.

## 4. End-to-End Execution Lifecycle

```text
  1. LOAD        Read workflow.json & policy.json (apps/bloodgate)
  2. PARSE       Decode via std.json into WorkflowSpec & PolicySpec
  3. VALIDATE    core.build_dag(spec)  -> checks INV-1 (unique IDs, no dangling deps, no cycles)
  4. AUTHORIZE   policy.check_ceiling(spec, policy) -> checks INV-2 (caps subset check)
  5. OPEN WAL    journal.open_or_recover(wal_path) -> checks INV-7, rebuilds RunSnapshot
  6. SCHEDULE    While RunSnapshot has non-terminal tasks:
                   a. Find ready tasks (state == Pending/Retrying && all deps == Succeeded)
                   b. Sort ready tasks lexicographically by TaskId (deterministic tie-break)
                   c. Append TaskStarted(task_id, attempt, now_ms, idempotency_key) -> FLUSH
                   d. Invoke TaskHandler.exec(task, attempt_ctx)
                        - Ok(output_digest)  -> Append TaskSucceeded(...) -> FLUSH
                        - Err(failure)       -> If attempt < max_attempts:
                                                  Append TaskScheduledRetry(next_at_ms)
                                                Else:
                                                  Append TaskFailed(reason)
                                                -> FLUSH
                   e. Fold event via core.apply_event(mut snapshot, event)
  7. FINALIZE    Append RunCompleted or RunFailed -> FLUSH -> exit code (0 or non-zero)
```

## 5. Why Arena Indexing Instead of Recursive Enums

In Blood `v0.0.28`, `match move` on implicitly recursive enums can deep-clone tails, and recursive structures complicate `Copy`/`Eq`/serialization. BloodGate stores every DAG as:

```blood
pub struct Dag {
    pub tasks: Vec<TaskNode>         // indexed by u64 TaskIdx
    pub edges_out: Vec<Vec<u64>>     // adjacency list: idx -> dependents
    pub indegree: Vec<u64>           // initial incoming edge count
    pub id_to_idx: std.SecureMap<str, u64>  // HashDoS-safe lookup for untrusted JSON keys
    pub topo_order: Vec<u64>         // deterministic Kahn's algorithm ordering
}
```

Benefits:
* **O(V + E)** validation with deterministic lexicographic ready-queue tie-breaking.
* Zero pointer chasing, zero cycles in memory, trivially serializable, fast in both native LLVM and WebAssembly targets.
* Untrusted user keys go into `std.SecureMap` (avoiding Blood's unseeded `Map` pitfall).

## 6. Failure Isolation Strategy

| Failure Class | Layer | Handling |
|---|---|---|
| Invalid JSON syntax | `apps/bloodgate` | `std.json.Bad` -> exit `2`, zero WAL created |
| Cycle / dangling dep / duplicate ID | `bloodgate.core` | `DagError` -> exit `3`, zero WAL created |
| Capability exceeds ceiling | `bloodgate.policy` | `PolicyError.Escalation` with exact offending task + cap -> exit `4`, zero WAL created |
| Torn final WAL frame after crash | `bloodgate.journal` | Truncate/ignore tail frame, emit warning, resume safely from last valid event |
| Corrupted interior WAL frame | `bloodgate.journal` | Hard fail `CorruptInteriorFrame { line, expected_crc, actual_crc }` -> exit `5` |
| Task handler error (retryable) | `bloodgate.runtime` | Recorded in WAL, deterministic backoff scheduled, never skips WAL write |
| Task handler error (exhausted) | `bloodgate.runtime` | `TaskFailed`, downstream dependents marked `Skipped(DepFailed)`, run terminates `Failed` |
| Unfinished `TaskStarted` at crash | `bloodgate.runtime` | On resume, idempotency key marks attempt `Interrupted` and schedules retry per policy |

## 7. Phase 2 Extension Path (Wasm Browser Demo)

Because `bloodgate.core` and `bloodgate.policy` declare `caps: []` and have zero OS imports:
* Both packages can be compiled directly with `blood build --target wasm32-unknown-unknown`.
* A thin static web UI can step through the real compiled Blood scheduler, toggle policy ceilings, inject simulated crashes, and watch `apply_event` fold the WAL live — mirroring the visual craft of `the-silicon-core` with real Blood execution.
