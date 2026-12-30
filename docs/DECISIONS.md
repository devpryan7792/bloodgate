# Architecture Decision Records (ADRs)

Record every major design choice and trade-off here. Add a new ADR whenever you deviate from `DESIGN.md` or add a dependency.

---

## ADR-001: Build BloodGate in Blood `v0.0.28` Instead of Rust
* **Status:** Accepted
* **Context:** The portfolio already contains deep Rust Linux systems projects (`kurogane`, `chronodb`, `cerberus-mem`, `memsentry`, `polarhid`). We want a complementary userspace capability-sandboxing engine that showcases a distinct paradigm.
* **Decision:** Use **Blood `v0.0.28`** (`anomalyco/blood`), exploiting `caps`/`Dep.caps`/`Grant`, `needs`/`provide` deterministic faking, `pkg/verify` model checking, and native+Wasm dual targeting.
* **Consequences:** Pre-alpha toolchain risk (breaking changes before 1.0). Mitigated by pinning `toolchain: "0.0.28"` in `workspace.blood` and isolating all host access to `apps/bloodgate`.

## ADR-002: Explicit `caps` on Every Workspace Member
* **Status:** Accepted
* **Context:** In Blood `v0.0.28`, omitting `caps` in a local `package.blood` silently allows **all** host capabilities — even if a caller specifies `Dep.caps: []`.
* **Decision:** Require explicit `caps` on all 6 workspace members (`[]` for `core`, `policy`, and `verify`).
* **Consequences:** Compiler enforces true least-privilege boundaries; accidental host imports fail `blood check` immediately.

## ADR-003: Arena-Indexed DAG Over Recursive Enums
* **Status:** Accepted
* **Context:** In Blood `v0.0.28`, `match move` on implicitly recursive enums can trigger deep tail cloning, and recursive references complicate serialization.
* **Decision:** Store workflows as flat `Vec<TaskNode>` + `Vec<Vec<u64>>` adjacency lists indexed by `u64`, with `std.SecureMap<str, u64>` for untrusted JSON keys.
* **Consequences:** `O(V + E)` cycle checking, deterministic lexicographic tie-breaking, HashDoS-safe lookup, Wasm-friendly layout.

## ADR-004: Textual JSONL Frame WAL (`BG1`) for v1
* **Status:** Accepted
* **Context:** Binary WAL codecs add debugging friction for new contributors while proving the same invariants (framing, CRC32-C, sequence continuity, torn-tail truncation).
* **Decision:** Use `BG1|<seq>|<crc32c_hex_8>|<json_payload>\n` encoded with `std.json`. Defer binary `BG2` codec until v1 passes all `pkg/verify` proofs.
* **Consequences:** Slightly larger `.wal` files on disk; dramatically easier manual inspection and intern onboarding.

## ADR-005: Exclude Unaudited Crypto & TLS in v1
* **Status:** Accepted
* **Context:** Blood `v0.0.28` explicitly flags `std.crypto`, `BLAKE3`, and TLS packages as early pre-alpha and unaudited ("not for production").
* **Decision:** Use CRC32-C (Castagnoli) solely for accidental corruption and truncated-write detection. Do **not** claim cryptographic tamper resistance or workflow signing in v1.
* **Consequences:** Honest security posture; zero unaudited cryptographic dependencies.

## ADR-006: Safe Deterministic Built-in Task Handlers (No `.Process` / `.Net` in v1)
* **Status:** Accepted
* **Context:** Spawning arbitrary shell commands expands attack surface and breaks deterministic replay across machines.
* **Decision:** Limit v1 `bloodgate.runtime` to `caps: [.Fs, .Clock, .Random, .Scheduler]` with deterministic built-in handlers (`noop`, `transform`, `emit`, `fail_once`, `always_fail`). Delegate OS-level execution of untrusted binaries to **Kurogane** (or a future opt-in v2 adapter).
* **Consequences:** Every run is 100% reproducible across Linux/macOS/CI; zero subprocess security holes in v1.

## ADR-007: Verify `std.Json` Enum Shape & `Fs.sync` Support During Implementation
* **Status:** Accepted (resolved in M1 & M3)
* **Context:** Two pre-alpha Blood `v0.0.28` details should be confirmed directly against the compiler rather than assumed:
  1. Exact wire encoding emitted by `@derive(std.Json)` for enums (`Cap`, `WalEvent`) — update `examples/*.json` in `M1` if needed.
  2. Whether `std.sys.Fs` exposes an `fsync`/sync primitive in `v0.0.28` — document process-crash vs. power-loss durability accurately in `M3`.
