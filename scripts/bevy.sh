#!/bin/sh
# Helper of the Vibe IDE Bevy plugin, for Linux and macOS (scripts/bevy.ps1
# is the Windows one).
#
#   bevy.sh check-deps                  Setup: the C/C++ toolchain and the
#                                       libraries Bevy links against
#   bevy.sh dx-check                    Setup: is the Dioxus CLI (dx) the version
#                                       the projects' Bevy hot-patches with?
#   bevy.sh dx-install                  Setup: install that version
#   bevy.sh brp-check                   Setup: is bevy_brp_mcp the version for
#                                       the projects' Bevy?
#   bevy.sh brp-install                 Setup: install it
#   bevy.sh dev <project> [binary] [features]
#                                       Run: dx serve --hot-patch (desktop)
#   bevy.sh run <project> [binary] [features]
#                                       Run: cargo run with the dev feature
#   bevy.sh build <project> [binary]    Run: cargo build --release
#   bevy.sh dev-setup <project>         Run: fast compiles + the dev feature (a diff)
#   bevy.sh web <project> [binary] [profile]
#                                       Run (container): wasm build, served on 4000
#
# `binary` is "auto" (the default binary) or a binary name; `features` is
# "auto" (`dev` when Cargo.toml has it), "none" or a comma-separated list.
#
# The projects are the ones enabling the plugin ($VIBE_PROJECTS, joined like
# PATH). Their Cargo.lock comes from the repository: only a well-formed
# version from it ever reaches a cargo command line.
set -u

plugin_dir=$(cd "$(dirname "$0")/.." && pwd)

say() { printf '%s\n' "$*"; }
die() { printf '%s\n' "$*" >&2; exit 1; }

not_on_windows() {
  # Git Bash's sh on Windows: the PowerShell script does this there.
  [ "${OS:-}" != "Windows_NT" ] || die "On Windows, scripts/bevy.ps1 does this."
}

# cargo's bin folder isn't always on the PATH of a fresh install.
PATH="$PATH:${CARGO_HOME:-$HOME/.cargo}/bin"
export PATH

# A crate version: 1.2.3, with an optional -pre and +build part.
valid_version() {
  printf '%s\n' "$1" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?'
}

# The versions of crate $2 in Cargo.lock $1, one per line (none: nothing).
lock_versions() {
  tr -d '\r' < "$1" | awk -v want="$2" '
    /^\[\[package\]\]/ { name = ""; next }
    /^name = "/ { name = $0; sub(/^name = "/, "", name); sub(/"[[:space:]]*$/, "", name); next }
    /^version = "/ && name == want { v = $0; sub(/^version = "/, "", v); sub(/"[[:space:]]*$/, "", v); print v; name = "" }
  ' | sort -u
}

# The single version of crate $2 in Cargo.lock $1. Returns 1 when it isn't
# there, 2 when it's there more than once or isn't a well-formed version.
lock_version() {
  vs=$(lock_versions "$1" "$2")
  [ -n "$vs" ] || return 1
  [ "$(printf '%s\n' "$vs" | wc -l | tr -d ' ')" = 1 ] || return 2
  valid_version "$vs" || return 2
  printf '%s\n' "$vs"
}

# The projects enabling the plugin, one per line.
projects() {
  [ -n "${VIBE_PROJECTS:-}" ] || return 0
  printf '%s\n' "$VIBE_PROJECTS" | tr ':' '\n'
}

