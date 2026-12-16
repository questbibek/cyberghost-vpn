# CyberGhost VPN: easy setup and short commands

## Windows / macOS
Install the official app from https://www.cyberghostvpn.com/download and sign in.

## Ubuntu / Debian (one time)
```bash
git clone git@github.com:questbibek/cyberghost-vpn.git ~/cyberghost-vpn
bash ~/cyberghost-vpn/cyberghost-setup.sh
exec $SHELL     # load the aliases (zsh and bash both supported)
```
The script installs openvpn and wireguard, then installs the official CyberGhost Linux CLI.
It asks you for your **CyberGhost account** username and password, which go to CyberGhost's
own login. It then asks for a default country and adds the shell commands. Re-running it is safe.
`--update` downloads the CLI again and keeps your login.

## Daily use (open a new terminal first)
| Command | What it does |
|---|---|
| `vpnon` | connect to your default country |
| `vpnon de` / `vpn on us "new york"` | connect to a country / city |
| `vpnoff` | disconnect |
| `vpnstatus` | connected? + public IP |
| `vpnlist` / `vpnlist us` | countries A-Z with full name + code / cities |
| `vpn` | menu (`h` = help) |
| `vpnhelp` | every command |
| `vpnip` | public IP only |
| `vpnsetup` | install / log in / re-run setup |
| `vpn torrent nl`, `vpn stream netflix us` | special servers |
| `vpn find united` | look up a country code by name |
| `vpn default germany`, `vpn proto wireguard` | change the defaults (names or codes) |
| `vpn autostart on\|off` | connect at boot (systemd) |
| `vpn nopass on\|off` | no sudo password for vpn commands |
| `vpn login` | log in again |
| `vpn uninstall` | remove the CLI |

Settings: `~/cyberghost-vpn/.env` (country, protocol, server type; no password).
