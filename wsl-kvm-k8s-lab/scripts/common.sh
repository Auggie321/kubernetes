#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE_DIR="${ROOT_DIR}/.cache"
OFFLINE_DIR="${ROOT_DIR}/offline_pack"
OFFLINE_IMAGES_DIR="${OFFLINE_DIR}/images"
OFFLINE_TOOLS_DIR="${OFFLINE_DIR}/tools"
OFFLINE_CONTAINERS_DIR="${OFFLINE_DIR}/containers"
OFFLINE_PACKAGES_DIR="${OFFLINE_DIR}/packages"
RUNTIME_DIR="${ROOT_DIR}/.runtime"
SSH_DIR="${RUNTIME_DIR}/ssh"
VM_DIR="${RUNTIME_DIR}/vms"
BIN_DIR="${RUNTIME_DIR}/bin"

log_info()  { printf '\033[32m[INFO]\033[0m  %s\n' "$*"; }
log_warn()  { printf '\033[33m[WARN]\033[0m  %s\n' "$*"; }
log_error() { printf '\033[31m[ERROR]\033[0m %s\n' "$*" >&2; }

load_config() {
  local cfg="${ROOT_DIR}/config.env"
  if [[ ! -f "${cfg}" ]]; then
    log_error "config.env not found. Run 'make init-config' or copy config.env.example to config.env."
    exit 1
  fi
  local env_cluster_mode="${CLUSTER_MODE:-}"
  # shellcheck disable=SC1090
  source "${cfg}"
  if [[ -n "${env_cluster_mode}" ]]; then
    CLUSTER_MODE="${env_cluster_mode}"
  fi
  CLUSTER_MODE="${CLUSTER_MODE:-multi}"
  HELM_VERSION="${HELM_VERSION:-4}"
  AIO_NAME="${AIO_NAME:-k8s-allinone}"
  AIO_IP="${AIO_IP:-${CP_IP}}"
  AIO_CPU="${AIO_CPU:-4}"
  AIO_MEM_MB="${AIO_MEM_MB:-12288}"
  AIO_DISK_GB="${AIO_DISK_GB:-150}"

  mkdir -p "${CACHE_DIR}" "${RUNTIME_DIR}" "${SSH_DIR}" "${VM_DIR}" "${BIN_DIR}" \
    "${OFFLINE_IMAGES_DIR}" "${OFFLINE_TOOLS_DIR}" "${OFFLINE_CONTAINERS_DIR}" "${OFFLINE_PACKAGES_DIR}"
}

get_wsl_host_gw() {
  ip route show default 2>/dev/null | awk '/default/ {print $3; exit}'
}

# Resolves UPSTREAM_PROXY for WSL2 NAT mode:
# If user configured 127.0.0.1:<port> or localhost:<port> and it is not listening
# inside WSL2 (NAT mode), automatically rewrite host to the Windows WSL2 gateway IP.
resolve_upstream_proxy() {
  local raw="${UPSTREAM_PROXY:-}"
  if [[ -z "${raw}" ]]; then
    echo ""
    return 0
  fi

  local scheme host port rest
  if [[ "${raw}" =~ ^([a-zA-Z0-9+.-]+)://([^:/]+):([0-9]+)(.*)$ ]]; then
    scheme="${BASH_REMATCH[1]}"
    host="${BASH_REMATCH[2]}"
    port="${BASH_REMATCH[3]}"
    rest="${BASH_REMATCH[4]}"
  else
    echo "${raw}"
    return 0
  fi

  if [[ "${host}" == "127.0.0.1" || "${host}" == "localhost" ]]; then
    if ! timeout 1 bash -c "</dev/tcp/127.0.0.1/${port}" 2>/dev/null; then
      local gw
      gw="$(get_wsl_host_gw)"
      if [[ -n "${gw}" ]] && timeout 2 bash -c "</dev/tcp/${gw}/${port}" 2>/dev/null; then
        echo "${scheme}://${gw}:${port}${rest}"
        return 0
      fi
    fi
  fi

  echo "${raw}"
}

# Export curl/wget proxy env vars for WSL2-side downloads if UPSTREAM_PROXY is set
export_wsl_proxy_env() {
  local resolved
  resolved="$(resolve_upstream_proxy)"
  if [[ -n "${resolved}" ]]; then
    # curl prefers socks5h:// for DNS resolution on proxy side
    local curl_proxy="${resolved/#socks5:\/\//socks5h://}"
    export http_proxy="${curl_proxy}"
    export https_proxy="${curl_proxy}"
    export HTTP_PROXY="${curl_proxy}"
    export HTTPS_PROXY="${curl_proxy}"
    export no_proxy="localhost,127.0.0.1,${VM_SUBNET},${POD_CIDR},${SVC_CIDR}"
    export NO_PROXY="${no_proxy}"
  fi
}

virsh_cmd() {
  virsh -c qemu:///system "$@"
}
