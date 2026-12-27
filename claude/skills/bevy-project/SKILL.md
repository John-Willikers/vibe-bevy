---
name: bevy-project
description: How to work in this Bevy 0.20 game from Vibe IDE - the hot-patched dev loop (dx serve --hot-patch) and what it can and can't patch, inspecting and driving the running game through the bevy_brp_mcp tools (Bevy Remote Protocol), Bevy 0.20 conventions (one plugin per feature, BSN scenes, messages and observers, reflection for BRP), the dev feature, and the ▶ Run targets (dev, run, build, web, dev-setup). Use for any change to a Bevy project (systems, components, scenes, assets, Cargo features).
---

# Working in a Bevy 0.20 project (Vibe IDE)

This session works in its own git worktree of a Bevy game (a Cargo project
with a `bevy` dependency: check `Cargo.toml` and the `bevy` version in
`Cargo.lock` first; this skill is for **Bevy 0.20**). APIs change a lot
between Bevy versions: when unsure, read the source of the version in
`Cargo.lock` (`~/.cargo/registry/src/*/bevy-0.20.*/examples/` is the best
reference) rather than older blog posts.

## The ▶ Run targets

| Target | Module | Where | What it does |
|---|---|---|---|
| `dev` | `bevy-dev` | desktop | `dx serve --hot-patch` with `bevy/hotpatching`, `bevy/file_watcher` and the `dev` feature, `BEVY_ASSET_ROOT` set to the worktree: system edits are patched into the running game, edited assets reload, BRP is on. The everyday loop. |
| `run` | `bevy-run` | desktop | `cargo run --features bevy/file_watcher,dev`: the fallback when hot patching acts up. Assets still reload. |
| `build` | `bevy-build` | desktop | `cargo build --release` (no `dev` feature). |
| `web` | `bevy-web` | server (container) | A wasm build served on port 4000, with a **Game** link in ▶ Run. Every edit is a rebuild and a page reload (no hot patching on wasm). |
| `dev-setup` | `bevy-dev-setup` | desktop | Writes the fast-compile setup and the `dev` feature into the worktree (see below), as a diff to review. |

"Desktop" targets run on the machine the Vibe IDE daemon runs on, and the
GUI only offers them when it is on the same computer. Connected to a remote
server, only `web` is offered. Bevy needs a GPU and a window for `dev`,
`run` and `build` to be useful.

Start (or restart) `dev` yourself only if the user asks; normally the user
runs it. To add targets, edit `.vibe/run.toml` (the module's parameters
are keys of the target):

```toml
[[target]]
name = "dev-editor"           # another binary of the package
module = "bevy-dev"
binary = "editor"             # default "auto": the package's default binary
cargo_features = "dev,inspector"  # default "auto": `dev` when Cargo.toml has it

[[target]]
name = "web-dev"
module = "bevy-web"
cargo_profile = "dev"         # default "release" (dev: faster builds, ~400 MB wasm)
```

## Hot patching: what it can and can't change

`dx serve --hot-patch` (the Dioxus CLI, through Bevy's `hotpatching`
feature and the `subsecond` crate) rebuilds the binary crate on save and
patches the running process, keeping its state: "Hot-patching:
src/... took 522ms" in the log, then the new code runs on the next frame.

- **It can change the body of systems and observers**, and of any function
  they call in the **binary crate** (and code wrapped in
  `bevy::app::hotpatch::call(|| ...)`).
- **It can't change**: a system's **parameters** (its signature), the
  **definition of a component, resource, message, event or any struct/enum**,
  adding or removing systems from the schedule (`add_systems`), `main` and
  plugin `build` functions, and anything **outside the binary crate**
  (workspace library crates, dependencies). Changing a system's parameters
  doesn't error: dx reports a successful patch and the system silently
  **goes back to its original body**. After any of these, **restart**:
  stop and rerun ▶ `dev` (dx runs with `--interactive false`, so there's no
  `r` key). Tell the user when a change needs a restart.
