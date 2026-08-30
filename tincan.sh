#!/usr/bin/env bash
#
# tincan.sh — a netcat link that SPEAKS whatever the other side sends.
#
# Two cans and a string, except the string is TCP and the cans talk back.
#
# v2.1.0 changes vs v1:
#   • Ctrl-C works reliably — two-FIFO model; nc PID tracked directly
#   • /exit typed at the prompt quits gracefully
#   • -v / --voice male|female  selects TTS gender
#   • One random pet is chosen at startup and kept for the whole session
#   • -c / --cow NAME  and  -l / --list-pets  refined
#   • Detects remote disconnect and notifies the user
#   • -W / --width N  sets cowsay bubble wrap width (default: terminal width)
#
# Usage:
#   ./tincan.sh server [port]
#   ./tincan.sh client <host> [port]
#   ./tincan.sh --help
#
# Default port: 6711

set -euo pipefail

VERSION="2.1.0"
PORT_DEFAULT=6711

# ─────────────────────────────────────────────────────────────────────────────
# Colors — Metasploit-style markers
# ─────────────────────────────────────────────────────────────────────────────
USE_COLOR="auto"
setup_colors() {
  if [ "$USE_COLOR" = "0" ] || [ -n "${NO_COLOR:-}" ] || [ ! -t 1 ]; then
    C_G="" C_R="" C_B="" C_Y="" C_0=""
  else
    C_G=$'\033[1;32m' C_R=$'\033[1;31m' C_B=$'\033[1;34m' C_Y=$'\033[1;33m' C_0=$'\033[0m'
  fi
}
setup_colors

ok()   { printf '%s[+]%s %s\n' "$C_G" "$C_0" "$*"; }
err()  { printf '%s[-]%s %s\n' "$C_R" "$C_0" "$*" >&2; }
info() { printf '%s[*]%s %s\n' "$C_B" "$C_0" "$*"; }
warn() { printf '%s[!]%s %s\n' "$C_Y" "$C_0" "$*"; }

# ─────────────────────────────────────────────────────────────────────────────
# Text-to-speech
# ─────────────────────────────────────────────────────────────────────────────
pick_tts() {
  if   command -v espeak    >/dev/null 2>&1; then echo "espeak"
  elif command -v espeak-ng >/dev/null 2>&1; then echo "espeak-ng"
  elif command -v say       >/dev/null 2>&1; then echo "say"
  elif command -v spd-say   >/dev/null 2>&1; then echo "spd-say"
  else echo ""; fi
}
TTS=$(pick_tts)
TTS_OPTS=""          # resolved in build_tts_opts after arg-parse
VOICE_GENDER="male"  # overridden by --voice

build_tts_opts() {
  # ESPEAK_OPTS env var wins over --voice if both are set
  if [ -n "${ESPEAK_OPTS:-}" ]; then
    TTS_OPTS="$ESPEAK_OPTS"
    return
  fi
  case "$TTS" in
    espeak|espeak-ng)
      [ "$VOICE_GENDER" = "female" ] && TTS_OPTS="-v en+f3"      || TTS_OPTS="-v en" ;;
    say)
      [ "$VOICE_GENDER" = "female" ] && TTS_OPTS="-v Samantha"   || TTS_OPTS="-v Alex" ;;
    spd-say)
      [ "$VOICE_GENDER" = "female" ] && TTS_OPTS="-t female"     || TTS_OPTS="-t male" ;;
  esac
}

speak() {
  [ -z "${1:-}" ] && return 0
  [ -z "$TTS" ]   && return 0
  # shellcheck disable=SC2086 — intentional word-split of TTS_OPTS
  case "$TTS" in
    espeak|espeak-ng) "$TTS"    $TTS_OPTS -- "$1" >/dev/null 2>&1 || true ;;
    say)              say       $TTS_OPTS    "$1"  >/dev/null 2>&1 || true ;;
    spd-say)          spd-say   $TTS_OPTS -w "$1"  >/dev/null 2>&1 || true ;;
  esac
}

# ─────────────────────────────────────────────────────────────────────────────
# cowsay — detect binary, pick/list pets
# ─────────────────────────────────────────────────────────────────────────────
COWSAY=$(command -v cowsay 2>/dev/null || true)
[ -z "$COWSAY" ] && [ -x /usr/games/cowsay ] && COWSAY=/usr/games/cowsay

cow_list() {
  [ -z "$COWSAY" ] && return 0
  "$COWSAY" -l 2>/dev/null | sed '1d' | tr -s ' \t' '\n' | sed '/^$/d'
}

