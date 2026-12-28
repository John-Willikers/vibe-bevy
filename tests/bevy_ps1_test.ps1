# Tests of scripts/bevy.ps1 on Windows (Windows PowerShell 5.1) against a
# fake `cargo` and `dx` (.cmd files running a Node script) that log their
# arguments. Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\bevy_ps1_test.ps1
$ErrorActionPreference = 'Continue'
$repo = Split-Path -Parent $PSScriptRoot
$script = Join-Path $repo 'scripts\bevy.ps1'
$ps = Join-Path $PSHOME 'powershell.exe'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('bevy-ps1-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null

$script:passed = 0
$script:failed = 0
function Pass { $script:passed++ }
function Fail([string]$What) { Write-Output "FAIL: $What"; $script:failed++ }

# The fake cargo: logs every call to $env:CARGO_LOG ("cargo|arg|arg|"), with
# BEVY_ASSET_ROOT for run/build. `install --list` prints state\list; `tree`
# prints $env:FAKE_TREE (fails without it); `binstall` exists when
# $env:FAKE_BINSTALL is set, and installs when it is "works"; `install` and a
# working `binstall` put a fake dx in bin\, or a line in the list.
$node = (Get-Command node -CommandType Application | Select-Object -First 1).Source
$bin = Join-Path $tmp 'bin'
$state = Join-Path $tmp 'state'
New-Item -ItemType Directory -Path $bin, $state | Out-Null
Set-Content -LiteralPath (Join-Path $bin 'fake.js') -Encoding ASCII -Value @'
const fs = require("fs");
const path = require("path");
const tool = process.argv[2];
const args = process.argv.slice(3);
const env = process.env;
const list = path.join(env.FAKE_STATE, "list");
const log = (extra) => fs.appendFileSync(env.CARGO_LOG, [tool, ...args].map((a) => a + "|").join("") + (extra || "") + "\n");
const fakeDx = (v) => fs.writeFileSync(path.join(env.FAKE_BIN, "dx.cmd"), `@"${process.execPath}" "%~dp0fake.js" dx %*\r\n`) || fs.writeFileSync(path.join(env.FAKE_BIN, "dx.version"), v);
const put = (crate, req) => {
  let v = req.replace(/^=/, "");
  if (v.startsWith("~")) v = v.slice(1) + ".9";
  if (crate === "dioxus-cli") return fakeDx(v);
  let lines = fs.existsSync(list) ? fs.readFileSync(list, "utf8").split("\n").filter((l) => l && !l.startsWith(crate + " v") && l !== "    " + crate) : [];
  lines.push(`${crate} v${v}:`, `    ${crate}`);
  fs.writeFileSync(list, lines.join("\n") + "\n");
};
if (tool === "dx") {
  if (args[0] === "--version") { console.log(`dioxus ${fs.readFileSync(path.join(env.FAKE_BIN, "dx.version"), "utf8")} (57d6794)`); process.exit(0); }
  log(" BEVY_ASSET_ROOT=" + (env.BEVY_ASSET_ROOT || ""));
  process.exit(0);
}
if (tool === "vswhere") {
  if (env.FAKE_VS) console.log(env.FAKE_VS);
  process.exit(0);
}
switch (args[0]) {
  case "--version": console.log("cargo 1.99.0 (fake)"); process.exit(0);
  case "tree":
    log();
    if (!env.FAKE_TREE) { console.error("error: no tree"); process.exit(101); }
    console.log(env.FAKE_TREE); process.exit(0);
  case "install":
    if (args[1] === "--list") { if (fs.existsSync(list)) process.stdout.write(fs.readFileSync(list, "utf8")); process.exit(0); }
    log();
    if (env.FAKE_INSTALL_FAILS) process.exit(101);
    put(args[1], args[3]); process.exit(0);
  case "binstall":
    if (!env.FAKE_BINSTALL) { console.error("error: no such command: binstall"); process.exit(101); }
    if (args[1] === "-V") { console.log("1.31.0"); process.exit(0); }
    log();
    if (env.FAKE_BINSTALL === "works") { const [c, v] = args[2].split("@"); put(c, v); }
    process.exit(0);
  default:
    log(" BEVY_ASSET_ROOT=" + (env.BEVY_ASSET_ROOT || ""));
    process.exit(0);
}
'@
Set-Content -LiteralPath (Join-Path $bin 'cargo.cmd') -Encoding ASCII -Value "@`"$node`" `"%~dp0fake.js`" cargo %*"
$vswhere = Join-Path $tmp 'vs\vswhere.cmd'
New-Item -ItemType Directory -Path (Split-Path -Parent $vswhere) | Out-Null
Set-Content -LiteralPath $vswhere -Encoding ASCII -Value "@`"$node`" `"$bin\fake.js`" vswhere %*"

function Set-FakeDx([string]$Version) {
    Set-Content -LiteralPath (Join-Path $bin 'dx.cmd') -Encoding ASCII -Value "@`"$node`" `"%~dp0fake.js`" dx %*"
    [IO.File]::WriteAllText((Join-Path $bin 'dx.version'), $Version)
}
function Remove-FakeDx { Remove-Item -LiteralPath (Join-Path $bin 'dx.cmd') -ErrorAction SilentlyContinue }

$log = Join-Path $tmp 'cargo.log'
$sysPath = "$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
$home2 = Join-Path $tmp 'home'
New-Item -ItemType Directory -Path $home2 | Out-Null

# Runs the helper with PATH = the fakes + the system folders, USERPROFILE in
# $tmp, no CARGO_HOME; sets $script:out and $script:status.
function Run([string[]]$Arguments, [hashtable]$Env = @{}) {
    Set-Content -LiteralPath $log -Value $null
    $saved = @{}
    $vars = @{
        PATH = "$bin;$sysPath"
        CARGO_LOG = $log
        FAKE_STATE = $state
        FAKE_BIN = $bin
        USERPROFILE = $home2
        CARGO_HOME = $null
        VIBE_PROJECTS = $null
        FAKE_TREE = $null
        FAKE_BINSTALL = $null
        FAKE_INSTALL_FAILS = $null
        FAKE_VS = $null
        VSWHERE = $vswhere
    }
    foreach ($k in $Env.Keys) { $vars[$k] = $Env[$k] }
    foreach ($k in $vars.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k)
        [Environment]::SetEnvironmentVariable($k, $vars[$k])
    }
    try {
        $script:out = (& $ps -NoProfile -ExecutionPolicy Bypass -File $script @Arguments 2>&1 | Out-String)
        $script:status = $LASTEXITCODE
    } finally {
        foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    }
}

