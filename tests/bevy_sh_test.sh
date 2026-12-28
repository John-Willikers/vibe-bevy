#!/bin/sh
# Tests of scripts/bevy.sh against a fake `cargo` and `dx` that log their
# arguments. Run: sh tests/bevy_sh_test.sh
set -u

repo=$(cd "$(dirname "$0")/.." && pwd)
script="$repo/scripts/bevy.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

failures=0
passed=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }
pass() { passed=$((passed + 1)); }

# The system tools the helper uses, and nothing else (no real cargo, dx,
# cc or pkg-config): symlinks in $tmp/sys.
mkdir -p "$tmp/sys" "$tmp/bin" "$tmp/home" "$tmp/state"
for t in sh awk sed grep tr sort head tail wc paste cat dirname basename uname printf env mkdir cp rm ln mv \
  touch cut ls test expr sleep mktemp xargs find cmp diff chmod git flock tee readlink; do
  p=$(command -v "$t" 2>/dev/null) && [ -n "$p" ] && ln -sf "$p" "$tmp/sys/$t"
done

# The fake cargo: logs every call to $CARGO_LOG ("cargo|arg|arg|"), with
# BEVY_ASSET_ROOT for run/build. `install --list` prints $tmp/state/list;
# `tree` prints $FAKE_TREE (fails without it); `binstall` exists when
# $FAKE_BINSTALL is set, and installs when it is "works"; `install` and a
# working `binstall` put a fake dx in $tmp/bin, or a line in the list.
cat > "$tmp/bin/cargo" <<'EOF'
#!/bin/sh
state=$FAKE_STATE
log() { printf '%s|' cargo "$@" >> "$CARGO_LOG"; printf '\n' >> "$CARGO_LOG"; }
put() { # put <crate> <version requirement>
  v=${2#=}
  case $v in "~"*) v="${v#\~}.9" ;; esac
  case $1 in
    dioxus-cli)
      printf '#!/bin/sh\ncase "$1" in --version) echo "dioxus %s (57d6794)" ;; *) printf "%%s|" dx "$@" >> "$CARGO_LOG"; printf " BEVY_ASSET_ROOT=%%s\\n" "${BEVY_ASSET_ROOT:-}" >> "$CARGO_LOG" ;; esac\n' "$v" > "$FAKE_BIN/dx"
      chmod +x "$FAKE_BIN/dx" ;;
    *) # (cargo lists a crate once: its new version replaces the old one)
      grep -v "^$1 v\|^    $1\$" "$state/list" > "$state/list.new" 2>/dev/null
      printf '%s v%s:\n    %s\n' "$1" "$v" "$1" >> "$state/list.new"
      mv "$state/list.new" "$state/list" ;;
  esac
}
case "$1" in
  --version) echo "cargo 1.99.0 (fake)"; exit 0 ;;
  tree)
    log "$@"
    [ -n "${FAKE_TREE:-}" ] || { echo "error: no tree" >&2; exit 101; }
    printf '%s\n' "$FAKE_TREE"; exit 0 ;;
  install)
    if [ "${2:-}" = --list ]; then cat "$state/list" 2>/dev/null; exit 0; fi
    log "$@"
    [ -z "${FAKE_INSTALL_FAILS:-}" ] || exit 101
    put "$2" "$4"; exit 0 ;;
  binstall)
    [ -n "${FAKE_BINSTALL:-}" ] || { echo "error: no such command: binstall" >&2; exit 101; }
    [ "$2" = -V ] && { echo 1.31.0; exit 0; }
    log "$@"
    if [ "$FAKE_BINSTALL" = works ]; then put "${3%%@*}" "${3#*@}"; fi
    exit 0 ;;
  *)
    printf '%s|' cargo "$@" >> "$CARGO_LOG"
    printf ' BEVY_ASSET_ROOT=%s\n' "${BEVY_ASSET_ROOT:-}" >> "$CARGO_LOG"
    # A wasm build makes <target dir>/wasm32-unknown-unknown/<debug|profile>/<bin>.wasm.
    if [ "$1" = build ] && [ "${3:-}" = wasm32-unknown-unknown ]; then
      d=$5; [ "$d" = dev ] && d=debug
      mkdir -p "$CARGO_TARGET_DIR/wasm32-unknown-unknown/$d"
      echo wasm > "$CARGO_TARGET_DIR/wasm32-unknown-unknown/$d/$7.wasm"
    fi
    exit 0 ;;