# The subsecond version project $1's Bevy hot-patches with (dx must be the
# same version). From its Cargo.lock; when that has Bevy but no subsecond
# yet (no `bevy/hotpatching` feature in Cargo.toml), from resolving it with
# that feature: offline and with the lock as it is for a check ($2 =
# check), as cargo would for an install. Prints "ok <version>", "bad"
# (a malformed Cargo.lock), "nolock" or "unknown"; nothing for a project
# that doesn't use Bevy.
subsecond_of() {
  p=$1 mode=$2 lock="$1/Cargo.lock"
  [ -f "$p/Cargo.toml" ] || return 0
  if [ -f "$lock" ]; then
    v=$(lock_version "$lock" subsecond)
    case $? in
      0) say "ok $v"; return 0 ;;
      2) say bad; return 0 ;;
    esac
    lock_versions "$lock" bevy | grep -q . || return 0
  elif [ "$mode" = check ]; then
    say nolock
    return 0
  fi
  if [ "$mode" = check ]; then
    out=$(cd "$p" && cargo tree --locked --offline --features bevy/hotpatching -e normal -i subsecond --depth 0 2>/dev/null)
  else
    out=$(cd "$p" && cargo tree --features bevy/hotpatching -e normal -i subsecond --depth 0 2>/dev/null)
  fi
  v=$(printf '%s\n' "$out" | sed -n 's/^subsecond v\([^ ]*\).*/\1/p' | head -n 1)
  if [ -n "$v" ] && valid_version "$v"; then
    say "ok $v"
  elif [ -f "$lock" ] && lock_versions "$lock" bevy | grep -q .; then
    say unknown
  fi
}

# Every project's need, one "<what> <project>" line each, from function $1
# (subsecond_of or brp_of) in mode $2.
needs() {
  projects | while IFS= read -r p; do
    [ -n "$p" ] || continue
    r=$($1 "$p" "$2")
    [ -n "$r" ] && printf '%s\t%s\n' "$r" "$p"
  done
}

# The version `dx --version` reports ("dioxus 0.7.10 (57d6794)"), or nothing.
dx_version() {
  command -v dx >/dev/null 2>&1 || return 0
  dx --version 2>/dev/null | tr -d '\r' | head -n 1 | awk '{ print $2 }'
}

# Sets $want (the dx version the projects need, or empty when none does)
# from needs subsecond_of $1; dies (check: exits 1 with the reason on
# stdout) when they disagree or a Cargo.lock can't tell.
want_dx() {
  list=$(needs subsecond_of "$1")
  tab=$(printf '\t')
  bad=$(printf '%s\n' "$list" | awk -F "$tab" '$1 == "bad" { print $2 }' | paste -sd, - | sed 's/,/, /g')
  nolock=$(printf '%s\n' "$list" | awk -F "$tab" '$1 == "nolock" { print $2 }' | paste -sd, - | sed 's/,/, /g')
  unknown=$(printf '%s\n' "$list" | awk -F "$tab" '$1 == "unknown" { print $2 }' | paste -sd, - | sed 's/,/, /g')
  want=$(printf '%s\n' "$list" | awk -F "$tab" '$1 ~ /^ok / { sub(/^ok /, "", $1); print $1 }' | sort -u)
  [ -z "$bad" ] || stop "Unrecognised subsecond version in the Cargo.lock of $bad"
  [ -z "$nolock" ] || stop "No Cargo.lock in $nolock yet: press Install (it resolves the versions), or build the project once"
  [ -z "$unknown" ] || stop "Can't tell which subsecond Bevy uses in $unknown: press Install, or run ▶ dev-setup and build once"
  if [ "$(printf '%s\n' "$want" | grep -c .)" -gt 1 ]; then
    stop "The projects need different dx versions ($(printf '%s\n' "$want" | paste -sd, - | sed 's/,/, /g')): only one can be installed; update their Bevy to the same version"
  fi
}

# ": no Bevy in <the projects' folders>", or nothing without projects: a
# check's "no project uses Bevy" says where it looked (the main checkouts:
# a game only on a session branch isn't there yet).
looked_in() {
  l=$(projects | grep . | paste -sd, - | sed 's/,/, /g')
  [ -z "$l" ] || printf ': no Bevy in the Cargo.lock of %s' "$l"
}

# A check's failure: the reason on stdout (Setup shows it), exit 1.
stop() { say "$*"; exit 1; }

cmd_dx_check() {
  not_on_windows
  want_dx check
  have=$(dx_version)
  if [ -z "$want" ]; then
    # Nothing to match yet: not a failure (it's checked again when a
    # project is enabled).
    [ -n "$have" ] && { say "dx $have (no project uses Bevy yet$(looked_in))"; return 0; }
    say "No project uses Bevy yet$(looked_in) (dx isn't needed; ▶ dev installs it)"
    return 0
  fi
  [ -n "$have" ] || stop "dx isn't installed: the projects need dx $want"
  [ "$have" = "$want" ] || stop "dx $have is installed, the projects' Bevy hot-patches with $want"
  say "dx $have (matches subsecond $want)"
}

