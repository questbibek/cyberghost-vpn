# CyberGhost VPN on Ubuntu / Debian — one line

Installs the official CyberGhost Linux app, logs you in, and gives you short
commands (`vpnon`, `vpnoff`, `vpnstatus`, `vpn`) plus an optional **top-bar app**,
so you never have to type `sudo cyberghostvpn --traffic --country-code … --connect` again.

## ⚡ Setup: one line

Open a **terminal** and paste:

```bash
curl -fsSL https://raw.githubusercontent.com/questbibek/cyberghost-vpn/main/install.sh | bash
```

It walks you through everything in the terminal:

1. **System check**: Linux, apt, x86_64; asks for your **sudo** password once
2. **Packages**: `openvpn`, `wireguard-tools`, `curl`, `unzip` (only what is missing)
3. **CyberGhost app 1.6.0**: bundled in this repo and checksum-verified (identical to
   CyberGhost's official download). An old 1.4.x is upgraded automatically.
4. **Log in**: CyberGhost asks your **account username/email and password**. They go
   straight to CyberGhost; this tool never sees or stores them. Already logged in? Press Enter to keep it.
5. **Protocol**: WireGuard (recommended, fast) or OpenVPN
6. **Default country**: name or code, typos are fine (`singapoure` → Singapore); optional city
7. **Extras**: no sudo password for vpn commands, the top-bar app (+ start at login), connect at boot
8. **Shell commands** for bash and zsh, a short tour of them, and a **test connection**

**Re-running it is safe**: `vpnsetup` keeps everything you set and only asks you to confirm.

> Prefer to look first? Download it, read it, then run it:
> ```bash
> git clone https://github.com/questbibek/cyberghost-vpn.git ~/cyberghost-vpn
> less ~/cyberghost-vpn/install.sh ~/cyberghost-vpn/cyberghost-setup.sh
> bash ~/cyberghost-vpn/cyberghost-setup.sh
> ```

Options: `vpnsetup --update` reinstalls the CyberGhost app; `--download` fetches the newest
one from cyberghostvpn.com instead of the bundled copy
(`curl -fsSL …/install.sh | bash -s -- --download`).

Windows / macOS: use the official app from https://www.cyberghostvpn.com/download

## The `vpn` command

Open a **new** terminal after setup and type `vpn` for the menu:

```
==> CyberGhost VPN  (default: sg, traffic, wireguard)
  1) Connect (default country)     6) Change default country
  2) Connect to another country    7) Switch OpenVPN / WireGuard
  3) Disconnect                    8) Autostart on boot on/off
  4) Status + public IP            9) Log in again / setup
  5) List countries A-Z            a) Account details (login)
  t) Top-bar app (tray) open/close h) Help (all commands)
                                   0) Quit
```

The menu also takes commands, e.g. type `vpnon de` or `status` at the prompt.

### Everyday

| Command | What it does |
|---|---|
| `vpnon` | connect to your default country |
| `vpnon de` / `vpnon germany` | connect to a country (code or name, typos OK) |
| `vpnon us "new york"` | connect to a city |
| `vpnoff` | disconnect |
| `vpnstatus` | connected? which CyberGhost location? public IP |
| `vpnip` | public IP only |

Every connect is **checked**: if no tunnel comes up you get a red
`connect FAILED … NOT protected`, never a silent "success".

### Countries

| Command | What it does |
|---|---|
| `vpnlist` | all countries A-Z with codes |
| `vpnlist us` / `vpnlist us "new york"` | cities / servers |
| `vpn find united` | look up a code by name |
| `vpn torrent nl`, `vpn stream netflix us` | torrent / streaming servers |
| `vpn server <name>` | one exact server |

### Settings

| Command | What it does |
|---|---|
| `vpn default sg` / `vpn default us "new york"` | default country (and city) |
| `vpn proto wireguard` / `openvpn` | protocol |
| `vpn type traffic\|torrent\|streaming` | default server type |
| `vpn nopass on\|off` | no sudo password (only for the `cyberghostvpn` command) |
| `vpn autostart on\|off` | connect at boot (systemd) |
| `vpn edit` | edit `~/cyberghost-vpn/.env` |

### Top-bar app

A VPN icon next to the clock: status + IP, **Connect**, **Connect to another country…**
(searchable list, your recent ones on top), **Disconnect**, protocol, default country,
start-at-login, and a shortcut to the terminal menu. Password prompts appear as a small
window (or not at all with `vpn nopass on`).

| Command | What it does |
|---|---|
| `vpntray` | open it |
| `vpntray stop` (`quit`, `exit`) | close it (the VPN stays as it is) |
| `vpntray restart` | close + open |
| `vpntray autostart on\|off` | start it at login |
| `vpntray status` | installed / running / at login? |
| `vpntray install` / `remove` | install (apt libraries + app-grid entry) / remove |

### Account, updates, fixes

| Command | What it does |
|---|---|
| `vpnme` | logged-in account, device, session expiry (`--reveal` shows the password) |
| `vpn login` | log in again / switch account |
| `vpn version` | installed CyberGhost app version |
| `vpn update` | update this tool from GitHub |
| `vpnsetup` | run the guided setup again (`--update` reinstalls the app) |
| `vpn debug sg` | record why a connect fails (`/tmp/cyberghost-debug.trace`, private) |
| `vpn uninstall` | remove the CyberGhost app, tray and shell commands |
| `vpnhelp` | every command |

## Good to know

- **Virtual locations**: some countries are served from another country (e.g. CyberGhost's
  India servers are in Singapore), so IP lookups show that country. `vpnstatus` and the
  top-bar app tell you when that happens.
- **CyberGhost 1.4.x is broken on new Ubuntu** (24.04+): its bundled OpenSSL breaks the
  system `openssl`/`openvpn`, and it ships no WireGuard certificate, so it fails silently.
  Setup upgrades it; if you keep it, `vpn` applies workarounds automatically (`vpn fix`).
- **Logins**: passwords containing `$ * % [ ]` can break CyberGhost's login; change it on
  my.cyberghostvpn.com if login keeps failing. Each Linux install uses one device slot.
- **Settings file**: `~/cyberghost-vpn/.env` (country, protocol, server type, no password).
  CyberGhost keeps its own login in `~/.cyberghost`.

## What's in this repo

| File | What it is |
|---|---|
| `install.sh` | the one-line installer: clones/updates this repo, starts the setup |
| `cyberghost-setup.sh` | the guided setup |
| `vpn.sh` | the `vpn` command |
| `vpn-tray.py`, `vpn-askpass.sh` | the top-bar app and its password window |
| `vendor/` | CyberGhost's official Linux app 1.6.0 (unmodified) + `SHA256SUMS` |

CyberGhost and the CyberGhost app are © CyberGhost S.A.; this is an unofficial helper.