- `HotPatchPlugin` is part of `DefaultPlugins`. An app built from
  `MinimalPlugins` or its own plugin set must add
  `bevy::app::hotpatch::HotPatchPlugin`, or dx logs
  `Ignoring hotpatch since there is no ASLR reference` and nothing changes.
- dx forwards the game's stdout/stderr marked `ERROR` even for INFO logs:
  read the message itself, not the tag.
- **Assets** (`assets/`): with `bevy/file_watcher`, an edited image, sound,
  scene or shader reloads without a restart, in `dev` and `run`.
- Windows: if patching stops working after the first build, or after a
  restart, rerun ▶ `dev`; if it keeps failing, use ▶ `run`.

## The `dev` feature and BRP

The game talks to Claude through the **Bevy Remote Protocol** (BRP, HTTP on
port 15702). Keep everything dev-only behind a Cargo feature named `dev`
(▶ `dev-setup` writes it):

```toml
[features]
dev = ["bevy/dynamic_linking", "bevy/bevy_remote", "bevy/hotpatching", "dep:bevy_brp_extras"]

[dependencies]
bevy_brp_extras = { version = "0.24", optional = true }
```

```rust
// src/dev_tools.rs (▶ dev-setup writes it), added in main.rs with
// `mod dev_tools;` and `.add_plugins(dev_tools::DevToolsPlugin)`.
pub struct DevToolsPlugin;

impl Plugin for DevToolsPlugin {
    fn build(&self, _app: &mut App) {
        // RemotePlugin and its HTTP server, plus screenshots, keyboard and
        // mouse input, and diagnostics.
        #[cfg(feature = "dev")]
        _app.add_plugins(bevy_brp_extras::BrpExtrasPlugin);
    }
}
```

`bevy_remote` pulls in a lot (rendering, UI): never enable it outside
`dev`. Release builds (`build`, `web`) don't get it. `dynamic_linking`
must never be in a release build either.

## Claude's tools for the running game (bevy_brp_mcp)

The `brp` MCP server of this plugin (`/mcp`: `plugin:vibe-bevy:brp`; tools
`mcp__plugin_vibe-bevy_brp__<tool>`) connects to a game running with BRP
(▶ `dev` or ▶ `run`, with the `dev` feature). **Ask the user to start ▶ dev
first**, then check with `brp_status`. Port 15702 unless the game sets
another.

| Tool | Use it to |
|---|---|
| `brp_status`, `rpc_discover` | Is the game running with BRP? Which methods does it have? |
| `world_query`, `world_find_entities_by_name` | Find entities by components (with filters) or by `Name` |
| `world_get_components`, `world_list_components` | Read an entity's components; list registered component types |
| `world_mutate_components`, `world_insert_components`, `world_remove_components` | Change a field, add or replace components, remove them |
| `world_spawn_entity`, `world_despawn_entity`, `world_reparent_entities` | Spawn, despawn and reparent entities |
| `world_get_resources`, `world_mutate_resources`, `world_insert_resources`, `world_list_resources` | Read and change resources |
| `world_trigger_event` | Trigger an event in the world |
| `brp_type_guide`, `registry_schema` | The exact JSON shape of a type before spawning or mutating it |
| `world_get_components_watch`, `brp_list_active_watches`, `brp_stop_watch` | Watch an entity's components change over time |
| `brp_extras_screenshot` | **See the game**: the window, a camera, or one entity |
| `brp_extras_send_keys`, `brp_extras_type_text`, `brp_extras_click_mouse`, `brp_extras_move_mouse`, `brp_extras_drag_mouse`, `brp_extras_scroll_mouse` | Play it: keyboard and mouse input |
| `brp_extras_connect_gamepad` and the gamepad tools | A simulated gamepad |
| `brp_extras_get_diagnostics` | FPS and frame time |
| `brp_extras_shutdown`, `brp_shutdown` | Close the game (prefer ▶ Stop) |

