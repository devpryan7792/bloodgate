# Blood v0.0.28 Cookbook for BloodGate

Copy-pasteable, verified **Blood `v0.0.28`** patterns for every idiom you will use across `M0`–`M6`. Derived directly from `blood guide std`, `blood guide effects`, `blood guide testing`, and `~/.config/opencode/skills/blood/SKILL.md`.

> When in doubt, run `blood map --sig 'std.*<keyword>*'` or `blood show --docs <sym>` before writing code.

---

## 1. Module Visibility & Imports

```blood
namespace bloodgate.core

pub fn validate_id(id: str) -> () fails { CoreError } {
    // public export
}

priv fn is_ascii_lower(b: u8) -> bool {
    b >= 97 && b <= 122
}
```

* Mark exports and exported struct fields `pub`; internals `priv`.
* Sibling `.blood` files in the same package and namespace share private free functions by short name.
* No trailing semicolons `;`. Comments are `//` and `///` only (`/* */` is rejected).

---

## 2. Structs, Enums & `@derive`

```blood
// Copy value types (no heap allocation on pass/return)
@derive(Copy, Eq, Hash, Show, std.Json)
pub enum Cap {
    Fs
    Net
    Clock
}

// Structured error enum (must satisfy Discard)
@derive(Show)
pub enum PolicyError {
    TooManyTasks { got: u64, max: u64 }
    DeniedTaskKind { task_id: str, kind: str }
}
```

* Construct leading-dot variants: `.Some(v)`, `.None`, `.Ok(v)`, `.Err(e)`.
* Single-variant branch: `if x is .Some(v) { use(v) }`.
* Guarded unwrap: `let .Some(v) = x else { fail .NotFound }`.
* Move payloads in match: `match move ev { ... }`.

---

## 3. Reassignment, Loops & Comprehensions

```blood
let i: u64 = 0
i += 1

// Functional loop without recursion
let sum = loop (idx: u64 = 0, acc: u64 = 0) {
    if idx >= xs.len() { break acc }
    continue(idx + 1, acc + xs[idx])
}

// Ranges
for j in 0..xs.len() {
    process(xs[j])
}

// Comprehension
let names = [t.id.clone() for t in spec.tasks if t.caps.len() > 0]
```

* **Never write `let mut`** — plain `let` is reassignable.
* **Never write `|x|`** — closures use `{ x => x.ok }`.
* Always write `xs.len()` (method call, not `.len`).

---

## 4. Untrusted Keys (`std.SecureMap`)

Blood's `Map` / `Set` / `OrderedMap` are **unseeded** (not HashDoS-safe). Use `std.SecureMap` whenever keys come from user-supplied `workflow.json` or `.wal` files:

```blood
let idx_map = std.SecureMap.new<str, u64>()
idx_map.insert(task.id.clone(), i)
if idx_map.get_view(dep) is .Some(dep_idx) {
    // borrow only — no clone needed
}
```

---

## 5. Error Handling (`?`, `??`, `try`/`catch`, `defer`)

```blood
fn load_spec(path: str) -> WorkflowSpec needs { std.sys.Fs } fails { std.sys.IoError, std.json.Bad, std.Malformed } {
    let text = std.sys.Fs.read_text(path)?
    let spec = std.json.decode<WorkflowSpec>(text)?
    spec
}

// Fallback on failure
let port = parse_u64(raw) ?? 0

// Catch specific variants (note: keep args bound outside if catching only f)
try {
    validate_id(id)?
} catch {
    CoreError.InvalidId { id, reason } => {
        // handle
    }
}

// File handle safety
fn write_frame(path: str, line: str) -> () needs { std.sys.Fs } fails { std.sys.IoError } {
    let fd: std.os.Fd = std.sys.Fs.open(path, std.sys.OpenHow.Append)?
    defer std.sys.Fs.close_quiet(move fd)
    std.sys.Fs.write_all(fd, line)?
}
```

* `defer` runs in reverse order on fallthrough, `return`, `?`, `fail`, `break`, and `continue` (not traps).
* `errdefer` runs **only** on error unwind and **cannot fail**.

---

## 6. Capabilities, `needs`, `provide` & Test Fakes

```blood
// Pure function: zero needs
pub fn crc32c(bytes: [u8]) -> u32 { ... }

// Service-dependent function: declares exact host capabilities
pub fn read_wal(path: str) -> str needs { std.sys.Fs } fails { std.sys.IoError, std.Malformed } {
    std.sys.Fs.read_text(path)?
}

// Deterministic test using in-memory Fs + fixed Clock
test "wal_roundtrip" {
    provide { std.sys.MemFs, std.sys.Clock.Fixed } {
        std.sys.write_text("run.wal", "BG1|1|00000000|{}\n")?
        let raw = read_wal("run.wal")?
        assert raw.starts_with("BG1|1|")
    }
}
```

* Always put `needs { ... }` and `fails { ... }` **after** `-> ReturnType`.
* Roots (`main` in `apps/bloodgate`, and `test` blocks) call `provide { ... }`.
* Use `std.sys.Clock.Test` (controlled via `Clock.TestControl`) when testing retry backoff advancement.
* Use `std.sys.MemFs` or linear `std.r#test.TempDir` (closed with `defer`) so tests never pollute `/tmp`.

---

## 7. Quick `blood` CLI Cheatsheet

```bash
blood check                              # Type/effect/cap check across workspace
blood test                               # Run tests (exit 2 = 0 matches!)
blood test pkg/bloodgate.core            # Test one package
blood test --seeds 0:500 pkg/bloodgate.verify
blood test --replay bt1_<TOKEN>          # Reproduce shrunk failing test
blood test --trace bt1_<TOKEN>           # Trace VM frames & last 256 events
blood lint                               # Static lints
blood build apps/bloodgate -o build/bloodgate
blood map --sig 'std.json.*'             # Inspect exact std signatures
blood show --docs std.sys.Fs.open        # Inspect doc comment & sig
```
