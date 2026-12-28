# Helper of the Vibe IDE Bevy plugin, for Windows (scripts/bevy.sh is the
# Linux/macOS one). Written for Windows PowerShell 5.1.
#
#   bevy.ps1 check-deps                  Setup: the MSVC Build Tools (C++)
#   bevy.ps1 dx-check                    Setup: is the Dioxus CLI (dx) the version
#                                        the projects' Bevy hot-patches with?
#   bevy.ps1 dx-install                  Setup: install that version
#   bevy.ps1 brp-check                   Setup: is bevy_brp_mcp the version for
#                                        the projects' Bevy?
#   bevy.ps1 brp-install                 Setup: install it
#   bevy.ps1 dev <project> [binary] [features]
#                                        Run: dx serve --hot-patch
#   bevy.ps1 run <project> [binary] [features]
#                                        Run: cargo run with the dev feature
#   bevy.ps1 build <project> [binary]    Run: cargo build --release
#   bevy.ps1 dev-setup <project>         Run: fast compiles + the dev feature (a diff)
#
# `binary` is "auto" (the default binary) or a binary name; `features` is
# "auto" (`dev` when Cargo.toml has it), "none" or a comma-separated list.
# (The web target runs in a container: bevy.sh web.)
#
# The projects are the ones enabling the plugin ($env:VIBE_PROJECTS, joined
# like PATH). Their Cargo.lock comes from the repository: only a
# well-formed version from it ever reaches a cargo command line.
param(
    [Parameter(Position = 0)][string]$Command,
    [Parameter(Position = 1)][string]$Project,
    [Parameter(Position = 2)][string]$Arg1 = '',
    [Parameter(Position = 3)][string]$Arg2 = ''
)

# Not 'Stop': Windows PowerShell 5.1 then turns a native command's
# redirected stderr into errors. Exit codes are checked instead.
$ErrorActionPreference = 'Continue'
$PluginDir = Split-Path -Parent $PSScriptRoot

# A Windows verbatim path (\\?\C:\x, \\?\UNC\server\share) as a plain
# one: Windows PowerShell 5.1's Join-Path can't take the \\?\ prefix, and
# Vibe IDE can pass project paths that way.
function ConvertFrom-Verbatim([string]$P) {
    if ($P -match '^\\\\\?\\UNC\\(.+)$') { return '\\' + $Matches[1] }
    if ($P -match '^\\\\\?\\([A-Za-z]:(\\.*)?)$') { return $Matches[1] }
    return $P
}
if ($Project) { $Project = ConvertFrom-Verbatim $Project }

function Fail([string]$Message) {
    [Console]::Error.WriteLine($Message)
    exit 1
}

# A check's failure: the reason on stdout (Setup shows it), exit 1.
function Stop-Check([string]$Message) {
    Write-Output $Message
    exit 1
}

# cargo's bin folder isn't always on the PATH of a fresh install.
$cargoBin = Join-Path $(if ($env:CARGO_HOME) { $env:CARGO_HOME } else { Join-Path $env:USERPROFILE '.cargo' }) 'bin'
if (-not (($env:PATH -split ';') -contains $cargoBin)) { $env:PATH = "$env:PATH;$cargoBin" }

function Test-Command([string]$Name) {
    return [bool](Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue)
}

# A crate version: 1.2.3, with an optional -pre and +build part.
function Test-Version([string]$V) {
    return $V -cmatch '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$'
}

# The versions of crate $Name in Cargo.lock $Lock, each once.
function Get-LockVersions([string]$Lock, [string]$Name) {
    $list = @()
    $cur = $null
    foreach ($line in Get-Content -LiteralPath $Lock) {
        $l = $line.TrimEnd()
        if ($l -eq '[[package]]') { $cur = $null; continue }
        if ($l -match '^name = "(.*)"$') { $cur = $Matches[1]; continue }
        if ($cur -ceq $Name -and $l -match '^version = "(.*)"$') {
            if ($list -notcontains $Matches[1]) { $list += $Matches[1] }
            $cur = $null
        }
    }
    return $list
}

# @{ State = 'ok' | 'none' | 'bad'; Version } for crate $Name in $Lock: 'none'
# when it isn't there, 'bad' when it is there more than once or malformed.
function Get-LockVersion([string]$Lock, [string]$Name) {
    $vs = @(Get-LockVersions $Lock $Name)
    if ($vs.Count -eq 0) { return @{ State = 'none' } }
    if ($vs.Count -gt 1 -or -not (Test-Version $vs[0])) { return @{ State = 'bad' } }
    return @{ State = 'ok'; Version = $vs[0] }
}

