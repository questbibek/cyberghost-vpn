#!/usr/bin/env bash
# =============================================================
#  vpn - CyberGhost VPN made short (Ubuntu / Debian)
#
#    vpn                 menu
#    vpn on [cc] [city]  connect (default country from .env)
#    vpn off             disconnect
#    vpn help            every command
#
#  Settings:  ~/cyberghost-vpn/.env   (no password stored here;
#  the CyberGhost CLI keeps its own login token in ~/.cyberghost)
# =============================================================
set -uo pipefail

APP_DIR="${CYBERGHOST_VPN_HOME:-$HOME/cyberghost-vpn}"
ENV_FILE="$APP_DIR/.env"
CG=/usr/bin/cyberghostvpn
UNIT=/etc/systemd/system/cyberghost-vpn.service
SUDOERS=/etc/sudoers.d/cyberghost-vpn

c()    { [ -t 1 ] && printf '\033[%sm' "$1" || true; }
say()  { echo "$(c 36)==> $*$(c 0)"; }
ok()   { echo "$(c 32)  OK $*$(c 0)"; }
warn() { echo "$(c 33)  !  $*$(c 0)"; }
info() { echo "     $*"; }
fail() { echo "$(c 31)  X  $*$(c 0)" >&2; exit 1; }

# No terminal (e.g. the tray app) + SUDO_ASKPASS set: ask for the sudo password graphically.
sudo() { if [ ! -t 0 ] && [ -n "${SUDO_ASKPASS:-}" ]; then command sudo -A "$@"; else command sudo "$@"; fi; }

# ---------- settings ----------
VPN_COUNTRY="us"; VPN_CITY=""; VPN_TYPE="traffic"; VPN_PROTOCOL="openvpn"
# shellcheck disable=SC1090
[ -f "$ENV_FILE" ] && . "$ENV_FILE"

save_env() {
  mkdir -p "$APP_DIR"
  cat > "$ENV_FILE" <<EOF
# CyberGhost VPN defaults (used by "vpn on" with no arguments)
VPN_COUNTRY="$VPN_COUNTRY"
VPN_CITY="$VPN_CITY"
# traffic | torrent | streaming
VPN_TYPE="$VPN_TYPE"
# openvpn | wireguard
VPN_PROTOCOL="$VPN_PROTOCOL"
EOF
  chmod 600 "$ENV_FILE"
}

# The CLI must run as root. It finds its login in /home/$SUDO_USER/.cyberghost
# (it ignores $HOME), so sudo from your own user is all it needs.
# CyberGhost 1.4.x (legacy layout, certs/ folder) looks for its certificates at the
# RELATIVE path ../certs/<proto>/ca.crt, so run it from inside /usr/local/cyberghost.
# 1.5+ (openvpn/ and wireguard/ folders) doesn't need any of the workarounds below.
CG_HOME=/usr/local/cyberghost
cg_legacy() { [ -d "$CG_HOME/certs" ]; }
if cg_legacy; then CG_CWD="$CG_HOME/certs"; else CG_CWD="$CG_HOME"; fi
cg_version() { cat "$CG_HOME/version" 2>/dev/null || grep -m1 -o '[0-9][0-9.]*' "$CG_HOME/readME.txt" 2>/dev/null || echo "?"; }
cg() {
  [ -x "$CG" ] || fail "CyberGhost CLI is not installed. Run: bash $APP_DIR/cyberghost-setup.sh"
  ( cd "$CG_CWD" 2>/dev/null || cd "$CG_HOME"; sudo "$CG" "$@" )
}

