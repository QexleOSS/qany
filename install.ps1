# qany installer for Windows (PowerShell).
#
#   irm https://raw.githubusercontent.com/QexleOSS/qany/main/install.ps1 | iex
#
# Overrides:
#   $env:QANY_REPO = "owner/repo"      GitHub repo releases are downloaded from (default: QexleOSS/qany)
#   $env:QANY_VERSION = "v0.1.0"       install this version instead of latest
#   $env:QANY_INSTALL_DIR = "C:\dir"   install dir (default: %LOCALAPPDATA%\Programs\qany)

$ErrorActionPreference = 'Stop'

$Repo = if ($env:QANY_REPO) { $env:QANY_REPO } else { 'QexleOSS/qany' }

$InstallDir = if ($env:QANY_INSTALL_DIR) { $env:QANY_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\qany' }

$arch = switch ($env:PROCESSOR_ARCHITECTURE) {
    'AMD64' { 'x86_64' }
    'ARM64' { 'aarch64' }
    default { throw "Unsupported arch '$env:PROCESSOR_ARCHITECTURE' (build from source: zig build)" }
}

$version = $env:QANY_VERSION
if (-not $version) {
    $version = (Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest").tag_name
}
if (-not $version) { throw 'Could not resolve latest release (set $env:QANY_VERSION="vX.Y.Z")' }

$asset = "qany-$version-$arch-windows.zip"
$url = "https://github.com/$Repo/releases/download/$version/$asset"
Write-Host "qany: downloading $url"

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("qany-install-" + [guid]::NewGuid())
New-Item -ItemType Directory -Force $tmp | Out-Null
try {
    Invoke-WebRequest -Uri $url -OutFile (Join-Path $tmp $asset)

    # Best-effort checksum verification against the release checksums.txt.
    try {
        $sums = (Invoke-WebRequest -Uri "https://github.com/$Repo/releases/download/$version/checksums.txt").Content
        $line = ($sums -split "`n" | Where-Object { $_ -match [regex]::Escape($asset) + '\s*$' })[0]
        if ($line) {
            $expected = ($line -split '\s+')[0].Trim()
            $actual = (Get-FileHash (Join-Path $tmp $asset) -Algorithm SHA256).Hash.ToLower()
            if ($actual -ne $expected.ToLower()) { throw 'Checksum mismatch, aborting' }
            Write-Host 'qany: checksum ok'
        }
    } catch { if ($_.Exception.Message -match 'Checksum mismatch') { throw } }

    Expand-Archive (Join-Path $tmp $asset) -DestinationPath $tmp -Force
    New-Item -ItemType Directory -Force $InstallDir | Out-Null
    Copy-Item (Join-Path $tmp 'qany.exe') (Join-Path $InstallDir 'qany.exe') -Force
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (-not $userPath) { $userPath = '' }
if (($userPath -split ';') -notcontains $InstallDir) {
    [Environment]::SetEnvironmentVariable('Path', ($userPath.TrimEnd(';') + ';' + $InstallDir), 'User')
    Write-Host "qany: added $InstallDir to your PATH (restart your terminal to pick it up)"
}
$env:Path += ";$InstallDir"

Write-Host "qany: installed $version to $(Join-Path $InstallDir 'qany.exe')"
Write-Host 'try:  qany help'