pick_random_cow() {
  local list; list=$(cow_list)
  [ -z "$list" ] && { printf 'default'; return 0; }
  printf '%s' "$list" | shuf -n1 2>/dev/null \
    || printf '%s' "$list" | awk 'BEGIN{srand()} {a[NR]=$0} END{print a[int(rand()*NR)+1]}'
}

list_pets() {
  if [ -z "$COWSAY" ]; then
    err "cowsay is not installed"
    printf '    install: %s\n' "$(install_hint cowsay)"
    return 1
  fi
  info "available pets (use -c <name> or COW=<name>):"
  cow_list | column 2>/dev/null || cow_list
}

SESSION_COW=""  # resolved after arg-parse: explicit > env > random

# ─────────────────────────────────────────────────────────────────────────────
# Cowsay bubble width — auto-detect terminal cols, override with --width
# ─────────────────────────────────────────────────────────────────────────────
detect_width() {
  local w
  # $COLUMNS is set by bash in interactive shells; tput cols works in any tty
  w="${COLUMNS:-}"
  [ -z "$w" ] && w=$(tput cols 2>/dev/null || true)
  [ -z "$w" ] && w=40   # safe fallback for headless / non-tty
  printf '%d' "$w"
}
COW_WIDTH=$(detect_width)

# ─────────────────────────────────────────────────────────────────────────────
# netcat — detect binary + flavor
# ─────────────────────────────────────────────────────────────────────────────
NC=${NC:-nc}
NC_BIN=$(command -v "$NC" 2>/dev/null || true)
nc_help=""
[ -n "$NC_BIN" ] && nc_help=$("$NC_BIN" -h 2>&1 || true)

nc_listen() {
  case "$nc_help" in
    *Ncat*)                  exec "$NC_BIN" -l "$PORT" ;;
    *OpenBSD*|*"-p source"*) exec "$NC_BIN" -l "$PORT" ;;
    *)                       exec "$NC_BIN" -l -p "$PORT" ;;
  esac
}
nc_connect() { exec "$NC_BIN" "$HOST" "$PORT"; }

# ─────────────────────────────────────────────────────────────────────────────
# Dependency check + install hints
# ─────────────────────────────────────────────────────────────────────────────
install_hint() {
  local dep="$1" mgr
  if   command -v apt-get >/dev/null 2>&1; then mgr=apt
  elif command -v dnf     >/dev/null 2>&1; then mgr=dnf
  elif command -v pacman  >/dev/null 2>&1; then mgr=pacman
  elif command -v zypper  >/dev/null 2>&1; then mgr=zypper
  elif command -v apk     >/dev/null 2>&1; then mgr=apk
  elif command -v brew    >/dev/null 2>&1; then mgr=brew
  else mgr=unknown; fi

  case "$dep:$mgr" in
    netcat:apt)    echo "sudo apt install netcat-openbsd" ;;
    netcat:dnf)    echo "sudo dnf install nmap-ncat" ;;
    netcat:pacman) echo "sudo pacman -S openbsd-netcat" ;;
    netcat:zypper) echo "sudo zypper install netcat-openbsd" ;;
    netcat:apk)    echo "sudo apk add netcat-openbsd" ;;
    netcat:brew)   echo "brew install netcat" ;;
    espeak:apt)    echo "sudo apt install espeak" ;;
    espeak:dnf)    echo "sudo dnf install espeak" ;;
    espeak:pacman) echo "sudo pacman -S espeak" ;;
    espeak:zypper) echo "sudo zypper install espeak" ;;
    espeak:apk)    echo "sudo apk add espeak" ;;
    espeak:brew)   echo "brew install espeak" ;;
    cowsay:apt)    echo "sudo apt install cowsay" ;;
    cowsay:dnf)    echo "sudo dnf install cowsay" ;;
    cowsay:pacman) echo "sudo pacman -S cowsay" ;;
    cowsay:zypper) echo "sudo zypper install cowsay" ;;
    cowsay:apk)    echo "sudo apk add cowsay" ;;
    cowsay:brew)   echo "brew install cowsay" ;;
    *)             echo "install '$dep' with your package manager" ;;
  esac
}

