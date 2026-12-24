# Build the x64 Windows desktop client and publish its portable ZIP to dist.
[CmdletBinding()]
param(
    [string] $Flutter = 'flutter',
    [switch] $AllowMissingDictionary
)

$ErrorActionPreference = 'Stop'
if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    throw 'Run this packaging script from an x64 Windows build environment.'
}
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$dist = Join-Path $root 'dist'
$app = Join-Path $root 'app'
$dictionary = Join-Path $root 'resources/ecdict/ecdict.sqlite'
$hasDictionary = Test-Path -LiteralPath $dictionary -PathType Leaf
if (!$hasDictionary -and !$AllowMissingDictionary) {
    throw 'Missing resources/ecdict/ecdict.sqlite. Run ECDICT_PYTHON=python bash scripts/setup/fetch_ecdict.sh in Git Bash first.'
}

$versionLine = Select-String -LiteralPath (Join-Path $app 'pubspec.yaml') -Pattern '^version:\s*([^+\s]+)'
if (!$versionLine) { throw 'Cannot read the app version from app/pubspec.yaml.' }
$version = $versionLine.Matches[0].Groups[1].Value
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'

Push-Location $app
try {
    & $Flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw "Flutter build failed with exit code $LASTEXITCODE." }
} finally {
    Pop-Location
}

$release = Join-Path $app 'build/windows/x64/runner/Release'
$required = @('wordsprout.exe', 'wordsprout.dll', 'flutter_windows.dll',
              'data/app.so', 'data/icudtl.dat', 'data/flutter_assets/AssetManifest.bin',
              'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')
if ($hasDictionary) {
    $required += @('data/ecdict/ecdict.sqlite', 'data/ecdict/LICENSE')
}
foreach ($relative in $required) {
    if (!(Test-Path -LiteralPath (Join-Path $release $relative) -PathType Leaf)) {
        throw "The Windows build did not produce $relative."
    }
}

$null = New-Item -ItemType Directory -Force -Path $dist
$stage = Join-Path $dist ('.windows-' + [Guid]::NewGuid().ToString('N'))
$name = "WordSprout-$version-windows-x64"
$bundle = Join-Path $stage $name
$archivePath = Join-Path $stage "$name.zip"
$published = Join-Path $dist "$name.zip"
# 词芽.exe, encoded explicitly for Windows PowerShell's non-UTF-8 defaults.
$displayExecutable = "$([char]0x8BCD)$([char]0x82BD).exe"

try {
    $null = New-Item -ItemType Directory -Force -Path $bundle
    Get-ChildItem -LiteralPath $release -File |
        Where-Object { $_.Extension -in @('.exe', '.dll') } |
        Copy-Item -Destination $bundle
    Rename-Item -LiteralPath (Join-Path $bundle 'wordsprout.exe') -NewName $displayExecutable
    Copy-Item -LiteralPath (Join-Path $release 'data') -Destination $bundle -Recurse
    if (!$hasDictionary) {
        $staleDictionary = Join-Path $bundle 'data/ecdict'
        if (Test-Path -LiteralPath $staleDictionary) {
            Remove-Item -LiteralPath $staleDictionary -Recurse
        }
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($bundle, $archivePath, 'Optimal', $true)
    $archive = [IO.Compression.ZipFile]::OpenRead($archivePath)
    try {
        $entries = @($archive.Entries | ForEach-Object { $_.FullName.Replace('\', '/') })
        foreach ($relative in $required) {
            $packagedFile = if ($relative -eq 'wordsprout.exe') { $displayExecutable } else { $relative }
            if ("$name/$packagedFile" -notin $entries) { throw "ZIP is missing $packagedFile." }
        }
    } finally {
        $archive.Dispose()
    }

    Move-Item -LiteralPath $archivePath -Destination $published -Force
    Write-Host "Windows desktop package: $published"
} finally {
    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
}