cmd_dx_install() {
  not_on_windows
  command -v cargo >/dev/null 2>&1 || die "Rust (cargo) isn't installed: install it first (Rust, in Settings > Server setup)."
  want_dx install
  [ -n "$want" ] || die "No project enabling the plugin uses Bevy: nothing to install."
  install_dx "$want"
}

# Install dx $1 (a checked version) unless `dx --version` already says it.
install_dx() {
  if [ "$(dx_version)" = "$1" ]; then
    say "dx $1 is installed."
    return 0
  fi
  if cargo binstall -V >/dev/null 2>&1; then
    say "Installing dx $1 (prebuilt, with cargo-binstall)..."
    cargo binstall -y "dioxus-cli@$1"
  fi
  if [ "$(dx_version)" != "$1" ]; then
    say "Building dx $1 from source: this takes 10 minutes or more (cargo install cargo-binstall makes it seconds next time)."
    cargo install dioxus-cli --version "$1" --locked || die "Couldn't install dx $1."
  fi
  [ "$(dx_version)" = "$1" ] || die "dx $1 was installed, but \`dx --version\` says $(dx_version): is another dx first on the PATH?"
  say "dx $1 is installed: done."
}

# The bevy_brp_mcp versions for a Bevy version ("0.20.1"): a cargo version
# requirement, and how to show it. Its compatibility table:
# https://github.com/natepiano/bevy_brp/tree/main/mcp#bevy-compatibility
brp_req() {
  case $1 in
    0.20.*) say "~0.24 0.24.x" ;;
    0.19.*) say "=0.22.10 0.22.10" ;;
    0.18.*) say "=0.19.0 0.19.0" ;;
    0.17.*) say "=0.17.2 0.17.2" ;;
    0.16.*) say "~0.1 0.1.x" ;;
    *) return 1 ;;
  esac
}

# Whether bevy_brp_mcp version $1 meets requirement $2 (~x.y or =x.y.z).
brp_meets() {
  case $2 in
    "~"*) case $1 in "${2#\~}".*) return 0 ;; esac; return 1 ;;
    "="*) [ "$1" = "${2#=}" ] ;;
  esac
}

# The bevy_brp_mcp version project $1 needs: "ok <requirement> <shown>",
# "bad", "nolock" or "old <bevy version>"; nothing when it doesn't use Bevy.
brp_of() {
  p=$1 lock="$1/Cargo.lock"
  [ -f "$p/Cargo.toml" ] || return 0
  if [ ! -f "$lock" ]; then
    grep -q 'bevy' "$p/Cargo.toml" && say nolock
    return 0
  fi
  v=$(lock_version "$lock" bevy)
  case $? in
    1) return 0 ;;
    2) say bad; return 0 ;;
  esac
  r=$(brp_req "$v") || { say "old $v"; return 0; }
  say "ok $r"
}

# The installed bevy_brp_mcp version (from `cargo install --list`), or
# nothing.
brp_version() {
  cargo install --list 2>/dev/null | tr -d '\r' | sed -n 's/^bevy_brp_mcp v\([^ :]*\).*/\1/p' | head -n 1
}

