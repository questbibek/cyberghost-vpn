#!/usr/bin/env bash
# =============================================================
#  CyberGhost VPN - guided setup (Ubuntu / Debian / Mint / Pop!_OS)
#
#    bash cyberghost-setup.sh              walk through everything
#    bash cyberghost-setup.sh --update     reinstall the CyberGhost app too
#    bash cyberghost-setup.sh --download   get the newest app from cyberghostvpn.com
#                                          instead of the bundled, checksum-verified one
#
#  Steps (safe to re-run; it keeps what you already set):
#    1. system check           5. protocol (WireGuard / OpenVPN)
#    2. packages (apt)         6. default country (+ city)
#    3. CyberGhost app 1.6.0   7. extras: no sudo password, top-bar app, connect at boot
#    4. log in                 8. shell commands + a quick tour + test connection
#
#  Your CyberGhost username/password are typed into CyberGhost's own
#  login; this script never sees or stores them.
# =============================================================
set -euo pipefail

CG_VERSION="${CG_VERSION:-1.6.0}"
CG_ZIP="cyberghostvpn-linux-x86_64-$CG_VERSION.zip"
CG_URL="${CG_URL:-https://download.cyberghostvpn.com/linux/$CG_ZIP}"
APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR="$APP_DIR/vendor"
CG_HOME=/usr/local/cyberghost
CG=/usr/bin/cyberghostvpn
CG_CONFIG="/home/$USER/.cyberghost/config.ini"
UPDATE=0; DOWNLOAD=0
for a in "$@"; do
  case "$a" in
    --update) UPDATE=1 ;;
    --download) DOWNLOAD=1; UPDATE=1 ;;
    -h|--help) sed -n '3,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $a (try --help)" >&2; exit 2 ;;
  esac
done

c()    { [ -t 1 ] && printf '\033[%sm' "$1" || true; }
ok()   { echo "$(c 32)  OK $*$(c 0)"; }
warn() { echo "$(c 33)  !  $*$(c 0)"; }
info() { echo "     $*"; }
fail() { echo "$(c 31)  X  $*$(c 0)" >&2; exit 1; }
STEP=0; STEPS=8
step() { STEP=$((STEP+1)); echo; echo "$(c 1)$(c 36)== Step $STEP/$STEPS · $1 $(c 0)"; [ -n "${2:-}" ] && echo "$(c 2)   $2$(c 0)"; true; }
ask() { local a; if [ -n "${2:-}" ]; then read -rp "  > $1 [$2]: " a </dev/tty; echo "${a:-$2}"; else read -rp "  > $1: " a </dev/tty; echo "$a"; fi; }
confirm() { local a hint="[y/N]"; [ "$2" = y ] && hint="[Y/n]"; read -rp "  > $1 $hint " a </dev/tty; [ -z "$a" ] && { [ "$2" = y ]; return; }; [[ "$a" =~ ^[Yy] ]]; }
vpn() { bash "$APP_DIR/vpn.sh" "$@"; }
installed_version() { cat "$CG_HOME/version" 2>/dev/null || grep -m1 -o '[0-9][0-9.]*' "$CG_HOME/readME.txt" 2>/dev/null || true; }
cg_user() { python3 -I -c 'import configparser,sys; c=configparser.ConfigParser(interpolation=None); c.read(sys.argv[1]); print(c.get("account","username",fallback=""))' "$CG_CONFIG" 2>/dev/null || true; }

clear 2>/dev/null || true
cat <<EOF
$(c 1)$(c 36)
   CyberGhost VPN for Linux - guided setup
$(c 0)
   This takes about 2 minutes. It will:
     - install the official CyberGhost app ($CG_VERSION) and what it needs
     - let you log in with your CyberGhost account
     - ask your protocol and default country
     - add short commands: vpnon, vpnoff, vpnstatus, vpn ...
     - optionally add a top-bar app

   Press Enter to accept the [default] shown at each question.
EOF

