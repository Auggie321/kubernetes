#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_config

ACTION="${1:-status}"
PID_FILE="${RUNTIME_DIR}/gost.pid"
LOG_FILE="${RUNTIME_DIR}/gost.log"
GOST_BIN="${OFFLINE_TOOLS_DIR}/gost"

ensure_gost() {
  if [[ -x "${GOST_BIN}" ]]; then
    return 0
  fi
  if [[ -x "${CACHE_DIR}/gost" ]]; then
    mv "${CACHE_DIR}/gost" "${GOST_BIN}"
    return 0
  fi
  export_wsl_proxy_env
  local ver
  ver="$(awk -F'"' '/^gost_version:/ {print $2}' "${ROOT_DIR}/versions.yml")"
  ver="${ver:-3.0.0}"
  local arch
  arch="$(uname -m)"
  case "${arch}" in
    x86_64)  arch="amd64" ;;
    aarch64) arch="arm64" ;;
    *) log_error "Unsupported arch for gost: ${arch}"; exit 1 ;;
  esac

  local url="https://github.com/go-gost/gost/releases/download/v${ver}/gost_${ver}_linux_${arch}.tar.gz"
  log_info "Downloading gost v${ver} (${arch}) to offline_pack/tools/..."
  local tmp_tgz="${CACHE_DIR}/gost.tar.gz"
  curl -fsSL --retry 3 -o "${tmp_tgz}" "${url}"
  tar -xzf "${tmp_tgz}" -C "${OFFLINE_TOOLS_DIR}" gost
  chmod +x "${GOST_BIN}"
  rm -f "${tmp_tgz}"
}

start_bridge() {
  if [[ -z "${UPSTREAM_PROXY:-}" ]]; then
    log_info "UPSTREAM_PROXY is empty; skipping proxy bridge (direct mode)."
    return 0
  fi

  if [[ -f "${PID_FILE}" ]] && kill -0 "$(cat "${PID_FILE}")" 2>/dev/null; then
    log_info "Proxy bridge already running (PID $(cat "${PID_FILE}")) on ${VM_GATEWAY}:${PROXY_BRIDGE_PORT}."
    return 0
  fi

  if ! ip -4 addr show dev "${LIBVIRT_BRIDGE}" 2>/dev/null | grep -q "${VM_GATEWAY}"; then
    log_error "Bridge ${LIBVIRT_BRIDGE} (${VM_GATEWAY}) is not up yet. Run 'make vms-up' first."
    exit 1
  fi

  local resolved
  resolved="$(resolve_upstream_proxy)"
  ensure_gost

  log_info "Starting gost proxy bridge: http/socks5://${VM_GATEWAY}:${PROXY_BRIDGE_PORT} -> ${resolved}"
  nohup "${GOST_BIN}" -L "auto://${VM_GATEWAY}:${PROXY_BRIDGE_PORT}" -F "${resolved}" >"${LOG_FILE}" 2>&1 &
  echo $! > "${PID_FILE}"
  sleep 1

  if kill -0 "$(cat "${PID_FILE}")" 2>/dev/null; then
    log_info "Proxy bridge started successfully (PID $(cat "${PID_FILE}"))."
  else
    log_error "Proxy bridge failed to start. Check ${LOG_FILE}:"
    cat "${LOG_FILE}" >&2
    exit 1
  fi
}

stop_bridge() {
  if [[ -f "${PID_FILE}" ]]; then
    local pid
    pid="$(cat "${PID_FILE}")"
    if kill -0 "${pid}" 2>/dev/null; then
      kill "${pid}" || true
      log_info "Stopped proxy bridge (PID ${pid})."
    fi
    rm -f "${PID_FILE}"
  fi
}

status_bridge() {
  if [[ -z "${UPSTREAM_PROXY:-}" ]]; then
    log_info "Proxy mode: DIRECT (UPSTREAM_PROXY is empty)"
  elif [[ -f "${PID_FILE}" ]] && kill -0 "$(cat "${PID_FILE}")" 2>/dev/null; then
    log_info "Proxy bridge: RUNNING (PID $(cat "${PID_FILE}"), listen ${VM_GATEWAY}:${PROXY_BRIDGE_PORT})"
  else
    log_warn "Proxy bridge: STOPPED (configured UPSTREAM_PROXY=${UPSTREAM_PROXY})"
  fi
}

case "${ACTION}" in
  start)  start_bridge ;;
  stop)   stop_bridge ;;
  status) status_bridge ;;
  *) log_error "Usage: $0 {start|stop|status}"; exit 1 ;;
esac