function Get-Projects {
    if (-not $env:VIBE_PROJECTS) { return @() }
    return @($env:VIBE_PROJECTS -split ';' | Where-Object { $_ } | ForEach-Object { ConvertFrom-Verbatim $_ })
}

# $Child in project $P, or a check failure naming $P when that path can't
# be used (rather than taking the project for one without Bevy). Written to
# the console: it's called inside expressions that capture the output.
function Join-ProjectPath([string]$P, [string]$Child) {
    $why = ''
    try {
        $r = Join-Path $P $Child -ErrorAction Stop
    } catch {
        $r = $null
        $why = ": $($_.Exception.Message)"
    }
    if (-not $r) {
        [Console]::Out.WriteLine("Can't use the project path $P$why")
        exit 1
    }
    return $r
}

# ": no Bevy in the Cargo.lock of <the projects' folders>", or '' without
# projects: a check's "no project uses Bevy" says where it looked (the main
# checkouts: a game only on a session branch isn't there yet).
function Get-LookedIn {
    $l = @(Get-Projects)
    if ($l.Count -eq 0) { return '' }
    return ': no Bevy in the Cargo.lock of ' + ($l -join ', ')
}

function Test-UsesBevy([string]$Lock) {
    return (@(Get-LockVersions $Lock 'bevy')).Count -gt 0
}

# The subsecond version project $P's Bevy hot-patches with (dx must be the
# same version). From its Cargo.lock; when that has Bevy but no subsecond
# yet (no `bevy/hotpatching` feature in Cargo.toml), from resolving it with
# that feature: offline and with the lock as it is for a check ($Mode =
# 'check'), as cargo would for an install. @{ State = 'ok' (Version) |
# 'bad' | 'nolock' | 'unknown' }, or $null for a project without Bevy.
function Get-Subsecond([string]$P, [string]$Mode) {
    if (-not (Test-Path -LiteralPath (Join-ProjectPath $P 'Cargo.toml') -PathType Leaf)) { return $null }
    $lock = Join-ProjectPath $P 'Cargo.lock'
    $hasLock = Test-Path -LiteralPath $lock -PathType Leaf
    if ($hasLock) {
        $r = Get-LockVersion $lock 'subsecond'
        if ($r.State -ne 'none') { return $r }
        if (-not (Test-UsesBevy $lock)) { return $null }
    } elseif ($Mode -eq 'check') {
        return @{ State = 'nolock' }
    }
    $out = $null
    Push-Location -LiteralPath $P
    try {
        if ($Mode -eq 'check') {
            $out = & cargo tree --locked --offline --features bevy/hotpatching -e normal -i subsecond --depth 0 2>$null
        } else {
            $out = & cargo tree --features bevy/hotpatching -e normal -i subsecond --depth 0 2>$null
        }
    } finally {
        Pop-Location
    }
    foreach ($line in @($out)) {
        if ("$line" -match '^subsecond v(\S+)' -and (Test-Version $Matches[1])) {
            return @{ State = 'ok'; Version = $Matches[1] }
        }
    }
    if ((Test-Path -LiteralPath $lock -PathType Leaf) -and (Test-UsesBevy $lock)) { return @{ State = 'unknown' } }
    return $null
}

# The version `dx --version` reports ("dioxus 0.7.10 (57d6794)"), or $null.
function Get-DxVersion {
    if (-not (Test-Command 'dx')) { return $null }
    $out = & dx --version 2>$null
    foreach ($line in @($out)) {
        $parts = "$line".Trim() -split '\s+'
        if ($parts.Count -ge 2) { return $parts[1] }
    }
    return $null
}