esac
EOF
chmod +x "$tmp/bin/cargo"

# The web build's other tools: rustup (no wasm target until added),
# wasm-bindgen ($tmp/state/wb holds its version once installed) and
# python3, all logging to $CARGO_LOG like cargo.
cat > "$tmp/bin/rustup" <<'EOF'
#!/bin/sh
[ "$1 $2 ${3:-}" = "target list --installed" ] && { cat "$FAKE_STATE/targets" 2>/dev/null; exit 0; }
printf '%s|' rustup "$@" >> "$CARGO_LOG"; printf '\n' >> "$CARGO_LOG"
[ "$1 $2" = "target add" ] && echo "$3" >> "$FAKE_STATE/targets"
exit 0
EOF
cat > "$tmp/bin/wasm-bindgen" <<'EOF'
#!/bin/sh
if [ "$1" = --version ]; then
  [ -f "$FAKE_STATE/wb" ] && echo "wasm-bindgen $(cat "$FAKE_STATE/wb")"
  exit 0
fi
printf '%s|' wasm-bindgen "$@" >> "$CARGO_LOG"; printf '\n' >> "$CARGO_LOG"
echo js > "$6/game.js"
exit 0
EOF
cat > "$tmp/bin/python3" <<'EOF'
#!/bin/sh
printf '%s|' python3 "$@" >> "$CARGO_LOG"; printf '\n' >> "$CARGO_LOG"
exit 0
EOF
chmod +x "$tmp/bin/rustup" "$tmp/bin/wasm-bindgen" "$tmp/bin/python3"

log="$tmp/cargo.log"

# fake_dx <version>: a dx on the PATH reporting that version.
fake_dx() {
  printf '#!/bin/sh\ncase "$1" in --version) echo "dioxus %s (57d6794)" ;; *) printf "%%s|" dx "$@" >> "$CARGO_LOG"; printf " BEVY_ASSET_ROOT=%%s\\n" "${BEVY_ASSET_ROOT:-}" >> "$CARGO_LOG" ;; esac\n' "$1" > "$tmp/bin/dx"
  chmod +x "$tmp/bin/dx"
}

# run <args...>: runs the helper with PATH = the fakes + $tmp/sys, HOME in
# $tmp/home, VIBE_PROJECTS=$vp, the fake's FAKE_TREE=$tree, and $extra_env
# (words without spaces) added; output in $out, status in $status.
run() {
  : > "$log"
  out=$(env -i HOME="$tmp/home" PATH="$tmp/bin:$tmp/sys" CARGO_LOG="$log" FAKE_STATE="$tmp/state" \
    FAKE_BIN="$tmp/bin" VIBE_PROJECTS="$vp" FAKE_TREE="$tree" ${extra_env:-} sh "$script" "$@" 2>&1)
  status=$?
}
extra_env="" vp="" tree=""

expect_ok() { [ "$status" -eq 0 ] && pass || fail "$1: exit $status: $out"; }
expect_fail() { [ "$status" -ne 0 ] && pass || fail "$1: should fail: $out"; }
expect_out() {
  case $out in *"$2"*) pass ;; *) fail "$1: output lacks \"$2\": $out" ;; esac
}
expect_log() {
  got=$(cat "$log")
  [ "$got" = "$2" ] && pass || fail "$1: got \"$got\", want \"$2\""
}

