#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_config

PLAYBOOK="${1:-site.yml}"
VENV_DIR="${RUNTIME_DIR}/venv"
SSH_KEY="${SSH_DIR}/id_ed25519"

export_wsl_proxy_env

# 1. Resolve K8S_VERSION="latest" -> minor version (e.g., "1.37")
resolve_k8s_minor() {
  local raw="${K8S_VERSION:-latest}"
  raw="${raw#v}"
  if [[ "${raw}" == "latest" ]]; then
    local full
    full="$(curl -fsSL --retry 3 https://dl.k8s.io/release/stable.txt)"
    full="${full#v}"
    echo "${full%.*}"
  else
    # Accept "1.37" or "1.37.4" -> "1.37"
    echo "${raw}" | awk -F. '{print $1"."$2}'
  fi
}

K8S_MINOR="$(resolve_k8s_minor)"
log_info "Target Kubernetes minor release: v${K8S_MINOR} (from K8S_VERSION=${K8S_VERSION})"

# 2. Ensure isolated Ansible venv
if [[ ! -x "${VENV_DIR}/bin/ansible-playbook" ]]; then
  log_info "Creating isolated Python venv for Ansible in .runtime/venv..."
  python3 -m venv "${VENV_DIR}"
  "${VENV_DIR}/bin/pip" install --quiet --upgrade pip
  "${VENV_DIR}/bin/pip" install --quiet "ansible-core>=2.17,<2.20"
fi

# 3. Ensure kubectl & helm in .runtime/bin (preferring offline_pack/tools/ cache)
if [[ ! -x "${BIN_DIR}/kubectl" ]]; then
  if [[ -x "${OFFLINE_TOOLS_DIR}/kubectl-v${K8S_MINOR}" ]]; then
    log_info "Using offline_pack kubectl-v${K8S_MINOR}..."
    cp "${OFFLINE_TOOLS_DIR}/kubectl-v${K8S_MINOR}" "${BIN_DIR}/kubectl"
  else
    local_k8s_full="$(curl -fsSL --retry 3 "https://dl.k8s.io/release/stable-${K8S_MINOR}.txt")"
    log_info "Downloading kubectl ${local_k8s_full} to offline_pack/tools/..."
    curl -fsSL --retry 3 -o "${OFFLINE_TOOLS_DIR}/kubectl-v${K8S_MINOR}" "https://dl.k8s.io/release/${local_k8s_full}/bin/linux/amd64/kubectl"
    chmod +x "${OFFLINE_TOOLS_DIR}/kubectl-v${K8S_MINOR}"
    cp "${OFFLINE_TOOLS_DIR}/kubectl-v${K8S_MINOR}" "${BIN_DIR}/kubectl"
  fi
  chmod +x "${BIN_DIR}/kubectl"
fi

# Resolve and install requested Helm version ("4" default | "3" | exact tag like "v3.17.3")
ensure_helm() {
  local req="${HELM_VERSION:-4}"
  local cache_name=""
  local helm_tag=""

  case "${req}" in
    4|v4)
      cache_name="helm-v4"
      if [[ ! -x "${OFFLINE_TOOLS_DIR}/${cache_name}" ]]; then
        if [[ -x "${OFFLINE_TOOLS_DIR}/helm" ]] && "${OFFLINE_TOOLS_DIR}/helm" version --short 2>/dev/null | grep -q '^v4\.'; then
          cp "${OFFLINE_TOOLS_DIR}/helm" "${OFFLINE_TOOLS_DIR}/${cache_name}"
        else
          helm_tag="$(curl -fsSL --retry 3 'https://api.github.com/repos/helm/helm/releases?per_page=30' | jq -r '[.[] | select(.prerelease==false and (.tag_name | startswith("v4.")))][0].tag_name')"
        fi
      fi
      ;;
    3|v3)
      cache_name="helm-v3"
      if [[ ! -x "${OFFLINE_TOOLS_DIR}/${cache_name}" ]]; then
        helm_tag="$(curl -fsSL --retry 3 'https://api.github.com/repos/helm/helm/releases?per_page=50' | jq -r '[.[] | select(.prerelease==false and (.tag_name | startswith("v3.")))][0].tag_name')"
      fi
      ;;
    *)
      helm_tag="v${req#v}"
      cache_name="helm-${helm_tag}"
      ;;
  esac

  if [[ ! -x "${OFFLINE_TOOLS_DIR}/${cache_name}" ]]; then
    if [[ -z "${helm_tag}" || "${helm_tag}" == "null" ]]; then
      log_error "Failed to resolve Helm release tag for HELM_VERSION=${req}."
      exit 1
    fi
    log_info "Downloading Helm ${helm_tag} to offline_pack/tools/${cache_name}..."
    curl -fsSL --retry 3 -o "${CACHE_DIR}/helm.tar.gz" "https://get.helm.sh/helm-${helm_tag}-linux-amd64.tar.gz"
    tar -xzf "${CACHE_DIR}/helm.tar.gz" -C "${CACHE_DIR}" linux-amd64/helm
    mv "${CACHE_DIR}/linux-amd64/helm" "${OFFLINE_TOOLS_DIR}/${cache_name}"
    rm -rf "${CACHE_DIR}/linux-amd64" "${CACHE_DIR}/helm.tar.gz"
    chmod +x "${OFFLINE_TOOLS_DIR}/${cache_name}"
  else
    log_info "Using offline_pack ${cache_name}..."
  fi

  cp -f "${OFFLINE_TOOLS_DIR}/${cache_name}" "${BIN_DIR}/helm"
  chmod +x "${BIN_DIR}/helm"
  log_info "Active Helm: $("${BIN_DIR}/helm" version --short 2>/dev/null || "${BIN_DIR}/helm" version)"
}

