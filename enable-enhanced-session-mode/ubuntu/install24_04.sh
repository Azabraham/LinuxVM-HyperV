#!/bin/bash
# Enable Hyper-V Enhanced Session Mode (xrdp over vsock) on Ubuntu 24.04.
# Based on github.com/Hinara/linux-vm-tools (ubuntu/24.04/install.sh)
set -euo pipefail

die() { echo "$*" >&2; exit 1; }

ask_reboot() {
  local reply
  read -p "Reboot now? [Y/n] " -n 1 -r reply || return 0
  echo
  if [[ -z $reply || $reply =~ ^[Yy]$ ]]; then reboot; fi
}

# Keep the FIRST original of a file, even if the script is run again
backup() { if [[ -e $1 && ! -e $1.orig ]]; then cp -a "$1" "$1.orig"; fi; }

[[ $EUID -eq 0 ]] || die "Run this with sudo."
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 24.04 ]] || die "This script is for Ubuntu 24.04 only."
[[ $(systemd-detect-virt || true) == microsoft ]] || die "This does not look like a Hyper-V VM."

apt update
apt upgrade -y

if [[ -f /var/run/reboot-required ]]; then
  echo "Reboot, then run this script again." >&2
  ask_reboot
  exit 1
fi

# Hyper-V tools must match the kernel line: 6.8 is GA, newer is HWE
suffix=""
[[ $(uname -r) == 6.8.* ]] || suffix="-hwe-24.04"
apt install -y "linux-tools-virtual$suffix" "linux-cloud-tools-virtual$suffix"

apt install -y xrdp xorgxrdp pipewire-module-xrdp libpipewire-0.3-modules-xrdp

systemctl stop xrdp xrdp-sesman

# Listen on vsock only (host to guest). No RDP port is opened on the network,
# which is why the weaker RDP encryption settings below are acceptable.
backup /etc/xrdp/xrdp.ini
sed -i \
  -e 's|^port=3389|port=vsock://-1:3389|' \
  -e 's|^security_layer=negotiate|security_layer=rdp|' \
  -e 's|^crypt_level=high|crypt_level=none|' \
  -e 's|^bitmap_compression=true|bitmap_compression=false|' \
  /etc/xrdp/xrdp.ini
grep -q '^port=vsock://-1:3389' /etc/xrdp/xrdp.ini || die "Could not set the vsock port in xrdp.ini."

backup /etc/xrdp/sesman.ini
sed -i 's/^FuseMountName=thinclient_drives/FuseMountName=shared-drives/' /etc/xrdp/sesman.ini

# Ubuntu desktop look, applied to xrdp sessions only
cat >/etc/profile.d/xrdp-setup.sh <<'EOF'
if [ -n "${XRDP_SESSION:-}" ]; then
  export DESKTOP_SESSION=ubuntu
  export GNOME_SHELL_SESSION_MODE=ubuntu
  export XDG_CURRENT_DESKTOP=ubuntu:GNOME
fi
EOF
chmod 644 /etc/profile.d/xrdp-setup.sh

backup /etc/X11/Xwrapper.config
cat >/etc/X11/Xwrapper.config <<'EOF'
allowed_users=anybody
needs_root_rights=no
EOF

echo "blacklist vmw_vsock_vmci_transport" >/etc/modprobe.d/blacklist-vmw_vsock_vmci_transport.conf
echo "hv_sock" >/etc/modules-load.d/hv_sock.conf

# 24.04 uses JavaScript polkit rules; the old .pkla format is not read by default
cat >/etc/polkit-1/rules.d/45-allow-colord.rules <<'EOF'
polkit.addRule(function(action, subject) {
    var allowed = ["create-device", "create-profile", "delete-device",
                   "delete-profile", "modify-device", "modify-profile"];
    var prefix = "org.freedesktop.color-manager.";
    if (action.id.indexOf(prefix) === 0 &&
        allowed.indexOf(action.id.slice(prefix.length)) !== -1) {
        return polkit.Result.YES;
    }
});
EOF
chmod 644 /etc/polkit-1/rules.d/45-allow-colord.rules

systemctl daemon-reload
systemctl enable xrdp xrdp-sesman
systemctl restart xrdp-sesman xrdp

# Nice to have; don't abort if a unit is absent. File copy is left out because
# newer kernels replaced the old fcopy daemon, and xrdp has its own clipboard.
for unit in hv-kvp-daemon hv-vss-daemon; do
  systemctl enable "$unit.service" || echo "Note: could not enable $unit"
done

echo "Install complete. Shut down the VM, then on the Windows host run:"
echo "  Set-VM -VMName '<your VM>' -EnhancedSessionTransportType HvSocket"
ask_reboot