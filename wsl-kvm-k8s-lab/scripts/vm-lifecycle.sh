#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_config

ACTION="${1:-status}"
ARG="${2:-}"

BASE_IMG="${OFFLINE_IMAGES_DIR}/debian-13-genericcloud-amd64.qcow2"
LEGACY_BASE_IMG="${CACHE_DIR}/debian-13-genericcloud-amd64.qcow2"
SSH_KEY="${SSH_DIR}/id_ed25519"

declare -A NODE_IP=(
  ["${CP_NAME}"]="${CP_IP}"
  ["${WK1_NAME}"]="${WK1_IP}"
  ["${WK2_NAME}"]="${WK2_IP}"
  ["${AIO_NAME}"]="${AIO_IP}"
)
declare -A NODE_MAC=(
  ["${CP_NAME}"]="52:54:00:24:00:11"
  ["${WK1_NAME}"]="52:54:00:24:00:21"
  ["${WK2_NAME}"]="52:54:00:24:00:22"
  ["${AIO_NAME}"]="52:54:00:24:00:11"
)
declare -A NODE_CPU=(
  ["${CP_NAME}"]="${CP_CPU}"
  ["${WK1_NAME}"]="${WK_CPU}"
  ["${WK2_NAME}"]="${WK_CPU}"
  ["${AIO_NAME}"]="${AIO_CPU}"
)
declare -A NODE_MEM=(
  ["${CP_NAME}"]="${CP_MEM_MB}"
  ["${WK1_NAME}"]="${WK_MEM_MB}"
  ["${WK2_NAME}"]="${WK_MEM_MB}"
  ["${AIO_NAME}"]="${AIO_MEM_MB}"
)
declare -A NODE_DISK=(
  ["${CP_NAME}"]="${CP_DISK_GB}"
  ["${WK1_NAME}"]="${WK_DISK_GB}"
  ["${WK2_NAME}"]="${WK_DISK_GB}"
  ["${AIO_NAME}"]="${AIO_DISK_GB}"
)
if [[ "${CLUSTER_MODE}" == "allinone" ]]; then
  ALL_NODES=("${AIO_NAME}")
else
  ALL_NODES=("${CP_NAME}" "${WK1_NAME}" "${WK2_NAME}")
fi
KNOWN_DESTROY_NODES=("${CP_NAME}" "${WK1_NAME}" "${WK2_NAME}" "${AIO_NAME}")

ensure_ssh_key() {
  if [[ ! -f "${SSH_KEY}" ]]; then
    log_info "Generating temporary ed25519 SSH keypair in .runtime/ssh/..."
    ssh-keygen -t ed25519 -N "" -C "k8s-lab-ephemeral" -f "${SSH_KEY}" >/dev/null
    chmod 600 "${SSH_KEY}"
  fi
}

ensure_base_image() {
  if [[ -f "${BASE_IMG}" ]]; then
    log_info "Using offline_pack Debian 13 base image: ${BASE_IMG}"
    return 0
  fi
  if [[ -f "${LEGACY_BASE_IMG}" ]]; then
    log_info "Migrating cached Debian 13 image to offline_pack/images/..."
    mv "${LEGACY_BASE_IMG}" "${BASE_IMG}"
    chmod 644 "${BASE_IMG}"
    return 0
  fi
  export_wsl_proxy_env
  log_info "Downloading Debian 13 (Trixie) genericcloud image into offline_pack/images/..."
  local tmp_img="${BASE_IMG}.part"
  curl -fL --retry 3 --progress-bar -o "${tmp_img}" "${DEBIAN_IMAGE_URL}"

  if [[ -n "${DEBIAN_SHA512_URL:-}" ]]; then
    log_info "Verifying SHA512 checksum..."
    local expected actual
    expected="$(curl -fsSL "${DEBIAN_SHA512_URL}" | awk '/debian-13-genericcloud-amd64\.qcow2$/ {print $1; exit}')"
    if [[ -n "${expected}" ]]; then
      actual="$(sha512sum "${tmp_img}" | awk '{print $1}')"
      if [[ "${expected}" != "${actual}" ]]; then
        log_error "SHA512 mismatch! Expected ${expected}, got ${actual}."
        rm -f "${tmp_img}"
        exit 1
      fi
      log_info "SHA512 checksum verified."
    else
      log_warn "Could not parse SHA512 entry; skipping checksum check."
    fi
  fi

  mv "${tmp_img}" "${BASE_IMG}"
  chmod 644 "${BASE_IMG}"
}