ensure_helm

# 4. Generate dynamic Ansible inventory
INVENTORY_FILE="${RUNTIME_DIR}/inventory.ini"
if [[ "${CLUSTER_MODE}" == "allinone" ]]; then
  ACTIVE_CP_NAME="${AIO_NAME}"
  ACTIVE_CP_IP="${AIO_IP}"
  cat > "${INVENTORY_FILE}" <<EOF
[control_plane]
${AIO_NAME} ansible_host=${AIO_IP}

[workers]

[k8s_cluster:children]
control_plane
workers

[k8s_cluster:vars]
ansible_user=${VM_SSH_USER}
ansible_ssh_private_key_file=${SSH_KEY}
ansible_ssh_common_args='-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null'
ansible_python_interpreter=/usr/bin/python3
EOF
else
  ACTIVE_CP_NAME="${CP_NAME}"
  ACTIVE_CP_IP="${CP_IP}"
  cat > "${INVENTORY_FILE}" <<EOF
[control_plane]
${CP_NAME} ansible_host=${CP_IP}

[workers]
${WK1_NAME} ansible_host=${WK1_IP}
${WK2_NAME} ansible_host=${WK2_IP}

[k8s_cluster:children]
control_plane
workers

[k8s_cluster:vars]
ansible_user=${VM_SSH_USER}
ansible_ssh_private_key_file=${SSH_KEY}
ansible_ssh_common_args='-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null'
ansible_python_interpreter=/usr/bin/python3
EOF
fi

# 5. Generate dynamic extra-vars
VM_PROXY_URL=""
if [[ -n "${UPSTREAM_PROXY:-}" ]]; then
  VM_PROXY_URL="http://${VM_GATEWAY}:${PROXY_BRIDGE_PORT}"
fi

EXTRA_VARS="${RUNTIME_DIR}/extra-vars.yml"
cat > "${EXTRA_VARS}" <<EOF
---
cluster_mode: "${CLUSTER_MODE}"
k8s_minor_version: "${K8S_MINOR}"
cert_validity_days: ${CERT_VALIDITY_DAYS}
cni_plugin: "${CNI_PLUGIN}"
storage_backend: "${STORAGE_BACKEND}"
enable_envoy_gateway: ${ENABLE_ENVOY_GATEWAY}
enable_metrics_server: ${ENABLE_METRICS_SERVER}
enable_hubble: ${ENABLE_HUBBLE}
external_nfs_server: "${EXTERNAL_NFS_SERVER:-}"
external_nfs_path: "${EXTERNAL_NFS_PATH:-}"
vm_subnet: "${VM_SUBNET}"
vm_gateway: "${VM_GATEWAY}"
cp_name: "${ACTIVE_CP_NAME}"
cp_ip: "${ACTIVE_CP_IP}"
wk1_name: "${WK1_NAME}"
wk1_ip: "${WK1_IP}"
wk2_name: "${WK2_NAME}"
wk2_ip: "${WK2_IP}"
lb_ip_start: "${LB_IP_START}"
lb_ip_end: "${LB_IP_END}"
pod_cidr: "${POD_CIDR}"
svc_cidr: "${SVC_CIDR}"
vm_proxy_url: "${VM_PROXY_URL}"
no_proxy_list: "localhost,127.0.0.1,${VM_SUBNET},${POD_CIDR},${SVC_CIDR},${ACTIVE_CP_IP},${WK1_IP},${WK2_IP},.svc,.cluster.local"
local_runtime_dir: "${RUNTIME_DIR}"
local_bin_dir: "${BIN_DIR}"
offline_containers_dir: "${OFFLINE_CONTAINERS_DIR}"
EOF

log_info "Running Ansible playbook: ansible/playbooks/${PLAYBOOK}..."
export PATH="${BIN_DIR}:${VENV_DIR}/bin:${PATH}"
export ANSIBLE_CONFIG="${ROOT_DIR}/ansible/ansible.cfg"

"${VENV_DIR}/bin/ansible-playbook" \
  -i "${INVENTORY_FILE}" \
  -e "@${ROOT_DIR}/versions.yml" \
  -e "@${EXTRA_VARS}" \
  "${ROOT_DIR}/ansible/playbooks/${PLAYBOOK}"
