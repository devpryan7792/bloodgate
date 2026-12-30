# Detailed Design Specification — BloodGate

This document defines the exact data types, error enums, function signatures, and algorithms in **Blood `v0.0.28`**. All snippets follow verified `v0.0.28` syntax (`pub`/`priv`, no trailing `;`, leading-dot variants, `needs`/`fails` after `-> U`).

---

## 1. `bloodgate.core` (`caps: []`)

### 1.1 Capability & Identifier Types (`src/ids.blood`)

```blood
namespace bloodgate.core

/// Stable string identifier for a workflow or task.
/// Must match: [a-z][a-z0-9_-]{0,63}
pub fn validate_id(id: str) -> () fails { CoreError } {
    if id.is_empty() || id.len() > 64 {
        fail .InvalidId { id: id.clone(), reason: "length must be 1..=64" }
    }
    let first = id.byte(0)
    if first < 97 || first > 122 {
        fail .InvalidId { id: id.clone(), reason: "must start with lowercase ASCII letter" }
    }
    for i in 1..id.len() {
        let b = id.byte(i)
        let ok = (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 95 || b == 45
        if !ok {
            fail .InvalidId { id: id.clone(), reason: "allowed chars: a-z, 0-9, _, -" }
        }
    }
}

/// Canonical capability identifiers aligned with Blood's package `caps`.
@derive(Copy, Eq, Hash, Show, std.Json)
pub enum Cap {
    Fs
    Net
    Process
    Env
    Stdio
    Tty
    Clock
    Random
    Db
    Scheduler
}

/// Canonical idempotency key for a single task attempt.
/// Format: "<run_id>:<task_id>:<attempt>"
pub fn make_idempotency_key(run_id: str, task_id: str, attempt: u64) -> str {
    "$run_id:$task_id:$attempt"
}
```

> **Note:** Check `std.Json` enum representation with `blood test` in `M1`. If `std.json` expects string names or tagged objects, verify and document the exact wire shape in `examples/`.

### 1.2 Error Types (`src/errors.blood`)

```blood
namespace bloodgate.core

@derive(Show)
pub enum CoreError {
    InvalidId { id: str, reason: str }
    EmptyWorkflow
    DuplicateTaskId { task_id: str }
    DanglingDep { task_id: str, missing_dep: str }
    SelfDependency { task_id: str }
    CycleDetected { participants: Vec<str> }
    InvalidRetryPolicy { task_id: str, reason: str }
    InvalidTransition { task_id: str, from: str, event: str }
    UnknownTask { task_id: str }
    SchemaVersionMismatch { got: u64, want: u64 }
}
```

Every error carries structured context so CLI messages can pinpoint the exact offending task ID without string-parsing.

### 1.3 Workflow Specification (`src/event.blood`)

```blood
namespace bloodgate.core

pub const SCHEMA_VERSION: u64 = 1

@derive(Copy, Eq, Show, std.Json)
pub struct RetrySpec {
    pub max_attempts: u64     // >= 1 (1 = no retries)
    pub base_delay_ms: u64    // >= 0
    pub max_delay_ms: u64     // >= base_delay_ms
}

@derive(Eq, Show, std.Json)
pub struct TaskSpec {
    pub id: str
    pub kind: str                     // e.g., "transform", "fetch", "emit", "noop"
    pub deps: Vec<str>                // upstream task IDs
    pub caps: Vec<Cap>                // required host capabilities
    pub retry: RetrySpec
    pub timeout_ms: u64               // 0 = disabled in v1
    pub payload: str                  // opaque deterministic config string
}

@derive(Eq, Show, std.Json)
pub struct WorkflowSpec {
    pub schema_version: u64
    pub name: str
    pub declared_caps: Vec<Cap>       // workflow-level capability envelope
    pub tasks: Vec<TaskSpec>
}
```

### 1.4 Task & Run States (`src/state.blood`)

Using enums instead of boolean flags eliminates impossible states (`blood guide style`):