ensure_network() {
  local net_xml="${RUNTIME_DIR}/${LIBVIRT_NET_NAME}.xml"
  cat > "${net_xml}" <<EOF
<network>
  <name>${LIBVIRT_NET_NAME}</name>
  <forward mode='nat'/>
  <bridge name='${LIBVIRT_BRIDGE}' stp='on' delay='0'/>
  <ip address='${VM_GATEWAY}' netmask='255.255.255.0'>
    <dhcp>
      <range start='192.168.240.100' end='192.168.240.150'/>
      <host mac='${NODE_MAC[${CP_NAME}]}' name='${CP_NAME}' ip='${CP_IP}'/>
      <host mac='${NODE_MAC[${WK1_NAME}]}' name='${WK1_NAME}' ip='${WK1_IP}'/>
      <host mac='${NODE_MAC[${WK2_NAME}]}' name='${WK2_NAME}' ip='${WK2_IP}'/>
    </dhcp>
  </ip>
</network>
EOF

  if ! virsh_cmd net-info "${LIBVIRT_NET_NAME}" >/dev/null 2>&1; then
    log_info "Defining isolated libvirt network ${LIBVIRT_NET_NAME} (${LIBVIRT_BRIDGE}, ${VM_SUBNET})..."
    virsh_cmd net-define "${net_xml}" >/dev/null
    virsh_cmd net-autostart "${LIBVIRT_NET_NAME}" >/dev/null
  fi

  if ! virsh_cmd net-list --name | grep -qx "${LIBVIRT_NET_NAME}"; then
    log_info "Starting libvirt network ${LIBVIRT_NET_NAME}..."
    virsh_cmd net-start "${LIBVIRT_NET_NAME}" >/dev/null
  fi
}

detect_os_variant() {
  if command -v osinfo-query >/dev/null 2>&1; then
    for v in debian13 debiantesting debian12 linux2022; do
      if osinfo-query os short-id="${v}" 2>/dev/null | grep -q "${v}"; then
        echo "${v}"
        return 0
      fi
    done
  fi
  echo "generic"
}

create_cloud_init_iso() {
  local node="$1"
  local ip="${NODE_IP[$node]}"
  local mac="${NODE_MAC[$node]}"
  local pubkey
  pubkey="$(cat "${SSH_KEY}.pub")"
  local ci_dir="${VM_DIR}/${node}-ci"
  mkdir -p "${ci_dir}"

  cat > "${ci_dir}/meta-data" <<EOF
instance-id: ${node}
local-hostname: ${node}
EOF

  cat > "${ci_dir}/user-data" <<EOF
#cloud-config
hostname: ${node}
fqdn: ${node}.lab.local
manage_etc_hosts: false
ssh_pwauth: false
disable_root: false
growpart:
  mode: auto
  devices: ['/']
  ignore_growroot_disabled: false
resize_rootfs: true
users:
  - name: ${VM_SSH_USER}
    groups: [sudo]
    shell: /bin/bash
    sudo: ['ALL=(ALL) NOPASSWD:ALL']
    ssh_authorized_keys:
      - ${pubkey}
EOF

  cat > "${ci_dir}/network-config" <<EOF
version: 2
ethernets:
  eth0:
    match:
      macaddress: "${mac}"
    set-name: eth0
    dhcp4: false
    addresses:
      - ${ip}/24
    routes:
      - to: default
        via: ${VM_GATEWAY}
    nameservers:
      addresses:
        - ${VM_GATEWAY}
        - 1.1.1.1
        - 8.8.8.8
EOF

  cloud-localds -N "${ci_dir}/network-config" "${VM_DIR}/${node}-seed.iso" "${ci_dir}/user-data" "${ci_dir}/meta-data"
  chmod 644 "${VM_DIR}/${node}-seed.iso"
}