# CyberGhost is a PyInstaller bundle: it points LD_LIBRARY_PATH at its own old
# libssl/libcrypto, and every command it runs (openssl, openvpn, wg, ip ...) inherits
# that and breaks - e.g. "openssl x509 -enddate" fails, so connects quit silently.
# Fix: /usr/bin/cyberghostvpn becomes a launcher that puts wrappers first in PATH;
# each wrapper restores the normal library path and runs the real system command.
CG_SYSBIN="$CG_HOME/sysbin"
CG_WRAPPED="openssl openvpn wg wg-quick ip resolvconf resolvectl curl systemctl iptables ip6tables nft sysctl modprobe pidof"
launcher_ok() { [ ! -L "$CG" ] && grep -q "$CG_SYSBIN" "$CG" 2>/dev/null && [ -x "$CG_SYSBIN/_clean" ]; }
ensure_launcher() {
  launcher_ok && return 0
  [ -x "$CG_HOME/cyberghostvpn" ] || return 0
  info "installing CyberGhost launcher (fixes its bundled-library clash with system openssl/openvpn)"
  sudo mkdir -p "$CG_SYSBIN"
  sudo tee "$CG_SYSBIN/_clean" >/dev/null <<'SH'
#!/bin/sh
# run the real system command without CyberGhost's bundled libraries
n=$(basename "$0")
if [ -n "${LD_LIBRARY_PATH_ORIG+x}" ]; then LD_LIBRARY_PATH=$LD_LIBRARY_PATH_ORIG; export LD_LIBRARY_PATH; else unset LD_LIBRARY_PATH; fi
PATH=$(printf '%s' "$PATH" | sed 's#/usr/local/cyberghost/sysbin:##g'); export PATH
for d in /usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin /bin; do
  [ -x "$d/$n" ] && exec "$d/$n" "$@"
done
echo "$n: not found" >&2; exit 127
SH
  sudo chmod 755 "$CG_SYSBIN/_clean"
  local b; for b in $CG_WRAPPED; do sudo ln -sf _clean "$CG_SYSBIN/$b"; done
  sudo rm -f "$CG"
  sudo tee "$CG" >/dev/null <<SH
#!/bin/sh
# launcher written by vpn.sh: see ensure_launcher there
PATH=$CG_SYSBIN:\$PATH; export PATH
exec $CG_HOME/cyberghostvpn "\$@"
SH
  sudo chmod 755 "$CG"
}
# workarounds only for the legacy 1.4.x CLI
ensure_fixes() { cg_legacy || return 0; ensure_launcher; ensure_wg_cert; }
cmd_fix() {
  if ! cg_legacy && [ "${1:-}" != --force ]; then
    ok "CyberGhost $(cg_version) needs no fixes  (force the library launcher anyway: vpn fix --force)"; return
  fi
  ensure_launcher; cg_legacy && VPN_PROTOCOL=wireguard ensure_wg_cert
  launcher_ok && ok "CyberGhost fixes in place" || fail "launcher not installed"
}

# CyberGhost's 1.4.1 package ships no WireGuard CA, so WireGuard connects quit silently.
# Its WireGuard servers use the same CyberGhost Root CA as OpenVPN: reuse that one.
ensure_wg_cert() {
  [ "$VPN_PROTOCOL" = wireguard ] || return 0
  [ -f "$CG_HOME/certs/wireguard/ca.crt" ] && return 0
  [ -f "$CG_HOME/certs/openvpn/ca.crt" ] || { warn "no CyberGhost CA found to use for WireGuard"; return 0; }
  info "adding missing WireGuard CA (copy of CyberGhost Root CA)"
  sudo mkdir -p "$CG_HOME/certs/wireguard" && sudo cp "$CG_HOME/certs/openvpn/ca.crt" "$CG_HOME/certs/wireguard/ca.crt" \
    && sudo chmod 644 "$CG_HOME/certs/wireguard/ca.crt"
}
logged_in() { [ -f "/home/$USER/.cyberghost/config.ini" ] || sudo test -f "/home/$USER/.cyberghost/config.ini"; }

proto_args() { [ "$VPN_PROTOCOL" = wireguard ] && echo "--wireguard" || true; }

# ---------- commands ----------
cmd_on() {
  local cc="${1:-$VPN_COUNTRY}" city="${2:-}" args=()
  [ -z "$city" ] && [ -z "${1:-}" ] && city="$VPN_CITY"
  logged_in || fail "not logged in yet. Run: vpn login"
  ensure_fixes
  cc="$(resolve_cc "$cc")" || exit 1
  case "$VPN_TYPE" in
    torrent)   args+=(--torrent) ;;
    streaming) args+=(--streaming "${VPN_STREAMING:-netflix}") ;;
    *)         args+=(--traffic) ;;
  esac
  args+=(--country-code "$cc")
  [ -n "$city" ] && args+=(--city "$city")
  # shellcheck disable=SC2207
  args+=($(proto_args))
  say "Connecting: $cc${city:+ / $city} ($VPN_TYPE, $VPN_PROTOCOL)"
  cg "${args[@]}" --connect
  verify_up
}

# The CyberGhost CLI often exits 0 even when the tunnel never came up, so check for real.
vpn_iface() { ip -br link 2>/dev/null | awk '$1 ~ /^(wg|tun|cyberghost)/ {sub(/@.*/,"",$1); print $1; exit}'; }
# CyberGhost 1.5.2+ keeps per-user connection logs here
show_cg_log() {
  local f; f="$(ls -t "/var/log/cyberghost/$USER"/* 2>/dev/null | head -1)"
  [ -n "$f" ] && [ -r "$f" ] || return 0
  info "last lines of CyberGhost log ($f):"
  tail -n 15 "$f" | grep -viE 'password|token|secret|private' | sed 's/^/       /'
}
verify_up() {
  local i
  for _ in 1 2 3 4 5; do i="$(vpn_iface)"; [ -n "$i" ] && break; sleep 1; done
  if [ -n "$i" ]; then
    ok "tunnel up ($i)"
    # remember what we asked CyberGhost for: virtual locations (e.g. India) geolocate elsewhere
    mkdir -p "$(dirname "$STATE")"; printf '%s\t%s\n' "${cc:-}" "${city:-${1:-}}" > "$STATE"
    cmd_ip; note_virtual
  else
    echo "$(c 31)  X  connect FAILED: no VPN interface came up - your traffic is NOT protected$(c 0)" >&2
    info "try: vpn proto openvpn   (then connect again)" >&2
    show_cg_log >&2
    info "or record the reason: vpn debug ${cc:-de}" >&2
    cmd_ip; return 1
  fi
}

