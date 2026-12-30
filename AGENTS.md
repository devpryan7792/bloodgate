# AGENTS.md — OpenCode Operating Manual for BloodGate

This file is loaded automatically by OpenCode (via `opencode.json`). Follow every rule strictly.

## 1. Mandatory Skill & Toolchain Rules

* **Toolchain version:** Blood `v0.0.28` (`~/.blood/bin/blood`). Always ensure `export PATH="$HOME/.blood/bin:$PATH"` if `blood` is not on `PATH`.
* **Skill location:** `~/.config/opencode/skills/blood/SKILL.md`. Consult it before writing `.blood` code or `package.blood` files.
* **Zero syntax guessing:** Blood is NOT Rust. Never assume Rust syntax (`let mut`, `|x|`, `::`, `Result::Ok`, trailing `;`, `u64::MAX`, `/* */`). When uncertain about any `std` signature or package API, run:
  ```bash
  blood guide std
  blood guide effects
  blood guide testing
  blood guide packages
  blood map --sig 'std.*<keyword>*'
  blood show --docs <symbol>
  ```
* **Search before building helpers:** Always run `blood pkg search <kw>` (offline) before hand-rolling retries, backoff, logging, checksums, or property tests.
  * Reuse `pkg/verify` (`test_deps`) for property tests, model checking, and simulation.
  * Reuse `pkg/schedule` if adding backoff/cron scheduling in later milestones.
  * Reuse `std.json`, `std.bytes.Bytes`, `std.sys.MemFs`, `std.sys.Clock.Test`, `std.sys.Clock.Fixed`, `std.enc.hex_str`.

## 2. Blood v0.0.28 Syntax Quick-Reference (Verified)

| Write This (Blood v0.0.28) | NEVER Write This (Rust / Outdated) |
|---|---|
| `pub` exported / `priv` hidden | bare new items |
| `let i: u64 = 0` then `i += 1` | `let mut i = 0;` |
| `@derive(Copy)` / `linear struct` | `copy struct` |
| `fn f(x: T) -> U needs { S } fails { E }` | `needs`/`fails` before `-> U` |
| `f(mut x)`, `f(move x)` (method `mut` is auto) | `f(x)` for `mut`/`move` params |
| `.Some(x)`, `.None`, `.Ok(x)`, `.Err(e)` | `Option::Some(x)`, `Result::Ok(x)` |
| `if x is .Some(v) { .. }` | 2-arm `match` for one variant |
| `let .Some(v) = x else { return }` | `unwrap()` |
| `f()?`, `f() catch { E { .. } => v }`, `f() ?? v` | `match (try f())`, `catch { _ => () }` |
| `fail .BadInput`, `fail TooBig { n }` | `fail MyError.BadInput` |
| `loop (i: u64 = 0) { ... continue(i + 1) }` | `recur(..)` |
| `for i in 0..n`, `1..=n` | `for (let i = 0; ...)` |
| `xs.filter { x => x.ok }` | `xs.filter(\|x\| x.ok)` |
| `s.len()`, `v.len()`, `m.len()` | `s.len` |
| `v.get_view(i)` / `v.get_cloned(i)` | `v.get(i)?` |
| `std.u64.MAX` | `u64::MAX` |
| `"hi $name (${u.age + 1})"` | `"hi {name}"`, `"$u.age"` |
| `s.push(t)` | `s + t` |
| `Vec.filled(n, 0)`, `[]`, `Map.new()` | `[0; n]`, `Vec::new()` |
| `//` and `///` comments only | `/* block comments */` |
| No trailing semicolons `;` | Trailing `;` |
| One statement per line | Multiple statements on one line |
| Empty block `{}` | `{ }` or omitted |

### Critical Blood Pitfalls
1. **`Map`/`Set`/`OrderedMap` are unseeded** (not HashDoS-safe). Use `std.SecureMap` for untrusted workflow task IDs or keys from user JSON.
2. **Views do not keep buffers alive.** Call `.to_owned()` on `view T` or `.to_vec()` on `[T]` when storing past a borrow.
3. **`match move` on recursive enums** deep-clones tails. Use **index arenas** (`Vec<Node>` indexed by `u64` / `NodeId`) for DAG graphs — zero recursion, zero cloning traps.
4. **Stored closures (`fn(..)`) cannot capture.** `layer` cannot capture a `mut` borrow — pass `view` or `move` state.
5. **`defer` runs on structured exits** (`return`, `?`, `fail`, `break`, `continue`), NOT traps. `errdefer` cannot fail.
6. **`callee_facts` cascades.** Always fix the **first** reported compiler error first.
7. **`blood test` exits `2` on 0 matches.** Never treat exit `2` as success.
8. **No `std.crypto` / `BLAKE3` / `tls` security claims.** All are pre-alpha and unaudited.

## 3. Inner Loop & Finish Gate

After **every** edit:
```bash
blood test <changed-package-or-file>
```

Before completing **any** milestone or task:
```bash
blood check
blood test
blood lint
```
And when a binary entry exists (`apps/bloodgate`):
```bash
blood build apps/bloodgate -o build/bloodgate
```

## 4. Capability Discipline (Non-Negotiable)

* **Set explicit `caps` on EVERY workspace member `package.blood`.** In Blood, omitting `caps` locally allows ALL host capabilities even if `Dep.caps` is `[]`.
* `pkg/bloodgate.core` -> `caps: []` (**pure**, zero host access, Wasm-ready).
* `pkg/bloodgate.policy` -> `caps: []` (**pure**, zero host access, Wasm-ready).
* `pkg/bloodgate.journal` -> `caps: [.Fs]` (file append/read only; tested under `provide { std.sys.MemFs }`).
* `pkg/bloodgate.runtime` -> `caps: [.Fs, .Clock, .Random, .Scheduler]` (executes via injected capabilities; NO `.Process` or `.Net` in v1).
* `pkg/bloodgate.verify` -> `caps: []`, `test_deps: [verify]`.
* `apps/bloodgate` -> `caps: [.Fs, .Clock, .Random, .Scheduler, .Stdio, .Env]` (only package allowed to `provide { std.sys.Host }`).

Never widen a package's `caps` just to silence a compiler error. If a helper needs host access, either make it pure and pass data in, or push the `needs { ... }` requirement up to the caller.

## 5. Architecture Boundaries

* Do **not** add external dependencies without checking `docs/DECISIONS.md` and running `blood pkg add <name> --dry-run`.
* Do **not** bypass `bloodgate.journal` to mutate workflow state in-memory only — every state transition must be expressible as a `WalEvent` enum variant.
* Do **not** add speculative features outside the current milestone (`M0`–`M7` in `docs/INTERN_GUIDE.md`).
* Keep every function small, named per `blood guide naming` (no stutter like `policy.policy_check`), with `pub` on exports and `priv` on internals.

## 6. Milestone Execution Protocol

1. Read the current milestone section in `docs/INTERN_GUIDE.md` plus the linked design doc.
2. Scaffold/edit **only** the files listed for that milestone.
3. Run `blood check`, `blood test`, and `blood lint`.
4. If a test fails with a `bt1_` token, reproduce it directly with `blood test --replay <TOKEN>` and inspect with `--trace` before patching.
5. Summarize: files changed, tests added/passed, invariants verified, and any deviations logged in `docs/DECISIONS.md`.
