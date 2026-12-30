# Intern Implementation Guide — Zero to Shipped (BloodGate)

Welcome! This guide breaks the entire **BloodGate** build into **8 small, test-verified milestones (`M0`–`M7`)**. You do **not** need prior Blood experience — OpenCode has the official Blood `v0.0.28` skill pre-installed, and `AGENTS.md` is auto-loaded via `opencode.json`.

---

## 0. One-Time Environment Check (2 Minutes)

Run these commands from `~/code/bloodgate`:

```bash
# 1. Put Blood on PATH (add to ~/.bashrc or ~/.zshrc if you want it permanent)
export PATH="$HOME/.blood/bin:$PATH"

# 2. Verify compiler version matches workspace.blood
blood --version
# Expected: blood 0.0.28 (...)

# 3. Verify OpenCode and the Blood skill are installed
which opencode
ls -la ~/.config/opencode/skills/blood/SKILL.md

# 4. Read the 3 offline Blood guides once before M0 (takes ~5 min total)
blood guide effects
blood guide testing
blood guide packages
```

Start OpenCode inside the project directory:
```bash
cd ~/code/bloodgate
opencode
```

---

## How to Work Each Milestone

For **every** milestone:
1. Paste the **OpenCode prompt** from the milestone below.
2. Let OpenCode read the referenced doc section, inspect any `std` signature with `blood map --sig`, write **only** that milestone's files, and run `blood test`.
3. Do **not** move to the next milestone until the **Acceptance Gate** passes with zero errors and zero skipped checks.
4. Commit each milestone separately (`git commit -m "feat(core): ..."`).

---

## M0 — Workspace Scaffold & Capability Boundaries

* **Goal:** Create all 6 workspace member directories with explicit `caps`, uncomment them in `workspace.blood`, and confirm `blood check` + `blood test` pass on empty skeletons.
* **Read first:** [ARCHITECTURE.md §2](ARCHITECTURE.md), [CAPABILITIES.md §1](CAPABILITIES.md).
* **Files created:**
  * `pkg/bloodgate.core/package.blood` (`caps: []`)
  * `pkg/bloodgate.policy/package.blood` (`caps: []`)
  * `pkg/bloodgate.journal/package.blood` (`caps: [.Fs]`)
  * `pkg/bloodgate.runtime/package.blood` (`caps: [.Fs, .Clock, .Random, .Scheduler]`)
  * `pkg/bloodgate.verify/package.blood` (`caps: []`, `test_deps: [verify]`)
  * `apps/bloodgate/package.blood` (`caps: [.Fs, .Clock, .Random, .Scheduler, .Stdio, .Env]`)
* **OpenCode prompt:**
  > Read `AGENTS.md`, `docs/ARCHITECTURE.md` section 2, and `docs/CAPABILITIES.md` section 1. Implement Milestone M0: scaffold the 6 Blood workspace packages using exact Blood v0.0.28 `package.blood` syntax (explicit `caps` on every member), add `verify` via `blood pkg add verify --test` in `pkg/bloodgate.verify`, update `workspace.blood`, and run `blood check`.
* **Acceptance Gate:** `blood check` exits `0`. Every `package.blood` has an explicit `caps` list.

---

## M1 — `bloodgate.core`: IDs, Specs, Errors, DAG Validator & State Fold

* **Goal:** Implement pure domain types, arena-indexed Kahn's topological sort (`INV-1`), `TaskState`/`RunState` enums, and pure `apply_event` left-fold (`INV-4`, `INV-5`).
* **Read first:** [DESIGN.md §1](DESIGN.md), [ARCHITECTURE.md §3 & §5](ARCHITECTURE.md).
* **Files created:**
  * `pkg/bloodgate.core/src/{ids,errors,event,dag,state}.blood`
  * `pkg/bloodgate.core/tests/{dag_tests,state_tests}.blood`
* **Note:** Verify how `@derive(std.Json)` encodes `Cap` and `WalEvent` enums in `v0.0.28`. Update `examples/etl_minimal.json` only if Blood's JSON enum encoding differs, and record the exact wire shape in `docs/DECISIONS.md`.
* **OpenCode prompt:**
  > Read `docs/DESIGN.md` section 1 and `docs/ARCHITECTURE.md` sections 3 & 5. Implement Milestone M1 in `pkg/bloodgate.core` (keep `caps: []`, zero host imports). Use `std.SecureMap` for `id_to_idx`, index-arena DAG storage, and deterministic lexicographic Kahn's sort. Write unit tests in `dag_tests.blood` and `state_tests.blood` covering empty workflow, invalid ID, duplicate ID, self-dep, dangling dep, 2-node and 3-node cycles, diamond DAG, legal transitions, and illegal double-commit rejection. Run `blood test pkg/bloodgate.core` and `blood lint pkg/bloodgate.core`.
