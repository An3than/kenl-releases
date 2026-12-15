#!/bin/sh
# kenl installer for Linux and macOS (docs/install.md; ADR 0016).
#
#   curl -fsSL https://kenl.io/install.sh | sh
#   curl -fsSL https://kenl.io/install.sh | sh -s -- --version 0.1.0
#   curl -fsSL https://kenl.io/install.sh | sh -s -- --fleet [--systemd]
#
# Installs the kenl CLI into ~/.local/bin, then runs `kenl setup`, which downloads and verifies
# the microVM runtime bundle for this kenl version itself. With --fleet it installs the fleet
# server, kenl-fleet, instead (Linux).
#
# Before anything is installed: SHA256SUMS of the release must carry a valid Ed25519 signature
# by the release key below (checked with OpenSSL 3, else with bc), every file must match its
# line in SHA256SUMS, and the binary must report the version asked for. Any mismatch: nothing
# is installed. No root needed; the installer never runs sudo.
#
# Options (or environment):
#   --version V     a release version (KENL_VERSION; default: the channel's pointer file)
#   --channel C     stable, rc or dev (KENL_CHANNEL; default stable): the pointer file that
#                   names the version is <base>/latest.txt, rc.txt or dev.txt. Without a channel
#                   and before the first stable release (no latest.txt), the newest rc
#   --base URL      where releases live (KENL_DOWNLOAD_BASE; default below)
#   --dir DIR       where binaries go (KENL_INSTALL_DIR; default ~/.local/bin, and
#                   /usr/local/bin for --fleet as root)
#   --no-runtime    skip `kenl setup` (KENL_NO_RUNTIME=1); kenl offers the runtime on first use
#   --fleet         install kenl-fleet instead of kenl
#   --systemd       with --fleet: also install the example system unit (as root it goes to
#                   /etc/systemd/system; otherwise it is written to ~/.config/kenl-fleet/ and
#                   the commands to install it are printed)
#   --quiet         errors and what needs you only (KENL_QUIET=1)
#   --no-motion     no animation (KENL_ANIMATE=0)
#   --uninstall     preview CLI removal. Add --apply to remove it.
#
# Output (docs/cli-style.md): on a terminal, pictures and stamps in kenl's colors on stderr,
# with an activity line while something downloads or is checked. Plain text, no escape codes,
# in pipes and files, with TERM=dumb, in CI, or with KENL_COLOR=never; NO_COLOR drops colors and
# pictures; KENL_WHIMSY=0 drops the pictures; ASCII when the locale is not UTF-8 (KENL_GLYPHS).
#
# Release layout under the base (docs/install.md has the table):
#   latest.txt, rc.txt, dev.txt, v<version>/SHA256SUMS, v<version>/SHA256SUMS.sig, v<version>/<files>
#
# POSIX sh (dash, bash, zsh, busybox ash); needs curl, and sha256sum or shasum.
set -eu

# The default download base. kenl itself uses the same default for runtime bundles
# (DEFAULT_BASE in crates/kenl-cli/src/runtime.rs); install.ps1 has the same line.
# scripts/check-release-keys.sh checks that the three agree.
DEFAULT_BASE="https://kenl.io/releases"

# PLACEHOLDER: the release public key (Ed25519, PEM, as scripts/release-key.sh prints it).
# Replace with the real one (docs/release.md, "Keys"). Empty: this installer refuses to install.
RELEASE_PUBLIC_KEY_PEM="-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEADJrHV++ckrXzC12cQsbPpLe1+EetPzh5fHJNtYnY63g=
-----END PUBLIC KEY-----"

# ---- output for people (docs/cli-style.md) -------------------------------------------------
#
# plain=1: pipes, files, TERM=dumb, CI: the words only. Else: color (truecolor, 256 or 16),
# Unicode or ASCII symbols, pictures (art) and the activity line (motion), each decided once.

ui_init() {
  plain=0 color=0 uni=0 motion=0 art=0 depth=16 cols=80
  E=$(printf '\033')
  forced=0
  case "${KENL_COLOR:-auto}" in
    never) plain=1 ;;
    always) forced=1 ;;
  esac
  if [ "$forced" = 0 ] && ! [ -t 2 ]; then plain=1; fi
  [ "${TERM:-}" = dumb ] && [ "$forced" = 0 ] && plain=1
  case "${CI:-}" in ''|0|false) ;; *) [ "$forced" = 1 ] || plain=1 ;; esac
  if [ "$plain" = 0 ]; then
    color=1
    [ -n "${NO_COLOR:-}" ] && [ "$forced" = 0 ] && color=0
    # kenl's rule (crates/kenl-cli/src/ui.rs): KENL_GLYPHS, else Unicode unless the locale
    # says it is not UTF-8 or the console is the Linux one.
    case "${KENL_GLYPHS:-}" in
      unicode) uni=1 ;;
      ascii) ;;
      *) case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in ''|*[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) uni=1 ;; esac
         [ "${TERM:-}" = linux ] && uni=0 ;;
    esac
    case "${COLORTERM:-}" in truecolor|24bit) depth=true ;; *) case "${TERM:-}" in *256*) depth=256 ;; esac ;; esac
    cols=${COLUMNS:-}
    case "$cols" in ''|*[!0-9]*) cols=$(stty size 0<&2 2>/dev/null | awk '{ print $2 }') ;; esac
    case "$cols" in ''|*[!0-9]*|0) cols=80 ;; esac
    if [ "$forced" = 0 ] && [ "$quiet" = 0 ] && [ "${KENL_ANIMATE:-1}" != 0 ] && [ "$no_motion" = 0 ] \
      && sleep 0.01 2>/dev/null; then
      motion=1
    fi
    case "${KENL_WHIMSY:-1}" in 0|false|off|no) ;; *) [ "$color" = 1 ] && [ "$quiet" = 0 ] && art=1 ;; esac
  fi
  # Roles: speaker, ok, error, warning, command, dim, stamp tones.
  R="" B="" OKC="" ERRC="" WARNC="" CMDC="" DIM="" IT=""
  if [ "$color" = 1 ]; then
    R="${E}[0m" B="${E}[1m" IT="${E}[3m"
    SPK="$B$(fgc 242 177 9 214 33)" OKC="$(fgc 79 209 139 78 32)" ERRC="$B$(fgc 236 59 36 202 91)"
    WARNC="$B$(fgc 255 106 19 208 33)" CMDC="$(fgc 55 163 236 75 36)" DIM="$(fgc 155 152 143 246 90)"
  else
    SPK=""
  fi
  if [ "$uni" = 1 ]; then dot="●" arrow="→" mid="·" ell="…"; else dot="*" arrow="->" mid="-" ell="..."; fi
  [ "$plain" = 1 ] && arrow="->"
  bg_pid="" cursor=0
}

# fgc R G B N256 N16: the escape for a foreground color at this terminal's depth.
fgc() {
  case "$depth" in
    true) printf '%s[38;2;%s;%s;%sm' "$E" "$1" "$2" "$3" ;;
    256) printf '%s[38;5;%sm' "$E" "$4" ;;
    *) printf '%s[%sm' "$E" "$5" ;;
  esac
}
bgc() {
  case "$depth" in
    true) printf '%s[48;2;%s;%s;%sm' "$E" "$1" "$2" "$3" ;;
    256) printf '%s[48;5;%sm' "$E" "$4" ;;
    *) printf '%s[%sm' "$E" "$(($5 + 10))" ;;
  esac
}

