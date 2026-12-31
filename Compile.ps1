param (
    [switch]$Run
)

$OFS = "`r`n"

# Variable to sync between runspaces
$sync = [Hashtable]::Synchronized(@{})
$sync.configs = @{}

$script = (Get-Content -Path scripts\start.ps1) -replace '#{replaceme}', (Get-Date -Format 'yy.MM.dd')
$isLocalCompile = -not [string]::Equals($env:GITHUB_ACTIONS, "true", [StringComparison]::OrdinalIgnoreCase)
$script = $script -replace '#{islocalcompile}', $isLocalCompile.ToString().ToLowerInvariant()

$script += Get-ChildItem -Path functions -Recurse -File | ForEach-Object {
    Get-Content -Path $_.FullName -Raw
}

Get-ChildItem config -File -Filter *.json | ForEach-Object {
    $obj = Get-Content -Path $_.FullName -Raw | ConvertFrom-Json

    if ($_.Name -eq "applications.json") {
        $fixed = [ordered]@{}
        foreach ($p in $obj.PSObject.Properties) {
            $fixed["WPFInstall$($p.Name)"] = $p.Value
        }
        $obj = [pscustomobject]$fixed
    }

    $json = $obj | ConvertTo-Json -Depth 10

    $sync.configs[$_.BaseName] = $obj
    $script += "`$sync.configs.$($_.BaseName) = @'`r`n$json`r`n'@ | ConvertFrom-Json"
}

# Icons are one PNG per app in config\icons\<key>.png, named after the key in applications.json.
# They ship as a single key -> base64 map, which the Install tab reads from $sync.configs.icons.
$icons = [ordered]@{}
Get-ChildItem config\icons -File -Filter *.png | ForEach-Object {
    $icons[$_.BaseName] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($_.FullName))
}
$iconsObject = [pscustomobject]$icons
$sync.configs["icons"] = $iconsObject
$script += "`$sync.configs.icons = @'`r`n$($iconsObject | ConvertTo-Json)`r`n'@ | ConvertFrom-Json"

$xaml = Get-Content -Path xaml\inputXML.xaml -Raw
$script += "`$inputXML = @'`r`n$xaml`r`n'@"

$autounattendXml = Get-Content -Path tools\autounattend.xml -Raw
$script += "`$WinUtilAutounattendXml = @'`r`n$autounattendXml`r`n'@"

$uefiNtfsPath = "res\uefi-ntfs.img"
$uefiNtfsUrl = "https://raw.githubusercontent.com/pbatard/rufus/2350489fe902bdc71d37f255a7684fe06a0ab2d0/res/uefi/uefi-ntfs.img"
$uefiNtfsExpectedSize = 1048576
$uefiNtfsExpectedSha256 = "72683fa1250eeea772d3399277b434d4e55ba8dd0dc926e52d817e701fc2eb9e"
$uefiNtfsDownloaded = $false
if (-not (Test-Path -LiteralPath $uefiNtfsPath)) {
    $uefiNtfsDir = Split-Path -Path $uefiNtfsPath -Parent
    if ($uefiNtfsDir -and -not (Test-Path -LiteralPath $uefiNtfsDir)) {
        New-Item -Path $uefiNtfsDir -ItemType Directory -Force | Out-Null
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Write-Host "Downloading pinned uefi-ntfs.img from pbatard/rufus..."
    Invoke-WebRequest -Uri $uefiNtfsUrl -OutFile $uefiNtfsPath -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
    $uefiNtfsDownloaded = $true
}
$uefiNtfsBytes = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $uefiNtfsPath).Path)
if ($uefiNtfsBytes.Length -ne $uefiNtfsExpectedSize) {
    if ($uefiNtfsDownloaded) { Remove-Item -LiteralPath $uefiNtfsPath -Force -ErrorAction SilentlyContinue }
    throw "uefi-ntfs.img size mismatch: expected $uefiNtfsExpectedSize bytes, got $($uefiNtfsBytes.Length)."
}
$uefiNtfsSha = [System.Security.Cryptography.SHA256]::Create()
try {
    $uefiNtfsHash = ([BitConverter]::ToString($uefiNtfsSha.ComputeHash($uefiNtfsBytes))).Replace("-", "").ToLowerInvariant()
} finally {
    $uefiNtfsSha.Dispose()
}
if ($uefiNtfsHash -ne $uefiNtfsExpectedSha256) {
    if ($uefiNtfsDownloaded) { Remove-Item -LiteralPath $uefiNtfsPath -Force -ErrorAction SilentlyContinue }
    throw "uefi-ntfs.img SHA-256 mismatch: expected $uefiNtfsExpectedSha256, got $uefiNtfsHash."
}
$uefiNtfsBase64 = [Convert]::ToBase64String($uefiNtfsBytes)
$sync.configs["uefiNtfsImgBase64"] = $uefiNtfsBase64
$script += "`$WinUtilUefiNtfsImgBase64 = @'`r`n$uefiNtfsBase64`r`n'@"
$script += "`$sync.configs['uefiNtfsImgBase64'] = `$WinUtilUefiNtfsImgBase64"

$script += Get-Content -Path scripts\main.ps1 -Raw

Set-Content -Path winutil.ps1 -Value $script

if ($Run) {
    .\Winutil.ps1
}