* **Acceptance Gate:** All `bloodgate.core` tests pass; `blood check` and `blood lint` pass cleanly.

---

## M2 — `bloodgate.policy`: Monotonic Capability Ceilings

* **Goal:** Implement `PolicySpec`, `PolicyError`, `strict_default()`, `check_workflow()` (`INV-2`), and `diff_caps()`.
* **Read first:** [DESIGN.md §2](DESIGN.md), [CAPABILITIES.md §2](CAPABILITIES.md).
* **Files created:**
  * `pkg/bloodgate.policy/src/{policy,check}.blood`
  * `pkg/bloodgate.policy/tests/policy_tests.blood`
* **OpenCode prompt:**
  > Read `docs/DESIGN.md` section 2 and `docs/CAPABILITIES.md` section 2. Implement Milestone M2 in `pkg/bloodgate.policy` (`caps: []`). Reuse `Cap` from `bloodgate.core`. Test valid workflows, workflow exceeding ceiling, task exceeding workflow `declared_caps`, denied task kind, `max_tasks`, and `max_attempts_per_task`. Run `blood test pkg/bloodgate.policy` and `blood lint pkg/bloodgate.policy`.
* **Acceptance Gate:** `blood test pkg/bloodgate.policy` passes; `blood lint` clean.

---

## M3 — `bloodgate.journal`: CRC32-C, Framing & Crash-Safe WAL

* **Goal:** Implement pure CRC32-C (`0xE3069283` vector), `BG1|seq|crc|json` codec, `WalStore` service (tested under `provide { std.sys.MemFs }`), and `open_or_recover` (`INV-7`).
* **Read first:** [REPLAY_AND_WAL.md](REPLAY_AND_WAL.md).
* **Files created:**
  * `pkg/bloodgate.journal/src/{crc,codec,store,replay}.blood`
  * `pkg/bloodgate.journal/tests/{crc_tests,codec_tests,replay_tests}.blood`
* **Note:** Check `blood map --sig 'std.sys.Fs.*'` for `sync`/`flush` support and document what you find in `docs/DECISIONS.md`.
* **OpenCode prompt:**
  > Read `docs/REPLAY_AND_WAL.md`. Implement Milestone M3 in `pkg/bloodgate.journal` (`caps: [.Fs]`). First verify `crc32c("123456789") == 0xE3069283`. Implement `BG1|seq|crc|json` encode/decode, `WalStore` service over `std.sys.Fs`, and `open_or_recover` handling empty files, torn final frames (truncate + warning), interior corruption (hard error), and sequence gaps (hard error). Test everything deterministically using `provide { std.sys.MemFs }`. Run `blood test pkg/bloodgate.journal` and `blood lint pkg/bloodgate.journal`.
* **Acceptance Gate:** RFC CRC vector passes; torn-tail test recovers prefix cleanly; interior corruption fails loudly.

---

## M4 — `bloodgate.runtime`: Deterministic Runner, Retry & Offline Replay

* **Goal:** Implement `TaskHandler` service (`Builtin` + `Scripted` test layer), overflow-safe exponential backoff, write-ahead intent loop (`INV-3`), crash recovery (`TaskInterrupted`), and zero-handler offline `replay_wal()`.
* **Read first:** [DESIGN.md §3 & §4](DESIGN.md), [ARCHITECTURE.md §4](ARCHITECTURE.md), [REPLAY_AND_WAL.md §3 & §4](REPLAY_AND_WAL.md).
* **Files created:**
  * `pkg/bloodgate.runtime/src/{handler,retry,runner,replayer}.blood`
  * `pkg/bloodgate.runtime/tests/{runner_tests,crash_tests}.blood`
