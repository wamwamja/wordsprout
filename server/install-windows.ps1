#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$InterfaceAlias,
    [ValidateRange(1, 65535)]
    [int]$Port = 47840,
    [string]$Binary = (Join-Path $PSScriptRoot 'wordsprout-syncd.exe')
)

$ErrorActionPreference = 'Stop'
$service = 'WordSproutSync'
$rule = 'WordSproutSync-LAN-HTTPS'
$mdnsRule = 'WordSproutSync-LAN-mDNS'
$discoveryRule = 'WordSproutSync-LAN-Discovery'
$profiles = Get-NetConnectionProfile -InterfaceAlias $InterfaceAlias
if ('Private' -notin $profiles.NetworkCategory) {
    throw "Select an adapter connected to a Private network."
}
if ($InterfaceAlias.Contains('"') -or $InterfaceAlias.EndsWith('\')) {
    throw "The adapter alias cannot be quoted safely."
}
if (Get-Service -Name $service -ErrorAction SilentlyContinue) {
    throw "The WordSproutSync service is already installed."
}
if (Get-NetFirewallRule -Name $rule, $mdnsRule, $discoveryRule -ErrorAction SilentlyContinue) {
    throw "The WordSprout Sync firewall rule already exists."
}
$source = Get-Item -LiteralPath $Binary
if ($source.PSIsContainer) { throw "The binary path must point to wordsprout-syncd.exe." }

$programDir = Join-Path $env:ProgramFiles 'WordSprout Sync'
$program = Join-Path $programDir 'wordsprout-syncd.exe'
$dataParent = Join-Path $env:ProgramData 'WordSprout'
$data = Join-Path $dataParent 'Sync'
foreach ($path in @($programDir, $dataParent, $data)) {
    $directory = New-Item -Path $path -ItemType Directory -Force
    if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Installation directory cannot be a reparse point ($path)."
    }
}
$reuseBinary = Test-Path -LiteralPath $program
if ($reuseBinary) {
    $installed = Get-Item -LiteralPath $program
    if ($installed.PSIsContainer -or ($installed.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-FileHash -LiteralPath $program).Hash -ne (Get-FileHash -LiteralPath $source.FullName).Hash) {
        throw "A different installed executable already exists at $program."
    }
}

# Give the service account access only to its data directory.
$acl = Get-Acl -LiteralPath $data
$acl.SetAccessRuleProtection($true, $false)
foreach ($access in @($acl.Access)) { $acl.RemoveAccessRuleSpecific($access) }
foreach ($entry in @(
    @{ Sid = 'S-1-5-18'; Rights = 'FullControl' },
    @{ Sid = 'S-1-5-32-544'; Rights = 'FullControl' },
    @{ Sid = 'S-1-5-19'; Rights = 'Modify' }
)) {
    $sid = [System.Security.Principal.SecurityIdentifier]::new($entry.Sid)
    $access = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $sid, [System.Security.AccessControl.FileSystemRights]$entry.Rights,
        [System.Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit',
        [System.Security.AccessControl.PropagationFlags]::None,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $acl.AddAccessRule($access)
}
Set-Acl -LiteralPath $data -AclObject $acl

$command = '"{0}" service -data "{1}" -interface "{2}" -port {3}' -f $program, $data, $InterfaceAlias, $Port
$createdService = $false
$createdRule = $false
$createdMDNSRule = $false
$createdDiscoveryRule = $false
try {
    if (-not $reuseBinary) { Copy-Item -LiteralPath $source.FullName -Destination $program }
    New-Service -Name $service -DisplayName 'WordSprout LAN Sync' -BinaryPathName $command -StartupType Manual | Out-Null
    $createdService = $true
    & "$env:SystemRoot\System32\sc.exe" config $service obj= 'NT AUTHORITY\LocalService' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not configure the LocalService account." }

    if (-not [System.Diagnostics.EventLog]::SourceExists($service)) {
        New-EventLog -LogName Application -Source $service
    }
    New-NetFirewallRule -Name $rule -DisplayName 'WordSprout LAN Sync (HTTPS)' -Direction Inbound `
        -Action Allow -Program $program -Profile Private -InterfaceAlias $InterfaceAlias `
        -Protocol TCP -LocalPort $Port -RemoteAddress LocalSubnet | Out-Null
    $createdRule = $true
    New-NetFirewallRule -Name $mdnsRule -DisplayName 'WordSprout LAN Sync (mDNS)' -Direction Inbound `
        -Action Allow -Program $program -Profile Private -InterfaceAlias $InterfaceAlias `
        -Protocol UDP -LocalAddress 224.0.0.251 -LocalPort 5353 -RemoteAddress LocalSubnet | Out-Null
    $createdMDNSRule = $true
    New-NetFirewallRule -Name $discoveryRule -DisplayName 'WordSprout LAN Sync (Discovery fallback)' -Direction Inbound `
        -Action Allow -Program $program -Profile Private -InterfaceAlias $InterfaceAlias `
        -Protocol UDP -LocalPort 47840 -RemoteAddress LocalSubnet | Out-Null
    $createdDiscoveryRule = $true
    Set-Service -Name $service -StartupType Automatic
    Start-Service -Name $service
}
catch {
    if ($createdService) {
        Stop-Service -Name $service -ErrorAction SilentlyContinue
        & "$env:SystemRoot\System32\sc.exe" delete $service | Out-Null
    }
    if ($createdRule) { Remove-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue }
    if ($createdMDNSRule) { Remove-NetFirewallRule -Name $mdnsRule -ErrorAction SilentlyContinue }
    if ($createdDiscoveryRule) { Remove-NetFirewallRule -Name $discoveryRule -ErrorAction SilentlyContinue }
    if (-not $reuseBinary) { Remove-Item -LiteralPath $program -ErrorAction SilentlyContinue }
    throw
}

Write-Output "Installed $service."

$pairSource = Join-Path $PSScriptRoot 'windows-pairing.ps1'
if (Test-Path -LiteralPath $pairSource -PathType Leaf) {
    $pairTarget = Join-Path $programDir 'windows-pairing.ps1'
    $shortcutPath = Join-Path ([Environment]::GetFolderPath('Desktop')) 'WordSprout Sync - Pair a device.lnk'
    if (!(Test-Path -LiteralPath $pairTarget)) {
        Copy-Item -LiteralPath $pairSource -Destination $pairTarget
    }
    if (!(Test-Path -LiteralPath $shortcutPath)) {
        $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcutPath)
        $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $shortcut.Arguments = '-NoProfile -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "' + $pairTarget + '"'
        $shortcut.WorkingDirectory = $programDir
        $shortcut.Save()
    }
    Write-Output 'Open WordSprout Sync - Pair a device on the desktop.'
}