* **Decision:** Record verified results directly under this ADR when `M1` and `M3` complete.
* **Resolution (verified by probe programs against the real compiler):**
  1. `@derive(std.Json)` encodes unit variants as bare strings (`"Clock"`) and struct variants as `{"Variant": { ...fields }}` — exactly the shapes already used in `examples/*.json` and `REPLAY_AND_WAL.md`. No example changes were needed.
  2. `std.sys.Fs` exposes `sync(fd, std.os.SyncMode.Stable)` (Linux `fsync`) and durable atomic `write` (temp file + fsync + rename). WAL appends therefore `fsync` after every frame (power-loss durable, INV-3), and torn-tail truncation rewrites via the durable atomic write.

## ADR-008: Linear Arena Lookup Instead of `std.SecureMap` in `bloodgate.core`
* **Status:** Accepted (M1)
* **Context:** `DESIGN.md`/`ARCHITECTURE.md` prescribe `std.SecureMap<str, u64>` for `id_to_idx`. Verified against v0.0.28: `std.SecureMap.new` has signature `needs { std.sys.Random } fails { std.sys.IoError }`, which would force `.Random` into the pure `caps: []` core package and break its zero-host-access boundary. `SecureMap.with_key(SipKey.from_bytes(...))` is pure but uses a fixed, source-visible key, defeating the HashDoS resistance that motivated `SecureMap`.
* **Decision:** `Dag` stores tasks in a flat arena `Vec<TaskSpec>` and resolves ids by linear scan (`task_index`). No hash map is consulted at all, so there is no hash-flooding surface; lookup is O(V), validation O(V + E) for the bounded workflows the policy gate admits (default `max_tasks = 128`).
* **Consequences:** Strictly worse asymptotics for very large specs validated without a policy gate (quadratic in task count). Acceptable for v1; revisit if `max_tasks` defaults grow. `bloodgate.core` stays pure and Wasm-ready.

## ADR-009: Plain Functions Over `std.sys` Services Instead of Custom Service Layers
* **Status:** Accepted (M3/M4)
* **Context:** `DESIGN.md` sketches custom `WalStore` and `TaskHandler` services with production/test layers. In v0.0.28 a custom service needs trait + layer definitions per implementation, multiplying boilerplate for two implementations each (Fs/MemFs, Builtin/Scripted).
* **Decision:** Implement the same boundaries as plain functions with narrow `needs` rows: `bloodgate.journal` functions take `needs { std.sys.Fs }` (tests provide `std.sys.MemFs`), the runner takes `needs { std.sys.Fs, std.sys.Clock }`, and task execution is the pure `exec_task` dispatch over the built-in kinds. Capability enforcement is identical — the compiler still refuses any package whose `caps` do not cover its `needs`.
* **Consequences:** Less abstraction, same least-privilege guarantees. Swapping in a user-defined handler service later (v2) does not change the WAL or snapshot contracts.

## ADR-010: Virtual-Time Retry Stepping Instead of Sleeping
* **Status:** Accepted (M4)
* **Context:** With `std.sys.Clock.Fixed` (all-zero) or a real host clock, a runner that sleeps until `ready_at_ms` either busy-loops forever (fixed clock never advances) or makes live runs take wall-clock backoff time, breaking test determinism/speed.
* **Decision:** The runner maintains a virtual clock starting at `Clock.now()` (converted ns→ms). When no task is ready but retries are pending, virtual time fast-forwards to the earliest `ready_at_ms` and records it in the next events. No sleeping occurs in v1.
* **Consequences:** Runs are instantaneous and bit-for-bit reproducible under any clock layer; `ready_at_ms` semantics are preserved exactly, so a future sleeping mode can reuse the same WAL records.

## ADR-011: Manual CLI Argument Parsing Instead of `@derive(cli.Command)`
* **Status:** Accepted (M6)
* **Context:** `API_AND_CLI.md` suggests `@derive(cli.Command)`. The derive attribute surface for subcommands/flags in v0.0.28 was not verified, and the CLI contract that matters is the stable verb surface plus exact exit codes 0–6.
* **Decision:** Parse argv manually in `apps/bloodgate` (`parse_args`), dispatch on the verb, and map every failure class to its documented exit code in the command helpers. Output formatting (human and `--json`) lives in `format.blood`.
* **Consequences:** Full control over exit codes and JSON error shapes; ~150 lines of parser code instead of derive machinery. Migrating to `cli.Command` later is a local change to `main.blood`/`commands.blood`.