# ---------- 1. system ----------
step "System check" "Linux + apt + x86_64, and sudo for installing."
[ "$(id -u)" -ne 0 ] || fail "run as your normal user (not with sudo); it asks for sudo when needed"
[ "$(uname -s)" = Linux ] || fail "Linux only. On Windows/macOS use the CyberGhost app from https://www.cyberghostvpn.com/download"
command -v apt-get >/dev/null || fail "this setup needs apt (Ubuntu/Debian family)"
[ "$(uname -m)" = x86_64 ] || fail "the CyberGhost Linux app is x86_64 only (this machine: $(uname -m))"
info "System: $(. /etc/os-release; echo "$PRETTY_NAME"), kernel $(uname -r)"
info "Tool folder: $APP_DIR"
info "sudo needs your Linux password once (to install packages and the app):"
sudo -v || fail "sudo is required"
ok "system is supported"

# ---------- 2. packages ----------
step "Packages" "openvpn + wireguard (the two VPN protocols), curl, unzip, python3."
need=()
command -v openvpn >/dev/null || need+=(openvpn)
command -v wg      >/dev/null || need+=(wireguard-tools)
command -v curl    >/dev/null || need+=(curl)
command -v unzip   >/dev/null || need+=(unzip)
command -v python3 >/dev/null || need+=(python3)
if [ ${#need[@]} -gt 0 ]; then
  info "installing: ${need[*]}"
  sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get install -y -qq "${need[@]}"
fi
ok "openvpn $(openvpn --version 2>/dev/null | head -1 | awk '{print $2}'), wireguard $(wg --version 2>/dev/null | awk '{print $2}'), curl, unzip, python3"

# ---------- 3. CyberGhost app ----------
step "CyberGhost app" "The official CyberGhost Linux app (command line), installed to $CG_HOME."
cur="$(installed_version)"
if [ -n "$cur" ] && [ -d "$CG_HOME/certs" ]; then
  warn "you have the old CyberGhost $cur - it fails to connect on new Ubuntu. Upgrading to $CG_VERSION."
  UPDATE=1
fi
if [ -n "$cur" ] && [ "$UPDATE" = 0 ]; then
  ok "CyberGhost $cur is already installed (reinstall: vpnsetup --update)"
else
  tmp="$(mktemp -d /tmp/cyberghost-setup.XXXXXX)"
  trap 'rm -rf "$tmp"' EXIT
  if [ "$DOWNLOAD" = 0 ] && [ -f "$VENDOR/$CG_ZIP" ]; then
    info "using the bundled $CG_ZIP"
    (cd "$VENDOR" && sha256sum -c --quiet SHA256SUMS) || fail "bundled zip failed its checksum - run with --download"
    ok "checksum verified (identical to CyberGhost's official download)"
    cp "$VENDOR/$CG_ZIP" "$tmp/cg.zip"
  else
    info "downloading $CG_URL"
    curl -fsSL --retry 2 -o "$tmp/cg.zip" "$CG_URL" || fail "download failed (check internet, or set CG_VERSION / CG_URL)"
  fi
  unzip -q "$tmp/cg.zip" -d "$tmp/x"
  src="$(find "$tmp/x" -maxdepth 2 -type d -name cyberghost | head -1)"
  [ -n "$src" ] && [ -f "$src/cyberghostvpn" ] || fail "unexpected zip layout"
  bash "$APP_DIR/vpn.sh" tray stop >/dev/null 2>&1 || true
  sudo "$CG" --stop >/dev/null 2>&1 || true
  sudo rm -rf "$CG_HOME"
  sudo mkdir -p "$CG_HOME"
  sudo cp -r "$src/." "$CG_HOME/"
  # same permissions as CyberGhost's own installer: data 644, programs 755, openvpn/ 700
  sudo find "$CG_HOME" -type d -exec chmod 755 {} +
  sudo find "$CG_HOME" -type f -exec chmod 644 {} +
  sudo chmod 755 "$CG_HOME/cyberghostvpn"
  [ -f "$CG_HOME/update-systemd-resolved" ] && sudo chmod 755 "$CG_HOME/update-systemd-resolved"
  [ -d "$CG_HOME/openvpn" ] && sudo chmod 700 "$CG_HOME/openvpn"
  sudo rm -f "$CG"; sudo ln -s "$CG_HOME/cyberghostvpn" "$CG"
  ok "CyberGhost $(installed_version) installed  (command: cyberghostvpn)"
fi
bash "$APP_DIR/vpn.sh" fix >/dev/null 2>&1 || true   # no-op on 1.5+; workarounds for an old 1.4.x

# ---------- 4. login ----------
step "Log in" "Your CyberGhost ACCOUNT (the one you pay for), not your Linux login."
u="$(cg_user)"
if [ -f "$CG_CONFIG" ] && [ -n "$u" ] && confirm "Logged in as $u. Keep this login?" y; then
  ok "keeping the login for $u"
else
  info "CyberGhost now asks for your account details:"
  info "  Username  - your CyberGhost username or email"
  info "  Password  - typed hidden (nothing shows while you type), then Enter"
  info "If it asks to override / change the device: answer Y for a fresh login."
  info "(This goes straight to CyberGhost; this script never sees or saves it.)"
  echo
  sudo "$CG" --setup </dev/tty || warn "CyberGhost reported an error during login"
  u="$(cg_user)"
  if [ -f "$CG_CONFIG" ] && [ -n "$u" ]; then ok "logged in as $u"
  else
    warn "login did not finish. Common causes: wrong password, or a password with \$ * % [ ] in it"
    warn "(change it on my.cyberghostvpn.com), or no free device slot. Retry later with: vpn login"
  fi
fi

# ---------- 5. protocol ----------
step "Protocol" "How the VPN tunnel is built. WireGuard is faster and connects in ~1 second."
# shellcheck disable=SC1091
[ -f "$APP_DIR/.env" ] && . "$APP_DIR/.env"
curp="${VPN_PROTOCOL:-wireguard}"
info "1) WireGuard  - recommended: fast, modern"
info "2) OpenVPN    - older, works on networks that block WireGuard"
p="$(ask "Choose 1 or 2" "$([ "$curp" = openvpn ] && echo 2 || echo 1)")"
case "$p" in 2|o*|O*) proto=openvpn ;; *) proto=wireguard ;; esac
vpn proto "$proto" >/dev/null && ok "protocol: $proto  (change any time: vpn proto openvpn|wireguard)"

