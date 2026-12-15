#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Adds a TEMPORARY (non-persistent) Windows route to the WSL2 KVM subnet (192.168.240.0/24)
  so Windows can directly ping/SSH KVM VMs and access Envoy Gateway / LoadBalancer VIPs.
  Zero permanent host pollution: route disappears on reboot or via win-disconnect.ps1.
#>
param(
    [string]$Distro = "Ubuntu-24.04",
    [string]$Subnet = "192.168.240.0",
    [string]$Mask   = "255.255.255.0",
    [string]$Bridge = "k8sbr0"
)

$ErrorActionPreference = "Stop"

$wslIp = (wsl -d $Distro -- bash -lc "ip -4 addr show eth0 | awk '/inet / {print \$2}' | cut -d/ -f1").Trim()
if (-not $wslIp) {
    throw "Could not detect WSL2 eth0 IP for distro '$Distro'. Ensure WSL2 is running in NAT mode."
}

Write-Host "[INFO] Detected WSL2 ($Distro) eth0 IP: $wslIp" -ForegroundColor Green

# Ensure WSL2 iptables FORWARD allows host -> k8sbr0 traffic (temporary, in-memory)
wsl -d $Distro -u root -- bash -c "iptables -C FORWARD -i eth0 -o $Bridge -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i eth0 -o $Bridge -j ACCEPT; iptables -C FORWARD -i $Bridge -o eth0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i $Bridge -o eth0 -j ACCEPT"

# Remove stale route if present, then add TEMPORARY (no -p) route
route delete $Subnet 2>$null | Out-Null
route add $Subnet mask $Mask $wslIp | Out-Null

$wslUser = (wsl -d $Distro -- whoami 2>$null).Trim()
if (-not $wslUser) { $wslUser = "<your-wsl-user>" }

Write-Host "[OK]   Temporary route added: $Subnet/$Mask -> $wslIp (not persisted across reboots)" -ForegroundColor Cyan
Write-Host ""
Write-Host "You can now directly access your KVM VMs and LoadBalancer VIPs from Windows:" -ForegroundColor White
Write-Host "  ping 192.168.240.11"
Write-Host "  `$env:KUBECONFIG='\\wsl.localhost\$Distro\home\$wslUser\kubernetes\wsl-kvm-k8s-lab\.runtime\kubeconfig'"
Write-Host "  kubectl get nodes -o wide"
Write-Host ""
Write-Host "To remove the route cleanly at any time, run: .\scripts\win-disconnect.ps1" -ForegroundColor Yellow