# lock <file> <name version>...: a Cargo.lock with those packages.
lock() {
  f=$1; shift
  printf '# This file is automatically @generated by Cargo.\nversion = 4\n' > "$f"
  while [ $# -gt 0 ]; do
    printf '\n[[package]]\nname = "%s"\nversion = "%s"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\n' "$1" "$2" >> "$f"
    shift 2
  done
}

# Projects: a Bevy game with subsecond in its lock, one without it yet, one
# without a lock, a plain Rust project, and a malformed lock.
game="$tmp/my game"
mkdir -p "$game/src"
printf '[package]\nname = "my-game"\nversion = "0.1.0"\nedition = "2024"\n\n[dependencies]\nbevy = "0.20"\n' > "$game/Cargo.toml"
lock "$game/Cargo.lock" bevy 0.20.1 subsecond 0.7.10 wasm-bindgen 0.2.131
fresh="$tmp/fresh"
mkdir -p "$fresh"
cp "$game/Cargo.toml" "$fresh/Cargo.toml"
lock "$fresh/Cargo.lock" bevy 0.20.1 wasm-bindgen 0.2.131
nolock="$tmp/nolock"
mkdir -p "$nolock"
cp "$game/Cargo.toml" "$nolock/Cargo.toml"
plain="$tmp/plain"
mkdir -p "$plain"
printf '[package]\nname = "tool"\nversion = "0.1.0"\n' > "$plain/Cargo.toml"
lock "$plain/Cargo.lock" serde 1.0.200
evil="$tmp/evil"
mkdir -p "$evil"
cp "$game/Cargo.toml" "$evil/Cargo.toml"
lock "$evil/Cargo.lock" bevy 0.20.1 subsecond '0.7.10; rm -rf ~'
old="$tmp/old"
mkdir -p "$old"
cp "$game/Cargo.toml" "$old/Cargo.toml"
lock "$old/Cargo.lock" bevy 0.15.3
newer="$tmp/newer"
mkdir -p "$newer"
cp "$game/Cargo.toml" "$newer/Cargo.toml"
lock "$newer/Cargo.lock" bevy 0.20.1 subsecond 0.7.12

# --- dx-check ---
vp="$game:$plain" extra_env=""
run dx-check
expect_fail "dx-check without dx"
expect_out "dx-check without dx" "dx isn't installed: the projects need dx 0.7.10"

fake_dx 0.7.10
run dx-check
expect_ok "dx-check with the matching dx"
expect_out "dx-check" "dx 0.7.10 (matches subsecond 0.7.10)"

fake_dx 0.7.12
run dx-check
expect_fail "dx-check with another dx"
expect_out "dx-check with another dx" "dx 0.7.12 is installed, the projects' Bevy hot-patches with 0.7.10"

vp="$plain" extra_env=""
run dx-check
expect_ok "dx-check with no Bevy project"
expect_out "dx-check with no Bevy project" "no project uses Bevy yet: no Bevy in the Cargo.lock of $plain"

vp="" extra_env=""
rm -f "$tmp/bin/dx"
run dx-check
expect_ok "dx-check with no project"

vp="$evil" extra_env=""
run dx-check
expect_fail "dx-check refuses a malformed version"
expect_out "dx-check malformed" "Unrecognised subsecond version in the Cargo.lock of $evil"
expect_log "dx-check never passes a malformed version on" ""

vp="$nolock" extra_env=""
run dx-check
expect_fail "dx-check without a Cargo.lock"
expect_out "dx-check without a Cargo.lock" "No Cargo.lock in $nolock yet"

# Bevy without subsecond in the lock yet: resolved offline, lock unchanged.
fake_dx 0.7.10
vp="$fresh" extra_env="" tree="subsecond_v0.7.10"
run dx-check
expect_fail "dx-check when cargo tree prints something else"
tree="subsecond v0.7.10"
run dx-check
expect_ok "dx-check resolves subsecond when the lock has none"
expect_out "dx-check resolves" "dx 0.7.10 (matches subsecond 0.7.10)"
expect_log "dx-check resolves offline, with the lock as it is" "cargo|tree|--locked|--offline|--features|bevy/hotpatching|-e|normal|-i|subsecond|--depth|0|"
tree='subsecond v0.7.10$(touch /tmp/x)'
run dx-check
expect_fail "dx-check refuses a malformed resolved version"
tree=""

vp="$fresh" extra_env=""
run dx-check
expect_fail "dx-check when resolving fails"
expect_out "dx-check when resolving fails" "Can't tell which subsecond Bevy uses in $fresh"

vp="$game:$newer" extra_env=""
run dx-check
expect_fail "dx-check with projects that disagree"
expect_out "dx-check disagree" "different dx versions (0.7.10, 0.7.12)"

# --- dx-install ---
rm -f "$tmp/bin/dx"
vp="$game" extra_env=""
run dx-install
expect_ok "dx-install without cargo-binstall"
expect_log "dx-install builds that version" "cargo|install|dioxus-cli|--version|0.7.10|--locked|"
expect_out "dx-install" "dx 0.7.10 is installed: done."
run dx-check
expect_ok "dx-check after dx-install"

run dx-install
expect_ok "dx-install again"
expect_out "dx-install again" "dx 0.7.10 is installed."
expect_log "dx-install again installs nothing" ""

rm -f "$tmp/bin/dx"
vp="$game" extra_env="FAKE_BINSTALL=works"
run dx-install
expect_ok "dx-install with cargo-binstall"
expect_log "dx-install uses cargo-binstall" "cargo|binstall|-y|dioxus-cli@0.7.10|"

rm -f "$tmp/bin/dx"
vp="$game" extra_env="FAKE_BINSTALL=1"
run dx-install
expect_ok "dx-install falls back to cargo install"
expect_log "dx-install falls back" "cargo|binstall|-y|dioxus-cli@0.7.10|
cargo|install|dioxus-cli|--version|0.7.10|--locked|"

rm -f "$tmp/bin/dx"
vp="$game" extra_env="FAKE_INSTALL_FAILS=1"
run dx-install
expect_fail "dx-install when cargo install fails"

vp="$evil" extra_env=""
run dx-install
expect_fail "dx-install refuses a malformed version"
expect_log "dx-install never runs cargo with it" ""

# The install may resolve (and write the lock): not offline.
vp="$nolock" tree="subsecond v0.7.10"
run dx-install
expect_ok "dx-install resolves a project without a Cargo.lock"
expect_log "dx-install resolves online" "cargo|tree|--features|bevy/hotpatching|-e|normal|-i|subsecond|--depth|0|
cargo|install|dioxus-cli|--version|0.7.10|--locked|"
tree=""

vp="$plain" extra_env=""
run dx-install
expect_fail "dx-install with no Bevy project"
expect_out "dx-install with no Bevy project" "nothing to install"

# --- brp-check / brp-install ---
: > "$tmp/state/list"
vp="$game:$plain" extra_env=""
run brp-check
expect_fail "brp-check without bevy_brp_mcp"
expect_out "brp-check without it" "bevy_brp_mcp isn't installed: the projects need 0.24.x"

run brp-install
expect_ok "brp-install"
expect_log "brp-install picks 0.24.x for Bevy 0.20" "cargo|install|bevy_brp_mcp|--version|~0.24|--locked|"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/bevy_brp_mcp"
chmod +x "$tmp/bin/bevy_brp_mcp"
run brp-check
expect_ok "brp-check after brp-install"
expect_out "brp-check" "bevy_brp_mcp 0.24.9 (for the projects' Bevy: 0.24.x)"

printf 'bevy_brp_mcp v0.22.10:\n    bevy_brp_mcp\n' > "$tmp/state/list"
run brp-check
expect_fail "brp-check with the version for another Bevy"
expect_out "brp-check with another version" "bevy_brp_mcp 0.22.10 is installed, the projects' Bevy needs 0.24.x"

vp="$game" extra_env="FAKE_BINSTALL=works"
run brp-install
expect_ok "brp-install with cargo-binstall"
expect_log "brp-install uses cargo-binstall" "cargo|binstall|-y|bevy_brp_mcp@~0.24|"

: > "$tmp/state/list"
vp="$game" extra_env=""
run brp-check
expect_ok "brp-check with a bevy_brp_mcp cargo didn't install"
expect_out "brp-check version unknown" "version unknown"
rm -f "$tmp/bin/bevy_brp_mcp"

vp="$old" extra_env=""
run brp-check
expect_fail "brp-check with Bevy 0.15"
expect_out "brp-check with Bevy 0.15" "No bevy_brp_mcp for Bevy 0.15.3"

lock "$evil/Cargo.lock" bevy '0.20.1"; x'
vp="$evil" extra_env=""
run brp-check
expect_fail "brp-check refuses a malformed Bevy version"
run brp-install
expect_fail "brp-install refuses a malformed Bevy version"
expect_log "brp-install never runs cargo with it" ""

vp="$nolock" extra_env=""
run brp-check
expect_fail "brp-check without a Cargo.lock"
expect_out "brp-check without a lock" "No Cargo.lock in $nolock"

vp="$plain" extra_env=""
run brp-check
expect_ok "brp-check with no Bevy project"
expect_out "brp-check names where it looked" "No project uses Bevy yet: no Bevy in the Cargo.lock of $plain (bevy_brp_mcp isn't needed)"

# --- check-deps (Linux) ---
if [ "$(uname -s)" = Linux ]; then
  extra_env=""
  run check-deps
  expect_fail "check-deps without a compiler or pkg-config"
  expect_out "check-deps without anything" "Missing: cc pkg-config"
  printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/cc"
  printf '#!/bin/sh\n[ "$1" = --exists ] || exit 1\ncase ",${FAKE_PKGS:-}," in *",$2,"*) exit 0 ;; esac\nexit 1\n' > "$tmp/bin/pkg-config"
  chmod +x "$tmp/bin/cc" "$tmp/bin/pkg-config"
  extra_env="FAKE_PKGS=alsa"
  run check-deps
  expect_fail "check-deps without the libraries"
  expect_out "check-deps without the libraries" "Missing: libudev wayland-client xkbcommon"
  extra_env="FAKE_PKGS=alsa,libudev,wayland-client,xkbcommon"
  run check-deps
  expect_ok "check-deps with everything"
  rm -f "$tmp/bin/cc" "$tmp/bin/pkg-config"
  extra_env=""
fi

# --- dev ---
vp="" extra_env="" tree=""
fake_dx 0.7.10
run dev "$game" auto auto
expect_ok "dev without a dev feature"
expect_out "dev without a dev feature" "No \`dev\` feature in Cargo.toml"
expect_log "dev runs dx serve --hot-patch" "dx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher| BEVY_ASSET_ROOT=$game"

devp="$tmp/with dev"
mkdir -p "$devp"
printf '[package]\nname = "my-game"\nversion = "0.1.0"\n\n[dependencies]\nbevy = "0.20"\n\n[features]\ndefault = []\ndev = ["bevy/dynamic_linking"]\n\n[profile.dev]\nopt-level = 1\n' > "$devp/Cargo.toml"
cp "$game/Cargo.lock" "$devp/Cargo.lock"
run dev "$devp" auto auto
expect_ok "dev with a dev feature"
expect_log "dev adds the dev feature" "dx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher,dev| BEVY_ASSET_ROOT=$devp"

run dev "$devp" editor "dev,inspector"
expect_ok "dev with a binary and features"
expect_log "dev with a binary and features" "dx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher,dev,inspector|--bin|editor| BEVY_ASSET_ROOT=$devp"

run dev "$devp" auto none
expect_log "dev with no extra features" "dx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher| BEVY_ASSET_ROOT=$devp"

for bad in "dev inspector" "dev;calc" "--all-features" "dev,"; do
  run dev "$devp" auto "$bad"
  expect_fail "dev refuses features \"$bad\""
  expect_log "dev never runs dx with features \"$bad\"" ""
done
for bad in "--bin" "my game" "a/b"; do
  run dev "$devp" "$bad" auto
  expect_fail "dev refuses binary \"$bad\""
  expect_log "dev never runs dx with binary \"$bad\"" ""
done

fake_dx 0.7.12
run dev "$devp" auto auto
expect_ok "dev with a dx that doesn't match"
expect_out "dev with a dx that doesn't match" "installing dx 0.7.10 first"
expect_log "dev installs the matching dx, then starts it" "cargo|install|dioxus-cli|--version|0.7.10|--locked|
dx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher,dev| BEVY_ASSET_ROOT=$devp"
rm -f "$tmp/bin/dx"
run dev "$devp" auto auto
expect_ok "dev without dx"
expect_log "dev without dx installs it (not in VIBE_PROJECTS: a session worktree)" "cargo|install|dioxus-cli|--version|0.7.10|--locked|
dx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher,dev| BEVY_ASSET_ROOT=$devp"
rm -f "$tmp/bin/dx"
extra_env="FAKE_INSTALL_FAILS=1"
run dev "$devp" auto auto
expect_fail "dev when installing dx fails"
expect_out "dev when installing dx fails" "Couldn't install dx 0.7.10"
extra_env=""
nosub="$tmp/no subsecond"
mkdir -p "$nosub"
cp "$devp/Cargo.toml" "$nosub/Cargo.toml"
lock "$nosub/Cargo.lock" bevy 0.20.1
run dev "$nosub" auto auto
expect_fail "dev without dx when the version can't be told"
expect_out "dev without dx when the version can't be told" "dx (the Dioxus CLI) isn't installed"
expect_log "dev resolves subsecond online, then gives up" "cargo|tree|--features|bevy/hotpatching|-e|normal|-i|subsecond|--depth|0|"
cp "$game/Cargo.lock" "$nosub/Cargo.lock"
printf '\n[[package]]\nname = "subsecond"\nversion = "0.7.10;calc"\n' >> "$nosub/Cargo.lock"
run dev "$nosub" auto auto
expect_fail "dev refuses a malformed subsecond"
expect_log "dev never installs a malformed version" ""
fake_dx 0.7.10

run dev "$tmp/home" auto auto
expect_fail "dev in a folder without Cargo.toml"

# --- run, build ---
run run "$devp" auto auto
expect_ok "run"
expect_log "run" "cargo|run|--features|bevy/file_watcher,dev| BEVY_ASSET_ROOT="
run run "$game" my-game auto
expect_log "run without a dev feature, with a binary" "cargo|run|--features|bevy/file_watcher|--bin|my-game| BEVY_ASSET_ROOT="
run build "$devp" auto
expect_ok "build"
expect_log "build" "cargo|build|--release| BEVY_ASSET_ROOT="
expect_out "build" "target/release/"
run build "$devp" "x;y"
expect_fail "build refuses a bad binary"

# --- web (as in the bevy-web container: cargo home and target dir given) ---
mkdir -p "$game/assets"
echo png > "$game/assets/icon.png"
extra_env="CARGO_TARGET_DIR=$tmp/cache/target CARGO_HOME=$tmp/cache/cargo"
case $tmp in *' '*) extra_env="" ;; esac
if [ -n "$extra_env" ]; then
  run web "$game" auto dev
  expect_ok "web"
  out_dir="$tmp/cache/target/web/my-game"
  expect_log "web adds the target, builds, installs the lock's wasm-bindgen, binds and serves" "rustup|target|add|wasm32-unknown-unknown|