# Sets $req and $shown (empty when no project uses Bevy); stops when the
# projects can't tell or disagree.
want_brp() {
  list=$(needs brp_of "$1")
  tab=$(printf '\t')
  bad=$(printf '%s\n' "$list" | awk -F "$tab" '$1 == "bad" { print $2 }' | paste -sd, - | sed 's/,/, /g')
  nolock=$(printf '%s\n' "$list" | awk -F "$tab" '$1 == "nolock" { print $2 }' | paste -sd, - | sed 's/,/, /g')
  old=$(printf '%s\n' "$list" | awk -F "$tab" '$1 ~ /^old / { sub(/^old /, "", $1); print "Bevy " $1 " in " $2 }' | paste -sd, - | sed 's/,/, /g')
  reqs=$(printf '%s\n' "$list" | awk -F "$tab" '$1 ~ /^ok / { sub(/^ok /, "", $1); print $1 }' | sort -u)
  [ -z "$bad" ] || stop "Unrecognised Bevy version in the Cargo.lock of $bad"
  [ -z "$nolock" ] || stop "No Cargo.lock in $nolock yet: build the project once"
  [ -z "$old" ] || stop "No bevy_brp_mcp for $old (Bevy 0.16 or newer)"
  if [ "$(printf '%s\n' "$reqs" | grep -c .)" -gt 1 ]; then
    stop "The projects need different bevy_brp_mcp versions ($(printf '%s\n' "$reqs" | awk '{ print $2 }' | paste -sd, - | sed 's/,/, /g')): update their Bevy to the same version"
  fi
  req=$(printf '%s\n' "$reqs" | awk '{ print $1 }')
  shown=$(printf '%s\n' "$reqs" | awk '{ print $2 }')
}

cmd_brp_check() {
  not_on_windows
  command -v cargo >/dev/null 2>&1 || stop "Rust (cargo) isn't installed"
  want_brp check
  have=$(brp_version)
  if [ -z "$req" ]; then
    [ -n "$have" ] && { say "bevy_brp_mcp $have (no project uses Bevy yet$(looked_in))"; return 0; }
    say "No project uses Bevy yet$(looked_in) (bevy_brp_mcp isn't needed)"
    return 0
  fi
  if [ -z "$have" ]; then
    command -v bevy_brp_mcp >/dev/null 2>&1 && { say "bevy_brp_mcp (not installed by cargo: version unknown, the projects need $shown)"; return 0; }
    stop "bevy_brp_mcp isn't installed: the projects need $shown"
  fi
  brp_meets "$have" "$req" || stop "bevy_brp_mcp $have is installed, the projects' Bevy needs $shown"
  command -v bevy_brp_mcp >/dev/null 2>&1 || stop "bevy_brp_mcp $have is installed but not on the PATH (add ${CARGO_HOME:-~/.cargo}/bin to it)"
  say "bevy_brp_mcp $have (for the projects' Bevy: $shown)"
}

cmd_brp_install() {
  not_on_windows
  command -v cargo >/dev/null 2>&1 || die "Rust (cargo) isn't installed: install it first (Rust, in Settings > Server setup)."
  want_brp install
  [ -n "$req" ] || die "No project enabling the plugin uses Bevy: nothing to install."
  have=$(brp_version)
  if [ -n "$have" ] && brp_meets "$have" "$req"; then
    say "bevy_brp_mcp $have is installed."
    return 0
  fi
  if cargo binstall -V >/dev/null 2>&1; then
    say "Installing bevy_brp_mcp $shown (with cargo-binstall; it builds from source when there's no prebuilt one)..."
    cargo binstall -y "bevy_brp_mcp@$req"
    have=$(brp_version)
  fi
  if [ -z "$have" ] || ! brp_meets "$have" "$req"; then
    say "Building bevy_brp_mcp $shown from source: this takes about 5 minutes."
    cargo install bevy_brp_mcp --version "$req" --locked || die "Couldn't install bevy_brp_mcp $shown."
  fi
  say "bevy_brp_mcp $(brp_version) is installed: done. Claude sessions started from now on get it."
}

# Missing Linux build dependencies, space-separated (pkg-config names of
# the libraries).
linux_missing() {
  m=""
  command -v cc >/dev/null 2>&1 || command -v clang >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1 || m="$m cc"
  if command -v pkg-config >/dev/null 2>&1; then
    for lib in alsa libudev wayland-client xkbcommon; do
      pkg-config --exists "$lib" 2>/dev/null || m="$m $lib"
    done
  else
    m="$m pkg-config"
  fi
  printf '%s\n' "${m# }"
}

