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
cg() {
  [ -x "$CG" ] || fail "CyberGhost CLI is not installed. Run: bash $APP_DIR/cyberghost-setup.sh"
  sudo "$CG" "$@"
}
logged_in() { sudo test -f "/home/$USER/.cyberghost/config.ini"; }

proto_args() { [ "$VPN_PROTOCOL" = wireguard ] && echo "--wireguard" || true; }

# ---------- commands ----------
cmd_on() {
  local cc="${1:-$VPN_COUNTRY}" city="${2:-}" args=()
  [ -z "$city" ] && [ -z "${1:-}" ] && city="$VPN_CITY"
  logged_in || fail "not logged in yet. Run: vpn login"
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
verify_up() {
  local i
  for _ in 1 2 3 4 5; do i="$(vpn_iface)"; [ -n "$i" ] && break; sleep 1; done
  if [ -n "$i" ]; then
    ok "tunnel up ($i)"; cmd_ip
  else
    echo "$(c 31)  X  connect FAILED: no VPN interface came up - your traffic is NOT protected$(c 0)" >&2
    info "try: vpn proto openvpn   (then connect again)" >&2
    info "or record the reason: vpn debug ${cc:-de}" >&2
    cmd_ip; return 1
  fi
}

cmd_server() {
  [ -n "${1:-}" ] || fail "usage: vpn server <server-name>   (see: vpn list <cc> <city>)"
  # shellcheck disable=SC2207
  local p=($(proto_args))
  cg --server "$1" "${p[@]}" --connect
  verify_up
}

cmd_off()    { say "Disconnecting"; cg --stop; ok "disconnected"; }
cmd_status() {
  say "CyberGhost"; cg --status
  local i; i="$(vpn_iface)"
  if [ -n "$i" ]; then ok "tunnel interface: $i"; else warn "no VPN interface - NOT connected"; fi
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
    cg --traffic --country-code 2>/dev/null \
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
      sudo tee "$UNIT" >/dev/null <<EOF
[Unit]
Description=CyberGhost VPN ($VPN_COUNTRY)
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=SUDO_USER=$USER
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
  ( cd /tmp && sudo strace -f -s 400 -e trace=execve,write -o "$out" "$CG" --traffic --country-code "$cc" "${p[@]}" --connect )
  sudo chmod 644 "$out"
  ip -br link | grep -iE 'wg|tun|cyber' || warn "no VPN interface came up"
  cmd_ip
  cg --stop >/dev/null 2>&1 || true
  ok "trace saved: $out  (share it to diagnose; then run vpnoff if needed)"
}

cmd_edit()      { save_env_if_missing; "${EDITOR:-nano}" "$ENV_FILE"; }
save_env_if_missing() { [ -f "$ENV_FILE" ] || save_env; }
cmd_setup()     { bash "$APP_DIR/cyberghost-setup.sh" "$@"; }
cmd_uninstall() {
  cmd_autostart off >/dev/null 2>&1; cmd_nopass off >/dev/null 2>&1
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
  vpn edit                  edit $ENV_FILE
  vpn setup                 run the full setup again (safe)
  vpn uninstall             remove the CyberGhost CLI

$(c 36)Short aliases$(c 0) (type these anywhere)

  vpnon [cc] [city]   connect          vpnoff      disconnect
  vpnstatus           status + IP      vpnip       public IP only
  vpnlist [cc]        countries/cities vpnhelp     this help
  vpnme               account details  vpnsetup    install / log in / re-run setup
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
                                   h) Help (all commands)
                                   0) Quit

  Shortcuts: vpnon [cc]  vpnoff  vpnstatus  vpnlist [cc]  vpnip  vpnme  vpnhelp  vpnsetup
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
      h|H|help|\?) cmd_help ;;
      0|q|"") return ;;
      *)
        # typed commands also work here: vpnon de, vpn off, status, list us ...
        local -a w; read -ra w <<<"$a"
        case "${w[0]}" in
          vpn) w=("${w[@]:1}") ;;
          vpnhelp) w=(help) ;;
          vpnsetup) w=(setup "${w[@]:1}") ;;
          vpn*) w=("${w[0]#vpn}" "${w[@]:1}") ;;
        esac
        case "${w[0]:-}" in
          ""|menu) ;;
          on|connect|c|off|stop|disconnect|d|status|s|ip|list|ls|find|search|server|torrent|stream|streaming|default|country|proto|protocol|type|autostart|nopass|login|account|me|whoami|user|edit|setup|debug|help)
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
  setup)               cmd_setup "$@" ;;
  uninstall)           cmd_uninstall ;;
  help|-h|--help)      cmd_help ;;
  *)                   warn "unknown command: $CMD"; cmd_help; exit 2 ;;
esac