cargo|build|--target|wasm32-unknown-unknown|--profile|dev|--bin|my-game| BEVY_ASSET_ROOT=
cargo|install|wasm-bindgen-cli|--version|0.2.131|--locked|
wasm-bindgen|--target|web|--no-typescript|--remove-name-section|--out-dir|$out_dir|--out-name|game|$tmp/cache/target/wasm32-unknown-unknown/debug/my-game.wasm|
python3|$repo/scripts/web_serve.py|4000|$out_dir|"
  [ -f "$out_dir/index.html" ] && pass || fail "web serves the template index.html"
  [ -f "$out_dir/assets/icon.png" ] && pass || fail "web serves the project's assets"
  [ "$(cat "$tmp/cache/target/.vibe-run-tree" 2>/dev/null)" = "$game" ] && pass || fail "web records the tree that built last"

  # Second run: the target is there, wasm-bindgen too (the right version).
  echo 0.2.131 > "$tmp/state/wb"
  mkdir -p "$game/web"
  echo '<html>mine</html>' > "$game/web/index.html"
  run web "$game" my-game release
  expect_ok "web again, release"
  expect_log "web again installs nothing" "cargo|build|--target|wasm32-unknown-unknown|--profile|release|--bin|my-game| BEVY_ASSET_ROOT=
