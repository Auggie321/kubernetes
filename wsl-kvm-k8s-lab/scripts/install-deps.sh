#!/usr/bin/env bash
# Installs KVM, libvirt, cloud-image-utils, and build prerequisites on Ubuntu/Debian WSL2.
# Run as root (or with sudo). Respects UPSTREAM_PROXY from config.env if present.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ -f "${ROOT_DIR}/config.env" ]]; then
  source "${SCRIPT_DIR}/common.sh"
  load_config
  export_wsl_proxy_env
fi

export DEBIAN_FRONTEND=noninteractive

echo "[INFO] Updating apt package index..."
apt-get update

echo "[INFO] Installing KVM, libvirt, virtinst, cloud-image-utils, and tooling..."
apt-get install -y \
  qemu-kvm \
  libvirt-daemon-system \
  libvirt-clients \
  virtinst \
  cloud-image-utils \
  bridge-utils \
  cpu-checker \
  python3-venv \
  python3-pip \
  make \
  curl \
  jq \
  openssh-client \
  openssl \
  dnsmasq-base \
  iptables

TARGET_USER="${SUDO_USER:-${1:-}}"
if [[ -n "${TARGET_USER}" && "${TARGET_USER}" != "root" ]]; then
  echo "[INFO] Adding user '${TARGET_USER}' to kvm and libvirt groups..."
  usermod -aG kvm,libvirt "${TARGET_USER}"
  # Ensure runtime/cache dirs created during root run are owned by TARGET_USER
  chown -R "${TARGET_USER}:${TARGET_USER}" "${ROOT_DIR}/.cache" "${ROOT_DIR}/.runtime" 2>/dev/null || true
fi

echo "[INFO] Enabling and starting libvirtd..."
systemctl enable --now libvirtd
systemctl is-active libvirtd
echo "[INFO] Prerequisites installed successfully!"
