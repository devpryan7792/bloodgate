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
* **Status:** Open (resolve in `M1` & `M3`)
* **Context:** Two pre-alpha Blood `v0.0.28` details should be confirmed directly against the compiler rather than assumed:
  1. Exact wire encoding emitted by `@derive(std.Json)` for enums (`Cap`, `WalEvent`) — update `examples/*.json` in `M1` if needed.
  2. Whether `std.sys.Fs` exposes an `fsync`/sync primitive in `v0.0.28` — document process-crash vs. power-loss durability accurately in `M3`.
* **Decision:** Record verified results directly under this ADR when `M1` and `M3` complete.