# The dx version the projects need ($null when none does); stops when they
# disagree or a Cargo.lock can't tell.
function Get-WantDx([string]$Mode) {
    $bad = @(); $nolock = @(); $unknown = @(); $want = @()
    foreach ($p in Get-Projects) {
        $r = Get-Subsecond $p $Mode
        if (-not $r) { continue }
        switch ($r.State) {
            'ok' { if ($want -notcontains $r.Version) { $want += $r.Version } }
            'bad' { $bad += $p }
            'nolock' { $nolock += $p }
            'unknown' { $unknown += $p }
        }
    }
    if ($bad.Count) { Stop-Check ('Unrecognised subsecond version in the Cargo.lock of ' + ($bad -join ', ')) }
    if ($nolock.Count) { Stop-Check ('No Cargo.lock in ' + ($nolock -join ', ') + ' yet: press Install (it resolves the versions), or build the project once') }
    if ($unknown.Count) { Stop-Check ("Can't tell which subsecond Bevy uses in " + ($unknown -join ', ') + ': press Install, or run dev-setup and build once') }
    if ($want.Count -gt 1) {
        Stop-Check ('The projects need different dx versions (' + ($want -join ', ') + '): only one can be installed; update their Bevy to the same version')
    }
    if ($want.Count -eq 0) { return $null }
    return $want[0]
}

function Invoke-DxCheck {
    $want = Get-WantDx 'check'
    $have = Get-DxVersion
    if (-not $want) {
        # Nothing to match yet: not a failure (it's checked again when a
        # project is enabled).
        $where = Get-LookedIn
        if ($have) { Write-Output "dx $have (no project uses Bevy yet$where)" } else { Write-Output "No project uses Bevy yet$where (dx isn't needed; dev installs it)" }
        exit 0
    }
    if (-not $have) { Stop-Check "dx isn't installed: the projects need dx $want" }
    if ($have -ne $want) { Stop-Check "dx $have is installed, the projects' Bevy hot-patches with $want" }
    Write-Output "dx $have (matches subsecond $want)"
    exit 0
}

function Test-Binstall {
    if (-not (Test-Command 'cargo')) { return $false }
    & cargo binstall -V *> $null
    return ($LASTEXITCODE -eq 0)
}

function Assert-Cargo {
    if (-not (Test-Command 'cargo')) { Fail "Rust (cargo) isn't installed: install it first (Rust, in Settings > Server setup)." }
}

function Invoke-DxInstall {
    Assert-Cargo
    $want = Get-WantDx 'install'
    if (-not $want) { Fail 'No project enabling the plugin uses Bevy: nothing to install.' }
    Install-Dx $want
    exit 0
}

# Install dx $Want (a checked version) unless `dx --version` already says it.
function Install-Dx([string]$Want) {
    if ((Get-DxVersion) -eq $Want) {
        Write-Output "dx $Want is installed."
        return
    }
    if (Test-Binstall) {
        Write-Output "Installing dx $Want (prebuilt, with cargo-binstall)..."
        & cargo binstall -y "dioxus-cli@$Want"
    }
    if ((Get-DxVersion) -ne $Want) {
        Write-Output "Building dx $Want from source: this takes 10 minutes or more (cargo install cargo-binstall makes it seconds next time)."
        & cargo install dioxus-cli --version $Want --locked
        if ($LASTEXITCODE -ne 0) { Fail "Couldn't install dx $Want." }
    }
    $got = Get-DxVersion
    if ($got -ne $Want) { Fail "dx $Want was installed, but ``dx --version`` says ${got}: is another dx first on the PATH?" }
    Write-Output "dx $Want is installed: done."
}

# @{ Req; Shown }: the bevy_brp_mcp version for a Bevy version, as a cargo
# requirement and as shown; $null when there is none. Its compatibility
# table: https://github.com/natepiano/bevy_brp/tree/main/mcp#bevy-compatibility
function Get-BrpReq([string]$Bevy) {
    if ($Bevy -like '0.20.*') { return @{ Req = '~0.24'; Shown = '0.24.x' } }
    if ($Bevy -like '0.19.*') { return @{ Req = '=0.22.10'; Shown = '0.22.10' } }
    if ($Bevy -like '0.18.*') { return @{ Req = '=0.19.0'; Shown = '0.19.0' } }
    if ($Bevy -like '0.17.*') { return @{ Req = '=0.17.2'; Shown = '0.17.2' } }
    if ($Bevy -like '0.16.*') { return @{ Req = '~0.1'; Shown = '0.1.x' } }
    return $null
}

# Whether bevy_brp_mcp version $V meets requirement $Req (~x.y or =x.y.z).
function Test-BrpMeets([string]$V, [string]$Req) {
    if (-not $V) { return $false }
    if ($Req.StartsWith('~')) { return $V.StartsWith($Req.Substring(1) + '.') }
    if ($Req.StartsWith('=')) { return $V -eq $Req.Substring(1) }
    return $false
}

