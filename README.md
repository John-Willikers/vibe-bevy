# vibe-bevy

The **Bevy** plugin for [Vibe IDE](https://github.com/John-Willikers/vibe-ide),
for [Bevy](https://bevy.org) 0.20 games.

The plugin format is described in vibe-ide's
[`docs/plugins.md`](https://github.com/John-Willikers/vibe-ide/blob/master/docs/plugins.md).

## Install

In Vibe IDE, open **Settings → Plugins**, paste this into **Install** and
press it:

```
https://github.com/John-Willikers/vibe-bevy
```

The list then shows `bevy` 0.1.0 with its source and commit. **Update**
there fetches the latest `master` again. A given version:
`https://github.com/John-Willikers/vibe-bevy#v0.1.0`.

## Development

```sh
cargo run --manifest-path ci/manifest-check/Cargo.toml    # manifest + Run targets
```

## License

MIT.
