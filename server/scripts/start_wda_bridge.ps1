param(
    [string]$WdaBundleId = ""
)

$ErrorActionPreference = "Stop"
$ServerDir = Split-Path -Parent $PSScriptRoot
$Py = Join-Path $ServerDir ".venv\Scripts\python.exe"
if (-not (Test-Path $Py)) { $Py = "python" }

Write-Host "=== Sonu iOS 26.2 WDA Bridge (Windows) ===" -ForegroundColor Cyan

# Check USB device
$devices = & $Py -m pymobiledevice3 usbmux list
if ($devices.Trim() -eq "[]") {
    Write-Host "[ERROR] No iPhone detected over USB. Plug in iPhone 13, unlock it, and tap Trust." -ForegroundColor Red
    exit 1
}

# Auto-detect Sideloadly's WebDriverAgentRunner bundle ID if not passed
if ([string]::IsNullOrWhiteSpace($WdaBundleId)) {
    Write-Host "[1/4] Detecting WebDriverAgentRunner bundle ID on iPhone..." -ForegroundColor Cyan
    $appsJson = & $Py -m pymobiledevice3 apps list --type User
    $apps = $appsJson | ConvertFrom-Json
    $match = $apps.PSObject.Properties.Name | Where-Object { $_ -match "WebDriverAgentRunner" -or $_ -match "xctrunner" } | Select-Object -First 1
    if ($match) {
        $WdaBundleId = $match
        Write-Host "      Found: $WdaBundleId" -ForegroundColor Green
    } else {
        Write-Host "[ERROR] Could not find WebDriverAgentRunner on iPhone. Sideload WebDriverAgentRunner-unsigned.ipa first." -ForegroundColor Red
        exit 1
    }
}

Write-Host "[2/4] Mounting Developer Disk Image..." -ForegroundColor Cyan
& $Py -m pymobiledevice3 mounter auto-mount

Write-Host "[3/4] Forwarding port 8100 (0.0.0.0:8100 -> iPhone:8100)..." -ForegroundColor Cyan
Start-Process -FilePath $Py -ArgumentList "-m pymobiledevice3 usbmux forward --host 0.0.0.0 8100 8100" -WindowStyle Minimized

$lanIp = (Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.InterfaceAlias -notmatch "Loopback|vEthernet" -and $_.IPAddress -notlike "169.254.*" } |
    Select-Object -First 1 -ExpandProperty IPAddress)

Write-Host "[INFO] In Sonu Settings -> WDA URL, use http://127.0.0.1:8100 (or http://${lanIp}:8100)" -ForegroundColor Yellow
Write-Host "[4/4] Launching $WdaBundleId (keep this window open)..." -ForegroundColor Cyan
& $Py -m pymobiledevice3 developer dvt xcuitest $WdaBundleId