# The installed bevy_brp_mcp version (from `cargo install --list`), or $null.
function Get-BrpVersion {
    $out = & cargo install --list 2>$null
    foreach ($line in @($out)) {
        if ("$line" -match '^bevy_brp_mcp v([^\s:]+)') { return $Matches[1] }
    }
    return $null
}

# @{ Req; Shown } the projects need ($null when none uses Bevy); stops
# when they can't tell or disagree.
function Get-WantBrp {
    $bad = @(); $nolock = @(); $old = @(); $reqs = @{}
    foreach ($p in Get-Projects) {
        $toml = Join-ProjectPath $p 'Cargo.toml'
        if (-not (Test-Path -LiteralPath $toml -PathType Leaf)) { continue }
        $lock = Join-ProjectPath $p 'Cargo.lock'
        if (-not (Test-Path -LiteralPath $lock -PathType Leaf)) {
            if (Select-String -LiteralPath $toml -Pattern 'bevy' -Quiet) { $nolock += $p }
            continue
        }
        $r = Get-LockVersion $lock 'bevy'
        if ($r.State -eq 'none') { continue }
        if ($r.State -eq 'bad') { $bad += $p; continue }
        $q = Get-BrpReq $r.Version
        if (-not $q) { $old += "Bevy $($r.Version) in $p"; continue }
        $reqs[$q.Req] = $q
    }
    if ($bad.Count) { Stop-Check ('Unrecognised Bevy version in the Cargo.lock of ' + ($bad -join ', ')) }
    if ($nolock.Count) { Stop-Check ('No Cargo.lock in ' + ($nolock -join ', ') + ' yet: build the project once') }
    if ($old.Count) { Stop-Check ('No bevy_brp_mcp for ' + ($old -join ', ') + ' (Bevy 0.16 or newer)') }
    if ($reqs.Count -gt 1) {
        Stop-Check ('The projects need different bevy_brp_mcp versions (' + (($reqs.Values | ForEach-Object { $_.Shown } | Sort-Object) -join ', ') + '): update their Bevy to the same version')
    }
    foreach ($q in $reqs.Values) { return $q }
    return $null
}

function Invoke-BrpCheck {
    if (-not (Test-Command 'cargo')) { Stop-Check "Rust (cargo) isn't installed" }
    $want = Get-WantBrp
    $have = Get-BrpVersion
    if (-not $want) {
        $where = Get-LookedIn
        if ($have) { Write-Output "bevy_brp_mcp $have (no project uses Bevy yet$where)" } else { Write-Output "No project uses Bevy yet$where (bevy_brp_mcp isn't needed)" }
        exit 0
    }
    if (-not $have) {
        if (Test-Command 'bevy_brp_mcp') {
            Write-Output "bevy_brp_mcp (not installed by cargo: version unknown, the projects need $($want.Shown))"
            exit 0
        }
        Stop-Check "bevy_brp_mcp isn't installed: the projects need $($want.Shown)"
    }
    if (-not (Test-BrpMeets $have $want.Req)) { Stop-Check "bevy_brp_mcp $have is installed, the projects' Bevy needs $($want.Shown)" }
    if (-not (Test-Command 'bevy_brp_mcp')) { Stop-Check "bevy_brp_mcp $have is installed but not on the PATH (add $cargoBin to it)" }
    Write-Output "bevy_brp_mcp $have (for the projects' Bevy: $($want.Shown))"
    exit 0
}

function Invoke-BrpInstall {
    Assert-Cargo
    $want = Get-WantBrp
    if (-not $want) { Fail 'No project enabling the plugin uses Bevy: nothing to install.' }
    $have = Get-BrpVersion
    if (Test-BrpMeets $have $want.Req) {
        Write-Output "bevy_brp_mcp $have is installed."
        exit 0
    }
    if (Test-Binstall) {
        Write-Output "Installing bevy_brp_mcp $($want.Shown) (with cargo-binstall; it builds from source when there's no prebuilt one)..."
        & cargo binstall -y "bevy_brp_mcp@$($want.Req)"
        $have = Get-BrpVersion
    }
    if (-not (Test-BrpMeets $have $want.Req)) {
        Write-Output "Building bevy_brp_mcp $($want.Shown) from source: this takes about 5 minutes."
        & cargo install bevy_brp_mcp --version $want.Req --locked
        if ($LASTEXITCODE -ne 0) { Fail "Couldn't install bevy_brp_mcp $($want.Shown)." }
    }
    Write-Output "bevy_brp_mcp $(Get-BrpVersion) is installed: done. Claude sessions started from now on get it."
    exit 0
}

