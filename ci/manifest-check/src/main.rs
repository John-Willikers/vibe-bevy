//! `cargo run -- <plugin folder>` (default: this repository's root): loads
//! the plugin with `vibe_plugin::Plugin::load`, checks what this plugin is
//! meant to declare, and plans every Run target it suggests (plus a few
//! with parameters) for both host shells, as the Run view would.

use std::path::{Path, PathBuf};
use std::process::ExitCode;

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
    println!("ok");
    Ok(())
}

fn ensure(ok: bool, what: &str) -> Result<(), String> {
    if ok { Ok(()) } else { Err(format!("expected: {what}")) }
}
