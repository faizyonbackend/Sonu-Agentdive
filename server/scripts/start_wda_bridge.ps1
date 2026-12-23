param(
    [string]$WdaBundleId = "com.facebook.WebDriverAgentRunner.xctrunner"
)

$ErrorActionPreference = "Stop"

Write-Host "=== Sonu iOS 26.2 WDA Bridge (Windows) ===" -ForegroundColor Cyan
Write-Host "Make sure:" -ForegroundColor Yellow
Write-Host " 1. iPhone 13 is plugged in via USB (or Wi-Fi sync) and unlocked with Developer Mode ON."
Write-Host " 2. WebDriverAgentRunner.ipa is sideloaded on iPhone 13 and trusted."
Write-Host " 3. For iOS 17-26.2, run an Admin PowerShell for: python -m pymobiledevice3 remote tunneld"
Write-Host ""

Write-Host "[1/3] Auto-mounting Developer Disk Image..." -ForegroundColor Cyan
python -m pymobiledevice3 mounter auto-mount

Write-Host "[2/3] Forwarding iPhone port 8100 -> localhost:8100 (background job)..." -ForegroundColor Cyan
Start-Process -FilePath "python" -ArgumentList "-m pymobiledevice3 usbmux forward 8100 8100" -WindowStyle Minimized

Write-Host "[3/3] Launching WebDriverAgentRunner ($WdaBundleId)..." -ForegroundColor Cyan
Write-Host "      If your Sideloadly bundle ID is different, pass: -WdaBundleId <your.bundle.id.xctrunner>" -ForegroundColor DarkGray
python -m pymobiledevice3 developer dvt xcuitest $WdaBundleId