# The MSVC C++ build tools: Visual Studio (any edition, or the Build Tools)
# with the VC tools for this machine, found with vswhere; or a link.exe from
# MSVC on the PATH (a Developer prompt).
function Invoke-CheckDeps {
    $component = 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
    if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { $component = 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' }
    $vswhere = $env:VSWHERE
    if (-not $vswhere) {
        $pf86 = ${env:ProgramFiles(x86)}
        if (-not $pf86) { $pf86 = $env:ProgramFiles }
        $vswhere = Join-Path $pf86 'Microsoft Visual Studio\Installer\vswhere.exe'
    }
    if ($vswhere -and (Test-Path -LiteralPath $vswhere -PathType Leaf)) {
        $found = & $vswhere -latest -products * -requires $component -property installationPath 2>$null
        foreach ($line in @($found)) {
            $l = "$line".Trim()
            if ($l) {
                Write-Output "MSVC C++ build tools ($l)"
                exit 0
            }
        }
    }
    foreach ($c in @(Get-Command link.exe -CommandType Application -ErrorAction SilentlyContinue)) {
        if ($c.Source -match '\\VC\\Tools\\MSVC\\') {
            Write-Output "MSVC C++ build tools ($($c.Source))"
            exit 0
        }
    }
    Stop-Check "The MSVC C++ build tools aren't installed (Visual Studio Build Tools, Desktop development with C++)"
}

function Assert-Project {
    if (-not $Project) { Fail "usage: bevy.ps1 $Command <project>" }
    $toml = Join-Path $Project 'Cargo.toml'
    if (-not (Test-Path -LiteralPath $toml -PathType Leaf)) { Fail "$Project is not a Cargo project (no Cargo.toml)." }
    if (-not (Select-String -LiteralPath $toml -Pattern 'bevy' -Quiet)) { Write-Output "(Cargo.toml doesn't mention bevy: is this a Bevy project?)" }
}

# Whether Cargo.toml $Toml has a feature named $Name.
function Test-Feature([string]$Toml, [string]$Name) {
    $in = $false
    foreach ($line in Get-Content -LiteralPath $Toml) {
        $l = $line.Trim()
        if ($l.StartsWith('[')) { $in = $l -match '^\[features\]\s*(#.*)?$'; continue }
        if ($in -and $l -match '^"?([A-Za-z0-9_+-]+)"?\s*=' -and $Matches[1] -ceq $Name) { return $true }
    }
    return $false
}

# The extra Cargo features of a run: $Features is "auto" (the project's
# `dev` feature, when it has one), "none", or a comma-separated list.
function Get-Features([string]$Features) {
    if (-not $Features -or $Features -eq 'auto') {
        if (Test-Feature (Join-Path $Project 'Cargo.toml') 'dev') { return 'dev' }
        Write-Output "(No ``dev`` feature in Cargo.toml: run dev-setup for Claude's BRP tools. Running without it.)" | Out-Host
        return ''
    }
    if ($Features -eq 'none') { return '' }
    if ($Features -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_+/-]*(,[A-Za-z0-9_][A-Za-z0-9_+/-]*)*$') {
        Fail "features must be a comma-separated list of Cargo features like dev,my_feature (got: $Features)."
    }
    return $Features
}

# $Bin, checked: "auto" or a binary name.
function Get-Bin([string]$Bin) {
    if (-not $Bin) { return 'auto' }
    if ($Bin -ne 'auto' -and $Bin -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_-]*$') { Fail "bin must be a binary name like my-game (got: $Bin)." }
    return $Bin
}

