#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Cleanly removes the temporary Windows route to the WSL2 KVM subnet.
#>
param(
    [string]$Subnet = "192.168.240.0"
)

route delete $Subnet 2>$null | Out-Null
Write-Host "[OK]   Removed temporary route for $Subnet." -ForegroundColor Green