cmd_check_deps() {
  not_on_windows
  case "$(uname -s)" in
    Darwin)
      xcode-select -p >/dev/null 2>&1 || stop "The Xcode Command Line Tools aren't installed"
      say "Xcode Command Line Tools ($(xcode-select -p))"
      ;;
    *)
      m=$(linux_missing)
      [ -z "$m" ] || stop "Missing: $m"
      say "C compiler, pkg-config, ALSA, udev, Wayland and xkbcommon are installed"
      ;;
  esac
}

need_project() {
  [ -f "$1/Cargo.toml" ] || die "$1 is not a Cargo project (no Cargo.toml)."
  grep -q 'bevy' "$1/Cargo.toml" || say "(Cargo.toml doesn't mention bevy: is this a Bevy project?)"
}

# Whether Cargo.toml $1 has a feature named $2.
has_feature() {
  tr -d '\r' < "$1" | awk -v want="$2" '
    /^[[:space:]]*\[/ { in_features = ($0 ~ /^[[:space:]]*\[features\][[:space:]]*(#.*)?$/); next }
    in_features { k = $0; sub(/^[[:space:]]*/, "", k); sub(/[[:space:]]*=.*$/, "", k); gsub(/"/, "", k); if (k == want) { found = 1 } }
    END { exit !found }
  '
}

# The extra Cargo features of a run: $2 is "auto" (the project's `dev`
# feature, when it has one), "none", or a comma-separated list.
features_for() {
  case $2 in
    auto)
      if has_feature "$1/Cargo.toml" dev; then
        say dev
      else
        say "(No \`dev\` feature in Cargo.toml: run ▶ dev-setup for Claude's BRP tools. Running without it.)" >&2
      fi
      ;;
    none|'') ;;
    *)
      printf '%s\n' "$2" | grep -Eqx '[A-Za-z0-9_][A-Za-z0-9_+/-]*(,[A-Za-z0-9_][A-Za-z0-9_+/-]*)*' ||
        die "features must be a comma-separated list of Cargo features like dev,my_feature (got: $2)."
      say "$2"
      ;;
  esac
}

# Fails unless $1 is "auto" or a binary name.
check_bin() {
  [ "$1" = auto ] && return 0
  printf '%s\n' "$1" | grep -Eqx '[A-Za-z0-9_][A-Za-z0-9_-]*' || die "bin must be a binary name like my-game (got: $1)."
}

# Run: the hot-patched dev loop. dx rebuilds the binary crate on save and
# patches the running game; BEVY_ASSET_ROOT points the asset server (and
# its file watcher) at the worktree's assets/.
cmd_dev() {
  p=${1:?usage: bevy.sh dev <project> [bin] [features]}
  bin=${2:-auto}
  feats=$(features_for "$p" "${3:-auto}") || exit 1
  check_bin "$bin"
  need_project "$p"
  # dx must be the subsecond version of this worktree's Bevy: install it
  # when it's missing or another one (Settings only sees main checkouts).
  r=$(subsecond_of "$p" install)
  case $r in
    "ok "*)
      [ "$(dx_version)" = "${r#ok }" ] || {
        command -v cargo >/dev/null 2>&1 || die "Rust (cargo) isn't installed: install it in Settings > Server setup (Bevy plugin)."
        say "This project's Bevy hot-patches with subsecond ${r#ok }: installing dx ${r#ok } first."
        install_dx "${r#ok }"
      }
      ;;
    bad) die "Unrecognised subsecond version in $p/Cargo.lock." ;;
    *)
      command -v dx >/dev/null 2>&1 ||
        die "dx (the Dioxus CLI) isn't installed, and which version this project needs can't be told (no subsecond in Cargo.lock): build the project once, or use ▶ run."
      ;;
  esac
  have=$(dx_version)
  all="bevy/hotpatching,bevy/file_watcher${feats:+,$feats}"
  BEVY_ASSET_ROOT=$p
  export BEVY_ASSET_ROOT
  cd "$p" || exit 1
  say "Hot-patched dev loop: dx $have serve --hot-patch, features $all"
  say "Edits to system bodies are patched in; a changed system signature or struct needs a restart (run dev again)."
  set -- serve --hot-patch --interactive false --features "$all"
  [ "$bin" = auto ] || set -- "$@" --bin "$bin"
  exec dx "$@"
}