# ---------- 6. country ----------
step "Default country" "Where 'vpnon' connects when you don't name a country. Any country works later too."
if [ -f "$CG_CONFIG" ]; then
  if confirm "Show all countries first?" n; then vpn list || true; fi
  curc="${VPN_COUNTRY:-us}"
  while true; do
    cc="$(ask "Country name or code (e.g. singapore, sg, germany, us)" "$curc")"
    # resolve_cc prints the code on stdout and any "using Singapore" / error note on stderr
    if code="$(vpn resolve "$cc")" && [ -n "$code" ]; then break; fi
    info "try again (a code like sg always works)"
  done
  city=""
  if confirm "Pick a city in $(echo "$code" | tr '[:lower:]' '[:upper:]')? (No = a random city each time)" n; then
    vpn list "$code" || true
    city="$(ask "City name (Enter = random)" "")"
  fi
  vpn default "$code" "$city"
else
  warn "not logged in, so the country list is not available - skipping (later: vpn default <country>)"
fi

# ---------- 7. extras ----------
step "Extras" "Optional comforts. All of them can be changed later."
if [ ! -f /etc/sudoers.d/cyberghost-vpn ]; then
  info "No password: vpn commands (and the top-bar app) stop asking for your sudo password."
  info "It only allows the cyberghostvpn command, nothing else."
  confirm "Turn on 'no password' mode?" y && vpn nopass on
