//! Dev-only tools, on with the `dev` Cargo feature (written by the Vibe IDE
//! Bevy plugin's dev-setup). Add it in main.rs:
//!
//! ```ignore
//! mod dev_tools;
//! // ...
//! app.add_plugins(dev_tools::DevToolsPlugin);
//! ```

use bevy::prelude::*;

/// The Bevy Remote Protocol (`RemotePlugin` and its HTTP server on port
/// 15702) with bevy_brp_extras' screenshots, keyboard and mouse input and
/// diagnostics, so Claude can inspect and drive the running game through
/// bevy_brp_mcp. Nothing without the `dev` feature.
pub struct DevToolsPlugin;

impl Plugin for DevToolsPlugin {
    fn build(&self, _app: &mut App) {
        #[cfg(feature = "dev")]
        _app.add_plugins(bevy_brp_extras::BrpExtrasPlugin);
    }
}