The `brp_extras_*` tools need `BrpExtrasPlugin` in the game. Don't start the
game with `brp_launch`: ▶ `dev` is the user's loop (hot patching, logs in
▶ Run).

**BRP only sees reflected types.** A component the tools should see needs
`#[derive(Component, Reflect)]` and `#[reflect(Component)]` (resources:
`#[derive(Resource, Reflect)]` and `#[reflect(Resource)]`). With Bevy's
default features, `reflect_auto_register` registers them; without it, also
call `app.register_type::<T>()`. Adding `Reflect` to a type is a struct
change: restart `dev`.

A good check after a change: screenshot, query the entities the change is
about, send the input that exercises it, screenshot again.

## Bevy 0.20 conventions

- **One plugin per feature**: `src/player.rs` with `pub struct PlayerPlugin`
  (or `pub fn plugin(app: &mut App)`) adding its systems, messages,
  observers and resources; `main.rs` just adds the plugins. Small files.
- **Systems** are plain functions. Order them with `.chain()`,
  `.before()`/`.after()` or `SystemSet`s, gate them with `run_if` and
  `in_state(...)`. Use `Single<&T, With<Player>>` for exactly-one entities,
  `Query` otherwise, `Res`/`ResMut` for resources, `Commands` to spawn.
- **Bundles are gone**: spawn tuples of components; required components
  (`#[require(Transform, Visibility)]`) fill in the rest.
  `children![...]` spawns children inline.
- **Scenes with BSN**: `bsn! { ... }` (and `bsn_list!` for several roots)
  describes entities with their components and `Children [ ... ]`,
  composes scene functions with `@button("Ok")`, and attaches observers
  with `on(|event: On<PointerPress>| ...)`. Spawn with
  `commands.spawn_scene(bsn! { ... })`, or add `my_scene.spawn()` as a
  `Startup` system. See `examples/scene/bsn.rs` in Bevy's source.
- **Messages** (buffered, read in a later system): `#[derive(Message)]`,
  `app.add_message::<T>()`, `MessageWriter<T>::write`,
  `MessageReader<T>::read`.
- **Events and observers** (immediate): `#[derive(Event)]` or
  `#[derive(EntityEvent)]` (targets an entity, propagates),
  `commands.trigger(e)`, `app.add_observer(|e: On<MyEvent>| ...)` or
  `entity.observe(...)`. Lifecycle: `On<Add<T>>`, `On<Insert<T>>`,
  `On<Remove<T>>`.
- **States**: `#[derive(States)]`, `app.init_state::<GameState>()`,
  `OnEnter`/`OnExit` schedules, `DespawnOnExit(GameState::Playing)` on
  entities that belong to a state.
- **Assets** live in `assets/` and load by relative path:
  `asset_server.load("sprites/player.png")`. Keep the handle (in a
  component or resource) or the asset is dropped.
- Time: `Res<Time>` and `time.delta_secs()`; fixed-rate logic in
  `FixedUpdate`.
- Tests: `App::new()` with `MinimalPlugins`, add the plugin under test,
  `app.update()`, then assert on `app.world()`.

## Compile times

The first build of Bevy takes minutes; later ones are incremental.
▶ `dev-setup` adds what keeps them short: `[profile.dev] opt-level = 1` for
your code and `opt-level = 3` for dependencies (`[profile.dev.package."*"]`),
`bevy/dynamic_linking` in the `dev` feature, and a fast linker in
`.cargo/config.toml` (rust-lld on Windows; Linux x86_64 uses rust-lld by
default). If linking fails with hot patching on Windows, comment out the
`linker` line there and rerun ▶ `dev`. `cargo check` is the quickest way to
find compile errors.

## Before calling it done

1. `cargo check` (and `cargo check --features dev`) is clean, and
   `cargo clippy` has nothing new.
2. With ▶ `dev` running: the change shows (screenshot), or say that it needs
   a restart (signature or struct change) and why.
3. Don't commit `target/`, and commit `Cargo.lock` (it's a game: the lock
   also pins the dx version the dev loop needs).
