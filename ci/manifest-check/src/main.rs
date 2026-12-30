//! `cargo run -- <plugin folder>` (default: this repository's root): loads
//! the plugin with `vibe_plugin::Plugin::load`, checks what this plugin is
//! meant to declare, and plans every Run target it suggests (plus a few
//! with parameters) for both host shells, as the Run view would.

use std::path::{Path, PathBuf};
use std::process::ExitCode;

use vibe_run::{Modules, PlanContext, RunOn, Shell};

/// The suggested targets, their module, and where they run.
const SUGGESTED: &[(&str, &str, RunOn)] = &[
    ("dev", "bevy-dev", RunOn::Host),
    ("run", "bevy-run", RunOn::Host),
    ("build", "bevy-build", RunOn::Host),
    ("web", "bevy-web", RunOn::Server),
    ("dev-setup", "bevy-dev-setup", RunOn::Host),
];

/// Targets with parameters, as a project's .vibe/run.toml would have them.
const RUN_TOML: &str = r#"
[[target]]
name = "dev-editor"
module = "bevy-dev"
binary = "editor"
cargo_features = "dev,inspector"

[[target]]
name = "build-editor"
module = "bevy-build"
binary = "editor"

[[target]]
name = "web-dev"
module = "bevy-web"
cargo_profile = "dev"
"#;

fn main() -> ExitCode {
    let dir = std::env::args_os()
        .nth(1)
        .map(PathBuf::from)
        .unwrap_or_else(|| Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."));
    match check(&dir) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::FAILURE
        }
    }
}

fn check(dir: &Path) -> Result<(), String> {
    let plugin = vibe_plugin::Plugin::load(dir).map_err(|e| e.to_string())?;
    let m = &plugin.manifest;
    println!("loaded {} {} from {}", m.name, m.version, dir.display());

    ensure(m.name == "bevy", "the plugin is named `bevy`")?;
    ensure(m.detect.files == ["Cargo.toml"], "[detect] files = [\"Cargo.toml\"]")?;
    ensure(
        m.worktree_clone == ["target"],
        "worktree_clone = [\"target\"] (new sessions start with Bevy built)",
    )?;
    let ids: Vec<_> = m.requires.iter().map(|r| r.id.as_str()).collect();
    ensure(
        ids == ["rust", "build-tools", "dx", "bevy-brp-mcp"],
        "requires rust, build-tools, dx and bevy-brp-mcp",
    )?;
    for r in &m.requires {
        ensure(
            r.install.windows.is_some() && r.install.macos.is_some() && r.install.linux.is_some(),
            &format!("requirement {} installs on every OS", r.id),
        )?;
    }
    for id in ["dx", "bevy-brp-mcp"] {
        let r = m.requires.iter().find(|r| r.id == id).unwrap();
        ensure(
            r.after.iter().any(|a| a == "rust"),
            &format!("requirement {id} waits for rust"),
        )?;
    }
    ensure(m.claude_plugin.as_deref() == Some("claude"), "claude_plugin = \"claude\"")?;

    let modules = Modules::with_plugins([&plugin]);
    let suggested = modules.suggested();
    let got: Vec<_> = suggested
        .iter()
        .map(|t| (t.name.as_str(), t.module.as_deref().unwrap_or("")))
        .collect();
    let want: Vec<_> = SUGGESTED.iter().map(|(n, m, _)| (*n, *m)).collect();
    ensure(got == want, &format!("suggests {want:?} (got {got:?})"))?;

    let extra = vibe_run::parse(RUN_TOML).map_err(|e| e.to_string())?.targets;
    let worktree = Path::new("/home/me/games/my game");
    for shell in [Shell::Posix, Shell::Cmd] {
        let cx = PlanContext {
            worktree,
            host_shell: shell,
        };
        for t in suggested.iter().chain(&extra) {
            let p = modules
                .plan(t, &cx)
                .map_err(|e| format!("{shell:?}: target {}: {e}", t.name))?;
            let module = t.module.as_deref().unwrap_or("");
            let where_ = SUGGESTED
                .iter()
                .find(|(_, m, _)| *m == module)
                .map(|(_, _, r)| *r)
                .ok_or(format!("target {} uses an unknown module", t.name))?;
            ensure(
                p.run_on == where_,
                &format!("target {} runs on {where_:?} (got {:?})", t.name, p.run_on),
            )?;
            if where_ == RunOn::Server {
                // The web build: in the rust image, with the Game port.
                ensure(p.image == "rust:1-bookworm", "bevy-web runs in rust:1-bookworm")?;
                ensure(
                    p.ports.len() == 1
                        && p.ports[0].port == 4000
                        && p.ports[0].label.as_deref() == Some("Game"),
                    &format!("target {} publishes port 4000 (Game)", t.name),
                )?;
            } else {
                ensure(p.ports.is_empty(), "host targets publish no ports")?;
            }
            let run = p.run.ok_or(format!("target {} has no run command", t.name))?;
            println!("{shell:?} {}: {run}", t.name);
        }
    }

    // The Claude plugin's files.
    let claude = dir.join("claude");
    for f in [".claude-plugin/plugin.json", ".mcp.json", "skills/bevy-project/SKILL.md"] {
        ensure(claude.join(f).is_file(), &format!("claude/{f} exists"))?;
    }
    let pj = std::fs::read_to_string(claude.join(".claude-plugin/plugin.json"))
        .map_err(|e| e.to_string())?;
    ensure(
        pj.contains("\"name\": \"vibe-bevy\""),
        "claude/.claude-plugin/plugin.json is named vibe-bevy",
    )?;
    ensure(
        pj.contains(&format!("\"version\": \"{}\"", m.version)),
        "claude/.claude-plugin/plugin.json has plugin.toml's version",
    )?;
    let mcp = std::fs::read_to_string(claude.join(".mcp.json")).map_err(|e| e.to_string())?;
    ensure(
        mcp.contains("\"command\": \"bevy_brp_mcp\""),
        "claude/.mcp.json runs bevy_brp_mcp",
    )?;
    println!("ok");
    Ok(())
}

fn ensure(ok: bool, what: &str) -> Result<(), String> {
    if ok { Ok(()) } else { Err(format!("expected: {what}")) }
}
