#!/bin/sh
# Graphical sudo password prompt for the VPN tray (used via SUDO_ASKPASS / sudo -A)
exec zenity --password --title="CyberGhost VPN" --text="${1:-Your sudo password (to change the VPN):}" 2>/dev/null