else
  ok "no-password mode is already on (turn off: vpn nopass off)"
fi
if [ -n "${XDG_CURRENT_DESKTOP:-}${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]; then
  info "Top-bar app: a VPN icon next to the clock - connect, disconnect, pick a country."
  if confirm "Install the top-bar app?" y; then
    vpn tray install
    confirm "Start the top-bar app automatically when you log in?" y && vpn tray autostart on || vpn tray autostart off
  fi
fi
if ! systemctl is-enabled cyberghost-vpn >/dev/null 2>&1; then
  confirm "Connect the VPN automatically at boot (before you log in)?" n && vpn autostart on
else
  ok "connect at boot is on (turn off: vpn autostart off)"
fi

# ---------- 8. commands ----------
step "Shell commands" "Short commands for your terminal (bash and zsh)."
chmod +x "$APP_DIR/vpn.sh" "$APP_DIR/vpn-tray.py" "$APP_DIR/vpn-askpass.sh" 2>/dev/null || true
block="# >>> cyberghost-vpn >>>
export CYBERGHOST_VPN_HOME=\"$APP_DIR\"
alias vpn='bash \"\$CYBERGHOST_VPN_HOME/vpn.sh\"'
alias vpnon='vpn on'
alias vpnoff='vpn off'
alias vpnstatus='vpn status'
alias vpnlist='vpn list'
alias vpnip='vpn ip'
alias vpnhelp='vpn help'
alias vpnme='vpn account'
alias vpntray='vpn tray'
alias vpnsetup='bash \"\$CYBERGHOST_VPN_HOME/cyberghost-setup.sh\"'
# <<< cyberghost-vpn <<<"
for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
  [ -f "$rc" ] || { [ "$rc" = "$HOME/.bashrc" ] && touch "$rc" || continue; }
  sed -i '/# >>> cyberghost-vpn >>>/,/# <<< cyberghost-vpn <<</d' "$rc"
  printf '\n%s\n' "$block" >> "$rc"
  ok "added to $rc"
done

# shellcheck disable=SC1091
. "$APP_DIR/.env" 2>/dev/null || true
cat <<EOF

$(c 1)$(c 32)  All set!$(c 0)  Open a new terminal (or run: exec \$SHELL), then:

$(c 1)  Everyday$(c 0)
    vpnon                connect to your default (${VPN_COUNTRY:-?}${VPN_CITY:+ / $VPN_CITY})
    vpnon de             connect to a country - code or name: vpnon germany
    vpnon us "new york"  a specific city
    vpnoff               disconnect
    vpnstatus            connected? which country? public IP
    vpn                  menu with everything (type h for help)

$(c 1)  Countries$(c 0)
    vpnlist              all countries A-Z with codes
    vpnlist us           cities in a country
    vpn find united      look up a code by name (typos are OK)

$(c 1)  Settings$(c 0)
    vpn default sg       change the default country
    vpn proto openvpn    switch protocol (or wireguard)
    vpn nopass on|off    sudo password prompts off / on
    vpn autostart on|off connect at boot

$(c 1)  Top-bar app$(c 0)
    vpntray              open it      vpntray stop     close it
    vpntray autostart on|off          start it at login
    vpntray status       installed / running?

$(c 1)  Account & fixes$(c 0)
    vpnme                which account is logged in
    vpn login            log in again / switch account
    vpn version          CyberGhost app version
    vpn debug sg         record why a connect fails
    vpn update           update this tool from GitHub
    vpnsetup             run this setup again (safe)
    vpnhelp              every command

  Note: some countries are CyberGhost "virtual locations" (e.g. India is served from
  Singapore), so IP lookups can show a different country. vpnstatus tells you.
EOF

if [ -f "$CG_CONFIG" ] && confirm "Connect now to test it?" y; then
  echo
  vpn on || true
  echo
  info "Disconnect with: vpnoff   (or from the top-bar icon)"
fi