cmd_server() {
  [ -n "${1:-}" ] || fail "usage: vpn server <server-name>   (see: vpn list <cc> <city>)"
  ensure_fixes
  # shellcheck disable=SC2207
  local p=($(proto_args))
  cg --server "$1" "${p[@]}" --connect
  verify_up
}

cmd_off()    { say "Disconnecting"; cg --stop; rm -f "$STATE"; ok "disconnected"; }

# "in<TAB>mumbai" written after a successful connect, removed on disconnect
STATE="${XDG_CACHE_HOME:-$HOME/.cache}/cyberghost-vpn/connected"
connected_cc() { [ -n "$(vpn_iface)" ] && [ -s "$STATE" ] && cut -f1 "$STATE"; }
note_virtual() {
  local cc ipcc name; cc="$(connected_cc)"; [ -n "$cc" ] || return 0
  ipcc="$(curl -s --max-time 6 https://ipinfo.io/country | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
  [ -n "$ipcc" ] && [ "$ipcc" != "$cc" ] || return 0
  name="$(awk -F'\t' -v c="$cc" 'tolower($2)==c {print $1; exit}' "$CACHE" 2>/dev/null)"
  info "Note: ${name:-$cc} is a CyberGhost virtual location - the server is physically in ${ipcc^^}, so IP lookups show ${ipcc^^}."
}
cmd_status() {
  say "CyberGhost"; cg --status
  local i; i="$(vpn_iface)"
  if [ -n "$i" ]; then
    local loc; loc="$(connected_cc)"
    ok "tunnel interface: $i${loc:+  (CyberGhost location: ${loc^^})}"
  else warn "no VPN interface - NOT connected"; fi
  [ "$VPN_PROTOCOL" = wireguard ] && command -v wg >/dev/null && sudo wg show 2>/dev/null | head -5
  cmd_ip
  info "Defaults: country=$VPN_COUNTRY${VPN_CITY:+ city=$VPN_CITY} type=$VPN_TYPE protocol=$VPN_PROTOCOL"
  systemctl is-enabled cyberghost-vpn >/dev/null 2>&1 && info "Autostart: on" || info "Autostart: off"
}
cmd_ip() {
  local j
  j=$(curl -s --max-time 6 https://ipinfo.io/json) || { warn "could not reach ipinfo.io"; return 0; }
  "${PY:-python3}" - "$j" <<'PY' 2>/dev/null || echo "$j"
import json, sys
d = json.loads(sys.argv[1])
print("     Public IP: %s  (%s, %s, %s)" % (d.get("ip"), d.get("city"), d.get("country"), d.get("org")))
PY
}

# ---------- countries: full name <-> code ----------
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/cyberghost-vpn/countries.tsv"

countries() {  # prints "Name<TAB>CODE" sorted by name; cached for a day
  if [ ! -s "$CACHE" ] || [ -n "$(find "$CACHE" -mmin +1440 2>/dev/null)" ]; then
    mkdir -p "$(dirname "$CACHE")"
    # 1.5+ lists without root (no password prompt); older versions need sudo
    local raw; raw="$( cd "$CG_CWD" 2>/dev/null; "$CG" --traffic --country-code 2>/dev/null )" || true
    grep -q '^| *1 ' <<<"$raw" || raw="$(cg --traffic --country-code 2>/dev/null)" || true
    printf '%s\n' "$raw" \
      | awk -F'|' 'NF>=4 && $2 ~ /[0-9]/ { n=$3; c=$4; gsub(/^ +| +$/,"",n); gsub(/ /,"",c); print n "\t" c }' \
      | sort -f > "$CACHE.tmp" && [ -s "$CACHE.tmp" ] && mv "$CACHE.tmp" "$CACHE"
    rm -f "$CACHE.tmp"
  fi
  [ -s "$CACHE" ] || fail "could not get the country list from CyberGhost"
  cat "$CACHE"
}

# "germany" / "united states" / "uk" / "de" -> "de"
resolve_cc() {
  local q m n
  q="$(echo "$*" | tr '[:upper:]' '[:lower:]')"
  case "$q" in uk|england|britain|great\ britain) q=gb ;; usa|america) q=us ;; uae) q=ae ;; esac
  m="$(countries | awk -F'\t' -v q="$q" 'tolower($2)==q {print $2; exit}')"
  [ -z "$m" ] && m="$(countries | awk -F'\t' -v q="$q" 'tolower($1)==q {print $2; exit}')"
  if [ -z "$m" ]; then
    n="$(countries | awk -F'\t' -v q="$q" 'index(tolower($1),q)' )"
    # nothing contains it: try typo-tolerant match (edit distance), e.g. "singapoure" -> Singapore
    [ -z "$n" ] && n="$(countries | fuzzy_cc "$q")"
    case "$(printf '%s' "$n" | grep -c .)" in
      0) fail "no country matches \"$*\"  (see: vpnlist)" ;;
      1) m="$(printf '%s' "$n" | cut -f2)"
         [ "$(printf '%s' "$n" | cut -f1 | tr '[:upper:]' '[:lower:]')" = "$q" ] || info "using $(printf '%s' "$n" | cut -f1)" >&2 ;;
      *) warn "\"$*\" matches several:"; printf '%s\n' "$n" | awk -F'\t' '{printf "     %-24s %s\n", $1, $2}' >&2
         fail "be more specific, or use the code" ;;
    esac
  fi
  echo "$m" | tr '[:upper:]' '[:lower:]'
}