check_deps() {
  local fatal=0
  if [ -n "$NC_BIN" ]; then
    ok "netcat found ($NC_BIN)"
  else
    err "netcat not found — this is required"
    printf '    install: %s\n' "$(install_hint netcat)"
    fatal=1
  fi
  if [ -n "$TTS" ]; then
    ok "speech engine found ($TTS)"
  else
    warn "espeak not found — text will display but NOT be spoken"
    printf '    install: %s\n' "$(install_hint espeak)"
  fi
  if [ -n "$COWSAY" ]; then
    ok "cowsay found ($COWSAY)"
  else
    warn "cowsay not found — text shown plainly (no pets)"
    printf '    install: %s\n' "$(install_hint cowsay)"
  fi
  return $fatal
}

# ─────────────────────────────────────────────────────────────────────────────
# Help
# ─────────────────────────────────────────────────────────────────────────────
usage() {
  cat <<EOF
tincan.sh $VERSION — netcat voice chat (espeak + cowsay)

USAGE:
  tincan.sh server [port]
  tincan.sh client <host> [port]

OPTIONS:
  -h, --help               show this help and exit
      --version            show version and exit
  -l, --list-pets          list available cowsay characters and exit
  -c, --cow NAME           pin a pet for the whole session (default: random)
  -v, --voice male|female  select TTS voice gender (default: male)
  -W, --width COLS         cowsay bubble wrap width (default: terminal width)
  -p, --port PORT          port to use (default: $PORT_DEFAULT)
      --no-color           disable colored status output
      --check              run dependency check and exit

ENVIRONMENT:
  NC=ncat                       force a specific netcat binary
  COW=tux                       same as --cow
  ESPEAK_OPTS="-s 160 -v en"    raw TTS options — overrides --voice
  NO_COLOR=1                    disable colors

CHAT COMMANDS (type at the prompt and press Enter):
  /exit                    quit the session gracefully

EXAMPLES:
  tincan.sh server
  tincan.sh client 192.168.1.50
  tincan.sh --cow dragon --voice female server 7000
  tincan.sh --list-pets
  tincan.sh client 10.0.0.1 --voice female --port 9000
  tincan.sh --width 40 server              # uConsole / small screen

Status markers: [+] ok   [-] error   [*] info   [!] warning
Default port:   $PORT_DEFAULT
EOF
}

# ─────────────────────────────────────────────────────────────────────────────
# Argument parsing  (flags first, then positional: mode [host] [port])
# ─────────────────────────────────────────────────────────────────────────────
PORT_OPT=""
DO_CHECK=0
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage; exit 0 ;;
    --version)
      echo "tincan.sh $VERSION"; exit 0 ;;
    -l|--list-pets)
      list_pets; exit $? ;;
    -c|--cow)
      COW="${2:-}"; shift 2; continue ;;
    -v|--voice)
      case "${2:-}" in
        male|female) VOICE_GENDER="${2}"; shift 2 ;;
        *) err "--voice must be 'male' or 'female'"; echo; usage; exit 1 ;;
      esac
      continue ;;
    -W|--width)
      COW_WIDTH="${2:-}"; shift 2; continue ;;
    -p|--port)
      PORT_OPT="${2:-}"; shift 2; continue ;;
    --no-color)
      USE_COLOR="0"; setup_colors; shift; continue ;;
    --check)
      DO_CHECK=1; shift; continue ;;
    --)
      shift; while [ $# -gt 0 ]; do ARGS+=("$1"); shift; done; break ;;
    -*)
      err "unknown option: $1"; echo; usage; exit 1 ;;
    *)
      ARGS+=("$1"); shift; continue ;;
  esac
done
set -- ${ARGS[@]+"${ARGS[@]}"}

# --check short-circuit
if [ "$DO_CHECK" = "1" ]; then
  info "tincan.sh $VERSION dependency check"
  check_deps && ok "all required dependencies present" \
             || err "missing required dependency (see above)"
  exit $?
fi

# Finalize TTS options and session pet now that flags are resolved
build_tts_opts
if   [ -n "${COW:-}" ]; then SESSION_COW="$COW"
elif [ -n "$COWSAY"  ]; then SESSION_COW=$(pick_random_cow)
fi

# ─────────────────────────────────────────────────────────────────────────────
# Resolve mode
# ─────────────────────────────────────────────────────────────────────────────
MODE=${1:-}
case "$MODE" in
  server)
    PORT=${PORT_OPT:-${2:-$PORT_DEFAULT}}
    RUN=nc_listen
    banner="listening on port $PORT"
    ;;
  client)
    HOST=${2:-}
    PORT=${PORT_OPT:-${3:-$PORT_DEFAULT}}
    if [ -z "$HOST" ]; then err "client mode needs a host"; echo; usage; exit 1; fi
    RUN=nc_connect
    banner="connecting to $HOST:$PORT"
    ;;
  "")
    err "no mode given"; echo; usage; exit 1 ;;
  *)
    err "unknown mode: $MODE"; echo; usage; exit 1 ;;
