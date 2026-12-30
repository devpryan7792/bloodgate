# Replay & Write-Ahead Log (WAL) Specification

BloodGate achieves crash recovery and deterministic replay through an **append-only, checksummed, human-readable JSONL frame log**.

---

## 1. On-Disk Frame Format (v1)

Every event is persisted as one newline-terminated UTF-8 line (`\n`):

```text
BG1|<seq>|<crc32c_hex_8>|<json_payload>\n
```

Example:

```text
BG1|1|A41F90C2|{"RunCreated":{"seq":1,"run_id":"run-01","workflow_name":"etl","workflow_digest":"7B2E1140","policy_name":"strict_default","created_at_ms":1000}}
BG1|2|3D88C71A|{"TaskStarted":{"seq":2,"task_id":"extract","attempt":1,"idempotency_key":"run-01:extract:1","started_at_ms":1001}}
BG1|3|E9024B55|{"TaskSucceeded":{"seq":3,"task_id":"extract","attempt":1,"output_digest":"519CA004","finished_at_ms":1042}}
```

### Field Rules
* **Magic prefix:** Exact literal `BG1` (version 1). Any other prefix fails frame decoding.
* **`seq`:** Strictly monotonic `u64` starting at `1`. Gap, duplicate, or backward `seq` fails recovery (`SequenceGap { expected, got }`).
* **`crc32c_hex_8`:** 8 uppercase hex chars of **CRC32-C (Castagnoli, polynomial `0x82F63B78`)** computed over the UTF-8 bytes of `<json_payload>` only (NOT including the `BG1|seq|crc|` prefix or trailing `\n`).
* **`json_payload`:** Single-line JSON produced by `std.json.encode` on `WalEvent`. Must contain no raw `\n` characters.

### Why Textual JSONL Before Binary?
* Zero external codec deps in v1.
* An intern can open any `.wal` file in a terminal and immediately read every event.
* Still exercises real framing, checksum validation, sequence verification, and torn-tail truncation.
* A compact binary codec (`BG2`) is tracked as a future ADR once v1 passes all `pkg/verify` proofs.

---

## 2. CRC32-C Implementation Contract (`src/crc.blood`)

* Pure function: `pub fn crc32c(bytes: [u8]) -> u32` (zero `needs`, zero `fails`).
* Use the standard Castagnoli reflected polynomial `0x82F63B78`:
  * Init: `0xFFFFFFFF`
  * Final XOR: `0xFFFFFFFF`
* **Mandatory RFC/iSCSI test vector** (must pass in `crc_tests.blood`):
  * Input: `"123456789"` (ASCII bytes)
  * Expected: `0xE3069283`
* Helper: `pub fn crc32c_hex(bytes: [u8]) -> str` returns zero-padded 8-char uppercase hex (e.g., `"E3069283"`).

---

## 3. Torn-Write & Corruption Recovery Rules (`INV-7`)

When `open_or_recover(path)` reads a WAL file of length `N` bytes:

1. Split into lines while tracking exact byte offsets of each frame start.
2. **Case A — Empty file (`N == 0`):** Valid fresh journal. Return empty `Vec<WalEvent>`, `next_seq = 1`.
3. **Case B — Valid prefix + truncated final line (no trailing `\n` or bad magic/JSON/CRC on the LAST line only):**
   * Classify as **torn tail** (typical power-loss or `SIGKILL` mid-write).
   * Record `RecoveryWarning.TruncatedTail { offset, dropped_bytes }`.
   * Truncate file back to `offset` (last valid `\n` boundary) before appending new events.
4. **Case C — Corrupted interior line (bad magic, bad CRC, bad JSON, or bad `seq` followed by >= 1 subsequent line):**
   * Hard fail with `JournalError.CorruptInteriorFrame { line_no, offset, reason }`.
   * **Never** skip or truncate across an interior corruption — that would silently drop committed history.
5. **Case D — Missing `seq` continuity (`frame.seq != expected_seq`):**
   * Hard fail with `JournalError.SequenceMismatch { expected, got, line_no }`.
6. **Case E — Unfinished `TaskStarted` at end of log:**
   * Legal! Represents a crash between Intent (`TaskStarted`) and Outcome (`TaskSucceeded` / `TaskFailed`).
   * On resume, `runtime` immediately appends `TaskInterrupted { task_id, attempt, detected_at_ms }`:
     * If `attempt < task.retry.max_attempts`, schedules `TaskRetryScheduled`.
     * Else appends `TaskFailed { reason: "interrupted_exhausted" }`.

### Crash Window Matrix

| Crash Point | WAL Tail on Disk | Recovery Action | Duplicate Side Effect? |
|---|---|---|---|
| Before `TaskStarted` flush | No event for attempt | Task still `Pending` -> starts attempt `1` | No |
| Mid-write of `TaskStarted` | Torn final line | Tail truncated -> task starts cleanly at attempt `1` | No |
| After `TaskStarted`, before handler finishes | Valid `TaskStarted`, no outcome | Appends `TaskInterrupted` -> retries with new attempt # & new idempotency key | Handler sees idempotency key; downstream can dedupe |
| After handler succeeds, before `TaskSucceeded` flush | Valid `TaskStarted`, no outcome | Same as above — at-least-once delivery keyed by `idempotency_key` | Prevented by idempotency key |
| Mid-write of `TaskSucceeded` | Torn final line | Tail truncated -> treated as interrupted attempt | Prevented by idempotency key |
| After `TaskSucceeded` flush | Valid `TaskSucceeded` | Task is terminal `Succeeded` (`INV-4`) -> NEVER re-runs | **Never** |

---

## 4. Idempotency & Determinism Rules

* **Idempotency key format:** `"<run_id>:<task_id>:<attempt>"` (deterministic, human-readable).
* **Workflow drift guard:** `RunCreated.workflow_digest` stores the CRC32-C hex digest of the canonical `WorkflowSpec` JSON. Attempting to resume or replay a WAL against a **different** workflow fails immediately with `ReplayError.WorkflowDigestMismatch { wal_digest, spec_digest }`.
* **No hidden nondeterminism:**
  * Live runner calls `Clock.now()` and records `started_at_ms` / `finished_at_ms` / `ready_at_ms` into the event.
  * Offline replayer (`bloodgate replay`) **never** calls `TaskHandler.exec`, `Clock.now()`, or `Random`. It strictly parses, checksum-verifies, checks `seq`, validates `workflow_digest`, and left-folds `core.apply_event` from `RunCreated` to the final snapshot.
* **Equivalence theorem (tested in `runner_tests.blood`):**
  ```text
  snapshot_from_live_run == snapshot_from_offline_replay(wal_bytes)
  ```
  Every single field (`run_state`, every `task_state`, `seq`, digests, timestamps) must match identically.

---

## 5. Durability Note (Pre-Alpha Blood `std.sys.Fs`)

Verify available `fsync`/sync helpers via `blood map --sig 'std.sys.*'` during `M3`:
* If `std.sys.Fs` exposes `sync`/`flush`, call it after every `TaskStarted` and terminal event append.
* If `std.sys.Fs` lacks `fsync` in `v0.0.28`, log a clear note in `docs/DECISIONS.md` explaining that v1 guarantees **process-crash** atomicity (and torn-tail detection), while power-loss page-cache durability depends on adding an OS `fsync` binding later. Never silently claim power-loss durability without verifying the syscall.