function ExpectOk([string]$What) { if ($script:status -eq 0) { Pass } else { Fail "${What}: exit $($script:status): $($script:out)" } }
function ExpectFail([string]$What) { if ($script:status -ne 0) { Pass } else { Fail "${What}: should fail: $($script:out)" } }
function ExpectOut([string]$What, [string]$Text) {
    if ($script:out.Contains($Text)) { Pass } else { Fail "${What}: output lacks `"$Text`": $($script:out)" }
}
function ExpectLog([string]$What, [string]$Want) {
    $got = ''
    if (Test-Path -LiteralPath $log) { $got = ([IO.File]::ReadAllText($log)).Trim() -replace "`r`n", "`n" }
    if ($got -ceq $Want) { Pass } else { Fail "${What}: got `"$got`", want `"$Want`"" }
}

# A Cargo.lock with the given name/version pairs.
function Write-Lock([string]$File, [string[]]$Packages) {
    $text = "# This file is automatically @generated by Cargo.`nversion = 4`n"
    for ($i = 0; $i -lt $Packages.Count; $i += 2) {
        $text += "`n[[package]]`nname = `"$($Packages[$i])`"`nversion = `"$($Packages[$i + 1])`"`nsource = `"registry+https://github.com/rust-lang/crates.io-index`"`n"
    }
    [IO.File]::WriteAllText($File, $text)
}
function New-Project([string]$Name, [string[]]$Lock) {
    $p = Join-Path $tmp $Name
    New-Item -ItemType Directory -Path (Join-Path $p 'src') | Out-Null
    [IO.File]::WriteAllText((Join-Path $p 'Cargo.toml'), "[package]`nname = `"my-game`"`nversion = `"0.1.0`"`nedition = `"2024`"`n`n[dependencies]`nbevy = `"0.20`"`n")
    if ($Lock) { Write-Lock (Join-Path $p 'Cargo.lock') $Lock }
    return $p
}

$game = New-Project 'my game' @('bevy', '0.20.1', 'subsecond', '0.7.10', 'wasm-bindgen', '0.2.131')
$fresh = New-Project 'fresh' @('bevy', '0.20.1', 'wasm-bindgen', '0.2.131')
$nolock = New-Project 'nolock' $null
$plain = Join-Path $tmp 'plain'
New-Item -ItemType Directory -Path $plain | Out-Null
[IO.File]::WriteAllText((Join-Path $plain 'Cargo.toml'), "[package]`nname = `"tool`"`nversion = `"0.1.0`"`n")
Write-Lock (Join-Path $plain 'Cargo.lock') @('serde', '1.0.200')
$evil = New-Project 'evil' @('bevy', '0.20.1', 'subsecond', '0.7.10; rm -rf ~')
$old = New-Project 'old' @('bevy', '0.15.3')
$newer = New-Project 'newer' @('bevy', '0.20.1', 'subsecond', '0.7.12')

# --- dx-check ---
Run @('dx-check') @{ VIBE_PROJECTS = "$game;$plain" }
ExpectFail 'dx-check without dx'
ExpectOut 'dx-check without dx' "dx isn't installed: the projects need dx 0.7.10"

Set-FakeDx '0.7.10'
Run @('dx-check') @{ VIBE_PROJECTS = "$game;$plain" }
ExpectOk 'dx-check with the matching dx'
ExpectOut 'dx-check' 'dx 0.7.10 (matches subsecond 0.7.10)'
# Vibe IDE can pass Windows verbatim paths (\\?\C:\...).
Run @('dx-check') @{ VIBE_PROJECTS = "\\?\$game;$plain" }
ExpectOk 'dx-check with a verbatim project path'
ExpectOut 'dx-check with a verbatim path' 'dx 0.7.10 (matches subsecond 0.7.10)'
if (-not $script:out.Contains('Join-Path')) { Pass } else { Fail "dx-check with a verbatim path: $($script:out)" }

Set-FakeDx '0.7.12'
Run @('dx-check') @{ VIBE_PROJECTS = $game }
ExpectFail 'dx-check with another dx'
ExpectOut 'dx-check with another dx' "dx 0.7.12 is installed, the projects' Bevy hot-patches with 0.7.10"

Run @('dx-check') @{ VIBE_PROJECTS = $plain }
ExpectOk 'dx-check with no Bevy project'
Remove-FakeDx
Run @('dx-check')
ExpectOk 'dx-check with no project'

Run @('dx-check') @{ VIBE_PROJECTS = $evil }
ExpectFail 'dx-check refuses a malformed version'
ExpectOut 'dx-check malformed' "Unrecognised subsecond version in the Cargo.lock of $evil"
ExpectLog 'dx-check never passes a malformed version on' ''

Run @('dx-check') @{ VIBE_PROJECTS = $nolock }
ExpectFail 'dx-check without a Cargo.lock'
ExpectOut 'dx-check without a Cargo.lock' "No Cargo.lock in $nolock yet"

Set-FakeDx '0.7.10'
Run @('dx-check') @{ VIBE_PROJECTS = $fresh; FAKE_TREE = 'subsecond v0.7.10' }
ExpectOk 'dx-check resolves subsecond when the lock has none'
ExpectLog 'dx-check resolves offline' 'cargo|tree|--locked|--offline|--features|bevy/hotpatching|-e|normal|-i|subsecond|--depth|0|'
Run @('dx-check') @{ VIBE_PROJECTS = $fresh; FAKE_TREE = 'subsecond v0.7.10&calc' }
ExpectFail 'dx-check refuses a malformed resolved version'
Run @('dx-check') @{ VIBE_PROJECTS = $fresh }
ExpectFail 'dx-check when resolving fails'
ExpectOut 'dx-check when resolving fails' "Can't tell which subsecond Bevy uses in $fresh"

Run @('dx-check') @{ VIBE_PROJECTS = "$game;$newer" }
ExpectFail 'dx-check with projects that disagree'
ExpectOut 'dx-check disagree' 'different dx versions (0.7.10, 0.7.12)'

# --- dx-install ---
Remove-FakeDx
Run @('dx-install') @{ VIBE_PROJECTS = $game }
ExpectOk 'dx-install without cargo-binstall'
ExpectLog 'dx-install builds that version' 'cargo|install|dioxus-cli|--version|0.7.10|--locked|'
Run @('dx-check') @{ VIBE_PROJECTS = $game }
ExpectOk 'dx-check after dx-install'
Run @('dx-install') @{ VIBE_PROJECTS = $game }
ExpectOut 'dx-install again' 'dx 0.7.10 is installed.'
ExpectLog 'dx-install again installs nothing' ''

Remove-FakeDx
Run @('dx-install') @{ VIBE_PROJECTS = "\\?\$game" }
ExpectOk 'dx-install with a verbatim project path'
ExpectLog 'dx-install with a verbatim path' 'cargo|install|dioxus-cli|--version|0.7.10|--locked|'

Remove-FakeDx
Run @('dx-install') @{ VIBE_PROJECTS = $game; FAKE_BINSTALL = 'works' }
ExpectOk 'dx-install with cargo-binstall'
ExpectLog 'dx-install uses cargo-binstall' 'cargo|binstall|-y|dioxus-cli@0.7.10|'

Remove-FakeDx
Run @('dx-install') @{ VIBE_PROJECTS = $game; FAKE_INSTALL_FAILS = '1' }
ExpectFail 'dx-install when cargo install fails'

Run @('dx-install') @{ VIBE_PROJECTS = $evil }
ExpectFail 'dx-install refuses a malformed version'
ExpectLog 'dx-install never runs cargo with it' ''

Run @('dx-install') @{ VIBE_PROJECTS = $nolock; FAKE_TREE = 'subsecond v0.7.10' }
ExpectOk 'dx-install resolves a project without a Cargo.lock'
ExpectLog 'dx-install resolves online' "cargo|tree|--features|bevy/hotpatching|-e|normal|-i|subsecond|--depth|0|`ncargo|install|dioxus-cli|--version|0.7.10|--locked|"

# --- brp-check / brp-install ---
Run @('brp-check') @{ VIBE_PROJECTS = "$game;$plain" }
ExpectFail 'brp-check without bevy_brp_mcp'
ExpectOut 'brp-check without it' "bevy_brp_mcp isn't installed: the projects need 0.24.x"
Run @('brp-install') @{ VIBE_PROJECTS = $game }
ExpectOk 'brp-install'
ExpectLog 'brp-install picks 0.24.x for Bevy 0.20' 'cargo|install|bevy_brp_mcp|--version|~0.24|--locked|'
Set-Content -LiteralPath (Join-Path $bin 'bevy_brp_mcp.cmd') -Encoding ASCII -Value '@exit /b 0'
Run @('brp-check') @{ VIBE_PROJECTS = $game }
ExpectOk 'brp-check after brp-install'
ExpectOut 'brp-check' "bevy_brp_mcp 0.24.9 (for the projects' Bevy: 0.24.x)"
Run @('brp-check') @{ VIBE_PROJECTS = "\\?\$game" }
ExpectOk 'brp-check with a verbatim project path'
ExpectOut 'brp-check with a verbatim path' "bevy_brp_mcp 0.24.9 (for the projects' Bevy: 0.24.x)"

[IO.File]::WriteAllText((Join-Path $state 'list'), "bevy_brp_mcp v0.22.10:`n    bevy_brp_mcp`n")
Run @('brp-check') @{ VIBE_PROJECTS = $game }
ExpectFail 'brp-check with the version for another Bevy'
Run @('brp-install') @{ VIBE_PROJECTS = $game; FAKE_BINSTALL = 'works' }
ExpectOk 'brp-install with cargo-binstall'
ExpectLog 'brp-install uses cargo-binstall' 'cargo|binstall|-y|bevy_brp_mcp@~0.24|'

Run @('brp-check') @{ VIBE_PROJECTS = $old }
ExpectFail 'brp-check with Bevy 0.15'
ExpectOut 'brp-check with Bevy 0.15' 'No bevy_brp_mcp for Bevy 0.15.3'

Write-Lock (Join-Path $evil 'Cargo.lock') @('bevy', '0.20.1"; x')
Run @('brp-install') @{ VIBE_PROJECTS = $evil }
ExpectFail 'brp-install refuses a malformed Bevy version'
ExpectLog 'brp-install never runs cargo with it' ''

Run @('brp-check') @{ VIBE_PROJECTS = $plain }
ExpectOk 'brp-check with no Bevy project'
ExpectOut 'brp-check names where it looked' "No project uses Bevy yet: no Bevy in the Cargo.lock of $plain (bevy_brp_mcp isn't needed)"

# --- dev ---
Set-FakeDx '0.7.10'
Run @('dev', $game, 'auto', 'auto')
ExpectOk 'dev without a dev feature'
ExpectOut 'dev without a dev feature' 'No `dev` feature in Cargo.toml'
ExpectLog 'dev runs dx serve --hot-patch' "dx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher| BEVY_ASSET_ROOT=$game"

$devp = Join-Path $tmp 'with dev'
New-Item -ItemType Directory -Path $devp | Out-Null
[IO.File]::WriteAllText((Join-Path $devp 'Cargo.toml'), "[package]`r`nname = `"my-game`"`r`nversion = `"0.1.0`"`r`n`r`n[dependencies]`r`nbevy = `"0.20`"`r`n`r`n[features]`r`ndefault = []`r`ndev = [`"bevy/dynamic_linking`"]`r`n")
Copy-Item -LiteralPath (Join-Path $game 'Cargo.lock') -Destination (Join-Path $devp 'Cargo.lock')
Run @('dev', $devp, 'auto', 'auto')
ExpectOk 'dev with a dev feature'
ExpectLog 'dev adds the dev feature' "dx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher,dev| BEVY_ASSET_ROOT=$devp"
Run @('dev', "\\?\$devp", 'auto', 'auto')
ExpectOk 'dev with a verbatim project path'
ExpectLog 'dev with a verbatim path' "dx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher,dev| BEVY_ASSET_ROOT=$devp"
Run @('dev', $devp, 'editor', 'dev,inspector')
ExpectLog 'dev with a binary and features' "dx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher,dev,inspector|--bin|editor| BEVY_ASSET_ROOT=$devp"
foreach ($bad in @('dev inspector', 'dev&calc', '--all-features', 'dev,')) {
    Run @('dev', $devp, 'auto', $bad)
    ExpectFail "dev refuses features $bad"
    ExpectLog "dev never runs dx with features $bad" ''
}
foreach ($bad in @('--bin', 'my game', 'a\b')) {
    Run @('dev', $devp, $bad, 'auto')
    ExpectFail "dev refuses binary $bad"
    ExpectLog "dev never runs dx with binary $bad" ''
}
Set-FakeDx '0.7.12'
Run @('dev', $devp, 'auto', 'auto')
ExpectOk "dev with a dx that doesn't match"
ExpectOut "dev with a dx that doesn't match" 'installing dx 0.7.10 first'
ExpectLog 'dev installs the matching dx, then starts it' "cargo|install|dioxus-cli|--version|0.7.10|--locked|`ndx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher,dev| BEVY_ASSET_ROOT=$devp"
Remove-FakeDx
Run @('dev', $devp, 'auto', 'auto')
ExpectOk 'dev without dx'
ExpectLog 'dev without dx installs it (not in VIBE_PROJECTS: a session worktree)' "cargo|install|dioxus-cli|--version|0.7.10|--locked|`ndx|serve|--hot-patch|--interactive|false|--features|bevy/hotpatching,bevy/file_watcher,dev| BEVY_ASSET_ROOT=$devp"
Remove-FakeDx
Run @('dev', $devp, 'auto', 'auto') @{ FAKE_INSTALL_FAILS = '1' }
ExpectFail 'dev when installing dx fails'
ExpectOut 'dev when installing dx fails' "Couldn't install dx 0.7.10"
$nosub = Join-Path $tmp 'no subsecond'
New-Item -ItemType Directory -Path $nosub | Out-Null
Copy-Item -LiteralPath (Join-Path $devp 'Cargo.toml') -Destination (Join-Path $nosub 'Cargo.toml')
Write-Lock (Join-Path $nosub 'Cargo.lock') @('bevy', '0.20.1')
Run @('dev', $nosub, 'auto', 'auto')
ExpectFail "dev without dx when the version can't be told"
ExpectOut "dev without dx when the version can't be told" "dx (the Dioxus CLI) isn't installed"
ExpectLog 'dev resolves subsecond online, then gives up' 'cargo|tree|--features|bevy/hotpatching|-e|normal|-i|subsecond|--depth|0|'
Write-Lock (Join-Path $nosub 'Cargo.lock') @('bevy', '0.20.1', 'subsecond', '0.7.10&calc')
Run @('dev', $nosub, 'auto', 'auto')
ExpectFail 'dev refuses a malformed subsecond'
ExpectLog 'dev never installs a malformed version' ''

# --- run, build ---
Run @('run', $devp, 'auto', 'auto')
ExpectOk 'run'
ExpectLog 'run' 'cargo|run|--features|bevy/file_watcher,dev| BEVY_ASSET_ROOT='
Run @('run', $game, 'my-game', 'auto')
ExpectLog 'run without a dev feature, with a binary' 'cargo|run|--features|bevy/file_watcher|--bin|my-game| BEVY_ASSET_ROOT='
Run @('build', $devp, 'auto')
ExpectOk 'build'
ExpectLog 'build' 'cargo|build|--release| BEVY_ASSET_ROOT='
Run @('build', $devp, 'x&y')
ExpectFail 'build refuses a bad binary'
Run @('web', $devp)
ExpectFail 'web is only for the container'

# --- dev-setup ---
$sp = Join-Path $tmp 'setup game'
New-Item -ItemType Directory -Path (Join-Path $sp 'src') | Out-Null
$before = "[package]`r`nname = `"my-game`"`r`nversion = `"0.1.0`"`r`n`r`n[dependencies]`r`nbevy = `"0.20`""
[IO.File]::WriteAllText((Join-Path $sp 'Cargo.toml'), $before)
[IO.File]::WriteAllText((Join-Path $sp 'src\main.rs'), "fn main() {}`r`n")
Copy-Item -LiteralPath (Join-Path $game 'Cargo.lock') -Destination (Join-Path $sp 'Cargo.lock')
Run @('dev-setup', $sp)
ExpectOk 'dev-setup'
if (Test-Path -LiteralPath (Join-Path $sp '.cargo\config.toml')) { Pass } else { Fail 'dev-setup writes .cargo\config.toml' }
if (Test-Path -LiteralPath (Join-Path $sp 'src\dev_tools.rs')) { Pass } else { Fail 'dev-setup writes src\dev_tools.rs' }
$toml = [IO.File]::ReadAllText((Join-Path $sp 'Cargo.toml'))
if ($toml.StartsWith($before + "`r`n")) { Pass } else { Fail "dev-setup keeps Cargo.toml's start: $toml" }
foreach ($want in @('[profile.dev]', '[profile.dev.package."*"]', '[dependencies.bevy_brp_extras]', '[features]', 'dev = ["bevy/dynamic_linking"')) {
    if ($toml.Contains($want)) { Pass } else { Fail "dev-setup adds $want" }
}
if (-not ($toml -match "[^`r]`n")) { Pass } else { Fail 'dev-setup keeps CRLF line endings' }
ExpectOut 'dev-setup says what to add to main.rs' 'mod dev_tools;'

$after = $toml
[IO.File]::WriteAllText((Join-Path $sp '.cargo\config.toml'), '// mine')
Run @('dev-setup', $sp)
ExpectOk 'dev-setup again'
if ([IO.File]::ReadAllText((Join-Path $sp 'Cargo.toml')) -ceq $after) { Pass } else { Fail 'dev-setup again leaves Cargo.toml alone' }
if ([IO.File]::ReadAllText((Join-Path $sp '.cargo\config.toml')) -ceq '// mine') { Pass } else { Fail 'dev-setup never overwrites .cargo\config.toml' }
ExpectOut 'dev-setup again' 'Cargo.toml has a dev feature: make sure it has these'

$sp2 = Join-Path $tmp 'setup2'
New-Item -ItemType Directory -Path (Join-Path $sp2 'src') | Out-Null
[IO.File]::WriteAllText((Join-Path $sp2 'Cargo.toml'), "[package]`nname = `"g`"`nversion = `"0.1.0`"`n`n[dependencies]`nbevy = `"0.20`"`n`n[features]`ndefault = []`n")
Run @('dev-setup', $sp2)
ExpectOk 'dev-setup with a [features] table'
if (@(Get-Content -LiteralPath (Join-Path $sp2 'Cargo.toml') | Where-Object { $_ -eq '[features]' }).Count -eq 1) { Pass } else { Fail "dev-setup doesn't add a second [features]" }
ExpectOut 'dev-setup with [features]' 'add this line to it'

$sp3 = Join-Path $tmp 'setup verbatim'
New-Item -ItemType Directory -Path (Join-Path $sp3 'src') | Out-Null
[IO.File]::WriteAllText((Join-Path $sp3 'Cargo.toml'), $before)
[IO.File]::WriteAllText((Join-Path $sp3 'src\main.rs'), "fn main() {}`r`n")
Run @('dev-setup', "\\?\$sp3")
ExpectOk 'dev-setup with a verbatim project path'
if (Test-Path -LiteralPath (Join-Path $sp3 '.cargo\config.toml')) { Pass } else { Fail 'dev-setup with a verbatim path writes .cargo\config.toml' }
if (Test-Path -LiteralPath (Join-Path $sp3 'src\dev_tools.rs')) { Pass } else { Fail 'dev-setup with a verbatim path writes src\dev_tools.rs' }
if ([IO.File]::ReadAllText((Join-Path $sp3 'Cargo.toml')).Contains('[profile.dev]')) { Pass } else { Fail 'dev-setup with a verbatim path adds [profile.dev]' }
ExpectOut 'dev-setup with a verbatim path' 'mod dev_tools;'

# --- check-deps ---
Run @('check-deps')
ExpectFail 'check-deps without Visual Studio'
ExpectOut 'check-deps without Visual Studio' "MSVC C++ build tools aren't installed"
Run @('check-deps') @{ FAKE_VS = 'C:\BuildTools' }
ExpectOk 'check-deps with the Build Tools'
ExpectOut 'check-deps' 'MSVC C++ build tools (C:\BuildTools)'

Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Output "$($script:passed) passed, $($script:failed) failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
