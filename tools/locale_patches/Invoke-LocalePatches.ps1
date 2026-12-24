# Dot-sourced by tools\patch_custom_spells.ps1 and scripts\patch_dbc.ps1 after they write the
# client patch: fills the other client languages' text into it (localize_patches.py), so
# German, French, ... clients don't show blank spell and enchant names. Needs Python 3; with
# MPQEDITOR set (Ladik's MPQ Editor) each language present in the client gets its own text,
# otherwise English. Uses CLIENT_DATA_DIR, SERVER_DBC_DIR and MPQEDITOR from scripts\config.bat.

function Invoke-LocalePatches {
    if (-not $env:CLIENT_DATA_DIR -or -not (Test-Path $env:CLIENT_DATA_DIR)) { return }
    Write-Host ""
    Write-Host "=== Client languages ==="
    $python = $null
    foreach ($candidate in @(@('py', '-3'), @('python'), @('python3'))) {
        $exe = $candidate[0]
        if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) { continue }
        $pre = @($candidate | Select-Object -Skip 1)
        $ver = & $exe @pre -c "import sys; print(sys.version_info[0])" 2>$null
        if ($LASTEXITCODE -eq 0 -and "$ver".Trim() -eq '3') { $python = $candidate; break }
    }
    if (-not $python) {
        Write-Warning ("Python 3 not found: players whose client is not English will see blank names " +
                       "for every spell in the patch. Install Python 3 (python.org) and re-run.")
        return
    }
    $tool = Join-Path $PSScriptRoot 'localize_patches.py'
    $exe = $python[0]
    $pre = @($python | Select-Object -Skip 1)
    & $exe @pre $tool
    if ($LASTEXITCODE -ne 0) { Write-Warning "Filling in client languages failed (see above)." }
}
