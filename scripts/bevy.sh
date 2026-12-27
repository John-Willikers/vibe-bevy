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

# A check's failure: the reason on stdout (Setup shows it), exit 1.
stop() { say "$*"; exit 1; }

cmd_dx_check() {
  not_on_windows
  want_dx check
  have=$(dx_version)
  if [ -z "$want" ]; then
    # Nothing to match yet: not a failure (it's checked again when a
    # project is enabled).
    [ -n "$have" ] && { say "dx $have (no project uses Bevy yet)"; return 0; }
    say "No project uses Bevy yet (dx isn't needed)"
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
  if [ "$(dx_version)" = "$want" ]; then
    say "dx $want is installed."
    return 0
  fi
  if cargo binstall -V >/dev/null 2>&1; then
    say "Installing dx $want (prebuilt, with cargo-binstall)..."
    cargo binstall -y "dioxus-cli@$want"
  fi
  if [ "$(dx_version)" != "$want" ]; then
    say "Building dx $want from source: this takes 10 minutes or more (cargo install cargo-binstall makes it seconds next time)."
    cargo install dioxus-cli --version "$want" --locked || die "Couldn't install dx $want."
  fi
  [ "$(dx_version)" = "$want" ] || die "dx $want was installed, but \`dx --version\` says $(dx_version): is another dx first on the PATH?"
  say "dx $want is installed: done."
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
    [ -n "$have" ] && { say "bevy_brp_mcp $have (no project uses Bevy yet)"; return 0; }
    say "No project uses Bevy yet (bevy_brp_mcp isn't needed)"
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

case "${1:-}" in
  check-deps) cmd_check_deps ;;
  dx-check) cmd_dx_check ;;
  dx-install) cmd_dx_install ;;
  brp-check) cmd_brp_check ;;
  brp-install) cmd_brp_install ;;
  *) die "usage: bevy.sh check-deps|dx-check|dx-install|brp-check|brp-install" ;;
esac
