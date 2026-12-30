<div align="center">

# BloodGate

**A deterministic, capability-sandboxed DAG workflow engine written in Blood.**<br>
Compile-time capability ceilings, crash-recoverable append-only replay, and exhaustively model-checked state transitions — the userspace companion to [Kurogane](https://github.com/devpryan7792/kurogane).

[![CI](https://github.com/devpryan7792/bloodgate/actions/workflows/ci.yml/badge.svg)](https://github.com/devpryan7792/bloodgate/actions)
![Status](https://img.shields.io/badge/status-v0.1.0-brightgreen)
![Blood](https://img.shields.io/badge/Blood-v0.0.28-crimson)
![License](https://img.shields.io/badge/license-MIT-blue)

</div>

---

## Why BloodGate?

**Kurogane** enforces isolation at the **Linux kernel boundary** (read-only EROFS, Landlock LSM, Seccomp-BPF, decoupled Wayland `SCM_RIGHTS` proxy).

**BloodGate** enforces isolation at the **language and capability boundary** inside [Blood](https://github.com/anomalyco/blood) (`v0.0.28`):

* **Least-Privilege by Construction**: Every workflow task declares the exact host capabilities it requires (`Fs`, `Clock`, `Net`, `Process`, `Env`, `Stdio`, `Random`). Blood's `caps`, `Dep.caps`, `Grant`, and `needs`/`provide` system refuse ungranted authority at compile time and before execution.
* **Deterministic Replay**: Every nondeterministic input (clock ticks, RNG outputs, task outcomes, retry backoff timestamps) is captured inside an append-only Write-Ahead Log (WAL). Swapping `std.sys.Host` for `std.sys.MemFs` + `std.sys.Clock.Test` replays any failed run bit-for-bit.
* **Crash Recovery Without Duplicate Effects**: Idempotency keys and two-phase intent/commit records ensure interrupted tasks never double-commit side effects after a crash or torn tail record.
* **Model-Checked Core**: Blood's first-party `pkg/verify` library exhaustively explores finite workflow models (`Model<S, A>`) to prove *no cycles*, *no deadlocks*, *no double commits*, and *no capability escalation*.
* **Dual-Target Portfolio Demo (Phase 2)**: The pure `bloodgate.core` and `bloodgate.policy` packages compile to both native CLI and WebAssembly, enabling an interactive browser DAG/replay visualizer powered by the real Blood engine.

> **Pre-alpha notice:** Blood `v0.0.28` has no backwards-compatibility guarantee before 1.0. This project intentionally avoids unaudited `std.crypto`, BLAKE3, and TLS packages in favor of explicit capability checks, structural validation, and non-cryptographic checksums (CRC32-C) for WAL corruption detection.

---

## Architecture Snapshot

```text
  workflow.json (Untrusted DAG + Required Caps)
                 │
                 ▼
  ┌──────────────────────────────┐
  │       apps/bloodgate         │  CLI root (only package with Host cap)
  │  validate · plan · run ·     │  Wires provide { std.sys.Host } or fakes
  │  replay · inspect · version  │
  └──────────────┬───────────────┘
                 │
       ┌─────────┼──────────┬────────────────┐
       ▼         ▼          ▼                ▼
  ┌─────────┐ ┌────────┐ ┌─────────┐ ┌──────────────┐
  │  core   │ │ policy │ │ journal │ │   runtime    │
  │ [pure]  │ │ [pure] │ │  [Fs]   │ │ [Fs, Clock,  │
  │ DAG, IDs│ │ Ceiling│ │ Append- │ │  Random,     │
  │ States  │ │ checks │ │ only WAL│ │  Scheduler]  │
  │ Errors  │ │ Grant  │ │ CRC32-C │ │ Executor &   │
  │         │ │ diff   │ │ replay  │ │ deterministic│
  └────┬────┘ └────┬───┘ └────┬────┘ │ scheduler    │
       └───────────┴──────────┴─────►└──────┬───────┘
                                            ▼
                                  ┌──────────────────┐
                                  │ bloodgate.verify │  test-only pkg
                                  │ Model<S, A> BFS  │  (zero prod deps)
                                  │ Property shrinking│
                                  └──────────────────┘
```

---

## Documentation Map

Start in this order if you are implementing or onboarding:

| Document | Purpose |
|---|---|
| [AGENTS.md](AGENTS.md) | Operating manual for OpenCode + Blood `v0.0.28` (syntax rules, skill workflow, finish gates) |
| [docs/INTERN_GUIDE.md](docs/INTERN_GUIDE.md) | Step-by-step setup and Milestones `M0`–`M7` with copy-pasteable OpenCode prompts |
| [docs/BLOOD_COOKBOOK.md](docs/BLOOD_COOKBOOK.md) | Verified Blood `v0.0.28` copy-paste idioms (`needs`/`provide`, `MemFs`, `SecureMap`, `defer`) |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Workspace packages, dependency graph, capability boundaries, execution lifecycle |
| [docs/DESIGN.md](docs/DESIGN.md) | Exact Blood `v0.0.28` data structures, error enums, WAL record schema, state transitions |
| [docs/CAPABILITIES.md](docs/CAPABILITIES.md) | Security model: compile-time `caps`/`Grant` vs. workflow-level `Policy` ceilings & threat model |
| [docs/REPLAY_AND_WAL.md](docs/REPLAY_AND_WAL.md) | Append-only journal format, CRC32-C framing, torn-write recovery, deterministic replay rules |
| [docs/VERIFICATION.md](docs/VERIFICATION.md) | Formal `Model<S, A>` invariants, `verify.property` shrinking, `ReachTracker`, mutation tests |
| [docs/API_AND_CLI.md](docs/API_AND_CLI.md) | CLI verbs, flags, exit codes, `workflow.json` schema, sample workflows |
| [docs/TESTING_PLAN.md](docs/TESTING_PLAN.md) | Test pyramid, fault-injection matrix, CI gates, debugging tokens |
| [docs/DECISIONS.md](docs/DECISIONS.md) | Architecture Decision Records (`ADR-001` through `ADR-007`) |

---

## Quickstart (Current Environment)

Verify your installed Blood toolchain and OpenCode skill:

```bash
export PATH="$HOME/.blood/bin:$PATH"
blood --version
# Expected: blood 0.0.28 (...)

# Confirm the Blood skill is available to OpenCode
ls -la ~/.config/opencode/skills/blood/SKILL.md
```

Build, test, and run (see [docs/INTERN_GUIDE.md](docs/INTERN_GUIDE.md) for the milestone history):

```bash
blood check
blood test
blood lint
blood build apps/bloodgate -o build/bloodgate

./build/bloodgate validate examples/etl_minimal.json            # exit 0
./build/bloodgate validate examples/bad_cycle.json              # exit 3
./build/bloodgate validate examples/bad_escalation.json         # exit 4
./build/bloodgate plan examples/etl_minimal.json --policy examples/policy_strict.json
./build/bloodgate run examples/etl_minimal.json --wal run.wal --run-id run-01
./build/bloodgate replay examples/etl_minimal.json --wal run.wal
./build/bloodgate inspect run.wal
scripts/smoke.sh                                                # full exit-code matrix (0-6)
```

Sample `plan` output:

```text
workflow : etl_minimal (schema v1, 4 tasks)
policy   : strict_default (ceiling: [Clock])
order    :
  1. extract [caps: Clock] deps: - retry: 2
  2. transform_a [caps: none] deps: extract retry: 1
  3. transform_b [caps: none] deps: extract retry: 1
  4. emit [caps: Clock] deps: transform_a, transform_b retry: 3
status   : VALID
```

---

## Non-Goals (v1)

* **No OS-level sandboxing replacement**: BloodGate does not replace seccomp/Landlock/namespaces — that is **Kurogane**'s job. Running untrusted native binaries belongs in Kurogane or a microVM.
* **No distributed cluster consensus**: v1 is a single-node deterministic workflow engine. Multi-node replication is intentionally deferred.
* **No unaudited cryptography**: Do not use `std.crypto` or `BLAKE3` for security signatures in v1. WAL integrity uses CRC32-C solely to detect accidental corruption or truncated writes.
* **No YAML/TOML runtime in v1**: Workflow specs use `std.json` (`@derive(std.Json)`) to avoid extra third-party dependency surface during initial implementation.