# reads "Name<TAB>CODE" lines; prints the closest name(s) within a small edit distance
fuzzy_cc() {
  awk -F'\t' -v q="$1" '
    function lev(a, b,   i, j, la, lb, d, cost, x) {
      la = length(a); lb = length(b)
      for (i = 0; i <= la; i++) d[i, 0] = i
      for (j = 0; j <= lb; j++) d[0, j] = j
      for (i = 1; i <= la; i++) for (j = 1; j <= lb; j++) {
        cost = (substr(a, i, 1) == substr(b, j, 1)) ? 0 : 1
        x = d[i-1, j] + 1
        if (d[i, j-1] + 1 < x) x = d[i, j-1] + 1
        if (d[i-1, j-1] + cost < x) x = d[i-1, j-1] + cost
        d[i, j] = x
      }
      return d[la, lb]
    }
    { s = lev(q, tolower($1)); if (best == "" || s < best) { best = s; out = $0 } else if (s == best) out = out "\n" $0 }
    END { max = int(length(q) / 4); if (max < 1) max = 1; if (best != "" && best <= max) print out }'
}

print_countries() {  # 3 columns: "Germany ....... DE"
  awk -F'\t' '{ printf "  %-22s %-3s%s", $1, $2, (NR%3==0 ? "\n" : "   ") } END { if (NR%3) print "" }'
}

cmd_list() {
  case "${1:-}" in
    torrent)   shift; cg --torrent --country-code "$@" ;;
    streaming) shift; cg --streaming "${1:-}" --country-code "${@:2}" ;;
    "")        say "Countries (name / code)  -  connect with: vpnon <code or name>"
               countries | print_countries
               info "$(countries | grep -c .) countries.  Search: vpn find <name>" ;;
    *)         local cc; cc="$(resolve_cc "$1")" || exit 1
               if [ -n "${2:-}" ]; then cg --traffic --country-code "$cc" --city "$2"; else cg --traffic --country-code "$cc"; fi ;;
  esac
}

cmd_find() {
  [ -n "${1:-}" ] || fail "usage: vpn find <part of a name or code>   e.g. vpn find united"
  local q r; q="$(echo "$*" | tr '[:upper:]' '[:lower:]')"
  r="$(countries | awk -F'\t' -v q="$q" 'index(tolower($1),q) || tolower($2)==q')"
  [ -n "$r" ] || fail "nothing matches \"$*\""
  printf '%s\n' "$r" | awk -F'\t' '{printf "  %-24s %s\n", $1, $2}'
}

cmd_torrent()   { VPN_TYPE=torrent cmd_on "$@"; }
cmd_stream()    { local s="${1:-netflix}"; shift || true; VPN_TYPE=streaming VPN_STREAMING="$s" cmd_on "$@"; }

cmd_default() {
  [ -n "${1:-}" ] || { info "country=$VPN_COUNTRY city=${VPN_CITY:-(random)} type=$VPN_TYPE protocol=$VPN_PROTOCOL"; return; }
  VPN_COUNTRY="$(resolve_cc "$1")" || exit 1; VPN_CITY="${2:-}"; save_env; ok "default is now $VPN_COUNTRY${VPN_CITY:+ / $VPN_CITY}"
}
cmd_proto() {
  case "${1:-}" in
    openvpn|wireguard) VPN_PROTOCOL="$1"; save_env; ok "protocol: $1 (next connect)" ;;
    *) info "protocol: $VPN_PROTOCOL   change with: vpn proto openvpn|wireguard" ;;
  esac
}
cmd_type() {
  case "${1:-}" in
    traffic|torrent|streaming) VPN_TYPE="$1"; save_env; ok "server type: $1" ;;
    *) info "type: $VPN_TYPE   change with: vpn type traffic|torrent|streaming" ;;
  esac
}

