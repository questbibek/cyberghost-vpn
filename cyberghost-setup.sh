#!/usr/bin/env bash
# =============================================================
#  CyberGhost VPN - easy setup (Ubuntu / Debian / Mint / Pop!_OS)
#
#    bash cyberghost-setup.sh            install + log in + helpers
#    bash cyberghost-setup.sh --update   re-download the CLI, keep login
#
#  What it does (safe to re-run):
#    1. installs openvpn, wireguard-tools, curl, unzip (apt)
#    2. downloads the official CyberGhost Linux CLI from
#       download.cyberghostvpn.com into a temp folder and installs it
#       to /usr/local/cyberghost  (same place the official installer uses)
#    3. asks for your CyberGhost account username + password
#       (typed into CyberGhost's own login - never saved by this script)
#    4. asks your default country
#    5. adds "vpn", "vpnon", "vpnoff", ... to ~/.bashrc / ~/.zshrc
#
#  Why not the official install.sh: it apt-installs "resolvconf", which
#  no longer exists on new Ubuntu and breaks systemd-resolved DNS on old
#  ones. systemd already ships a resolvconf command, so we skip it.
#
#  Windows / macOS: use the CyberGhost app from cyberghostvpn.com.
# =============================================================
set -euo pipefail

CG_VERSION="${CG_VERSION:-1.6.0}"   # one package for all distros since 1.5.2
CG_URL="${CG_URL:-https://download.cyberghostvpn.com/linux/cyberghostvpn-linux-x86_64-$CG_VERSION.zip}"
APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UPDATE=0; [ "${1:-}" = "--update" ] && UPDATE=1

c()    { [ -t 1 ] && printf '\033[%sm' "$1" || true; }
say()  { echo; echo "$(c 36)==> $*$(c 0)"; }
ok()   { echo "$(c 32)  OK $*$(c 0)"; }
warn() { echo "$(c 33)  !  $*$(c 0)"; }
info() { echo "     $*"; }
fail() { echo "$(c 31)  X  $*$(c 0)" >&2; exit 1; }
confirm() { local a hint="[y/N]"; [ "$2" = y ] && hint="[Y/n]"; read -rp "$1 $hint " a </dev/tty; [ -z "$a" ] && { [ "$2" = y ]; return; }; [[ "$a" =~ ^[Yy] ]]; }

[ "$(id -u)" -ne 0 ] || fail "run as your normal user (not sudo); it asks for sudo when needed"
case "$(uname -s)" in
  Linux) ;;
  *) fail "Linux only. On Windows/macOS install the CyberGhost app from https://www.cyberghostvpn.com/download" ;;
esac
command -v apt-get >/dev/null || fail "this setup needs apt (Ubuntu/Debian). Fedora/Arch: use NetworkManager + CyberGhost OpenVPN files."
[ "$(uname -m)" = x86_64 ] || fail "the CyberGhost CLI is x86_64 only (this machine: $(uname -m))"

say "CyberGhost VPN setup"
info "System: $(. /etc/os-release; echo "$PRETTY_NAME")"
info "Folder: $APP_DIR"
sudo -v || fail "sudo is required"

