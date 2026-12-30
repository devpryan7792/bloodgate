# Formal Verification & Property Testing — BloodGate

`pkg/bloodgate.verify` uses Blood's first-party **`verify`** package (`blood pkg add verify --test`) to prove core invariants before relying on manual end-to-end tests.

Before writing tests in `M5`, inspect exact installed signatures with:
```bash
blood map --sig 'verify.*'
blood guide testing
```

---

## 1. Finite State-Machine Model (`Model<S, A>`)

Keep the model small and finite (3–4 tasks, max 2 attempts per task) so BFS exploration finishes with verdict **`.Proved`** (exhaustive, NOT merely `.Bounded` or `.Sampled`).

### Abstract State `S`
* `tasks`: fixed 3-node diamond DAG (`a -> b`, `a -> c`, `b,c -> d`)
* `states`: `Vec<AbstractTaskState>` (one per node: `Pending`, `Running(attempt)`, `Retrying(next_attempt)`, `Succeeded`, `Failed`, `Skipped`)
* `commits`: `Vec<u64>` (commit count per task — **must never exceed `1`**)
* `run_state`: `Created | Running | Succeeded | Failed`

### Abstract Actions `A`
* `Start(task_idx)` — legal when `Pending` (all deps `Succeeded`) or `Retrying`
* `Succeed(task_idx)` — legal when `Running`
* `Retry(task_idx)` — legal when `Running` and `attempt < max_attempts`
* `Fail(task_idx)` — legal when `Running` and `attempt >= max_attempts`
* `Crash(task_idx)` — legal when `Running` (simulates `TaskInterrupted`)
* `Skip(task_idx)` — legal when `Pending` and at least one dep is `Failed` or `Skipped`

### Exhaustive Invariants Checked at Every Reachable State

| # | Invariant | Formula |
|---|---|---|
| **P1** | **No Double Commit** | `∀ i: commits[i] <= 1` |
| **P2** | **Dependency Order** | `∀ i: states[i] ∈ {Running, Succeeded} ⇒ ∀ d ∈ deps(i): states[d] == Succeeded` |
| **P3** | **Terminal Stability** | Once `states[i] ∈ {Succeeded, Failed, Skipped}`, no transition modifies `states[i]` |
| **P4** | **Run Completion Honesty** | `run_state == Succeeded ⇒ ∀ i: states[i] == Succeeded` |
| **P5** | **Attempt Bound** | `∀ i: attempt(i) <= max_attempts(i)` |
| **P6** | **No Deadlock** | If `run_state == Running` and no task is `Running`, then at least one action (`Start` or `Skip`) is enabled |

### Anti-Vacuity (`verify.ReachTracker`)
A bug that disables an action can make a model check pass vacuously. Always register reach expectations:
* `rt.expect(.Sometimes, "diamond_succeeded")`
* `rt.expect(.Sometimes, "retry_then_succeed")`
* `rt.expect(.Sometimes, "crash_recovered_to_retry")`
* `rt.expect(.Sometimes, "failure_cascades_skip")`
* `rt.expect(.Always, "no_double_commit")`
* Call `rt.assert_all()` at the end of the test.

---

## 2. Shrinking Property Tests (`verify.property`)

Run at least 200 trials per property (`blood test --seed` / `--fuzz` for deeper sweeps):

| Property | Generator (`std.Tape`) | Assertion |
|---|---|---|
| **DAG soundness** | Random node count `1..=12`, random edge bitmask | If `build_dag` returns `Ok(dag)`, every edge `(u, v)` has `pos(u) < pos(v)` in `dag.topo_order` |
| **Cycle detection** | Random DAG + forced back-edge `(v, u)` where `pos(u) < pos(v)` | `build_dag` MUST return `.CycleDetected` |
| **Policy monotonicity** | Random `ceiling`, `declared_caps`, `task.caps` | `check_workflow` passes **iff** `task.caps ⊆ declared_caps ⊆ ceiling` for every task |
| **CRC32-C sensitivity** | Random non-empty byte slice + random single-bit flip | `crc32c(orig) != crc32c(flipped)` |
| **Codec round-trip** | Random valid `WalEvent` variants | `decode(encode(ev)) == ev` |
| **Torn-tail safety** | Valid encoded WAL with last `1..len` bytes sliced off | `open_or_recover` returns exact prefix (never drops an earlier valid frame, never panics) |
| **Replay determinism** | Random fault script (outcomes + crashes) | Live run snapshot == offline replay snapshot byte-for-byte |

---

## 3. Mutation Verification (`verify.breaks`)

To prove our model checker actually **catches** real bugs (zero verification theater!), include at least 3 intentional mutants in `mutation_tests.blood`:

1. **Mutant 1 (`drop_terminal_guard`):** Allows `TaskStarted` on an already-`Succeeded` task -> must be caught by **P1 (No Double Commit)**.
2. **Mutant 2 (`skip_dep_check`):** Allows starting downstream task `d` while `b` is still `Pending` -> must be caught by **P2 (Dependency Order)**.
3. **Mutant 3 (`off_by_one_retry`):** Allows `attempt == max_attempts + 1` -> must be caught by **P5 (Attempt Bound)**.

Each mutant runs through `verify.breaks(mutant, proof, .{}).assert_caught()`, confirming the verifier kills every single injected bug.

---

## 4. Reproducing & Debugging Failures

When `blood test` fails a property or seeded test, it prints a replay token (`bt1_...`):

```bash
# Re-run the exact shrunk failing input
blood test --replay bt1_<TOKEN>

# Inspect VM frames and last 256 events
blood test --trace bt1_<TOKEN>

# Sweep 500 seeds locally before opening a PR
blood test --seeds 0:500 pkg/bloodgate.verify
```

**Rule:** Never delete or weaken a failing assertion. First capture the `bt1_` token, write a minimal regression unit test in the corresponding `tests/` file, fix the root cause, then re-run the full gate.
