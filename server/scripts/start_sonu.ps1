$ErrorActionPreference = "Stop"
Set-Location (Split-Path -Parent $PSScriptRoot)

Write-Host "=== Sonu Local Agent Launcher ===" -ForegroundColor Cyan

# 1. Check Ollama
$ollamaOk = $false
try {
    $resp = Invoke-RestMethod -Uri "http://127.0.0.1:11434/api/tags" -TimeoutSec 2
    $ollamaOk = $true
    Write-Host "[OK] Ollama is running." -ForegroundColor Green
} catch {
    Write-Host "[WARN] Ollama not detected at http://127.0.0.1:11434." -ForegroundColor Yellow
    Write-Host "       Install Ollama for Windows and run: ollama pull qwen2.5:3b" -ForegroundColor Yellow
}

# 2. Activate or create venv if present
if (Test-Path ".\.venv\Scripts\Activate.ps1") {
    . .\.venv\Scripts\Activate.ps1
}

# 3. Print LAN IP for iPhone app Settings
$lanIp = (Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.InterfaceAlias -notmatch "Loopback|vEthernet" -and $_.IPAddress -notlike "169.254.*" } |
    Select-Object -First 1 -ExpandProperty IPAddress)

if ($lanIp) {
    Write-Host "[INFO] Put this URL inside Sonu iPhone App Settings:" -ForegroundColor Cyan
    Write-Host "       http://${lanIp}:8765" -ForegroundColor White
}

python main.py
