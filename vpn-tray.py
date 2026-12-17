#!/usr/bin/env python3
"""CyberGhost VPN tray indicator - a small GUI on top of vpn.sh.

Top-bar icon shows connected / not connected. Menu: connect (default or any
country A-Z), disconnect, protocol, public IP. Every action runs vpn.sh, so the
tray and the terminal commands always behave the same.

Needs: gir1.2-ayatanaappindicator3-0.1 (installed by: vpn tray install)
"""
import json
import os
import subprocess
import sys
import threading
import urllib.request

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("AyatanaAppIndicator3", "0.1")
gi.require_version("Notify", "0.7")
from gi.repository import AyatanaAppIndicator3 as AppIndicator  # noqa: E402
from gi.repository import GLib, Gtk, Notify  # noqa: E402

APP_DIR = os.path.dirname(os.path.realpath(__file__))
VPN = os.path.join(APP_DIR, "vpn.sh")
ASKPASS = os.path.join(APP_DIR, "vpn-askpass.sh")
ENV_FILE = os.path.join(APP_DIR, ".env")
CACHE = os.path.join(os.environ.get("XDG_CACHE_HOME", os.path.expanduser("~/.cache")), "cyberghost-vpn")
COUNTRIES = os.path.join(CACHE, "countries.tsv")
RECENT = os.path.join(CACHE, "recent")
STATE = os.path.join(CACHE, "connected")  # "cc<TAB>city" written by vpn.sh after a connect
AUTOSTART = os.path.expanduser("~/.config/autostart/cyberghost-vpn-tray.desktop")

ICON_ON, ICON_OFF, ICON_BUSY = "network-vpn-symbolic", "network-vpn-disconnected-symbolic", "network-vpn-acquiring-symbolic"
TERMINALS = (["ptyxis", "--"], ["gnome-terminal", "--"], ["kgx", "--"], ["x-terminal-emulator", "-e"])


def read_env():
    env = {"VPN_COUNTRY": "us", "VPN_PROTOCOL": "openvpn", "VPN_TYPE": "traffic"}
    try:
        for line in open(ENV_FILE):
            line = line.strip()
            if "=" in line and not line.startswith("#"):
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip().strip('"')
    except FileNotFoundError:
        pass
    return env


def read_countries():
    out = []
    try:
        for line in open(COUNTRIES):
            if "\t" in line:
                name, code = line.rstrip("\n").split("\t", 1)
                out.append((name, code.lower()))
    except FileNotFoundError:
        pass
    return out


def vpn_iface():
    try:
        names = os.listdir("/sys/class/net")
    except OSError:
        return None
    for n in sorted(names):
        if n.startswith(("wg", "tun", "cyberghost")):
            return n
    return None


def public_ip():
    try:
        with urllib.request.urlopen("https://ipinfo.io/json", timeout=6) as r:
            return json.load(r)
    except Exception:
        return None


