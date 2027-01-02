function Get-WinUtilISOBrowserCatalog {
    <#
    .SYNOPSIS
        Returns the catalog of verified official x64 standalone offline browser installers.
    #>
    return @(
        [pscustomobject]@{
            Id                  = "Firefox"
            DisplayName         = "Firefox"
            Url                 = "https://download.mozilla.org/?product=firefox-msi-latest-ssl&os=win64&lang=en-US"
            ResolverType        = "Direct"
            AllowedHosts        = @("download.mozilla.org", "download-installer.cdn.mozilla.net", "archive.mozilla.org")
            Architecture        = "x64"
            InstallerType       = "msi"
            FileName            = "FirefoxSetup.msi"
            SilentArgs          = '/i "{0}" /qn /norestart'
            ExpectedPublisherCN = "Mozilla Corporation"
            MinSizeBytes        = 20MB
            StartMenuKeyHints   = @("Firefox*")
        },
        [pscustomobject]@{
            Id                  = "Chrome"
            DisplayName         = "Chrome"
            Url                 = "https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi"
            ResolverType        = "Direct"
            AllowedHosts        = @("dl.google.com")
            Architecture        = "x64"
            InstallerType       = "msi"
            FileName            = "ChromeStandalone64.msi"
            SilentArgs          = '/i "{0}" /qn /norestart'
            ExpectedPublisherCN = "Google LLC"
            MinSizeBytes        = 20MB
            StartMenuKeyHints   = @("Google Chrome", "*Chrome*")
        },
        [pscustomobject]@{
            Id                  = "Brave"
            DisplayName         = "Brave"
            Url                 = "https://api.github.com/repos/brave/brave-browser/releases/latest"
            ResolverType        = "GitHubRelease"
            AssetNames          = @("BraveBrowserStandaloneSilentSetup.exe", "BraveBrowserStandaloneSetup.exe")
            AllowedHosts        = @("api.github.com", "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com")
            Architecture        = "x64"
            InstallerType       = "exe"
            FileName            = "BraveBrowserStandaloneSilentSetup.exe"
            SilentArgs          = '--silent --install'
            ExpectedPublisherCN = "Brave Software, Inc."
            MinSizeBytes        = 20MB
            StartMenuKeyHints   = @("Brave*", "*Brave*")
        },
        [pscustomobject]@{
            Id                  = "Vivaldi"
            DisplayName         = "Vivaldi"
            Url                 = "https://vivaldi.com/download/"
            ResolverType        = "VivaldiDownloadPage"
            AllowedHosts        = @("vivaldi.com", "downloads.vivaldi.com")
            Architecture        = "x64"
            InstallerType       = "exe"
            FileName            = "Vivaldi.x64.exe"
            SilentArgs          = '--vivaldi-silent --vivaldi-install-dir="C:\Program Files\Vivaldi" --do-not-launch-chrome'
            ExpectedPublisherCN = "Vivaldi Technologies AS"
            MinSizeBytes        = 20MB
            StartMenuKeyHints   = @("Vivaldi*")
        },
        [pscustomobject]@{
            Id                  = "Zen Browser"
            DisplayName         = "Zen Browser"
            Url                 = "https://api.github.com/repos/zen-browser/desktop/releases/latest"
            ResolverType        = "GitHubRelease"
            AssetNames          = @("zen.installer.exe")
            AllowedHosts        = @("api.github.com", "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com")
            Architecture        = "x64"
            InstallerType       = "exe"
            FileName            = "zen.installer.exe"
            SilentArgs          = '/S'
            ExpectedPublisherCN = "Open Source Developer Oscar Gonzalez Moreno"
            MinSizeBytes        = 20MB
            StartMenuKeyHints   = @("Zen*", "*Zen*")
        }
    )
}

function Test-WinUtilAuthenticodePublisher {
    <#
    .SYNOPSIS
        Verifies a downloaded installer has a Valid Authenticode signature matching the expected CN.
    #>
    param (
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$ExpectedPublisherCN
    )

    if (-not (Test-Path -LiteralPath $FilePath)) {
        return [pscustomobject]@{
            IsValid     = $false
            Status      = "FileNotFound"
            PublisherCN = ""
            Reason      = "File does not exist: $FilePath"
        }
    }

    $sig = Get-AuthenticodeSignature -LiteralPath $FilePath
    $subject = if ($sig.SignerCertificate) { [string]$sig.SignerCertificate.Subject } else { "" }
    $cn = ""
    if ($subject -match 'CN=(?:"([^"]+)"|([^,]+))') {
        $cn = if ($Matches[1]) { $Matches[1].Trim() } else { $Matches[2].Trim() }
    }

    $statusText = [string]$sig.Status
    if ($sig.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
        return [pscustomobject]@{
            IsValid     = $false
            Status      = $statusText
            PublisherCN = $cn
            Reason      = "Authenticode signature status is '$statusText' (expected 'Valid')."
        }
    }

    if (-not [string]::Equals($cn, $ExpectedPublisherCN, [System.StringComparison]::Ordinal)) {
        return [pscustomobject]@{
            IsValid     = $false
            Status      = $statusText
            PublisherCN = $cn
            Reason      = "Signer CN '$cn' does not match expected publisher '$ExpectedPublisherCN'."
        }
    }

    return [pscustomobject]@{
        IsValid     = $true
        Status      = $statusText
        PublisherCN = $cn
        Reason      = ""
    }
}

function Resolve-WinUtilISOBrowserUrl {
    param (
        [Parameter(Mandatory)][pscustomobject]$Browser
    )

    $headers = @{ "User-Agent" = "WinUtil-Win11Creator/1.0" }
    switch ($Browser.ResolverType) {
        "Direct" {
            return $Browser.Url
        }
        "GitHubRelease" {
            $release = Invoke-RestMethod -Uri $Browser.Url -Headers $headers -TimeoutSec 30 -ErrorAction Stop
            foreach ($assetName in @($Browser.AssetNames)) {
                $asset = @($release.assets) | Where-Object { $_.name -eq $assetName } | Select-Object -First 1
                if ($asset -and $asset.browser_download_url) {
                    return [string]$asset.browser_download_url
                }
            }
            throw "Could not locate official standalone x64 asset ($($Browser.AssetNames -join ', ')) in latest release for $($Browser.DisplayName)."
        }
        "VivaldiDownloadPage" {
            $page = (Invoke-WebRequest -Uri $Browser.Url -UseBasicParsing -Headers $headers -TimeoutSec 30 -ErrorAction Stop).Content
            if ($page -match 'https://downloads\.vivaldi\.com/stable/Vivaldi\.[0-9\.]+\.x64\.exe') {
                return [string]$Matches[0]
            }
            throw "Could not resolve latest stable Vivaldi x64 standalone installer URL."
        }
        default {
            throw "Unsupported browser resolver type: $($Browser.ResolverType)"
        }
    }
}