esac

# ─────────────────────────────────────────────────────────────────────────────
# Dependency gate
# ─────────────────────────────────────────────────────────────────────────────
info "tincan.sh $VERSION starting up"
if ! check_deps; then
  err "cannot continue without netcat"
  exit 1
fi

# ─────────────────────────────────────────────────────────────────────────────
# Render + speak each incoming line  (session pet is fixed for the run)
# ─────────────────────────────────────────────────────────────────────────────
render_and_speak() {
  local line="$1"
  speak "$line" &
  if [ -n "$COWSAY" ] && [ -n "$SESSION_COW" ]; then
    printf '%s' "$line" | "$COWSAY" -W "$COW_WIDTH" -f "$SESSION_COW" 2>/dev/null \
      || printf '%s[*]%s %s\n' "$C_B" "$C_0" "$line"
  else
    printf '%s[*]%s %s\n' "$C_B" "$C_0" "$line"
  fi
  printf '> '
}

speak_loop() {
  while IFS= read -r line; do
    printf '\r'
    render_and_speak "$line"
  done
}

# ─────────────────────────────────────────────────────────────────────────────
# Two FIFOs:  SEND_FIFO (keyboard → nc) and RECV_FIFO (nc → speak_loop)
# Using two FIFOs lets us track nc's PID independently of speak_loop's PID,
# which is what makes Ctrl-C teardown reliable.
# ─────────────────────────────────────────────────────────────────────────────
SEND_FIFO=$(mktemp -u 2>/dev/null || printf '/tmp/tincan_send.%d' "$$")
RECV_FIFO=$(mktemp -u 2>/dev/null || printf '/tmp/tincan_recv.%d' "$$")
mkfifo "$SEND_FIFO" "$RECV_FIFO"

NC_PID=""
SPEAK_PID=""
WATCHER_PID=""
_CLEANING=0

cleanup() {
  [ "$_CLEANING" = "1" ] && return; _CLEANING=1
  printf '\n'
  info "closing connection…"
  [ -n "$NC_PID"      ] && kill -- "$NC_PID"      2>/dev/null || true
  [ -n "$SPEAK_PID"   ] && kill -- "$SPEAK_PID"   2>/dev/null || true
  [ -n "$WATCHER_PID" ] && kill -- "$WATCHER_PID" 2>/dev/null || true
  wait 2>/dev/null || true
  rm -f "$SEND_FIFO" "$RECV_FIFO"
}

trap cleanup           EXIT
trap 'cleanup; exit 0' INT TERM

# Open SEND_FIFO with O_RDWR so nc's read-open succeeds immediately (no
# blocking for a writer) and the FIFO stays open for the duration of the chat.
exec 3<>"$SEND_FIFO"

ok "$banner"
info "pet: ${SESSION_COW:-off}   voice: $VOICE_GENDER   tts: ${TTS:-off}   width: ${COW_WIDTH}"
info "type a line + Enter to send;  /exit or Ctrl-C to quit"
printf '> '

# nc reads from SEND_FIFO (keyboard input), writes to RECV_FIFO (remote text).
# exec inside nc_listen/nc_connect replaces the subshell, so $! IS nc's PID.
"$RUN" <"$SEND_FIFO" >"$RECV_FIFO" &
NC_PID=$!

# speak_loop reads remote text from RECV_FIFO and renders+speaks each line.
speak_loop <"$RECV_FIFO" &
SPEAK_PID=$!

# Watcher: when nc exits (remote disconnect), notify the user and terminate.
# Uses kill -0 polling because wait(1) only works on child processes, and the
# watcher subshell is a sibling of nc, not its parent.
( while kill -0 "$NC_PID" 2>/dev/null; do sleep 1; done
  printf '\n'
  warn "remote disconnected"
  kill -INT "$$" 2>/dev/null || true ) &
WATCHER_PID=$!

# ─────────────────────────────────────────────────────────────────────────────
# Main input loop — keyboard → SEND_FIFO → nc → remote
# ─────────────────────────────────────────────────────────────────────────────
while IFS= read -r line; do
  if [ "$line" = "/exit" ]; then
    info "exiting…"
    break
  fi
  printf '%s\n' "$line" >&3
done

# EOF on stdin (/exit or Ctrl-D) → fall through; EXIT trap handles teardown