cmd_login() {
  if [ ! -x "$CG" ]; then
    warn "CyberGhost is not installed yet - starting the setup (it includes the login)"
    cmd_setup; return
  fi
  say "CyberGhost login (use your CyberGhost account username/email and password)"
  cg --setup
}

# Show the saved CyberGhost login (secrets masked; --reveal shows the password)
cmd_account() {
  local d="/home/$USER/.cyberghost" reveal=0
  case "${1:-}" in --reveal|-r|reveal) reveal=1 ;; esac
  [ -f "$d/config.ini" ] || fail "no saved login ($d/config.ini missing). Run: vpn login"
  if [ "$reveal" = 1 ]; then
    local yn; read -rp "Show the account password on screen? [y/N] " yn </dev/tty
    case "$yn" in y|Y|yes) ;; *) reveal=0 ;; esac
  fi
  say "CyberGhost account (saved login in $d)"
  "${PY:-python3}" -I - "$d" "$reveal" <<'PY'
import base64, configparser, json, os, sys, time
d, reveal = sys.argv[1], sys.argv[2] == "1"
def mask(s):
    if not s: return "(empty)"
    if len(s) <= 4: return "*" * len(s)
    return s[:2] + "*" * (len(s) - 4) + s[-2:] + "  (%d chars)" % len(s)
def when(t): return time.strftime("%Y-%m-%d %H:%M", time.localtime(t))
c = configparser.ConfigParser(interpolation=None)
c.read(os.path.join(d, "config.ini"))
a, dev = c["account"] if "account" in c else {}, c["device"] if "device" in c else {}
user, pw = a.get("username", ""), a.get("password", "")
print("     Username : %s" % (user or "(empty)"))
print("     Password : %s" % (pw if reveal else ("*" * 8 + "  (%d chars)" % len(pw) if pw else "(empty)")))
if not reveal: print("                (see it with: vpn account --reveal)")
print("     Device   : %s" % (dev.get("name") or "(none)"))
print("     Device token/secret saved: %s / %s" % ("yes" if dev.get("token") else "NO", "yes" if dev.get("secret") else "NO"))
try:
    tok = open(os.path.join(d, "token")).read().strip()
    p = tok.split(".")[1]; p += "=" * (-len(p) % 4)
    j = json.loads(base64.urlsafe_b64decode(p))
    exp = j.get("exp", 0); left = exp - time.time()
    state = "valid, %dh %dm left" % (left // 3600, left % 3600 // 60) if left > 0 else "EXPIRED"
    print("     Session  : user id %s, issued %s, expires %s (%s)" % (j.get("uid"), when(j.get("iat", 0)), when(exp), state))
except FileNotFoundError:
    print("     Session  : no token file (not logged in?)")
except Exception:
    print("     Session  : token present but unreadable")
try:
    lines = open(os.path.join(d, "openvpn", "auth")).read().split("\n")
    print("     OpenVPN  : device login saved (user %s)" % mask(lines[0].strip()))
except FileNotFoundError:
    print("     OpenVPN  : no device login file")
PY
  info "Wrong account? Log in again with: vpn login"
}

cmd_autostart() {
  case "${1:-}" in
    on)
      local args="--traffic --country-code $VPN_COUNTRY"
      [ "$VPN_PROTOCOL" = wireguard ] && args="$args --wireguard"
      ensure_fixes
      sudo tee "$UNIT" >/dev/null <<EOF
[Unit]
Description=CyberGhost VPN ($VPN_COUNTRY)
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=SUDO_USER=$USER
WorkingDirectory=$CG_CWD
ExecStart=$CG $args --connect
ExecStop=$CG --stop

[Install]
WantedBy=multi-user.target
EOF
      sudo systemctl daemon-reload && sudo systemctl enable cyberghost-vpn >/dev/null 2>&1
      ok "autostart on: connects to $VPN_COUNTRY at boot" ;;
    off)
      sudo systemctl disable cyberghost-vpn >/dev/null 2>&1; sudo rm -f "$UNIT"; sudo systemctl daemon-reload
      ok "autostart off" ;;
    *) systemctl is-enabled cyberghost-vpn >/dev/null 2>&1 && info "autostart: on" || info "autostart: off"
       info "change with: vpn autostart on|off" ;;
  esac
}

cmd_nopass() {
  case "${1:-}" in
    on)
      echo "$USER ALL=(root) NOPASSWD: $CG" | sudo tee "$SUDOERS" >/dev/null
      sudo chmod 440 "$SUDOERS"
      if sudo visudo -cf "$SUDOERS" >/dev/null; then ok "vpn commands no longer ask for your sudo password"
      else sudo rm -f "$SUDOERS"; fail "sudoers rule rejected; removed"; fi ;;
    off) sudo rm -f "$SUDOERS"; ok "sudo password required again" ;;
    *) [ -f "$SUDOERS" ] && info "no-password mode: on" || info "no-password mode: off"
       info "change with: vpn nopass on|off  (only allows the cyberghostvpn command)" ;;
  esac
}

