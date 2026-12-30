# Capability & Security Model — BloodGate

BloodGate applies **defense in depth across two distinct layers**:

1. **Compile-time Blood capabilities** (`caps`, `Dep.caps`, `Grant`, `needs`/`provide`) — enforced by the Blood `v0.0.28` compiler itself.
2. **Workflow-level policy ceilings** (`bloodgate.policy`) — enforced before any task executes or any WAL file is opened.

---

## 1. Layer 1 — Compile-Time Package Capabilities

In Blood `v0.0.28`, omitting `caps` in a local `package.blood` silently grants **all** host capabilities. Therefore, every workspace member in BloodGate **must** declare `caps` explicitly:

```blood
// pkg/bloodgate.core/package.blood
Package {
    name: "bloodgate.core"
    caps: []
    deps: []
}

// pkg/bloodgate.policy/package.blood
Package {
    name: "bloodgate.policy"
    caps: []
    deps: [Dep { name: "bloodgate.core" }]
}

// pkg/bloodgate.journal/package.blood
Package {
    name: "bloodgate.journal"
    caps: [.Fs]
    test_caps: [.Fs, .Env]
    deps: [Dep { name: "bloodgate.core" }]
}

// pkg/bloodgate.runtime/package.blood
Package {
    name: "bloodgate.runtime"
    caps: [.Fs, .Clock, .Random, .Scheduler]
    test_caps: [.Fs, .Clock, .Random, .Scheduler, .Env]
    deps: [
        Dep { name: "bloodgate.core" }
        Dep { name: "bloodgate.policy" }
        Dep { name: "bloodgate.journal", caps: [.Fs] }
    ]
}

// pkg/bloodgate.verify/package.blood
Package {
    name: "bloodgate.verify"
    caps: []
    test_caps: [.Clock, .Fs]
    test_deps: [
        Dep { name: "verify", source: .Blood }
        Dep { name: "bloodgate.core" }
        Dep { name: "bloodgate.policy" }
        Dep { name: "bloodgate.journal", caps: [.Fs] }
    ]
}

// apps/bloodgate/package.blood
Package {
    name: "bloodgate"
    entry: "bloodgate.main"
    caps: [.Fs, .Clock, .Random, .Scheduler, .Stdio, .Env]
    deps: [
        Dep { name: "bloodgate.core" }
        Dep { name: "bloodgate.policy" }
        Dep { name: "bloodgate.journal", caps: [.Fs] }
        Dep { name: "bloodgate.runtime", caps: [.Fs, .Clock, .Random, .Scheduler] }
    ]
}
```

### What the Compiler Guarantees
* `bloodgate.core` and `bloodgate.policy` **cannot** open files, touch clocks, read env vars, spawn processes, or open sockets. Any accidental import fails `blood check`.
* `bloodgate.journal` **cannot** read the system clock, access the network, or spawn processes — it can only touch `std.sys.Fs`.
* `bloodgate.runtime` **cannot** spawn subprocesses (`.Process`) or open network sockets (`.Net`) in v1.
* `apps/bloodgate` is the single composition root allowed to call `provide { std.sys.Host }`.

> **Important Blood rule:** Both the caller's `caps` AND the dependency's `Dep.caps` must cover what the dependency declares and passes on. And `caps` does **not** block a caller from explicitly passing a `needs` service from outside — keep `needs` lists narrow on every function.

---

## 2. Layer 2 — Workflow Policy Ceilings (`INV-2`)

Even if the CLI holds `[.Fs, .Clock, .Random, .Scheduler, .Stdio, .Env]`, an untrusted `workflow.json` is constrained by a `PolicySpec` loaded from a trusted `policy.json` (or built-in strict default):

```text
  PolicySpec.ceiling          (operator maximum — e.g. [Clock, Fs])
          ▲
          │  must be ⊇
  WorkflowSpec.declared_caps  (author envelope  — e.g. [Clock])
          ▲
          │  must be ⊇
  TaskSpec.caps               (per-task request — e.g. [Clock])
```

### Default Strict Policy (`strict_default`)
When `--policy` is omitted on `validate` or `run`:
* `ceiling`: `[Clock]` (read-only time only — no `Fs`, `Net`, `Process`, `Env`, `Stdio`, `Tty`, `Random`, `Db`, `Scheduler`)
* `denied_task_kinds`: `["shell", "exec", "net_raw"]`
* `max_tasks`: `128`
* `max_attempts_per_task`: `5`

This ensures running an unknown workflow file without an explicit policy **cannot** escalate to arbitrary capabilities.

### Policy Error Variants

```blood
@derive(Show)
pub enum PolicyError {
    WorkflowExceedsCeiling { cap: Cap, policy_name: str }
    TaskExceedsWorkflow { task_id: str, cap: Cap }
    TaskExceedsCeiling { task_id: str, cap: Cap, policy_name: str }
    DeniedTaskKind { task_id: str, kind: str }
    TooManyTasks { got: u64, max: u64 }
    TooManyAttempts { task_id: str, got: u64, max: u64 }
}
```

### Ordering Rule
Policy evaluation runs **after** `core.build_dag(spec)` succeeds and **before** `journal.open_or_recover` touches disk. A denied workflow creates **zero** files and executes **zero** task handlers.

---

## 3. Threat Model & Trust Boundaries

| Threat | In Scope? | Mitigation |
|---|---|---|
| Malicious workflow JSON requesting `Net` or `Process` | **Yes** | Rejected by `policy.check_workflow` (exit `4`) |
| Task requesting cap omitted from workflow `declared_caps` | **Yes** | Rejected by `INV-2` (`TaskExceedsWorkflow`) |
| Huge workflow JSON / HashDoS via crafted task IDs | **Yes** | `std.SecureMap` for `id_to_idx`, `max_tasks` limit, ID length `<= 64` |
| Dependency graph bomb (cycles / duplicate edges) | **Yes** | `build_dag` deduplicates edges and rejects cycles in `O(V + E)` |
| Accidental file corruption / power-loss truncated WAL | **Yes** | CRC32-C frame checksum + strict interior vs. tail recovery (`INV-7`) |
| Silently altered interior WAL history | **Partial** | CRC32-C detects accidental bit flips, **not** adversarial forgery (non-cryptographic) |
| Rogue native code escaping process memory | **No** | Out of scope for v1 — delegate OS isolation to **Kurogane** (Landlock + Seccomp + EROFS) |
| Cryptographic authentication of remote workflows | **No** | Deliberately excluded in v1 because Blood's `std.crypto` and `BLAKE3` are pre-alpha/unaudited |

---

## 4. Transitive Dependency Auditing Rules

When adding any third-party or first-party Blood package:
1. Run `blood pkg add <name> --dry-run` first.
2. Inspect every printed `caps` and `Grant` entry.
3. Reject any dependency whose `caps` exceed the consuming package's boundary (e.g., never add a `[.Net]` package to `bloodgate.core` or `bloodgate.policy`).
4. Document any new dependency and its justification in `docs/DECISIONS.md`.

---

## 5. Pairing BloodGate with Kurogane

A production deployment stacks both layers cleanly:

```text
  [ Kurogane EROFS Cartridge ]
    ├── Landlock LSM: read-only /workflows, rw /var/lib/bloodgate
    ├── Seccomp-BPF:  blocks execve, socket, ptrace
    └── BloodGate binary (compiled with exact Blood caps)
          └── PolicySpec: enforces per-workflow & per-task ceilings
```

Even if a bug escaped BloodGate's policy check, Kurogane's kernel sandbox still blocks unauthorized syscalls and writes.