# Run: the hot-patched dev loop. dx rebuilds the binary crate on save and
# patches the running game; BEVY_ASSET_ROOT points the asset server (and
# its file watcher) at the worktree's assets\.
function Invoke-Dev {
    $bin = Get-Bin $Arg1
    $feats = Get-Features $Arg2
    Assert-Project
    # dx must be the subsecond version of this worktree's Bevy: install it
    # when it's missing or another one (Settings only sees main checkouts).
    $r = Get-Subsecond $Project 'install'
    if ($r -and $r.State -eq 'ok') {
        if ((Get-DxVersion) -ne $r.Version) {
            Assert-Cargo
            Write-Output "This project's Bevy hot-patches with subsecond $($r.Version): installing dx $($r.Version) first."
            Install-Dx $r.Version
        }
    } elseif ($r -and $r.State -eq 'bad') {
        Fail "Unrecognised subsecond version in $(Join-Path $Project 'Cargo.lock')."
    } elseif (-not (Test-Command 'dx')) {
        Fail "dx (the Dioxus CLI) isn't installed, and which version this project needs can't be told (no subsecond in Cargo.lock): build the project once, or use run."
    }
    $have = Get-DxVersion
    $all = 'bevy/hotpatching,bevy/file_watcher'
    if ($feats) { $all += ",$feats" }
    $env:BEVY_ASSET_ROOT = $Project
    Set-Location -LiteralPath $Project
    Write-Output "Hot-patched dev loop: dx $have serve --hot-patch, features $all"
    Write-Output 'Edits to system bodies are patched in; a changed system signature or struct needs a restart (run dev again).'
    $a = @('serve', '--hot-patch', '--interactive', 'false', '--features', $all)
    if ($bin -ne 'auto') { $a += @('--bin', $bin) }
    & dx @a
    exit $LASTEXITCODE
}

# Run: plain `cargo run`, with assets reloading.
function Invoke-Run {
    $bin = Get-Bin $Arg1
    $feats = Get-Features $Arg2
    Assert-Project
    Assert-Cargo
    $f = 'bevy/file_watcher'
    if ($feats) { $f += ",$feats" }
    Set-Location -LiteralPath $Project
    $a = @('run', '--features', $f)
    if ($bin -ne 'auto') { $a += @('--bin', $bin) }
    & cargo @a
    exit $LASTEXITCODE
}

# Run: a release build (no `dev` feature).
function Invoke-Build {
    $bin = Get-Bin $Arg1
    Assert-Project
    Assert-Cargo
    Set-Location -LiteralPath $Project
    $a = @('build', '--release')
    if ($bin -ne 'auto') { $a += @('--bin', $bin) }
    & cargo @a
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    $t = 'target'
    if ($env:CARGO_TARGET_DIR) { $t = $env:CARGO_TARGET_DIR }
    Write-Output "Built in $t\release\ (ship it with the assets\ folder next to it)."
    exit 0
}

# Whether TOML file $File has a table header matching regex $Header (the
# part between the brackets).
function Test-Table([string]$File, [string]$Header) {
    foreach ($line in Get-Content -LiteralPath $File) {
        if ($line.Trim() -match "^\[$Header\]\s*(#.*)?$") { return $true }
    }
    return $false
}

# Append template $Template to $Dest, in $Dest's line endings.
function Add-Template([string]$Template, [string]$Dest) {
    $text = [IO.File]::ReadAllText($Dest)
    $nl = "`n"
    if ($text.Contains("`r`n")) { $nl = "`r`n" }
    $add = ([IO.File]::ReadAllText($Template) -replace "`r`n", "`n") -replace "`n", $nl
    if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $add = $nl + $add }
    [IO.File]::AppendAllText($Dest, $add)
}

function Show-Template([string]$Template) {
    foreach ($l in Get-Content -LiteralPath $Template) { Write-Output "    $l" }
}