# Run: plain `cargo run`, with assets reloading.
cmd_run() {
  p=${1:?usage: bevy.sh run <project> [bin] [features]}
  bin=${2:-auto}
  feats=$(features_for "$p" "${3:-auto}") || exit 1
  check_bin "$bin"
  need_project "$p"
  command -v cargo >/dev/null 2>&1 || die "Rust (cargo) isn't installed: install it in Settings > Server setup (Bevy plugin)."
  cd "$p" || exit 1
  set -- run --features "bevy/file_watcher${feats:+,$feats}"
  [ "$bin" = auto ] || set -- "$@" --bin "$bin"
  exec cargo "$@"
}

# Run: a release build (no `dev` feature).
cmd_build() {
  p=${1:?usage: bevy.sh build <project> [bin]}
  bin=${2:-auto}
  check_bin "$bin"
  need_project "$p"
  command -v cargo >/dev/null 2>&1 || die "Rust (cargo) isn't installed: install it in Settings > Server setup (Bevy plugin)."
  cd "$p" || exit 1
  set -- build --release
  [ "$bin" = auto ] || set -- "$@" --bin "$bin"
  cargo "$@" || exit $?
  say "Built in ${CARGO_TARGET_DIR:-target}/release/ (ship it with the assets/ folder next to it)."
}

