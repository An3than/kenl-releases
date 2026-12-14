# kenl installer for Windows x86-64 (docs/install.md; ADR 0016). Windows PowerShell 5.1 or later.
#
#   irm https://kenl.io/install.ps1 | iex
#   & ([scriptblock]::Create((irm https://kenl.io/install.ps1))) -Version 0.1.0
#
# Installs kenl.exe into %LOCALAPPDATA%\kenl\bin, adds that to the user PATH, then runs
# `kenl setup --release`, which checks WSL2, installs the Linux kenl of the same release into
# the WSL distro and the microVM runtime there, all from the signed runtime bundle.
#
# Before anything is installed: SHA256SUMS of the release must carry a valid Ed25519 signature
# by the release key below (checked here, in PowerShell; no OpenSSL needed), kenl.exe must
# match its line in SHA256SUMS and report the version asked for. Any mismatch: nothing is
# installed. No administrator rights needed.
#
# Parameters (or environment, for `irm | iex`):
#   -Version V       KENL_VERSION        a release version (default: the channel's pointer file)
#   -Channel C       KENL_CHANNEL        stable, rc or dev (default stable): the pointer file is
#                                        <base>/latest.txt, rc.txt or dev.txt; without a channel
#                                        and before the first stable release, the newest rc
#   -Base URL        KENL_DOWNLOAD_BASE  where releases live (default below)
#   -InstallDir DIR  KENL_INSTALL_DIR    where kenl.exe goes
#   -NoRuntime       KENL_NO_RUNTIME=1   skip `kenl setup`
#   -NoModifyPath    KENL_NO_MODIFY_PATH=1  leave the user PATH alone
#   -Quiet           KENL_QUIET=1        errors and what needs you only
#   -NoMotion        KENL_ANIMATE=0      no animation
# With KENL_WINDOWS_BACKEND=krun, `kenl setup` installs the native backend's runtime instead.
#
# Output (docs/cli-style.md): in a console, pictures and stamps in kenl's colors on stderr, with
# an activity line while something downloads or is checked. Plain text, no escape codes, when
# stderr is redirected, with TERM=dumb, in CI, or with KENL_COLOR=never; NO_COLOR drops colors
# and pictures; KENL_WHIMSY=0 drops the pictures. Every character outside ASCII is built from
# its code ([char]0x...): the script reads the same as a file (ANSI code page) and through
# `irm | iex`.
param(
    [string]$Version = $env:KENL_VERSION,
    [string]$Channel = $env:KENL_CHANNEL,
    [string]$Base = $(if ($env:KENL_DOWNLOAD_BASE) { $env:KENL_DOWNLOAD_BASE } else { $env:KENL_RELEASES_URL }),
    [string]$InstallDir = $env:KENL_INSTALL_DIR,
    [switch]$NoRuntime = ($env:KENL_NO_RUNTIME -eq '1'),
    [switch]$NoModifyPath = ($env:KENL_NO_MODIFY_PATH -eq '1'),
    [switch]$Quiet = ($env:KENL_QUIET -and $env:KENL_QUIET -ne '0' -and $env:KENL_QUIET -ne 'false'),
    [switch]$NoMotion = ($env:KENL_ANIMATE -eq '0')
)

# The default download base. kenl itself uses the same default for runtime bundles
# (DEFAULT_BASE in crates/kenl-cli/src/runtime.rs); install.sh has the same line.
# scripts/check-release-keys.sh checks that the three agree.
$DefaultBase = 'https://kenl.io/releases'

# PLACEHOLDER: the release public key (Ed25519, PEM, as scripts/release-key.sh prints it).
# Replace with the real one (docs/release.md, "Keys"). Empty: this installer refuses to install.
$ReleasePublicKeyPem = '-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEADJrHV++ckrXzC12cQsbPpLe1+EetPzh5fHJNtYnY63g=
-----END PUBLIC KEY-----'

