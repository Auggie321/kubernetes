#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_config

log_info "Running environment pre-flight checks (read-only)..."
failures=0

# 1. KVM device
if [[ -e /dev/kvm ]]; then
  if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    log_info "KVM device /dev/kvm is present and accessible."
  else
    log_warn "/dev/kvm exists but current user ($(whoami)) lacks rw permission. Add user to 'kvm' group or run with libvirt group."
  fi
else
  log_error "/dev/kvm not found! Enable nestedVirtualization=true in %UserProfile%\\.wslconfig and restart WSL."
  failures=$((failures + 1))
fi

# 2. Required binaries
for cmd in virsh virt-install qemu-img cloud-localds python3 openssl curl jq ssh-keygen; do
  if command -v "${cmd}" >/dev/null 2>&1; then
    log_info "Found command: ${cmd}"
  else
    log_error "Missing command: ${cmd}"
    failures=$((failures + 1))
  fi
done

# 3. libvirtd status
if virsh_cmd version >/dev/null 2>&1; then
  log_info "libvirtd (qemu:///system) is reachable."
else
  log_error "Cannot connect to libvirtd (qemu:///system). Ensure libvirtd is running and user is in 'libvirt' group."
  failures=$((failures + 1))
fi

# 4. Memory check
total_mem_mb="$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)"
if [[ "${CLUSTER_MODE}" == "allinone" ]]; then
  req_mem_mb=$(( AIO_MEM_MB ))
else
  req_mem_mb=$(( CP_MEM_MB + WK_MEM_MB + WK_MEM_MB ))
fi
log_info "Cluster mode: ${CLUSTER_MODE}"
if (( total_mem_mb < req_mem_mb )); then
  log_warn "WSL2 RAM (${total_mem_mb} MB) is slightly below sum of VM allocations (${req_mem_mb} MB). KVM lazy allocation + swap will handle light workloads, or raise memory in %UserProfile%\\.wslconfig."
else
  log_info "WSL2 RAM: ${total_mem_mb} MB (VM total allocation: ${req_mem_mb} MB)."
fi

# 5. Disk space check (WSL2 ext4 + real Windows host drive hosting ext4.vhdx)
if [[ "${ROOT_DIR}" =~ ^/mnt/[a-zA-Z]/ ]]; then
  log_error "Project directory (${ROOT_DIR}) is on a Windows DrvFS mount (/mnt/...). Move it to WSL2 native ext4 (e.g. ~/wsl-kvm-k8s-lab) before running KVM."
  failures=$((failures + 1))
fi

min_disk_gb="${MIN_FREE_DISK_GB:-30}"
if [[ "${CLUSTER_MODE}" == "allinone" && -z "${MIN_FREE_DISK_GB:-}" ]]; then
  min_disk_gb=25
fi

avail_gb="$(df -BG "${ROOT_DIR}" | awk 'NR==2 {gsub("G","",$4); print $4}')"
log_info "WSL2 virtual disk available space on $(df -h "${ROOT_DIR}" | awk 'NR==2 {print $6}'): ${avail_gb} GB (thin-provisioned qcow2)."
if (( avail_gb < min_disk_gb )); then
  log_error "Insufficient WSL2 filesystem free space: ${avail_gb} GB available, requires at least ${min_disk_gb} GB."
  failures=$((failures + 1))
fi

# Detect real physical Windows drive backing current WSL2 distro's ext4.vhdx
if [[ -n "${WSL_DISTRO_NAME:-}" ]] && command -v reg.exe >/dev/null 2>&1; then
  wsl_base_path="$(
    reg.exe query 'HKCU\Software\Microsoft\Windows\CurrentVersion\Lxss' /s 2>/dev/null \
    | tr -d '\r' \
    | awk -v target="${WSL_DISTRO_NAME}" '
        /^HKEY_/ { in_key=1; dist=""; base="" }
        /DistributionName[[:space:]]+REG_SZ/ { dist=$NF }
        /BasePath[[:space:]]+REG_SZ/ { sub(/^.*REG_SZ[[:space:]]+/, ""); base=$0 }
        dist == target && base != "" { print base; exit }
      '
  )"
  if [[ -n "${wsl_base_path}" ]]; then
    win_drv="$(echo "${wsl_base_path}" | sed -E 's|^(\\\\\?\\)?([A-Za-z]):.*|\2|' | tr '[:upper:]' '[:lower:]')"
    if [[ -n "${win_drv}" && -d "/mnt/${win_drv}" ]]; then
      win_avail_gb="$(df -BG "/mnt/${win_drv}" | awk 'NR==2 {gsub("G","",$4); print $4}')"
      log_info "Windows physical drive backing WSL2 (${WSL_DISTRO_NAME} -> ${wsl_base_path}): ${win_drv^^}: has ${win_avail_gb} GB free (min required: ${min_disk_gb} GB)."
      if [[ "${win_drv}" == "c" ]]; then
        log_warn "WSL2 virtual disk (ext4.vhdx) is currently stored on Windows C: drive. Consider migrating WSL2 to D: drive if C: space is tight."
      fi
      if (( win_avail_gb < min_disk_gb )); then
        log_error "Insufficient physical space on Windows ${win_drv^^}: drive (${win_avail_gb} GB free < ${min_disk_gb} GB required)!"
        log_error "Free up space on ${win_drv^^}: or migrate WSL2 storage to another drive (e.g. D:) before deploying."
        failures=$((failures + 1))
      fi
    fi
  fi
fi

# 6. Optional upstream proxy check
if [[ -n "${UPSTREAM_PROXY:-}" ]]; then
  resolved="$(resolve_upstream_proxy)"
  log_info "UPSTREAM_PROXY configured: ${UPSTREAM_PROXY} -> resolved: ${resolved}"
  export_wsl_proxy_env
  if latest_ver="$(curl -fsSL --max-time 8 https://dl.k8s.io/release/stable.txt 2>/dev/null)"; then
    log_info "Proxy connectivity OK (latest K8s stable: ${latest_ver})."
  else
    log_error "Proxy connectivity check failed via ${resolved}."
    failures=$((failures + 1))
  fi
else
  log_info "UPSTREAM_PROXY is empty (direct internet mode)."
  if latest_ver="$(curl -fsSL --max-time 8 https://dl.k8s.io/release/stable.txt 2>/dev/null)"; then
    log_info "Direct internet connectivity OK (latest K8s stable: ${latest_ver})."
  else
    log_warn "Could not reach dl.k8s.io directly. If you are behind a firewall, set UPSTREAM_PROXY in config.env."
  fi
fi

if (( failures > 0 )); then
  log_error "Doctor found ${failures} blocking issue(s)."
  exit 1
fi

log_info "All pre-flight checks passed!"
