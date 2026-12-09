# Builds dist\PBGuildTools-<version>.zip for CurseForge / Wago / GitHub releases.
# Run from anywhere:  powershell -ExecutionPolicy Bypass -File tools\package-addon.ps1
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$addon = Join-Path $root "addon\PBGuildTools"
$toc = Get-Content (Join-Path $addon "PBGuildTools.toc")
$version = ($toc | Where-Object { $_ -match "^## Version:" }) -replace "^## Version:\s*", ""
if (-not $version) { throw "No '## Version:' line in the TOC." }

# Every file the TOC loads must exist (a missing one is a Lua error in game).
foreach ($line in $toc) {
    $f = $line.Trim()
    if ($f -and -not $f.StartsWith("#")) {
        if (-not (Test-Path (Join-Path $addon $f))) { throw "The TOC lists $f but it doesn't exist." }
    }
}

$dist = Join-Path $root "dist"
New-Item -ItemType Directory -Force $dist | Out-Null
$zip = Join-Path $dist "PBGuildTools-$version.zip"
if (Test-Path $zip) { Remove-Item -Force $zip }

# Entries as "PBGuildTools/Modules/Core.lua" (forward slashes: Compress-Archive in
# Windows PowerShell writes backslashes, which some unzip tools mishandle).
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::Open($zip, "Create")
try {
    $base = (Resolve-Path $addon).Path
    Get-ChildItem -Recurse -File $base | ForEach-Object {
        $rel = $_.FullName.Substring($base.Length + 1) -replace "\\", "/"
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $_.FullName, "PBGuildTools/$rel") | Out-Null
    }
} finally {
    $archive.Dispose()
}
Write-Host "Built $zip"