create_vm() {
  local node="$1"
  if virsh_cmd dominfo "${node}" >/dev/null 2>&1; then
    local state
    state="$(virsh_cmd domstate "${node}" 2>/dev/null || true)"
    if [[ "${state}" != "running" ]]; then
      log_info "Starting existing VM ${node}..."
      virsh_cmd start "${node}" >/dev/null
    else
      log_info "VM ${node} is already running."
    fi
    return 0
  fi

  local disk="${VM_DIR}/${node}.qcow2"
  if [[ ! -f "${disk}" ]]; then
    log_info "Creating ${NODE_DISK[$node]}G CoW thin disk for ${node}..."
    qemu-img create -f qcow2 -F qcow2 -b "${BASE_IMG}" "${disk}" "${NODE_DISK[$node]}G" >/dev/null
    chmod 644 "${disk}"
  fi

  local extra_disk_args=()
  if [[ ("${node}" == "${CP_NAME}" || "${node}" == "${AIO_NAME}") && "${STORAGE_BACKEND}" == "nfs" && -z "${EXTERNAL_NFS_SERVER:-}" ]]; then
    local nfs_disk="${VM_DIR}/${node}-nfs-data.qcow2"
    if [[ ! -f "${nfs_disk}" ]]; then
      log_info "Creating ${NFS_DATA_DISK_GB}G thin NFS data disk for ${node}..."
      qemu-img create -f qcow2 "${nfs_disk}" "${NFS_DATA_DISK_GB}G" >/dev/null
      chmod 644 "${nfs_disk}"
    fi
    extra_disk_args=(--disk "path=${nfs_disk},format=qcow2,bus=virtio")
  fi

  create_cloud_init_iso "${node}"
  local os_var
  os_var="$(detect_os_variant)"

  # Ensure qemu/libvirt-qemu can traverse runtime & offline_pack dirs
  chmod o+x "${HOME}" "${ROOT_DIR}" "${CACHE_DIR}" "${OFFLINE_DIR}" "${OFFLINE_IMAGES_DIR}" "${RUNTIME_DIR}" "${VM_DIR}" 2>/dev/null || true

  log_info "Launching VM ${node} (${NODE_CPU[$node]} vCPU, ${NODE_MEM[$node]} MB RAM, ${NODE_DISK[$node]}G disk, IP ${NODE_IP[$node]})..."
  virt-install \
    --connect qemu:///system \
    --virt-type kvm \
    --machine pc \
    --name "${node}" \
    --vcpus "${NODE_CPU[$node]}" \
    --memory "${NODE_MEM[$node]}" \
    --cpu "${VM_CPU_MODEL:-qemu64}" \
    --disk "path=${disk},format=qcow2,bus=virtio" \
    "${extra_disk_args[@]}" \
    --disk "path=${VM_DIR}/${node}-seed.iso,device=cdrom" \
    --network "network=${LIBVIRT_NET_NAME},model=virtio,mac=${NODE_MAC[$node]}" \
    --os-variant "${os_var}" \
    --graphics none \
    --video vga \
    --console pty,target_type=serial \
    --import \
    --noautoconsole >/dev/null
}

wait_for_ssh() {
  local node="$1"
  local ip="${NODE_IP[$node]}"
  log_info "Waiting for SSH on ${node} (${ip})..."
  local tries=0
  until ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=3 -o BatchMode=yes \
    -i "${SSH_KEY}" "${VM_SSH_USER}@${ip}" "cloud-init status --wait >/dev/null 2>&1 || true; echo ok" 2>/dev/null | grep -q ok; do
    tries=$((tries + 1))
    if (( tries > 60 )); then
      log_error "Timed out waiting for SSH on ${node} (${ip})."
      exit 1
    fi
    sleep 2
  done
  local root_sz
  root_sz="$(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i "${SSH_KEY}" "${VM_SSH_USER}@${ip}" "df -h / | awk 'NR==2 {print \$2}'" 2>/dev/null)"
  log_info "${node} (${ip}) is ready! Root filesystem (/): ${root_sz}"
}

cmd_up() {
  ensure_ssh_key
  ensure_base_image
  ensure_network
  for node in "${ALL_NODES[@]}"; do
    create_vm "${node}"
  done
  for node in "${ALL_NODES[@]}"; do
    wait_for_ssh "${node}"
  done
}

cmd_status() {
  log_info "=== Libvirt VMs (mode=${CLUSTER_MODE}) ==="
  virsh_cmd list --all | grep -E "Name|---|${CP_NAME}|${WK1_NAME}|${WK2_NAME}|${AIO_NAME}" || true
  echo ""
  bash "${ROOT_DIR}/scripts/proxy-bridge.sh" status
  if [[ -f "${RUNTIME_DIR}/kubeconfig" && -x "${BIN_DIR}/kubectl" ]]; then
    echo ""
    log_info "=== Kubernetes Nodes ==="
    KUBECONFIG="${RUNTIME_DIR}/kubeconfig" "${BIN_DIR}/kubectl" get nodes -o wide || true
  fi
}

