# vibe-bevy: notes for Claude sessions

This repository **is a Vibe IDE plugin** (Bevy 0.20 support), installed
into Vibe IDE from its GitHub URL (Settings → Plugins → Install
`https://github.com/John-Willikers/vibe-bevy`). It is not a Bevy project
and not part of the vibe-ide repo: vibe-ide's `docs/plugins.md` is the
format's spec, and `John-Willikers/vibe-godot` is the sibling plugin this
one is laid out like. Read `docs/plugins.md` before changing `plugin.toml`.

## Layout

- `plugin.toml`: the manifest (schema 1).
- `claude/`: the Claude Code plugin (`vibe-bevy`) passed to sessions with
  `--plugin-dir`: `.mcp.json` runs `bevy_brp_mcp` (server `brp`), and the
  skill is `skills/bevy-project/SKILL.md`.
- `scripts/bevy.sh` (Linux/macOS, POSIX `sh`) and `scripts/bevy.ps1`
  (Windows PowerShell 5.1): twins with the same subcommands and messages.
  **Change both together.** `bevy.sh web` runs in the bevy-web container
  only (no ps1 twin); `scripts/web_serve.py` serves its output.
- `templates/`: what `dev-setup` writes, and `web/index.html`.
- `ci/manifest-check/`: a Rust program using vibe-ide's `vibe-plugin` and
  `vibe-run` crates (git dependency at a pinned `rev`).
- `tests/`: `bevy_sh_test.sh` and `bevy_ps1_test.ps1`, against a fake
  `cargo` and `dx` (and rustup/wasm-bindgen/python3 for web) that log their
  arguments.

## Rules

- Top-level manifest keys go before the first `[table]`; unknown keys are
  errors; module templates use `{worktree}`, `{plugin_dir}`,
  `{target.<key>}` (already quoted). `bin`, `features`, `profile` (and the
  other built-in target keys) can't be module parameters: hence `binary`,
  `cargo_features`, `cargo_profile`.
- `dev`, `run`, `build`, `dev-setup` are `run_on = "host"` (desktop only);
  `web` is `server` with `ports`. That split is what makes ssh show only
  `web`: keep it.
- Anything from a project (Cargo.lock versions, Cargo.toml names, target
  parameters) is validated before it reaches a command line. Never put a
  `case` with a bare `pattern)` inside `$(...)` (macOS bash 3.2): write
  `(pattern)`.
- dx's version must equal the project's `subsecond`; bevy_brp_mcp follows
  its table in `brp_req` / `Get-BrpReq` (update both for a new Bevy).

## Versions and releases

- The version is in **`plugin.toml` and `claude/.claude-plugin/plugin.json`**:
  bump both (CI checks they match). Tag releases `vX.Y.Z` on `master`.
- Vibe IDE's **Update** installs the latest `master`, so it must always load.
- To check against a newer Vibe IDE, bump `rev` in
  `ci/manifest-check/Cargo.toml` (both crates) and run `cargo update` there.

## How to test

```sh
sh tests/bevy_sh_test.sh
cargo run --manifest-path ci/manifest-check/Cargo.toml
```

`bevy.ps1` is tested on Windows only (CI's `scripts-windows` job): push and
read the result (`gh run list`, `gh run view --log-failed`). The manual test
(Windows desktop + server) is in `README.md`.