# The [package] name in Cargo.toml $1.
package_name() {
  tr -d '\r' < "$1" | awk '
    /^[[:space:]]*\[/ { in_package = ($0 ~ /^[[:space:]]*\[package\][[:space:]]*(#.*)?$/); next }
    in_package && /^[[:space:]]*name[[:space:]]*=/ { n = $0; sub(/^[^=]*=[[:space:]]*"/, "", n); sub(/".*$/, "", n); print n; exit }
  '
}

# The port the web build is served on in its container (plugin.toml's
# bevy-web `ports` publishes it).
web_port=4000

# Run (in a container on the server): build the game for the web and serve
# it. cargo's home and target dir are in the project's run cache (/cache),
# so Bevy is built once, not on every run; wasm-bindgen-cli is installed
# there in the version the project's Cargo.lock has.
cmd_web() {
  p=${1:?usage: bevy.sh web <project> [bin] [profile]}
  bin=${2:-auto}
  profile=${3:-release}
  check_bin "$bin"
  printf '%s\n' "$profile" | grep -Eqx '[A-Za-z0-9_][A-Za-z0-9_-]*' || die "profile must be a Cargo profile like dev or release (got: $profile)."
  # Commands run in the session's own path of the worktree (the cache
  # remembers which tree built last); $p is the same folder.
  [ . -ef "$p" ] || cd "$p" || exit 1
  [ -f Cargo.toml ] || die "$p is not a Cargo project (no Cargo.toml)."
  command -v cargo >/dev/null 2>&1 || die "No cargo here: the bevy-web module runs in the rust image."
  command -v python3 >/dev/null 2>&1 || die "No python3 here to serve the game: the bevy-web module runs in the rust:1-bookworm image."
  if [ -d /cache ]; then
    CARGO_HOME=${CARGO_HOME:-/cache/cargo}
    CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-/cache/target/bevy-web}
  fi
  CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$PWD/target}
  export CARGO_HOME CARGO_TARGET_DIR
  [ -z "${CARGO_HOME:-}" ] || PATH="$CARGO_HOME/bin:$PATH"
  export PATH
  if [ "$bin" = auto ]; then
    bin=$(package_name Cargo.toml)
    printf '%s\n' "$bin" | grep -Eqx '[A-Za-z0-9_][A-Za-z0-9_-]*' || die "Can't tell the binary's name from Cargo.toml: give the target a bin."
  fi
  case $profile in
    dev) dir=debug ;;
    *) dir=$profile ;;
  esac

  # Every session of the project shares the cache's target dir: one build
  # at a time, and when another tree built last, refresh this tree's mtimes
  # so cargo rebuilds what differs (as Vibe IDE's cargo module does).
  mkdir -p "$CARGO_TARGET_DIR" || exit 1
  exec 9>>"$CARGO_TARGET_DIR/.vibe-run.lock"
  if command -v flock >/dev/null 2>&1; then flock 9; fi
  if [ "$(cat "$CARGO_TARGET_DIR/.vibe-run-tree" 2>/dev/null)" != "$PWD" ]; then
    { git ls-files -z -co --exclude-standard 2>/dev/null || find . -name target -prune -o -name .git -prune -o -type f -print0; } | xargs -0 -r touch -c || true
    printf '%s\n' "$PWD" > "$CARGO_TARGET_DIR/.vibe-run-tree"
  fi

  if ! rustup target list --installed 2>/dev/null | grep -qx wasm32-unknown-unknown; then
    say "Adding the wasm32-unknown-unknown target..."
    rustup target add wasm32-unknown-unknown || exit 1
  fi
  say "Building $bin for the web ($profile profile; the first build of Bevy takes a while)..."
  # No debug info: it makes a dev build's .wasm hundreds of MB for the
  # browser to download, and the browser can't use it anyway.
  pvar=$(printf '%s' "$profile" | tr 'a-z-' 'A-Z_')
  eval "CARGO_PROFILE_${pvar}_DEBUG=false; export CARGO_PROFILE_${pvar}_DEBUG"
  cargo build --target wasm32-unknown-unknown --profile "$profile" --bin "$bin" || exit 1
  wasm="$CARGO_TARGET_DIR/wasm32-unknown-unknown/$dir/$bin.wasm"
  [ -f "$wasm" ] || die "The build made no $wasm"

  # wasm-bindgen-cli must be the version of the wasm-bindgen crate.
  v=$(lock_version Cargo.lock wasm-bindgen)
  case $? in
    1) die "No wasm-bindgen in Cargo.lock: is this a Bevy project?" ;;
    2) die "Unrecognised wasm-bindgen version in Cargo.lock." ;;
  esac
  have=$(wasm-bindgen --version 2>/dev/null | awk '{ print $2 }')
  if [ "$have" != "$v" ]; then
    say "Installing wasm-bindgen-cli $v (once per version, kept in the run cache)..."
    cargo install wasm-bindgen-cli --version "$v" --locked || exit 1
  fi
  out="$CARGO_TARGET_DIR/web/$bin"
  rm -rf "$out"
  mkdir -p "$out" || exit 1
  # (No name section: it is half the size of a release build.)
  wasm-bindgen --target web --no-typescript --remove-name-section --out-dir "$out" --out-name game "$wasm" || exit 1
  if [ -f web/index.html ]; then
    cp -R web/. "$out/"
  else
    cp "$plugin_dir/templates/web/index.html" "$out/index.html"
  fi
  [ -d assets ] && ln -s "$PWD/assets" "$out/assets"
  # Done building: let another session build while this one serves.
  exec 9>&-
  say "Serving the game on port $web_port: open the Game link in ▶ Run. Edits need a rerun (rebuild) and a page reload."
  exec python3 "$plugin_dir/scripts/web_serve.py" "$web_port" "$out"
}

# Whether TOML file $1 has a table header matching extended regex $2 (the
# part between the brackets).
has_table() {
  tr -d '\r' < "$1" | grep -Eq "^[[:space:]]*\[$2\][[:space:]]*(#.*)?$"
}

# Append template $1 to file $2 (after a line break if it lacks one).
append() {
  [ -z "$(tail -c 1 "$2")" ] || printf '\n' >> "$2"
  cat "$1" >> "$2"
}

# Print template $1 indented, as what to add by hand.
show() {
  sed 's/^/    /' "$1"
}