cmd_debug() {
  local cc="${1:-de}" out=/tmp/cyberghost-debug.trace
  command -v strace >/dev/null || { sudo apt-get install -y -qq strace || fail "need strace"; }
  cc="$(resolve_cc "$cc")" || exit 1
  # shellcheck disable=SC2207
  local p=($(proto_args))
  say "Debug: one $VPN_PROTOCOL connect to $cc, recording what CyberGhost runs -> $out"
  ensure_fixes
  sudo rm -f "$out"   # an old trace owned by another user can't be overwritten in /tmp
  ( cd "$CG_CWD" && sudo strace -f -s 400 -e trace=%file,%network,execve,write,exit_group -o "$out" "$CG" --traffic --country-code "$cc" "${p[@]}" --connect )
  sudo test -s "$out" || fail "strace could not record anything to $out"
  sudo chown "$USER" "$out"; sudo chmod 600 "$out"   # may contain a one-off WireGuard key
  ip -br link | grep -iE 'wg|tun|cyber' || warn "no VPN interface came up"
  cmd_ip
  cg --stop >/dev/null 2>&1 || true
  ok "trace saved: $out  (share it to diagnose; then run vpnoff if needed)"
}

TRAY_DESKTOP="cyberghost-vpn-tray.desktop"
TRAY_APPS="$HOME/.local/share/applications"
TRAY_AUTO="$HOME/.config/autostart"
tray_running() { pgrep -f "$APP_DIR/vpn-tray.py" >/dev/null; }
tray_deps()    { python3 -I -c "import gi; gi.require_version('AyatanaAppIndicator3','0.1')" 2>/dev/null && command -v zenity >/dev/null; }
tray_desktop() {
  cat <<DESKTOP
[Desktop Entry]
Type=Application
Name=CyberGhost VPN
Comment=Connect / disconnect CyberGhost VPN from the top bar
Exec=python3 $APP_DIR/vpn-tray.py
Icon=network-vpn-symbolic
Categories=Network;
Terminal=false
X-GNOME-Autostart-enabled=true
DESKTOP
}
cmd_tray() {
  local sub="${1:-start}"; shift 2>/dev/null || true
  case "$sub" in
    install)
      tray_deps || {
        info "installing the tray libraries (gir1.2-ayatanaappindicator3-0.1, zenity)"
        sudo apt-get install -y -qq gir1.2-ayatanaappindicator3-0.1 gir1.2-notify-0.7 zenity || fail "apt install failed"; }
      mkdir -p "$TRAY_APPS"; tray_desktop > "$TRAY_APPS/$TRAY_DESKTOP"
      ok "tray installed (app grid: \"CyberGhost VPN\")"
      cmd_tray autostart on; cmd_tray restart ;;
    start|open|on|"")
      tray_running && { info "tray is already running (top bar)"; return; }
      tray_deps || fail "tray not installed yet. Run: vpn tray install"
      setsid -f python3 "$APP_DIR/vpn-tray.py" >/dev/null 2>&1 </dev/null; ok "tray started (top bar)" ;;
    stop|quit|exit|off|close)
      if tray_running; then pkill -f "$APP_DIR/vpn-tray.py"; ok "tray closed (VPN stays as it is)"; else info "tray was not running"; fi ;;
    restart|reload)
      tray_running && { pkill -f "$APP_DIR/vpn-tray.py"; sleep 0.5; }
      cmd_tray start ;;
    autostart|startup|login)
      case "${1:-}" in
        on|yes|enable)   mkdir -p "$TRAY_AUTO"; tray_desktop > "$TRAY_AUTO/$TRAY_DESKTOP"; ok "tray starts at login: on" ;;
        off|no|disable)  rm -f "$TRAY_AUTO/$TRAY_DESKTOP"; ok "tray starts at login: off" ;;
        *) [ -f "$TRAY_AUTO/$TRAY_DESKTOP" ] && info "tray starts at login: on" || info "tray starts at login: off"
           info "change with: vpn tray autostart on|off" ;;
      esac ;;
    status)
      tray_deps    && info "installed:      yes" || info "installed:      no   (vpn tray install)"
      tray_running && info "running:        yes" || info "running:        no   (vpn tray)"
      [ -f "$TRAY_AUTO/$TRAY_DESKTOP" ] && info "start at login: on" || info "start at login: off" ;;
    remove|uninstall)
      tray_running && pkill -f "$APP_DIR/vpn-tray.py"
      rm -f "$TRAY_APPS/$TRAY_DESKTOP" "$TRAY_AUTO/$TRAY_DESKTOP"; ok "tray removed (the apt libraries are left installed)" ;;
    help|-h)
      cat <<TRAYHELP
  vpn tray                  open the top-bar app          (alias: vpntray)
  vpn tray stop             close it  (also: quit, exit)  - the VPN stays as it is
  vpn tray restart          close + open (after an update)
  vpn tray autostart on|off open it automatically at login
  vpn tray status           installed / running / at login?
  vpn tray install          install libraries + app-grid entry + start at login
  vpn tray remove           remove it
