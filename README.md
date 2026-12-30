# vibe-bevy

The **Bevy** plugin for [Vibe IDE](https://github.com/John-Willikers/vibe-ide),
for [Bevy](https://bevy.org) **0.20** games. Projects that enable it get:

- **A hot-patched dev loop on the desktop**: ▶ `dev` runs
  `dx serve --hot-patch` (the Dioxus CLI and Bevy's `hotpatching`
  feature): save a system and the running game picks up the new code in
  about half a second, keeping its state; edited assets reload too.
- **A web build on the server**: ▶ `web` builds the game for wasm in a
  container and serves it, with a **Game** link in ▶ Run to play it in the
  browser.
- **Claude's tools for the running game**: the
  [bevy_brp_mcp](https://github.com/natepiano/bevy_brp) MCP server talks
  to the game over the Bevy Remote Protocol, so Claude can query, spawn and
  mutate entities, components and resources, take screenshots and send
  keyboard/mouse input; plus a `bevy-project` skill with Bevy 0.20's
  conventions and what hot patching can and can't change.
- **Sessions start with Bevy already built**: on a drive that can clone
  files (a Windows Dev Drive, ReFS, APFS, Btrfs, XFS), a new session's
  worktree gets the main checkout's `target` folder as block clones, so its
  first build compiles only the game itself. That takes next to no disk
  space; nothing is copied on other drives. It clones what the main
  checkout last built, so build there now and then.
- **Server setup checks**: Rust, the C++ build tools and libraries, and
  `dx` and `bevy_brp_mcp` in the versions your projects' `Cargo.lock`
  needs, each with an install button.

The plugin format is described in vibe-ide's
[`docs/plugins.md`](https://github.com/John-Willikers/vibe-ide/blob/master/docs/plugins.md).

## Desktop or server

Bevy compiles slowly on a weak server and needs a window and a GPU, so the
real dev loop runs **on your desktop**: use Vibe IDE's "This computer"
(the native Windows `vibed`, or a local Linux/macOS one). The `dev`, `run`,
`build` and `dev-setup` targets run on the host (`run_on = "host"`), and
Vibe IDE only offers host targets when the GUI talks to a daemon on the
same computer.

**Connected to a remote server** over ssh, ▶ Run offers **only `web`**:
a container (`rust:1-bookworm`, so the server needs Docker) that builds
the wasm game and serves it on port 4000. There's no code hot patching on
the web: each edit is a rerun (rebuild) and a page reload. cargo's home
and target dir live in the project's run cache, so Bevy is built once, not
on every run. On the desktop, `web` works too when Docker is installed.

On a server used only for `web`, the Setup items for the desktop loop
(build tools, `dx`, `bevy_brp_mcp`) may stay red: the container has what
the web build needs.

## Install

In Vibe IDE, open **Settings → Plugins**, paste this into **Install** and
press it:

```
https://github.com/John-Willikers/vibe-bevy
```

The list then shows `bevy` 0.1.0 with its source and commit. **Update**
there fetches the latest `master` again. A given version:
`https://github.com/John-Willikers/vibe-bevy#v0.1.0`. It needs a Vibe IDE
with plugin `worktree_clone` (vibe-ide#193, in #188); 0.1.x only needs run
modules' `ports` (vibe-ide#148).

Then, in **Settings → Plugins → Projects**, switch it on for a Bevy project
(the page offers it for any project with a `Cargo.toml`, so for every Rust
project: only enable it for games). That writes `.vibe/plugins.toml` and,
if the project has none, a `.vibe/run.toml` with the five targets; commit
both.

## What's in here

| Path | What |
|---|---|
| `plugin.toml` | The manifest: detect, requirements, Claude plugin, Run modules |
| `claude/` | The Claude Code plugin (`vibe-bevy`): `.mcp.json` (`bevy_brp_mcp`), `skills/bevy-project/` |
| `scripts/bevy.sh`, `scripts/bevy.ps1` | Helpers (Linux/macOS, Windows): `check-deps`, `dx-check`/`dx-install`, `brp-check`/`brp-install`, `dev`, `run`, `build`, `dev-setup`; `bevy.sh web` in the container |
| `scripts/web_serve.py` | The web build's HTTP server (wasm MIME type, no caching) |
| `templates/` | What `dev-setup` writes, and the web build's `index.html` |
| `ci/manifest-check/` | Loads `plugin.toml` with Vibe IDE's loader and plans every Run target |
| `tests/` | Helper tests against a fake `cargo` and `dx` |

**Versions from `Cargo.lock`.** `dx` must be the version of the
`subsecond` crate your Bevy pulls in (Bevy 0.20.1: subsecond 0.7.10, so
dx 0.7.10), not the latest. The Setup check reads it from each enabled
project's `Cargo.lock` (or resolves it with `bevy/hotpatching` when the
lock has none yet) and installs exactly that version, prebuilt with
`cargo binstall` when you have it, else with `cargo install --locked`
(10+ minutes). Setup only sees the projects' main checkouts, so `▶ dev`
also reads the worktree's own `Cargo.lock` and installs the matching dx
first when it's missing or another version. `bevy_brp_mcp` follows its compatibility table (Bevy 0.20:
0.24.x). Only a well-formed version from a lockfile reaches a cargo command
line.

**Run modules** (for your own `.vibe/run.toml` targets):

| Module | Target | Parameters (default) |
|---|---|---|
| `bevy-dev` | `dev` | `binary` (`auto`: the default binary), `cargo_features` (`auto`: `dev` when Cargo.toml has it; `none`; or `dev,my_feature`) |
| `bevy-run` | `run` | the same |
| `bevy-build` | `build` | `binary` |
| `bevy-web` | `web` | `binary`, `cargo_profile` (`release`; `dev` builds faster but makes a ~400 MB wasm) |
| `bevy-dev-setup` | `dev-setup` | none |

(`bin`, `features` and `profile` are Vibe IDE's own keys for its cargo
module, hence the longer names.)

```toml
[[target]]
name = "dev-editor"
module = "bevy-dev"
binary = "editor"
cargo_features = "dev,inspector"
```

**dev-setup** writes, as a diff to review and commit:
`.cargo/config.toml` (rust-lld on Windows; clang + lld on ARM Linux),
`[profile.dev] opt-level = 1` with `opt-level = 3` for dependencies, an
optional `bevy_brp_extras` dependency, a `dev` feature
(`bevy/dynamic_linking`, `bevy/bevy_remote`, `bevy/hotpatching`,
`dep:bevy_brp_extras`) and `src/dev_tools.rs` (`DevToolsPlugin`). It never
overwrites a file or adds a table Cargo.toml already has: it prints what to
add instead, including the two lines for `main.rs`.

A custom web page: put `web/index.html` (and anything it needs) in the
project; it loads `./game.js` like
[the default one](templates/web/index.html).

## Manual test (Windows desktop, then the server)

Not automated: it needs a Windows desktop with a GPU. Run it on each
release that changes the scripts or the manifest.

1. **Settings → Plugins → Install** `https://github.com/John-Willikers/vibe-bevy`
   on the desktop's "This computer" daemon: it shows `bevy` 0.1.0 and
   the commit.
2. Make a new Bevy 0.20 project (`cargo new my-game`, `cargo add bevy@0.20`,
   a `main.rs` with `DefaultPlugins`, a `Camera2d` and a sprite from
   `assets/icon.png` moved by an `Update` system), `cargo generate-lockfile`,
   `git init`, commit, and add it to Vibe IDE. Settings → Plugins →
   Projects offers the plugin → enable; `.vibe/plugins.toml` and
   `.vibe/run.toml` (5 targets) are written; commit them.
3. **Settings → Server setup**, Bevy card: Rust, C++ build tools, dx and
   bevy_brp_mcp, installing each from its button in order, until **all are
   green**. dx says it matches the subsecond version of the project's lock.
4. ▶ **dev-setup**: `.cargo/config.toml`, the Cargo.toml additions and
   `src/dev_tools.rs` show up in the diff; add the two `main.rs` lines it
   prints; commit.
5. ▶ **dev**: the game window opens (first build: minutes). Then, without
   stopping it:
   - change a system's body (the sprite's speed or direction): the log
     says `Hot-patching: ... took ...ms` and the game changes, same window;
   - edit `assets/icon.png` (any image editor) and save: the sprite updates;
   - stop and rerun ▶ dev, and make one more body edit (dioxus#4692: after a
     restart on Windows): it must patch too.
6. Start a Claude session in the project: `/mcp` lists
   `plugin:vibe-bevy:brp`. With ▶ dev running, ask Claude to list the
   entities with a `Sprite`, move the sprite (mutate its `Transform`), and
   take a screenshot: all work and the screenshot shows the game.
7. ▶ **build**: a release binary in `target/release/`, which runs with the
   `assets/` folder next to it.
8. **Over ssh to the server** (a remote connection, with the plugin
   installed and enabled there too): ▶ Run lists **only `web`**. Run it
   (the first build takes several minutes on a weak server); its **Game**
   link opens the game in the browser, and it plays. Rerun after an edit:
   it rebuilds only the game crate, and a reload shows the change.

## Development

```sh
sh tests/bevy_sh_test.sh                                  # Linux, macOS
powershell -NoProfile -File tests\bevy_ps1_test.ps1       # Windows
cargo run --manifest-path ci/manifest-check/Cargo.toml    # manifest + Run targets
```

CI runs all three (Ubuntu, macOS, Windows). See [`CLAUDE.md`](CLAUDE.md)
for the rules a change must keep.

## License

MIT. bevy_brp_mcp and bevy_brp_extras (MIT/Apache-2.0) and the Dioxus CLI
(MIT/Apache-2.0) are installed from crates.io by the Setup buttons.