wasm-bindgen|--target|web|--no-typescript|--remove-name-section|--out-dir|$out_dir|--out-name|game|$tmp/cache/target/wasm32-unknown-unknown/release/my-game.wasm|
python3|$repo/scripts/web_serve.py|4000|$out_dir|"
  grep -q mine "$out_dir/index.html" && pass || fail "web serves the project's own web/index.html"
  rm -rf "$game/web"

  run web "$game" auto "release;x"
  expect_fail "web refuses a bad profile"
  expect_log "web never builds with a bad profile" ""
  lock "$evil/Cargo.lock" bevy 0.20.1 wasm-bindgen '0.2.131 --root /'
  run web "$evil" auto dev
  expect_fail "web refuses a malformed wasm-bindgen version"
  expect_out "web refuses a malformed wasm-bindgen version" "Unrecognised wasm-bindgen version"
  extra_env=""
fi

# --- dev-setup ---
sp="$tmp/setup game"
mkdir -p "$sp/src"
printf '[package]\nname = "my-game"\nversion = "0.1.0"\n\n[dependencies]\nbevy = "0.20"' > "$sp/Cargo.toml"
printf 'fn main() {}\n' > "$sp/src/main.rs"
cp "$game/Cargo.lock" "$sp/Cargo.lock"
cp "$sp/Cargo.toml" "$tmp/setup-before.toml"
run dev-setup "$sp"
expect_ok "dev-setup"
cmp -s "$sp/.cargo/config.toml" "$repo/templates/cargo-config.toml" && pass || fail "dev-setup writes .cargo/config.toml"
cmp -s "$sp/src/dev_tools.rs" "$repo/templates/dev_tools.rs" && pass || fail "dev-setup writes src/dev_tools.rs"
want_toml=$(cat "$tmp/setup-before.toml"; printf '\n'; cat "$repo/templates/cargo-profiles.toml" "$repo/templates/cargo-brp-extras.toml" "$repo/templates/cargo-dev-feature.toml")
[ "$(cat "$sp/Cargo.toml")" = "$want_toml" ] && pass || fail "dev-setup appends the profiles, bevy_brp_extras and the dev feature: $(cat "$sp/Cargo.toml")"
expect_out "dev-setup says what to add to main.rs" "mod dev_tools;"
expect_out "dev-setup" "Review the changes (git diff)"