# ---------- 1. packages ----------
say "1/5 Packages"
need=()
command -v openvpn >/dev/null || need+=(openvpn)
command -v wg      >/dev/null || need+=(wireguard-tools)
command -v curl    >/dev/null || need+=(curl)
command -v unzip   >/dev/null || need+=(unzip)
command -v python3 >/dev/null || need+=(python3)
if [ ${#need[@]} -gt 0 ]; then
  info "installing: ${need[*]}"
  sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${need[@]}"
fi
ok "openvpn $(openvpn --version | head -1 | awk '{print $2}'), wireguard, curl, unzip"
command -v resolvconf >/dev/null || warn "no resolvconf command: DNS through the VPN may not switch (install systemd-resolved)"

# ---------- 2. CyberGhost CLI ----------
say "2/5 CyberGhost CLI"
if [ -x /usr/local/cyberghost/cyberghostvpn ] && [ "$UPDATE" = 0 ]; then
  ok "already installed ($(cat /usr/local/cyberghost/version 2>/dev/null || grep -m1 -o 'Version: [0-9.]*' /usr/local/cyberghost/readME.txt 2>/dev/null || echo present))"
  [ -d /usr/local/cyberghost/certs ] && warn "this is the old 1.4.x CLI; upgrade to $CG_VERSION with: vpnsetup --update"
else
  tmp="$(mktemp -d /tmp/cyberghost-dl.XXXXXX)"
  trap 'rm -rf "$tmp"' EXIT
  info "downloading $CG_URL"
  curl -fsSL --retry 2 -o "$tmp/cg.zip" "$CG_URL" || fail "download failed (check internet, or set CG_VERSION / CG_URL)"
  unzip -q "$tmp/cg.zip" -d "$tmp/x"
  src="$(find "$tmp/x" -maxdepth 2 -type d -name cyberghost | head -1)"
  [ -n "$src" ] && [ -f "$src/cyberghostvpn" ] || fail "unexpected zip layout"
  sudo rm -rf /usr/local/cyberghost
  sudo mkdir -p /usr/local/cyberghost
  sudo cp -r "$src/." /usr/local/cyberghost/
  # same permissions as CyberGhost's own installer: data 644, programs 755, openvpn/ 700
  sudo find /usr/local/cyberghost -type d -exec chmod 755 {} +
  sudo find /usr/local/cyberghost -type f -exec chmod 644 {} +
  sudo chmod 755 /usr/local/cyberghost/cyberghostvpn
  [ -f /usr/local/cyberghost/update-systemd-resolved ] && sudo chmod 755 /usr/local/cyberghost/update-systemd-resolved
  [ -d /usr/local/cyberghost/openvpn ] && sudo chmod 700 /usr/local/cyberghost/openvpn
  sudo ln -sf /usr/local/cyberghost/cyberghostvpn /usr/bin/cyberghostvpn
  ok "installed to /usr/local/cyberghost  (command: cyberghostvpn)"
fi

# CyberGhost 1.4.1 on newer Ubuntu: launcher for its bundled-library clash + missing WireGuard CA
bash "$APP_DIR/vpn.sh" fix || warn "could not apply CyberGhost fixes; run: vpn fix"

# ---------- 3. login ----------
say "3/5 Log in"
if sudo test -f "/home/$USER/.cyberghost/config.ini" && ! confirm "Already logged in. Log in again?" n; then
  ok "keeping current login"
else
  info "Enter your CyberGhost ACCOUNT username (or email) and password."
  info "CyberGhost's own CLI asks; this script never sees or stores them."
  sudo /usr/bin/cyberghostvpn --setup || fail "login failed - run again:  vpn login"
  sudo test -f "/home/$USER/.cyberghost/config.ini" && ok "logged in" || warn "login did not finish; run: vpn login"
fi

# ---------- 4. defaults ----------
say "4/5 Default country"
# shellcheck disable=SC1091
[ -f "$APP_DIR/.env" ] && . "$APP_DIR/.env"
cur="${VPN_COUNTRY:-us}"
read -rp "Default country code for 'vpn on' (code or name: np, us, gb, de, sg, germany, ...) [$cur]: " cc </dev/tty
cc="${cc:-$cur}"; cc="$(echo "$cc" | tr '[:upper:]' '[:lower:]')"
read -rp "Protocol: 1) OpenVPN  2) WireGuard (faster) [${VPN_PROTOCOL:-openvpn}]: " p </dev/tty
case "$p" in 2|w*) proto=wireguard ;; 1|o*) proto=openvpn ;; *) proto="${VPN_PROTOCOL:-openvpn}" ;; esac
cat > "$APP_DIR/.env" <<EOF
# CyberGhost VPN defaults (used by "vpn on" with no arguments)
VPN_COUNTRY="$cc"
VPN_CITY="${VPN_CITY:-}"
# traffic | torrent | streaming
VPN_TYPE="${VPN_TYPE:-traffic}"
# openvpn | wireguard
VPN_PROTOCOL="$proto"
EOF
chmod 600 "$APP_DIR/.env"
ok "default: $cc, $proto  (change any time: vpn default <cc> / vpn proto ...)"

# ---------- 5. helpers ----------
say "5/5 Shell commands"
chmod +x "$APP_DIR/vpn.sh"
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
alias vpnsetup='bash \"\$CYBERGHOST_VPN_HOME/cyberghost-setup.sh\"'
# <<< cyberghost-vpn <<<"
for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
  [ -f "$rc" ] || { [ "$rc" = "$HOME/.bashrc" ] && touch "$rc" || continue; }
  sed -i '/# >>> cyberghost-vpn >>>/,/# <<< cyberghost-vpn <<</d' "$rc"
  printf '\n%s\n' "$block" >> "$rc"
  ok "added to $rc"
done

if [ ! -f /etc/sudoers.d/cyberghost-vpn ] && confirm "Let vpn commands run without typing your sudo password? (only the cyberghostvpn command)" n; then
  bash "$APP_DIR/vpn.sh" nopass on
fi
if confirm "Connect automatically at boot?" n; then
  bash "$APP_DIR/vpn.sh" autostart on
fi

say "Done"
info "Open a new terminal (or: source ~/.bashrc), then:"
info "  vpnon            connect to $cc"
info "  vpnon de         connect to Germany"
info "  vpnoff           disconnect"
info "  vpnstatus        connected? + public IP"
info "  vpn              menu      |   vpn help   every command"
if sudo test -f "/home/$USER/.cyberghost/config.ini" && confirm "Connect now to test?" y; then
  bash "$APP_DIR/vpn.sh" on
fi
