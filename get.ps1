# Downloads the newest bay PC setup files and shows the preview. Changes no settings.
# Usage: iex (irm https://raw.githubusercontent.com/Managedgamer/bay-pc-setup/main/get.ps1)
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'   # much faster downloads on Windows PowerShell
    $folder = Join-Path $env:USERPROFILE ('Downloads\bay-pc-setup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $folder | Out-Null
    $zip = Join-Path $folder 'files.zip'
    Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/Managedgamer/bay-pc-setup/archive/refs/heads/main.zip' -OutFile $zip
    Expand-Archive -LiteralPath $zip -DestinationPath $folder
    Remove-Item -LiteralPath $zip
    $files = Join-Path $folder 'bay-pc-setup-main'
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $files 'Setup-BayPC.ps1')
    Write-Host ''
    Write-Host 'To do it for real, double-click "2 - RUN SETUP" in the folder that just opened.' -ForegroundColor Yellow
    if (-not $env:BAY_SETUP_NO_WINDOW) { Start-Process explorer.exe -ArgumentList "`"$files`"" }
}