# stamp TONE WORDS: a rubber stamp (good, bad, info), on stdout.
stamp() {
  if [ "$color" = 1 ]; then
    case "$1" in
      good) printf '%s%s%s %s %s' "$B" "$(fgc 22 21 20 233 30)" "$(bgc 79 209 139 78 32)" "$2" "$R" ;;
      bad) printf '%s%s%s %s %s' "$B" "$(fgc 255 255 255 231 97)" "$(bgc 216 38 28 160 31)" "$2" "$R" ;;
      *) printf '%s%s%s %s %s' "$B" "$(fgc 22 21 20 233 30)" "$(bgc 242 177 9 214 33)" "$2" "$R" ;;
    esac
  else
    printf '[%s]' "$2"
  fi
}

# A hash as shown: whole in plain text, its first 16 digits on a terminal.
short() { if [ "$plain" = 1 ]; then printf '%s\n' "$1"; else printf '%s%s\n' "$(printf '%s' "$1" | cut -c1-16)" "$ell"; fi; }

# ~ for $HOME at the start of a path, for showing.
tilde() { case "$1" in "$HOME"/*) printf '~%s\n' "${1#"$HOME"}" ;; *) printf '%s\n' "$1" ;; esac; }

out() { printf '%s\n' "$*" >&2; }
say() { [ "$quiet" = 1 ] || out "${SPK}kenl:$R $*"; }
warn() { out "${SPK}kenl:$R ${WARNC}$*$R"; }
fact() { [ "$quiet" = 1 ] || printf '        %s%-10s%s %s\n' "$DIM" "$1" "$R" "$2" >&2; }
next() { [ "$quiet" = 1 ] || out "        $CMDC$arrow $*$R"; }

# step HEAD [STAMP TONE [KEY VALUE]...]: a step done. Plain: the head, then its facts under it.
# On a terminal: one line, the head, its stamp, the facts after it (under it when too wide).
step() {
  [ "$quiet" = 1 ] && return 0
  if [ "$live" = 1 ]; then
    seal="$dot  $2"
    activity=$(printf '%.30s' "$1")
    meter=""
    scene_frame
    return 0
  fi
  head=$1; st=${2:-}; tone=${3:-good}
  if [ $# -ge 3 ]; then shift 3; else shift $#; fi
  if [ "$plain" = 1 ]; then
    out "kenl: $head"
    while [ $# -ge 2 ]; do fact "$1" "$2"; shift 2; done
    return 0
  fi
  line="${SPK}kenl:$R $OKC$dot$R $head"
  w=$((8 + ${#head}))
  if [ -n "$st" ]; then
    pad=$((${hw:-22} - ${#head})); [ "$pad" -lt 1 ] && pad=1
    line="$line$(printf "%${pad}s" '')$(stamp "$tone" "$st")"
    w=$((w + pad + ${#st} + 2))
  fi
  facts="" fw=0
  for a in "$@"; do fw=$((fw + ${#a} + 2)); done
  if [ $((w + fw)) -lt "$cols" ]; then
    while [ $# -ge 2 ]; do
      [ -n "$facts" ] && facts="$facts $DIM$mid$R "
      facts="$facts$DIM$1$R $2"
      shift 2
    done
    out "$line${facts:+  $facts}"
  else
    out "$line"
    while [ $# -ge 2 ]; do fact "$1" "$2"; shift 2; done
  fi
}

# die HEAD [DETAIL]...: an error; exit 1.
die() {
  spin_clear
  if [ "${live:-0}" = 1 ]; then
    live=0
    out "  ${ERRC}Installation stopped$R  $DIM$track$R"
    case "$1" in
      *download*) out "  Check your connection and retry the installer." ;;
      *signature*|*signed*|*match*) out "  Check the release source before retrying." ;;
    esac
  fi
  if [ "$plain" = 1 ]; then printf 'kenl: error: %s\n' "$1" >&2
  else out "${SPK}kenl:$R ${ERRC}error:$R $B$1$R"
  fi
  shift
  for l in "$@"; do printf '        %s\n' "$l" >&2; done
  exit 1
}

# refuse HEAD [DETAIL]...: a release that fails a check: the slammed lid and the REFUSED stamp,
# then the error. Nothing is installed by then.
refuse() {
  spin_clear
  if [ "$art" = 1 ] && [ "$cols" -ge 64 ]; then
    out ""
    draw pic_refused
    out ""
  elif [ "$plain" = 0 ] && [ "$quiet" = 0 ]; then
    out ""
    out "  $(stamp bad 'R E F U S E D')"
  fi
  h=$1; shift
  die "$h" "$@" "${B}nothing installed$R"
}

# ---- pictures -----------------------------------------------------------------------------
#
# A picture is pixels in letters (the palette below; `.` is see-through), drawn with half blocks:
# one character cell is two pixels, one above the other. `@ X Y` places the pixels after it at
# column X, row Y.
#
# draw PICTURE [COL SIDE [CLIP]]: SIDE is text beside the picture, one line per character row,
# from column COL on; CLIP cuts the picture at that column.
draw() {
  "$1" | ART_LIVE=${live:-0} DEPTH=$depth GLYPHS=$uni ART_COL=${2:-0} ART_SIDE=${3:-} ART_CLIP=${4:-0} awk '
    BEGIN {
      split("R 216;38;28 160 1|D 168;29;21 124 1|G 181;220;246 153 14|L 230;243;252 195 15|W 255;255;255 231 15|K 22;21;20 233 0|Y 242;177;9 214 11|B 31;79;209 26 4|b 26;63;170 25 4|C 247;240;225 230 15|g 79;209;139 78 10|X 236;59;36 202 9|P 255;143;177 211 13|O 255;106;19 208 3|k 59;57;54 237 8|S 55;163;236 75 12", e, "|")
      for (i in e) { split(e[i], f, " "); rgb[f[1]] = f[2]; c256[f[1]] = f[3]; c16[f[1]] = f[4] }
      depth = ENVIRON["DEPTH"]; col = ENVIRON["ART_COL"] + 0; clip = ENVIRON["ART_CLIP"] + 0
      n = split(ENVIRON["ART_SIDE"], side, "\n")
      UP = "\342\226\200"; LO = "\342\226\204"; FULL = "\342\226\210"; ascii = ENVIRON["GLYPHS"] != 1
      ox = 0; oy = 0; r = 0; W = 0; H = 0
    }
    function sgr(c, bg,   n) {
      if (depth == "true") return (bg ? "48;2;" : "38;2;") rgb[c]
      if (depth == "256") return (bg ? "48;5;" : "38;5;") c256[c]
      n = c16[c] + 0
      return n < 8 ? (bg ? 40 : 30) + n : (bg ? 100 : 90) + n - 8
    }
    /^@/ { split($0, a, " "); ox = a[2] + 0; oy = a[3] + 0; r = 0; next }
    {
      for (i = 1; i <= length($0); i++) { c = substr($0, i, 1); if (c != ".") px[oy + r, ox + i - 1] = c }
      if (ox + length($0) > W) W = ox + length($0)
      r++; if (oy + r > H) H = oy + r
    }
    END {
      rows = int((H + 1) / 2); if (n > rows) rows = n
      for (row = 0; row < rows; row++) {
        y = row * 2; s = side[row + 1]; lim = (s != "" && col > 0) ? col : W
        if (clip > 0 && lim > clip) lim = clip
        line = "  "; cur = ""
        if (ENVIRON["ART_LIVE"] == 1) line = "\r\033[2K" line
        for (x = 0; x < lim; x++) {
          t = ((y, x) in px) ? px[y, x] : ""; b = ((y + 1, x) in px) ? px[y + 1, x] : ""
          if (ascii) { c = (t != "") ? t : b; want = (c == "") ? "0" : "0;" sgr(c, 1); ch = " " }
          else if (t == "" && b == "") { want = "0"; ch = " " }
          else if (t == "") { want = "0;" sgr(b, 0); ch = LO }
          else if (b == "" || b == t) { want = "0;" sgr(t, 0); ch = (b == t) ? FULL : UP }
          else { want = "0;" sgr(t, 0) ";" sgr(b, 1); ch = UP }
          if (want != cur) { line = line "\033[" want "m"; cur = want }
          line = line ch
        }
        print line "\033[0m" s
      }
    }' >&2
}

# The agent beside its kennel, the lid up: kenl.io's blue stage and checkered floor.
pic_opening() {
  cat <<'P'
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
P
}

# The agent in its kennel, the lid down, the light green.
pic_home() {
  cat <<'P'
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
P
}

# The lid slammed, the siren on, hazard stripes; beside it the stamp.
pic_refused() {
  cat <<'P'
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
P
}

# A row of kennels on the stage, one agent in each: the fleet.
pic_fleet() {
  cat <<'P'
BBBBBgBBBBBBBBBBgBBBBBBBBBBBgBBBBBB
BKKKKKKKKKBBBKKKKKKKKKBBBKKKKKKKKKB
BKLGGGGGGKBBBKLGGGGGGKBBBKLGGGGGGKB
BKKKKKKKKKBBBKKKKKKKKKBBBKKKKKKKKKB
BKGGRRRGGKBBBKGGPPPGGKBBBKGGOOOGGKB
BKGRWRWDGKBBBKGPWPWPGKBBBKGOWOWOGKB
BKGRKRKDGKBBBKGPKPKPGKBBBKGOKOKOGKB
BKGRRRRDGKBBBKGPPPPPGKBBBKGOOOOOGKB
BKGGYGYGGKBBBKGGYGYGGKBBBKGGYGYGGKB
BKKKKKKKKKBBBKKKKKKKKKBBBKKKKKKKKKB
BkkkkkkkkkkBkkkkkkkkkkkBkkkkkkkkkkk
KKCCKKCCKKCCKKCCKKCCKKCCKKCCKKCCKKC
CCKKCCKKCCKKCCKKCCKKCCKKCCKKCCKKCCK
@ 38 0
YY...........................YY..
YY...........................YY..
YY....YY...YYYYY...YY.YYYY...YY..
YY...YY...YY...YY..YYYY..YY..YY..
YY..YY...YY.....YY.YY.....YY.YY..
YYYYY....YYYYYYYYY.YY.....YY.YY..
YY..YY...YY........YY.....YY.YY..
YY...YY...YY....YY.YY.....YY.YY..
YY....YY...YYYYYY..YY.....YY..YYY
P
}

# opening WHAT: the first picture, with the tagline beside it.
opening() {
  [ "$quiet" = 1 ] && return 0
  [ "$plain" = 1 ] && return 0
  if [ "$what" = kenl-fleet ]; then pic=pic_fleet tag="one rulebook for every kennel." at=38
  else pic=pic_opening tag="keep your agent off the furniture." at=39
  fi
  sub="$what installer $mid $plat"
  if [ "$art" = 1 ] && [ "$cols" -ge $((at + 2 + ${#tag})) ]; then
    out ""
    draw "$pic" "$at" "$(printf '\n\n\n\n\n%s\n%s' "$IT$tag$R" "$DIM$sub$R")"
    out ""
  elif [ "$art" = 1 ] && [ "$cols" -ge 40 ]; then
    out ""
    draw "$pic" 0 "" 36
    out "  $IT$tag$R"
    out "  $DIM$sub$R"
    out ""
  else
    out "${SPK}kenl$R  $IT$tag$R"
    out "      $DIM$sub$R"
    out ""
  fi
}

# ---- the activity line --------------------------------------------------------------------

# The agent as the spinner: frame N of style KIND (walk: along a track while something
# downloads; look: in its box, eyes on the paperwork while something is checked).
sprite() {
  if [ "$art" = 0 ]; then
    if [ "$uni" = 1 ]; then
      case $(($2 % 10)) in
        0) printf '⠋ ' ;; 1) printf '⠙ ' ;; 2) printf '⠹ ' ;; 3) printf '⠸ ' ;; 4) printf '⠼ ' ;;
        5) printf '⠴ ' ;; 6) printf '⠦ ' ;; 7) printf '⠧ ' ;; 8) printf '⠇ ' ;; *) printf '⠏ ' ;;
      esac
    else
      case $(($2 % 4)) in 0) printf '| ' ;; 1) printf '/ ' ;; 2) printf -- '- ' ;; *) printf '\\ ' ;; esac
    fi
    return
  fi
  if [ "$uni" = 1 ]; then e1="••" eu="°°" es="──" d="·"; else e1="oo" eu="^^" es="--" d="."; fi
  body="$(fgc 255 255 255 231 97)$(bgc 216 38 28 160 31)"
  glass="$(bgc 181 220 246 153 106)"
  case "$1" in
    walk)
      p=$(($2 % 12)); [ "$p" -gt 6 ] && p=$((12 - p))
      # Pick up the dots on the way out and lay them back down on the return.
      [ "$p" != 6 ] || e1=$eu
      i=0; s="$DIM"
      while [ $i -lt 8 ]; do
        if [ $i -lt "$p" ]; then s="$s "; i=$((i + 1))
        elif [ $i -eq "$p" ]; then s="$s$R$body$e1$R$DIM"; i=$((i + 2))
        else s="$s$d"; i=$((i + 1))
        fi
      done
      printf '%s%s ' "$s" "$R" ;;
    *)
      case $(($2 % 24)) in 7|8|9|10) e=$eu ;; 18) e=$es ;; *) e=$e1 ;; esac
      printf '  %s %s%s%s%s %s   ' "$glass" "$R" "$body$e" "$R" "$glass" "$R" ;;
  esac
}

spin_clear() {
  if [ "$cursor" = 1 ]; then
    printf "\\r%$((cols - 1))s\\r" '' >&2
    [ "$color" = 1 ] && printf '%s[?25h' "$E" >&2
    cursor=0
  fi
}

# spin KIND LABEL PID DONE [FILE]: draws the activity line until DONE exists (or PID is gone),
# from the third tick on (nothing for what takes under 300 ms). FILE: show its size as it grows.
spin() {
  [ "$motion" = 1 ] || return 0
  n=0 t0=$(date +%s)
  while [ ! -s "$4" ] && kill -0 "$3" 2>/dev/null; do
    if [ "$live" = 1 ]; then
      tick=$((tick + 1))
      activity=$(printf '%.30s' "$2")
      s=$(($(date +%s) - t0))
      meter="${s}s"
      if [ -n "${5:-}" ] && [ -f "$5" ]; then
        kb=$(($(wc -c < "$5") / 1000))
        meter="$kb KB"
        if [ "$s" -gt 0 ]; then meter="$meter  $((kb / s)) KB/s"; fi
      fi
      scene_frame
    elif [ "$n" -ge 3 ]; then
      if [ "$cursor" = 0 ] && [ "$color" = 1 ]; then printf '%s[?25l' "$E" >&2; fi
      cursor=1
      extra=""
      if [ -n "${5:-}" ] && [ -f "$5" ]; then
        b=$(wc -c < "$5" | tr -d ' ')
        if [ "$b" -ge 1000000 ]; then extra="  $((b / 1000000)).$((b % 1000000 / 100000)) MB"
        elif [ "$b" -gt 0 ]; then extra="  $((b / 1000)) KB"
        fi
      fi
      s=$(($(date +%s) - t0)); el=""
      [ "$s" -ge 1 ] && el="  ${s}s"
      label="$2"
      room=$((cols - 8 - 9 - ${#extra} - ${#el} - 1))
      if [ "$room" -lt ${#label} ]; then label=$(printf '%s' "$label" | cut -c1-"$((room > 1 ? room : 1))"); fi
      printf '\r%skenl:%s %s%s%s%s%s' "$SPK" "$R" "$(sprite "$1" "$n")" "$label" "$DIM$extra" "$el" "$R" >&2
    fi
    n=$((n + 1))
    sleep 0.1
  done
  spin_clear
}

# run_bg KIND LABEL FILE CMD...: runs CMD in the background with the activity line; its exit status.
run_bg() {
  kind=$1 lbl=$2 wfile=$3; shift 3
  rm -f "$tmp/rc"
  ( trap - EXIT INT TERM; rc=0; "$@" || rc=$?; echo "$rc" > "$tmp/rc.tmp"; mv "$tmp/rc.tmp" "$tmp/rc" ) &
  bg_pid=$!
  spin "$kind" "$lbl" "$bg_pid" "$tmp/rc" "$wfile"
  wait "$bg_pid" 2>/dev/null || true
  bg_pid=""
  rc=$(cat "$tmp/rc" 2>/dev/null || echo 1)
  return "$rc"
}

# --------------------------------------------------------------------------------------------

# The host of a URL, for messages.
host_of() { printf '%s\n' "$1" | sed -e 's|^[a-z]*://||' -e 's|/.*$||'; }

# Whether a base URL is plain HTTP on this machine (allowed for tests and mirrors on loopback).
is_loopback_http() {
  case "$1" in
    http://127.0.0.1|http://127.0.0.1[:/]*|http://localhost|http://localhost[:/]*|http://\[::1\]|http://\[::1\][:/]*) return 0 ;;
  esac
  return 1
}

# fetch URL OUT: downloads with curl (no quarantine attribute on macOS). Returns 0, or prints
# the reason and returns 1.
fetch() {
  if is_loopback_http "$1"; then
    proto="=http"
  else
    proto="=https"
  fi
  run_bg walk "${fetch_label:-fetching the paperwork}" "${fetch_watch:-}" curl_to "$proto" "$1" "$2" || {
    fetch_why="$(tail -n 1 "$tmp/curl.err")"
    return 1
  }
  code=$(cat "$tmp/code")
  case "$code" in
    2??) return 0 ;;
    *) fetch_why="HTTP $code"; return 1 ;;
  esac
}
curl_to() {
  curl --proto "$1" --proto-redir "$1" --tlsv1.2 -sSL --retry 2 \
    --connect-timeout 15 -w '%{http_code}' -o "$3" "$2" >"$tmp/code" 2>"$tmp/curl.err"
}

get() {
  fetch "$1" "$2" || die "cannot download $(basename "$1")" "from      $(host_of "$1")" "reason    $fetch_why"
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1
  elif [ -n "${openssl3:-}" ]; then "$openssl3" dgst -sha256 -r "$1" | cut -d' ' -f1
  else die "needs sha256sum or shasum"
  fi
}

sha512_hex() {
  if command -v sha512sum >/dev/null 2>&1; then sha512sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 512 "$1" | cut -d' ' -f1
  else openssl dgst -sha512 -r "$1" | cut -d' ' -f1
  fi
}

# A file's bytes as lowercase hex.
hex_of() { od -An -tx1 -v "$1" | tr -d ' \n'; }

# Hex to bytes on stdout.
unhex() {
  printf '%s' "$1" | sed 's/../& /g' | awk '{
    for (i = 1; i <= NF; i++) {
      h = tolower($i); v = 0
      for (j = 1; j <= 2; j++) v = v * 16 + index("0123456789abcdef", substr(h, j, 1)) - 1
      printf "\\%03o", v
    }
  }' > "$tmp/unhex.fmt"
  # shellcheck disable=SC2059
  printf "$(cat "$tmp/unhex.fmt")"
}

# Little-endian hex to big-endian uppercase hex (for bc).
le_to_be() { printf '%s' "$1" | sed 's/../& /g' | awk '{ for (i = NF; i > 0; i--) printf "%s", toupper($i) }'; }

# The raw 32-byte Ed25519 key, in hex, from a PEM public key (SubjectPublicKeyInfo).
pem_key_hex() {
  der=$(awk '
    BEGIN { a = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
            for (i = 0; i < 64; i++) v[substr(a, i + 1, 1)] = i
            p2[0] = 1; for (i = 1; i < 16; i++) p2[i] = p2[i - 1] * 2 }
    /^-----/ { next }
    { gsub(/[ \t\r]/, ""); s = s $0 }
    END { n = 0; bits = 0
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1); if (c == "=") break
        if (!(c in v)) { print "bad"; exit }
        bits = bits * 64 + v[c]; n += 6
        if (n >= 8) { n -= 8; b = int(bits / p2[n]); bits -= b * p2[n]; printf "%02x", b }
      }
      print "" }' "$1")
  case "$der" in
    302a300506032b6570032100????????????????????????????????????????????????????????????????)
      printf '%s\n' "${der#302a300506032b6570032100}" ;;
    *) printf '\n' ;;
  esac
}

# Ed25519 verification (RFC 8032, section 5.1.7) in bc, for systems without OpenSSL 3 (macOS
# ships LibreSSL). verify_bc PUB.pem MSG SIG: 0 when the signature is valid.
verify_bc() {
  key=$(pem_key_hex "$1")
  [ ${#key} -eq 64 ] || return 1
  sig=$(hex_of "$3")
  [ ${#sig} -eq 128 ] || return 1
  r_hex=$(printf '%s' "$sig" | cut -c1-64)
  s_hex=$(printf '%s' "$sig" | cut -c65-128)
  { unhex "$r_hex"; unhex "$key"; cat "$2"; } > "$tmp/ed.msg"
  k_hex=$(sha512_hex "$tmp/ed.msg")
  [ ${#k_hex} -eq 128 ] || return 1
  ok=$(bc <<EOF
scale = 0
p = 2^255 - 19
define m(x) { auto r; r = x % p; if (r < 0) r += p; return (r); }
define pw(b, x, n) { auto r; r = 1; b = b % n; if (b < 0) b += n
  while (x > 0) { if (x % 2 == 1) r = (r * b) % n; b = (b * b) % n; x = x / 2; }
  return (r); }
define iv(x) { return (pw(x, p - 2, p)); }
d = m(-121665 * iv(121666))
l = 2^252 + 27742317777372353535851937790883648493
sq = pw(2, (p - 1) / 4, p)
define rx(y, s) { auto x2, x
  if (y >= p) return (-1)
  x2 = m((y * y - 1) * iv(d * y * y + 1))
  if (x2 == 0) { if (s == 1) return (-1); return (0); }
  x = pw(x2, (p + 3) / 8, p)
  if (m(x * x - x2) != 0) x = m(x * sq)
  if (m(x * x - x2) != 0) return (-1)
  if (x % 2 != s) x = p - x
  return (x); }
define padd() { auto a, b, c, e, f, g, h
  a = m((g1 - g0) * (h1 - h0)); b = m((g1 + g0) * (h1 + h0))
  c = m(2 * g3 * h3 * d); e = m(2 * g2 * h2)
  f = b - a; g = e - c; h = e + c; e = b + a
  f0 = m(f * g); f1 = m(h * e); f2 = m(g * h); f3 = m(f * e)
  return (0); }
define pmul(s) { auto z
  q0 = 0; q1 = 1; q2 = 1; q3 = 0
  w0 = k0; w1 = k1; w2 = k2; w3 = k3
  while (s > 0) {
    if (s % 2 == 1) { g0 = q0; g1 = q1; g2 = q2; g3 = q3; h0 = w0; h1 = w1; h2 = w2; h3 = w3; z = padd(); q0 = f0; q1 = f1; q2 = f2; q3 = f3; }
    g0 = w0; g1 = w1; g2 = w2; g3 = w3; h0 = w0; h1 = w1; h2 = w2; h3 = w3; z = padd(); w0 = f0; w1 = f1; w2 = f2; w3 = f3
    s = s / 2
  }
  return (0); }
ibase = 16
na = $(le_to_be "$key")
nr = $(le_to_be "$r_hex")
ns = $(le_to_be "$s_hex")
nk = $(le_to_be "$k_hex")
ibase = A
t = 2^255
ok = 1
ay = na % t; ax = rx(ay, na / t)
ry = nr % t; rr = rx(ry, nr / t)
if (ax < 0) ok = 0
if (rr < 0) ok = 0
if (ns >= l) ok = 0
if (ok == 1) {
  by = m(4 * iv(5)); bx = rx(by, 0)
  k0 = bx; k1 = by; k2 = 1; k3 = m(bx * by); z = pmul(ns)
  s0 = q0; s1 = q1; s2 = q2
  k0 = ax; k1 = ay; k2 = 1; k3 = m(ax * ay); z = pmul(nk % l)
  g0 = rr; g1 = ry; g2 = 1; g3 = m(rr * ry); h0 = q0; h1 = q1; h2 = q2; h3 = q3; z = padd()
  if (m(s0 * f2 - f0 * s2) != 0) ok = 0
  if (m(s1 * f2 - f1 * s2) != 0) ok = 0
}
ok
EOF
) || return 1
  [ "$ok" = 1 ]
}

find_openssl3() {
  for o in openssl /usr/bin/openssl /usr/local/bin/openssl; do
    if "$o" version 2>/dev/null | grep -q '^OpenSSL 3'; then printf '%s\n' "$o"; return 0; fi
  done
  return 0
}

verify_openssl() { "$openssl3" pkeyutl -verify -pubin -inkey "$1" -rawin -in "$2" -sigfile "$3" >/dev/null 2>&1; }

# verify PUB.pem MSG SIG: OpenSSL 3 when present, else bc. Sets `verifier`.
verify() {
  how="${KENL_INSTALL_TEST_VERIFIER:-}"   # TEST ONLY: force `bc` or `openssl`
  if [ "$how" != bc ] && [ -n "$openssl3" ]; then
    verifier="openssl"
    run_bg look "checking the wax seal" "" verify_openssl "$1" "$2" "$3"
    return
  fi
  if [ "$how" != openssl ] && command -v bc >/dev/null 2>&1; then
    verifier="bc"
    run_bg look "checking the wax seal" "" verify_bc "$1" "$2" "$3"
    return
  fi
  die "cannot check the release signature" "needs     OpenSSL 3 or bc"
}

# The sha256 SHA256SUMS lists for a file name ("" when it is not listed).
listed() {
  awk -v f="$1" '($2 == f || $2 == "*" f) && $1 ~ /^[0-9a-fA-F]+$/ && length($1) == 64 { print tolower($1); exit }' "$tmp/SHA256SUMS"
}

# Bytes as people read them (powers of 1000).
size_of() {
  b=$(wc -c < "$1" | tr -d ' ')
  if [ "$b" -ge 1000000 ]; then printf '%s.%s MB\n' "$((b / 1000000))" "$((b % 1000000 / 100000))"
  else printf '%s KB\n' "$(((b + 999) / 1000))"
  fi
}

# download_checked NAME OUT [LABEL]: downloads v<version>/NAME and checks it against SHA256SUMS.
download_checked() {
  want=$(listed "$1")
  [ -n "$want" ] || die "$1 isn't in release $version"
  fetch_label="fetching ${3:-$1}" fetch_watch="$2"
  get "$rel/$1" "$2"
  fetch_label="" fetch_watch=""
  if [ "$live" = 1 ]; then scene_check; fi
  got=$(sha256_of "$2")
  [ "$got" = "$want" ] || refuse "$1 doesn't match SHA256SUMS" "expected  $(short "$want")" "got       $(short "$got")"
  step "downloaded ${3:-$1}" "SNIFF TEST OK" good sha256 "ok $(printf '%s' "$got" | cut -c1-12)" size "$(size_of "$2")"
}

# install_file SRC NAME: puts SRC at $dir/NAME (atomic rename); skips an identical file.
install_file() {
  mkdir -p "$dir" || die "cannot create $dir"
  if [ -f "$dir/$2" ] && [ "$(sha256_of "$dir/$2")" = "$(sha256_of "$1")" ]; then
    step "$2 $version is already installed" "ALREADY HOME" info in "$(tilde "$dir")"
    return
  fi
  cp "$1" "$dir/.$2.new.$$" || die "cannot write to $dir"
  chmod 755 "$dir/.$2.new.$$"
  mv -f "$dir/.$2.new.$$" "$dir/$2" || { rm -f "$dir/.$2.new.$$"; die "cannot replace $dir/$2"; }
  step "installed $2 $version" "MOVED IN" good in "$(tilde "$dir")"
}

# One eight-row canvas. Only the renderer owns these lines. No alternate
# screen or hidden cursor. A failed operation never waits for a transition.
scene_pixels() {
  printf '@ 0 15\n..............................\n'
  printf '@ 0 14\nkkkSSSSSSSSSSSSSSSSSSSSSSSkkk\n'
  case "$pose" in
    wake)
      if [ "$tick" -lt 2 ]; then printf '@ 6 9\nW..W\n'; return; fi
      ax=$((2 + bounce)) ;;
    fetch|check)
      box=$((19 - bounce))
      [ "$pose" = fetch ] || box=13
      printf '@ %s 7\nYYYYYYY\nOCCYCCO\nOCCYCCO\nOCCCCCO\nOCCCCCO\nOOOOOOO\n' "$box"
      ax=4
      if [ "$pose" = check ]; then
        printf '@ 15 %s\n.GGG.\nG...G\nG...G\n.GGG.\n....G\n' "$((1 + bounce / 2))"
      fi ;;
    build|roof|home)
      printf '@ 12 7\nGLLLG.....GLLLG\nGLLLG.....GLLLG\nGLLLG.....GLLLG\nGLLLG.....GLLLG\nGLLLG.....GLLLG\nGLLLG.....GLLLG\nBBBBBBBBBBBBBBB\n'
      if [ "$pose" != build ] || [ "$tick" -ge 2 ]; then
        printf '@ 10 3\n.......YYYYY.......\n.....YYYYYYYYY.....\n...YYYYYYYYYYYYY...\n.OOOOOOOOOOOOOOOOO.\n'
      fi
      ax=$((1 + bounce))
      if [ "$pose" = home ]; then
        ax=$((2 + tick * 4)); [ "$ax" -lt 16 ] || ax=16
        if [ "$tick" -ge 4 ]; then printf '@ 22 0\nSggggg\nSggg\nS\n'; fi
      fi ;;
    pack|bye)
      ax=4
      if [ "$pose" = bye ]; then ax=$((4 + tick * 4)); fi
      printf '@ %s 9\nYYCYY\nOYCYO\nOYYYO\nOOOOO\n' "$((ax - 3))"
      printf '@ %s %s\n..R\n.R.\nR..\n' "$((ax + 7))" "$((5 + tick % 2))" ;;
  esac
  eyes=RWWRWWR
  case $((tick % 19)) in 9) eyes=RDDRDDR;; 10|11|12) eyes=RRWWRWW ;; esac
  ay=$((7 - tick % 2))
  if [ "$pose" = home ]; then
    case "$tick" in 1|3) ay=5 ;; 2) ay=3 ;; *) ay=7 ;; esac
  fi
  printf '@ %s %s\n.RRRRR.\nRRRRRRR\n%s\nRRRRRRR\nDDDDDDD\n.D...D.\n' "$ax" "$ay" "$eyes"
  if [ "$pose" = home ] && [ "$tick" -ge 5 ]; then
    printf '@ 16 7\nGGGGGGG\nG.....G\nG.....G\nG.....G\nG.....G\nGGGGGGG\n'
  fi
}

scene_frame() {
  bounce=$((tick % 12))
  if [ "$bounce" -gt 6 ]; then bounce=$((12 - bounce)); fi
  if [ "$painted" = 1 ]; then printf '\r%s[8A' "$E" >&2; fi
  if [ "$preview" = 1 ] && [ "$pose" = fetch ]; then meter="$((tick * 2)) / 50 MB"; fi
  draw scene_pixels 33 "$(printf '%s\n%s\n\n%s\n%s\n%s\n%s\n%s' \
    "$SPK$brand$R  $DIM$platform$R" "$CMDC$track$R" "$B$caption$R" \
    "${activity:-$DIM$aside$R}" "$DIM$meter$R" "$OKC$seal$R" "$CMDC$up_next$R")" 31
  painted=1
}

# Ticks spent doing real work count toward the minimum. Slow work loops
# without accumulating any debt. The last pose stays on screen.
scene_hold() {
  while [ "$((tick + 1))" -lt "$1" ]; do
    sleep 0.10
    tick=$((tick + 1))
    scene_frame
  done
}
scene() {
  [ "$live" = 1 ] || return 0
  if [ "$painted" = 1 ]; then scene_hold 7; fi
  pose=$1 tick=0 caption=$2 aside=$3 activity="" meter="" track="${4:-$track}"
  up_next=${5:+Next  $5}
  scene_frame
}
scene_check() {
  scene check "Checking the CLI checksum" "Trust, but verify." "$(scene_track 2 Verify)" "Install the CLI"
}
scene_start() {
  live=0 painted=0 tick=0 seal="" track="" brand=kenl platform="$1"
  [ "$art" = 1 ] && [ "$motion" = 1 ] && [ "$cols" -ge 70 ] &&
    [ "$fleet" = 0 ] && [ "$details" = 0 ] || return 0
  height=$(stty size 0<&2 2>/dev/null | awk '{print $1}')
  [ "${height:-0}" -ge 10 ] || return 0
  live=1
}
scene_end() {
  if [ "$live" = 1 ]; then scene_hold "$1"; fi
  live=0 painted=0
}

tour() {
  [ "$guide" = 1 ] && [ "$quiet" = 0 ] && [ -t 0 ] && [ -t 2 ] || return 0
  out "  ${SPK}What's next?$R  [1] Check this host   [2] Explore commands   [Enter] Finish"
  IFS= read -r answer || return 0
  case "$answer" in
    1) "$dir/kenl" doctor || say "Run kenl doctor again after making repairs." ;;
    2) "$dir/kenl" --help ;;
  esac
}

# A segment represents a stage, never a guess at download percentage.
scene_track() {
  total=$((3 + runtime))
  part=1 segments=""
  while [ "$part" -le "$total" ]; do
    if [ "$part" -lt "$1" ]; then cell="##"
    elif [ "$part" = "$1" ]; then cell=">>"
    else cell="--"
    fi
    segments="${segments:+$segments }$cell"
    part=$((part + 1))
  done
  printf '%s/%s  [%s]  %s' "$(($1 > total ? total : $1))" "$total" "$segments" "$2"
}

phase() {
  [ "$plain" = 0 ] && [ "$quiet" = 0 ] || return 0
  if [ "$live" = 1 ]; then
    after_install="Set up the runtime"
    if [ "$runtime" = 0 ]; then after_install="Finish CLI setup"; fi
    case "$1" in
      1) scene wake "Finding a signed release" "Who's there?" "$(scene_track 1 Release)" "Download the CLI" ;;
      2) scene fetch "Downloading the CLI" "Handle with paws." "$(scene_track 2 Download)" "Verify the CLI" ;;
      3) scene build "Installing kenl" "A little room to run." "$(scene_track 3 Install)" "$after_install" ;;
      4) scene roof "Setting up the runtime" "Putting the roof on." "$(scene_track 4 Runtime)" "Finish setup" ;;
    esac
    return 0
  fi
  current_phase=$1
  set -- Release Download Install
  if [ "$runtime" = 1 ] && [ "$fleet" = 0 ]; then set -- "$@" Runtime; fi
  trail="" index=1
  for title do
    if [ "$index" -lt "$current_phase" ]; then tile="${OKC}++$R"
    elif [ "$index" = "$current_phase" ]; then
      tile="${SPK}>>$R"
      if [ "$art" = 1 ]; then tile="$(fgc 255 255 255 231 97)$(bgc 216 38 28 160 31)oo$R"; fi
      active=$title
    else tile="${DIM}..$R"
    fi
    trail="$trail$tile "
    index=$((index + 1))
  done
  if [ "$cols" -lt 36 ]; then trail=""; fi
  out "  $trail$SPK$current_phase/$#$R  $B$active$R"
}

usage() {
  cat >&2 <<'USAGE'
usage: install.sh [--version V] [--channel C] [--base URL] [--dir DIR] [--no-runtime] [--fleet [--systemd]]
  --version V   release version (KENL_VERSION; default: latest)
  --channel C   stable, rc or dev (KENL_CHANNEL; default stable)
  --base URL    download base (KENL_DOWNLOAD_BASE)
  --dir DIR     install directory (KENL_INSTALL_DIR; default ~/.local/bin)
  --no-runtime  skip `kenl setup` (KENL_NO_RUNTIME=1)
  --uninstall   preview CLI removal from the install directory
  --apply       perform the previewed removal (only with --uninstall)
  --details     show individual checks instead of the live scene
  --tour        offer a first-run menu on an interactive terminal
  --preview     play the installer and goodbye offline without changing anything
  --fleet       install kenl-fleet, the fleet server (Linux)
  --systemd     with --fleet: the example systemd unit too
  --quiet       errors and what needs you only (KENL_QUIET=1)
  --no-motion   no animation (KENL_ANIMATE=0)
USAGE
}

cleanup() {
  if [ -n "${bg_pid:-}" ]; then kill "$bg_pid" 2>/dev/null || true; fi
  spin_clear
  if [ -n "${tmp:-}" ]; then rm -rf "$tmp"; fi
}

main() {
  version="${KENL_VERSION:-}"
  channel="${KENL_CHANNEL:-}"
  base="${KENL_DOWNLOAD_BASE:-${KENL_RELEASES_URL:-$DEFAULT_BASE}}"
  dir="${KENL_INSTALL_DIR:-}"
  runtime=1
  [ "${KENL_NO_RUNTIME:-}" = 1 ] && runtime=0
  fleet=0
  systemd=0
  quiet=0
  case "${KENL_QUIET:-}" in ''|0|false) ;; *) quiet=1 ;; esac
  no_motion=0
  uninstall=0 apply=0 live=0 guide=0 details=0 preview=0
  tmp="" cursor=0 plain=1 color=0 SPK="" R="" B="" ERRC="" bg_pid=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --version) [ $# -ge 2 ] || die "--version needs a value"; version=$2; shift 2 ;;
      --version=*) version=${1#*=}; shift ;;
      --channel) [ $# -ge 2 ] || die "--channel needs a value"; channel=$2; shift 2 ;;
      --channel=*) channel=${1#*=}; shift ;;
      --base) [ $# -ge 2 ] || die "--base needs a value"; base=$2; shift 2 ;;
      --base=*) base=${1#*=}; shift ;;
      --dir) [ $# -ge 2 ] || die "--dir needs a value"; dir=$2; shift 2 ;;
      --dir=*) dir=${1#*=}; shift ;;
      --no-runtime) runtime=0; shift ;;
      --uninstall) uninstall=1; shift ;;
      --apply) apply=1; shift ;;
      --details) details=1; shift ;;
      --tour) guide=1; shift ;;
      --preview) preview=1; shift ;;
      --fleet) fleet=1; shift ;;
      --systemd) systemd=1; shift ;;
      -q|--quiet) quiet=1; shift ;;
      --no-motion) no_motion=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "unknown option $1" "-> sh install.sh --help" ;;
    esac
  done
  ui_init
  if [ "$preview" = 1 ]; then
    scene_start "PREVIEW"
    if [ "$live" = 0 ]; then
      say "Preview needs animation, color and a terminal at least 70 x 10. No changes made."
      return 0
    fi
    runtime=1
    phase 1
    scene_hold 12
    step "signed release" SEALED
    phase 2
    scene_hold 26
    scene_check
    scene_hold 8
    step "verified" "SNIFF TEST OK"
    phase 3
    scene_hold 9
    step "installed" "MOVED IN"
    phase 4
    scene_hold 10
    seal="KENNEL BUILT"
    scene home "Welcome home." "" "$(scene_track 5 Done)" "kenl doctor"
    scene_hold 15
    seal=""
    scene pack "Packing the CLI" "Keeping your data." "UNINSTALL"
    scene bye "CLI removed" "See you around." "UNINSTALL"
    scene_end 9
    say "Preview complete. No changes made."
    return 0
  fi
  [ "$systemd" = 0 ] || [ "$fleet" = 1 ] || die "--systemd goes with --fleet"
  if [ -z "$dir" ]; then
    # The fleet server as root goes where the unit expects it (ProtectHome hides /root).
    if [ "$fleet" = 1 ] && [ "$(id -u)" = 0 ]; then dir=/usr/local/bin; else dir="$HOME/.local/bin"; fi
  fi
  if [ "$uninstall" = 1 ]; then
    [ "$fleet" = 0 ] || die "fleet has a separate service; see docs/install.md#uninstall"
    target="$dir/kenl"
    case "$target" in /*) ;; *) target="$PWD/$target" ;; esac
    if [ -L "$target" ]; then die "refusing a symbolic link: $target"; fi
    if [ ! -e "$target" ]; then say "already absent: $target"; return 0; fi
    [ -f "$target" ] || die "expected a file: $target"
    if [ "$apply" = 0 ]; then
      out "  Preview  remove $target"
      out "  Review kenl session ls first. Repeat with --uninstall --apply to remove the CLI."
    else
      scene_start "uninstall"
      scene pack "Packing the CLI" "Keeping your data."
      rm "$target" || die "cannot remove $target"
      scene bye "CLI removed" "See you around."
      scene_end 9
      step "removed kenl" "MOVED OUT" good from "$(tilde "$dir")"
    fi
    say "Keeping the runtime, sessions, configuration and credentials."
    return 0
  fi
  [ "$apply" = 0 ] || die "--apply requires --uninstall"
  base="${base%/}"
  version="${version#v}"

  case "$base" in
    https://*) ;;
    *) is_loopback_http "$base" || die "the download base must be https://" "base      $base" ;;
  esac
  case "$version" in
    *[!0-9A-Za-z.+-]*) die "bad version: $version" ;;
  esac
  # The channel's pointer file names its newest version (docs/release.md, "Channels"). kenl
  # setup records the channel for `kenl update`, unless a --version was pinned without one.
  setup_channel=${channel:-stable}
  [ -z "$version" ] || [ -n "$channel" ] || setup_channel=""
  case "${channel:-stable}" in
    stable) pointer=latest.txt ;;
    rc) pointer=rc.txt ;;
    dev) pointer=dev.txt ;;
    *) die "unknown channel: $channel" "$arrow stable, rc or dev" ;;
  esac
  command -v curl >/dev/null 2>&1 || die "needs curl"

  # This machine.
  os=$(uname -s)
  arch=$(uname -m)
  case "$arch" in
    x86_64|amd64) arch=x86_64 ;;
    aarch64|arm64) arch=aarch64 ;;
  esac
  case "$os" in
    Linux) plat="linux-$arch" ;;
    Darwin)
      # A shell under Rosetta reports x86_64 on Apple silicon.
      if [ "$arch" = x86_64 ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" = 1 ]; then
        arch=aarch64
      fi
      [ "$arch" = aarch64 ] || die "kenl on macOS needs Apple silicon"
      plat="macos-$arch" ;;
    *) die "no kenl build for $os" "$arrow on Windows: irm https://kenl.io/install.ps1 | iex" ;;
  esac
  if [ "$fleet" = 1 ]; then
    [ "$os" = Linux ] || die "kenl-fleet is released for Linux" "$arrow build it from source: docs/fleet.md"
    what=kenl-fleet hw=30
    file_of() { printf 'kenl-fleet-%s-linux-%s\n' "$1" "$arch"; }
  else
    what=kenl
    file_of() { printf 'kenl-%s-%s\n' "$1" "$plat"; }
  fi

  tmp=$(mktemp -d 2>/dev/null || mktemp -d -t kenl-install)
  trap 'cleanup' EXIT
  trap 'cleanup; exit 130' INT TERM

  scene_start "$plat"
  if [ "$live" = 0 ]; then opening; fi
  phase 1

  # The release key. TEST ONLY: KENL_INSTALL_TEST_PUBLIC_KEY (a PEM file) replaces it, and only
  # for a base on this machine (http://127.0.0.1 or localhost), never for a real download.
  if [ -n "${KENL_INSTALL_TEST_PUBLIC_KEY:-}" ]; then
    is_loopback_http "$base" || die "KENL_INSTALL_TEST_PUBLIC_KEY is for tests on 127.0.0.1"
    cp "$KENL_INSTALL_TEST_PUBLIC_KEY" "$tmp/pub.pem" || die "cannot read KENL_INSTALL_TEST_PUBLIC_KEY"
    warn "TEST KEY: trusting $KENL_INSTALL_TEST_PUBLIC_KEY instead of the release key"
  elif [ -n "$RELEASE_PUBLIC_KEY_PEM" ]; then
    printf '%s\n' "$RELEASE_PUBLIC_KEY_PEM" > "$tmp/pub.pem"
  else
    die "this installer has no release key yet" "$arrow build from source: docs/first-session.md"
  fi
  [ -n "$(pem_key_hex "$tmp/pub.pem")" ] || die "the release key isn't an Ed25519 public key"
  openssl3=$(find_openssl3)

  if [ -z "$version" ]; then
    if ! fetch "$base/$pointer" "$tmp/latest"; then
      # No stable release yet: the default channel takes the newest rc (and kenl setup records
      # rc, so kenl update follows it). An explicit stable channel does not.
      if [ "$fetch_why" = "HTTP 404" ] && [ -z "$channel" ]; then
        channel=rc pointer=rc.txt setup_channel=rc fallback=1
        get "$base/$pointer" "$tmp/latest"
      elif [ "$fetch_why" = "HTTP 404" ] && [ "$channel" = stable ]; then
        die "no stable release yet" "from      $(host_of "$base")" "$arrow --channel rc: the newest release candidate"
      else
        die "cannot download $pointer" "from      $(host_of "$base")" "reason    $fetch_why"
      fi
    fi
    version=$(head -n 1 "$tmp/latest" | tr -d ' \r\t')
    case "$version" in
      ""|*[!0-9A-Za-z.+-]*) die "$pointer holds no version" "from      $(host_of "$base")" ;;
    esac
    case "$channel" in
      stable) step "channel stable" "BY THE BOOK" info version "$version" pointer "$pointer" ;;
      rc) if [ "${fallback:-0}" = 1 ]; then
            step "channel rc" "STILL WARM" info version "$version" stable "no release yet"
          else
            step "channel rc" "STILL WARM" info version "$version" pointer "$pointer"
          fi ;;
      dev) step "channel dev" "WET PAINT" info version "$version" pointer "$pointer" ;;
    esac
  fi
  rel="$base/v$version"

  # 1. SHA256SUMS, signed by the release key.
  fetch "$rel/SHA256SUMS" "$tmp/SHA256SUMS" || {
    case "$fetch_why" in
      "HTTP 404") die "no release $version" "from      $(host_of "$base")" ;;
      *) die "cannot download SHA256SUMS" "from      $(host_of "$base")" "reason    $fetch_why" ;;
    esac
  }
  get "$rel/SHA256SUMS.sig" "$tmp/SHA256SUMS.sig"
  verify "$tmp/pub.pem" "$tmp/SHA256SUMS" "$tmp/SHA256SUMS.sig" \
    || refuse "SHA256SUMS isn't signed by the release key" "release   $version" "from      $(host_of "$base")"
  step "release $version" "SEALED" good from "$(host_of "$base")" signature "ok ($verifier)"

  # 2. The binary, its checksum and its version.
  missing_runtime=0
  if [ "$fleet" = 0 ] && [ "$runtime" = 1 ] && [ -z "$(listed "kenl-runtime-$version-$plat.tar")" ]; then
    missing_runtime=1 runtime=0
  fi
  phase 2
  bin=$(file_of "$version")
  [ -n "$(listed "$bin")" ] || die "release $version has no $what for $plat" "$arrow build from source: docs/first-session.md"
  download_checked "$bin" "$tmp/$what" "$what $version"
  chmod 755 "$tmp/$what"
  if [ "$fleet" = 1 ]; then
    said=$("$tmp/$what" version 2>/dev/null | head -n 1 || true)
  else
    said=$("$tmp/$what" --version 2>/dev/null | head -n 1 || true)
  fi
  # `kenl --version`: "kenl 0.1.0 (integration protocol 1)"
  [ "$(printf '%s\n' "$said" | awk '{ print $1 " " $2 }')" = "$what $version" ] || refuse "$bin isn't $what $version" "reports   ${said:-nothing}"
  step "asked its name" "NAME CHECKS OUT" good says "$what $version"

  # 3. Install.
  phase 3
  install_file "$tmp/$what" "$what"
  if [ "$live" = 1 ]; then scene_hold 7; fi
  case ":$PATH:" in
    *":$dir:"*) ;;
    *) painted=0
       fact PATH "not set"
       out "        $CMDC$arrow export PATH=\"$dir:\$PATH\"$R" ;;
  esac

  if [ "$fleet" = 1 ]; then
    fleet_unit
    if [ "$plain" = 0 ] && [ "$quiet" = 0 ]; then
      out ""
      out "  $(stamp good 'ON DUTY')  kenl-fleet $version $DIM$mid $(tilde "$dir/kenl-fleet")$R"
    fi
    next "docs/fleet.md"
    return 0
  fi

  # 4. The runtime: kenl setup downloads, verifies and installs the bundle of this version.
  first="kenl doctor"
  built=0
  if [ "$missing_runtime" = 1 ]; then
    painted=0
    say "release $version has no microVM runtime for $plat"
  elif [ "$runtime" = 0 ]; then
    first="kenl setup"
  else
    phase 4
    step "kenl setup" "BUILDING THE KENNEL" info
    if [ "$live" = 1 ]; then scene_hold 7; painted=0; fi
    if [ "$quiet" = 1 ]; then export KENL_QUIET=1; fi
    if [ "$no_motion" = 1 ]; then export KENL_ANIMATE=0; fi
    if ! KENL_CHANNEL="$setup_channel" KENL_RELEASES_URL="$base" "$dir/kenl" setup --yes; then
      die "kenl is installed; the microVM runtime isn't" "$arrow kenl setup" "$arrow kenl doctor"
    fi
    built=1
  fi
  case "$0" in
    *install.sh) gone="sh '$(printf '%s' "$0" | sed "s/'/'\\\\''/g")' --uninstall" ;;
    *) gone="curl -fsSL https://kenl.io/install.sh | sh -s -- --uninstall" ;;
  esac
  if [ "$dir" != "$HOME/.local/bin" ]; then gone="$gone --dir '$(printf '%s' "$dir" | sed "s/'/'\\\\''/g")'"; fi
  if [ "$live" = 1 ]; then
    if [ "$built" = 1 ]; then seal="KENNEL BUILT"; else seal="CLI INSTALLED"; fi
    scene home "Welcome home." "" "$(scene_track 5 Done)" "$first"
    scene_end 7
    fact home "$(tilde "$dir/kenl")"
    fact uninstall "$gone"
    tour
    return 0
  fi
  if [ "$art" = 1 ] && [ "$cols" -ge 74 ] && [ "$quiet" = 0 ]; then
    out ""
    draw pic_home 29 "$(printf '\n%s\n%s\n\n%s\n\n%s\n%s\n' "$(stamp good 'KENNEL BUILT')" \
      "${DIM}kenl $version $mid $plat$R" "${DIM}home$R  $(tilde "$dir/kenl")" \
      "$CMDC$arrow $first$R" "$CMDC$arrow kenl claude$R")"
    out "  ${DIM}uninstall$R  $gone"
    tour
    return 0
  fi
  if [ "$plain" = 0 ] && [ "$quiet" = 0 ]; then
    out ""
    out "  $(stamp good 'KENNEL BUILT')  kenl $version"
  fi
  next "$first"
  [ "$first" = "kenl doctor" ] || next "kenl doctor"
  fact uninstall "$gone"
  tour
}

# --systemd: the example unit of the release, its ExecStart pointed at this kenl-fleet.
fleet_unit() {
  [ "$systemd" = 1 ] || return 0
  download_checked kenl-fleet.service "$tmp/unit"
  case "$dir" in *'|'*|*'&'*|*"\\"*) die "--dir must not contain | & or a backslash" ;; esac
  sed "s|/usr/local/bin/kenl-fleet|$dir/kenl-fleet|" "$tmp/unit" > "$tmp/unit.new"
  if [ "$(id -u)" = 0 ]; then
    unit=/etc/systemd/system/kenl-fleet.service
    { cp "$tmp/unit.new" "$unit" && chmod 644 "$unit"; } || die "cannot write $unit"
    step "installed kenl-fleet.service" "ON THE ROSTER" good in /etc/systemd/system
    next "the unit's header: user, data directory, key credential"
    next "systemctl daemon-reload && systemctl enable --now kenl-fleet"
  else
    udir="${XDG_CONFIG_HOME:-$HOME/.config}/kenl-fleet"
    { mkdir -p "$udir" && cp "$tmp/unit.new" "$udir/kenl-fleet.service"; } || die "cannot write $udir"
    step "wrote kenl-fleet.service" "ON THE ROSTER" good in "$(tilde "$udir")"
    next "the unit's header: user, data directory, key credential"
    next "sudo install -m 644 $(tilde "$udir")/kenl-fleet.service /etc/systemd/system/"
    next "sudo systemctl daemon-reload && sudo systemctl enable --now kenl-fleet"
  fi
}

main "$@"
