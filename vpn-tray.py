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
            state = "\u25cf Connected (%s, %s)" % (self.iface, env.get("VPN_PROTOCOL"))
        else:
            state = "\u25cb Not connected"
        self.item(m, state, sensitive=False)
        if self.ip:
            self.item(m, "IP %s \u00b7 %s, %s" % (self.ip.get("ip"), self.ip.get("city"), self.ip.get("country")), sensitive=False)
        m.append(Gtk.SeparatorMenuItem())

        dc = env.get("VPN_COUNTRY", "us")
        self.item(m, "Connect: %s" % self.names.get(dc, dc.upper()), lambda: self.connect(None), not self.busy)

        to = Gtk.MenuItem(label="Connect to")
        sub = Gtk.Menu()
        recent = self.recent()
        for cc in recent:
            self.item(sub, "%s (%s)" % (self.names.get(cc, cc.upper()), cc.upper()), lambda cc=cc: self.connect(cc), not self.busy)
        if recent:
            sub.append(Gtk.SeparatorMenuItem())
        letters = {}
        for name, cc in self.countries:
            letters.setdefault(name[:1].upper(), []).append((name, cc))
        for letter in sorted(letters):
            li = Gtk.MenuItem(label=letter)
            lm = Gtk.Menu()
            for name, cc in letters[letter]:
                self.item(lm, "%s (%s)" % (name, cc.upper()), lambda cc=cc: self.connect(cc), not self.busy)
            li.set_submenu(lm)
            sub.append(li)
        if not self.countries:
            self.item(sub, "(loading country list\u2026)", sensitive=False)
        to.set_submenu(sub)
        to.set_sensitive(not self.busy)
        m.append(to)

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

        self.item(m, "Refresh status / IP", self.refresh_ip)
        self.item(m, "Open terminal menu", self.open_terminal)
        self.item(m, "Stop asking for my password\u2026", lambda: self.run(["nopass", "on"]), not self.busy)
        m.append(Gtk.SeparatorMenuItem())
        self.item(m, "Quit tray (VPN stays as it is)", Gtk.main_quit)
        m.show_all()
        self.ind.set_menu(m)
        self.ind.set_icon_full(ICON_BUSY if self.busy else (ICON_ON if self.iface else ICON_OFF), state)

    # ---------- actions ----------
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
                self.notify("VPN connected", ipl or "tunnel up (%s)" % self.iface, ICON_ON)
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