# Run (desktop): the fast-compile and dev-feature setup, written into the
# worktree as a diff to review. Existing files are never overwritten, and
# Cargo.toml only gets tables it doesn't have; anything else is printed
# for you to add.
cmd_dev_setup() {
  p=${1:?usage: bevy.sh dev-setup <project>}
  need_project "$p"
  cd "$p" || exit 1
  t="$plugin_dir/templates"
  manual=0

  if [ -e .cargo/config.toml ]; then
    say ".cargo/config.toml exists: add what it lacks of this (fast linking):"
    show "$t/cargo-config.toml"
    manual=1
  else
    mkdir -p .cargo && cp "$t/cargo-config.toml" .cargo/config.toml || exit 1
    say "Created .cargo/config.toml (fast linking)"
  fi

  if has_table Cargo.toml 'profile\.dev' || has_table Cargo.toml 'profile\.dev\.package\."\*"'; then
    say "Cargo.toml has [profile.dev] settings: make sure it has these:"
    show "$t/cargo-profiles.toml"
    manual=1
  else
    append "$t/cargo-profiles.toml" Cargo.toml
    say "Cargo.toml: added [profile.dev] opt-level = 1 and opt-level = 3 for dependencies"
  fi

  bevy=""
  [ -f Cargo.lock ] && bevy=$(lock_version Cargo.lock bevy)
  case $bevy in
    ''|0.20.*) brp_ok=1 ;;
    *) brp_ok=0 ;;
  esac
  if [ "$brp_ok" = 0 ]; then
    say "This setup is for Bevy 0.20 (Cargo.lock has $bevy): add a \`dev\` feature with bevy/dynamic_linking, bevy/bevy_remote and bevy/hotpatching, and the bevy_brp_extras for your Bevy (https://github.com/natepiano/bevy_brp), by hand."
    manual=1
  else
    if grep -q 'bevy_brp_extras' Cargo.toml; then
      say "Cargo.toml already has bevy_brp_extras: make sure it is optional = true (the dev feature turns it on)."
    else
      append "$t/cargo-brp-extras.toml" Cargo.toml
      say "Cargo.toml: added bevy_brp_extras 0.24 (optional)"
    fi
    if ! has_table Cargo.toml features; then
      append "$t/cargo-dev-feature.toml" Cargo.toml
      say "Cargo.toml: added the dev feature (dynamic linking, BRP, hot patching)"
    elif has_feature Cargo.toml dev; then
      say "Cargo.toml has a dev feature: make sure it has these:"
      grep '^dev = ' "$t/cargo-dev-feature.toml" | sed 's/^/    /'
      manual=1
    else
      say "Cargo.toml has a [features] table: add this line to it:"
      grep '^dev = ' "$t/cargo-dev-feature.toml" | sed 's/^/    /'
      manual=1
    fi
  fi

  if [ -e src/dev_tools.rs ]; then
    say "src/dev_tools.rs exists: it should add bevy_brp_extras::BrpExtrasPlugin under #[cfg(feature = \"dev\")], like:"
    show "$t/dev_tools.rs"
    manual=1
  elif [ -d src ]; then
    cp "$t/dev_tools.rs" src/dev_tools.rs || exit 1
    say "Created src/dev_tools.rs (DevToolsPlugin: BRP for Claude, with the dev feature)"
  fi
  if ! grep -q 'dev_tools' src/main.rs 2>/dev/null; then
    say "Add to src/main.rs:  mod dev_tools;  and, on the App,  .add_plugins(dev_tools::DevToolsPlugin)"
    manual=1
  fi

  say ""
  say "Review the changes (git diff), then commit them. Run dev for the hot-patched loop."
  [ "$manual" = 0 ] || say "Some steps above need you (or Claude) to finish them by hand."
}

case "${1:-}" in
  check-deps) cmd_check_deps ;;
  dev-setup) shift; not_on_windows; cmd_dev_setup "$@" ;;
  dx-check) cmd_dx_check ;;
  dx-install) cmd_dx_install ;;
  brp-check) cmd_brp_check ;;
  brp-install) cmd_brp_install ;;
  dev) shift; not_on_windows; cmd_dev "$@" ;;
  run) shift; not_on_windows; cmd_run "$@" ;;
  build) shift; not_on_windows; cmd_build "$@" ;;
  web) shift; cmd_web "$@" ;;
  *) die "usage: bevy.sh check-deps|dx-check|dx-install|brp-check|brp-install|dev-setup <project>|dev <project> [bin] [features]|run <project> [bin] [features]|build <project> [bin]|web <project> [bin] [profile]" ;;
esac
