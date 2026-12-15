#!/usr/bin/env bash
# Manages offline_pack/ artifacts for fast cluster rebuilds after `make destroy`.
# All payloads under offline_pack/{images,tools,containers,packages}/ are gitignored.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_config

ACTION="${1:-status}"
SSH_KEY="${SSH_DIR}/id_ed25519"

ssh_node() {
  local ip="$1"
  shift
  ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i "${SSH_KEY}" "${VM_SSH_USER}@${ip}" "$@"
}

cmd_export() {
  log_info "Syncing local tools into offline_pack/tools/..."
  if [[ -x "${BIN_DIR}/helm" ]]; then
    local hmaj
    hmaj="$("${BIN_DIR}/helm" version --short 2>/dev/null | sed -E 's/^v([0-9]+)\..*/\1/' || true)"
    cp -f "${BIN_DIR}/helm" "${OFFLINE_TOOLS_DIR}/helm-v${hmaj:-4}"
  fi
  if [[ -x "${BIN_DIR}/kubectl" ]]; then
    local kver
    kver="$("${BIN_DIR}/kubectl" version --client -o json 2>/dev/null | jq -r '.clientVersion.minor' || true)"
    local kmaj
    kmaj="$("${BIN_DIR}/kubectl" version --client -o json 2>/dev/null | jq -r '.clientVersion.major' || true)"
    if [[ -n "${kmaj}" && -n "${kver}" ]]; then
      cp -f "${BIN_DIR}/kubectl" "${OFFLINE_TOOLS_DIR}/kubectl-v${kmaj}.${kver}"
    fi
  fi

  if [[ ! -f "${SSH_KEY}" ]]; then
    log_warn "No active cluster SSH key found (.runtime/ssh/id_ed25519). Skipping container image export."
    return 0
  fi

  local arch
  arch="$(uname -m)"
  case "${arch}" in
    x86_64)  arch="amd64" ;;
    aarch64) arch="arm64" ;;
  esac

  export_node_images() {
    local ip="$1"
    local out_tar="$2"
    local arch="$3"
    log_info "Exporting container images from ${ip} -> ${out_tar}..."
    ssh_node "${ip}" "sudo bash -s" "${arch}" > "${out_tar}" <<'EOS'
      set -euo pipefail
      ARCH="$1"
      VALID_IMGS=()
      while IFS= read -r img; do
        [[ -z "${img}" ]] && continue
        if ctr -n k8s.io images export --platform "linux/${ARCH}" /dev/null "${img}" >/dev/null 2>&1; then
          VALID_IMGS+=("${img}")
        else
          echo "[WARN] Skipping incomplete/attestation image: ${img}" >&2
        fi
      done < <(ctr -n k8s.io images ls -q | grep -v '@sha256:' | sort -u)
      if (( ${#VALID_IMGS[@]} > 0 )); then
        echo "[INFO] Exporting ${#VALID_IMGS[@]} images..." >&2
        ctr -n k8s.io images export --platform "linux/${ARCH}" - "${VALID_IMGS[@]}"
      fi
EOS
    if [[ ! -s "${out_tar}" ]]; then
      rm -f "${out_tar}"
    fi
  }

  export_node_images "${CP_IP}" "${OFFLINE_CONTAINERS_DIR}/cp-images.tar" "${arch}"
  if [[ "${CLUSTER_MODE:-multi}" != "allinone" ]]; then
    export_node_images "${WK1_IP}" "${OFFLINE_CONTAINERS_DIR}/worker-images.tar" "${arch}"
  fi

  log_info "Offline pack export complete!"
  cmd_status
}

cmd_status() {
  log_info "=== offline_pack/ Inventory (all payloads are gitignored) ==="
  for sub in images tools containers packages; do
    echo "--- offline_pack/${sub}/ ---"
    ls -lh "${OFFLINE_DIR}/${sub}/" | grep -v '^total' || true
  done
  echo ""
  du -sh "${OFFLINE_DIR}" 2>/dev/null || true
}

case "${ACTION}" in
  export) cmd_export ;;
  status) cmd_status ;;
  *) log_error "Usage: $0 {export|status}"; exit 1 ;;
esac
