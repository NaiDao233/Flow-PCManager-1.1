@echo off
chcp 65001 >nul
powershell -NoProfile -Command "Start-Process powershell -Verb RunAs -Wait -ArgumentList '-NoProfile -Command \"New-NetFirewallRule -DisplayName HwPcMod-Probe-UDP5684 -Direction Inbound -Action Allow -Protocol UDP -LocalPort 5684 -Profile Any -ErrorAction SilentlyContinue; New-NetFirewallRule -DisplayName HwPcMod-Probe-TCP5684 -Direction Inbound -Action Allow -Protocol TCP -LocalPort 5684 -Profile Any -ErrorAction SilentlyContinue; Write-Host OK\"'"
echo 5684 防火墙已放行（UDP + TCP，所有网络配置）！
pause