function Install-Kenl {
    param([string]$Version, [string]$Channel, [string]$Base, [string]$InstallDir, [bool]$NoRuntime, [bool]$NoModifyPath, [bool]$Quiet, [bool]$NoMotion)
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is slow with the progress bar

    # ---- output for people (docs/cli-style.md) ----------------------------------------------
    # plain: redirected, TERM=dumb, CI, KENL_COLOR=never: the words only. Else color (truecolor:
    # Windows consoles have it), symbols (Unicode in terminals that fall back to other fonts,
    # code page 437 in the console window), pictures (art) and the activity line (motion).
    $E = [char]27
    $tty = $false
    try { $tty = -not [Console]::IsErrorRedirected } catch { }
    $forced = $env:KENL_COLOR -eq 'always'
    $ci = $env:CI -and $env:CI -ne '0' -and $env:CI -ne 'false'
    $plain = ((-not $tty) -and -not $forced) -or $env:KENL_COLOR -eq 'never' -or (($env:TERM -eq 'dumb' -or $ci) -and -not $forced)
    $color = (-not $plain) -and -not ($env:NO_COLOR -and -not $forced)
    if ($color -and $tty -and -not $Host.UI.SupportsVirtualTerminal) { $color = Enable-KenlVt }
    $rich = $env:KENL_GLYPHS -eq 'unicode' -or (-not $env:KENL_GLYPHS -and ($env:WT_SESSION -or $env:TERM_PROGRAM -or $env:ConEmuANSI -or $env:ALACRITTY_LOG -or $env:WEZTERM_PANE))
    $blocks = $env:KENL_GLYPHS -ne 'ascii'
    $cols = 80
    if ($tty) { try { if ([Console]::WindowWidth -gt 0) { $cols = [Console]::WindowWidth } } catch { } }
    if ($env:COLUMNS -match '^[0-9]+$') { $cols = [int]$env:COLUMNS }
    $motion = $tty -and (-not $plain) -and (-not $Quiet) -and (-not $NoMotion) -and $env:KENL_ANIMATE -ne '0' -and -not $forced
    $art = $color -and (-not $Quiet) -and ('0', 'false', 'off', 'no' -notcontains $env:KENL_WHIMSY)
    if ($plain) { $dot = ''; $arrow = '->'; $mid = '-'; $ell = '...' }
    elseif ($rich) { $dot = [string][char]0x25CF; $arrow = [string][char]0x2192; $mid = [string][char]0x00B7; $ell = [string][char]0x2026 }
    else { $dot = '*'; $arrow = '->'; $mid = [string][char]0x00B7; $ell = '...' }
    function Get-Fg([int]$r, [int]$g, [int]$b) { if ($color) { "$E[38;2;$r;$g;${b}m" } else { '' } }
    function Get-Bg([int]$r, [int]$g, [int]$b) { if ($color) { "$E[48;2;$r;$g;${b}m" } else { '' } }
    $RS = ''; $BO = ''; $IT = ''
    if ($color) { $RS = "$E[0m"; $BO = "$E[1m"; $IT = "$E[3m" }
    $SPK = $BO + (Get-Fg 242 177 9); $OKC = Get-Fg 79 209 139; $ERRC = $BO + (Get-Fg 236 59 36)
    $WARNC = $BO + (Get-Fg 255 106 19); $CMDC = Get-Fg 55 163 236; $DIM = Get-Fg 155 152 143
    $hw = 22
    $busy = @{ cursor = $false }

    function Out-Line([string]$m) { [Console]::Error.WriteLine($m) }
    function Say([string]$m) { if (-not $Quiet) { Out-Line "${SPK}kenl:$RS $m" } }
    function Warn([string]$m) { Out-Line "${SPK}kenl:$RS $WARNC$m$RS" }
    function Fact([string]$k, [string]$v) { if (-not $Quiet) { Out-Line ('        {0}{1,-10}{2} {3}' -f $DIM, $k, $RS, $v) } }
    function Next([string]$m) { if (-not $Quiet) { Out-Line "        $CMDC$arrow $m$RS" } }
    # A rubber stamp: good, bad or info.
    function Get-Stamp([string]$tone, [string]$word) {
        if (-not $color) { return "[$word]" }
        switch ($tone) {
            'good' { return "$BO$(Get-Fg 22 21 20)$(Get-Bg 79 209 139) $word $RS" }
            'bad' { return "$BO$(Get-Fg 255 255 255)$(Get-Bg 216 38 28) $word $RS" }
            default { return "$BO$(Get-Fg 22 21 20)$(Get-Bg 242 177 9) $word $RS" }
        }
    }
    # A step done. Plain: the head, then its facts under it. In a console: one line, the head,
    # its stamp, the facts after it (under it when too wide). $facts: key, value, key, value.
    function Step([string]$head, [string]$stamp = '', [string]$tone = 'good', [string[]]$facts = @()) {
        if ($Quiet) { return }
        if ($plain) {
            Out-Line "kenl: $head"
            for ($i = 0; $i + 1 -lt $facts.Count; $i += 2) { Fact $facts[$i] $facts[$i + 1] }
            return
        }
        $line = "${SPK}kenl:$RS $OKC$dot$RS $head"
        $w = 8 + $head.Length
        if ($stamp) {
            $pad = [Math]::Max(1, $hw - $head.Length)
            $line += (' ' * $pad) + (Get-Stamp $tone $stamp)
            $w += $pad + $stamp.Length + 2
        }
        $fw = 0
        foreach ($f in $facts) { $fw += $f.Length + 2 }
        if ($w + $fw -lt $cols) {
            $parts = @()
            for ($i = 0; $i + 1 -lt $facts.Count; $i += 2) { $parts += "$DIM$($facts[$i])$RS $($facts[$i + 1])" }
            if ($parts.Count) { $line += '  ' + ($parts -join " $DIM$mid$RS ") }
            Out-Line $line
        } else {
            Out-Line $line
            for ($i = 0; $i + 1 -lt $facts.Count; $i += 2) { Fact $facts[$i] $facts[$i + 1] }
        }
    }
    # An error: printed here, then thrown (marked, so it is not printed twice).
    function Fail([string]$head, [string[]]$lines) {
        Clear-Busy
        if ($plain) { $text = "kenl: error: $head" } else { $text = "${SPK}kenl:$RS ${ERRC}error:$RS $BO$head$RS" }
        foreach ($l in $lines) { $text += "`n        $l" }
        Out-Line $text
        $ex = New-Object Exception "kenl: error: $head"
        $ex.Data['kenl'] = 1
        throw $ex
    }
    # A release that fails a check: the slammed lid and the REFUSED stamp, then the error.
    # Nothing is installed by then.
    function Refuse([string]$head, [string[]]$lines) {
        Clear-Busy
        if ($art -and $cols -ge 64) { Out-Line ''; Show-Picture $PicRefused; Out-Line '' }
        elseif (-not $plain -and -not $Quiet) { Out-Line ''; Out-Line ('  ' + (Get-Stamp 'bad' 'R E F U S E D')) }
        Fail $head ($lines + @("${BO}nothing installed$RS"))
    }
    # A hash as shown: whole in plain text, its first 16 digits in a console.
    function Get-Short([string]$h) { if ($plain) { return $h } else { return $h.Substring(0, 16) + $ell } }
    function Get-Tilde([string]$p) { if ($p.StartsWith($env:LOCALAPPDATA)) { return '%LOCALAPPDATA%' + $p.Substring($env:LOCALAPPDATA.Length) } else { return $p } }

    # Pictures: pixels in letters (the palette below; `.` is see-through), drawn with half blocks:
    # one character cell is two pixels, one above the other. `@ X Y` places the pixels after it at
    # column X, row Y. $side: text beside the picture, one line per character row, from column
    # $col on; $clip cuts the picture at that column.
    $palette = New-Object 'System.Collections.Generic.Dictionary[char,string]'
    foreach ($p in ('R 216;38;28', 'D 168;29;21', 'G 181;220;246', 'L 230;243;252', 'W 255;255;255', 'K 22;21;20',
            'Y 242;177;9', 'B 31;79;209', 'b 26;63;170', 'C 247;240;225', 'g 79;209;139', 'X 236;59;36',
            'P 255;143;177', 'O 255;106;19', 'k 59;57;54', 'S 55;163;236')) {
        $palette[$p[0]] = $p.Substring(2)
    }
    $UP = [string][char]0x2580; $LO = [string][char]0x2584; $FULL = [string][char]0x2588
    function Show-Picture([string]$pic, [int]$col = 0, [string[]]$side = @(), [int]$clip = 0) {
        $px = New-Object 'System.Collections.Generic.Dictionary[string,char]'
        $W = 0; $H = 0; $ox = 0; $oy = 0; $r = 0
        foreach ($ln in ($pic -split "`n")) {
            $ln = $ln.Trim()
            if (-not $ln) { continue }
            if ($ln.StartsWith('@')) { $a = $ln -split ' '; $ox = [int]$a[1]; $oy = [int]$a[2]; $r = 0; continue }
            for ($i = 0; $i -lt $ln.Length; $i++) { if ($ln[$i] -cne '.') { $px["$($oy + $r),$($ox + $i)"] = $ln[$i] } }
            if ($ox + $ln.Length -gt $W) { $W = $ox + $ln.Length }
            $r++; if ($oy + $r -gt $H) { $H = $oy + $r }
        }
        $rows = [int][Math]::Ceiling($H / 2)
        if ($side.Count -gt $rows) { $rows = $side.Count }
        $sb = New-Object Text.StringBuilder
        for ($row = 0; $row -lt $rows; $row++) {
            $s = ''
            if ($row -lt $side.Count) { $s = $side[$row] }
            $lim = $W
            if ($s -and $col -gt 0) { $lim = $col }
            if ($clip -gt 0 -and $lim -gt $clip) { $lim = $clip }
            [void]$sb.Append('  ')
            $cur = ''
            for ($x = 0; $x -lt $lim; $x++) {
                $t = $null; $b = $null
                $tk = "$(2 * $row),$x"; $bk = "$(2 * $row + 1),$x"
                if ($px.ContainsKey($tk)) { $t = $px[$tk] }
                if ($px.ContainsKey($bk)) { $b = $px[$bk] }
                if (-not $blocks) {
                    $c = $t; if ($null -eq $c) { $c = $b }
                    if ($null -eq $c) { $want = '0' } else { $want = "0;48;2;$($palette[$c])" }
                    $ch = ' '
                } elseif ($null -eq $t -and $null -eq $b) { $want = '0'; $ch = ' ' }
                elseif ($null -eq $t) { $want = "0;38;2;$($palette[$b])"; $ch = $LO }
                elseif ($null -eq $b -or $b -ceq $t) { $want = "0;38;2;$($palette[$t])"; if ($null -eq $b) { $ch = $UP } else { $ch = $FULL } }
                else { $want = "0;38;2;$($palette[$t]);48;2;$($palette[$b])"; $ch = $UP }
                if ($want -cne $cur) { [void]$sb.Append("$E[${want}m"); $cur = $want }
                [void]$sb.Append($ch)
            }
            [void]$sb.Append("$E[0m").Append($s).Append("`n")
        }
        [Console]::Error.Write($sb.ToString())
    }

    # ---- the activity line ------------------------------------------------------------------
    # The agent as the spinner: walk (along a track while something downloads), look (in its
    # box, eyes on the paperwork while something is checked).
    function Get-Sprite([string]$kind, [int]$n) {
        if (-not $color) {
            if ($rich) { return [string]([char[]](0x280B, 0x2819, 0x2839, 0x2838, 0x283C, 0x2834, 0x2826, 0x2827, 0x2807, 0x280F))[$n % 10] + ' ' }
            return ('|', '/', '-', '\')[$n % 4] + ' '
        }
        $eye = [string][char]0x2022; $e1 = $eye + $eye; $eu = [string][char]0xB0 + [char]0xB0; $es = [string][char]0x2500 + [char]0x2500
        $d = [string][char]0xB7
        $body = (Get-Fg 255 255 255) + (Get-Bg 216 38 28)
        $glass = Get-Bg 181 220 246
        if ($kind -eq 'walk') {
            $p = $n % 12; if ($p -gt 6) { $p = 12 - $p }
            $s = $DIM; $i = 0
            while ($i -lt 8) {
                if ($i -eq $p) { $s += "$RS$body$e1$RS$DIM"; $i += 2 } else { $s += $d; $i++ }
            }
            return "$s$RS "
        }
        $e = $e1
        if (7, 8, 9, 10 -contains ($n % 24)) { $e = $eu } elseif ($n % 24 -eq 18) { $e = $es }
        return "  $glass $RS$body$e$RS$glass $RS   "
    }
    function Clear-Busy {
        if ($busy.cursor) {
            [Console]::Error.Write("`r" + (' ' * ($cols - 1)) + "`r")
            if ($color) { [Console]::Error.Write("$E[?25h") }
            $busy.cursor = $false
        }
    }
    # Runs $code (a script with param()) on another thread with the activity line while it
    # works (from the third tick on: nothing for what takes under 300 ms); its output.
    function Invoke-Busy([string]$kind, [string]$label, [string]$watch, [string]$code, [object[]]$argv) {
        $ps = [PowerShell]::Create()
        try {
            [void]$ps.AddScript($code)
            foreach ($a in $argv) { [void]$ps.AddArgument($a) }
            $h = $ps.BeginInvoke()
            $n = 0
            $sw = [Diagnostics.Stopwatch]::StartNew()
            while (-not $h.AsyncWaitHandle.WaitOne(100)) {
                $n++
                if (-not $motion -or $n -lt 3) { continue }
                if (-not $busy.cursor -and $color) { [Console]::Error.Write("$E[?25l") }
                $busy.cursor = $true
                $extra = ''
                if ($watch -and (Test-Path -LiteralPath $watch)) {
                    $bytes = (Get-Item -LiteralPath $watch).Length
                    if ($bytes -ge 1000000) { $extra = '  {0:0.0} MB' -f ([Math]::Floor($bytes / 100000) / 10) }
                    elseif ($bytes -gt 0) { $extra = "  $([Math]::Floor($bytes / 1000)) KB" }
                }
                $el = ''
                if ($sw.Elapsed.TotalSeconds -ge 1) { $el = "  $([int][Math]::Floor($sw.Elapsed.TotalSeconds))s" }
                $room = $cols - 8 - 9 - $extra.Length - $el.Length - 1
                $l = $label
                if ($room -lt $l.Length) { $l = $l.Substring(0, [Math]::Max(1, $room)) }
                [Console]::Error.Write("`r${SPK}kenl:$RS " + (Get-Sprite $kind $n) + $l + "$DIM$extra$el$RS")
            }
            Clear-Busy
            return , $ps.EndInvoke($h)
        } finally {
            Clear-Busy
            $ps.Dispose()
        }
    }
    # The pictures (the same as install.sh's).
    $PicOpening = @'
BBBBBBBBBBBBBBBBBBBKKKKKKKKKKKKKKBBB
BBbBBBBBBBBBBBbBBBBKLLGGGGGGGGGGKBbB
BBBBBBBBBBBBBBBBBBBKKKKKKKKKKKKKKBBB
BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
BBBBRRRRBBBBBbBBBBBKGGGGGGGGGGGGKBBB
BBBRRRRRRDBBBBBBBBBKLGGGGGGGGGGGKBBB
BBRWWRRWWDBBBBBBBBBKGLGGGGGGGGGGKBBB
BBRWKRRWKDBBBBBBBBBKGGGGGGGGGGGGKBbB
BBRRRRRRRDBBBBBBBBBKGGGGGGGGGGGGKBBB
BBRRRRRRRDBBBBBBBBBKGGGGGGGGGGGGKBBB
BBRRRRRRRDBBBBBbBBBKKKKKKKKKKKKKKBBB
BBBYBBBYBBBBBBBBBBkkkkkkkkkkkkkkkkBB
BBKKBBKKBBBBBBBBBkkkkkkkkkkkkkkkkkkB
KKCCKKCCKKCCKKCCKKCCKKCCKKCCKKCCKKCC
CCKKCCKKCCKKCCKKCCKKCCKKCCKKCCKKCCKK
@ 39 0
YY...........................YY..
YY...........................YY..
YY....YY...YYYYY...YY.YYYY...YY..
YY...YY...YY...YY..YYYY..YY..YY..
YY..YY...YY.....YY.YY.....YY.YY..
YYYYY....YYYYYYYYY.YY.....YY.YY..
YY..YY...YY........YY.....YY.YY..
YY...YY...YY....YY.YY.....YY.YY..
YY....YY...YYYYYY..YY.....YY..YYY
'@
    $PicHome = @'
BBBBBBBBBBBgBBBBBBBBBBBBBB
BbBBBBBBBBgggBBBBBBBBBBbBB
BBBKKKKKKKKKKKKKKKKKBBBBBB
BBBKLLGGGGGGGGGGGGGKBBBBBB
BBBKKKKKKKKKKKKKKKKKBBBBBB
BBBKLGGGRRRRGGGGGGGKBBBBBB
BBBKGLGRRRRRRDGGGGGKBBbBBB
BbBKGGRWWRRWWDGGGGGKBBBBBB
BBBKGGRWKRRWKDGGGGGKBBBBBB
BBBKGGRRRRRRRDGGGGGKBBBBBB
BBBKGGRRRRRRRDGGGGGKBBBBBB
BBBKGGGYGGGYGGGGGGGKBBBBbB
BBBKGGKKGGKKGGGGGGGKBBBBBB
BBBKKKKKKKKKKKKKKKKKBBBBBB
BBkkkkkkkkkkkkkkkkkkkBBBBB
KKCCKKCCKKCCKKCCKKCCKKCCKK
CCKKCCKKCCKKCCKKCCKKCCKKCC
'@
    $PicRefused = @'
kkkkkkkkWkkkkkkkkWkkkkkkkk
kkkkkWkkkkkXXXkkkkkWkkkkkk
kkkkkkkkkkXXXXXkkkkkkkkkkk
kkkKKKKKKKKKKKKKKKKKKkkkkk
kkkKLLGGGGGGGGGGGGGGKkkkkk
kkkKKKKKKKKKKKKKKKKKKkkkkk
kkkKLGGGRRRRGGGGGGGGKkkkkk
kkkKGLGRRRRRRDGGGGGGKkkkkk
kkkKGGRWWRRWWDGGGGGGKkkkkk
kkkKGGRWWRRWWDGGGGGGKkkkkk
kkkKGGRWKRRWKDGGGGGGKkkkkk
kkkKGGRRRRRRRDGGGGGGKkkkkk
kkkKGGRRRRRRRDGGGGGGKkkkkk
kkkKGGGYGGGYGGGGGGGGKkkkkk
kkkKKKKKKKKKKKKKKKKKKkkkkk
kkKKKKKKKKKKKKKKKKKKKKkkkk
YYKKYYKKYYKKYYKKYYKKYYKKYY
YKKYYKKYYKKYYKKYYKKYYKKYYK
@ 29 4
XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX
X.............................X
X.XX..XXX.XXX.X.X..XX.XXX.XX..X
X.X.X.X...X...X.X.X...X...X.X.X
X.XX..XX..XX..X.X..X..XX..X.X.X
X.X.X.X...X...X.X...X.X...X.X.X
X.X.X.XXX.X...XXX.XX..XXX.XX..X
X.............................X
XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX
'@

    if (-not $Base) { $Base = $DefaultBase }
    $Base = $Base.TrimEnd('/')
    function Get-HostOf([string]$u) { ([Uri]$u).Authority }
    function Test-Loopback([string]$u) { $u -match '^http://(127\.0\.0\.1|localhost|\[::1\])(:[0-9]+)?(/|$)' }
    if (-not $Base.StartsWith('https://') -and -not (Test-Loopback $Base)) { Fail 'the download base must be https://' @("base      $Base") }
    if (-not $InstallDir) { $InstallDir = Join-Path $env:LOCALAPPDATA 'kenl\bin' }
    if ($Version) { $Version = $Version.TrimStart('v') }
    if ($Version -and $Version -notmatch '^[0-9A-Za-z.+-]+$') { Fail "bad version: $Version" }
    # The channel's pointer file names its newest version (docs/release.md, "Channels"). kenl
    # setup records the channel for `kenl update`, unless a -Version was pinned without one.
    $setupChannel = if ($Channel) { $Channel } elseif ($Version) { '' } else { 'stable' }
    $pointer = switch ($(if ($Channel) { $Channel } else { 'stable' })) {
        'stable' { 'latest.txt' } 'rc' { 'rc.txt' } 'dev' { 'dev.txt' }
        default { Fail "unknown channel: $Channel" @("$arrow stable, rc or dev") }
    }
    if (-not [Environment]::Is64BitOperatingSystem -or $env:PROCESSOR_ARCHITECTURE -eq 'ARM64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'ARM64') {
        Fail 'kenl for Windows needs x86-64'
    }
    $tls = [Net.ServicePointManager]::SecurityProtocol
    [Net.ServicePointManager]::SecurityProtocol = $tls -bor [Net.SecurityProtocolType]::Tls12
    # Pictures and symbols go out as UTF-8 (the console's code page is put back at the end).
    $savedEncoding = $null
    if (-not $plain) { try { $savedEncoding = [Console]::OutputEncoding; [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { $savedEncoding = $null } }

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('kenl-install-' + [guid]::NewGuid())
    New-Item -ItemType Directory $tmp | Out-Null
    try {
        # The opening: the agent beside its kennel, the lid up.
        if (-not $Quiet -and -not $plain) {
            $tag = 'keep your agent off the furniture.'
            $sub = "kenl installer $mid windows-x86_64"
            if ($art -and $cols -ge 75) {
                Out-Line ''
                Show-Picture $PicOpening 39 @('', '', '', '', '', "$IT$tag$RS", "$DIM$sub$RS")
                Out-Line ''
            } elseif ($art -and $cols -ge 40) {
                Out-Line ''; Show-Picture $PicOpening 0 @() 36
                Out-Line "  $IT$tag$RS"; Out-Line "  $DIM$sub$RS"; Out-Line ''
            } else {
                Out-Line "${SPK}kenl$RS  $IT$tag$RS"; Out-Line "      $DIM$sub$RS"; Out-Line ''
            }
        }

        # Invoke-WebRequest saves without a Mark of the Web: no SmartScreen prompt for kenl.exe.
        # It runs on another thread so the activity line can move; the same call either way.
        $download = @'
param([string]$u, [string]$f)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try {
    Invoke-WebRequest -UseBasicParsing -Uri $u -OutFile $f -TimeoutSec 600
    return ''
} catch {
    $r = $_.Exception.Response
    if ($r -and $r.StatusCode) { return "HTTP $([int]$r.StatusCode)" }
    return $_.Exception.Message
}
'@
        function Get-File([string]$u, [string]$f, [string]$label = 'fetching the paperwork', [string]$watch = '') {
            $r = Invoke-Busy 'walk' $label $watch $download @($u, $f)
            if ($r.Count -gt 0 -and $r[0]) { return [string]$r[0] }
            return $null
        }
        function Get-Required([string]$u, [string]$f, [string]$label = 'fetching the paperwork', [string]$watch = '') {
            $why = Get-File $u $f $label $watch
            if ($why) { Fail "cannot download $(Split-Path -Leaf $u)" @("from      $(Get-HostOf $u)", "reason    $why") }
        }

        # The release key. TEST ONLY: KENL_INSTALL_TEST_PUBLIC_KEY (a PEM file) replaces it, and
        # only for a base on this machine (http://127.0.0.1 or localhost).
        $pem = $ReleasePublicKeyPem
        if ($env:KENL_INSTALL_TEST_PUBLIC_KEY) {
            if (-not (Test-Loopback $Base)) { Fail 'KENL_INSTALL_TEST_PUBLIC_KEY is for tests on 127.0.0.1' }
            $pem = [IO.File]::ReadAllText($env:KENL_INSTALL_TEST_PUBLIC_KEY)
            Warn "TEST KEY: trusting $($env:KENL_INSTALL_TEST_PUBLIC_KEY) instead of the release key"
        }
        if (-not $pem) { Fail 'this installer has no release key yet' @("$arrow build from source: docs/first-session.md") }
        $key = ConvertFrom-Ed25519Pem $pem
        if (-not $key) { Fail "the release key isn't an Ed25519 public key" }

        if (-not $Version) {
            $fallback = $false
            $why = Get-File "$Base/$pointer" (Join-Path $tmp 'latest')
            if ($why -eq 'HTTP 404' -and -not $Channel) {
                # No stable release yet: the default channel takes the newest rc (and kenl setup
                # records rc, so kenl update follows it). An explicit stable channel does not.
                $Channel = 'rc'; $pointer = 'rc.txt'; $setupChannel = 'rc'; $fallback = $true
                Get-Required "$Base/$pointer" (Join-Path $tmp 'latest')
            } elseif ($why -eq 'HTTP 404' -and $Channel -eq 'stable') {
                Fail 'no stable release yet' @("from      $(Get-HostOf $Base)", "$arrow -Channel rc: the newest release candidate")
            } elseif ($why) {
                Fail "cannot download $pointer" @("from      $(Get-HostOf $Base)", "reason    $why")
            }
            $Version = ([IO.File]::ReadAllText((Join-Path $tmp 'latest')) -split "`n")[0].Trim()
            if ($Version -notmatch '^[0-9A-Za-z.+-]+$') { Fail "$pointer holds no version" @("from      $(Get-HostOf $Base)") }
            switch ($Channel) {
                'stable' { Step 'channel stable' 'BY THE BOOK' 'info' @('version', $Version, 'pointer', $pointer) }
                'rc' {
                    if ($fallback) { Step 'channel rc' 'STILL WARM' 'info' @('version', $Version, 'stable', 'no release yet') }
                    else { Step 'channel rc' 'STILL WARM' 'info' @('version', $Version, 'pointer', $pointer) }
                }
                'dev' { Step 'channel dev' 'WET PAINT' 'info' @('version', $Version, 'pointer', $pointer) }
            }
        }
        $rel = "$Base/v$Version"

        # 1. SHA256SUMS, signed by the release key.
        $sums = Join-Path $tmp 'SHA256SUMS'
        $why = Get-File "$rel/SHA256SUMS" $sums
        if ($why -eq 'HTTP 404') { Fail "no release $Version" @("from      $(Get-HostOf $Base)") }
        if ($why) { Fail 'cannot download SHA256SUMS' @("from      $(Get-HostOf $Base)", "reason    $why") }
        Get-Required "$rel/SHA256SUMS.sig" (Join-Path $tmp 'SHA256SUMS.sig')
        $verify = "param(`$k, `$m, `$s)`n`$ErrorActionPreference = 'Stop'`nfunction Test-Ed25519 {`n$(${function:Test-Ed25519})`n}`nTest-Ed25519 `$k `$m `$s"
        $r = Invoke-Busy 'look' 'checking the wax seal' '' $verify @($key, [IO.File]::ReadAllBytes($sums), [IO.File]::ReadAllBytes((Join-Path $tmp 'SHA256SUMS.sig')))
        $ok = $null
        if ($r.Count -eq 1) { $ok = $r[0] } elseif ($r.Count -gt 1) { $ok = @($r) }
        if (-not $ok) { Refuse "SHA256SUMS isn't signed by the release key" @("release   $Version", "from      $(Get-HostOf $Base)") }
        Step "release $Version" 'SEALED' 'good' @('from', (Get-HostOf $Base), 'signature', 'ok')

        $listed = @{}
        foreach ($l in [IO.File]::ReadAllLines($sums)) {
            if ($l -match '^([0-9a-fA-F]{64}) [ *](.+)$') { if (-not $listed.ContainsKey($Matches[2])) { $listed[$Matches[2]] = $Matches[1].ToLower() } }
        }

        # 2. kenl.exe, its checksum and its version.
        $bin = "kenl-$Version-windows-x86_64.exe"
        if (-not $listed.ContainsKey($bin)) { Fail "release $Version has no kenl for windows-x86_64" }
        $exe = Join-Path $tmp 'kenl.exe'
        Get-Required "$rel/$bin" $exe "fetching kenl $Version" $exe
        $got = (Get-FileHash -Algorithm SHA256 $exe).Hash.ToLower()
        if ($got -ne $listed[$bin]) { Refuse "$bin doesn't match SHA256SUMS" @("expected  $(Get-Short $listed[$bin])", "got       $(Get-Short $got)") }
        $size = (Get-Item -LiteralPath $exe).Length
        if ($size -ge 1000000) { $size = '{0:0.0} MB' -f ([Math]::Floor($size / 100000) / 10) } else { $size = "$([Math]::Ceiling($size / 1000)) KB" }
        Step "downloaded kenl $Version" 'SNIFF TEST OK' 'good' @('sha256', "ok $($got.Substring(0, 12))", 'size', $size)
        $said = ''
        try { $said = (& $exe --version | Select-Object -First 1) } catch { }
        if (((("$said".Trim() -split ' ') | Select-Object -First 2) -join ' ') -ne "kenl $Version") { Refuse "$bin isn't kenl $Version" @("reports   $(if ($said) { $said } else { 'nothing' })") }
        Step 'asked its name' 'NAME CHECKS OUT' 'good' @('says', "kenl $Version")

        # 3. Install.
        New-Item -ItemType Directory -Force $InstallDir | Out-Null
        $dest = Join-Path $InstallDir 'kenl.exe'
        if ((Test-Path $dest) -and ((Get-FileHash -Algorithm SHA256 $dest).Hash.ToLower() -eq $got)) {
            Step "kenl $Version is already installed" 'ALREADY HOME' 'info' @('in', (Get-Tilde $InstallDir))
        } else {
            $new = Join-Path $InstallDir ".kenl.exe.new"
            Copy-Item -Force $exe $new
            try {
                if (Test-Path $dest) {
                    # A running kenl.exe can be renamed but not overwritten.
                    $old = Join-Path $InstallDir ".kenl.exe.old"
                    Remove-Item -Force $old -ErrorAction SilentlyContinue
                    Move-Item -Force $dest $old
                    Remove-Item -Force $old -ErrorAction SilentlyContinue
                }
                Move-Item -Force $new $dest
            } catch {
                Remove-Item -Force $new -ErrorAction SilentlyContinue
                Fail "cannot replace $dest" @("reason    $($_.Exception.Message)")
            }
            Step "installed kenl $Version" 'MOVED IN' 'good' @('in', (Get-Tilde $InstallDir))
        }

        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        if (-not $userPath) { $userPath = '' }
        $onPath = ($userPath -split ';') -contains $InstallDir
        if (-not $onPath -and -not $NoModifyPath) {
            [Environment]::SetEnvironmentVariable('Path', (($userPath.TrimEnd(';'), $InstallDir) -join ';').TrimStart(';'), 'User')
            $env:Path = "$env:Path;$InstallDir"
            Fact 'PATH' 'added (new terminals)'
        } elseif (-not $onPath) {
            Fact 'PATH' "$InstallDir isn't on PATH"
        }

        # 4. The runtime: kenl setup verifies the bundle again and installs it.
        $platform = if ($env:KENL_WINDOWS_BACKEND -eq 'krun') { 'windows-x86_64' } else { 'linux-x86_64' }
        $first = 'kenl doctor'
        if ($NoRuntime) {
            $first = 'kenl setup'
        } elseif (-not $listed.ContainsKey("kenl-runtime-$Version-$platform.tar")) {
            Say "release $Version has no microVM runtime for $platform"
        } else {
            Step 'kenl setup' 'BUILDING THE KENNEL' 'info'
            $saved = $env:KENL_RELEASES_URL; $savedChannel = $env:KENL_CHANNEL
            $savedQ = $env:KENL_QUIET
            $savedA = $env:KENL_ANIMATE
            $env:KENL_RELEASES_URL = $Base; $env:KENL_CHANNEL = $setupChannel
            if ($Quiet) { $env:KENL_QUIET = '1' }
            if ($NoMotion) { $env:KENL_ANIMATE = '0' }
            try { & $dest setup --release --yes; $code = $LASTEXITCODE } finally { $env:KENL_RELEASES_URL = $saved; $env:KENL_QUIET = $savedQ; $env:KENL_ANIMATE = $savedA; $env:KENL_CHANNEL = $savedChannel }
            if ($code -ne 0) { Fail "kenl is installed; the microVM runtime isn't" @("$arrow kenl setup", "$arrow kenl doctor") }
        }
        $gone = 'docs/install.md#uninstall'
        if ($art -and $cols -ge 74 -and -not $Quiet) {
            Out-Line ''
            Show-Picture $PicHome 29 @('', (Get-Stamp 'good' 'KENNEL BUILT'), "${DIM}kenl $Version $mid windows-x86_64$RS", '',
                "${DIM}home$RS  $(Get-Tilde $dest)", '', "$CMDC$arrow $first$RS", "$CMDC$arrow kenl claude$RS")
            Out-Line "  ${DIM}uninstall$RS  $gone"
            return
        }
        if (-not $plain -and -not $Quiet) { Out-Line ''; Out-Line ('  ' + (Get-Stamp 'good' 'KENNEL BUILT') + "  kenl $Version") }
        Next $first
        if ($first -ne 'kenl doctor') { Next 'kenl doctor' }
        Fact 'uninstall' $gone
    } finally {
        Clear-Busy
        [Net.ServicePointManager]::SecurityProtocol = $tls
        if ($savedEncoding) { try { [Console]::OutputEncoding = $savedEncoding } catch { } }
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    }
}

# A console window without escape sequences (an old conhost): turn them on, or $false.
function Enable-KenlVt {
    try {
        if (-not ('KenlVt' -as [type])) {
            Add-Type -Name KenlVt -Namespace '' -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int n);
[DllImport("kernel32.dll")] public static extern bool GetConsoleMode(IntPtr h, out int m);
[DllImport("kernel32.dll")] public static extern bool SetConsoleMode(IntPtr h, int m);
'@
        }
        $h = [KenlVt]::GetStdHandle(-12)
        $m = 0
        if (-not [KenlVt]::GetConsoleMode($h, [ref]$m)) { return $false }
        return [KenlVt]::SetConsoleMode($h, $m -bor 4)
    } catch { return $false }
}

# The raw 32-byte key from a PEM SubjectPublicKeyInfo, or $null.
function ConvertFrom-Ed25519Pem([string]$Pem) {
    $b64 = ($Pem -split "`n" | Where-Object { $_ -notmatch '^-----' }) -join ''
    try { $der = [Convert]::FromBase64String($b64.Trim()) } catch { return $null }
    $prefix = [byte[]](0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00)
    if ($der.Length -ne 44) { return $null }
    for ($i = 0; $i -lt 12; $i++) { if ($der[$i] -ne $prefix[$i]) { return $null } }
    return , ([byte[]]$der[12..43])
}

# Ed25519 verification (RFC 8032, section 5.1.7) with System.Numerics.BigInteger: Windows
# PowerShell 5.1 has no Ed25519 of its own. Its parameters are in a param() block so that its
# text runs as it is on the installer's worker thread.
function Test-Ed25519 {
    param([byte[]]$Key, [byte[]]$Msg, [byte[]]$Sig)
    if ($Key.Length -ne 32 -or $Sig.Length -ne 64) { return $false }
    $prime = [bigint]::Pow(2, 255) - 19
    $order = [bigint]::Pow(2, 252) + [bigint]::Parse('27742317777372353535851937790883648493')
    function EdMod([bigint]$x) { $r = [bigint]::Remainder($x, $prime); if ($r.Sign -lt 0) { $r += $prime }; return $r }
    function EdInv([bigint]$x) { return [bigint]::ModPow((EdMod $x), $prime - 2, $prime) }
    function EdLe([byte[]]$b) { $c = New-Object byte[] ($b.Length + 1); [Array]::Copy($b, $c, $b.Length); return New-Object System.Numerics.BigInteger (, $c) }
    $d = EdMod ([bigint](-121665) * (EdInv 121666))
    $sqrtm1 = [bigint]::ModPow(2, ($prime - 1) / 4, $prime)
    function EdRecoverX([bigint]$y, [int]$s) {
        if ($y -ge $prime) { return $null }
        $x2 = EdMod (($y * $y - 1) * (EdInv ($d * $y * $y + 1)))
        if ($x2.IsZero) { if ($s -eq 1) { return $null }; return [bigint]::Zero }
        $x = [bigint]::ModPow($x2, ($prime + 3) / 8, $prime)
        if (-not (EdMod ($x * $x - $x2)).IsZero) { $x = EdMod ($x * $sqrtm1) }
        if (-not (EdMod ($x * $x - $x2)).IsZero) { return $null }
        if ([int]($x % 2) -ne $s) { $x = $prime - $x }
        return $x
    }
    function EdDecode([byte[]]$b) {
        $n = EdLe $b
        $t = [bigint]::Pow(2, 255)
        $y = [bigint]::Remainder($n, $t)
        $x = EdRecoverX $y ([int][bigint]::Divide($n, $t))
        if ($null -eq $x) { return $null }
        return , @($x, $y, [bigint]::One, (EdMod ($x * $y)))
    }
    function EdAdd($U, $W) {
        $a = EdMod (($U[1] - $U[0]) * ($W[1] - $W[0]))
        $b = EdMod (($U[1] + $U[0]) * ($W[1] + $W[0]))
        $c = EdMod (2 * $U[3] * $W[3] * $d)
        $e = EdMod (2 * $U[2] * $W[2])
        $f = $b - $a; $g = $e - $c; $h = $e + $c; $i = $b + $a
        return , @((EdMod ($f * $g)), (EdMod ($h * $i)), (EdMod ($g * $h)), (EdMod ($f * $i)))
    }
    function EdMul([bigint]$n, $U) {
        $acc = @([bigint]::Zero, [bigint]::One, [bigint]::One, [bigint]::Zero)
        while ($n.Sign -gt 0) {
            if (-not $n.IsEven) { $acc = EdAdd $acc $U }
            $U = EdAdd $U $U
            $n = $n / 2
        }
        return , $acc
    }
    $A = EdDecode $Key
    $R = EdDecode ([byte[]]$Sig[0..31])
    if ($null -eq $A -or $null -eq $R) { return $false }
    $s = EdLe ([byte[]]$Sig[32..63])
    if ($s -ge $order) { return $false }
    $sha = [Security.Cryptography.SHA512]::Create()
    $buf = New-Object byte[] (64 + $Msg.Length)
    [Array]::Copy($Sig, 0, $buf, 0, 32)
    [Array]::Copy($Key, 0, $buf, 32, 32)
    [Array]::Copy($Msg, 0, $buf, 64, $Msg.Length)
    $k = [bigint]::Remainder((EdLe $sha.ComputeHash($buf)), $order)
    $by = EdMod (4 * (EdInv 5))
    $bx = EdRecoverX $by 0
    $B = @($bx, $by, [bigint]::One, (EdMod ($bx * $by)))
    $sB = EdMul $s $B
    $rhs = EdAdd $R (EdMul $k $A)
    return ((EdMod ($sB[0] * $rhs[2] - $rhs[0] * $sB[2])).IsZero -and (EdMod ($sB[1] * $rhs[2] - $rhs[1] * $sB[2])).IsZero)
}

try {
    Install-Kenl -Version $Version -Channel $Channel -Base $Base -InstallDir $InstallDir -NoRuntime ([bool]$NoRuntime) -NoModifyPath ([bool]$NoModifyPath) -Quiet ([bool]$Quiet) -NoMotion ([bool]$NoMotion)
} catch {
    # Errors kenl raised are printed where they happen; anything else is printed here.
    if (-not $_.Exception.Data['kenl']) {
        $m = $_.Exception.Message
        if (-not $m.StartsWith('kenl: ')) { $m = "kenl: error: $m" }
        [Console]::Error.WriteLine($m)
    }
    # Run as a file: exit 1. Through `irm | iex`: leave the session open.
    if ($PSCommandPath) { exit 1 }
    $global:LASTEXITCODE = 1
}
