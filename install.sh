#!/usr/bin/env bash
# =============================================================
#  CyberGhost VPN for Ubuntu / Debian - one-line installer
#
#    curl -fsSL https://raw.githubusercontent.com/questbibek/cyberghost-vpn/main/install.sh | bash
#
#  1. checks the system (Linux, apt, x86_64)
#  2. installs git if it is missing
#  3. puts this repo in ~/cyberghost-vpn (or updates it)
#  4. starts the guided setup (cyberghost-setup.sh), which walks you
#     through login, protocol, country, extras and the commands
#
#  Options are passed on to the setup, e.g.:
#    curl -fsSL .../install.sh | bash -s -- --download   # newest CLI from cyberghostvpn.com
# =============================================================
set -euo pipefail

REPO_URL="${CYBERGHOST_VPN_REPO:-https://github.com/questbibek/cyberghost-vpn.git}"
DIR="${CYBERGHOST_VPN_HOME:-$HOME/cyberghost-vpn}"

c()    { [ -t 1 ] && printf '\033[%sm' "$1" || true; }
say()  { echo "$(c 36)==> $*$(c 0)"; }
ok()   { echo "$(c 32)  OK $*$(c 0)"; }
warn() { echo "$(c 33)  !  $*$(c 0)"; }
fail() { echo "$(c 31)  X  $*$(c 0)" >&2; exit 1; }

say "CyberGhost VPN installer"
[ "$(id -u)" -ne 0 ] || fail "run it as your normal user, without sudo (it asks for sudo when needed)"
[ "$(uname -s)" = Linux ] || fail "Linux only. On Windows/macOS use the CyberGhost app: https://www.cyberghostvpn.com/download"
command -v apt-get >/dev/null || fail "needs apt (Ubuntu, Debian, Mint, Pop!_OS, ...)"
[ "$(uname -m)" = x86_64 ] || fail "the CyberGhost Linux app is x86_64 only (this machine: $(uname -m))"
# the setup asks questions; with "curl | bash" stdin is the script, so talk to the terminal
{ : </dev/tty; } 2>/dev/null || fail "no terminal to ask questions on. Run it in a terminal window."

if ! command -v git >/dev/null; then
  say "Installing git"
  sudo apt-get update -qq && sudo apt-get install -y -qq git
fi

if [ -d "$DIR/.git" ]; then
  say "Updating $DIR"
  if [ -n "$(git -C "$DIR" status --porcelain --untracked-files=no)" ]; then
    warn "you have local changes in $DIR - keeping them, not updating"
  elif ! git -C "$DIR" pull --ff-only -q; then
    warn "could not update (offline or another branch) - using the copy you have"
  else
    ok "up to date"
  fi
elif [ -e "$DIR" ]; then
  fail "$DIR exists but is not this tool. Move it away, or pick another folder: CYBERGHOST_VPN_HOME=~/somewhere"
else
  say "Downloading the tool to $DIR"
  git clone -q "$REPO_URL" "$DIR"
  ok "downloaded"
fi

exec bash "$DIR/cyberghost-setup.sh" "$@" </dev/tty
