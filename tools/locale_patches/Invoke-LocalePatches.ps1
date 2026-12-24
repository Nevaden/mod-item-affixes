# Dot-sourced by tools\patch_custom_spells.ps1 and scripts\patch_dbc.ps1 after they write the
# English client patch: rebuilds the patch for every other language folder of the client
# (build_locale_patches.py). Optional -- without Python 3 or Ladik's MPQ Editor it prints how to
# enable it and the English patch stays as written. Uses SERVER_DBC_DIR, CLIENT_DATA_DIR and
# MPQEDITOR from scripts\config.bat.

function Invoke-LocalePatches {
    $dataDir = $env:CLIENT_DATA_DIR
    if (-not $dataDir -or -not (Test-Path $dataDir)) { return }
    $codes = 'enGB','koKR','frFR','deDE','zhCN','zhTW','esES','esMX','ruRU'
    $folders = Get-ChildItem $dataDir -Directory -ErrorAction SilentlyContinue |
        Where-Object { $codes -contains $_.Name }
    if (-not $folders) { return }                       # English-only client: nothing to do

    Write-Host ""
    Write-Host "=== Language patches ($(($folders | ForEach-Object Name) -join ', ')) ==="
    $python = $null
    foreach ($candidate in @(@('py', '-3'), @('python'), @('python3'))) {
        $exe = $candidate[0]
        if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) { continue }
        $pre = @($candidate | Select-Object -Skip 1)
        $ver = & $exe @pre -c "import sys; print(sys.version_info[0])" 2>$null
        if ($LASTEXITCODE -eq 0 -and "$ver".Trim() -eq '3') { $python = $candidate; break }
    }
    if (-not $python) {
        Write-Host "  Skipped: Python 3 not found. Install it (python.org) and re-run to give"
        Write-Host "  non-English clients the custom spells and enchants."
        return
    }
    if (-not $env:MPQEDITOR -or -not (Test-Path $env:MPQEDITOR)) {
        Write-Host "  Skipped: set MPQEDITOR in scripts\config.bat to Ladik's MPQEditor.exe"
        Write-Host "  (http://www.zezula.net/en/mpq/download.html) and re-run to give"
        Write-Host "  non-English clients the custom spells and enchants."
        return
    }
    $tool = Join-Path $PSScriptRoot 'build_locale_patches.py'
    $exe = $python[0]
    $pre = @($python | Select-Object -Skip 1)
    & $exe @pre $tool
    if ($LASTEXITCODE -ne 0) { Write-Warning "Language patches failed (see above); the English patch is fine." }
}
