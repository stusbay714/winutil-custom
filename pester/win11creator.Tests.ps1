#===========================================================================
# Tests - Win11 Creator

Describe "Win11 Creator setup media" {
    BeforeAll {
        $script:repoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
        $script:isoWorkflowPath = Join-Path $script:repoRoot "functions\private\Invoke-WinUtilISO.ps1"
        $script:isoUsbWorkflowPath = Join-Path $script:repoRoot "functions\private\Invoke-WinUtilISOUSB.ps1"
        $script:isoScriptPath = Join-Path $script:repoRoot "functions\private\Invoke-WinUtilISOScript.ps1"
        $script:autoUnattendPath = Join-Path $script:repoRoot "tools\autounattend.xml"

        function Get-WinUtilFunctionText {
            param (
                [Parameter(Mandatory)][string]$Path,
                [Parameter(Mandatory)][string]$FunctionName
            )

            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $Path), [ref]$tokens, [ref]$errors)
            if ($errors.Count -gt 0) {
                throw "Unable to parse $Path`: $($errors[0].Message)"
            }

            $functionAst = $ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                    $node.Name -eq $FunctionName
            }, $true)

            if (-not $functionAst) {
                throw "Unable to find function $FunctionName in $Path."
            }

            return $functionAst.Extent.Text
        }

        # Root package folders the fixture below yields, once nested_pkg\x64 is folded into
        # its parent. Written out rather than derived, so a broken dedup fails the assertions
        # instead of quietly moving the expectation with it.
        $script:expectedRootPackages = 8
        $script:resilienceDriverFixtures = @(
            @{ Path = 'system_pkg'; Name = 'chipset.inf'; Class = 'System' },
            @{ Path = 'storage_pkg'; Name = 'iaStorAC.inf'; Class = 'System' },
            @{ Path = 'scsi_pkg'; Name = 'controller.inf'; Class = 'SCSIAdapter' },
            @{ Path = 'net_pkg'; Name = 'network.inf'; Class = 'Net' },
            @{ Path = 'group_a\duplicate'; Name = 'audio.inf'; Class = 'Media' },
            @{ Path = 'group_b\duplicate'; Name = 'extension.inf'; Class = 'Media' },
            @{ Path = 'nested_pkg'; Name = 'main.inf'; Class = 'Net' },
            @{ Path = 'nested_pkg\x64'; Name = 'extra.inf'; Class = 'Net' },
            @{ Path = 'net_pkg_v2'; Name = 'network2.inf'; Class = 'Net' }
        )

        # Stands in for `dism /Online /Export-Driver`, which the ISO script now invokes
        # through Invoke-WinUtilISODism rather than Start-Process. The two `duplicate` leaf
        # names cover per-package failure logging, which must stay unambiguous; `nested_pkg`
        # covers a package holding INFs at its root and in a subfolder; and `net_pkg_v2` is a
        # sibling whose name starts with `net_pkg`, which the dedup must not swallow.
        function Export-WinUtilTestDriverPackage {
            param (
                [Parameter(Mandatory)][string[]]$Arguments,
                [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Fixtures
            )

            $destination = @($Arguments | Where-Object { $_ -like '/Destination:*' })
            if ($destination.Count -ne 1) {
                throw "Expected exactly one /Destination argument in the mocked DISM export: $($Arguments -join ' ')"
            }

            $exportRoot = $destination[0].Substring('/Destination:'.Length)
            $script:driverExportRoot = $exportRoot

            # .NET file APIs rather than the cmdlets: Set-Content's -Encoding comes from the
            # FileSystem provider, and a wildcard character in $exportRoot stops the provider
            # resolving, so the parameter disappears.
            foreach ($fixture in $fixtures) {
                $fixturePath = Join-Path $exportRoot $fixture.Path
                [void][System.IO.Directory]::CreateDirectory($fixturePath)
                [System.IO.File]::WriteAllText(
                    (Join-Path $fixturePath $fixture.Name),
                    (@(
                        '[Version]'
                        "Class=$($fixture.Class)"
                        if ($fixture.Provider) { "Provider=$($fixture.Provider)" }
                        if ($fixture.DriverVer) {
                            $versionKeyword = if ($fixture.VersionKeyword) { $fixture.VersionKeyword } else { 'DriverVer' }
                            "$versionKeyword=$($fixture.DriverVer)"
                        }
                    ) -join "`r`n"),
                    [System.Text.Encoding]::ASCII)
            }
        }

        function New-WinUtilDriverExportHarness {
            param (
                [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Fixtures,
                [string]$FailedDriverPath,
                [switch]$FailAllAddDrivers,
                [switch]$FailDiscard
            )

            $script:dismCalls = [System.Collections.Generic.List[string]]::new()
            $script:driverExportRoot = $null
            $script:driverExportFixtures = $Fixtures
            $script:failedDriverPath = $FailedDriverPath
            $script:failAllAddDrivers = $FailAllAddDrivers
            $script:failDiscard = $FailDiscard
            $script:exportedInfsAtAddDriver = $null

            Set-Item -Path function:global:dism.exe -Value {
                param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments)

                $script:dismCalls.Add(($Arguments -join '|'))
                $global:LASTEXITCODE = 0
                if ($Arguments -contains '/Get-WimInfo') {
                    'Languages : en-US'
                    'Installation : Client'
                    'Edition : Professional'
                    'ProductSuite : Terminal Server'
                    'ProductType : WinNT'
                } elseif ($Arguments -contains '/Mount-Image') {
                    '[==========================100.0%==========================]'
                } elseif ($Arguments -contains '/Export-Driver') {
                    Export-WinUtilTestDriverPackage -Arguments $Arguments -Fixtures $script:driverExportFixtures
                } elseif ($Arguments -contains '/Add-Driver') {
                    # Snapshot what's still on disk right as DISM would /Recurse over it: this is the
                    # only point excluded folders are provably gone, since the SUT wipes the whole
                    # export root in its own cleanup once Invoke-WinUtilISOScript returns.
                    $script:exportRootAtAddDriver = @(Get-ChildItem -LiteralPath $script:driverExportRoot -Directory -Recurse -ErrorAction SilentlyContinue | ForEach-Object FullName)
                    $script:exportedInfsAtAddDriver = @(Get-ChildItem -LiteralPath $script:driverExportRoot -Filter '*.inf' -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object FullName)
                    if ($script:failAllAddDrivers -or ($script:failedDriverPath -and @($Arguments | Where-Object { $_ -like "*$($script:failedDriverPath)" }).Count -gt 0)) {
                        $global:LASTEXITCODE = 13
                        'Error: 13'
                    }
                } elseif ($Arguments -contains '/Discard' -and $script:failDiscard) {
                    $global:LASTEXITCODE = 50
                    'Discard failed'
                }
            }
        }

        $script:modifyFunction = Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName "Invoke-WinUtilISOModify"
        $script:mountAndVerifyFunction = Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName "Invoke-WinUtilISOMountAndVerify"
        $script:checkExistingWorkFunction = Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName "Invoke-WinUtilISOCheckExistingWork"
        $script:cleanAndResetFunction = Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName "Invoke-WinUtilISOCleanAndReset"
        $script:exportFunction = Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName "Invoke-WinUtilISOExport"
        $script:writeUsbFunction = Get-WinUtilFunctionText -Path $script:isoUsbWorkflowPath -FunctionName "Invoke-WinUtilISOWriteUSB"
        $script:editionIdFunction = Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName "Get-WinUtilEditionIdFromName"
        $script:imageEditionIdFunction = Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName "Get-WinUtilImageEditionId"
        $script:wimMetadataAssertionFunction = Get-WinUtilFunctionText -Path $script:isoScriptPath -FunctionName "Assert-WinUtilISOWimMetadata"
    }

    It "autounattend template does not force a product key" {
        [xml]$xml = Get-Content -Path $script:autoUnattendPath -Raw
        $nsMgr = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
        $nsMgr.AddNamespace("u", "urn:schemas-microsoft-com:unattend")

        $productKeyCount = $xml.SelectNodes("//u:ProductKey", $nsMgr).Count
        if ($productKeyCount -ne 0) {
            throw "Expected no ProductKey nodes, found $productKeyCount."
        }
    }

    It "sets every hardware bypass before Windows Setup checks requirements" {
        [xml]$xml = Get-Content -Path $script:autoUnattendPath -Raw
        $nsMgr = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
        $nsMgr.AddNamespace("u", "urn:schemas-microsoft-com:unattend")
        $paths = @($xml.SelectNodes('/u:unattend/u:settings[@pass="windowsPE"]/u:component[@name="Microsoft-Windows-Setup"]/u:RunSynchronous/u:RunSynchronousCommand/u:Path', $nsMgr) | ForEach-Object InnerText) -join "`n"

        foreach ($bypass in 'BypassTPMCheck', 'BypassSecureBootCheck', 'BypassRAMCheck', 'BypassCPUCheck', 'BypassStorageCheck') {
            $paths | Should -Match ([regex]::Escape($bypass))
        }
    }

    It "sets OOBE-sensitive registry values before OOBE starts" {
        [xml]$xml = Get-Content -Path $script:autoUnattendPath -Raw
        $nsMgr = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
        $nsMgr.AddNamespace("u", "urn:schemas-microsoft-com:unattend")
        $paths = @($xml.SelectNodes('/u:unattend/u:settings[@pass="specialize"]/u:component[@name="Microsoft-Windows-Deployment"]/u:RunSynchronous/u:RunSynchronousCommand/u:Path', $nsMgr) | ForEach-Object InnerText) -join "`n"

        foreach ($valueName in 'BypassNRO', 'PreventDeviceEncryption', 'ShippedWithReserves') {
            $paths | Should -Match ([regex]::Escape($valueName))
        }
    }

    It "ISO script accepts selected edition and driver-only WIM servicing metadata" {
        $isoScriptPath = Join-Path $PSScriptRoot "..\functions\private\Invoke-WinUtilISOScript.ps1"
        $content = Get-Content -Path $isoScriptPath -Raw

        foreach ($pattern in @(
            '\[string\]\$InstallEditionId',
            '\[string\]\$InstallImagePath',
            '\[int\]\$InstallImageIndex',
            'sources\\ei\.cfg',
            'PID\.txt'
        )) {
            if ($content -notmatch $pattern) {
                throw "Expected Invoke-WinUtilISOScript.ps1 to match pattern: $pattern"
            }
        }
    }

    It "starts each new ISO modification in a fresh working directory" {
        foreach ($expectedText in @(
            '$workDir = Join-Path $env:TEMP "WinUtil_Win11ISO_$(Get-Date -Format ''yyyyMMdd_HHmmss'')"',
            '$workDir = "$($workDir)_$(([guid]::NewGuid()).ToString(''N'').Substring(0, 8))"'
        )) {
            $script:modifyFunction | Should -Match ([regex]::Escape($expectedText))
        }

        $script:modifyFunction | Should -Not -Match ([regex]::Escape("Reusing existing temp directory"))
    }

    It "turns ISO-script warning messages into job warnings" {
        $script:modifyFunction | Should -Match 'if \(\$m -like "Warning:\*"\)[\s\S]*Write-WinUtilISOLog -Level "WARN" -Message \$m -SkipSessionLog[\s\S]*Write-Warning \$m'
    }

    It "keeps WIM servicing limited to DISM Add-Driver without image export or cleanup" {
        $isoScriptContent = Get-Content -Path $script:isoScriptPath -Raw

        foreach ($expectedText in @(
            "'/Mount-Image'",
            "'/Add-Driver'",
            "'/Commit'",
            "`$mountDir = Join-Path (Split-Path -Path `$ContentRoot -Parent) 'wim_mount'",
            'install.wim metadata validation passed',
            "Join-Path `$ContentRoot 'sources\boot.wim'"
        )) {
            $isoScriptContent | Should -Match ([regex]::Escape($expectedText))
        }

        foreach ($forbiddenText in @(
            'Mount-WindowsImage',
            'Dismount-WindowsImage',
            'Export-WindowsImage',
            'Set-WindowsImage',
            '/ResetBase',
            '/Cleanup-Image',
            '$WinpeDriver$'
        )) {
            $isoScriptContent | Should -Not -Match ([regex]::Escape($forbiddenText))
        }
    }

    It "injects only SCSIAdapter or HDC storage drivers into boot.wim" {
        $isoScriptContent = Get-Content -Path $script:isoScriptPath -Raw

        $isoScriptContent | Should -Match 'SCSIAdapter\|HDC'
        $isoScriptContent | Should -Match ([regex]::Escape("Join-Path `$ContentRoot 'sources\boot.wim'"))
        $isoScriptContent | Should -Not -Match ([regex]::Escape("Join-Path `$ContentRoot '`$WinpeDriver$'"))
        $isoScriptContent | Should -Not -Match ([regex]::Escape('sources\$OEM$\$$\Drivers'))
        $isoScriptContent | Should -Not -Match ([regex]::Escape('WinUtil-InstallDrivers.ps1'))
        $isoScriptContent | Should -Not -Match ([regex]::Escape('SetupComplete.cmd'))
    }

    It "rejects invalid WIM metadata before and after driver injection" {
        . ([scriptblock]::Create($script:wimMetadataAssertionFunction))

        $valid = @{ Languages = 'en-US'; Installation = 'Client'; Edition = 'Professional'; ProductSuite = 'Terminal Server'; ProductType = 'WinNT' }
        $invalidBefore = $valid.Clone()
        $invalidBefore.Edition = '<undefined>'
        $invalidAfter = $valid.Clone()
        $invalidAfter.ProductType = '<undefined>'

        { Assert-WinUtilISOWimMetadata -Before $invalidBefore } | Should -Throw '*already invalid*'
        { Assert-WinUtilISOWimMetadata -Before $valid -After $invalidAfter } | Should -Throw '*validation failed*'
    }

    It "runs every background ISO workflow through the shared job layer" {
        $jobNames = @{
            mountAndVerify = "ISO mount"
            modify         = "ISO modify"
            cleanAndReset  = "ISO cleanup"
            export         = "ISO export"
            writeUsb       = "USB write"
        }

        foreach ($entry in @(
            @{ Text = $script:mountAndVerifyFunction; Name = $jobNames.mountAndVerify },
            @{ Text = $script:modifyFunction; Name = $jobNames.modify },
            @{ Text = $script:cleanAndResetFunction; Name = $jobNames.cleanAndReset },
            @{ Text = $script:exportFunction; Name = $jobNames.export },
            @{ Text = $script:writeUsbFunction; Name = $jobNames.writeUsb }
        )) {
            $entry.Text | Should -Match ([regex]::Escape("Start-WinUtilJob -Name `"$($entry.Name)`""))
            # The job layer owns the busy state, the progress bar, and the taskbar item
            $entry.Text | Should -Not -Match ([regex]::Escape('Win11ISOProcessRunning'))
            $entry.Text | Should -Not -Match ([regex]::Escape('RunspaceFactory]::CreateRunspace()'))
            $entry.Text | Should -Not -Match ([regex]::Escape('SessionStateProxy.SetVariable'))
            $entry.Text | Should -Not -Match ([regex]::Escape('[System.Windows.MessageBox]::Show'))
        }
    }

    It "runs ISO mount and verification outside the UI thread" {
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('Start-WinUtilJob -Name "ISO mount"'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('IsoPath = $isoPath'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('Invoke-WPFUIThread -ScriptBlock {'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('Write-WinUtilISOLog'))
        $script:mountAndVerifyFunction | Should -Not -Match ([regex]::Escape('Write-Win11ISOLog'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('$sync["WPFWin11ISOBrowseButton"].IsEnabled = $false'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('$sync["WPFWin11ISOBrowseButton"].IsEnabled = $true'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('$sync["WPFWin11ISOMountButton"].IsEnabled = $false'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('$sync["WPFWin11ISOMountButton"].IsEnabled = $true'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('$sync["WPFWin11ISOModifyButton"].IsEnabled = $false'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('$sync["WPFWin11ISOModifyButton"].IsEnabled = [bool]$Verified'))
    }

    It "dismounts an ISO and keeps modification disabled when verification fails" {
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('$verified = $false'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('$verified = $true'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('Dismount-DiskImage -ImagePath $isoPath -ErrorAction Stop'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('$sync["Win11ISOImagePath"] = $null'))
        $script:mountAndVerifyFunction.IndexOf('Dismount-DiskImage -ImagePath $isoPath') | Should -BeGreaterThan $script:mountAndVerifyFunction.IndexOf('finally')
    }

    It "dismounts a previously verified ISO before mounting a replacement" {
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('$previous = $sync["Win11ISOImagePath"]'))
        $script:mountAndVerifyFunction | Should -Match ([regex]::Escape('Dismount-DiskImage -ImagePath $previous -ErrorAction Stop'))

        $script:mountAndVerifyFunction.IndexOf('Dismount-DiskImage -ImagePath $previous') |
            Should -BeLessThan $script:mountAndVerifyFunction.IndexOf('$sync["Win11ISOImagePath"] = $null')
    }

    It "keeps the stored path and restores the interface when the previous ISO will not dismount" {
        $dismountIndex = $script:mountAndVerifyFunction.IndexOf('Dismount-DiskImage -ImagePath $previous')
        $resetIndex    = $script:mountAndVerifyFunction.IndexOf('$sync["Win11ISOImagePath"] = $null')

        $throwIndex = $script:mountAndVerifyFunction.IndexOf('throw $stillMounted')
        $throwIndex | Should -BeGreaterThan $dismountIndex
        $throwIndex | Should -BeLessThan $resetIndex

        $script:mountAndVerifyFunction.IndexOf('try {') | Should -BeLessThan $dismountIndex
    }

    It "keeps ISO cleanup in finally so stopping modification cannot bypass it" {
        $finallyIndex = $script:modifyFunction.IndexOf('finally')

        $finallyIndex | Should -BeGreaterThan -1
        $script:modifyFunction.IndexOf('Dismount-DiskImage', $finallyIndex) | Should -BeGreaterThan $finallyIndex
        $script:modifyFunction.IndexOf('Remove-Item -Path $workDir -Recurse -Force', $finallyIndex) | Should -BeGreaterThan $finallyIndex
        $script:modifyFunction.IndexOf('$sync["Win11ISOImagePath"] = $null', $finallyIndex) | Should -BeGreaterThan $finallyIndex
    }

    It "retries existing-work discovery after the active job finishes" {
        $script:checkExistingWorkFunction | Should -Match ([regex]::Escape('Invoke-WinUtilWhenIdle -DelayMilliseconds 500'))
        $script:checkExistingWorkFunction | Should -Match ([regex]::Escape('Invoke-WinUtilISOCheckExistingWork'))
        $script:checkExistingWorkFunction | Should -Match ([regex]::Escape('$sync["Win11ISOExistingWorkRetryPending"] = $false'))
    }

    It "reports ISO progress and logging through the shared helpers" {
        $content = Get-Content -Path $script:isoWorkflowPath -Raw
        $usbContent = Get-Content -Path $script:isoUsbWorkflowPath -Raw

        foreach ($source in @($content, $usbContent)) {
            $source | Should -Match ([regex]::Escape('Step-WinUtilJob -Status'))
            $source | Should -Not -Match '(?m)^\s*function (Log|SetProgress)\('
            $source | Should -Not -Match ([regex]::Escape('$sync["WPFTweaksProgressLabel"]'))
        }

        # Every status-log line also lands in the session log
        $content | Should -Match ([regex]::Escape('Write-WinUtilLog -Level $Level -Component "Win11Creator" -Message $Message'))
    }

    It "uses direct GPT NTFS + UEFI:NTFS without Split-WindowsImage or FAT32 4 GB esd block" {
        $usbContent = Get-Content -Path $script:isoUsbWorkflowPath -Raw

        $usbContent | Should -Not -Match ([regex]::Escape('Split-WindowsImage'))
        $usbContent | Should -Not -Match ([regex]::Escape("WinUtil's FAT32 USB format cannot store files larger than 4 GB"))
        $usbContent | Should -Match ([regex]::Escape('-FileSystem NTFS'))
        $usbContent | Should -Match ([regex]::Escape('GptLockedAttributes   = "0x8000000000000000"'))
        $usbContent | Should -Match ([regex]::Escape('GptPreWriteAttributes = "0x8000000000000000"'))
        $usbContent | Should -Not -Match ([regex]::Escape('0xD000000000000000'))
        $usbContent | Should -Not -Match ([regex]::Escape('0xC000000000000000'))
        $usbContent | Should -Match ([regex]::Escape('72683fa1250eeea772d3399277b434d4e55ba8dd0dc926e52d817e701fc2eb9e'))
        $usbContent | Should -Match ([regex]::Escape('Write-VolumeCache'))
        $usbContent | Should -Match ([regex]::Escape('"/J"'))
        $usbContent | Should -Match ([regex]::Escape('/MT:$($constants.UsbRobocopyThreads)'))

        foreach ($isoFile in @($script:isoUsbWorkflowPath, $script:isoWorkflowPath, $script:isoScriptPath)) {
            (Get-Content -LiteralPath $isoFile -Raw) | Should -Not -Match '\$script:'
        }
    }

    It "validates UEFI:NTFS asset inside a clean isolated runspace with only functions and sync" {
        $expectedSize = 1048576
        $expectedHash = '72683fa1250eeea772d3399277b434d4e55ba8dd0dc926e52d817e701fc2eb9e'

        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:isoUsbWorkflowPath, [ref]$tokens, [ref]$errors)
        $errors.Count | Should -Be 0

        $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
        $imgPath = Join-Path $script:repoRoot 'res\uefi-ntfs.img'
        $base64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($imgPath))
        $fakeSync = [Hashtable]::Synchronized(@{ configs = @{ uefiNtfsImgBase64 = $base64 } })
        $iss.Variables.Add((New-Object System.Management.Automation.Runspaces.SessionStateVariableEntry -ArgumentList 'sync', $fakeSync, $null))

        foreach ($fnAst in $ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] }) {
            $iss.Commands.Add((New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry -ArgumentList $fnAst.Name, $fnAst.Body.GetScriptBlock().ToString()))
        }

        $runspace = [runspacefactory]::CreateRunspace($iss)
        try {
            $runspace.Open()
            $ps = [powershell]::Create()
            $ps.Runspace = $runspace
            try {
                [void]$ps.AddScript({
                    $c = Get-WinUtilISOConstants
                    $b = Get-WinUtilUefiNtfsImageBytes
                    $h = Get-WinUtilByteArraySha256 -Bytes $b
                    [pscustomobject]@{
                        ConstantSize       = $c.UefiNtfsImageSize
                        ConstantSha256     = $c.UefiNtfsImageSha256
                        ConstantThreads    = $c.UsbRobocopyThreads
                        DecodedLength      = $b.Length
                        DecodedSha256      = $h
                    }
                })
                $out = $ps.Invoke()
                $ps.HadErrors | Should -BeFalse
                $result = $out | Select-Object -First 1
                $result.ConstantSize | Should -Be $expectedSize
                $result.ConstantSha256 | Should -Be $expectedHash
                $result.ConstantThreads | Should -Be 8
                $result.DecodedLength | Should -Be $expectedSize
                $result.DecodedSha256 | Should -Be $expectedHash
            } finally {
                $ps.Dispose()
            }
        } finally {
            $runspace.Close()
            $runspace.Dispose()
        }
    }

    It "verifies pinned res\uefi-ntfs.img and compiled embedded Base64 SHA-256" {
        $expectedSize = 1048576
        $expectedHash = '72683fa1250eeea772d3399277b434d4e55ba8dd0dc926e52d817e701fc2eb9e'
        $imgPath = Join-Path $script:repoRoot 'res\uefi-ntfs.img'
        Test-Path -LiteralPath $imgPath | Should -BeTrue

        $diskBytes = [IO.File]::ReadAllBytes($imgPath)
        $diskBytes.Length | Should -Be $expectedSize
        $diskHash = (Get-FileHash -LiteralPath $imgPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $diskHash | Should -Be $expectedHash

        $compiledPath = Join-Path $script:repoRoot 'winutil.ps1'
        Test-Path -LiteralPath $compiledPath | Should -BeTrue
        $compiledText = Get-Content -LiteralPath $compiledPath -Raw
        $m = [regex]::Match($compiledText, "(?s)\`$WinUtilUefiNtfsImgBase64\s*=\s*@'\r?\n(.*?)\r?\n'@")
        $m.Success | Should -BeTrue
        $embeddedBytes = [Convert]::FromBase64String($m.Groups[1].Value.Trim())
        $embeddedBytes.Length | Should -Be $expectedSize
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $embeddedHash = ([BitConverter]::ToString($sha.ComputeHash($embeddedBytes))).Replace('-', '').ToLowerInvariant()
        } finally {
            $sha.Dispose()
        }
        $embeddedHash | Should -Be $expectedHash
    }

    It "handles empty byte array and unpartitioned USB disks without throwing" {
        . $script:isoUsbWorkflowPath
        $emptyHash = Get-WinUtilByteArraySha256 -Bytes ([byte[]]@())
        $emptyHash | Should -Be 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'

        Mock Get-Disk {
            [pscustomobject]@{
                Number         = 5
                UniqueId       = 'RAW-USB-01'
                SerialNumber   = 'SN-RAW-01'
                FriendlyName   = 'Raw USB Stick'
                Size           = [int64]16GB
                BusType        = 'USB'
                IsBoot         = $false
                IsSystem       = $false
            }
        }
        Mock Get-Partition { return @() }
        $fp = Get-WinUtilDiskFingerprint -DiskNumber 5
        $fp.DiskNumber | Should -Be 5
        $fp.PartitionLayoutHash | Should -Be $emptyHash
    }

    It "rejects undersized USB disks before diskpart clean runs" {
        . $script:isoUsbWorkflowPath
        { Assert-WinUtilUSBDiskCapacity -DiskNumber 3 -DiskSizeBytes ([int64]32MB) -ContentSizeBytes ([int64]1MB) } | Should -Throw '*too small*'
        { Assert-WinUtilUSBDiskCapacity -DiskNumber 3 -DiskSizeBytes ([int64]2GB) -ContentSizeBytes ([int64]5GB) } | Should -Throw '*too small*'

        $layout = Assert-WinUtilUSBDiskCapacity -DiskNumber 3 -DiskSizeBytes ([int64]16GB) -ContentSizeBytes ([int64]6GB)
        $layout.Part1SizeMB | Should -BeGreaterThan 6144

        $usbText = Get-Content -LiteralPath $script:isoUsbWorkflowPath -Raw
        $capIdx = $usbText.IndexOf('Assert-WinUtilUSBDiskCapacity -DiskNumber')
        $wipeIdx = $usbText.IndexOf('$diskWiped = $true')
        $capIdx | Should -BeGreaterThan -1
        $wipeIdx | Should -BeGreaterThan $capIdx
    }

    It "revalidates every redirect hop against AllowedHosts and HTTPS" {
        . $script:isoScriptPath
        $allowed = @('download.example.com', 'cdn.example.com')

        $visitedHops = [System.Collections.Generic.List[string]]::new()
        $validFinal = Resolve-WinUtilAllowedRedirectUrl -StartUrl 'https://download.example.com/start' -AllowedHosts $allowed -SendRequest {
            param($url)
            $visitedHops.Add($url)
            if ($url -eq 'https://download.example.com/start') {
                return [pscustomobject]@{ StatusCode = 302; Location = 'https://cdn.example.com/file.exe' }
            }
            return [pscustomobject]@{ StatusCode = 200; Location = '' }
        }
        $validFinal | Should -Be 'https://cdn.example.com/file.exe'
        $visitedHops.Count | Should -Be 2

        {
            Resolve-WinUtilAllowedRedirectUrl -StartUrl 'https://download.example.com/start' -AllowedHosts $allowed -SendRequest {
                param($url)
                return [pscustomobject]@{ StatusCode = 302; Location = 'https://evil.example.net/payload.exe' }
            }
        } | Should -Throw '*disallowed host*'

        {
            Resolve-WinUtilAllowedRedirectUrl -StartUrl 'https://download.example.com/start' -AllowedHosts $allowed -SendRequest {
                param($url)
                return [pscustomobject]@{ StatusCode = 302; Location = 'http://cdn.example.com/file.exe' }
            }
        } | Should -Throw '*non-HTTPS*'
    }

    It "aligns unmanaged buffers for FILE_FLAG_NO_BUFFERING raw disk I/O" {
        . $script:isoUsbWorkflowPath
        Initialize-WinUtilRawDiskIOType
        $raw = [IntPtr]::new(4097)
        $aligned = [WinUtil.RawDiskIO]::AlignPointer($raw, 4096)
        ($aligned.ToInt64() % 4096) | Should -Be 0
        $aligned.ToInt64() | Should -Be 8192

        $usbText = Get-Content -LiteralPath $script:isoUsbWorkflowPath -Raw
        $usbText | Should -Match ([regex]::Escape('Marshal.AllocHGlobal'))
        $usbText | Should -Match ([regex]::Escape('Marshal.FreeHGlobal'))
        $usbText | Should -Match ([regex]::Escape('FILE_FLAG_WRITE_THROUGH | FILE_FLAG_NO_BUFFERING'))
    }

    It "runs post-write install image size check in both standard and fast-overlay modes" {
        $usbText = Get-Content -LiteralPath $script:isoUsbWorkflowPath -Raw
        $usbText | Should -Not -Match ([regex]::Escape('if ($fastOverlay -and $destImageSize -ne $sourceImageSize)'))
        $usbText | Should -Match ([regex]::Escape('if ($destImageSize -ne $sourceImageSize)'))
    }

    It "pins uefi-ntfs.img to an immutable commit URL and preserves TLS flags" {
        $compileText = Get-Content -LiteralPath (Join-Path $script:repoRoot 'Compile.ps1') -Raw
        $compileText | Should -Match 'https://raw\.githubusercontent\.com/pbatard/rufus/[0-9a-f]{40}/res/uefi/uefi-ntfs\.img'
        $compileText | Should -Match ([regex]::Escape('-bor [Net.SecurityProtocolType]::Tls12'))

        $isoScriptText = Get-Content -LiteralPath $script:isoScriptPath -Raw
        $isoScriptText | Should -Match ([regex]::Escape('-bor [Net.SecurityProtocolType]::Tls12'))
    }

    It "selects NTFS and 1 MiB UEFI:NTFS partitions by size and role even with an extra MSR partition" {
        . $script:isoUsbWorkflowPath
        $mockPartitions = @(
            [pscustomobject]@{ PartitionNumber = 1; Size = [int64]16MB;   GptType = '{e3c9e316-0b5c-4db8-817d-f92df000b952}'; Type = 'Reserved'; Offset = [int64]17408 },
            [pscustomobject]@{ PartitionNumber = 2; Size = [int64]14GB;   GptType = '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'; Type = 'Basic';    Offset = [int64]17MB },
            [pscustomobject]@{ PartitionNumber = 3; Size = [int64]1MB;    GptType = '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'; Type = 'Basic';    Offset = [int64]14GB }
        )

        $selected = Select-WinUtilUSBPartitions -Partitions $mockPartitions -ExpectedUefiSizeBytes 1048576
        $selected.NtfsPartition.PartitionNumber | Should -Be 2
        $selected.UefiPartition.PartitionNumber | Should -Be 3

        $missingUefi = @($mockPartitions[0], $mockPartitions[1])
        { Select-WinUtilUSBPartitions -Partitions $missingUefi -ExpectedUefiSizeBytes 1048576 } | Should -Throw '*UEFI:NTFS*'

        $dupUefi = @(
            $mockPartitions[1],
            $mockPartitions[2],
            [pscustomobject]@{ PartitionNumber = 4; Size = [int64]1MB; GptType = '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'; Type = 'Basic'; Offset = [int64]15GB }
        )
        { Select-WinUtilUSBPartitions -Partitions $dupUefi -ExpectedUefiSizeBytes 1048576 } | Should -Throw '*UEFI:NTFS*'
    }

    It "rejects stale or missing SourceIsoPath when resuming Fast Overlay work" {
        $script:checkExistingWorkFunction | Should -Match ([regex]::Escape('$manifest.SourceIsoPath -and (Test-Path -LiteralPath $manifest.SourceIsoPath)'))

        $fakeTemp = Join-Path ([IO.Path]::GetTempPath()) "WinUtilResumeTest_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $fakeWork = Join-Path $fakeTemp 'WinUtil_Win11ISO_20261231_000000'
        $fakeOverlay = Join-Path $fakeWork 'overlay'
        New-Item -Path $fakeOverlay -ItemType Directory -Force | Out-Null
        $missingIso = Join-Path $fakeTemp 'does_not_exist.iso'
        $manifestJson = @{ FastOverlay = $true; OverlayDir = $fakeOverlay; SourceIsoPath = $missingIso } | ConvertTo-Json
        Set-Content -LiteralPath (Join-Path $fakeWork 'winutil_overlay.json') -Value $manifestJson -Encoding UTF8

        $origTemp = $env:TEMP
        try {
            $env:TEMP = $fakeTemp
            $sync = @{ Win11ISOContentsDir = $null; Win11ISOWorkDir = $null; Win11ISOImagePath = $null; ActiveJob = $false }
            . ([scriptblock]::Create((Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName 'Get-WinUtilISOOverlayManifest')))
            . ([scriptblock]::Create($script:checkExistingWorkFunction))
            Invoke-WinUtilISOCheckExistingWork
            $sync['Win11ISOContentsDir'] | Should -BeNullOrEmpty
        } finally {
            $env:TEMP = $origTemp
            Remove-Item -LiteralPath $fakeTemp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "dismounts streamed ISO only when newly mounted by the USB write run" {
        . ([scriptblock]::Create((Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName 'Resolve-WinUtilISOSourceDrive')))
        function Write-WinUtilISOLog { param($Message, $Level) }

        $dummyIso = Join-Path ([IO.Path]::GetTempPath()) "WinUtilMountTest_$([guid]::NewGuid().ToString('N').Substring(0,8)).iso"
        Set-Content -LiteralPath $dummyIso -Value 'iso' -Encoding ASCII
        try {
            $script:mockAttached = $true
            $script:mockLetter = 'E'
            function Get-DiskImage { param($ImagePath, $ErrorAction) [pscustomobject]@{ Attached = $script:mockAttached } }
            function Mount-DiskImage { param($ImagePath, $ErrorAction) $script:mockAttached = $true }
            function Get-Volume { process { [pscustomobject]@{ DriveLetter = $script:mockLetter } } }

            # Case 1: Already attached -> MountedByThisCall stays $false
            $mountedFlag1 = [ref]$true
            $drv1 = Resolve-WinUtilISOSourceDrive -IsoPath $dummyIso -MountedByThisCall $mountedFlag1
            $drv1 | Should -Be 'E:'
            $mountedFlag1.Value | Should -BeFalse

            # Case 2: Not attached -> Mounts ISO and sets MountedByThisCall to $true
            $script:mockAttached = $false
            $script:mockLetter = 'F'
            $mountedFlag2 = [ref]$false
            $drv2 = Resolve-WinUtilISOSourceDrive -IsoPath $dummyIso -MountedByThisCall $mountedFlag2
            $drv2 | Should -Be 'F:'
            $mountedFlag2.Value | Should -BeTrue
        } finally {
            Remove-Item -LiteralPath $dummyIso -Force -ErrorAction SilentlyContinue
        }

        $usbText = Get-Content -LiteralPath $script:isoUsbWorkflowPath -Raw
        $usbText | Should -Match ([regex]::Escape('if ($mountedIsoByThisRun.Value -and $mountedIsoPath)'))
        $usbText | Should -Match ([regex]::Escape('Dismount-DiskImage -ImagePath $mountedIsoPath'))
    }

    It "enforces strict negative invariant when hardware bypass is unchecked" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoNoBypass_$([guid]::NewGuid())"
        try {
            New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                -BypassHardwareRequirements $false `
                -InstallEditionId 'Professional'

            $xmlText = (Get-Content -LiteralPath (Join-Path $contentRoot 'autounattend.xml') -Raw) -replace '<!--[\s\S]*?-->', ''
            $xmlText | Should -Not -Match 'LabConfig'
            $xmlText | Should -Not -Match 'BypassTPMCheck'
            $xmlText | Should -Not -Match 'BypassSecureBootCheck'
            $xmlText | Should -Not -Match 'BypassRAMCheck'
            $xmlText | Should -Not -Match 'BypassCPUCheck'
            $xmlText | Should -Not -Match 'BypassStorageCheck'
            $xmlText | Should -Not -Match 'AllowUpgradesWithUnsupportedTPMOrCPU'

            foreach ($scriptName in @('Specialize.ps1', 'WinUtil-PostInstall.ps1', 'FirstLogon.ps1')) {
                $staged = Join-Path $contentRoot "sources\`$OEM`$\`$`$\Setup\Scripts\$scriptName"
                Test-Path -LiteralPath $staged | Should -BeTrue
                $stagedText = Get-Content -LiteralPath $staged -Raw
                $stagedText | Should -Not -Match 'LabConfig|BypassTPMCheck|BypassSecureBootCheck|BypassRAMCheck|BypassCPUCheck|BypassStorageCheck|AllowUpgradesWithUnsupportedTPMOrCPU'
                $tokens = $null
                $errs = $null
                $null = [System.Management.Automation.Language.Parser]::ParseFile($staged, [ref]$tokens, [ref]$errs)
                $errs.Count | Should -Be 0
            }
        } finally {
            Remove-Item -LiteralPath $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "emits all 5 LabConfig bypass keys and MoSetup key when hardware bypass is checked" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoWithBypass_$([guid]::NewGuid())"
        try {
            New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                -BypassHardwareRequirements $true `
                -InstallEditionId 'Professional'

            $xmlText = (Get-Content -LiteralPath (Join-Path $contentRoot 'autounattend.xml') -Raw) -replace '<!--[\s\S]*?-->', ''
            foreach ($key in @('LabConfig', 'BypassTPMCheck', 'BypassSecureBootCheck', 'BypassRAMCheck', 'BypassCPUCheck', 'BypassStorageCheck', 'AllowUpgradesWithUnsupportedTPMOrCPU')) {
                $xmlText | Should -Match ([regex]::Escape($key))
            }
            $postInstall = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\WinUtil-PostInstall.ps1'
            $tokens = $null
            $errs = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile($postInstall, [ref]$tokens, [ref]$errs)
            $errs.Count | Should -Be 0
        } finally {
            Remove-Item -LiteralPath $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "generates valid 3-tier Edge removal script that preserves WebView2" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoEdgeRemoval_$([guid]::NewGuid())"
        try {
            New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                -BypassHardwareRequirements $false `
                -RemoveEdge $true `
                -ReplacementBrowser 'None' `
                -InstallEditionId 'Professional'

            $postInstall = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\WinUtil-PostInstall.ps1'
            $text = Get-Content -LiteralPath $postInstall -Raw

            # All 3 tiers + diagnostics summary
            $text | Should -Match ([regex]::Escape('[EdgeRemoval][Tier 1]'))
            $text | Should -Match ([regex]::Escape('[EdgeRemoval][Tier 2]'))
            $text | Should -Match ([regex]::Escape('[EdgeRemoval][Tier 3]'))
            $text | Should -Match ([regex]::Escape('[EdgeRemoval][Summary]'))

            # Tier 1: dynamic policy unlock + backup/restore + exit-code logging
            $text | Should -Match ([regex]::Escape('IntegratedServicesRegionPolicySet.json'))
            $text | Should -Match ([regex]::Escape('ExitCode=$($proc.ExitCode)'))
            $text | Should -Match ([regex]::Escape('-PassThru'))
            $text | Should -Match ([regex]::Escape('Restored original IntegratedServicesRegionPolicySet.json'))

            # Tier 2: wildcard AppX cleanup excluding WebView
            $text | Should -Match ([regex]::Escape("-like '*MicrosoftEdge*' -and"))
            $text | Should -Match ([regex]::Escape("-notlike '*WebView*'"))

            # Tier 3: conditional trigger, Edge-only services/tasks, surgical Edge+EdgeCore removal
            $text | Should -Match ([regex]::Escape('if ($afterTier2.MsEdgeExes.Count -gt 0)'))
            $text | Should -Match ([regex]::Escape("'edgeupdate', 'edgeupdatem', 'MicrosoftEdgeElevationService'"))
            $text | Should -Match ([regex]::Escape('MicrosoftEdgeUpdateTaskMachine*'))
            $text | Should -Match ([regex]::Escape("'Microsoft\Edge', 'Microsoft\EdgeCore'"))

            # Hard guardrails preserving WebView2 runtime
            $text | Should -Match ([regex]::Escape('{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'))
            $text | Should -Match ([regex]::Escape('EdgeWebView'))
            $text | Should -Match ([regex]::Escape('DoNotUpdateToEdgeWithChromium'))
            $text | Should -Match ([regex]::Escape('{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}'))
            $text | Should -Not -Match ([regex]::Escape("'InstallDefault'"))
            $text | Should -Match ([regex]::Escape('LayoutModification.xml'))

            $tokens = $null
            $errs = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile($postInstall, [ref]$tokens, [ref]$errs)
            $errs.Count | Should -Be 0
        } finally {
            Remove-Item -LiteralPath $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "exposes only verified offline browser installers and fails closed on invalid signatures" {
        . $script:isoScriptPath
        $catalog = @(Get-WinUtilISOBrowserCatalog)
        $catalog.Count | Should -BeGreaterThan 0
        foreach ($b in $catalog) {
            $b.Architecture | Should -Be 'x64'
            $b.ExpectedPublisherCN | Should -Not -BeNullOrEmpty
            $b.MinSizeBytes | Should -BeGreaterOrEqual 20MB
            $b.Url | Should -Match '^https://'
        }

        $fakeFile = Join-Path ([IO.Path]::GetTempPath()) "WinUtilFakeBrowser_$([guid]::NewGuid()).exe"
        try {
            Set-Content -LiteralPath $fakeFile -Value 'unsigned-payload' -Encoding ASCII
            $res = Test-WinUtilAuthenticodePublisher -FilePath $fakeFile -ExpectedPublisherCN 'Mozilla Corporation'
            $res.IsValid | Should -BeFalse
        } finally {
            Remove-Item -LiteralPath $fakeFile -Force -ErrorAction SilentlyContinue
        }
    }

    It "routes unchecked driver injection through Fast Overlay mode without copying full ISO" {
        $script:modifyFunction | Should -Match ([regex]::Escape('$fastOverlay = -not $InjectDrivers'))
        $script:modifyFunction | Should -Match ([regex]::Escape('Join-Path $workDir "overlay"'))
        $script:modifyFunction | Should -Match ([regex]::Escape('Save-WinUtilISOOverlayManifest'))
        $script:exportFunction | Should -Match ([regex]::Escape('Fast Overlay mode detected'))
    }

    It "enforces multi-disk non-auto-select and TOCTOU disk fingerprint abort" {
        $usbContent = Get-Content -Path $script:isoUsbWorkflowPath -Raw
        $usbContent | Should -Match ([regex]::Escape('Select a USB drive...'))
        $usbContent | Should -Match ([regex]::Escape('Test-WinUtilDiskFingerprintMatch'))
        $usbContent | Should -Match ([regex]::Escape('Target disk changed after confirmation'))

        . $script:isoUsbWorkflowPath
        $before = [pscustomobject]@{
            DiskNumber          = 2
            UniqueId            = 'USB-UID-1'
            SerialNumber        = 'ABC123'
            Model               = 'SanDisk'
            Size                = 32000000000
            BusType             = 'USB'
            IsBoot              = $false
            IsSystem            = $false
            PartitionLayoutHash = 'hash1'
        }
        $same = $before.PSObject.Copy()
        (Test-WinUtilDiskFingerprintMatch -Before $before -After $same).IsMatch | Should -BeTrue

        $changed = $before.PSObject.Copy()
        $changed.SerialNumber = 'DIFFERENT'
        $mismatch = Test-WinUtilDiskFingerprintMatch -Before $before -After $changed
        $mismatch.IsMatch | Should -BeFalse
        ($mismatch.Mismatches -join ';') | Should -Match 'SerialNumber'
    }

    It "maps Windows edition names to setup edition IDs" {
        . ([scriptblock]::Create($script:editionIdFunction))

        $cases = @{
            "Windows 11 Home Single Language" = "CoreSingleLanguage"
            "Windows 11 Home N"               = "CoreN"
            "Windows 11 Home"                 = "Core"
            "Windows 11 Pro for Workstations N" = "ProfessionalWorkstationN"
            "Windows 11 Pro for Workstations" = "ProfessionalWorkstation"
            "Windows 11 Pro Education N"      = "ProfessionalEducationN"
            "Windows 11 Pro Education"        = "ProfessionalEducation"
            "Windows 11 Pro N"                = "ProfessionalN"
            "Windows 11 Pro"                  = "Professional"
            "Windows 11 Education N"          = "EducationN"
            "Windows 11 Education"            = "Education"
            "Windows 11 Enterprise LTSC N"    = "EnterpriseSN"
            "Windows 11 Enterprise LTSC"      = "EnterpriseS"
            "Windows 11 Enterprise N"         = "EnterpriseN"
            "Windows 11 Enterprise"           = "Enterprise"
        }

        foreach ($case in $cases.GetEnumerator()) {
            Get-WinUtilEditionIdFromName -EditionName $case.Key | Should -Be $case.Value
        }

        Get-WinUtilEditionIdFromName -EditionName "Windows 11 Unknown Edition" | Should -Be ""
    }

    It "resolves setup edition IDs from image metadata regardless of display language" {
        . ([scriptblock]::Create($script:editionIdFunction))
        . ([scriptblock]::Create($script:imageEditionIdFunction))

        # French display names carry no English token, so only the metadata
        # EditionId can resolve them. Index 9 has no metadata entry and falls
        # through to the English display-name map.
        Set-Item -Path function:global:Get-WindowsImage -Value {
            [CmdletBinding()]
            param($ImagePath, $Index)
            if ($ImagePath -ne 'C:\mock\install.wim') { throw "unexpected image path: $ImagePath" }
            $metadata = @{ 1 = 'Core'; 6 = 'Professional' }
            if (-not $metadata.ContainsKey($Index)) { return $null }
            return [pscustomobject]@{ EditionId = $metadata[$Index] }
        }

        try {
            Get-WinUtilImageEditionId -ImagePath 'C:\mock\install.wim' -ImageIndex 6 -EditionName 'Windows 11 Professionnel' | Should -Be 'Professional'
            Get-WinUtilImageEditionId -ImagePath 'C:\mock\install.wim' -ImageIndex 1 -EditionName 'Windows 11 Famille' | Should -Be 'Core'
            Get-WinUtilImageEditionId -ImagePath 'C:\mock\install.wim' -ImageIndex 6 -EditionName 'Windows 11 Pro' | Should -Be 'Professional'
            Get-WinUtilImageEditionId -ImagePath 'C:\mock\install.wim' -ImageIndex 9 -EditionName 'Windows 11 Pro' | Should -Be 'Professional'
        } finally {
            Remove-Item -Path function:global:Get-WindowsImage -ErrorAction SilentlyContinue
        }
    }

    It "falls back to English display names when image metadata is unavailable" {
        . ([scriptblock]::Create($script:editionIdFunction))
        . ([scriptblock]::Create($script:imageEditionIdFunction))

        Set-Item -Path function:global:Get-WindowsImage -Value {
            [CmdletBinding()]
            param($ImagePath, $Index)
            throw "mock image metadata unavailable for ${ImagePath} index ${Index}"
        }

        try {
            Get-WinUtilImageEditionId -ImagePath 'C:\mock\install.esd' -ImageIndex 3 -EditionName 'Windows 11 Pro' | Should -Be 'Professional'
            Get-WinUtilImageEditionId -ImagePath 'C:\mock\install.esd' -ImageIndex 3 -EditionName 'Windows 11 Professionnel' | Should -Be ''
        } finally {
            Remove-Item -Path function:global:Get-WindowsImage -ErrorAction SilentlyContinue
        }
    }

    It "writes ei.cfg and removes stale PID.txt for the selected edition" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoConfig_$([guid]::NewGuid())"
        $sourcesDir = Join-Path $contentRoot "sources"
        $logs = [System.Collections.Generic.List[string]]::new()
        $logger = { param($message) $logs.Add([string]$message) }

        try {
            New-Item -Path $sourcesDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $sourcesDir "PID.txt") -Value "stale-key" -Encoding UTF8
            Set-Content -Path (Join-Path $sourcesDir "ei.cfg") -Value "stale-cfg" -Encoding UTF8

            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) -InstallEditionId "Professional" -Log $logger

            Test-Path (Join-Path $sourcesDir "PID.txt") | Should -BeFalse
            Test-Path (Join-Path $sourcesDir "ei.cfg") | Should -BeTrue
            (Get-Content -Path (Join-Path $sourcesDir "ei.cfg")) -join "|" |
                Should -Be "[EditionID]|Professional|[Channel]|Retail|[VL]|0"
            ($logs -join "|") | Should -Match "Removed sources\\PID\.txt"
            ($logs -join "|") | Should -Match "Written sources\\ei\.cfg"
        } finally {
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }



    It "adds eligible drivers to one install.wim index and does not create `$WinpeDriver$" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoDrivers_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $logs = [System.Collections.Generic.List[string]]::new()

        New-WinUtilDriverExportHarness -Fixtures @(
            @{ Path = 'system_pkg'; Name = 'chipset.inf'; Class = 'System' },
            @{ Path = 'storage_pkg'; Name = 'iaStorAC.inf'; Class = 'SCSIAdapter' },
            @{ Path = 'scsi_pkg'; Name = 'controller.inf'; Class = 'SCSIAdapter' },
            @{ Path = 'net_pkg'; Name = 'network.inf'; Class = 'Net' },
            @{ Path = 'group_a\duplicate'; Name = 'audio.inf'; Class = 'Media' },
            @{ Path = 'hdx_asusext_apot_g5-tse.inf_amd64_aabbccddeeff0011'; Name = 'hdx_asusext_apot_g5-tse.inf'; Class = 'Extension' },
            @{ Path = 'ntprint.inf_x86_7426e1b60aa62272'; Name = 'ntprint.inf'; Class = 'Printer'; DriverVer = '1/1/2023,10.0.26100.8875' },
            @{ Path = 'ntprint.inf_x86_58e7118cdecb935e'; Name = 'ntprint.inf'; Class = 'Printer'; DriverVer = '6/1/2024,10.0.26100.9168' },
            @{ Path = 'nested_pkg'; Name = 'main.inf'; Class = 'Net' },
            @{ Path = 'nested_pkg\x64'; Name = 'extra.inf'; Class = 'Net' },
            @{ Path = 'net_pkg_v2'; Name = 'network2.inf'; Class = 'Net' }
        )

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath
            $driversInjected = [ref]$false
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' -DriversInjected $driversInjected -Log {
                param($message)
                $logs.Add([string]$message)
            }

            Test-Path (Join-Path $contentRoot '$WinpeDriver$') | Should -BeFalse
            ($logs -join '|') | Should -Match 'Warning: boot.wim was not found'

            @($script:dismCalls | Where-Object { $_ -match '/Mount-Image' }).Count | Should -Be 1
            @($script:dismCalls | Where-Object { $_ -match '/Add-Driver' }).Count | Should -Be 9
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Commit' }).Count | Should -Be 1
            @($script:dismCalls | Where-Object { $_ -match '/Get-WimInfo' }).Count | Should -Be 2
            ($script:dismCalls -join "`n") | Should -Not -Match '/Cleanup-Image|/Export-Image'
            ($logs -join '|') | Should -Match "Added 9 of 9 driver packages"

            # nested_pkg holds INFs at its root and under x64. The root add already recurses
            # into x64, so the subfolder must not get an /Add-Driver call of its own.
            @($script:dismCalls | Where-Object { $_ -match '/Add-Driver' -and $_ -match ([regex]::Escape('nested_pkg')) }).Count | Should -Be 1
            ($script:dismCalls -join "`n") | Should -Not -Match ([regex]::Escape('nested_pkg\x64'))

            [xml]$answerFile = Get-Content -Path (Join-Path $contentRoot 'autounattend.xml') -Raw
            $nsMgr = New-Object System.Xml.XmlNamespaceManager($answerFile.NameTable)
            $nsMgr.AddNamespace('sg', 'https://schneegans.de/windows/unattend-generator/')
            $answerFile.SelectSingleNode('//sg:File[@path="C:\Windows\Setup\Scripts\WinUtil-InstallDrivers.ps1"]', $nsMgr) | Should -BeNullOrEmpty
            ($logs -join '|') | Should -Match 'Exported 10 of 11 driver packages \(1 excluded\)'
            ($logs -join '|') | Should -Match "Excluding stale duplicate driver package '.*ntprint\.inf_x86_7426e1b60aa62272' \(DriverVer 1/1/2023,10\.0\.26100\.8875\) superseded by '.*ntprint\.inf_x86_58e7118cdecb935e' \(DriverVer 6/1/2024,10\.0\.26100\.9168\)"
            ($logs -join '|') | Should -Match 'install.wim metadata validation passed'
            ($logs -join '|') | Should -Match 'DISM mount completed.'
            ($logs -join '|') | Should -Not -Match '100.0%'

            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'hdx_asusext_apot_g5-tse.inf_amd64_aabbccddeeff0011')
            $script:exportRootAtAddDriver | Should -Not -Contain (Join-Path $script:driverExportRoot 'ntprint.inf_x86_7426e1b60aa62272')
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'ntprint.inf_x86_58e7118cdecb935e')
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'system_pkg')
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'group_a\duplicate')
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "injects SCSIAdapter storage drivers into boot.wim index 2 and not `$WinpeDriver`$" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoBootWim_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $bootWim = Join-Path $contentRoot 'sources\boot.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $logs = [System.Collections.Generic.List[string]]::new()

        New-WinUtilDriverExportHarness -Fixtures @(
            @{ Path = 'net_pkg'; Name = 'network.inf'; Class = 'Net' },
            @{ Path = 'scsi_pkg'; Name = 'controller.inf'; Class = 'SCSIAdapter' },
            @{ Path = 'hdc_pkg'; Name = 'ide.inf'; Class = 'HDC' },
            @{ Path = 'name_only_pkg'; Name = 'iaStorAC.inf'; Class = 'System' },
            @{ Path = 'iastorhsacomponent.inf_amd64_1b2a068a8496b6a2'; Name = 'iaStorHsaComponent.inf'; Class = 'SoftwareComponent' },
            @{ Path = 'iastorhsa_ext.inf_amd64_ba71359697f80d4e'; Name = 'iaStorHsa_Ext.inf'; Class = 'Extension' }
        )

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            Set-Content -Path $bootWim -Value 'mock-boot'
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' -Log {
                param($message)
                $logs.Add([string]$message)
            }

            Test-Path (Join-Path $contentRoot '$WinpeDriver$') | Should -BeFalse
            @($script:dismCalls | Where-Object { $_ -match '/Mount-Image' -and $_ -match 'boot\.wim' -and $_ -match '/Index:2' }).Count | Should -Be 1
            @($script:dismCalls | Where-Object { $_ -match '/Mount-Image' -and $_ -match 'install\.wim' }).Count | Should -Be 1
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Commit' }).Count | Should -Be 2

            $bootMountCall = $script:dismCalls | Where-Object { $_ -match '/Mount-Image' -and $_ -match 'boot\.wim' } | Select-Object -First 1
            $installMountCall = $script:dismCalls | Where-Object { $_ -match '/Mount-Image' -and $_ -match 'install\.wim' } | Select-Object -First 1
            $bootMountIndex = [Array]::IndexOf($script:dismCalls.ToArray(), $bootMountCall)
            $installMountIndex = [Array]::IndexOf($script:dismCalls.ToArray(), $installMountCall)
            $bootAdds = @($script:dismCalls[$bootMountIndex..($installMountIndex - 1)] | Where-Object { $_ -match '/Add-Driver' })
            $bootAdds.Count | Should -Be 2
            ($bootAdds -join "`n") | Should -Match ([regex]::Escape('scsi_pkg'))
            ($bootAdds -join "`n") | Should -Match ([regex]::Escape('hdc_pkg'))
            ($bootAdds -join "`n") | Should -Not -Match ([regex]::Escape('net_pkg'))
            ($bootAdds -join "`n") | Should -Not -Match 'iastorhsa'
            ($bootAdds -join "`n") | Should -Not -Match ([regex]::Escape('name_only_pkg'))

            @($script:dismCalls | Where-Object { $_ -match '/Add-Driver' }).Count | Should -Be 8
            ($logs -join '|') | Should -Match 'Added 2 of 2 driver packages to boot.wim'
            ($logs -join '|') | Should -Match 'Added 6 of 6 driver packages to install.wim'
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "injects only the newest duplicate storage package into boot.wim" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoBootWimDedup_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $bootWim = Join-Path $contentRoot 'sources\boot.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $logs = [System.Collections.Generic.List[string]]::new()

        New-WinUtilDriverExportHarness -Fixtures @(
            @{ Path = 'iastorvd.inf_amd64_11111111aaaaaaaa'; Name = 'iaStorVD.inf'; Class = 'SCSIAdapter'; DriverVer = '1/1/2023,20.2.1.1016' },
            @{ Path = 'iastorvd.inf_amd64_22222222bbbbbbbb'; Name = 'iaStorVD.inf'; Class = 'SCSIAdapter'; DriverVer = '6/1/2024,20.2.8.1028' }
        )

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            Set-Content -Path $bootWim -Value 'mock-boot'
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' -Log {
                param($message)
                $logs.Add([string]$message)
            }

            $bootAdds = @($script:dismCalls | Where-Object { $_ -match '/Add-Driver' })
            @($bootAdds | Where-Object { $_ -match '22222222bbbbbbbb' }).Count | Should -Be 2
            @($bootAdds | Where-Object { $_ -match '11111111aaaaaaaa' }).Count | Should -Be 0
            ($logs -join '|') | Should -Match 'Added 1 of 1 driver packages to boot.wim'
            ($logs -join '|') | Should -Match 'Added 1 of 1 driver packages to install.wim'
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "injects Class=Extension driver packages like any other export" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoExtensionInject_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $logs = [System.Collections.Generic.List[string]]::new()

        New-WinUtilDriverExportHarness -Fixtures @(
            @{ Path = 'net_pkg'; Name = 'network.inf'; Class = 'Net' },
            @{ Path = 'ext_pkg_lower'; Name = 'lowercase_extension.inf'; Class = 'extension' },
            @{ Path = 'ext_pkg_quoted'; Name = 'quoted_extension.inf'; Class = '"Extension"' }
        )

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath
            $driversInjected = [ref]$false
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' -DriversInjected $driversInjected -Log {
                param($message)
                $logs.Add([string]$message)
            }

            @($script:dismCalls | Where-Object { $_ -match '/Add-Driver' }).Count | Should -Be 3
            ($logs -join '|') | Should -Match 'Exported 3 of 3 driver packages \(0 excluded\)'
            $driversInjected.Value | Should -BeTrue

            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'ext_pkg_lower')
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'ext_pkg_quoted')
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'net_pkg')
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keeps a stale duplicate folder that contains a retained nested package" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoStaleNestedRetained_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $logs = [System.Collections.Generic.List[string]]::new()

        New-WinUtilDriverExportHarness -Fixtures @(
            @{ Path = 'main.inf_amd64_11111111aaaaaaaa'; Name = 'main.inf'; Class = 'Net'; DriverVer = '1/1/2023,1.0.0.0' },
            @{ Path = 'main.inf_amd64_22222222bbbbbbbb'; Name = 'main.inf'; Class = 'Net'; DriverVer = '6/1/2024,2.0.0.0' },
            @{ Path = 'main.inf_amd64_11111111aaaaaaaa\retained_child'; Name = 'network.inf'; Class = 'Net' }
        )

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath
            $driversInjected = [ref]$false
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' -DriversInjected $driversInjected -Log {
                param($message)
                $logs.Add([string]$message)
            }

            ($logs -join '|') | Should -Match "Excluding stale duplicate driver package '.*main\.inf_amd64_11111111aaaaaaaa' \(DriverVer 1/1/2023,1\.0\.0\.0\) superseded by '.*main\.inf_amd64_22222222bbbbbbbb' \(DriverVer 6/1/2024,2\.0\.0\.0\)"
            ($logs -join '|') | Should -Match "Keeping excluded driver package directory '.*main\.inf_amd64_11111111aaaaaaaa' because it contains a retained nested package"
            @($script:dismCalls | Where-Object { $_ -match '/Add-Driver' }).Count | Should -Be 2
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'main.inf_amd64_11111111aaaaaaaa')
            $script:exportedInfsAtAddDriver | Should -Not -Contain (Join-Path $script:driverExportRoot 'main.inf_amd64_11111111aaaaaaaa\main.inf')
            $script:exportedInfsAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'main.inf_amd64_11111111aaaaaaaa\retained_child\network.inf')
            $driversInjected.Value | Should -BeTrue
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "removes a stale duplicate INF before recursively adding its retained ancestor" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoStaleNestedExcluded_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw

        New-WinUtilDriverExportHarness -Fixtures @(
            @{ Path = 'root_pkg'; Name = 'root.inf'; Class = 'Net' },
            @{ Path = 'root_pkg\dup.inf_amd64_11111111aaaaaaaa'; Name = 'dup.inf'; Class = 'Media'; DriverVer = '1/1/2020,1.0.0.0' },
            @{ Path = 'root_pkg\dup.inf_amd64_22222222bbbbbbbb'; Name = 'dup.inf'; Class = 'Media'; DriverVer = '6/1/2024,2.0.0.0' },
            @{ Path = 'root_pkg\dup.inf_amd64_11111111aaaaaaaa\retained_grandchild'; Name = 'storage.inf'; Class = 'SCSIAdapter' }
        )

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional'

            $addDriverCalls = @($script:dismCalls | Where-Object { $_ -match '/Add-Driver' })
            $addDriverCalls.Count | Should -Be 1
            $addDriverCalls[0] | Should -Match ([regex]::Escape('/Driver:' + (Join-Path $script:driverExportRoot 'root_pkg')))
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'root_pkg\dup.inf_amd64_11111111aaaaaaaa')
            $script:exportedInfsAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'root_pkg\root.inf')
            $script:exportedInfsAtAddDriver | Should -Not -Contain (Join-Path $script:driverExportRoot 'root_pkg\dup.inf_amd64_11111111aaaaaaaa\dup.inf')
            $script:exportedInfsAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'root_pkg\dup.inf_amd64_11111111aaaaaaaa\retained_grandchild\storage.inf')
            $script:exportedInfsAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'root_pkg\dup.inf_amd64_22222222bbbbbbbb\dup.inf')
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keeps packages from different providers even when the INF name and architecture match" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoProviderCollision_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $logs = [System.Collections.Generic.List[string]]::new()

        New-WinUtilDriverExportHarness -Fixtures @(
            @{ Path = 'device.inf_amd64_11111111aaaaaaaa'; Name = 'device.inf'; Class = 'Net'; Provider = 'Contoso'; DriverVer = '1/1/2023,1.0.0.0' },
            @{ Path = 'device.inf_amd64_22222222bbbbbbbb'; Name = 'device.inf'; Class = 'Net'; Provider = 'Fabrikam'; DriverVer = '1/1/2024,2.0.0.0' }
        )

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' -Log {
                param($message)
                $logs.Add([string]$message)
            }

            @($script:dismCalls | Where-Object { $_ -match '/Add-Driver' }).Count | Should -Be 2
            ($logs -join '|') | Should -Match 'Exported 2 of 2 driver packages \(0 excluded\)'
            ($logs -join '|') | Should -Not -Match 'Excluding stale duplicate driver package'

            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'device.inf_amd64_11111111aaaaaaaa')
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'device.inf_amd64_22222222bbbbbbbb')
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "drops stale duplicate driver versions and keeps only the highest DriverVer" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoStaleDedup_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $logs = [System.Collections.Generic.List[string]]::new()

        New-WinUtilDriverExportHarness -Fixtures @(
            # Three-way duplicate mirroring the real ntprint.inf report: only the newest DriverVer should survive.
            @{ Path = 'ntprint.inf_x86_7426e1b60aa62272'; Name = 'ntprint.inf'; Class = 'Printer'; DriverVer = '1/1/2023,10.0.26100.8875' },
            @{ Path = 'ntprint.inf_x86_6688e7b66f8d9fb5'; Name = 'ntprint.inf'; Class = 'Printer'; DriverVer = '1/1/2024,10.0.26100.8972' },
            @{ Path = 'ntprint.inf_x86_58e7118cdecb935e'; Name = 'ntprint.inf'; Class = 'Printer'; DriverVer = '6/1/2024,10.0.26100.9168' },
            # A duplicate pair where one package is missing DriverVer entirely: the parseable one must win.
            @{ Path = 'sample.inf_amd64_11111111aaaaaaaa'; Name = 'sample.inf'; Class = 'Net' },
            @{ Path = 'sample.inf_amd64_22222222bbbbbbbb'; Name = 'sample.inf'; Class = 'Net'; DriverVer = '3/1/2024,1.2.3.4' },
            # A duplicate pair keyed entirely on case-insensitive DriverVer parsing: the uppercase
            # DRIVERVER on the newer package must still be read and win the comparison.
            @{ Path = 'caps.inf_amd64_33333333cccccccc'; Name = 'caps.inf'; Class = 'Net'; DriverVer = '1/1/2020,1.0.0.0'; VersionKeyword = 'driverver' },
            @{ Path = 'caps.inf_amd64_44444444dddddddd'; Name = 'caps.inf'; Class = 'Net'; DriverVer = '1/1/2021,2.0.0.0'; VersionKeyword = 'DRIVERVER' }
        )

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' -Log {
                param($message)
                $logs.Add([string]$message)
            }

            @($script:dismCalls | Where-Object { $_ -match '/Add-Driver' }).Count | Should -Be 3
            ($logs -join '|') | Should -Match 'Exported 3 of 7 driver packages \(4 excluded\)'
            ($logs -join '|') | Should -Match "Excluding stale duplicate driver package '.*ntprint\.inf_x86_7426e1b60aa62272' \(DriverVer 1/1/2023,10\.0\.26100\.8875\) superseded by '.*ntprint\.inf_x86_58e7118cdecb935e'"
            ($logs -join '|') | Should -Match "Excluding stale duplicate driver package '.*ntprint\.inf_x86_6688e7b66f8d9fb5' \(DriverVer 1/1/2024,10\.0\.26100\.8972\) superseded by '.*ntprint\.inf_x86_58e7118cdecb935e'"
            ($logs -join '|') | Should -Match "Excluding stale duplicate driver package '.*sample\.inf_amd64_11111111aaaaaaaa' \(DriverVer unknown\) superseded by '.*sample\.inf_amd64_22222222bbbbbbbb' \(DriverVer 3/1/2024,1\.2\.3\.4\)"
            ($logs -join '|') | Should -Match "Excluding stale duplicate driver package '.*caps\.inf_amd64_33333333cccccccc' \(DriverVer 1/1/2020,1\.0\.0\.0\) superseded by '.*caps\.inf_amd64_44444444dddddddd' \(DriverVer 1/1/2021,2\.0\.0\.0\)"

            $script:exportRootAtAddDriver | Should -Not -Contain (Join-Path $script:driverExportRoot 'ntprint.inf_x86_7426e1b60aa62272')
            $script:exportRootAtAddDriver | Should -Not -Contain (Join-Path $script:driverExportRoot 'ntprint.inf_x86_6688e7b66f8d9fb5')
            $script:exportRootAtAddDriver | Should -Not -Contain (Join-Path $script:driverExportRoot 'sample.inf_amd64_11111111aaaaaaaa')
            $script:exportRootAtAddDriver | Should -Not -Contain (Join-Path $script:driverExportRoot 'caps.inf_amd64_33333333cccccccc')
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'ntprint.inf_x86_58e7118cdecb935e')
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'sample.inf_amd64_22222222bbbbbbbb')
            $script:exportRootAtAddDriver | Should -Contain (Join-Path $script:driverExportRoot 'caps.inf_amd64_44444444dddddddd')
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "discards partial changes and commits the remaining drivers when one package fails to add" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoDriverPartial_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $logs = [System.Collections.Generic.List[string]]::new()
        New-WinUtilDriverExportHarness -Fixtures $script:resilienceDriverFixtures -FailedDriverPath 'group_a\duplicate'

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath
            $driversInjected = [ref]$false
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' -DriversInjected $driversInjected -Log {
                param($message)
                $logs.Add([string]$message)
            }

            @($script:dismCalls | Where-Object { $_ -match '/Mount-Image' }).Count | Should -Be 2
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Commit' }).Count | Should -Be 1
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Discard' }).Count | Should -Be 1

            $lastMountCall = $script:dismCalls | Where-Object { $_ -match '/Mount-Image' } | Select-Object -Last 1
            $lastMountIndex = [Array]::LastIndexOf($script:dismCalls.ToArray(), $lastMountCall)
            $finalMountCalls = @($script:dismCalls[($lastMountIndex + 1)..($script:dismCalls.Count - 1)])
            @($finalMountCalls | Where-Object { $_ -match '/Add-Driver' }).Count | Should -Be ($script:expectedRootPackages - 1)
            ($finalMountCalls -join "`n") | Should -Not -Match ([regex]::Escape('group_a\duplicate'))

            ($logs -join '|') | Should -Match "Added $($script:expectedRootPackages - 1) of $script:expectedRootPackages driver packages"
            ($logs -join '|') | Should -Match 'install.wim metadata validation passed'
            # group_a and group_b share a leaf name, so the warning must name the failing
            # package by its subpath; a leaf-only name would read 'duplicate' and be ambiguous.
            ($logs -join '|') | Should -Match ([regex]::Escape("failed to add driver package 'group_a\duplicate'"))
            ($logs -join '|') | Should -Match ([regex]::Escape('add-driver:group_b\duplicate completed'))
            $driversInjected.Value | Should -BeTrue
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "discards the mount and keeps going when every driver package fails to add" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoDriverAllFail_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $logs = [System.Collections.Generic.List[string]]::new()
        New-WinUtilDriverExportHarness -Fixtures $script:resilienceDriverFixtures -FailAllAddDrivers

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath
            $driversInjected = [ref]$true
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' -DriversInjected $driversInjected -Log {
                param($message)
                $logs.Add([string]$message)
            }

            @($script:dismCalls | Where-Object { $_ -match '/Add-Driver' }).Count | Should -Be $script:expectedRootPackages
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Commit' }).Count | Should -Be 0
            @($script:dismCalls | Where-Object { $_ -match '/Mount-Image' }).Count | Should -Be $script:expectedRootPackages
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Discard' }).Count | Should -Be $script:expectedRootPackages
            @($script:dismCalls | Where-Object { $_ -match '/Get-WimInfo' }).Count | Should -Be 1

            ($logs -join '|') | Should -Match "none of the $script:expectedRootPackages exported driver packages could be added"
            ($logs -join '|') | Should -Not -Match "Added 0 of $script:expectedRootPackages"
            Test-Path (Join-Path $contentRoot '$WinpeDriver$') | Should -BeFalse
            $driversInjected.Value | Should -BeFalse
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "finds exported drivers when the temp path contains wildcard characters" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoDriverGlob_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $logs = [System.Collections.Generic.List[string]]::new()
        New-WinUtilDriverExportHarness -Fixtures $script:resilienceDriverFixtures

        # A Windows account named like "John [Work]" puts wildcard characters in %TEMP%.
        # Get-ChildItem -Path would glob them, find nothing, and abort the whole ISO run.
        $originalTemp = $env:TEMP
        $bracketTemp = Join-Path ([IO.Path]::GetTempPath()) "WinUtil [Glob] $([guid]::NewGuid())"

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            New-Item -Path $bracketTemp -ItemType Directory -Force | Out-Null
            $env:TEMP = $bracketTemp
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' -Log {
                param($message)
                $logs.Add([string]$message)
            }

            ($logs -join '|') | Should -Match "Added $script:expectedRootPackages of $script:expectedRootPackages driver packages"
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Commit' }).Count | Should -Be 1
            ($logs -join '|') | Should -Match ([regex]::Escape('add-driver:nested_pkg completed'))
        } finally {
            $env:TEMP = $originalTemp
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $bracketTemp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "stops when a potentially partial mount cannot be discarded after a package fails" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoDriverDiscardFailure_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        New-WinUtilDriverExportHarness -Fixtures $script:resilienceDriverFixtures -FailAllAddDrivers -FailDiscard

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath

            { Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' } |
                Should -Throw '*Failed to discard the potentially partial install.wim mount after driver package*'

            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Discard' }).Count | Should -Be 2
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Commit' }).Count | Should -Be 0
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "discards a partially mounted install.wim after mount failure" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoMountFailure_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $script:dismCalls = [System.Collections.Generic.List[string]]::new()

        function dism.exe {
            param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments)

            $script:dismCalls.Add(($Arguments -join '|'))
            if ($Arguments -contains '/Get-WimInfo') {
                $global:LASTEXITCODE = 0
                'Languages : en-US'
                'Installation : Client'
                'Edition : Professional'
                'ProductSuite : Terminal Server'
                'ProductType : WinNT'
            } elseif ($Arguments -contains '/Mount-Image') {
                $global:LASTEXITCODE = 50
                'Mount failed'
            } elseif ($Arguments -contains '/Get-MountedImageInfo') {
                $global:LASTEXITCODE = 0
                "Mount Dir : $(Join-Path (Split-Path -Path $contentRoot -Parent) 'wim_mount')"
            } elseif ($Arguments -contains '/Export-Driver') {
                $global:LASTEXITCODE = 0
                Export-WinUtilTestDriverPackage -Arguments $Arguments -Fixtures @(
                    @{ Path = 'storage_pkg'; Name = 'iaStorAC.inf'; Class = 'System' }
                )
            } else {
                $global:LASTEXITCODE = 0
            }
        }

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath

            { Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' } |
                Should -Throw '*DISM mount failed*'

            @($script:dismCalls | Where-Object { $_ -match '/Get-MountedImageInfo' }).Count | Should -Be 1
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Discard' }).Count | Should -Be 1
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "reports a friendly explanation when DISM fails with a known exit code" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoMountFailureKnownCode_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $script:dismCalls = [System.Collections.Generic.List[string]]::new()

        function dism.exe {
            param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments)

            $script:dismCalls.Add(($Arguments -join '|'))
            if ($Arguments -contains '/Get-WimInfo') {
                $global:LASTEXITCODE = 0
                'Languages : en-US'
                'Installation : Client'
                'Edition : Professional'
                'ProductSuite : Terminal Server'
                'ProductType : WinNT'
            } elseif ($Arguments -contains '/Mount-Image') {
                $global:LASTEXITCODE = 112
                'Mount failed'
            } elseif ($Arguments -contains '/Get-MountedImageInfo') {
                $global:LASTEXITCODE = 0
                "Mount Dir : $(Join-Path (Split-Path -Path $contentRoot -Parent) 'wim_mount')"
            } elseif ($Arguments -contains '/Export-Driver') {
                $global:LASTEXITCODE = 0
                Export-WinUtilTestDriverPackage -Arguments $Arguments -Fixtures @(
                    @{ Path = 'storage_pkg'; Name = 'iaStorAC.inf'; Class = 'System' }
                )
            } else {
                $global:LASTEXITCODE = 0
            }
        }

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath

            { Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional' } |
                Should -Throw '*112*Disk is full*'

            @($script:dismCalls | Where-Object { $_ -match '/Get-MountedImageInfo' }).Count | Should -Be 1
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Discard' }).Count | Should -Be 1
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "falls back to the plain exit code for an unmapped DISM failure" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoMountFailureUnknownCode_$([guid]::NewGuid())"
        $installWim = Join-Path $contentRoot 'sources\install.wim'
        $template = Get-Content -Path $script:autoUnattendPath -Raw
        $script:dismCalls = [System.Collections.Generic.List[string]]::new()

        function dism.exe {
            param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments)

            $script:dismCalls.Add(($Arguments -join '|'))
            if ($Arguments -contains '/Get-WimInfo') {
                $global:LASTEXITCODE = 0
                'Languages : en-US'
                'Installation : Client'
                'Edition : Professional'
                'ProductSuite : Terminal Server'
                'ProductType : WinNT'
            } elseif ($Arguments -contains '/Mount-Image') {
                $global:LASTEXITCODE = 999
                'Mount failed'
            } elseif ($Arguments -contains '/Get-MountedImageInfo') {
                $global:LASTEXITCODE = 0
                "Mount Dir : $(Join-Path (Split-Path -Path $contentRoot -Parent) 'wim_mount')"
            } elseif ($Arguments -contains '/Export-Driver') {
                $global:LASTEXITCODE = 0
                Export-WinUtilTestDriverPackage -Arguments $Arguments -Fixtures @(
                    @{ Path = 'storage_pkg'; Name = 'iaStorAC.inf'; Class = 'System' }
                )
            } else {
                $global:LASTEXITCODE = 0
            }
        }

        try {
            New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
            Set-Content -Path $installWim -Value 'mock-wim'
            . $script:isoScriptPath

            $thrown = $null
            try {
                Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 6 -InstallEditionId 'Professional'
            } catch {
                $thrown = $_.Exception.Message
            }
            $thrown | Should -Be 'DISM mount failed with exit code 999.'

            @($script:dismCalls | Where-Object { $_ -match '/Get-MountedImageInfo' }).Count | Should -Be 1
            @($script:dismCalls | Where-Object { $_ -match '/Unmount-Image\|.*\|/Discard' }).Count | Should -Be 1
        } finally {
            Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "does not add driver setup artifacts when injection is disabled" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoNoDrivers_$([guid]::NewGuid())"

        try {
            New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) -InjectCurrentSystemDrivers $false -InstallEditionId 'Core'

            Test-Path (Join-Path $contentRoot '$WinpeDriver$') | Should -BeFalse
            [xml]$answerFile = Get-Content -Path (Join-Path $contentRoot 'autounattend.xml') -Raw
            $nsMgr = New-Object System.Xml.XmlNamespaceManager($answerFile.NameTable)
            $nsMgr.AddNamespace('sg', 'https://schneegans.de/windows/unattend-generator/')
            $answerFile.SelectSingleNode('//sg:File[@path="C:\Windows\Setup\Scripts\WinUtil-InstallDrivers.ps1"]', $nsMgr) | Should -BeNullOrEmpty
        } finally {
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "enables configuration-set fallback when staging OEM setup scripts" {
        $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoFallback_$([guid]::NewGuid())"

        try {
            New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
            . $script:isoScriptPath
            Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) -InstallEditionId 'Core'

            [xml]$answerFile = Get-Content -Path (Join-Path $contentRoot 'autounattend.xml') -Raw
            $nsMgr = New-Object System.Xml.XmlNamespaceManager($answerFile.NameTable)
            $nsMgr.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')

            $answerFile.SelectSingleNode('/u:unattend/u:settings[@pass="windowsPE"]/u:component[@name="Microsoft-Windows-Setup"]/u:UseConfigurationSet', $nsMgr).InnerText |
                Should -Be 'true'
            Test-Path (Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\FirstLogon.ps1') | Should -BeTrue
        } finally {
            Remove-Item -Path $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "attempts winget oscdimg install and exits before export when fallback fails" {
        $content = Get-Content -Path $script:isoWorkflowPath -Raw

        foreach ($expectedText in @(
            'oscdimg.exe not found. Attempting to install via winget...',
            'Install-WinUtilWinget',
            'Get-Command winget',
            '$env:ProgramFiles\WinGet\Packages',
            '$env:ProgramFiles\WinGet\Links\oscdimg.exe',
            'install -e --id Microsoft.OSCDIMG --accept-package-agreements --accept-source-agreements',
            'oscdimg.exe still not found after install attempt.',
            'oscdimg Not Found'
        )) {
            $content | Should -Match ([regex]::Escape($expectedText))
        }

        ([regex]::Matches($content, 'function Get-WinUtilOscdimgPath', 'IgnoreCase')).Count | Should -Be 1
        $content | Should -Match ([regex]::Escape('Write-WinUtilISOLog -Level "WARN" -Message "oscdimg.exe still not found after install attempt."'))

        # The export job stops at the dialog instead of running oscdimg without a binary
        $exportOscdimgIndex = $script:exportFunction.IndexOf('$oscdimg = Get-WinUtilOscdimgPath')
        $exportDialogIndex = $script:exportFunction.IndexOf('oscdimg Not Found', $exportOscdimgIndex)
        $exportRunIndex = $script:exportFunction.IndexOf('Running oscdimg...', $exportOscdimgIndex)

        $exportOscdimgIndex | Should -BeGreaterThan -1
        $exportDialogIndex | Should -BeGreaterThan $exportOscdimgIndex
        $exportRunIndex | Should -BeGreaterThan $exportDialogIndex
        $script:exportFunction | Should -Match ([regex]::Escape('return'))
    }

    Context "FirstLogon update service restoration" {
        BeforeAll {
            [xml]$unattend = Get-Content -LiteralPath $script:autoUnattendPath -Raw
            $firstLogon = $unattend.SelectSingleNode("//*[local-name()='File' and @path='C:\Windows\Setup\Scripts\FirstLogon.ps1']").InnerText
            $tokens = $null
            $parseErrors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($firstLogon, [ref]$tokens, [ref]$parseErrors)
            if ($parseErrors.Count) { throw 'FirstLogon script failed to parse.' }
            $blocks = @($ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -and
                    $node.ScriptBlock.Find({
                        param($command)
                        $command -is [System.Management.Automation.Language.CommandAst] -and
                            $command.GetCommandName() -eq 'Set-Service'
                    }, $false)
            }, $true))
            if ($blocks.Count -ne 1) { throw 'Expected exactly one service restoration block.' }
            # Never execute the surrounding FirstLogon cleanup, downloads, or installer.
            $commands = $blocks[0].ScriptBlock.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst]
            }, $true)
            foreach ($command in $commands) {
                if ($command.GetCommandName() -notin @('reg.exe', 'Set-Service', 'Set-ItemProperty')) {
                    throw "Unexpected command in restoration block: $($command.Extent.Text)"
                }
            }
            $script:restoreServices = $blocks[0].ScriptBlock.GetScriptBlock()
            function reg.exe { param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments) }
        }

        BeforeEach {
            Mock reg.exe { }
            Mock Set-Service { }
            Mock Set-ItemProperty { }
        }

        It "restores ordinary services and writes the protected Medic startup value directly" {
            & $script:restoreServices

            Should -Invoke Set-Service -Times 3 -Exactly
            Should -Invoke Set-Service -Times 1 -Exactly -ParameterFilter { $Name -eq 'BITS' -and $StartupType -eq 'Manual' -and $ErrorAction -eq 'Continue' }
            Should -Invoke Set-Service -Times 1 -Exactly -ParameterFilter { $Name -eq 'wuauserv' -and $StartupType -eq 'Manual' -and $ErrorAction -eq 'Continue' }
            Should -Invoke Set-Service -Times 1 -Exactly -ParameterFilter { $Name -eq 'UsoSvc' -and $StartupType -eq 'Automatic' -and $ErrorAction -eq 'Continue' }
            Should -Invoke Set-Service -Times 0 -Exactly -ParameterFilter { $Name -eq 'WaaSMedicSvc' }
            Should -Invoke Set-ItemProperty -Times 1 -Exactly
            Should -Invoke Set-ItemProperty -Times 1 -Exactly -ParameterFilter {
                $Path -eq 'HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc' -and
                $Name -eq 'Start' -and $Value -eq 3 -and $Type -eq 'DWord' -and $ErrorAction -eq 'Continue'
            }
        }

        It "keeps failures observable while attempting the remaining restoration work" {
            $script:restorationCalls = [System.Collections.Generic.List[string]]::new()
            Mock Set-Service {
                param($Name, $ErrorAction)
                $script:restorationCalls.Add($Name)
                if ($script:restorationCalls.Count -eq 1) {
                    Write-Error 'simulated service restoration failure' -ErrorAction $ErrorAction
                }
            }
            Mock Set-ItemProperty {
                param($ErrorAction)
                $script:restorationCalls.Add('Medic registry')
                Write-Error 'simulated Medic registry failure' -ErrorAction $ErrorAction
            }

            $output = @(& $script:restoreServices 2>&1)
            $failures = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
            $failures.Count | Should -Be 2
            $failures[0].Exception.Message | Should -Be 'simulated service restoration failure'
            $failures[1].Exception.Message | Should -Be 'simulated Medic registry failure'
            $script:restorationCalls.Count | Should -Be 4
            @($script:restorationCalls | Select-Object -First 3 | Sort-Object) | Should -Be @('BITS', 'UsoSvc', 'wuauserv')
            $script:restorationCalls[3] | Should -Be 'Medic registry'
        }
    }

    Context "Post-install and host temp cleanup" {
        It "generates FirstLogon and WinUtil-PostInstall scripts with guaranteed cleanup and zero AST errors" {
            $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilIsoCleanup_$([guid]::NewGuid())"
            try {
                New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
                . $script:isoScriptPath
                Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                    -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                    -BypassHardwareRequirements $false `
                    -RemoveEdge $true `
                    -ReplacementBrowser 'None' `
                    -InstallEditionId 'Professional'

                $firstLogonPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\FirstLogon.ps1'
                $postInstallPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\WinUtil-PostInstall.ps1'

                foreach ($scriptPath in @($firstLogonPath, $postInstallPath)) {
                    Test-Path -LiteralPath $scriptPath | Should -BeTrue
                    $tokens = $null
                    $errs = $null
                    $null = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$errs)
                    $errs.Count | Should -Be 0
                }

                $firstLogonText = Get-Content -LiteralPath $firstLogonPath -Raw
                $waitIdx = $firstLogonText.IndexOf('UserOnce.complete')
                $cleanupIdx = $firstLogonText.IndexOf('WinUtil final post-install cleanup')
                $restartIdx = $firstLogonText.IndexOf('Restart-Computer -Force')

                $waitIdx | Should -BeGreaterThan -1
                $cleanupIdx | Should -BeGreaterThan $waitIdx
                $restartIdx | Should -BeGreaterThan $cleanupIdx

                $firstLogonText | Should -Match ([regex]::Escape("Where-Object { `$_.Name -ne 'WinUtil-PostInstall.log' }"))
                $firstLogonText | Should -Match ([regex]::Escape("Join-Path `$setupScriptsDir 'Browsers'"))
                $firstLogonText | Should -Match ([regex]::Escape("Unregister-ScheduledTask -TaskName 'UnlockStartLayout'"))
                $firstLogonText | Should -Match ([regex]::Escape('C:\Users\Default\NTUSER.DAT'))
                $firstLogonText | Should -Match ([regex]::Escape('reg.exe unload $cleanupDefaultHive'))
                $firstLogonText | Should -Match ([regex]::Escape("RunOnce"))
                $firstLogonText | Should -Match ([regex]::Escape("StartLayoutFile"))
                $firstLogonText | Should -Match ([regex]::Escape("LockedStartLayout"))
                $firstLogonText | Should -Match ([regex]::Escape("UserOnce.log"))
                $firstLogonText | Should -Match ([regex]::Escape("ViVeTool.zip"))
                $firstLogonText | Should -Match ([regex]::Escape("Join-Path `$env:TEMP 'ViVeTool'"))
                $firstLogonText | Should -Match ([regex]::Escape("sole retained diagnostic log: C:\Windows\Setup\Scripts\WinUtil-PostInstall.log"))

                # Ensure ViVeTool download/extract/run in template is wrapped in try/finally
                $firstLogonText | Should -Match '(?s)ViVeTool\.zip.*?try\s*\{.*?finally\s*\{.*?Remove-Item -LiteralPath \$viveZip, \$viveDir -Recurse -Force'

                $postInstallText = Get-Content -LiteralPath $postInstallPath -Raw
                $modFlagIdx = $postInstallText.IndexOf('$regionPolicyModified = $true')
                $writeAllIdx = $postInstallText.IndexOf('[System.IO.File]::WriteAllText($regionPolicyPath')
                $modFlagIdx | Should -BeGreaterThan -1
                $writeAllIdx | Should -BeGreaterThan $modFlagIdx

                $postInstallText | Should -Match ([regex]::Escape('$regionPolicyBackup = "$regionPolicyPath.winutil.bak"'))
                $postInstallText | Should -Match ([regex]::Escape('Remove-Item -LiteralPath $regionPolicyBackup -Force -ErrorAction SilentlyContinue'))
                $postInstallText | Should -Match ([regex]::Escape('$createdLegacyStubDir'))
                $postInstallText | Should -Match ([regex]::Escape('msedge_installer.log'))
                $postInstallText | Should -Match '(?s)HKU\\WinUtilDefault.*?try\s*\{.*?finally\s*\{.*?reg\.exe unload \$defaultHive'

                # Browser install block cleans WinUtil-AppAssoc.xml and Browsers folder in finally
                $isoScriptText = Get-Content -LiteralPath $script:isoScriptPath -Raw
                $isoScriptText | Should -Match '(?s)finally\s*\{\s*Remove-Item -LiteralPath `\$appAssocPath -Force -ErrorAction SilentlyContinue\s*Remove-Item -LiteralPath `\$browsersDir -Recurse -Force -ErrorAction SilentlyContinue'
            } finally {
                Remove-Item -LiteralPath $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "removes DISM driver export log and staging folders in both success and failure runs" {
            $isolatedTemp = Join-Path ([IO.Path]::GetTempPath()) "WinUtilDismTemp_$([guid]::NewGuid())"
            $contentRoot = Join-Path $isolatedTemp 'content'
            $installWim = Join-Path $contentRoot 'sources\install.wim'
            $template = Get-Content -Path $script:autoUnattendPath -Raw
            $originalTemp = $env:TEMP

            try {
                New-Item -Path (Split-Path $installWim -Parent) -ItemType Directory -Force | Out-Null
                Set-Content -Path $installWim -Value 'mock-wim'
                $env:TEMP = $isolatedTemp

                New-WinUtilDriverExportHarness -Fixtures @(
                    @{ Path = 'net_pkg'; Name = 'network.inf'; Class = 'Net' }
                )
                # Ensure mock /Export-Driver creates a real log file at /LogPath: to verify cleanup deletes it
                $script:origDism = ${function:global:dism.exe}
                Set-Item -Path function:global:dism.exe -Value {
                    param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments)
                    $logArg = @($Arguments | Where-Object { $_ -like '/LogPath:*' }) | Select-Object -First 1
                    if ($logArg) {
                        $lp = $logArg.Substring('/LogPath:'.Length)
                        [System.IO.File]::WriteAllText($lp, 'mock dism log')
                    }
                    & $script:origDism @Arguments
                }
                . $script:isoScriptPath
                Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 1 -InstallEditionId 'Professional'

                @(Get-ChildItem -LiteralPath $isolatedTemp -Filter 'WinUtil_DismDriverExport_*.log' -ErrorAction SilentlyContinue).Count | Should -Be 0
                @(Get-ChildItem -LiteralPath $isolatedTemp -Filter 'WinUtil_DriverExport_*' -ErrorAction SilentlyContinue).Count | Should -Be 0

                # Failure path
                New-WinUtilDriverExportHarness -Fixtures @(
                    @{ Path = 'net_pkg'; Name = 'network.inf'; Class = 'Net' }
                ) -FailAllAddDrivers -FailDiscard
                $script:origDismFail = ${function:global:dism.exe}
                Set-Item -Path function:global:dism.exe -Value {
                    param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments)
                    $logArg = @($Arguments | Where-Object { $_ -like '/LogPath:*' }) | Select-Object -First 1
                    if ($logArg) {
                        $lp = $logArg.Substring('/LogPath:'.Length)
                        [System.IO.File]::WriteAllText($lp, 'mock dism log')
                    }
                    & $script:origDismFail @Arguments
                }
                { Invoke-WinUtilISOScript -ISOContentsDir $contentRoot -AutoUnattendXml $template -InjectCurrentSystemDrivers $true -InstallImagePath $installWim -InstallImageIndex 1 -InstallEditionId 'Professional' } | Should -Throw

                @(Get-ChildItem -LiteralPath $isolatedTemp -Filter 'WinUtil_DismDriverExport_*.log' -ErrorAction SilentlyContinue).Count | Should -Be 0
                @(Get-ChildItem -LiteralPath $isolatedTemp -Filter 'WinUtil_DriverExport_*' -ErrorAction SilentlyContinue).Count | Should -Be 0
            } finally {
                $env:TEMP = $originalTemp
                Remove-Item Function:\dism.exe -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $isolatedTemp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "cleans up host working directory via Clear-WinUtilISOWorkDir and wires it into ISO export and USB write" {
            . ([scriptblock]::Create((Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName 'Clear-WinUtilISOWorkDir')))
            function Write-WinUtilISOLog { param($Message, $Level) }

            $fakeWorkDir = Join-Path ([IO.Path]::GetTempPath()) "WinUtil_Win11ISO_CleanupTest_$([guid]::NewGuid().ToString('N').Substring(0,8))"
            New-Item -Path (Join-Path $fakeWorkDir 'overlay') -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $fakeWorkDir 'overlay\dummy.txt') -Value 'test' -Encoding ASCII

            $sync = @{
                Win11ISOWorkDir     = $fakeWorkDir
                Win11ISOContentsDir = (Join-Path $fakeWorkDir 'overlay')
                Win11ISOImagePath   = $null
                Win11ISODriveLetter = 'E:'
                Win11ISOWimPath     = 'E:\sources\install.wim'
                Win11ISOImageInfo   = @()
            }

            Clear-WinUtilISOWorkDir -WorkDir $fakeWorkDir
            Test-Path -LiteralPath $fakeWorkDir | Should -BeFalse
            $sync['Win11ISOWorkDir'] | Should -BeNullOrEmpty
            $sync['Win11ISOContentsDir'] | Should -BeNullOrEmpty

            $script:exportFunction | Should -Match ([regex]::Escape('Clear-WinUtilISOWorkDir -WorkDir $WorkDir'))
            $script:exportFunction | Should -Match ([regex]::Escape('$mountedIsoByThisRun'))
            $script:exportFunction | Should -Match ([regex]::Escape('$tempMaterializedDir'))
            $script:exportFunction | Should -Match ([regex]::Escape('if ($tempMaterializedDir -and (Test-Path -LiteralPath $tempMaterializedDir))'))

            $script:writeUsbFunction | Should -Match ([regex]::Escape('Clear-WinUtilISOWorkDir -WorkDir $WorkDir'))
        }
    }

    Context "Custom installer bundling" {
        It "does not create Desktop Installers staging directory when no custom installers are provided" {
            $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilCustomNoop_$([guid]::NewGuid())"
            try {
                New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
                . $script:isoScriptPath
                Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                    -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                    -InstallEditionId 'Professional'

                $installersDir = Join-Path $contentRoot 'sources\$OEM$\$Docs\Public\Desktop\Installers'
                Test-Path -LiteralPath $installersDir | Should -BeFalse
            } finally {
                Remove-Item -LiteralPath $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "stages .exe and .msi files, handles duplicate names, validates extensions, and leaves them untouched by FirstLogon" {
            $tempRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilCustomBundle_$([guid]::NewGuid())"
            $contentRoot = Join-Path $tempRoot 'overlay'
            $dirA = Join-Path $tempRoot 'dirA'
            $dirB = Join-Path $tempRoot 'dirB'
            try {
                New-Item -Path $contentRoot, $dirA, $dirB -ItemType Directory -Force | Out-Null
                $exeA = Join-Path $dirA 'app.exe'
                $msiA = Join-Path $dirA 'tool.msi'
                $exeB = Join-Path $dirB 'app.exe'
                $badTxt = Join-Path $dirA 'notes.txt'
                [IO.File]::WriteAllText($exeA, 'exe-payload-alpha')
                [IO.File]::WriteAllText($msiA, 'msi-payload-tool')
                [IO.File]::WriteAllText($exeB, 'exe-payload-beta-longer')
                [IO.File]::WriteAllText($badTxt, 'not-an-installer')

                . $script:isoScriptPath
                Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                    -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                    -CustomInstallers @($exeA, $msiA, $exeB) `
                    -InstallEditionId 'Professional'

                $installersDir = Join-Path $contentRoot 'sources\$OEM$\$Docs\Public\Desktop\Installers'
                Test-Path -LiteralPath $installersDir | Should -BeTrue
                [IO.File]::ReadAllText((Join-Path $installersDir 'app.exe')) | Should -Be 'exe-payload-alpha'
                [IO.File]::ReadAllText((Join-Path $installersDir 'tool.msi')) | Should -Be 'msi-payload-tool'
                [IO.File]::ReadAllText((Join-Path $installersDir 'app (2).exe')) | Should -Be 'exe-payload-beta-longer'

                # Original source files must remain untouched
                Test-Path -LiteralPath $exeA | Should -BeTrue
                Test-Path -LiteralPath $msiA | Should -BeTrue
                Test-Path -LiteralPath $exeB | Should -BeTrue

                # Unsupported extensions and missing files must fail closed
                { Copy-WinUtilISOCustomInstallers -ContentRoot $contentRoot -InstallerPaths @($badTxt) } | Should -Throw '*Unsupported custom installer file type*'
                { Copy-WinUtilISOCustomInstallers -ContentRoot $contentRoot -InstallerPaths @((Join-Path $dirA 'missing.exe')) } | Should -Throw '*not found*'

                # FirstLogon and WinUtil-PostInstall must parse cleanly, never execute Desktop\Installers, and never delete it
                $firstLogonPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\FirstLogon.ps1'
                $postInstallPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\WinUtil-PostInstall.ps1'
                foreach ($scriptPath in @($firstLogonPath, $postInstallPath)) {
                    $tokens = $null; $errs = $null
                    $null = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$errs)
                    $errs.Count | Should -Be 0
                    (Get-Content -LiteralPath $scriptPath -Raw) | Should -Not -Match ([regex]::Escape('Public\Desktop\Installers'))
                }
            } finally {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "accounts for bundled custom installer sizes in the USB pre-wipe capacity check" {
            $tempRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilCustomCap_$([guid]::NewGuid())"
            $sourceDir = Join-Path $tempRoot 'iso'
            $overlayDir = Join-Path $tempRoot 'overlay'
            $instDir = Join-Path $overlayDir 'sources\$OEM$\$Docs\Public\Desktop\Installers'
            try {
                New-Item -Path $sourceDir, $instDir -ItemType Directory -Force | Out-Null
                [IO.File]::WriteAllBytes((Join-Path $sourceDir 'base.bin'), (New-Object byte[] (50MB)))
                [IO.File]::WriteAllBytes((Join-Path $instDir 'game.exe'), (New-Object byte[] (30MB)))

                . $script:isoUsbWorkflowPath
                $sizeInfo = Get-WinUtilUSBTotalContentBytes -StreamSource $sourceDir -OverlayDir $overlayDir
                $sizeInfo.SourceBytes | Should -Be (50MB)
                $sizeInfo.OverlayBytes | Should -Be (30MB)
                $sizeInfo.CustomInstallerBytes | Should -Be (30MB)
                $sizeInfo.TotalBytes | Should -Be (80MB)

                # Disk that fits base ISO (50 MB + 32 MB overhead = 82 MB) but NOT ISO + bundled installer (80 MB + 32 MB = 112 MB)
                $diskSizeBytes = [int64]100MB
                { Assert-WinUtilUSBDiskCapacity -DiskNumber 4 -DiskSizeBytes $diskSizeBytes -ContentSizeBytes $sizeInfo.SourceBytes } | Should -Not -Throw
                { Assert-WinUtilUSBDiskCapacity -DiskNumber 4 -DiskSizeBytes $diskSizeBytes -ContentSizeBytes $sizeInfo.TotalBytes -CustomInstallerBytes $sizeInfo.CustomInstallerBytes } | Should -Throw '*too small*bundled custom installers*'

                $usbText = Get-Content -LiteralPath $script:isoUsbWorkflowPath -Raw
                $usbText | Should -Match ([regex]::Escape('Get-WinUtilUSBTotalContentBytes'))
                $usbText.IndexOf('Get-WinUtilUSBTotalContentBytes') | Should -BeLessThan ($usbText.IndexOf('$diskWiped = $true'))
            } finally {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "removes staged custom installer copies during Clear-WinUtilISOWorkDir without touching original source files" {
            . ([scriptblock]::Create((Get-WinUtilFunctionText -Path $script:isoWorkflowPath -FunctionName 'Clear-WinUtilISOWorkDir')))
            function Write-WinUtilISOLog { param($Message, $Level) }

            $tempRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilCustomCleanup_$([guid]::NewGuid())"
            $origFile = Join-Path $tempRoot 'my_setup.exe'
            $workDir = Join-Path $tempRoot 'WinUtil_Win11ISO_CustomTest'
            $stagedDir = Join-Path $workDir 'overlay\sources\$OEM$\$Docs\Public\Desktop\Installers'
            try {
                New-Item -Path $stagedDir -ItemType Directory -Force | Out-Null
                [IO.File]::WriteAllText($origFile, 'original-user-installer')
                Copy-Item -LiteralPath $origFile -Destination (Join-Path $stagedDir 'my_setup.exe') -Force

                $sync = @{
                    Win11ISOWorkDir          = $workDir
                    Win11ISOContentsDir      = (Join-Path $workDir 'overlay')
                    Win11ISOImagePath        = $null
                    Win11ISODriveLetter      = 'E:'
                    Win11ISOWimPath          = 'E:\sources\install.wim'
                    Win11ISOImageInfo        = @()
                    Win11ISOCustomInstallers = @($origFile)
                }

                Clear-WinUtilISOWorkDir -WorkDir $workDir
                Test-Path -LiteralPath $workDir | Should -BeFalse
                Test-Path -LiteralPath $origFile | Should -BeTrue
                [IO.File]::ReadAllText($origFile) | Should -Be 'original-user-installer'
            } finally {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context "Vietnamese language and Telex keyboard" {
        It "produces zero changes when set to None (Default)" {
            $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilViNone_$([guid]::NewGuid())"
            try {
                New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
                . $script:isoScriptPath
                Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                    -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                    -VietnameseOption 'None (Default)' `
                    -InstallEditionId 'Professional'

                foreach ($scriptName in @('UserOnce.ps1', 'WinUtil-PostInstall.ps1', 'FirstLogon.ps1')) {
                    $p = Join-Path $contentRoot "sources\`$OEM`$\`$`$\Setup\Scripts\$scriptName"
                    $text = Get-Content -LiteralPath $p -Raw
                    $text | Should -Not -Match '042A'
                    $text | Should -Not -Match 'vi-VN'
                    $text | Should -Not -Match 'Install-Language'
                    $tokens = $null; $errs = $null
                    $null = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$tokens, [ref]$errs)
                    $errs.Count | Should -Be 0
                }
            } finally {
                Remove-Item -LiteralPath $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "configures vi-VN Telex keyboard only without legacy layout or Install-Language" {
            $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilViTelex_$([guid]::NewGuid())"
            $telexTip = '042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{5FB02EC5-0A77-4684-B4FA-DEF8A2195628}'
            $legacyLayout = '042A:0000042A'
            $numberKeyTip = '042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{591AE943-56BE-48F6-8966-06B43915CC5A}'
            try {
                New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
                . $script:isoScriptPath
                Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                    -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                    -VietnameseOption 'Vietnamese Telex keyboard only' `
                    -InstallEditionId 'Professional'

                $userOncePath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\UserOnce.ps1'
                $postInstallPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\WinUtil-PostInstall.ps1'
                $firstLogonPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\FirstLogon.ps1'

                foreach ($p in @($userOncePath, $postInstallPath, $firstLogonPath)) {
                    $tokens = $null; $errs = $null
                    $null = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$tokens, [ref]$errs)
                    $errs.Count | Should -Be 0
                }

                $userOnceText = Get-Content -LiteralPath $userOncePath -Raw
                $userOnceText | Should -Match ([regex]::Escape($telexTip))
                $userOnceText | Should -Match ([regex]::Escape($legacyLayout))
                $userOnceText | Should -Match ([regex]::Escape($numberKeyTip))
                $userOnceText | Should -Match ([regex]::Escape('Set-WinUserLanguageList -LanguageList $langList -Force'))
                $userOnceText.IndexOf($telexTip) | Should -BeLessThan ($userOnceText.IndexOf('$completionDir ='))

                $firstLogonText = Get-Content -LiteralPath $firstLogonPath -Raw
                foreach ($forbidden in @('Install-Language', 'Set-SystemPreferredUILanguage', 'Set-WinUILanguageOverride', 'Set-WinSystemLocale')) {
                    $userOnceText | Should -Not -Match ([regex]::Escape($forbidden))
                    $firstLogonText | Should -Not -Match ([regex]::Escape($forbidden))
                }

                $firstLogonText | Should -Match ([regex]::Escape('Copy-UserInternationalSettingsToSystem -WelcomeScreen $true -NewUser $true'))
                $firstLogonText | Should -Match ([regex]::Escape('[Vietnamese][TelexOnly]'))
                $firstLogonText | Should -Match ([regex]::Escape('WinUtil-PostInstall.log'))
                $firstLogonText.IndexOf('[Vietnamese][TelexOnly]') | Should -BeGreaterThan ($firstLogonText.IndexOf('UserOnce.complete'))
                $firstLogonText.IndexOf('[Vietnamese][TelexOnly]') | Should -BeLessThan ($firstLogonText.IndexOf('WinUtil final post-install cleanup'))
                $firstLogonText.IndexOf('WinUtil final post-install cleanup') | Should -BeLessThan ($firstLogonText.IndexOf('Restart-Computer -Force'))
            } finally {
                Remove-Item -LiteralPath $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "configures full vi-VN language pack + Telex with offline fallback and preserves cleanup" {
            $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilViFull_$([guid]::NewGuid())"
            $telexTip = '042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{5FB02EC5-0A77-4684-B4FA-DEF8A2195628}'
            $legacyLayout = '042A:0000042A'
            try {
                New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
                . $script:isoScriptPath
                Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                    -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                    -VietnameseOption 'Full Vietnamese language pack + Telex' `
                    -InstallEditionId 'Professional'

                $userOncePath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\UserOnce.ps1'
                $postInstallPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\WinUtil-PostInstall.ps1'
                $firstLogonPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\FirstLogon.ps1'

                foreach ($p in @($userOncePath, $postInstallPath, $firstLogonPath)) {
                    $tokens = $null; $errs = $null
                    $null = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$tokens, [ref]$errs)
                    $errs.Count | Should -Be 0
                }

                $firstLogonText = Get-Content -LiteralPath $firstLogonPath -Raw
                $firstLogonText | Should -Match ([regex]::Escape("Install-Language -Language 'vi-VN'"))
                $firstLogonText | Should -Match ([regex]::Escape("Set-SystemPreferredUILanguage -Language 'vi-VN'"))
                $firstLogonText | Should -Match ([regex]::Escape("Set-WinUILanguageOverride -Language 'vi-VN'"))
                $firstLogonText | Should -Match ([regex]::Escape('Copy-UserInternationalSettingsToSystem -WelcomeScreen $true -NewUser $true'))
                $firstLogonText | Should -Match ([regex]::Escape($telexTip))
                $firstLogonText | Should -Match ([regex]::Escape($legacyLayout))
                $firstLogonText | Should -Match ([regex]::Escape('Fallback to Telex-only'))
                $firstLogonText | Should -Match ([regex]::Escape('WinUtil-PostInstall.log'))
                $firstLogonText | Should -Not -Match ([regex]::Escape('Set-WinSystemLocale'))

                $waitIdx = $firstLogonText.IndexOf('UserOnce.complete')
                $installIdx = $firstLogonText.IndexOf("Install-Language -Language 'vi-VN'")
                $cleanupIdx = $firstLogonText.IndexOf('WinUtil final post-install cleanup')
                $restartIdx = $firstLogonText.IndexOf('Restart-Computer -Force')
                $installIdx | Should -BeGreaterThan $waitIdx
                $cleanupIdx | Should -BeGreaterThan $installIdx
                $restartIdx | Should -BeGreaterThan $cleanupIdx
            } finally {
                Remove-Item -LiteralPath $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "rejects unsupported Vietnamese language/keyboard options" {
            . $script:isoScriptPath
            { Resolve-WinUtilISOVietnameseMode -Option 'InvalidOption' } | Should -Throw '*Unsupported Vietnamese*'
        }
    }

    Context "Taskbar alignment and OneDrive/CloudContent hardening" {
        It "defaults TaskbarAl to 0 for Left (WinUtil Default) and hardens OneDrive and CloudContent policies" {
            $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilTaskbarLeft_$([guid]::NewGuid())"
            try {
                New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
                . $script:isoScriptPath
                Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                    -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                    -TaskbarAlignment 'Left (WinUtil Default)' `
                    -InstallEditionId 'Professional'

                $defaultUserPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\DefaultUser.ps1'
                $postInstallPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\WinUtil-PostInstall.ps1'
                $firstLogonPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\FirstLogon.ps1'

                foreach ($p in @($defaultUserPath, $postInstallPath, $firstLogonPath)) {
                    $tokens = $null; $errs = $null
                    $null = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$tokens, [ref]$errs)
                    $errs.Count | Should -Be 0
                }

                $defaultUserText = Get-Content -LiteralPath $defaultUserPath -Raw
                $defaultUserText | Should -Match '/v\s+TaskbarAl\s+/t\s+REG_DWORD\s+/d\s+0\b'
                $defaultUserText | Should -Not -Match '/v\s+TaskbarAl\s+/t\s+REG_DWORD\s+/d\s+1\b'

                $postInstallText = Get-Content -LiteralPath $postInstallPath -Raw
                $postInstallText | Should -Match ([regex]::Escape("Set-WinUtilRegistryValue 'HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive' 'DisableFileSyncNGSC' 'REG_DWORD' '1'"))
                ([regex]::Matches($postInstallText, 'DisableWindowsConsumerFeatures')).Count | Should -Be 1

                $firstLogonText = Get-Content -LiteralPath $firstLogonPath -Raw
                $firstLogonText | Should -Match '/v\s+DisableFileSyncNGSC\s+/t\s+REG_DWORD\s+/d\s+1\b'
                $firstLogonText | Should -Not -Match '/v\s+DisableFileSyncNGSC\s+/t\s+REG_DWORD\s+/d\s+0\b'
                $firstLogonText | Should -Match ([regex]::Escape('WinUtil final post-install cleanup'))
            } finally {
                Remove-Item -LiteralPath $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "sets TaskbarAl to 1 for Center (Windows 11 Default)" {
            $contentRoot = Join-Path ([IO.Path]::GetTempPath()) "WinUtilTaskbarCenter_$([guid]::NewGuid())"
            try {
                New-Item -Path $contentRoot -ItemType Directory -Force | Out-Null
                . $script:isoScriptPath
                Invoke-WinUtilISOScript -ISOContentsDir $contentRoot `
                    -AutoUnattendXml (Get-Content -Path $script:autoUnattendPath -Raw) `
                    -TaskbarAlignment 'Center (Windows 11 Default)' `
                    -InstallEditionId 'Professional'

                $defaultUserPath = Join-Path $contentRoot 'sources\$OEM$\$$\Setup\Scripts\DefaultUser.ps1'
                $tokens = $null; $errs = $null
                $null = [System.Management.Automation.Language.Parser]::ParseFile($defaultUserPath, [ref]$tokens, [ref]$errs)
                $errs.Count | Should -Be 0

                $defaultUserText = Get-Content -LiteralPath $defaultUserPath -Raw
                $defaultUserText | Should -Match '/v\s+TaskbarAl\s+/t\s+REG_DWORD\s+/d\s+1\b'
                $defaultUserText | Should -Not -Match '/v\s+TaskbarAl\s+/t\s+REG_DWORD\s+/d\s+0\b'
            } finally {
                Remove-Item -LiteralPath $contentRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "rejects unsupported taskbar alignment options" {
            . $script:isoScriptPath
            { Resolve-WinUtilISOTaskbarAlignmentValue -Alignment 'Top' } | Should -Throw '*Unsupported taskbar alignment*'
        }
    }

    Context "Partition 2 UEFI:NTFS lock-before-write ordering" {
        It "locks Partition 2 with NO_DRIVE_LETTER immediately at creation and performs no diskpart or Update-Disk rescan after raw write" {
            $writeUsbText = Get-WinUtilFunctionText -Path $script:isoUsbWorkflowPath -FunctionName "Invoke-WinUtilISOWriteUSB"

            # Initial partitioning script must create Partition 2 and immediately apply gpt attributes
            $writeUsbText | Should -Match '(?s)"create partition primary size=1"\s*"gpt attributes=\$\(\$constants\.GptPreWriteAttributes\)"'

            $writeIdx = $writeUsbText.IndexOf('WriteSectorAligned')
            $writeIdx | Should -BeGreaterThan -1

            $lastDiskpartIdx = $writeUsbText.LastIndexOf('diskpart /s')
            $lastDiskpartIdx | Should -BeGreaterThan -1
            $lastDiskpartIdx | Should -BeLessThan $writeIdx

            $lastUpdateDiskIdx = $writeUsbText.LastIndexOf('Update-Disk')
            $lastUpdateDiskIdx | Should -BeGreaterThan -1
            $lastUpdateDiskIdx | Should -BeLessThan $writeIdx

            $lastRobocopyIdx = $writeUsbText.LastIndexOf('Invoke-WinUtilRobocopy')
            $lastRobocopyIdx | Should -BeGreaterThan -1
            $lastRobocopyIdx | Should -BeLessThan $writeIdx

            $flushCacheIdx = $writeUsbText.IndexOf('Write-VolumeCache')
            $flushCacheIdx | Should -BeGreaterThan -1
            $flushCacheIdx | Should -BeLessThan $writeIdx

            $readBackIdx = $writeUsbText.IndexOf('ReadSectorAligned')
            $readBackIdx | Should -BeGreaterThan $writeIdx

            $shaCheckIdx = $writeUsbText.IndexOf('$readBackHash -ne $constants.UefiNtfsImageSha256')
            $shaCheckIdx | Should -BeGreaterThan $readBackIdx
        }

        It "enforces FlushFileBuffers on raw write and handles TryDismountVolume safely on empty or missing volumes" {
            . $script:isoUsbWorkflowPath
            Initialize-WinUtilRawDiskIOType

            $usbText = Get-Content -LiteralPath $script:isoUsbWorkflowPath -Raw
            $usbText | Should -Match ([regex]::Escape('FlushFileBuffers(handle)'))
            $usbText | Should -Match ([regex]::Escape('TryDismountVolume'))

            [WinUtil.RawDiskIO]::TryDismountVolume('') | Should -BeFalse
            [WinUtil.RawDiskIO]::TryDismountVolume('\\?\Volume{00000000-0000-0000-0000-000000000000}\') | Should -BeFalse
        }
    }
}