* **OpenCode prompt:**
  > Read `docs/DESIGN.md` sections 3-4, `docs/ARCHITECTURE.md` section 4, and `docs/REPLAY_AND_WAL.md` sections 3-4. Implement Milestone M4 in `pkg/bloodgate.runtime`. Use `std.sys.Clock.Test` and `std.sys.MemFs` in tests so zero real wall-clock or disk is needed. Prove live snapshot == offline replay snapshot for: happy diamond DAG, `fail_once` retry, `always_fail` skip cascade, and simulated crash after `TaskStarted`. Run `blood test pkg/bloodgate.runtime` and `blood lint pkg/bloodgate.runtime`.
* **Acceptance Gate:** Live-vs-replay equivalence tests pass deterministically across seeds.

---

## M5 — `bloodgate.verify`: Model Checking, Properties & Mutants

* **Goal:** Exhaustively prove `P1`–`P6` on a finite diamond workflow via `pkg/verify`, run 200+ trial shrinking properties, verify anti-vacuity with `ReachTracker`, and prove all 3 mutants are caught by `verify.breaks()`.
* **Read first:** [VERIFICATION.md](VERIFICATION.md).
* **Files created:**
  * `pkg/bloodgate.verify/tests/{model_tests,property_tests,mutation_tests}.blood`
* **OpenCode prompt:**
  > Read `docs/VERIFICATION.md` and run `blood map --sig 'verify.*'` first to confirm exact v0.0.28 signatures. Implement Milestone M5 in `pkg/bloodgate.verify`: `Model<S, A>` proving P1-P6 with `.Proved` verdict and `ReachTracker` expectations, all 7 shrinking property tests (200 trials each), and the 3 `verify.breaks` mutation tests. Run `blood test pkg/bloodgate.verify`.
* **Acceptance Gate:** Model check verdict is `.Proved` (not `.Bounded`/`.Sampled`), `ReachTracker.assert_all()` passes, all 3 mutants killed.

---

## M6 — `apps/bloodgate`: CLI & End-to-End Smoke Verification

* **Goal:** Build the `bloodgate` CLI binary (`validate`, `plan`, `run`, `replay`, `inspect`, `version`) with exact exit codes `0`–`6` and `--json` support.
* **Read first:** [API_AND_CLI.md](API_AND_CLI.md).
* **Files created:**
  * `apps/bloodgate/src/{main,commands,format}.blood`
* **OpenCode prompt:**
  > Read `docs/API_AND_CLI.md` and check `blood map --sig 'cli.*'` first. Implement Milestone M6 in `apps/bloodgate` (only package allowed to `provide { std.sys.Host }`). Support all 6 verbs, `--policy`, `--wal`, `--run-id`, `--json`, and exact exit codes 0-6. Build with `blood build apps/bloodgate -o build/bloodgate` and smoke-test against every file in `examples/`.
* **Acceptance Gate:**
  * `bloodgate validate examples/etl_minimal.json` -> exit `0`
  * `bloodgate validate examples/bad_cycle.json` -> exit `3`
  * `bloodgate validate examples/bad_escalation.json` -> exit `4`
  * `bloodgate run` + `bloodgate replay` + `bloodgate inspect` all exit `0` and agree on final state.

---

## M7 — Portfolio Polish & Optional Phase 2

* Update root `README.md` status badge from `blueprint` to `v0.1.0`, add real CLI terminal output, benchmark numbers (`blood bench` / `blood profile --alloc`), and a CI workflow (`.github/workflows/ci.yml`).
* Run final full gate: `blood check && blood test && blood lint && blood build apps/bloodgate -o build/bloodgate`.
* **Optional Phase 2:** Compile `bloodgate.core` + `bloodgate.policy` to `wasm32-unknown-unknown` and build an interactive browser DAG/replay visualizer.

---

## Common Intern Pitfalls (Save Yourself an Hour)

* **Error mentions `service_wiring`:** You tried to `provide` a host capability in a helper or test without `caps` allowing it. Only `apps/bloodgate` calls `provide { std.sys.Host }`.
* **Error mentions `callee_facts`:** Don't read 20 cascaded errors — scroll up and fix the **first** error only.
* **Don't hand-roll JSON:** Use `@derive(std.Json)` + `std.json.encode` / `decode`.
* **Don't write `let mut`:** Plain `let` is reassignable in Blood; use `mut` only on function/method arguments (`f(mut x)`).
* **Stuck on a test?** Run `blood test --replay <TOKEN>` and `blood test --trace <TOKEN>`.
