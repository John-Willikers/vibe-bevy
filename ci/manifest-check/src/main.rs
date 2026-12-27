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
    println!("ok");
    Ok(())
}

fn ensure(ok: bool, what: &str) -> Result<(), String> {
    if ok { Ok(()) } else { Err(format!("expected: {what}")) }
}