# Again: nothing is overwritten or added twice; it says what to check.
cp "$sp/Cargo.toml" "$tmp/setup-after.toml"
echo "// mine" > "$sp/.cargo/config.toml"
printf 'mod dev_tools;\nfn main() {}\n' > "$sp/src/main.rs"
run dev-setup "$sp"
expect_ok "dev-setup again"
cmp -s "$sp/Cargo.toml" "$tmp/setup-after.toml" && pass || fail "dev-setup again leaves Cargo.toml alone"
[ "$(cat "$sp/.cargo/config.toml")" = "// mine" ] && pass || fail "dev-setup never overwrites .cargo/config.toml"
expect_out "dev-setup again" ".cargo/config.toml exists"
expect_out "dev-setup again" "Cargo.toml has a dev feature: make sure it has these"
case $out in *"mod dev_tools;  and"*) fail "dev-setup asks for main.rs lines already there" ;; *) pass ;; esac

# A [features] table without dev: print the line, don't add a second table.
sp2="$tmp/setup2"
mkdir -p "$sp2/src"
printf '[package]\nname = "g"\nversion = "0.1.0"\n\n[dependencies]\nbevy = "0.20"\n\n[features]\ndefault = []\n\n[profile.release]\nlto = true\n' > "$sp2/Cargo.toml"
run dev-setup "$sp2"
expect_ok "dev-setup with a [features] table"
[ "$(grep -c '^\[features\]' "$sp2/Cargo.toml")" = 1 ] && pass || fail "dev-setup doesn't add a second [features]"
expect_out "dev-setup with [features]" "add this line to it"
grep -q '^\[profile.dev\]' "$sp2/Cargo.toml" && pass || fail "dev-setup adds [profile.dev] next to [profile.release]"

# Another Bevy: the BRP parts are left to the user.
sp3="$tmp/setup3"
mkdir -p "$sp3/src"
printf '[package]\nname = "g"\nversion = "0.1.0"\n\n[dependencies]\nbevy = "0.19"\n' > "$sp3/Cargo.toml"
lock "$sp3/Cargo.lock" bevy 0.19.2
run dev-setup "$sp3"
expect_out "dev-setup with Bevy 0.19" "This setup is for Bevy 0.20"
grep -q 'bevy_brp_extras' "$sp3/Cargo.toml" && fail "dev-setup adds bevy_brp_extras 0.24 for Bevy 0.19" || pass

run dev-setup "$tmp/home"
expect_fail "dev-setup outside a Cargo project"

# Git Bash on Windows: the PowerShell script does it.
extra_env="OS=Windows_NT"
run dx-check
expect_fail "bevy.sh refuses to run on Windows"
expect_out "bevy.sh on Windows" "scripts/bevy.ps1"
extra_env=""

printf '%d passed, %d failed\n' "$passed" "$failures"
[ "$failures" -eq 0 ]