cmd_ssh() {
  local target="${ARG}"
  local ip=""
  if [[ "${CLUSTER_MODE}" == "allinone" && ( -z "${target}" || "${target}" == "cp01" || "${target}" == "aio" || "${target}" == "allinone" || "${target}" == "${AIO_NAME}" ) ]]; then
    ip="${AIO_IP}"
  else
    case "${target}" in
      cp01|"${CP_NAME}") ip="${CP_IP}" ;;
      wk01|"${WK1_NAME}") ip="${WK1_IP}" ;;
      wk02|"${WK2_NAME}") ip="${WK2_IP}" ;;
      aio|allinone|"${AIO_NAME}") ip="${AIO_IP}" ;;
      *) log_error "Unknown node '${target}'. Use: cp01 | wk01 | wk02 | allinone"; exit 1 ;;
    esac
  fi
  exec ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i "${SSH_KEY}" "${VM_SSH_USER}@${ip}"
}

cmd_halt() {
  for node in "${ALL_NODES[@]}"; do
    if virsh_cmd dominfo "${node}" >/dev/null 2>&1; then
      if [[ "$(virsh_cmd domstate "${node}")" == "running" ]]; then
        log_info "Shutting down ${node}..."
        virsh_cmd shutdown "${node}" >/dev/null || true
      fi
    fi
  done
  log_info "Shutdown signal sent to all VMs."
}

cmd_start() {
  ensure_network
  for node in "${ALL_NODES[@]}"; do
    if virsh_cmd dominfo "${node}" >/dev/null 2>&1; then
      if [[ "$(virsh_cmd domstate "${node}")" != "running" ]]; then
        log_info "Starting ${node}..."
        virsh_cmd start "${node}" >/dev/null
      fi
    fi
  done
  for node in "${ALL_NODES[@]}"; do
    wait_for_ssh "${node}"
  done
}

cmd_snapshot_save() {
  local snap="${ARG:-clean}"
  for node in "${ALL_NODES[@]}"; do
    log_info "Saving snapshot '${snap}' for ${node}..."
    virsh_cmd snapshot-create-as --domain "${node}" --name "${snap}" --description "k8s-lab snapshot ${snap}" --atomic >/dev/null
  done
  log_info "Snapshot '${snap}' saved for all 3 VMs."
}

cmd_snapshot_restore() {
  local snap="${ARG:-clean}"
  for node in "${ALL_NODES[@]}"; do
    log_info "Restoring snapshot '${snap}' for ${node}..."
    virsh_cmd snapshot-revert --domain "${node}" --snapshotname "${snap}" >/dev/null
  done
  for node in "${ALL_NODES[@]}"; do
    wait_for_ssh "${node}"
  done
  log_info "Snapshot '${snap}' restored for all 3 VMs."
}

cmd_snapshot_list() {
  for node in "${ALL_NODES[@]}"; do
    echo "=== ${node} ==="
    virsh_cmd snapshot-list "${node}" || true
  done
}

cmd_destroy() {
  for node in "${KNOWN_DESTROY_NODES[@]}"; do
    if virsh_cmd dominfo "${node}" >/dev/null 2>&1; then
      log_info "Destroying VM ${node}..."
      for snap in $(virsh_cmd snapshot-list --name "${node}" 2>/dev/null || true); do
        virsh_cmd snapshot-delete --domain "${node}" --snapshotname "${snap}" >/dev/null 2>&1 || true
      done
      virsh_cmd destroy "${node}" >/dev/null 2>&1 || true
      virsh_cmd undefine "${node}" --remove-all-storage >/dev/null 2>&1 || virsh_cmd undefine "${node}" >/dev/null 2>&1 || true
    fi
  done

  if virsh_cmd net-info "${LIBVIRT_NET_NAME}" >/dev/null 2>&1; then
    log_info "Removing libvirt network ${LIBVIRT_NET_NAME}..."
    virsh_cmd net-destroy "${LIBVIRT_NET_NAME}" >/dev/null 2>&1 || true
    virsh_cmd net-undefine "${LIBVIRT_NET_NAME}" >/dev/null 2>&1 || true
  fi

  rm -rf "${RUNTIME_DIR}"
  log_info "All VMs, disks, network, and .runtime/ cleaned up."
}

case "${ACTION}" in
  up)               cmd_up ;;
  status)           cmd_status ;;
  ssh)              cmd_ssh ;;
  halt)             cmd_halt ;;
  start)            cmd_start ;;
  snapshot-save)    cmd_snapshot_save ;;
  snapshot-restore) cmd_snapshot_restore ;;
  snapshot-list)    cmd_snapshot_list ;;
  destroy)          cmd_destroy ;;
  *) log_error "Unknown action: ${ACTION}"; exit 1 ;;
esac
