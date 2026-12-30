# CLI & Workflow Schema Specification

## 1. Command Surface (`apps/bloodgate`)

Built with Blood's `@derive(cli.Command)` (check exact attributes via `blood map --sig 'cli.*'` in `M6`).

```text
bloodgate validate <workflow.json> [--policy <policy.json>] [--json]
bloodgate plan     <workflow.json> [--policy <policy.json>] [--json]
bloodgate run      <workflow.json> --wal <path> [--policy <policy.json>] [--run-id <id>] [--json]
bloodgate replay   <workflow.json> --wal <path> [--policy <policy.json>] [--json]
bloodgate inspect  <path.wal> [--json]
bloodgate version
```

### Verb Contracts

| Verb | Touches Disk? | Behavior |
|---|---|---|
| `validate` | Read-only (inputs) | Parses JSON, builds DAG (`INV-1`), checks policy (`INV-2`). Prints `OK` or structured error. |
| `plan` | Read-only (inputs) | Validates + prints deterministic topological execution order, task caps, and retry limits. |
| `run` | Read/write (`--wal`) | Validates + opens/recovers WAL + executes ready tasks deterministically + finalizes WAL. |
| `replay` | Read-only (`--wal`) | Never invokes task handlers or clocks. Re-verifies CRC/seq/digest, folds WAL, prints final `RunSnapshot`. |
| `inspect` | Read-only (`.wal`) | Streams every frame header (`seq`, `crc`, `event_kind`, `task_id`, `attempt`, timestamp) without needing `workflow.json`. |
| `version` | None | Prints `bloodgate 0.1.0 (blood 0.0.28, schema v1)`. |

### Exit Codes (Stable Contract)

| Code | Meaning |
|---|---|
| `0` | Success (valid workflow, run succeeded, replay clean) |
| `1` | Workflow execution failed (one or more tasks exhausted retries) |
| `2` | CLI argument or JSON parse error (`std.json.Bad`) |
| `3` | DAG validation error (`CoreError`: cycle, duplicate ID, dangling dep, invalid ID) |
| `4` | Policy violation (`PolicyError`: cap escalation, denied task kind, task/attempt limit) |
| `5` | WAL / journal corruption (`JournalError`: interior corruption, sequence mismatch, digest mismatch) |
| `6` | Host I/O error (`std.sys.IoError`) |

---

## 2. Example `workflow.json` (`examples/etl_minimal.json`)

```json
{
  "schema_version": 1,
  "name": "etl_minimal",
  "declared_caps": ["Clock"],
  "tasks": [
    {
      "id": "extract",
      "kind": "noop",
      "deps": [],
      "caps": ["Clock"],
      "retry": { "max_attempts": 2, "base_delay_ms": 50, "max_delay_ms": 200 },
      "timeout_ms": 0,
      "payload": "source=demo_records"
    },
    {
      "id": "transform_a",
      "kind": "transform",
      "deps": ["extract"],
      "caps": [],
      "retry": { "max_attempts": 1, "base_delay_ms": 0, "max_delay_ms": 0 },
      "timeout_ms": 0,
      "payload": "mode=normalize"
    },
    {
      "id": "transform_b",
      "kind": "transform",
      "deps": ["extract"],
      "caps": [],
      "retry": { "max_attempts": 1, "base_delay_ms": 0, "max_delay_ms": 0 },
      "timeout_ms": 0,
      "payload": "mode=aggregate"
    },
    {
      "id": "emit",
      "kind": "emit",
      "deps": ["transform_a", "transform_b"],
      "caps": ["Clock"],
      "retry": { "max_attempts": 3, "base_delay_ms": 100, "max_delay_ms": 500 },
      "timeout_ms": 0,
      "payload": "target=summary"
    }
  ]
}
```

### Example `policy.json` (`examples/policy_strict.json`)

```json
{
  "name": "strict_default",
  "ceiling": ["Clock"],
  "denied_task_kinds": ["shell", "exec", "net_raw"],
  "max_tasks": 128,
  "max_attempts_per_task": 5
}
```

### Example Invalid Fixtures (for negative smoke tests)
* `examples/bad_cycle.json` — `a -> b -> a` -> MUST exit `3` with `CycleDetected`.
* `examples/bad_escalation.json` — task requests `"Net"` while workflow/policy only allow `["Clock"]` -> MUST exit `4` with `TaskExceedsWorkflow` / `WorkflowExceedsCeiling`.

---

## 3. Sample Human Output

```text
$ bloodgate plan examples/etl_minimal.json --policy examples/policy_strict.json
workflow : etl_minimal (schema v1, 4 tasks)
policy   : strict_default (ceiling: [Clock])
order    :
  1. extract       [caps: Clock]   deps: -                        retry: 2
  2. transform_a   [caps: none]    deps: extract                  retry: 1
  3. transform_b   [caps: none]    deps: extract                  retry: 1
  4. emit          [caps: Clock]   deps: transform_a, transform_b retry: 3
status   : VALID
```

---

## 4. Built-in v1 Task Kinds (Safe Deterministic Handlers)

To keep v1 free of `.Process` and `.Net` host surface while still proving real deterministic execution & replay:

| `kind` | Behavior | Output Digest |
|---|---|---|
| `"noop"` | Succeeds immediately; deterministic digest of `payload` | `crc32c_hex(payload)` |
| `"transform"` | Deterministic byte transform (ASCII upper/trim/sort token) | `crc32c_hex(transformed)` |
| `"emit"` | Formats summary string combining `task_id` + `idempotency_key` + `payload` | `crc32c_hex(summary)` |
| `"fail_once"` | Fails attempt `1`, succeeds attempt `>= 2` (great for live retry demo) | `crc32c_hex("recovered:" + key)` |
| `"always_fail"` | Always returns retryable error until `max_attempts` exhausted (great for skip-cascade demo) | — |

Real sandboxed subprocess handlers (`.Process`) belong in v2 or inside **Kurogane**.