```blood
namespace bloodgate.core

@derive(Copy, Eq, Show, std.Json)
pub enum TaskState {
    Pending
    Running { attempt: u64, started_at_ms: u64 }
    Retrying { next_attempt: u64, ready_at_ms: u64 }
    Succeeded { attempt: u64, finished_at_ms: u64 }
    Failed { attempt: u64, finished_at_ms: u64 }
    Skipped
}

@derive(Copy, Eq, Show, std.Json)
pub enum RunState {
    Created
    Running
    Succeeded { finished_at_ms: u64 }
    Failed { finished_at_ms: u64 }
}
```

#### Legal Task State Transition Table

| From State | Event | To State | Guard |
|---|---|---|---|
| `Pending` | `TaskStarted` | `Running` | `attempt == 1` AND all deps `Succeeded` |
| `Retrying { next_attempt }` | `TaskStarted` | `Running` | `attempt == next_attempt` AND `now_ms >= ready_at_ms` |
| `Running { attempt }` | `TaskSucceeded` | `Succeeded` | `event.attempt == attempt` |
| `Running { attempt }` | `TaskRetryScheduled` | `Retrying` | `event.attempt == attempt` AND `attempt < max_attempts` |
| `Running { attempt }` | `TaskFailed` | `Failed` | `event.attempt == attempt` AND `attempt >= max_attempts` |
| `Running { attempt }` | `TaskInterrupted` | `Retrying` or `Failed` | Crash recovery of unfinished attempt |
| `Pending` | `TaskSkipped` | `Skipped` | At least one dep is `Failed` or `Skipped` |
| `Succeeded` | *any task event* | **ERROR** | `INV-4`: terminal, never mutates |
| `Failed` | *any task event* | **ERROR** | Terminal, never mutates |
| `Skipped` | *any task event* | **ERROR** | Terminal, never mutates |

### 1.5 Write-Ahead Log Event Enum (`src/event.blood`)

```blood
namespace bloodgate.core

@derive(Eq, Show, std.Json)
pub enum WalEvent {
    RunCreated {
        seq: u64
        run_id: str
        workflow_name: str
        workflow_digest: str     // hex CRC32-C of canonical WorkflowSpec JSON
        policy_name: str
        created_at_ms: u64
    }
    TaskStarted {
        seq: u64
        task_id: str
        attempt: u64
        idempotency_key: str
        started_at_ms: u64
    }
    TaskSucceeded {
        seq: u64
        task_id: str
        attempt: u64
        output_digest: str       // hex CRC32-C of task output bytes
        finished_at_ms: u64
    }
    TaskRetryScheduled {
        seq: u64
        task_id: str
        attempt: u64
        next_attempt: u64
        ready_at_ms: u64
        reason: str
    }
    TaskInterrupted {
        seq: u64
        task_id: str
        attempt: u64
        detected_at_ms: u64
    }
    TaskFailed {
        seq: u64
        task_id: str
        attempt: u64
        reason: str
        finished_at_ms: u64
    }
    TaskSkipped {
        seq: u64
        task_id: str
        cause_task_id: str
    }
    RunCompleted {
        seq: u64
        finished_at_ms: u64
    }
    RunFailed {
        seq: u64
        failed_task_id: str
        finished_at_ms: u64
    }
}
```

### 1.6 DAG Validation Algorithm (`src/dag.blood`)

`build_dag(spec: WorkflowSpec) -> Dag fails { CoreError }`:

1. Verify `spec.schema_version == SCHEMA_VERSION`, else `fail .SchemaVersionMismatch`.
2. Verify `!spec.tasks.is_empty()`, else `fail .EmptyWorkflow`.
3. Validate every `task.id` with `validate_id`. Insert into `id_to_idx: std.SecureMap<str, u64>`; duplicate fails `.DuplicateTaskId`.
4. Validate every `task.retry`: `max_attempts >= 1` and `max_delay_ms >= base_delay_ms`, else `.InvalidRetryPolicy`.
5. For each task `u`:
   * For each dep string `d` in `u.deps`:
     * Look up `d` in `id_to_idx`; missing fails `.DanglingDep`.
     * If `d_idx == u_idx`, fail `.SelfDependency`.
     * Deduplicate repeated deps per task (so `indegree` matches unique edges).
     * Append `u_idx` to `edges_out[d_idx]` and increment `indegree[u_idx]`.