class Tray:
    def __init__(self):
        Notify.init("CyberGhost VPN")
        self.busy = False
        self.iface = vpn_iface()
        self.ip = None
        self.countries = read_countries()
        self.names = {c: n for n, c in self.countries}

        self.ind = AppIndicator.Indicator.new("cyberghost-vpn", ICON_OFF, AppIndicator.IndicatorCategory.APPLICATION_STATUS)
        self.ind.set_status(AppIndicator.IndicatorStatus.ACTIVE)
        self.ind.set_title("CyberGhost VPN")
        self.build_menu()
        self.refresh_ip()
        GLib.timeout_add_seconds(3, self.poll)
        if not self.countries:  # first run: fill the country cache in the background
            self.run(["list"], quiet=True, then=self.reload_countries)

    # ---------- menu ----------
    def item(self, menu, label, cb=None, sensitive=True):
        it = Gtk.MenuItem(label=label)
        if cb:
            it.connect("activate", lambda *_: cb())
        it.set_sensitive(sensitive and (cb is not None))
        menu.append(it)
        return it

    def build_menu(self):
        env = read_env()
        m = Gtk.Menu()
        if self.busy:
            state = "\u23f3 Working\u2026"
        elif self.iface:
            cc = self.connected_cc()
            where = self.names.get(cc, cc.upper()) if cc else "VPN"
            state = "\u25cf Connected: %s (%s)" % (where, env.get("VPN_PROTOCOL"))
        else:
            state = "\u25cb Not connected"
        self.item(m, state, sensitive=False)
        if self.ip:
            self.item(m, "IP %s \u00b7 %s, %s" % (self.ip.get("ip"), self.ip.get("city"), self.ip.get("country")), sensitive=False)
            cc = self.connected_cc() if self.iface else None
            ipcc = (self.ip.get("country") or "").lower()
            if cc and ipcc and ipcc != cc:
                self.item(m, "Virtual location: server is in %s, so IP lookups show %s" % (ipcc.upper(), ipcc.upper()), sensitive=False)
        m.append(Gtk.SeparatorMenuItem())

        dc = env.get("VPN_COUNTRY", "us")
        self.item(m, "Connect: %s" % self.names.get(dc, dc.upper()), lambda: self.connect(None), not self.busy)

        self.item(m, "Connect to another country\u2026", lambda: self.pick("Connect to", self.connect), not self.busy)
        self.item(m, "Disconnect", self.disconnect, not self.busy)
        m.append(Gtk.SeparatorMenuItem())

        pi = Gtk.MenuItem(label="Protocol")
        pm = Gtk.Menu()
        group = None
        for p, label in (("openvpn", "OpenVPN"), ("wireguard", "WireGuard")):
            r = Gtk.RadioMenuItem.new_with_label_from_widget(group, label)
            group = r
            r.set_active(env.get("VPN_PROTOCOL") == p)
            r.connect("toggled", lambda w, p=p: w.get_active() and env.get("VPN_PROTOCOL") != p and self.run(["proto", p], quiet=True))
            pm.append(r)
        pi.set_submenu(pm)
        m.append(pi)

        self.item(m, "Set default country\u2026", lambda: self.pick("Default country", lambda cc: self.run(["default", cc], quiet=True)), not self.busy)
        self.item(m, "Refresh status / IP", self.refresh_ip)
        self.item(m, "Open terminal menu", self.open_terminal)
        m.append(Gtk.SeparatorMenuItem())
        au = Gtk.CheckMenuItem(label="Start tray at login")
        au.set_active(os.path.exists(AUTOSTART))
        au.connect("toggled", lambda w: self.run(["tray", "autostart", "on" if w.get_active() else "off"], quiet=True))
        m.append(au)
        self.item(m, "Stop asking for my password\u2026", lambda: self.run(["nopass", "on"]), not self.busy)
        m.append(Gtk.SeparatorMenuItem())
        self.item(m, "Quit tray (VPN stays as it is)", Gtk.main_quit)
        m.show_all()
        self.ind.set_menu(m)
        self.ind.set_icon_full(ICON_BUSY if self.busy else (ICON_ON if self.iface else ICON_OFF), state)

    # ---------- actions ----------
    def connected_cc(self):
        try:
            return open(STATE).read().split("\t")[0].strip().lower() or None
        except FileNotFoundError:
            return None

    def recent(self):
        try:
            return [l.strip() for l in open(RECENT) if l.strip()][:5]
        except FileNotFoundError:
            return []

    def remember(self, cc):
        r = [cc] + [x for x in self.recent() if x != cc]
        os.makedirs(CACHE, exist_ok=True)
        with open(RECENT, "w") as f:
            f.write("\n".join(r[:5]) + "\n")

    def pick(self, title, then):
        if not self.countries:
            self.reload_countries()
        if not self.countries:
            self.notify("VPN", "country list not loaded yet; try again in a moment", "dialog-warning")
            return
        recent = self.recent()
        rows = [(self.names.get(cc, cc.upper()), cc) for cc in recent]
        rows += [(n, c) for n, c in self.countries if c not in recent]
        args = ["zenity", "--list", "--title=CyberGhost VPN - " + title, "--text=Type to search, double-click to choose",
                "--column=Country", "--column=Code", "--print-column=2", "--width=380", "--height=560"]
        for name, cc in rows:
            args += [("\u2605 " if cc in recent else "") + name, cc.upper()]

        def work():
            try:
                out = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True).stdout.strip()
            except FileNotFoundError:
                out = ""
                GLib.idle_add(self.notify, "VPN", "zenity is missing: sudo apt install zenity", "dialog-error")
            cc = out.split("|")[0].strip().lower()
            if cc:
                GLib.idle_add(lambda: (then(cc), False)[1])

        threading.Thread(target=work, daemon=True).start()

    def connect(self, cc):
        if cc:
            self.remember(cc)
        self.run(["on"] + ([cc] if cc else []))

    def disconnect(self):
        self.run(["off"])

    def run(self, args, quiet=False, then=None):
        if self.busy:
            return
        self.busy = True
        self.build_menu()

        def work():
            env = dict(os.environ, SUDO_ASKPASS=ASKPASS)
            try:
                p = subprocess.run(["bash", VPN] + args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True, env=env, timeout=180)
                out, rc = p.stdout, p.returncode
            except subprocess.TimeoutExpired:
                out, rc = "timed out after 3 minutes", 1
            GLib.idle_add(self.done, args, out, rc, quiet, then)

        threading.Thread(target=work, daemon=True).start()

    def done(self, args, out, rc, quiet, then):
        self.busy = False
        self.iface = vpn_iface()
        lines = [l.strip() for l in out.splitlines() if l.strip()]
        bad = [l for l in lines if l.startswith("X ") or "FAILED" in l]
        if rc != 0 or bad:
            body = "\n".join((bad or lines)[-4:]) or "failed (exit %d)" % rc
            self.notify("VPN: %s failed" % args[0], body, "dialog-error")
        elif not quiet:
            if args[0] == "on":
                ipl = next((l for l in lines if l.startswith("Public IP")), "")
                cc = self.connected_cc()
                self.notify("VPN connected: %s" % self.names.get(cc, (cc or "").upper() or "VPN"),
                            ipl or "tunnel up (%s)" % self.iface, ICON_ON)
            elif args[0] == "off":
                self.notify("VPN disconnected", "Your traffic is no longer going through CyberGhost", ICON_OFF)
            else:
                self.notify("VPN", "\n".join(lines[-3:]) or "done", ICON_ON)
        if then:
            then()
        self.refresh_ip()
        return False

    def reload_countries(self):
        self.countries = read_countries()
        self.names = {c: n for n, c in self.countries}

    def refresh_ip(self):
        self.ip = None
        self.build_menu()

        def work():
            ip = public_ip()
            GLib.idle_add(self.set_ip, ip)

        threading.Thread(target=work, daemon=True).start()

    def set_ip(self, ip):
        self.ip = ip
        self.build_menu()
        return False

    def poll(self):
        i = vpn_iface()
        if i != self.iface and not self.busy:
            self.iface = i
            self.refresh_ip()
        return True

    def open_terminal(self):
        for t in TERMINALS:
            try:
                subprocess.Popen(t + ["bash", VPN])
                return
            except FileNotFoundError:
                continue
        self.notify("VPN", "no terminal app found; run: vpn", "dialog-warning")

    def notify(self, title, body, icon):
        try:
            Notify.Notification.new(title, body, icon).show()
        except Exception:
            print(title, body, file=sys.stderr)


if __name__ == "__main__":
    Tray()
    Gtk.main()