# Run: the fast-compile and dev-feature setup, written into the worktree as
# a diff to review. Existing files are never overwritten, and Cargo.toml
# only gets tables it doesn't have; anything else is printed for you to add.
function Invoke-DevSetup {
    Assert-Project
    Set-Location -LiteralPath $Project
    $t = Join-Path $PluginDir 'templates'
    $toml = Join-Path $Project 'Cargo.toml'
    $manual = $false

    $cfg = Join-Path $Project '.cargo\config.toml'
    if (Test-Path -LiteralPath $cfg) {
        Write-Output '.cargo\config.toml exists: add what it lacks of this (fast linking):'
        Show-Template (Join-Path $t 'cargo-config.toml')
        $manual = $true
    } else {
        New-Item -ItemType Directory -Force -Path (Join-Path $Project '.cargo') | Out-Null
        Copy-Item -LiteralPath (Join-Path $t 'cargo-config.toml') -Destination $cfg
        Write-Output 'Created .cargo\config.toml (fast linking)'
    }

    if ((Test-Table $toml 'profile\.dev') -or (Test-Table $toml 'profile\.dev\.package\."\*"')) {
        Write-Output 'Cargo.toml has [profile.dev] settings: make sure it has these:'
        Show-Template (Join-Path $t 'cargo-profiles.toml')
        $manual = $true
    } else {
        Add-Template (Join-Path $t 'cargo-profiles.toml') $toml
        Write-Output 'Cargo.toml: added [profile.dev] opt-level = 1 and opt-level = 3 for dependencies'
    }

    $bevy = $null
    $lock = Join-Path $Project 'Cargo.lock'
    if (Test-Path -LiteralPath $lock -PathType Leaf) {
        $r = Get-LockVersion $lock 'bevy'
        if ($r.State -eq 'ok') { $bevy = $r.Version }
    }
    $devLine = (Get-Content -LiteralPath (Join-Path $t 'cargo-dev-feature.toml') | Where-Object { $_ -like 'dev = *' }) | Select-Object -First 1
    if ($bevy -and $bevy -notlike '0.20.*') {
        Write-Output "This setup is for Bevy 0.20 (Cargo.lock has $bevy): add a ``dev`` feature with bevy/dynamic_linking, bevy/bevy_remote and bevy/hotpatching, and the bevy_brp_extras for your Bevy (https://github.com/natepiano/bevy_brp), by hand."
        $manual = $true
    } else {
        if (Select-String -LiteralPath $toml -Pattern 'bevy_brp_extras' -Quiet) {
            Write-Output 'Cargo.toml already has bevy_brp_extras: make sure it is optional = true (the dev feature turns it on).'
        } else {
            Add-Template (Join-Path $t 'cargo-brp-extras.toml') $toml
            Write-Output 'Cargo.toml: added bevy_brp_extras 0.24 (optional)'
        }
        if (-not (Test-Table $toml 'features')) {
            Add-Template (Join-Path $t 'cargo-dev-feature.toml') $toml
            Write-Output 'Cargo.toml: added the dev feature (dynamic linking, BRP, hot patching)'
        } elseif (Test-Feature $toml 'dev') {
            Write-Output 'Cargo.toml has a dev feature: make sure it has these:'
            Write-Output "    $devLine"
            $manual = $true
        } else {
            Write-Output 'Cargo.toml has a [features] table: add this line to it:'
            Write-Output "    $devLine"
            $manual = $true
        }
    }

    $src = Join-Path $Project 'src'
    $dt = Join-Path $src 'dev_tools.rs'
    if (Test-Path -LiteralPath $dt) {
        Write-Output 'src\dev_tools.rs exists: it should add bevy_brp_extras::BrpExtrasPlugin under #[cfg(feature = "dev")], like:'
        Show-Template (Join-Path $t 'dev_tools.rs')
        $manual = $true
    } elseif (Test-Path -LiteralPath $src -PathType Container) {
        Copy-Item -LiteralPath (Join-Path $t 'dev_tools.rs') -Destination $dt
        Write-Output 'Created src\dev_tools.rs (DevToolsPlugin: BRP for Claude, with the dev feature)'
    }
    $main = Join-Path $src 'main.rs'
    if (-not ((Test-Path -LiteralPath $main) -and (Select-String -LiteralPath $main -Pattern 'dev_tools' -Quiet))) {
        Write-Output 'Add to src\main.rs:  mod dev_tools;  and, on the App,  .add_plugins(dev_tools::DevToolsPlugin)'
        $manual = $true
    }

    Write-Output ''
    Write-Output 'Review the changes (git diff), then commit them. Run dev for the hot-patched loop.'
    if ($manual) { Write-Output 'Some steps above need you (or Claude) to finish them by hand.' }
    exit 0
}

switch ($Command) {
    'check-deps' { Invoke-CheckDeps }
    'dev-setup' { Invoke-DevSetup }
    'dx-check' { Invoke-DxCheck }
    'dx-install' { Invoke-DxInstall }
    'brp-check' { Invoke-BrpCheck }
    'brp-install' { Invoke-BrpInstall }
    'dev' { Invoke-Dev }
    'run' { Invoke-Run }
    'build' { Invoke-Build }
    'web' { Fail 'The web target runs in a container on the server (scripts/bevy.sh web).' }
    default { Fail 'usage: bevy.ps1 check-deps|dx-check|dx-install|brp-check|brp-install|dev-setup <project>|dev <project> [bin] [features]|run <project> [bin] [features]|build <project> [bin]' }
}