TRAYHELP
      ;;
    *) warn "unknown: vpn tray $sub"; cmd_tray help; return 2 ;;
  esac
}

cmd_update() {
  [ -d "$APP_DIR/.git" ] || fail "$APP_DIR is not a git checkout; reinstall with the one-line installer (see README)"
  say "Updating this tool ($APP_DIR)"
  if [ -n "$(git -C "$APP_DIR" status --porcelain --untracked-files=no)" ]; then
    fail "you have local changes in $APP_DIR; commit or stash them first"
  fi
  local before; before="$(git -C "$APP_DIR" rev-parse --short HEAD)"
  git -C "$APP_DIR" pull --ff-only -q || fail "update failed (offline, or not on the main branch)"
  local after; after="$(git -C "$APP_DIR" rev-parse --short HEAD)"
  if [ "$before" = "$after" ]; then ok "already up to date ($after)"; return; fi
  ok "updated $before -> $after"
  git -C "$APP_DIR" log --oneline "$before..$after" | sed 's/^/     /'
  tray_running && cmd_tray restart >/dev/null && info "top-bar app restarted"
  info "if the update mentions a new CyberGhost app: vpnsetup --update"
}

cmd_edit()      { save_env_if_missing; "${EDITOR:-nano}" "$ENV_FILE"; }
save_env_if_missing() { [ -f "$ENV_FILE" ] || save_env; }
cmd_setup()     { bash "$APP_DIR/cyberghost-setup.sh" "$@"; }
cmd_uninstall() {
  cmd_autostart off >/dev/null 2>&1; cmd_nopass off >/dev/null 2>&1; cmd_tray remove >/dev/null 2>&1
  [ -x "$CG" ] && cg --stop >/dev/null 2>&1
  sudo rm -rf /usr/local/cyberghost "/home/$USER/.cyberghost"; sudo rm -f "$CG"
  [ -f "$HOME/.bashrc" ] && sed -i '/# >>> cyberghost-vpn >>>/,/# <<< cyberghost-vpn <<</d' "$HOME/.bashrc"
  [ -f "$HOME/.zshrc" ]  && sed -i '/# >>> cyberghost-vpn >>>/,/# <<< cyberghost-vpn <<</d' "$HOME/.zshrc"
  ok "CyberGhost CLI removed (this folder $APP_DIR is kept; delete it yourself if you like)"
}

cmd_help() {
  cat <<EOF
$(c 36)CyberGhost VPN$(c 0) - short commands

  vpn                       menu
  vpn on  [cc] [city]       connect   (alias: vpnon)     e.g. vpn on de / vpn on germany / vpn on us "new york"
  vpn off                   disconnect (alias: vpnoff)
  vpn status                connected? + public IP (alias: vpnstatus)
  vpn ip                    public IP only
  vpn list [cc] [city]      countries A-Z with codes / cities / servers (alias: vpnlist)
  vpn find <name>           look up a code, e.g. vpn find united
  vpn list torrent [cc]     torrent countries
  vpn list streaming [svc]  streaming services
  vpn server <name>         connect to an exact server
  vpn torrent [cc]          connect to a torrent server
  vpn stream [svc] [cc]     connect for streaming, e.g. vpn stream netflix us
  vpn default [cc] [city]   show/set the default country for "vpn on"
  vpn proto openvpn|wireguard
  vpn type traffic|torrent|streaming
  vpn autostart on|off      connect automatically at boot
  vpn nopass on|off         no sudo password for vpn commands
  vpn account [--reveal]    saved login: username, masked password, session expiry (alias: vpnme)
  vpn login                 log in again / change account
  vpn debug [cc]            record why a connect fails (/tmp/cyberghost-debug.trace)
  vpn fix [--force]         (re)apply workarounds for old CyberGhost 1.4.x (automatic; 1.5+ needs none)
  vpn version               installed CyberGhost CLI version
  vpn tray [cmd]            top-bar app: (open) | stop | restart | autostart on|off | status | install | remove
  vpn edit                  edit $ENV_FILE
  vpn setup                 run the full setup again (safe)
  vpn update                update this tool from GitHub
  vpn uninstall             remove the CyberGhost CLI

$(c 36)Short aliases$(c 0) (type these anywhere)

  vpnon [cc] [city]   connect          vpnoff      disconnect
  vpnstatus           status + IP      vpnip       public IP only
  vpnlist [cc]        countries/cities vpnhelp     this help
  vpnme               account details  vpnsetup    install / log in / re-run setup
  vpntray [cmd]       top-bar app      (vpntray stop, vpntray autostart off, ...)
  vpn                 menu
EOF
}