6. Run **deterministic Kahn's algorithm**:
   * Seed ready list with all indices where `indegree[i] == 0`.
   * Repeatedly pick the ready node with the **lexicographically smallest `TaskId`**, pop it, append to `topo_order`, decrement `indegree` of its outgoing neighbors, push newly zero-indegree nodes.
7. If `topo_order.len() != spec.tasks.len()`, collect all remaining nodes with `indegree > 0` sorted by `TaskId` and `fail .CycleDetected { participants }`.

---

## 2. `bloodgate.policy` (`caps: []`)

* `PolicySpec`:
  * `name: str`
  * `ceiling: Vec<Cap>` (global max capabilities allowed)
  * `denied_task_kinds: Vec<str>` (optional blocklist, e.g. `["shell"]`)
  * `max_tasks: u64` (`0` = unlimited)
  * `max_attempts_per_task: u64` (`0` = unlimited)
* `check_workflow(spec: WorkflowSpec, policy: PolicySpec) -> () fails { PolicyError }`:
  1. Check `max_tasks` if `> 0`.
  2. Check every cap in `spec.declared_caps` is in `policy.ceiling` (else `.WorkflowExceedsCeiling { cap }`).
  3. For every task `t`:
     * Check `t.kind` not in `policy.denied_task_kinds`.
     * Check `t.retry.max_attempts <= policy.max_attempts_per_task` (if `> 0`).
     * Check every cap in `t.caps` is in `spec.declared_caps` (else `.TaskExceedsWorkflow { task_id, cap }`).
     * Check every cap in `t.caps` is in `policy.ceiling` (defense-in-depth).
* `diff_caps(required: [Cap], allowed: [Cap]) -> Vec<Cap>` returns sorted missing caps with zero duplicates.

---

## 3. Retry & Backoff Formula (`bloodgate.runtime/src/retry.blood`)

Deterministic exponential backoff with bounded optional jitter (drawn from `std.rand.Random` and recorded directly in `TaskRetryScheduled.ready_at_ms`):

```text
raw_delay  = min(base_delay_ms * 2^(attempt - 1), max_delay_ms)
jitter     = if raw_delay == 0 { 0 } else { rand_u64 % (raw_delay / 4 + 1) }
delay_ms   = min(raw_delay + jitter, max_delay_ms)
ready_at   = now_ms + delay_ms
```

Because `ready_at_ms` is written to the WAL, **replay never needs to recompute jitter**.
Overflow guard: cap exponent shift at `min(attempt - 1, 30)` so `2^k` never wraps `u64`.

---

## 4. Service Interfaces Summary

| Service | Package | Operations | Production Layer | Test Layer |
|---|---|---|---|---|
| `WalStore` | `bloodgate.journal` | `read_all() -> str`, `append(line: str)`, `truncate_to(bytes: u64)` | `WalStore.Fs` (`needs { std.sys.Fs }`) | `WalStore.Mem` (`needs { std.sys.Fs }` over `MemFs`) |
| `TaskHandler` | `bloodgate.runtime` | `exec(task: TaskSpec, key: str) -> str fails { TaskError }` | `TaskHandler.Builtin` | `TaskHandler.Scripted` (returns canned outcomes/failures by `(task_id, attempt)`) |
| `std.sys.Clock` | `std` | `now()` | `Host` | `Clock.Fixed` / `Clock.Test` |
| `std.sys.Fs` | `std` | `read`, `write`, `open` | `Host` | `std.sys.MemFs` |

---

## 5. Naming & Coding Rules

* Match `blood guide naming`: `PolicyError` (not `PolicyErr`), `from_json`, `to_json`, `as_str`, `is_terminal`.
* Use `pub` for cross-package APIs, `priv` for module internals.
* Every public enum/struct gets a `///` doc comment summarizing its invariant.
* Keep files under ~250 lines; split into subfolders once three or more `x_*` siblings exist.
