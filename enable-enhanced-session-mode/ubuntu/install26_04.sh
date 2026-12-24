#!/bin/bash
# Hyper-V Enhanced Session for Ubuntu 26.04 using xrdp + Xfce.
# GNOME on 26.04 is Wayland-only, so xrdp cannot start it.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo 'This script must be run with root privileges' >&2
  exit 1
fi

ask_reboot() {
  read -p "Reboot now? [Y,n] " -n 1 -r
  echo
  if [[ -z $REPLY || $REPLY =~ ^[Yy]$ ]]; then reboot; fi
}

apt update
apt upgrade -y

if [ -f /var/run/reboot-required ]; then
  echo "Reboot, then run this script again." >&2
  ask_reboot
  exit 1
fi

apt install -y linux-tools-virtual linux-cloud-tools-virtual
apt install -y xrdp xorgxrdp xfce4 xfce4-goodies \
  pipewire-module-xrdp libpipewire-0.3-modules-xrdp

systemctl stop xrdp xrdp-sesman

# Back up each config once, so re-runs keep the true original
for f in /etc/xrdp/xrdp.ini /etc/xrdp/sesman.ini; do
  [ -f "$f.orig" ] || cp -p "$f" "$f.orig"
done

# vsock only. Encryption is off, so this must never listen on the network.
sed -i \
  -e 's|^port=3389$|port=vsock://-1:3389|' \
  -e 's|^security_layer=.*|security_layer=rdp|' \
  -e 's|^crypt_level=.*|crypt_level=none|' \
  -e 's|^bitmap_compression=.*|bitmap_compression=false|' \
  /etc/xrdp/xrdp.ini

if ! grep -q '^port=vsock://-1:3389$' /etc/xrdp/xrdp.ini; then
  echo "Could not set the vsock port. Restoring xrdp.ini; xrdp left stopped." >&2
  cp -p /etc/xrdp/xrdp.ini.orig /etc/xrdp/xrdp.ini
  systemctl disable xrdp xrdp-sesman
  exit 1
fi

# Start Xfce for xrdp logins only (not for SSH or the console)
cat >/etc/xrdp/startxfce.sh <<'EOF'
#!/bin/sh
unset DBUS_SESSION_BUS_ADDRESS SESSION_MANAGER
export DESKTOP_SESSION=xfce
export XDG_SESSION_DESKTOP=xfce
export XDG_CURRENT_DESKTOP=XFCE
export XDG_SESSION_TYPE=x11
exec startxfce4
EOF
chmod 755 /etc/xrdp/startxfce.sh

sed -i \
  -e 's|^DefaultWindowManager=.*|DefaultWindowManager=/etc/xrdp/startxfce.sh|' \
  -e 's|^FuseMountName=.*|FuseMountName=shared-drives|' \
  /etc/xrdp/sesman.ini

echo "blacklist vmw_vsock_vmci_transport" \
  >/etc/modprobe.d/blacklist-vmw_vsock_vmci_transport.conf
echo "hv_sock" >/etc/modules-load.d/hv_sock.conf

# Polkit rule in the current JavaScript format (replaces the old .pkla)
cat >/etc/polkit-1/rules.d/45-allow-colord.rules <<'EOF'
polkit.addRule(function(action, subject) {
    if (action.id.indexOf("org.freedesktop.color-manager.") === 0) {
        return polkit.Result.YES;
    }
});
EOF

systemctl daemon-reload
systemctl enable xrdp xrdp-sesman

# These are normally started by udev, so a failure here is not fatal
for svc in hv-fcopy-daemon hv-kvp-daemon hv-vss-daemon; do
  systemctl enable "$svc.service" || echo "Note: could not enable $svc" >&2
done

echo "Install is complete. Reboot to begin using XRDP."
ask_reboot