cmd_menu() {
  while true; do
    echo; say "CyberGhost VPN  (default: $VPN_COUNTRY, $VPN_TYPE, $VPN_PROTOCOL)"
    cat <<EOF
  1) Connect (default country)     6) Change default country
  2) Connect to another country    7) Switch OpenVPN / WireGuard
  3) Disconnect                    8) Autostart on boot on/off
  4) Status + public IP            9) Log in again / setup
  5) List countries A-Z            a) Account details (login)
  t) Top-bar app (tray) open/close h) Help (all commands)
                                   0) Quit

  Shortcuts: vpnon [cc]  vpnoff  vpnstatus  vpnlist [cc]  vpnip  vpnme  vpntray  vpnhelp  vpnsetup
EOF
    local a; read -rp "Choose: " a </dev/tty || return
    # each action runs in a subshell so an error returns to the menu instead of closing it
    case "$a" in
      1) ( cmd_on ) ;;
      2) read -rp "Country name or code (e.g. germany, de, uk): " a </dev/tty; ( cmd_on "$a" ) ;;
      3) ( cmd_off ) ;;
      4) ( cmd_status ) ;;
      5) ( cmd_list ) ;;
      6) read -rp "Country name or code: " a </dev/tty
         if a="$( ( resolve_cc "$a" ) )"; then
           local ci; read -rp "City (Enter = random): " ci </dev/tty; ( cmd_default "$a" "$ci" )
         fi ;;
      7) if [ "$VPN_PROTOCOL" = openvpn ]; then ( cmd_proto wireguard ); else ( cmd_proto openvpn ); fi ;;
      8) if systemctl is-enabled cyberghost-vpn >/dev/null 2>&1; then ( cmd_autostart off ); else ( cmd_autostart on ); fi ;;
      9) ( cmd_login ) ;;
      a|A) ( cmd_account ) ;;
      t|T) if tray_running; then ( cmd_tray stop ); else ( cmd_tray start ); fi ;;
      h|H|help|\?) cmd_help ;;
      0|q|"") return ;;
      *)
        # typed commands also work here: vpnon de, vpn off, status, list us ...
        local -a w; read -ra w <<<"$a"
        case "${w[0]}" in
          vpn) w=("${w[@]:1}") ;;
          vpnhelp) w=(help) ;;
          vpnsetup) w=(setup "${w[@]:1}") ;;
          vpntray) w=(tray "${w[@]:1}") ;;
          vpn*) w=("${w[0]#vpn}" "${w[@]:1}") ;;
        esac
        case "${w[0]:-}" in
          ""|menu) ;;
          on|connect|c|off|stop|disconnect|d|status|s|ip|list|ls|find|search|server|torrent|stream|streaming|default|country|proto|protocol|type|autostart|nopass|login|account|me|whoami|user|edit|setup|debug|fix|version|tray|gui|update|help)
            ( bash "$SELF" "${w[@]}" ) ;;
          *) warn "unknown choice: $a  (type a number, h for help, or a command like: vpnon de)" ;;
        esac ;;
    esac
    # shellcheck disable=SC1090
    [ -f "$ENV_FILE" ] && . "$ENV_FILE"
  done
}

PY=$(command -v python3 || true)
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
CMD="${1:-menu}"; shift 2>/dev/null || true
case "$CMD" in
  menu)                cmd_menu ;;
  on|connect|c)        cmd_on "$@" ;;
  off|stop|disconnect|d) cmd_off ;;
  status|s)            cmd_status ;;
  ip)                  cmd_ip ;;
  list|ls)             cmd_list "$@" ;;
  find|search)         cmd_find "$@" ;;
  server)              cmd_server "$@" ;;
  torrent)             cmd_torrent "$@" ;;
  stream|streaming)    cmd_stream "$@" ;;
  default|country)     cmd_default "$@" ;;
  proto|protocol)      cmd_proto "$@" ;;
  type)                cmd_type "$@" ;;
  autostart)           cmd_autostart "$@" ;;
  nopass)              cmd_nopass "$@" ;;
  login)               cmd_login ;;
  account|me|whoami|user) cmd_account "$@" ;;
  edit)                cmd_edit ;;
  debug)               cmd_debug "$@" ;;
  fix)                 cmd_fix "$@" ;;
  tray|gui)            cmd_tray "$@" ;;
  version|-v|--version) info "CyberGhost CLI $(cg_version)" ;;
  resolve)             resolve_cc "$@" ;;
  update)              cmd_update ;;
  setup)               cmd_setup "$@" ;;
  uninstall)           cmd_uninstall ;;
  help|-h|--help)      cmd_help ;;
  *)                   warn "unknown command: $CMD"; cmd_help; exit 2 ;;
esac