function Resolve-WinUtilAllowedRedirectUrl {
    <#
    .SYNOPSIS
        Manually resolves HTTP redirects while enforcing HTTPS and AllowedHosts on every hop.
    #>
    param (
        [Parameter(Mandatory)][string]$StartUrl,
        [Parameter(Mandatory)][string[]]$AllowedHosts,
        [int]$MaxHops = 10,
        [int]$TimeoutSeconds = 30,
        [scriptblock]$SendRequest = $null
    )

    $allowedLower = @($AllowedHosts | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $currentUrl = $StartUrl

    for ($hop = 0; $hop -le $MaxHops; $hop++) {
        $uri = $null
        try {
            $uri = [uri]$currentUrl
        } catch {
            throw "Invalid URL in redirect chain: '$currentUrl'."
        }

        if ($uri.Scheme -ne "https") {
            throw "Refusing non-HTTPS URL (hop $hop): '$currentUrl'."
        }
        if ($allowedLower -notcontains $uri.Host.ToLowerInvariant()) {
            throw "Refusing redirect to disallowed host '$($uri.Host)' (hop $hop): '$currentUrl'."
        }

        if ($SendRequest) {
            $respInfo = & $SendRequest $currentUrl
            $statusCode = [int]$respInfo.StatusCode
            $location = [string]$respInfo.Location
        } else {
            $method = "HEAD"
            $statusCode = 0
            $location = ""
            for ($attempt = 0; $attempt -lt 2; $attempt++) {
                $req = [System.Net.HttpWebRequest]::Create($currentUrl)
                $req.Method = $method
                $req.UserAgent = "WinUtil-Win11Creator/1.0"
                $req.AllowAutoRedirect = $false
                $req.Timeout = $TimeoutSeconds * 1000
                $req.ReadWriteTimeout = $TimeoutSeconds * 1000
                $resp = $null
                try {
                    try {
                        $resp = $req.GetResponse()
                    } catch [System.Net.WebException] {
                        if ($_.Exception.Response) {
                            $resp = $_.Exception.Response
                        } else {
                            throw
                        }
                    }
                    $statusCode = [int]$resp.StatusCode
                    $location = [string]$resp.Headers["Location"]
                } finally {
                    if ($resp) { $resp.Close() }
                }

                if ($method -eq "HEAD" -and $statusCode -eq 405) {
                    $method = "GET"
                    continue
                }
                break
            }
        }

        if ($statusCode -in 301, 302, 303, 307, 308) {
            if ([string]::IsNullOrWhiteSpace($location)) {
                throw "Redirect response ($statusCode) missing Location header at '$currentUrl'."
            }
            if ($hop -eq $MaxHops) {
                throw "Exceeded maximum redirect hops ($MaxHops) while resolving '$StartUrl'."
            }
            $nextUri = [uri]::new($uri, $location)
            $currentUrl = $nextUri.AbsoluteUri
            continue
        }

        if ($statusCode -lt 200 -or $statusCode -ge 300) {
            throw "Unexpected HTTP status $statusCode while resolving '$currentUrl'."
        }

        return $currentUrl
    }

    throw "Exceeded maximum redirect hops ($MaxHops) while resolving '$StartUrl'."
}

function Save-WinUtilISOBrowserInstaller {
    <#
    .SYNOPSIS
        Downloads and fail-closed verifies a replacement browser offline installer into $OEM$.
    #>
    param (
        [Parameter(Mandatory)][string]$ContentRoot,
        [Parameter(Mandatory)][string]$BrowserId,
        [scriptblock]$Logger = { param($m) Write-Output $m }
    )

    $browser = Get-WinUtilISOBrowserCatalog | Where-Object { $_.Id -eq $BrowserId -or $_.DisplayName -eq $BrowserId } | Select-Object -First 1
    if (-not $browser) {
        throw "Unsupported or unverified replacement browser: '$BrowserId'."
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $downloadUrl = Resolve-WinUtilISOBrowserUrl -Browser $browser
    $verifiedUrl = Resolve-WinUtilAllowedRedirectUrl -StartUrl $downloadUrl -AllowedHosts $browser.AllowedHosts -MaxHops 10 -TimeoutSeconds 30

    $browsersDir = Join-Path $ContentRoot 'sources\$OEM$\$$\Setup\Scripts\Browsers'
    New-Item -Path $browsersDir -ItemType Directory -Force | Out-Null
    $targetPath = Join-Path $browsersDir $browser.FileName

    & $Logger "Downloading verified offline installer for $($browser.DisplayName) from $verifiedUrl..."
    try {
        $allowedLower = @($browser.AllowedHosts | ForEach-Object { ([string]$_).ToLowerInvariant() })
        $currentUrl = $verifiedUrl
        $downloaded = $false

        for ($hop = 0; $hop -le 10; $hop++) {
            $uri = [uri]$currentUrl
            if ($uri.Scheme -ne "https") {
                throw "Refusing non-HTTPS browser installer URL: $currentUrl"
            }
            if ($allowedLower -notcontains $uri.Host.ToLowerInvariant()) {
                throw "Refusing untrusted host '$($uri.Host)' for $($browser.DisplayName)."
            }

            $req = [System.Net.HttpWebRequest]::Create($currentUrl)
            $req.Method = "GET"
            $req.UserAgent = "WinUtil-Win11Creator/1.0"
            $req.AllowAutoRedirect = $false
            $req.Timeout = 300000
            $req.ReadWriteTimeout = 300000

            $resp = $null
            try {
                try {
                    $resp = $req.GetResponse()
                } catch [System.Net.WebException] {
                    if ($_.Exception.Response) {
                        $resp = $_.Exception.Response
                    } else {
                        throw
                    }
                }
                $statusCode = [int]$resp.StatusCode
                if ($statusCode -in 301, 302, 303, 307, 308) {
                    $location = [string]$resp.Headers["Location"]
                    if ([string]::IsNullOrWhiteSpace($location)) {
                        throw "Redirect response ($statusCode) missing Location header while downloading $($browser.DisplayName)."
                    }
                    $currentUrl = ([uri]::new($uri, $location)).AbsoluteUri
                    continue
                }
                if ($statusCode -lt 200 -or $statusCode -ge 300) {
                    throw "HTTP download failed with status $statusCode for $($browser.DisplayName)."
                }

                $respStream = $resp.GetResponseStream()
                $fileStream = [System.IO.File]::Create($targetPath)
                try {
                    $respStream.CopyTo($fileStream)
                } finally {
                    $fileStream.Dispose()
                    if ($respStream) { $respStream.Dispose() }
                }
                $downloaded = $true
                break
            } finally {
                if ($resp) { $resp.Close() }
            }
        }

        if (-not $downloaded) {
            throw "Exceeded maximum redirect hops while downloading $($browser.DisplayName)."
        }

        if (-not (Test-Path -LiteralPath $targetPath)) {
            throw "Downloaded installer file is missing: $targetPath"
        }

        $fileInfo = Get-Item -LiteralPath $targetPath
        if ($fileInfo.Length -le 0) {
            throw "Downloaded installer file is empty (0 bytes)."
        }
        if ($fileInfo.Length -lt $browser.MinSizeBytes) {
            throw "Downloaded installer is unexpectedly small ($($fileInfo.Length) bytes); expected a standalone offline installer (>= $($browser.MinSizeBytes) bytes)."
        }

        $verification = Test-WinUtilAuthenticodePublisher -FilePath $targetPath -ExpectedPublisherCN $browser.ExpectedPublisherCN
        if (-not $verification.IsValid) {
            throw "Authenticode verification failed for $($browser.DisplayName): $($verification.Reason)"
        }

        & $Logger "Verified $($browser.DisplayName) installer ($([math]::Round($fileInfo.Length / 1MB, 2)) MB, Signature: Valid, Publisher CN: $($verification.PublisherCN))."
        return [pscustomobject]@{
            Browser = $browser
            Path    = $targetPath
            Bytes   = $fileInfo.Length
            CN      = $verification.PublisherCN
        }
    } catch {
        if (Test-Path -LiteralPath $targetPath) {
            Remove-Item -LiteralPath $targetPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Resolve-WinUtilISOTaskbarAlignmentValue {
    <#
    .SYNOPSIS
        Maps the Taskbar alignment selector value to the TaskbarAl registry DWORD (0 = Left, 1 = Center).
    #>
    param (
        [string]$Alignment = "Left (WinUtil Default)"
    )

    switch ($Alignment) {
        { [string]::IsNullOrWhiteSpace($_) -or $_ -in @("Left", "0", "Left (WinUtil Default)") } { return 0 }
        { $_ -in @("Center", "1", "Center (Windows 11 Default)") } { return 1 }
        default {
            throw "Unsupported taskbar alignment option: '$Alignment'."
        }
    }
}

function Resolve-WinUtilISOVietnameseMode {
    <#
    .SYNOPSIS
        Normalizes the Vietnamese language & Telex keyboard selector value to an internal mode token.
    #>
    param (
        [string]$Option = "None (Default)"
    )

    switch ($Option) {
        { [string]::IsNullOrWhiteSpace($_) -or $_ -in @("None", "None (Default)") } { return "None" }
        { $_ -in @("TelexOnly", "Vietnamese Telex keyboard only") } { return "TelexOnly" }
        { $_ -in @("FullPack", "Full Vietnamese language pack + Telex") } { return "FullPack" }
        default {
            throw "Unsupported Vietnamese language/keyboard option: '$Option'."
        }
    }
}

function Copy-WinUtilISOCustomInstallers {
    <#
    .SYNOPSIS
        Copies user-selected .exe/.msi installers into $OEM$\$Docs\Public\Desktop\Installers without executing them.
    #>
    param (
        [Parameter(Mandatory)][string]$ContentRoot,
        [AllowEmptyCollection()][string[]]$InstallerPaths = @(),
        [scriptblock]$Logger = { param($m) Write-Output $m }
    )

    $paths = @($InstallerPaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if ($paths.Count -eq 0) {
        return [pscustomobject]@{
            Count          = 0
            TotalBytes     = [int64]0
            DestinationDir = $null
            Files          = @()
        }
    }

    foreach ($sourcePath in $paths) {
        if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
            throw "Custom installer file not found: '$sourcePath'."
        }
        $ext = [System.IO.Path]::GetExtension($sourcePath).ToLowerInvariant()
        if ($ext -notin @(".exe", ".msi")) {
            throw "Unsupported custom installer file type '$ext' for '$sourcePath'. Only .exe and .msi files are supported."
        }
    }

    $destDir = Join-Path $ContentRoot 'sources\$OEM$\$Docs\Public\Desktop\Installers'
    New-Item -Path $destDir -ItemType Directory -Force | Out-Null

    $usedNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $stagedFiles = [System.Collections.Generic.List[string]]::new()
    [int64]$totalBytes = 0

    foreach ($sourcePath in $paths) {
        $fileInfo = Get-Item -LiteralPath $sourcePath
        $baseName = [System.IO.Path]::GetFileNameWithoutExtension($fileInfo.Name)
        $ext = $fileInfo.Extension
        $targetName = $fileInfo.Name
        $suffix = 2

        while ($usedNames.Contains($targetName) -or (Test-Path -LiteralPath (Join-Path $destDir $targetName))) {
            $targetName = "$baseName ($suffix)$ext"
            $suffix++
        }

        [void]$usedNames.Add($targetName)
        $destPath = Join-Path $destDir $targetName
        Copy-Item -LiteralPath $sourcePath -Destination $destPath -Force -ErrorAction Stop
        $stagedFiles.Add($destPath)
        $totalBytes += [int64]$fileInfo.Length
        & $Logger "Bundled custom installer '$targetName' ($([math]::Round($fileInfo.Length / 1MB, 2)) MB) to Desktop\Installers."
    }

    $sizeDisplay = if ($totalBytes -ge 1GB) {
        "$([math]::Round($totalBytes / 1GB, 2)) GB"
    } else {
        "$([math]::Round($totalBytes / 1MB, 1)) MB"
    }
    & $Logger "Staged $($stagedFiles.Count) custom installer(s) ($sizeDisplay total) at '$destDir' (copy-only; not auto-executed)."

    return [pscustomobject]@{
        Count          = $stagedFiles.Count
        TotalBytes     = $totalBytes
        DestinationDir = $destDir
        Files          = @($stagedFiles)
    }
}

function Invoke-WinUtilISOScript {
    <#
    .SYNOPSIS
        Prepares Windows setup media without modifying its install image unless drivers are injected.

    .DESCRIPTION
        Stages WinUtil's AppX removal, registry tweaks, and scheduled-task cleanup
        in the answer file for first logon, optionally strips hardware requirement
        bypass entries when disabled, optionally stages best-effort Edge removal and
        a verified offline replacement browser installer, writes sources\ei.cfg for
        the selected edition, and optionally adds current-system drivers to boot.wim
        index 2 and one install.wim index.
    #>
    param (
        [Parameter(Mandatory)][string]$ISOContentsDir,
        [string]$AutoUnattendXml = "",
        [bool]$InjectCurrentSystemDrivers = $false,
        [bool]$BypassHardwareRequirements = $false,
        [bool]$RemoveEdge = $false,
        [string]$ReplacementBrowser = "None",
        [string]$VietnameseOption = "None (Default)",
        [string]$TaskbarAlignment = "Left (WinUtil Default)",
        [AllowEmptyCollection()][string[]]$CustomInstallers = @(),
        [string]$InstallEditionId = "",
        [string]$InstallImagePath = "",
        [int]$InstallImageIndex = 1,
        [scriptblock]$Log = { param($m) Write-Output $m },
        [ref]$DriversInjected = [ref]$false
    )

    function Add-WinUtilISOStagedDrivers {
        param (
            [Parameter(Mandatory)][string]$ContentRoot,
            [Parameter(Mandatory)][string]$InstallImagePath,
            [Parameter(Mandatory)][int]$InstallImageIndex,
            [scriptblock]$Logger,
            [ref]$DriversInjected = [ref]$false
        )
        $DriversInjected.Value = $false

        function Test-WinUtilISOStorageDriver {
            param ([Parameter(Mandatory)][System.IO.FileInfo]$InfFile)

            try {
                return (Get-Content -LiteralPath $InfFile.FullName -Raw -ErrorAction Stop) -match '(?im)^\s*Class\s*=\s*(SCSIAdapter|HDC)\s*(?:;.*)?$'
            } catch {
                & $Logger "Warning: could not classify storage driver '$($InfFile.FullName)': $_"
                return $false
            }
        }

        function Get-WinUtilISODriverPackageVersion {
            param ([Parameter(Mandatory)][System.IO.FileInfo]$InfFile)

            try {
                $infText = Get-Content -LiteralPath $InfFile.FullName -Raw -ErrorAction Stop
            } catch {
                $null = & $Logger "Warning: could not read '$($InfFile.FullName)' to determine its driver version: $_"
                return $null
            }

            # The version component of DriverVer is optional per the INF spec (date-only entries
            # are valid); treat a missing version as 0.0 so date-only entries still rank correctly
            # instead of being discarded as unparseable.
            $match = [regex]::Match($infText, '(?im)^\s*DriverVer\s*=\s*(?<date>\d{1,2}/\d{1,2}/\d{4})\s*(?:,\s*(?<version>\d+(?:\.\d+){0,3}))?\s*(?:;.*)?$')
            if (-not $match.Success) {
                return $null
            }

            try {
                $date = [datetime]::ParseExact($match.Groups['date'].Value, 'M/d/yyyy', [System.Globalization.CultureInfo]::InvariantCulture)
                $versionText = if ($match.Groups['version'].Success) { $match.Groups['version'].Value } else { '0' }
                if (($versionText.Split('.')).Count -lt 2) {
                    $versionText = "$versionText.0"
                }
                $version = [version]$versionText
            } catch {
                $null = & $Logger "Warning: could not parse DriverVer '$($match.Value.Trim())' in '$($InfFile.FullName)': $_"
                return $null
            }

            return [pscustomobject]@{
                Date    = $date
                Version = $version
                Raw     = if ($match.Groups['version'].Success) { "$($match.Groups['date'].Value),$($match.Groups['version'].Value)" } else { $match.Groups['date'].Value }
            }
        }

        function Get-WinUtilISODriverProvider {
            param ([Parameter(Mandatory)][System.IO.FileInfo]$InfFile)

            try {
                $infText = Get-Content -LiteralPath $InfFile.FullName -Raw -ErrorAction Stop
            } catch {
                $null = & $Logger "Warning: could not read '$($InfFile.FullName)' to determine its provider: $_"
                return ''
            }

            $match = [regex]::Match($infText, '(?im)^\s*Provider\s*=\s*(?<provider>.+?)\s*(?:;.*)?$')
            if (-not $match.Success) {
                return ''
            }
            return $match.Groups['provider'].Value.ToLowerInvariant()
        }

        function Select-WinUtilISOStagedDriverPackages {
            param (
                [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$DriverFolderGroups,
                [scriptblock]$Logger
            )

            $survivingFolders = [System.Collections.Generic.List[string]]::new()
            $dedupGroups = @{}

            foreach ($driverFolderGroup in $DriverFolderGroups) {
                $driverFolder = [string]$driverFolderGroup.Name

                # DISM names exported package folders <infname>_<arch>_<hash>; grouping on infname+arch
                # (dropping the hash) is what lets us recognize two exports of the same driver. When a
                # folder doesn't match that pattern, fall back to the full path rather than the leaf name:
                # two unrelated folders at different depths (e.g. group_a\duplicate and group_b\duplicate)
                # can share a leaf name, and the full path is guaranteed unique per group.
                $leafName = Split-Path -Path $driverFolder -Leaf
                $dedupKey = $driverFolder
                $nameMatch = [regex]::Match($leafName, '(?i)^(?<infname>.+)_(?<arch>x86|amd64|arm64|arm|wow)_[0-9a-f]{16}$')
                if ($nameMatch.Success) {
                    $provider = Get-WinUtilISODriverProvider -InfFile $driverFolderGroup.Group[0]
                    $dedupKey = "$($nameMatch.Groups['infname'].Value.ToLowerInvariant())_$($nameMatch.Groups['arch'].Value.ToLowerInvariant())_$provider"
                }

                if (-not $dedupGroups.ContainsKey($dedupKey)) {
                    $dedupGroups[$dedupKey] = [System.Collections.Generic.List[object]]::new()
                }
                $dedupGroups[$dedupKey].Add($driverFolderGroup)
            }

            foreach ($dedupKey in $dedupGroups.Keys) {
                $candidates = $dedupGroups[$dedupKey]
                if ($candidates.Count -eq 1) {
                    $survivingFolders.Add([string]$candidates[0].Name)
                    continue
                }

                $ranked = @($candidates | ForEach-Object {
                    $primaryVersion = ($_.Group | ForEach-Object { Get-WinUtilISODriverPackageVersion -InfFile $_ } | Where-Object { $_ }) |
                        Sort-Object -Property Date, Version -Descending | Select-Object -First 1
                    [pscustomobject]@{ Folder = [string]$_.Name; Version = $primaryVersion }
                })

                $withVersion = @($ranked | Where-Object { $_.Version })
                if ($withVersion.Count -eq 0) {
                    $null = & $Logger "Warning: could not determine DriverVer for any duplicate of '$dedupKey'; keeping all $($ranked.Count) package(s) rather than guessing."
                    foreach ($candidate in $ranked) {
                        $survivingFolders.Add($candidate.Folder)
                    }
                    continue
                }

                $kept = $withVersion | Sort-Object -Property @{ Expression = { $_.Version.Date } }, @{ Expression = { $_.Version.Version } } -Descending | Select-Object -First 1
                $survivingFolders.Add($kept.Folder)

                foreach ($candidate in $ranked) {
                    if ($candidate.Folder -eq $kept.Folder) {
                        continue
                    }
                    $droppedVersion = if ($candidate.Version) { $candidate.Version.Raw } else { 'unknown' }
                    $null = & $Logger "Excluding stale duplicate driver package '$($candidate.Folder)' (DriverVer $droppedVersion) superseded by '$($kept.Folder)' (DriverVer $($kept.Version.Raw))."
                }
            }

            return @($survivingFolders)
        }

        $knownExitCode = @{
            112 = "Disk is full"
            5 = "Access denied"
            2 = "File not found"
            3 = "Path not found"
            87 = "Invalid parameter"
            1168 = "Element not found"
            1392 = "File or directory is corrupted"
            32 = "File in use / sharing violation"
            21 = "Device not ready"
            1460 = "Operation timed out"
            1223 = "Operation cancelled by user"
            50 = "Request not supported"
        }

        function Invoke-WinUtilISODism {
            param (
                [Parameter(Mandatory)][string[]]$Arguments,
                [Parameter(Mandatory)][string]$Operation
            )

            $output = @(& dism.exe @Arguments 2>&1)
            $exitCode = $LASTEXITCODE
            if ($exitCode -ne 0) {
                foreach ($line in @($output | Select-Object -Last 20)) {
                    if (-not [string]::IsNullOrWhiteSpace([string]$line)) {
                        & $Logger "  dism[$Operation]: $line"
                    }
                }
                if ($knownExitCode.ContainsKey($exitCode)) {
                    throw "DISM $Operation failed with exit code $exitCode ($($knownExitCode[$exitCode]))."
                } else {
                    throw "DISM $Operation failed with exit code $exitCode."
                }
            }
            if ($Operation -ne 'metadata') {
                & $Logger "DISM $Operation completed."
            }
            return $output
        }

        function Get-WinUtilISOWimMetadata {
            param ([Parameter(Mandatory)][string]$ImagePath, [Parameter(Mandatory)][int]$Index)

            $metadata = @{}
            $output = Invoke-WinUtilISODism -Arguments @('/English', '/Get-WimInfo', "/WimFile:$ImagePath", "/Index:$Index") -Operation 'metadata'
            foreach ($line in $output) {
                if ([string]$line -match '^\s*([^:]+?)\s*:\s*(.*?)\s*$') {
                    $metadata[$Matches[1].Trim()] = $Matches[2].Trim()
                }
            }
            return $metadata
        }

        function Assert-WinUtilISOWimMetadata {
            param (
                [Parameter(Mandatory)][hashtable]$Before,
                [hashtable]$After
            )

            foreach ($key in 'Languages', 'Installation', 'Edition', 'ProductSuite', 'ProductType') {
                $beforeValue = [string]$Before[$key]
                if ($beforeValue -eq '<undefined>' -or ($key -in 'Installation', 'Edition', 'ProductType' -and [string]::IsNullOrWhiteSpace($beforeValue))) {
                    throw "install.wim metadata is already invalid: $key is undefined. Driver injection was not attempted."
                }
                if ($After) {
                    $afterValue = [string]$After[$key]
                    if ($afterValue -eq '<undefined>' -or ($beforeValue -and $afterValue -ne $beforeValue)) {
                        throw "install.wim metadata validation failed after driver injection: $key changed from '$beforeValue' to '$afterValue'."
                    }
                }
            }
        }

        function Test-WinUtilISOMountedImage {
            param ([Parameter(Mandatory)][string]$Path)

            return @(& dism.exe /English /Get-MountedImageInfo 2>$null) -match [regex]::Escape($Path)
        }

        function Get-WinUtilISODriverFolderName {
            param ([Parameter(Mandatory)][string]$DriverFolder)

            if ($DriverFolder.StartsWith($driverExportRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $DriverFolder.Substring($driverExportRoot.Length).TrimStart('\')
            }
            return $DriverFolder
        }

        function Get-WinUtilISORootDriverFolders {
            param ([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$DriverFolders)

            return @($DriverFolders | Where-Object {
                $candidate = $_
                -not ($DriverFolders | Where-Object { $candidate.StartsWith("$_\", [System.StringComparison]::OrdinalIgnoreCase) })
            })
        }

        function Add-WinUtilISODriversToImage {
            param (
                [Parameter(Mandatory)][string]$ImagePath,
                [Parameter(Mandatory)][int]$ImageIndex,
                [Parameter(Mandatory)][string]$MountDir,
                [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$DriverFolders,
                [Parameter(Mandatory)][string]$ImageLabel,
                [Parameter(Mandatory)][ref]$ImageMounted
            )

            if ($DriverFolders.Count -eq 0) {
                & $Logger "No driver packages to add to ${ImageLabel}."
                return 0
            }

            Set-ItemProperty -LiteralPath $ImagePath -Name IsReadOnly -Value $false
            New-Item -Path $MountDir -ItemType Directory -Force | Out-Null

            $remainingDriverFolders = @($DriverFolders)
            while ($remainingDriverFolders.Count -gt 0) {
                & $Logger "Mounting $ImageLabel index $ImageIndex for driver injection..."
                Invoke-WinUtilISODism -Arguments @('/English', '/Mount-Image', "/ImageFile:$ImagePath", "/Index:$ImageIndex", "/MountDir:$MountDir") -Operation 'mount' | Out-Null
                $ImageMounted.Value = $true

                $failedDriverFolder = $null
                $driverName = $null
                foreach ($driverFolder in $remainingDriverFolders) {
                    $driverName = Get-WinUtilISODriverFolderName -DriverFolder $driverFolder
                    try {
                        Invoke-WinUtilISODism -Arguments @('/English', "/Image:$MountDir", '/Add-Driver', "/Driver:$driverFolder", '/Recurse') -Operation "add-driver:$driverName" | Out-Null
                    } catch {
                        & $Logger "Warning: failed to add driver package '$driverName': $_"
                        $failedDriverFolder = $driverFolder
                        break
                    }
                }

                if (-not $failedDriverFolder) {
                    break
                }

                & $Logger "Discarding the potentially partial $ImageLabel mount before continuing without '$driverName'."
                try {
                    Invoke-WinUtilISODism -Arguments @('/English', '/Unmount-Image', "/MountDir:$MountDir", '/Discard') -Operation 'discard' | Out-Null
                    $ImageMounted.Value = $false
                } catch {
                    throw "Failed to discard the potentially partial $ImageLabel mount after driver package '$driverName' failed: $_"
                }

                $remainingDriverFolders = @($remainingDriverFolders | Where-Object { $_ -ne $failedDriverFolder })
            }

            $addedCount = $remainingDriverFolders.Count
            if ($addedCount -eq 0) {
                if ($ImageLabel -eq 'install.wim') {
                    & $Logger "Warning: none of the $($DriverFolders.Count) exported driver packages could be added; continuing with an unmodified install.wim."
                } else {
                    & $Logger "Warning: none of the $($DriverFolders.Count) driver packages could be added to ${ImageLabel}."
                }
                return 0
            }

            & $Logger "Added $addedCount of $($DriverFolders.Count) driver packages to ${ImageLabel}."
            & $Logger "Committing the driver-only $ImageLabel change..."
            Invoke-WinUtilISODism -Arguments @('/English', '/Unmount-Image', "/MountDir:$MountDir", '/Commit') -Operation 'commit' | Out-Null
            $ImageMounted.Value = $false
            return $addedCount
        }

        if ([IO.Path]::GetExtension($InstallImagePath) -ne '.wim') {
            throw 'Current-system driver injection requires install.wim; install.esd cannot be serviced in place.'
        }
        if (-not (Test-Path -LiteralPath $InstallImagePath)) {
            throw "install.wim was not found: $InstallImagePath"
        }
        if ($InstallImageIndex -lt 1) {
            throw 'Current-system driver injection requires a valid install.wim image index.'
        }

        $driverExportRoot = Join-Path $env:TEMP "WinUtil_DriverExport_$(Get-Date -Format 'yyyyMMdd_HHmmss')_$(([guid]::NewGuid()).ToString('N').Substring(0, 8))"
        $mountDir = Join-Path (Split-Path -Path $ContentRoot -Parent) 'wim_mount'
        New-Item -Path $driverExportRoot -ItemType Directory -Force | Out-Null

        # %TEMP% can be an 8.3 alias, but Get-ChildItem below reports long paths, so the
        # exported folders would not share this prefix unless it is expanded first.
        $driverExportRoot = (Get-Item -LiteralPath $driverExportRoot).FullName
        $imageMounted = $false
        $dismLog = $null

        try {
            & $Logger "Exporting current system drivers before WIM driver injection..."
            $dismLog = Join-Path $env:TEMP "WinUtil_DismDriverExport_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
            Invoke-WinUtilISODism -Arguments @('/English', '/Online', '/Export-Driver', "/Destination:$driverExportRoot", "/LogPath:$dismLog") -Operation 'export-driver' | Out-Null

            $driverInfs = @(Get-ChildItem -LiteralPath $driverExportRoot -Filter '*.inf' -Recurse -File)
            if ($driverInfs.Count -eq 0) {
                throw 'DISM exported no driver INF files.'
            }
            $driverFolders = @($driverInfs | Group-Object { $_.Directory.FullName })
            $stagedDriverFolders = @(Select-WinUtilISOStagedDriverPackages -DriverFolderGroups $driverFolders -Logger $Logger)
            $metadataBefore = Get-WinUtilISOWimMetadata -ImagePath $InstallImagePath -Index $InstallImageIndex
            Assert-WinUtilISOWimMetadata -Before $metadataBefore

            $excludedDriverFolderGroups = @($driverFolders | Where-Object { $_.Name -notin $stagedDriverFolders })
            foreach ($excludedDriverFolderGroup in $excludedDriverFolderGroups) {
                $excludedFolder = [string]$excludedDriverFolderGroup.Name
                $hasRetainedDescendant = [bool]@($stagedDriverFolders | Where-Object {
                    $_.StartsWith("$excludedFolder\", [System.StringComparison]::OrdinalIgnoreCase)
                }).Count
                if ($hasRetainedDescendant) {
                    try {
                        foreach ($excludedInf in $excludedDriverFolderGroup.Group) {
                            Remove-Item -LiteralPath $excludedInf.FullName -Force -ErrorAction Stop
                        }
                    } catch {
                        throw "Failed to remove excluded driver INF files from package '$excludedFolder' before injection: $_"
                    }

                    & $Logger "Keeping excluded driver package directory '$excludedFolder' because it contains a retained nested package, after removing its excluded INF files."
                    continue
                }

                try {
                    Remove-Item -LiteralPath $excludedFolder -Recurse -Force -ErrorAction Stop
                } catch {
                    throw "Failed to remove excluded driver package '$excludedFolder' before injection: $_"
                }
            }

            & $Logger "Exported $($stagedDriverFolders.Count) of $($driverFolders.Count) driver packages ($($excludedDriverFolderGroups.Count) excluded)."

            # Storage for Setup comes from the same surviving set as install.wim, so stale
            # duplicates never reach boot.wim.
            $storageFolders = @(
                $driverFolders |
                    Where-Object { $_.Name -in $stagedDriverFolders } |
                    Where-Object { @($_.Group | Where-Object { Test-WinUtilISOStorageDriver -InfFile $_ }).Count -gt 0 } |
                    ForEach-Object { [string]$_.Name }
            )
            $storageRootFolders = @(Get-WinUtilISORootDriverFolders -DriverFolders $storageFolders)
            $rootPackageFolders = @(Get-WinUtilISORootDriverFolders -DriverFolders $stagedDriverFolders)
            $imageMountedRef = [ref]$imageMounted

            $bootWim = Join-Path $ContentRoot 'sources\boot.wim'
            if ($storageRootFolders.Count -gt 0) {
                if (Test-Path -LiteralPath $bootWim) {
                    & $Logger "Adding $($storageRootFolders.Count) root storage driver packages to boot.wim."
                    $null = Add-WinUtilISODriversToImage -ImagePath $bootWim -ImageIndex 2 -MountDir $mountDir -DriverFolders $storageRootFolders -ImageLabel 'boot.wim' -ImageMounted $imageMountedRef
                } else {
                    & $Logger 'Warning: boot.wim was not found; Windows Setup will not have injected storage drivers.'
                }
            }

            & $Logger "Adding $($rootPackageFolders.Count) root driver packages to install.wim."
            $addedCount = Add-WinUtilISODriversToImage -ImagePath $InstallImagePath -ImageIndex $InstallImageIndex -MountDir $mountDir -DriverFolders $rootPackageFolders -ImageLabel 'install.wim' -ImageMounted $imageMountedRef
            if ($addedCount -gt 0) {
                $metadataAfter = Get-WinUtilISOWimMetadata -ImagePath $InstallImagePath -Index $InstallImageIndex
                Assert-WinUtilISOWimMetadata -Before $metadataBefore -After $metadataAfter
                & $Logger 'Driver injection complete; install.wim metadata validation passed.'
                $DriversInjected.Value = $true
            }
        } finally {
            if ($imageMounted -or (Test-WinUtilISOMountedImage -Path $mountDir)) {
                try {
                    Invoke-WinUtilISODism -Arguments @('/English', '/Unmount-Image', "/MountDir:$mountDir", '/Discard') -Operation 'discard' | Out-Null
                } catch {
                    & $Logger "Warning: could not discard the failed WIM mount: $_"
                }
            }
            Remove-Item -LiteralPath $mountDir -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $driverExportRoot -Recurse -Force -ErrorAction SilentlyContinue
            if ($dismLog -and (Test-Path -LiteralPath $dismLog)) {
                Remove-Item -LiteralPath $dismLog -Force -ErrorAction SilentlyContinue
            }
        }
    }

    function Write-WinUtilISOEditionConfig {
        param (
            [Parameter(Mandatory)][string]$ContentRoot,
            [string]$EditionId,
            [scriptblock]$Logger
        )

        $sourcesDir = Join-Path $ContentRoot "sources"
        New-Item -Path $sourcesDir -ItemType Directory -Force | Out-Null

        $pidPath = Join-Path $sourcesDir "PID.txt"
        if (Test-Path $pidPath) {
            Remove-Item -Path $pidPath -Force
            & $Logger "Removed sources\PID.txt so setup will not force a stale or mismatched product key."
        }

        if ([string]::IsNullOrWhiteSpace($EditionId)) {
            & $Logger "Warning: selected edition ID is unknown - skipping sources\ei.cfg fallback."
            return
        }

        $eiCfgPath = Join-Path $sourcesDir "ei.cfg"
        $eiCfg = @"
[EditionID]
$EditionId
[Channel]
Retail
[VL]
0
"@.Trim()

        Set-Content -Path $eiCfgPath -Value $eiCfg -Encoding ASCII -Force
        & $Logger "Written sources\ei.cfg for EditionID '$EditionId'."
    }

    function Add-WinUtilISOSetupCustomizations {
        param (
            [Parameter(Mandatory)][string]$XmlContent,
            [Parameter(Mandatory)][int]$InstallImageIndex,
            [bool]$BypassHardwareRequirements = $false,
            [bool]$RemoveEdge = $false,
            [pscustomobject]$BrowserInfo = $null,
            [string]$VietnameseOption = "None (Default)",
            [string]$TaskbarAlignment = "Left (WinUtil Default)",
            [scriptblock]$Logger
        )

        $appxPackages = @(
            'Clipchamp.Clipchamp', 'Microsoft.BingNews', 'Microsoft.BingSearch',
            'Microsoft.BingWeather', 'Microsoft.GetHelp', 'Microsoft.MicrosoftOfficeHub',
            'Microsoft.MicrosoftSolitaireCollection', 'Microsoft.MicrosoftStickyNotes',
            'Microsoft.OutlookForWindows', 'Microsoft.Paint', 'Microsoft.PowerAutomateDesktop',
            'Microsoft.StartExperiencesApp', 'Microsoft.Todos', 'Microsoft.Windows.DevHome',
            'Microsoft.WindowsFeedbackHub', 'Microsoft.WindowsSoundRecorder',
            'Microsoft.ZuneMusic', 'MicrosoftCorporationII.QuickAssist', 'MSTeams'
        )

        $appxList = ($appxPackages | ForEach-Object { "    '$_'" }) -join "`r`n"

        $hardwareBypassBlock = if ($BypassHardwareRequirements) {
@"
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\Setup\LabConfig' 'BypassCPUCheck' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\Setup\LabConfig' 'BypassRAMCheck' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\Setup\LabConfig' 'BypassSecureBootCheck' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\Setup\LabConfig' 'BypassStorageCheck' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\Setup\LabConfig' 'BypassTPMCheck' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\Setup\MoSetup' 'AllowUpgradesWithUnsupportedTPMOrCPU' 'REG_DWORD' '1'
"@
        } else {
            ""
        }

        $edgeRemovalBlock = if ($RemoveEdge) {
@'
    Write-Host '[EdgeRemoval] Starting version-agnostic 3-tier Microsoft Edge removal (preserving WebView2)...'
    $edgeGuid = '{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}'
    $webView2Guid = '{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    $tier3Triggered = $false

    function Find-WinUtilEdgePaths {
        $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ } | Select-Object -Unique
        $exeSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $setupSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

        foreach ($root in $roots) {
            $edgeDir = Join-Path $root 'Microsoft\Edge'
            if (Test-Path -LiteralPath $edgeDir) {
                foreach ($f in @(Get-ChildItem -LiteralPath $edgeDir -Filter 'msedge.exe' -Recurse -File -ErrorAction SilentlyContinue)) {
                    if ($f.FullName -notmatch 'EdgeWebView') { [void]$exeSet.Add($f.FullName) }
                }
                foreach ($f in @(Get-ChildItem -LiteralPath $edgeDir -Filter 'setup.exe' -Recurse -File -ErrorAction SilentlyContinue)) {
                    if ($f.FullName -match '\\Installer\\setup\.exe$' -and $f.FullName -notmatch 'EdgeWebView') { [void]$setupSet.Add($f.FullName) }
                }
            }
        }

        foreach ($uninstallRoot in @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
        )) {
            if (-not (Test-Path -LiteralPath $uninstallRoot)) { continue }
            foreach ($key in @(Get-ChildItem -LiteralPath $uninstallRoot -ErrorAction SilentlyContinue)) {
                if ($key.PSChildName -eq $webView2Guid) { continue }
                $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
                if (-not $props) { continue }
                $dispName = [string]$props.DisplayName
                if (($key.PSChildName -eq 'Microsoft Edge' -or $dispName -like 'Microsoft Edge*') -and $dispName -notlike '*WebView*') {
                    $installLoc = [string]$props.InstallLocation
                    if ($installLoc -and (Test-Path -LiteralPath $installLoc) -and $installLoc -notmatch 'EdgeWebView') {
                        foreach ($f in @(Get-ChildItem -LiteralPath $installLoc -Filter 'msedge.exe' -Recurse -File -ErrorAction SilentlyContinue)) {
                            if ($f.FullName -notmatch 'EdgeWebView') { [void]$exeSet.Add($f.FullName) }
                        }
                        foreach ($f in @(Get-ChildItem -LiteralPath $installLoc -Filter 'setup.exe' -Recurse -File -ErrorAction SilentlyContinue)) {
                            if ($f.FullName -match '\\Installer\\setup\.exe$' -and $f.FullName -notmatch 'EdgeWebView') { [void]$setupSet.Add($f.FullName) }
                        }
                    }
                    $uninst = [string]$props.UninstallString
                    if ($uninst -match '"?([^"]+?\\Installer\\setup\.exe)"?' -and $Matches[1] -notmatch 'EdgeWebView' -and (Test-Path -LiteralPath $Matches[1])) {
                        [void]$setupSet.Add($Matches[1])
                    }
                }
            }
        }

        return [pscustomobject]@{
            MsEdgeExes = @($exeSet)
            SetupExes  = @($setupSet)
        }
    }

    function Stop-WinUtilEdgeProcesses {
        foreach ($procName in @('msedge', 'MicrosoftEdgeUpdate', 'MicrosoftEdgeSetup', 'elevation_service')) {
            Get-Process -Name $procName -ErrorAction SilentlyContinue | ForEach-Object {
                try {
                    if ($_.Path -and $_.Path -match 'EdgeWebView') { return }
                    Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
                } catch {}
            }
        }
    }

    try {
        Stop-WinUtilEdgeProcesses
        $discovered = Find-WinUtilEdgePaths
        Write-Host ("[EdgeRemoval][Discovery] Found {0} msedge.exe and {1} setup.exe binary(ies)." -f $discovered.MsEdgeExes.Count, $discovered.SetupExes.Count)

        # ---- Tier 1: Official Uninstaller + Dynamic Policy Unlock ----
        Write-Host '[EdgeRemoval][Tier 1] Unlocking Edge uninstall policies and running official uninstaller...'
        $regionPolicyPath = Join-Path $env:SystemRoot 'System32\IntegratedServicesRegionPolicySet.json'
        $regionPolicyBackup = "$regionPolicyPath.winutil.bak"
        $regionPolicyModified = $false
        $legacyStubPath = Join-Path $env:SystemRoot 'SystemApps\Microsoft.MicrosoftEdge_8wekyb3d8bbwe\MicrosoftEdge.exe'
        $legacyStubDir = Split-Path -Path $legacyStubPath -Parent
        $createdLegacyStub = $false
        $createdLegacyStubDir = -not (Test-Path -LiteralPath $legacyStubDir)

        try {
            foreach ($devKey in @(
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdateDev',
                'HKLM:\SOFTWARE\Microsoft\EdgeUpdateDev'
            )) {
                New-Item -Path $devKey -Force -ErrorAction SilentlyContinue | Out-Null
                Set-ItemProperty -Path $devKey -Name 'AllowUninstall' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
            }

            foreach ($csKey in @(
                "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\ClientState\$edgeGuid",
                "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\ClientState\$edgeGuid"
            )) {
                New-Item -Path $csKey -Force -ErrorAction SilentlyContinue | Out-Null
                Set-ItemProperty -Path $csKey -Name 'AllowUninstall' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
                Remove-ItemProperty -LiteralPath $csKey -Name 'NoRemove' -ErrorAction SilentlyContinue
            }

            foreach ($uninstallRoot in @(
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
            )) {
                if (-not (Test-Path -LiteralPath $uninstallRoot)) { continue }
                foreach ($key in @(Get-ChildItem -LiteralPath $uninstallRoot -ErrorAction SilentlyContinue)) {
                    if ($key.PSChildName -eq $webView2Guid) { continue }
                    $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
                    $dispName = if ($props) { [string]$props.DisplayName } else { '' }
                    if (($key.PSChildName -eq 'Microsoft Edge' -or $dispName -like 'Microsoft Edge*') -and $dispName -notlike '*WebView*') {
                        Remove-ItemProperty -LiteralPath $key.PSPath -Name 'NoRemove' -ErrorAction SilentlyContinue
                    }
                }
            }

            if (-not (Test-Path -LiteralPath $legacyStubPath)) {
                New-Item -Path $legacyStubPath -ItemType File -Force -ErrorAction SilentlyContinue | Out-Null
                $createdLegacyStub = (Test-Path -LiteralPath $legacyStubPath)
            }

            if (Test-Path -LiteralPath $regionPolicyPath) {
                try {
                    Copy-Item -LiteralPath $regionPolicyPath -Destination $regionPolicyBackup -Force -ErrorAction Stop
                    & takeown.exe /f $regionPolicyPath /a 2>&1 | Out-Null
                    & icacls.exe $regionPolicyPath /grant '*S-1-5-32-544:F' 2>&1 | Out-Null
                    $policyJson = Get-Content -LiteralPath $regionPolicyPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                    $updatedEntries = 0
                    foreach ($entry in @($policyJson.policies)) {
                        $commentText = [string]$entry.'$comment'
                        $entryGuid = [string]$entry.guid
                        if ($commentText -match 'Edge is uninstallable' -or $entryGuid -eq '{1bca278a-5d11-4acf-ad2f-f9ab6d7f93a6}') {
                            if ($entry.defaultState -ne 'enabled') {
                                $entry.defaultState = 'enabled'
                                $updatedEntries++
                            }
                        }
                    }
                    if ($updatedEntries -gt 0) {
                        $jsonText = $policyJson | ConvertTo-Json -Depth 20
                        $regionPolicyModified = $true
                        [System.IO.File]::WriteAllText($regionPolicyPath, $jsonText, [System.Text.UTF8Encoding]::new($false))
                        Write-Host "[EdgeRemoval][Tier 1] Unlocked $updatedEntries policy entry(ies) in IntegratedServicesRegionPolicySet.json."
                    } else {
                        Write-Host '[EdgeRemoval][Tier 1] IntegratedServicesRegionPolicySet.json already allows Edge uninstall (no changes needed).'
                    }
                } catch {
                    Write-Host "[EdgeRemoval][Tier 1] Warning: could not unlock IntegratedServicesRegionPolicySet.json: $_"
                }
            }

            foreach ($setupExe in $discovered.SetupExes) {
                if ($setupExe -match 'EdgeWebView') { continue }
                try {
                    $proc = Start-Process -FilePath $setupExe -ArgumentList '--uninstall --system-level --verbose-logging --force-uninstall --delete-profile' -Wait -PassThru -WindowStyle Hidden -ErrorAction Stop
                    Write-Host "[EdgeRemoval][Tier 1] Ran '$setupExe' -> ExitCode=$($proc.ExitCode)"
                } catch {
                    Write-Host "[EdgeRemoval][Tier 1] Warning running '$setupExe': $_"
                }
            }
        } finally {
            if ($regionPolicyModified -and (Test-Path -LiteralPath $regionPolicyBackup)) {
                try {
                    Copy-Item -LiteralPath $regionPolicyBackup -Destination $regionPolicyPath -Force -ErrorAction Stop
                    Write-Host '[EdgeRemoval][Tier 1] Restored original IntegratedServicesRegionPolicySet.json from backup.'
                } catch {
                    Write-Host "[EdgeRemoval][Tier 1] Warning restoring IntegratedServicesRegionPolicySet.json: $_"
                }
            }
            if (Test-Path -LiteralPath $regionPolicyBackup) {
                Remove-Item -LiteralPath $regionPolicyBackup -Force -ErrorAction SilentlyContinue
            }
            if ($createdLegacyStub -and (Test-Path -LiteralPath $legacyStubPath)) {
                Remove-Item -LiteralPath $legacyStubPath -Force -ErrorAction SilentlyContinue
            }
            if ($createdLegacyStubDir -and (Test-Path -LiteralPath $legacyStubDir) -and (@(Get-ChildItem -LiteralPath $legacyStubDir -Force -ErrorAction SilentlyContinue).Count -eq 0)) {
                Remove-Item -LiteralPath $legacyStubDir -Force -ErrorAction SilentlyContinue
            }
            foreach ($edgeLogDir in @($env:TEMP, (Join-Path $env:SystemRoot 'Temp'))) {
                if ($edgeLogDir) {
                    $edgeLogFile = Join-Path $edgeLogDir 'msedge_installer.log'
                    if (Test-Path -LiteralPath $edgeLogFile) {
                        Remove-Item -LiteralPath $edgeLogFile -Force -ErrorAction SilentlyContinue
                    }
                }
            }
        }

        Stop-WinUtilEdgeProcesses
        $afterTier1 = Find-WinUtilEdgePaths
        Write-Host ("[EdgeRemoval][Tier 1] Remaining msedge.exe count: {0}" -f $afterTier1.MsEdgeExes.Count)

        # ---- Tier 2: AppX / Provisioned Package Cleanup (excluding WebView2) ----
        Write-Host '[EdgeRemoval][Tier 2] Cleaning up Edge AppX/provisioned packages (excluding WebView)...'
        $provRemoved = 0
        foreach ($pkg in @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like '*MicrosoftEdge*' -and $_.DisplayName -notlike '*WebView*' })) {
            try {
                Remove-AppxProvisionedPackage -Online -PackageName $pkg.PackageName -ErrorAction SilentlyContinue | Out-Null
                $provRemoved++
            } catch {}
        }
        $appxRemoved = 0
        foreach ($pkg in @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*MicrosoftEdge*' -and $_.Name -notlike '*WebView*' })) {
            try {
                Remove-AppxPackage -AllUsers -Package $pkg.PackageFullName -ErrorAction SilentlyContinue | Out-Null
                $appxRemoved++
            } catch {}
        }
        Write-Host "[EdgeRemoval][Tier 2] Removed $provRemoved provisioned and $appxRemoved installed Edge AppX package(s)."

        Stop-WinUtilEdgeProcesses
        $afterTier2 = Find-WinUtilEdgePaths
        Write-Host ("[EdgeRemoval][Tier 2] Remaining msedge.exe count: {0}" -f $afterTier2.MsEdgeExes.Count)

        # ---- Tier 3: Surgical Fallback (ONLY if msedge.exe still exists) ----
        if ($afterTier2.MsEdgeExes.Count -gt 0) {
            $tier3Triggered = $true
            Write-Host '[EdgeRemoval][Tier 3] Triggered: msedge.exe still present after Tier 1 & Tier 2.'
            Stop-WinUtilEdgeProcesses

            foreach ($svcName in @('edgeupdate', 'edgeupdatem', 'MicrosoftEdgeElevationService')) {
                try {
                    Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
                    Set-Service -Name $svcName -StartupType Disabled -ErrorAction SilentlyContinue
                } catch {}
            }

            foreach ($task in @(Get-ScheduledTask -TaskName 'MicrosoftEdgeUpdateTaskMachine*' -ErrorAction SilentlyContinue)) {
                try {
                    Unregister-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
                } catch {}
            }

            foreach ($root in (@($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ } | Select-Object -Unique)) {
                foreach ($sub in @('Microsoft\Edge', 'Microsoft\EdgeCore')) {
                    $targetDir = Join-Path $root $sub
                    # Hard guard: NEVER touch EdgeWebView or WebView2 Runtime GUID
                    if ($targetDir -match 'EdgeWebView' -or $targetDir -match [regex]::Escape($webView2Guid)) { continue }
                    if (Test-Path -LiteralPath $targetDir) {
                        try {
                            & takeown.exe /f $targetDir /r /a /d y 2>&1 | Out-Null
                            & icacls.exe $targetDir /grant '*S-1-5-32-544:F' /t /c /q 2>&1 | Out-Null
                            Remove-Item -LiteralPath $targetDir -Recurse -Force -ErrorAction SilentlyContinue
                            Write-Host "[EdgeRemoval][Tier 3] Removed directory '$targetDir'."
                        } catch {
                            Write-Host "[EdgeRemoval][Tier 3] Warning removing '$targetDir': $_"
                        }
                    }
                }
            }

            foreach ($uninstallRoot in @(
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
            )) {
                if (-not (Test-Path -LiteralPath $uninstallRoot)) { continue }
                foreach ($key in @(Get-ChildItem -LiteralPath $uninstallRoot -ErrorAction SilentlyContinue)) {
                    if ($key.PSChildName -eq $webView2Guid) { continue }
                    $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
                    $dispName = if ($props) { [string]$props.DisplayName } else { '' }
                    if (($key.PSChildName -eq 'Microsoft Edge' -or $dispName -like 'Microsoft Edge*') -and $dispName -notlike '*WebView*') {
                        Remove-Item -LiteralPath $key.PSPath -Recurse -Force -ErrorAction SilentlyContinue
                    }
                }
            }
        } else {
            Write-Host '[EdgeRemoval][Tier 3] Skipped: msedge.exe already removed by Tier 1/2.'
        }

        # ---- Reinstall Prevention (scoped to Edge GUID only; preserves WebView2) ----
        Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Microsoft\EdgeUpdate' 'DoNotUpdateToEdgeWithChromium' 'REG_DWORD' '1'
        Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Microsoft\EdgeUpdate' "Install$edgeGuid" 'REG_DWORD' '0'
        Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\EdgeUpdate' "Install$edgeGuid" 'REG_DWORD' '0'
        Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\EdgeUpdate' "Update$edgeGuid" 'REG_DWORD' '0'

        # ---- Leftover Shortcuts & Clean Taskbar Layout ----
        foreach ($lnk in @(
            'C:\Users\Public\Desktop\Microsoft Edge.lnk',
            (Join-Path $env:USERPROFILE 'Desktop\Microsoft Edge.lnk'),
            (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Microsoft Edge.lnk'),
            (Join-Path $env:AppData 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar\Microsoft Edge.lnk')
        )) {
            if ($lnk -and (Test-Path -LiteralPath $lnk)) {
                Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue
            }
        }

        $shellLayoutDir = 'C:\Users\Default\AppData\Local\Microsoft\Windows\Shell'
        New-Item -Path $shellLayoutDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
        $cleanLayout = @(
            '<?xml version="1.0" encoding="utf-8"?>'
            '<LayoutModificationTemplate'
            '    xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification"'
            '    xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout"'
            '    xmlns:start="http://schemas.microsoft.com/Start/2014/StartLayout"'
            '    xmlns:taskbar="http://schemas.microsoft.com/Start/2014/TaskbarLayout"'
            '    Version="1">'
            '  <CustomTaskbarLayoutCollection PinListPlacement="Replace">'
            '    <defaultlayout:TaskbarLayout>'
            '      <taskbar:TaskbarPinList>'
            '        <taskbar:DesktopApp DesktopApplicationLinkPath="#leaveempty" />'
            '      </taskbar:TaskbarPinList>'
            '    </defaultlayout:TaskbarLayout>'
            '  </CustomTaskbarLayoutCollection>'
            '</LayoutModificationTemplate>'
        ) -join "`r`n"
        [System.IO.File]::WriteAllText((Join-Path $shellLayoutDir 'LayoutModification.xml'), $cleanLayout, [System.Text.UTF8Encoding]::new($false))

        # ---- Final Diagnostics Verification ----
        $finalCheck = Find-WinUtilEdgePaths
        $msedgeAbsent = ($finalCheck.MsEdgeExes.Count -eq 0)
        $webView2DirExists = (Test-Path -LiteralPath (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeWebView')) -or (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Microsoft\EdgeWebView'))
        $webView2RegExists = (Test-Path -LiteralPath "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$webView2Guid") -or (Test-Path -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$webView2Guid")
        $webView2Intact = ($webView2DirExists -or $webView2RegExists)
        Write-Host "[EdgeRemoval][Summary] Tier3Triggered=$tier3Triggered | msedgeAbsent=$msedgeAbsent | WebView2Intact=$webView2Intact"
    } catch {
        Write-Host "[EdgeRemoval] Warning during Edge removal (non-fatal): $_"
    }
'@
        } else {
            ""
        }

        $browserInstallBlock = if ($BrowserInfo) {
            $bName = $BrowserInfo.DisplayName -replace "'", "''"
            $bFile = $BrowserInfo.FileName -replace "'", "''"
            $bType = $BrowserInfo.InstallerType
            $bArgs = $BrowserInfo.SilentArgs -replace "'", "''"
            $bHints = (@($BrowserInfo.StartMenuKeyHints) | ForEach-Object { "'$($_ -replace "'", "''")'" }) -join ', '
@"
    Write-Host 'WinUtil: Installing offline replacement browser ($bName)...'
    `$browsersDir = 'C:\Windows\Setup\Scripts\Browsers'
    `$installerPath = Join-Path `$browsersDir '$bFile'
    `$appAssocPath = 'C:\Windows\Setup\Scripts\WinUtil-AppAssoc.xml'
    try {
        if (Test-Path -LiteralPath `$installerPath) {
            if ('$bType' -eq 'msi') {
                `$msiArgs = '$bArgs' -f `$installerPath
                Start-Process -FilePath 'msiexec.exe' -ArgumentList `$msiArgs -Wait -WindowStyle Hidden -ErrorAction Stop
            } else {
                Start-Process -FilePath `$installerPath -ArgumentList '$bArgs' -Wait -WindowStyle Hidden -ErrorAction Stop
            }
            Write-Host 'WinUtil: Offline installation of $bName completed.'

            try {
                `$hints = @($bHints)
                `$progId = `$null
                `$clientsKey = 'HKLM:\SOFTWARE\Clients\StartMenuInternet'
                if (Test-Path -LiteralPath `$clientsKey) {
                    foreach (`$client in @(Get-ChildItem -LiteralPath `$clientsKey -ErrorAction SilentlyContinue)) {
                        `$clientName = `$client.PSChildName
                        `$matched = `$false
                        foreach (`$hint in `$hints) {
                            if (`$clientName -like `$hint) { `$matched = `$true; break }
                        }
                        if (-not `$matched) { continue }
                        `$capsKey = Join-Path `$client.PSPath 'Capabilities\URLAssociations'
                        if (Test-Path -LiteralPath `$capsKey) {
                            `$httpsProg = (Get-ItemProperty -LiteralPath `$capsKey -Name 'https' -ErrorAction SilentlyContinue).https
                            if (`$httpsProg) { `$progId = [string]`$httpsProg; break }
                        }
                    }
                }
                if (`$progId) {
                    `$assocXml = @(
                        '<?xml version="1.0" encoding="UTF-8"?>'
                        '<DefaultAssociations>'
                        ('  <Association Identifier=".htm" ProgId="{0}" ApplicationName="$bName" />' -f `$progId)
                        ('  <Association Identifier=".html" ProgId="{0}" ApplicationName="$bName" />' -f `$progId)
                        ('  <Association Identifier="http" ProgId="{0}" ApplicationName="$bName" />' -f `$progId)
                        ('  <Association Identifier="https" ProgId="{0}" ApplicationName="$bName" />' -f `$progId)
                        '</DefaultAssociations>'
                    ) -join "`r`n"
                    [System.IO.File]::WriteAllText(`$appAssocPath, `$assocXml, [System.Text.UTF8Encoding]::new(`$false))
                    & dism.exe /Online /Import-DefaultAppAssociations:"`$appAssocPath" 2>&1 | Out-Null
                    Write-Host "WinUtil: Imported default browser associations for $bName (`$progId)."
                }
            } catch {
                Write-Host "WinUtil: Warning setting default browser association (non-fatal): `$_"
            }
        } else {
            Write-Host "WinUtil: Warning - staged browser installer not found: `$installerPath"
        }
    } catch {
        Write-Host "WinUtil: Warning installing $bName (non-fatal): `$_"
    } finally {
        Remove-Item -LiteralPath `$appAssocPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath `$browsersDir -Recurse -Force -ErrorAction SilentlyContinue
    }
"@
        } else {
            ""
        }

        $postInstallScript = @"
`$ErrorActionPreference = 'Continue'
`$logPath = 'C:\Windows\Setup\Scripts\WinUtil-PostInstall.log'
Start-Transcript -Path `$logPath -Append -ErrorAction SilentlyContinue

try {
    Write-Host 'WinUtil: Removing provisioned AppX packages...'
    `$packages = @(
$appxList
    )
    foreach (`$package in `$packages) {
        Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
            Where-Object { `$_.DisplayName -like "*`$package*" } |
            ForEach-Object { Remove-AppxProvisionedPackage -Online -PackageName `$_.PackageName -ErrorAction SilentlyContinue | Out-Null }
        Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue |
            Where-Object { `$_.Name -like "*`$package*" } |
            ForEach-Object { Remove-AppxPackage -AllUsers -Package `$_.PackageFullName -ErrorAction SilentlyContinue | Out-Null }
    }

    function Set-WinUtilRegistryValue([string]`$Path, [string]`$Name, [string]`$Type, [string]`$Value) {
        reg.exe add `$Path /v `$Name /t `$Type /d `$Value /f 2>&1 | Out-Null
    }

    function Set-WinUtilContentDeliveryManagerValues([string]`$HiveRoot) {
        `$contentDeliveryManager = "`$HiveRoot\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
        Set-WinUtilRegistryValue `$contentDeliveryManager 'OemPreInstalledAppsEnabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'PreInstalledAppsEnabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'SilentInstalledAppsEnabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'ContentDeliveryAllowed' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'FeatureManagementEnabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'PreInstalledAppsEverEnabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'SoftLandingEnabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'SubscribedContentEnabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'SubscribedContent-310093Enabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'SubscribedContent-338388Enabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'SubscribedContent-338389Enabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'SubscribedContent-338393Enabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'SubscribedContent-353694Enabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'SubscribedContent-353696Enabled' 'REG_DWORD' '0'
        Set-WinUtilRegistryValue `$contentDeliveryManager 'SystemPaneSuggestionsEnabled' 'REG_DWORD' '0'
        reg.exe delete "`$contentDeliveryManager\Subscriptions" /f 2>&1 | Out-Null
        reg.exe delete "`$contentDeliveryManager\SuggestedApps" /f 2>&1 | Out-Null
    }

    Write-Host 'WinUtil: Applying registry tweaks...'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager' 'ShippedWithReserves' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\CurrentControlSet\Control\BitLocker' 'PreventDeviceEncryption' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Chat' 'ChatIcon' 'REG_DWORD' '3'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\CurrentControlSet\Services\dmwappushservice' 'Start' 'REG_DWORD' '4'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Edge' 'HubsSidebarEnabled' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Teams' 'DisableInstallation' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Mail' 'PreventRun' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive' 'DisableFileSyncNGSC' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableConsumerAccountStateContent' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableCloudOptimizedContent' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Microsoft\PolicyManager\current\device\Start' 'ConfigureStartPins' 'REG_SZ' '{"pinnedList": [{}]}'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE' 'BypassNRO' 'REG_DWORD' '1'
$hardwareBypassBlock
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\PushToInstall' 'DisablePushToInstall' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\MRT' 'DontOfferThroughWUAU' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Orchestrator\UScheduler_Oobe\OutlookUpdate' 'workCompleted' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Orchestrator\UScheduler\OutlookUpdate' 'workCompleted' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Orchestrator\UScheduler\DevHomeUpdate' 'workCompleted' 'REG_DWORD' '1'
    reg.exe delete 'HKLM\SOFTWARE\Microsoft\WindowsUpdate\Orchestrator\UScheduler_Oobe\OutlookUpdate' /f 2>&1 | Out-Null
    reg.exe delete 'HKLM\SOFTWARE\Microsoft\WindowsUpdate\Orchestrator\UScheduler_Oobe\DevHomeUpdate' /f 2>&1 | Out-Null
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' 'NoAutoUpdate' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' 'AUOptions' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' 'UseWUServer' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' 'DisableWindowsUpdateAccess' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' 'WUServer' 'REG_SZ' 'http://localhost:8080'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' 'WUStatusServer' 'REG_SZ' 'http://localhost:8080'
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Orchestrator\UScheduler_Oobe\WindowsUpdate' 'workCompleted' 'REG_DWORD' '1'
    reg.exe delete 'HKLM\SOFTWARE\Microsoft\WindowsUpdate\Orchestrator\UScheduler_Oobe\WindowsUpdate' /f 2>&1 | Out-Null
    Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config' 'DODownloadMode' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\CurrentControlSet\Services\BITS' 'Start' 'REG_DWORD' '4'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\CurrentControlSet\Services\wuauserv' 'Start' 'REG_DWORD' '4'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\CurrentControlSet\Services\UsoSvc' 'Start' 'REG_DWORD' '4'
    Set-WinUtilRegistryValue 'HKLM\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc' 'Start' 'REG_DWORD' '4'

    `$defaultHive = 'HKU\WinUtilDefault'
    reg.exe load `$defaultHive 'C:\Users\Default\NTUSER.DAT' 2>&1 | Out-Null
    if (`$LASTEXITCODE -eq 0) {
        try {
            Set-WinUtilRegistryValue "`$defaultHive\Control Panel\UnsupportedHardwareNotificationCache" 'SV1' 'REG_DWORD' '0'
            Set-WinUtilRegistryValue "`$defaultHive\Control Panel\UnsupportedHardwareNotificationCache" 'SV2' 'REG_DWORD' '0'
            Set-WinUtilContentDeliveryManagerValues `$defaultHive
            Set-WinUtilRegistryValue "`$defaultHive\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" 'Enabled' 'REG_DWORD' '0'
            Set-WinUtilRegistryValue "`$defaultHive\Software\Microsoft\Windows\CurrentVersion\Privacy" 'TailoredExperiencesWithDiagnosticDataEnabled' 'REG_DWORD' '0'
            Set-WinUtilRegistryValue "`$defaultHive\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy" 'HasAccepted' 'REG_DWORD' '0'
            Set-WinUtilRegistryValue "`$defaultHive\Software\Microsoft\Input\TIPC" 'Enabled' 'REG_DWORD' '0'
            Set-WinUtilRegistryValue "`$defaultHive\Software\Microsoft\InputPersonalization" 'RestrictImplicitInkCollection' 'REG_DWORD' '1'
            Set-WinUtilRegistryValue "`$defaultHive\Software\Microsoft\InputPersonalization" 'RestrictImplicitTextCollection' 'REG_DWORD' '1'
            Set-WinUtilRegistryValue "`$defaultHive\Software\Microsoft\InputPersonalization\TrainedDataStore" 'HarvestContacts' 'REG_DWORD' '0'
            Set-WinUtilRegistryValue "`$defaultHive\Software\Microsoft\Personalization\Settings" 'AcceptedPrivacyPolicy' 'REG_DWORD' '0'
        } finally {
            [gc]::Collect()
            [gc]::WaitForPendingFinalizers()
            reg.exe unload `$defaultHive 2>&1 | Out-Null
        }
    }

    Set-WinUtilContentDeliveryManagerValues 'HKCU'
    Set-WinUtilRegistryValue 'HKCU\Control Panel\UnsupportedHardwareNotificationCache' 'SV1' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKCU\Control Panel\UnsupportedHardwareNotificationCache' 'SV2' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarMn' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKCU\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKCU\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKCU\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy' 'HasAccepted' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKCU\Software\Microsoft\Input\TIPC' 'Enabled' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKCU\Software\Microsoft\InputPersonalization' 'RestrictImplicitInkCollection' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKCU\Software\Microsoft\InputPersonalization' 'RestrictImplicitTextCollection' 'REG_DWORD' '1'
    Set-WinUtilRegistryValue 'HKCU\Software\Microsoft\InputPersonalization\TrainedDataStore' 'HarvestContacts' 'REG_DWORD' '0'
    Set-WinUtilRegistryValue 'HKCU\Software\Microsoft\Personalization\Settings' 'AcceptedPrivacyPolicy' 'REG_DWORD' '0'

    Write-Host 'WinUtil: Removing scheduled task definitions...'
    `$taskPaths = @(
        'C:\Windows\System32\Tasks\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser',
        'C:\Windows\System32\Tasks\Microsoft\Windows\Customer Experience Improvement Program',
        'C:\Windows\System32\Tasks\Microsoft\Windows\Application Experience\ProgramDataUpdater',
        'C:\Windows\System32\Tasks\Microsoft\Windows\Chkdsk\Proxy',
        'C:\Windows\System32\Tasks\Microsoft\Windows\Windows Error Reporting\QueueReporting',
        'C:\Windows\System32\Tasks\Microsoft\Windows\InstallService',
        'C:\Windows\System32\Tasks\Microsoft\Windows\UpdateOrchestrator',
        'C:\Windows\System32\Tasks\Microsoft\Windows\UpdateAssistant',
        'C:\Windows\System32\Tasks\Microsoft\Windows\WaaSMedic',
        'C:\Windows\System32\Tasks\Microsoft\Windows\WindowsUpdate',
        'C:\Windows\System32\Tasks\Microsoft\WindowsUpdate'
    )
    foreach (`$taskPath in `$taskPaths) { Remove-Item -LiteralPath `$taskPath -Recurse -Force -ErrorAction SilentlyContinue }

    Start-Process -FilePath 'C:\Windows\System32\OneDriveSetup.exe' -ArgumentList '/uninstall' -Wait -ErrorAction SilentlyContinue
$edgeRemovalBlock
$browserInstallBlock
    Write-Host 'WinUtil: Post-install customization complete.'
} finally {
    Stop-Transcript -ErrorAction SilentlyContinue
}
"@

        $xmlDoc = [xml]::new()
        $xmlDoc.PreserveWhitespace = $true
        $xmlDoc.LoadXml($XmlContent)
        $nsMgr = New-Object System.Xml.XmlNamespaceManager($xmlDoc.NameTable)
        $nsMgr.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
        $nsMgr.AddNamespace('sg', 'https://schneegans.de/windows/unattend-generator/')

        $setupComponent = $xmlDoc.SelectSingleNode('/u:unattend/u:settings[@pass="windowsPE"]/u:component[@name="Microsoft-Windows-Setup"]', $nsMgr)
        $extensions = $xmlDoc.SelectSingleNode('//sg:Extensions', $nsMgr)
        $firstLogonFile = $xmlDoc.SelectSingleNode('//sg:File[@path="C:\Windows\Setup\Scripts\FirstLogon.ps1"]', $nsMgr)
        if (-not $setupComponent -or -not $extensions -or -not $firstLogonFile) {
            throw 'autounattend.xml is missing a required Windows Setup, Extensions, or FirstLogon.ps1 node.'
        }

        if (-not $BypassHardwareRequirements) {
            # Site 1: windowsPE / Microsoft-Windows-Setup / RunSynchronous LabConfig commands
            $runSync = $setupComponent.SelectSingleNode('u:RunSynchronous', $nsMgr)
            if ($runSync) {
                $bypassCmds = @($runSync.SelectNodes('u:RunSynchronousCommand', $nsMgr) | Where-Object {
                    $cmdPath = $_.SelectSingleNode('u:Path', $nsMgr)
                    $cmdPath -and $cmdPath.InnerText -match 'LabConfig|Bypass(?:TPM|SecureBoot|RAM|CPU|Storage)Check'
                })
                foreach ($cmd in $bypassCmds) {
                    [void]$runSync.RemoveChild($cmd)
                }
                if ($runSync.SelectNodes('u:RunSynchronousCommand', $nsMgr).Count -eq 0) {
                    [void]$setupComponent.RemoveChild($runSync)
                }
            }

            # Site 2: Specialize.ps1 MoSetup\AllowUpgradesWithUnsupportedTPMOrCPU entry
            $specializeFile = $xmlDoc.SelectSingleNode('//sg:File[@path="C:\Windows\Setup\Scripts\Specialize.ps1"]', $nsMgr)
            if ($specializeFile) {
                $specializeText = $specializeFile.InnerText
                $specializeText = [regex]::Replace(
                    $specializeText,
                    '(?s)\s*\{\s*reg\.exe\s+add\s+"HKLM\\SYSTEM\\Setup\\MoSetup"\s+/v\s+AllowUpgradesWithUnsupportedTPMOrCPU[^\}]*\};\s*',
                    "`r`n"
                )
                $specializeFile.InnerText = $specializeText
            }
            $null = & $Logger 'Hardware requirement bypasses disabled: stripped all LabConfig and MoSetup bypass entries.'
        } else {
            $null = & $Logger 'Hardware requirement bypasses enabled: retained LabConfig and MoSetup bypass entries.'
        }

        $imageInstall = $setupComponent.SelectSingleNode('u:ImageInstall', $nsMgr)
        if (-not $imageInstall) {
            $imageInstall = $xmlDoc.CreateElement('ImageInstall', $setupComponent.NamespaceURI)
            [void]$setupComponent.AppendChild($imageInstall)
        }
        $osImage = $imageInstall.SelectSingleNode('u:OSImage', $nsMgr)
        if (-not $osImage) {
            $osImage = $xmlDoc.CreateElement('OSImage', $setupComponent.NamespaceURI)
            [void]$imageInstall.AppendChild($osImage)
        }
        $installFrom = $osImage.SelectSingleNode('u:InstallFrom', $nsMgr)
        if (-not $installFrom) {
            $installFrom = $xmlDoc.CreateElement('InstallFrom', $setupComponent.NamespaceURI)
            [void]$osImage.AppendChild($installFrom)
        }
        foreach ($existingMetadata in @($installFrom.SelectNodes('u:MetaData', $nsMgr))) {
            [void]$installFrom.RemoveChild($existingMetadata)
        }
        $metadata = $xmlDoc.CreateElement('MetaData', $setupComponent.NamespaceURI)
        $action = $xmlDoc.CreateAttribute('wcm', 'action', 'http://schemas.microsoft.com/WMIConfig/2002/State')
        $action.Value = 'add'
        [void]$metadata.Attributes.Append($action)
        $key = $xmlDoc.CreateElement('Key', $setupComponent.NamespaceURI)
        $key.InnerText = '/IMAGE/INDEX'
        [void]$metadata.AppendChild($key)
        $value = $xmlDoc.CreateElement('Value', $setupComponent.NamespaceURI)
        $value.InnerText = [string]$InstallImageIndex
        [void]$metadata.AppendChild($value)
        [void]$installFrom.AppendChild($metadata)

        $postInstallFile = $xmlDoc.CreateElement('File', $extensions.NamespaceURI)
        $postInstallFile.SetAttribute('path', 'C:\Windows\Setup\Scripts\WinUtil-PostInstall.ps1')
        $postInstallFile.InnerText = $postInstallScript
        [void]$extensions.AppendChild($postInstallFile)

        $finalCleanupBlock = @'
# WinUtil final post-install cleanup (runs only after UserOnce.complete is present).
$explorerPolicyKey = 'HKCU:\Software\Policies\Microsoft\Windows\Explorer';
$unlockWaitEnd = (Get-Date).AddSeconds(10);
while ((Get-Date) -lt $unlockWaitEnd) {
    $lockedVal = (Get-ItemProperty -LiteralPath $explorerPolicyKey -Name 'LockedStartLayout' -ErrorAction SilentlyContinue).LockedStartLayout;
    if ($null -eq $lockedVal -or [int]$lockedVal -eq 0) { break; }
    Start-Sleep -Milliseconds 500;
}
if (Test-Path -LiteralPath $explorerPolicyKey) {
    Set-ItemProperty -LiteralPath $explorerPolicyKey -Name 'LockedStartLayout' -Value 0 -Type DWord -ErrorAction SilentlyContinue;
    Remove-ItemProperty -LiteralPath $explorerPolicyKey -Name 'StartLayoutFile' -ErrorAction SilentlyContinue;
}
reg.exe delete 'HKCU\Software\Microsoft\Windows\CurrentVersion\RunOnce' /v 'UnattendedSetup' /f 2>&1 | Out-Null;

$cleanupDefaultHive = 'HKU\WinUtilCleanupDefault';
reg.exe load $cleanupDefaultHive 'C:\Users\Default\NTUSER.DAT' 2>&1 | Out-Null;
if ($LASTEXITCODE -eq 0) {
    try {
        reg.exe delete "$cleanupDefaultHive\Software\Microsoft\Windows\CurrentVersion\RunOnce" /v 'UnattendedSetup' /f 2>&1 | Out-Null;
        reg.exe delete "$cleanupDefaultHive\Software\Policies\Microsoft\Windows\Explorer" /v 'StartLayoutFile' /f 2>&1 | Out-Null;
        reg.exe delete "$cleanupDefaultHive\Software\Policies\Microsoft\Windows\Explorer" /v 'LockedStartLayout' /f 2>&1 | Out-Null;
    } finally {
        [gc]::Collect();
        [gc]::WaitForPendingFinalizers();
        reg.exe unload $cleanupDefaultHive 2>&1 | Out-Null;
    }
}

Unregister-ScheduledTask -TaskName 'UnlockStartLayout' -Confirm:$false -ErrorAction SilentlyContinue;
if (Test-Path -LiteralPath 'C:\Windows\System32\Tasks\UnlockStartLayout') {
    Remove-Item -LiteralPath 'C:\Windows\System32\Tasks\UnlockStartLayout' -Force -ErrorAction SilentlyContinue;
}

$winUtilLocalDir = Join-Path $env:LOCALAPPDATA 'WinUtil';
Remove-Item -LiteralPath (Join-Path $winUtilLocalDir 'UserOnce.complete') -Force -ErrorAction SilentlyContinue;
if ((Test-Path -LiteralPath $winUtilLocalDir) -and (@(Get-ChildItem -LiteralPath $winUtilLocalDir -Force -ErrorAction SilentlyContinue).Count -eq 0)) {
    Remove-Item -LiteralPath $winUtilLocalDir -Force -ErrorAction SilentlyContinue;
}
foreach ($tempArtifact in @(
    (Join-Path $env:TEMP 'UserOnce.log'),
    (Join-Path $env:TEMP 'ViVeTool.zip'),
    (Join-Path $env:TEMP 'ViVeTool')
)) {
    if ($tempArtifact -and (Test-Path -LiteralPath $tempArtifact)) {
        Remove-Item -LiteralPath $tempArtifact -Recurse -Force -ErrorAction SilentlyContinue;
    }
}

$setupScriptsDir = 'C:\Windows\Setup\Scripts';
$browsersStagingDir = Join-Path $setupScriptsDir 'Browsers';
if (Test-Path -LiteralPath $browsersStagingDir) {
    Remove-Item -LiteralPath $browsersStagingDir -Recurse -Force -ErrorAction SilentlyContinue;
}
if (Test-Path -LiteralPath $setupScriptsDir) {
    Get-ChildItem -LiteralPath $setupScriptsDir -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne 'WinUtil-PostInstall.log' } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
}
try {
    [System.IO.File]::AppendAllText(
        'C:\Windows\Setup\Scripts\WinUtil-PostInstall.log',
        "WinUtil: Post-install cleanup complete (sole retained diagnostic log: C:\Windows\Setup\Scripts\WinUtil-PostInstall.log).`r`n",
        [System.Text.UTF8Encoding]::new($false)
    );
} catch {}
'@

        $taskbarAlValue = Resolve-WinUtilISOTaskbarAlignmentValue -Alignment $TaskbarAlignment
        $defaultUserFile = $xmlDoc.SelectSingleNode('//sg:File[@path="C:\Windows\Setup\Scripts\DefaultUser.ps1"]', $nsMgr)
        if ($defaultUserFile) {
            $defaultUserBody = $defaultUserFile.InnerText
            $taskbarMatch = [regex]::Match($defaultUserBody, '(?i)(/v\s+TaskbarAl\s+/t\s+REG_DWORD\s+/d\s+)(\d+)')
            if ($taskbarMatch.Success) {
                $valGroup = $taskbarMatch.Groups[2]
                $defaultUserBody = $defaultUserBody.Substring(0, $valGroup.Index) + [string]$taskbarAlValue + $defaultUserBody.Substring($valGroup.Index + $valGroup.Length)
                $defaultUserFile.InnerText = $defaultUserBody
            }
        }
        $taskbarLabel = if ($taskbarAlValue -eq 1) { 'Center' } else { 'Left' }
        $null = & $Logger "Taskbar alignment set to $taskbarLabel (TaskbarAl=$taskbarAlValue)."

        $vietnameseMode = Resolve-WinUtilISOVietnameseMode -Option $VietnameseOption
        if ($vietnameseMode -eq 'TelexOnly') {
            $userOnceFile = $xmlDoc.SelectSingleNode('//sg:File[@path="C:\Windows\Setup\Scripts\UserOnce.ps1"]', $nsMgr)
            if ($userOnceFile) {
                $userOnceTelexBlock = @'
# WinUtil: Add Vietnamese Telex keyboard only (preserves base display language and system locale).
try {
    $viTelexTip = '042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{5FB02EC5-0A77-4684-B4FA-DEF8A2195628}';
    $viLegacyLayout = '042A:0000042A';
    $viNumberKeyTip = '042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{591AE943-56BE-48F6-8966-06B43915CC5A}';
    $langList = Get-WinUserLanguageList;
    $viLang = $langList | Where-Object { $_.LanguageTag -eq 'vi-VN' } | Select-Object -First 1;
    if (-not $viLang) {
        $newViList = New-WinUserLanguageList -Language 'vi-VN';
        $viLang = $newViList[0];
        $langList.Add($viLang);
    }
    foreach ($tipToRemove in @($viLegacyLayout, $viNumberKeyTip)) {
        [void]$viLang.InputMethodTips.Remove($tipToRemove);
    }
    $extraTips = @($viLang.InputMethodTips | Where-Object { $_ -ne $viTelexTip });
    foreach ($extraTip in $extraTips) {
        [void]$viLang.InputMethodTips.Remove($extraTip);
    }
    if (-not $viLang.InputMethodTips.Contains($viTelexTip)) {
        $viLang.InputMethodTips.Add($viTelexTip);
    }
    Set-WinUserLanguageList -LanguageList $langList -Force;
} catch {
    Write-Warning "WinUtil: Could not configure Vietnamese Telex keyboard: $($_.Exception.Message)";
}
'@
                $userOnceBody = $userOnceFile.InnerText
                $completionMatch = [regex]::Match($userOnceBody, '(?m)^(\s*\$completionDir\s*=)')
                if ($completionMatch.Success) {
                    $userOnceBody = $userOnceBody.Substring(0, $completionMatch.Index) + $userOnceTelexBlock + "`r`n`r`n" + $userOnceBody.Substring($completionMatch.Index)
                } else {
                    $userOnceBody = "$userOnceBody`r`n`r`n$userOnceTelexBlock"
                }
                $userOnceFile.InnerText = $userOnceBody
            }
            $null = & $Logger 'Configured Vietnamese Telex keyboard only (vi-VN) in UserOnce.ps1.'
        }

        $firstLogonVietnameseBlock = if ($vietnameseMode -eq 'TelexOnly') {
            @'
# WinUtil: Mirror Vietnamese Telex keyboard settings and log status.
try {
    if (Get-Command Copy-UserInternationalSettingsToSystem -ErrorAction SilentlyContinue) {
        Copy-UserInternationalSettingsToSystem -WelcomeScreen $true -NewUser $true -ErrorAction SilentlyContinue;
    }
    [System.IO.File]::AppendAllText(
        'C:\Windows\Setup\Scripts\WinUtil-PostInstall.log',
        "[Vietnamese][TelexOnly] Configured vi-VN Telex keyboard (042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{5FB02EC5-0A77-4684-B4FA-DEF8A2195628}) and preserved base display language.`r`n",
        [System.Text.UTF8Encoding]::new($false)
    );
} catch {
    try {
        [System.IO.File]::AppendAllText(
            'C:\Windows\Setup\Scripts\WinUtil-PostInstall.log',
            "[Vietnamese][TelexOnly] Warning: $($_.Exception.Message)`r`n",
            [System.Text.UTF8Encoding]::new($false)
        );
    } catch {}
}
'@
        } elseif ($vietnameseMode -eq 'FullPack') {
            $null = & $Logger 'Configured full Vietnamese language pack (vi-VN) + Telex with offline fallback in FirstLogon.ps1.'
            @'
# WinUtil: Full Vietnamese language pack (vi-VN) + Telex keyboard with graceful offline fallback.
function Write-WinUtilVietnameseLog([string]$Line) {
    try {
        [System.IO.File]::AppendAllText(
            'C:\Windows\Setup\Scripts\WinUtil-PostInstall.log',
            "$Line`r`n",
            [System.Text.UTF8Encoding]::new($false)
        );
    } catch {}
}

function Set-WinUtilVietnameseTelexLanguageList([bool]$MakePrimary) {
    $viTelexTip = '042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{5FB02EC5-0A77-4684-B4FA-DEF8A2195628}';
    $viLegacyLayout = '042A:0000042A';
    $viNumberKeyTip = '042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{591AE943-56BE-48F6-8966-06B43915CC5A}';
    $langList = Get-WinUserLanguageList;
    $viLang = $langList | Where-Object { $_.LanguageTag -eq 'vi-VN' } | Select-Object -First 1;
    if (-not $viLang) {
        $newViList = New-WinUserLanguageList -Language 'vi-VN';
        $viLang = $newViList[0];
        if (-not $MakePrimary) {
            $langList.Add($viLang);
        }
    }
    foreach ($tipToRemove in @($viLegacyLayout, $viNumberKeyTip)) {
        [void]$viLang.InputMethodTips.Remove($tipToRemove);
    }
    $extraTips = @($viLang.InputMethodTips | Where-Object { $_ -ne $viTelexTip });
    foreach ($extraTip in $extraTips) {
        [void]$viLang.InputMethodTips.Remove($extraTip);
    }
    if (-not $viLang.InputMethodTips.Contains($viTelexTip)) {
        $viLang.InputMethodTips.Add($viTelexTip);
    }
    if ($MakePrimary) {
        $reordered = New-Object 'System.Collections.Generic.List[Microsoft.InternationalSettings.Commands.WinUserLanguage]';
        $reordered.Add($viLang);
        foreach ($item in $langList) {
            if ($item.LanguageTag -ne 'vi-VN') {
                $reordered.Add($item);
            }
        }
        Set-WinUserLanguageList -LanguageList $reordered -Force;
    } else {
        Set-WinUserLanguageList -LanguageList $langList -Force;
    }
}

try {
    $hasInstallLanguage = [bool](Get-Command Install-Language -ErrorAction SilentlyContinue);
    $isOnline = $false;
    $fallbackReason = '';

    if (-not $hasInstallLanguage) {
        $fallbackReason = 'Install-Language cmdlet not available';
    } else {
        try {
            $null = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop;
            $isOnline = $true;
        } catch {
            $fallbackReason = "No internet connectivity ($($_.Exception.Message))";
        }
    }

    if ($hasInstallLanguage -and $isOnline) {
        try {
            Start-Service -Name 'wuauserv' -ErrorAction SilentlyContinue;
            Install-Language -Language 'vi-VN' -ErrorAction Stop;
            Set-WinUtilVietnameseTelexLanguageList -MakePrimary $true;
            if (Get-Command Set-SystemPreferredUILanguage -ErrorAction SilentlyContinue) {
                Set-SystemPreferredUILanguage -Language 'vi-VN' -ErrorAction SilentlyContinue;
            }
            if (Get-Command Set-WinUILanguageOverride -ErrorAction SilentlyContinue) {
                Set-WinUILanguageOverride -Language 'vi-VN' -ErrorAction SilentlyContinue;
            }
            if (Get-Command Copy-UserInternationalSettingsToSystem -ErrorAction SilentlyContinue) {
                Copy-UserInternationalSettingsToSystem -WelcomeScreen $true -NewUser $true -ErrorAction SilentlyContinue;
            }
            Write-WinUtilVietnameseLog '[Vietnamese][FullPack] Installed vi-VN language pack, set vi-VN display language, and configured Vietnamese Telex keyboard.';
        } catch {
            $fallbackReason = "Install-Language failed ($($_.Exception.Message))";
            Write-WinUtilVietnameseLog "[Vietnamese][FullPack] Fallback to Telex-only ($fallbackReason).";
            Set-WinUtilVietnameseTelexLanguageList -MakePrimary $false;
            if (Get-Command Copy-UserInternationalSettingsToSystem -ErrorAction SilentlyContinue) {
                Copy-UserInternationalSettingsToSystem -WelcomeScreen $true -NewUser $true -ErrorAction SilentlyContinue;
            }
        }
    } else {
        Write-WinUtilVietnameseLog "[Vietnamese][FullPack] Fallback to Telex-only ($fallbackReason).";
        Set-WinUtilVietnameseTelexLanguageList -MakePrimary $false;
        if (Get-Command Copy-UserInternationalSettingsToSystem -ErrorAction SilentlyContinue) {
            Copy-UserInternationalSettingsToSystem -WelcomeScreen $true -NewUser $true -ErrorAction SilentlyContinue;
        }
    }
} catch {
    Write-WinUtilVietnameseLog "[Vietnamese][FullPack] Warning (non-fatal): $($_.Exception.Message)";
}
'@
        } else {
            ""
        }

        $firstLogonInsertBlock = if ($firstLogonVietnameseBlock) {
            "$firstLogonVietnameseBlock`r`n`r`n$finalCleanupBlock"
        } else {
            $finalCleanupBlock
        }

        $firstLogonBody = "& 'C:\Windows\Setup\Scripts\WinUtil-PostInstall.ps1';`r`n`r`n$($firstLogonFile.InnerText.Trim())"
        $oneDrivePolicyMatch = [regex]::Match($firstLogonBody, '(?i)(/v\s+DisableFileSyncNGSC\s+/t\s+REG_DWORD\s+/d\s+)(0)')
        if ($oneDrivePolicyMatch.Success) {
            $odValGroup = $oneDrivePolicyMatch.Groups[2]
            $firstLogonBody = $firstLogonBody.Substring(0, $odValGroup.Index) + '1' + $firstLogonBody.Substring($odValGroup.Index + $odValGroup.Length)
        }
        $restartMatch = [regex]::Match($firstLogonBody, '(?m)^(\s*Restart-Computer\s+-Force;\s*)$')
        if ($restartMatch.Success) {
            $firstLogonBody = $firstLogonBody.Substring(0, $restartMatch.Index) + $firstLogonInsertBlock + "`r`n" + $firstLogonBody.Substring($restartMatch.Index)
        } else {
            $firstLogonBody = "$firstLogonBody`r`n`r`n$firstLogonInsertBlock"
        }
        $firstLogonFile.InnerText = $firstLogonBody

        # Strict negative invariant verification against generated XML (excluding generator URL comment)
        if (-not $BypassHardwareRequirements) {
            $bodyToCheck = $xmlDoc.OuterXml -replace '<!--[\s\S]*?-->', ''
            if ($bodyToCheck -match 'LabConfig|BypassTPMCheck|BypassSecureBootCheck|BypassRAMCheck|BypassCPUCheck|BypassStorageCheck|AllowUpgradesWithUnsupportedTPMOrCPU') {
                throw 'Negative invariant violation: hardware bypass registry entry leaked into generated autounattend.xml while BypassHardwareRequirements is disabled.'
            }
        }

        $null = & $Logger 'Added WinUtil post-install AppX, registry, and scheduled-task customizations to autounattend.xml.'
        return $xmlDoc.OuterXml
    }

    function Add-WinUtilISOSetupScriptFallback {
        param (
            [Parameter(Mandatory)][string]$ContentRoot,
            [Parameter(Mandatory)][string]$XmlContent,
            [scriptblock]$Logger
        )

        $xmlDoc = [xml]::new()
        $xmlDoc.PreserveWhitespace = $true
        $xmlDoc.LoadXml($XmlContent)
        $nsMgr = New-Object System.Xml.XmlNamespaceManager($xmlDoc.NameTable)
        $nsMgr.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
        $nsMgr.AddNamespace('sg', 'https://schneegans.de/windows/unattend-generator/')

        $setupScriptsRoot = Join-Path $ContentRoot 'sources\$OEM$\$$\Setup\Scripts'
        $stagedCount = 0
        foreach ($file in $xmlDoc.SelectNodes('//sg:File', $nsMgr)) {
            $path = $file.GetAttribute('path')
            if (-not $path.StartsWith('C:\Windows\Setup\Scripts\', [System.StringComparison]::OrdinalIgnoreCase)) {
                continue
            }

            $relativePath = $path.Substring('C:\Windows\Setup\Scripts\'.Length)
            $targetPath = Join-Path $setupScriptsRoot $relativePath
            New-Item -Path (Split-Path $targetPath -Parent) -ItemType Directory -Force | Out-Null

            $encoding = switch ([System.IO.Path]::GetExtension($targetPath)) {
                { $_ -in '.ps1', '.xml' } { [System.Text.Encoding]::UTF8; break }
                { $_ -in '.reg', '.vbs', '.js' } { [System.Text.UnicodeEncoding]::new($false, $true); break }
                default { [System.Text.Encoding]::Default }
            }
            $bytes = $encoding.GetPreamble() + $encoding.GetBytes($file.InnerText.Trim())
            [System.IO.File]::WriteAllBytes($targetPath, $bytes)
            $stagedCount++
        }

        $useConfigurationSet = $xmlDoc.SelectSingleNode('/u:unattend/u:settings[@pass="windowsPE"]/u:component[@name="Microsoft-Windows-Setup"]/u:UseConfigurationSet', $nsMgr)
        if ($useConfigurationSet) {
            $useConfigurationSet.InnerText = 'true'
            [System.IO.File]::WriteAllText((Join-Path $ContentRoot 'autounattend.xml'), $xmlDoc.OuterXml, [System.Text.UTF8Encoding]::new($false))
        }
        & $Logger "Staged $stagedCount WinUtil setup script fallback files at '$setupScriptsRoot'."
    }

    if (-not (Test-Path $ISOContentsDir)) {
        throw "ISO contents directory does not exist: $ISOContentsDir"
    }

    if ([string]::IsNullOrWhiteSpace($AutoUnattendXml)) {
        throw "autounattend.xml content is required to prepare setup media."
    }

    $stagedBrowser = $null
    if (-not [string]::IsNullOrWhiteSpace($ReplacementBrowser) -and $ReplacementBrowser -ne "None") {
        $stagedBrowser = Save-WinUtilISOBrowserInstaller -ContentRoot $ISOContentsDir -BrowserId $ReplacementBrowser -Logger $Log
    }

    if (@($CustomInstallers).Count -gt 0) {
        Copy-WinUtilISOCustomInstallers -ContentRoot $ISOContentsDir -InstallerPaths $CustomInstallers -Logger $Log | Out-Null
    }

    $browserInfo = if ($stagedBrowser) { $stagedBrowser.Browser } else { $null }
    $preparedAutoUnattendXml = Add-WinUtilISOSetupCustomizations `
        -XmlContent $AutoUnattendXml `
        -InstallImageIndex $InstallImageIndex `
        -BypassHardwareRequirements $BypassHardwareRequirements `
        -RemoveEdge $RemoveEdge `
        -BrowserInfo $browserInfo `
        -VietnameseOption $VietnameseOption `
        -TaskbarAlignment $TaskbarAlignment `
        -Logger $Log
    $unattendPath = Join-Path $ISOContentsDir "autounattend.xml"
    [System.IO.File]::WriteAllText($unattendPath, $preparedAutoUnattendXml, [System.Text.UTF8Encoding]::new($false))
    & $Log "Written autounattend.xml with WinUtil setup customizations to ISO root ($unattendPath)."
    Add-WinUtilISOSetupScriptFallback -ContentRoot $ISOContentsDir -XmlContent $preparedAutoUnattendXml -Logger $Log

    Write-WinUtilISOEditionConfig -ContentRoot $ISOContentsDir -EditionId $InstallEditionId -Logger $Log

    if ($InjectCurrentSystemDrivers) {
        Add-WinUtilISOStagedDrivers -ContentRoot $ISOContentsDir -Logger $Log -InstallImagePath $InstallImagePath -InstallImageIndex $InstallImageIndex -DriversInjected $DriversInjected
    }
}
