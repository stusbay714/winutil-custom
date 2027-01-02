function Invoke-WinUtilRobocopy {
    <#
        .SYNOPSIS
            Runs robocopy and fails the job when files were not copied

        .DESCRIPTION
            robocopy reports through its exit code rather than by throwing, and codes below 8
            are success: 1 means files were copied, 3 means copied plus extras. 8 and above mean
            at least one file did not make it, which produces media that looks complete and does
            not boot.
    #>
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [string[]]$Arguments = @()
    )

    & robocopy $Source $Destination @Arguments
    $code = $LASTEXITCODE

    if ($code -ge 8) {
        throw "robocopy could not copy every file from $Source to $Destination (exit code $code)."
    }

    Write-WinUtilISOLog "robocopy finished with exit code $code."
}

function Write-WinUtilISOLog {
    <#
    .SYNOPSIS
        Appends a line to the Win11 Creator status log and to the session log.

    .DESCRIPTION
        The status log is a UI control, so the append is posted to the UI thread rather than
        waited on. Without a window it degrades to the session log alone, which keeps job
        bodies free of "is there a UI" checks.
    #>
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet("INFO", "WARN", "ERROR")]
        [string]$Level = "INFO",
        [switch]$SkipSessionLog
    )

    if (-not $SkipSessionLog) {
        Write-WinUtilLog -Level $Level -Component "Win11Creator" -Message $Message
    }

    Invoke-WPFUIThread -Async -Parameters @{
        LogLine = "[$((Get-Date).ToString('HH:mm:ss'))] $Message"
    } -ScriptBlock {
        param($LogLine)

        $box = $sync["WPFWin11ISOStatusLog"]
        if ($null -eq $box) { return }

        if ($box.Text -eq "Ready. Please select a Windows 11 ISO to begin.") {
            $box.Text = $LogLine
        } else {
            $box.Text += "`n$LogLine"
        }
        $box.CaretIndex = $box.Text.Length
        $box.ScrollToEnd()
    }
}

function Set-WinUtilISOStep {
    <#
        .SYNOPSIS
            Selects a page of the Win11 Creator wizard and sets which pages can be navigated back to

        .PARAMETER Step
            Select, Modify, Working or Output

        .PARAMETER Label
            Headline shown on the working page while a long operation runs

        .PARAMETER Reverse
            Spins the working page icon backwards
    #>
    param(
        [Parameter(Mandatory)]
        [ValidateSet("Select", "Modify", "Working", "Output")]
        [string]$Step,

        [string]$Label,

        [switch]$Reverse
    )

    Invoke-WPFUIThread -Parameters @{ Step = $Step; Label = $Label; Reverse = [bool]$Reverse } -ScriptBlock {
        param($Step, $Label, $Reverse)

        if ($Label) { $sync["WPFWin11ISOWorkingLabel"].Text = $Label }

        $sync["WPFWin11ISOWorkingSpinner"].Tag = if ($Reverse) { "Reverse" } else { "Forward" }

        $sync["WPFWin11ISOSelectSection"].IsEnabled = $Step -in @("Select", "Modify")
        $sync["WPFWin11ISOModifySection"].IsEnabled = $Step -eq "Modify"
        $sync["WPFWin11ISOOutputSection"].IsEnabled = $Step -eq "Output"

        $sync["WPFWin11ISO$($Step)Section"].IsSelected = $true
    }
}

function Get-WinUtilEditionIdFromName {
    <#
    .SYNOPSIS
        Maps a Windows 11 edition display name to the edition id used by unattended setup.
    #>
    param([string]$EditionName)

    $normalizedName = ($EditionName -replace '^Windows\s+11\s+', '').Trim()
    switch -Regex ($normalizedName) {
        '^Home Single Language$'      { return 'CoreSingleLanguage' }
        '^Home N$'                    { return 'CoreN' }
        '^Home$'                      { return 'Core' }
        '^Pro for Workstations N$'    { return 'ProfessionalWorkstationN' }
        '^Pro for Workstations$'      { return 'ProfessionalWorkstation' }
        '^Pro Education N$'           { return 'ProfessionalEducationN' }
        '^Pro Education$'             { return 'ProfessionalEducation' }
        '^Pro N$'                     { return 'ProfessionalN' }
        '^Pro$'                       { return 'Professional' }
        '^Education N$'               { return 'EducationN' }
        '^Education$'                 { return 'Education' }
        '^Enterprise LTSC N$'         { return 'EnterpriseSN' }
        '^Enterprise LTSC$'           { return 'EnterpriseS' }
        '^Enterprise N$'              { return 'EnterpriseN' }
        '^Enterprise$'                { return 'Enterprise' }
        default                       { return '' }
    }
}

function Get-WinUtilImageEditionId {
    <#
    .SYNOPSIS
        Resolves the locale-independent setup edition id for a Windows image.

    .DESCRIPTION
        Reads EditionId from the image metadata first, which reports the same
        canonical value (Professional, Core, ...) in every ISO language, and
        falls back to the English display-name map when the metadata cannot be
        read. Never throws: an unresolvable edition yields an empty string so
        the caller skips sources\ei.cfg instead of writing a wrong value.
    #>
    param(
        [Parameter(Mandatory)][string]$ImagePath,
        [Parameter(Mandatory)][int]$ImageIndex,
        [string]$EditionName
    )

    try {
        $detail = Get-WindowsImage -ImagePath $ImagePath -Index $ImageIndex -ErrorAction Stop
        if ($detail -and $detail.EditionId) {
            return [string]$detail.EditionId
        }
    } catch {
        Write-Verbose "Could not read image metadata for index ${ImageIndex}: $_"
    }

    return Get-WinUtilEditionIdFromName -EditionName $EditionName
}

function Invoke-WinUtilISOBrowse {
    Add-Type -AssemblyName System.Windows.Forms

    $dlg = [System.Windows.Forms.OpenFileDialog]::new()
    $dlg.Title            = "Select Windows 11 ISO"
    $dlg.Filter           = "ISO files (*.iso)|*.iso|All files (*.*)|*.*"
    $dlg.InitialDirectory = [System.Environment]::GetFolderPath("Desktop")

    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }

    $isoPath    = $dlg.FileName
    $fileSizeGB = [math]::Round((Get-Item $isoPath).Length / 1GB, 2)

    $sync["WPFWin11ISOPath"].Text           = $isoPath
    $sync["WPFWin11ISOFileInfo"].Text       = "File size: $fileSizeGB GB"
    $sync["WPFWin11ISOFileInfo"].Visibility = "Visible"
    $sync["WPFWin11ISOVerifyResultPanel"].Visibility  = "Collapsed"

    Set-WinUtilISOStep -Step "Select"

    Write-WinUtilISOLog "ISO selected: $isoPath  ($fileSizeGB GB)"
}

function Invoke-WinUtilISOMountAndVerify {
    $isoPath = $sync["WPFWin11ISOPath"].Text

    if ([string]::IsNullOrWhiteSpace($isoPath) -or $isoPath -eq "No ISO selected...") {
        Show-WinUtilMessage -Message "Please select an ISO file first." -Title "No ISO Selected" -Button "OK" -Icon "Warning" | Out-Null
        return
    }

    Start-WinUtilJob -Name "ISO mount" -Description "Mounting ISO" -Parameters @{
        IsoPath = $isoPath
    } -ScriptBlock {
        param($isoPath)

        Invoke-WPFUIThread -ScriptBlock {
            $sync["WPFWin11ISOBrowseButton"].IsEnabled = $false
            $sync["WPFWin11ISOMountButton"].IsEnabled = $false
            $sync["WPFWin11ISOModifyButton"].IsEnabled = $false
            $sync["WPFWin11ISOVerifyResultPanel"].Visibility = "Collapsed"
        }
        Set-WinUtilISOStep -Step "Working" -Label "Mounting and verifying the ISO"

        $verified = $false
        $mountedByThisRun = $false

        try {
            $previous = $sync["Win11ISOImagePath"]
            if ($previous -and $previous -ne $isoPath -and (Get-DiskImage -ImagePath $previous -ErrorAction SilentlyContinue).Attached) {
                try {
                    Dismount-DiskImage -ImagePath $previous -ErrorAction Stop
                    Write-WinUtilISOLog "Dismounted the previously verified ISO: $previous"
                } catch {
                    Write-WinUtilISOLog -Level "ERROR" -Message "Could not dismount the previously verified ISO ${previous}: $_"
                    Show-WinUtilMessage -Message "The previously verified ISO is still mounted and could not be dismounted:`n`n$previous`n`nDismount it yourself, then select an ISO again." -Title "Previous ISO Still Mounted" -Button "OK" -Icon "Error" | Out-Null
                    $stillMounted = [System.InvalidOperationException]::new("Could not dismount the previously verified ISO $previous.")
                    $stillMounted.Data["WinUtilErrorReported"] = $true
                    throw $stillMounted
                }
            }

            $sync["Win11ISOImageInfo"] = $null
            $sync["Win11ISODriveLetter"] = $null
            $sync["Win11ISOWimPath"] = $null
            $sync["Win11ISOImagePath"] = $null

            Write-WinUtilISOLog "Mounting ISO: $isoPath"
            Step-WinUtilJob -Status "Mounting ISO..." -Percent 10

            Mount-DiskImage -ImagePath $isoPath -ErrorAction Stop
            $mountedByThisRun = $true

            # Bounded, because a damaged or already-mounted image may never present a drive
            # letter. The job layer runs one job at a time, so waiting here forever would block
            # every other action and the shutdown wait for the rest of the session.
            $letter = $null
            $mountClock = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not $letter -and $mountClock.Elapsed.TotalSeconds -lt 60) {
                Start-Sleep -Milliseconds 500
                $letter = (Get-DiskImage -ImagePath $isoPath | Get-Volume).DriveLetter
            }

            if (-not $letter) {
                throw "The ISO mounted but no drive letter appeared within 60 seconds: $isoPath"
            }

            $driveLetter = "${letter}:"
            Write-WinUtilISOLog "Mounted at drive $driveLetter"

            Step-WinUtilJob -Status "Verifying ISO contents..." -Percent 30

            $wimPath = Join-Path $driveLetter "sources\install.wim"
            $esdPath = Join-Path $driveLetter "sources\install.esd"

            if (-not (Test-Path $wimPath) -and -not (Test-Path $esdPath)) {
                Write-WinUtilISOLog -Level "ERROR" -Message "install.wim/install.esd not found - not a valid Windows ISO."
                Show-WinUtilMessage -Message "This does not appear to be a valid Windows ISO.`n`ninstall.wim / install.esd was not found." -Title "Invalid ISO" -Button "OK" -Icon "Error" | Out-Null
                # Returning here would let the job layer report the run as finished
                $exception = [System.InvalidOperationException]::new("install.wim / install.esd was not found in $isoPath.")
                $exception.Data["WinUtilErrorReported"] = $true
                throw $exception
            }

            $activeWim = if (Test-Path $wimPath) { $wimPath } else { $esdPath }

            Step-WinUtilJob -Status "Reading image metadata..." -Percent 55
            $imageInfo = Get-WindowsImage -ImagePath $activeWim | Select-Object ImageIndex, ImageName

            if (-not ($imageInfo | Where-Object { $_.ImageName -match "Windows 11" })) {
                Write-WinUtilISOLog -Level "ERROR" -Message "No 'Windows 11' edition found in the image."
                Show-WinUtilMessage -Message "No Windows 11 edition was found in this ISO.`n`nOnly official Windows 11 ISOs are supported." -Title "Not a Windows 11 ISO" -Button "OK" -Icon "Error" | Out-Null
                $exception = [System.InvalidOperationException]::new("No Windows 11 edition was found in $isoPath.")
                $exception.Data["WinUtilErrorReported"] = $true
                throw $exception
            }

            $sync["Win11ISOImageInfo"] = $imageInfo
            $sync["Win11ISODriveLetter"] = $driveLetter
            $sync["Win11ISOWimPath"]     = $activeWim
            $sync["Win11ISOImagePath"]   = $isoPath

            # Resolve the default edition here, off the UI thread: image metadata
            # carries the locale-independent EditionId, so a French
            # "Professionnel" image still preselects Pro instead of falling back
            # to index 0 (Famille). The English display-name match remains as a
            # fallback for images whose metadata cannot be read.
            $defaultEditionListIndex = 0
            $listIndex = 0
            foreach ($img in @($imageInfo)) {
                $candidateId = Get-WinUtilImageEditionId -ImagePath $activeWim -ImageIndex $img.ImageIndex -EditionName $img.ImageName
                $candidateItem = "$($img.ImageIndex): $($img.ImageName)"
                if (($candidateId -eq 'Professional') -or ([string]::IsNullOrEmpty($candidateId) -and $candidateItem -match "Windows 11 Pro(?![\w ])")) {
                    $defaultEditionListIndex = $listIndex
                    break
                }
                $listIndex++
            }

            Invoke-WPFUIThread -Parameters @{
                DriveLetter = $driveLetter
                ImageFileName = Split-Path $activeWim -Leaf
                ImageInfo = $imageInfo
                DefaultEditionListIndex = $defaultEditionListIndex
            } -ScriptBlock {
                param($DriveLetter, $ImageFileName, $imageInfo, $DefaultEditionListIndex)

                $sync["WPFWin11ISOMountDriveLetter"].Text = $DriveLetter
                $sync["WPFWin11ISOImageFile"].Text        = $ImageFileName
                $sync["WPFWin11ISOEditionComboBox"].Items.Clear()
                foreach ($img in $imageInfo) {
                    [void]$sync["WPFWin11ISOEditionComboBox"].Items.Add("$($img.ImageIndex): $($img.ImageName)")
                }
                if ($sync["WPFWin11ISOEditionComboBox"].Items.Count -gt 0) {
                    $sync["WPFWin11ISOEditionComboBox"].SelectedIndex = [Math]::Min($DefaultEditionListIndex, $sync["WPFWin11ISOEditionComboBox"].Items.Count - 1)
                }
                $sync["WPFWin11ISOVerifyResultPanel"].Visibility = "Visible"
                Set-WinUtilISOStep -Step "Modify"
            }

            $verified = $true
            Write-WinUtilISOLog "ISO verified OK.  Editions found: $($imageInfo.Count)"
        } finally {
            # A stopped PowerShell pipeline skips catch blocks but still runs finally. Keep the
            # source ISO cleanup here so closing WinUtil during verification cannot leave it
            # mounted.
            if (-not $verified -and $mountedByThisRun) {
                try {
                    Write-WinUtilISOLog "Verification failed; dismounting source ISO."
                    Dismount-DiskImage -ImagePath $isoPath -ErrorAction Stop
                } catch {
                    Write-WinUtilISOLog -Level "WARN" -Message "Could not dismount ISO after verification failed: $_"
                }
            }

            Invoke-WPFUIThread -Parameters @{ Verified = $verified } -ScriptBlock {
                param($Verified)

                $sync["WPFWin11ISOBrowseButton"].IsEnabled = $true
                $sync["WPFWin11ISOMountButton"].IsEnabled = $true
                $sync["WPFWin11ISOModifyButton"].IsEnabled = [bool]$Verified

                if ($sync["WPFWin11ISOWorkingSection"].IsSelected) {
                    Set-WinUtilISOStep -Step "Select"
                }
            }
        }
    }
}

function Format-WinUtilISOFileSize {
    param([int64]$Bytes)

    if ($Bytes -le 0) { return "0 KB" }
    if ($Bytes -ge 1GB) { return "$([math]::Round($Bytes / 1GB, 2)) GB" }
    if ($Bytes -ge 1MB) { return "$([math]::Round($Bytes / 1MB, 1)) MB" }
    return "$([math]::Max(1, [math]::Round($Bytes / 1KB, 0))) KB"
}

function Update-WinUtilISOCustomInstallersSummary {
    $validFiles = @(
        @($sync["Win11ISOCustomInstallers"]) |
            Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } |
            ForEach-Object { Get-Item -LiteralPath $_ }
    )
    $count = $validFiles.Count
    $summaryCtrl = $sync["WPFWin11ISOInstallersSummary"]
    $clearBtn = $sync["WPFWin11ISOClearInstallersButton"]

    if ($count -eq 0) {
        if ($summaryCtrl) { $summaryCtrl.Text = "No custom installers selected" }
        if ($clearBtn) { $clearBtn.IsEnabled = $false }
        return
    }

    $totalBytes = [int64](($validFiles | Measure-Object -Property Length -Sum).Sum)
    $sizeLabel = Format-WinUtilISOFileSize -Bytes $totalBytes
    $noun = if ($count -eq 1) { "file" } else { "files" }
    if ($summaryCtrl) { $summaryCtrl.Text = "$count $noun selected ($sizeLabel)" }
    if ($clearBtn) { $clearBtn.IsEnabled = $true }
}

function Invoke-WinUtilISOAddInstallers {
    Add-Type -AssemblyName System.Windows.Forms

    $dlg = [System.Windows.Forms.OpenFileDialog]::new()
    $dlg.Title           = "Select Custom Installers (.exe / .msi)"
    $dlg.Filter          = "Installers (*.exe;*.msi)|*.exe;*.msi"
    $dlg.Multiselect     = $true
    $dlg.CheckFileExists = $true

    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $merged = [System.Collections.Generic.List[string]]::new()

    foreach ($existing in @($sync["Win11ISOCustomInstallers"])) {
        if (-not $existing -or -not (Test-Path -LiteralPath $existing -PathType Leaf)) { continue }
        $full = [System.IO.Path]::GetFullPath($existing)
        $ext = [System.IO.Path]::GetExtension($full).ToLowerInvariant()
        if ($ext -in @(".exe", ".msi") -and $seen.Add($full)) {
            $merged.Add($full)
        }
    }

    $skipped = 0
    foreach ($candidate in @($dlg.FileNames)) {
        if (-not $candidate -or -not (Test-Path -LiteralPath $candidate -PathType Leaf)) { $skipped++; continue }
        $full = [System.IO.Path]::GetFullPath($candidate)
        $ext = [System.IO.Path]::GetExtension($full).ToLowerInvariant()
        if ($ext -notin @(".exe", ".msi")) { $skipped++; continue }
        if ($seen.Add($full)) {
            $merged.Add($full)
        }
    }

    $sync["Win11ISOCustomInstallers"] = @($merged)
    Update-WinUtilISOCustomInstallersSummary
    Update-WinUtilISOModifySummary

    $totalBytes = [int64](($merged | ForEach-Object { (Get-Item -LiteralPath $_).Length } | Measure-Object -Sum).Sum)
    $sizeLabel = Format-WinUtilISOFileSize -Bytes $totalBytes
    Write-WinUtilISOLog "Selected $($merged.Count) custom installer(s) ($sizeLabel) to bundle in Desktop\Installers."
    if ($skipped -gt 0) {
        Write-WinUtilISOLog -Level "WARN" -Message "Skipped $skipped invalid or unsupported file(s); only existing .exe and .msi files are allowed."
    }
}

function Invoke-WinUtilISOClearInstallers {
    $sync["Win11ISOCustomInstallers"] = @()
    Update-WinUtilISOCustomInstallersSummary
    Update-WinUtilISOModifySummary
    Write-WinUtilISOLog "Cleared custom installers selection."
}

function Initialize-WinUtilISOTaskbarAlignmentOptions {
    $combo = $sync["WPFWin11ISOTaskbarAlignmentComboBox"]
    if (-not $combo) { return }

    $combo.Items.Clear()
    [void]$combo.Items.Add("Left (WinUtil Default)")
    [void]$combo.Items.Add("Center (Windows 11 Default)")
    $combo.SelectedIndex = 0
    $sync["Win11ISOTaskbarAlignment"] = "Left (WinUtil Default)"
}

function Initialize-WinUtilISOVietnameseOptions {
    $combo = $sync["WPFWin11ISOVietnameseComboBox"]
    if (-not $combo) { return }

    $combo.Items.Clear()
    [void]$combo.Items.Add("None (Default)")
    [void]$combo.Items.Add("Vietnamese Telex keyboard only")
    [void]$combo.Items.Add("Full Vietnamese language pack + Telex")
    $combo.SelectedIndex = 0
    $sync["Win11ISOVietnameseOption"] = "None (Default)"
}

function Initialize-WinUtilISOBrowserOptions {
    $combo = $sync["WPFWin11ISOBrowserComboBox"]
    if (-not $combo) { return }

    $combo.Items.Clear()
    [void]$combo.Items.Add("None")
    foreach ($browser in @(Get-WinUtilISOBrowserCatalog)) {
        [void]$combo.Items.Add($browser.DisplayName)
    }
    $combo.SelectedIndex = 0
}

function Update-WinUtilISOModifySummary {
    $bypassChecked = $sync["WPFWin11ISOBypassHardware"] -and $sync["WPFWin11ISOBypassHardware"].IsChecked -eq $true
    $removeEdgeChecked = $sync["WPFWin11ISORemoveEdge"] -and $sync["WPFWin11ISORemoveEdge"].IsChecked -eq $true
    $browserSelected = if ($sync["WPFWin11ISOBrowserComboBox"] -and $sync["WPFWin11ISOBrowserComboBox"].SelectedItem) {
        [string]$sync["WPFWin11ISOBrowserComboBox"].SelectedItem
    } else {
        "None"
    }
    $vietnameseSelected = if ($sync["WPFWin11ISOVietnameseComboBox"] -and $sync["WPFWin11ISOVietnameseComboBox"].SelectedItem) {
        [string]$sync["WPFWin11ISOVietnameseComboBox"].SelectedItem
    } elseif ($sync["Win11ISOVietnameseOption"]) {
        [string]$sync["Win11ISOVietnameseOption"]
    } else {
        "None (Default)"
    }
    $taskbarSelected = if ($sync["WPFWin11ISOTaskbarAlignmentComboBox"] -and $sync["WPFWin11ISOTaskbarAlignmentComboBox"].SelectedItem) {
        [string]$sync["WPFWin11ISOTaskbarAlignmentComboBox"].SelectedItem
    } elseif ($sync["Win11ISOTaskbarAlignment"]) {
        [string]$sync["Win11ISOTaskbarAlignment"]
    } else {
        "Left (WinUtil Default)"
    }

    if ($sync["WPFWin11ISOSummaryBypassRow"]) {
        $sync["WPFWin11ISOSummaryBypassRow"].Visibility = if ($bypassChecked) { "Visible" } else { "Collapsed" }
    }
    if ($sync["WPFWin11ISOSummaryEdgeRow"]) {
        $sync["WPFWin11ISOSummaryEdgeRow"].Visibility = if ($removeEdgeChecked) { "Visible" } else { "Collapsed" }
    }
    if ($sync["WPFWin11ISOSummaryBrowserRow"]) {
        if ($browserSelected -and $browserSelected -ne "None") {
            $sync["WPFWin11ISOSummaryBrowserText"].Text = "Installs $browserSelected offline and attempts to set it as default browser"
            $sync["WPFWin11ISOSummaryBrowserRow"].Visibility = "Visible"
        } else {
            $sync["WPFWin11ISOSummaryBrowserRow"].Visibility = "Collapsed"
        }
    }
    if ($sync["WPFWin11ISOSummaryVietnameseRow"]) {
        if ($vietnameseSelected -eq "Vietnamese Telex keyboard only") {
            $sync["WPFWin11ISOSummaryVietnameseText"].Text = "Adds Vietnamese Telex keyboard (vi-VN) while keeping the base display language"
            $sync["WPFWin11ISOSummaryVietnameseRow"].Visibility = "Visible"
        } elseif ($vietnameseSelected -eq "Full Vietnamese language pack + Telex") {
            $sync["WPFWin11ISOSummaryVietnameseText"].Text = "Installs full Vietnamese language pack (vi-VN) + Telex keyboard (falls back to Telex if offline)"
            $sync["WPFWin11ISOSummaryVietnameseRow"].Visibility = "Visible"
        } else {
            $sync["WPFWin11ISOSummaryVietnameseRow"].Visibility = "Collapsed"
        }
    }
    if ($sync["WPFWin11ISOSummaryTaskbarText"]) {
        if ($taskbarSelected -eq "Center (Windows 11 Default)") {
            $sync["WPFWin11ISOSummaryTaskbarText"].Text = "Keeps taskbar icons centered (Windows 11 default)"
        } else {
            $sync["WPFWin11ISOSummaryTaskbarText"].Text = "Aligns taskbar icons to the left (WinUtil default)"
        }
    }
    if ($sync["WPFWin11ISOSummaryInstallersRow"]) {
        $validInstallers = @(
            @($sync["Win11ISOCustomInstallers"]) |
                Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } |
                ForEach-Object { Get-Item -LiteralPath $_ }
        )
        if ($validInstallers.Count -gt 0) {
            $instBytes = [int64](($validInstallers | Measure-Object -Property Length -Sum).Sum)
            $instSize = Format-WinUtilISOFileSize -Bytes $instBytes
            $instSuffix = if ($validInstallers.Count -eq 1) { "" } else { "s" }
            $sync["WPFWin11ISOSummaryInstallersText"].Text = "Bundles $($validInstallers.Count) custom installer$instSuffix ($instSize) to Desktop\Installers (copy-only)"
            $sync["WPFWin11ISOSummaryInstallersRow"].Visibility = "Visible"
        } else {
            $sync["WPFWin11ISOSummaryInstallersRow"].Visibility = "Collapsed"
        }
    }
    if ($sync["WPFWin11ISOEdgeWarning"]) {
        $sync["WPFWin11ISOEdgeWarning"].Visibility = if ($removeEdgeChecked -and $browserSelected -eq "None") { "Visible" } else { "Collapsed" }
    }
}

function Get-WinUtilISOOverlayManifest {
    param([string]$WorkDir)

    if ([string]::IsNullOrWhiteSpace($WorkDir)) { return $null }
    $manifestPath = Join-Path $WorkDir "winutil_overlay.json"
    if (-not (Test-Path -LiteralPath $manifestPath)) { return $null }
    try {
        return (Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Save-WinUtilISOOverlayManifest {
    param(
        [Parameter(Mandatory)][string]$WorkDir,
        [Parameter(Mandatory)][hashtable]$Manifest
    )

    $manifestPath = Join-Path $WorkDir "winutil_overlay.json"
    $json = $Manifest | ConvertTo-Json -Depth 5
    Set-Content -LiteralPath $manifestPath -Value $json -Encoding UTF8 -Force
}

function Resolve-WinUtilISOSourceDrive {
    param(
        [Parameter(Mandatory)][string]$IsoPath,
        [ref]$MountedByThisCall = $null
    )

    if (-not (Test-Path -LiteralPath $IsoPath)) {
        throw "Source Windows 11 ISO was not found: $IsoPath"
    }

    $mountedHere = $false
    if ($MountedByThisCall) { $MountedByThisCall.Value = $false }

    $diskImage = Get-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue
    if (-not $diskImage -or -not $diskImage.Attached) {
        Write-WinUtilISOLog "Mounting source ISO for streaming: $IsoPath"
        Mount-DiskImage -ImagePath $IsoPath -ErrorAction Stop | Out-Null
        $mountedHere = $true
        if ($MountedByThisCall) { $MountedByThisCall.Value = $true }
    }

    $letter = $null
    $mountClock = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $letter -and $mountClock.Elapsed.TotalSeconds -lt 60) {
        Start-Sleep -Milliseconds 500
        $letter = (Get-DiskImage -ImagePath $IsoPath | Get-Volume).DriveLetter
    }
    if (-not $letter) {
        if ($mountedHere) {
            try { Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue } catch {}
            if ($MountedByThisCall) { $MountedByThisCall.Value = $false }
        }
        throw "Source ISO mounted but no drive letter appeared within 60 seconds: $IsoPath"
    }
    return "${letter}:"
}

function Invoke-WinUtilISOModify {
    $isoPath     = $sync["Win11ISOImagePath"]
    $driveLetter = $sync["Win11ISODriveLetter"]
    $wimPath     = $sync["Win11ISOWimPath"]

    if (-not $isoPath) {
        Show-WinUtilMessage -Message "No verified ISO found. Please select and verify an ISO first." -Title "Not Ready" -Button "OK" -Icon "Warning" | Out-Null
        return
    }

    $selectedItem     = $sync["WPFWin11ISOEditionComboBox"].SelectedItem
    $selectedWimIndex = 1
    if ($selectedItem -and $selectedItem -match '^(\d+):') {
        $selectedWimIndex = [int]$Matches[1]
    } elseif ($sync["Win11ISOImageInfo"]) {
        $selectedWimIndex = $sync["Win11ISOImageInfo"][0].ImageIndex
    }
    $selectedEditionName = if ($selectedItem) { ($selectedItem -replace '^\d+:\s*', '') } else { "Unknown" }

    $bypassHardware = $sync["WPFWin11ISOBypassHardware"] -and $sync["WPFWin11ISOBypassHardware"].IsChecked -eq $true
    $removeEdge     = $sync["WPFWin11ISORemoveEdge"] -and $sync["WPFWin11ISORemoveEdge"].IsChecked -eq $true
    $replacementBrowser = if ($sync["WPFWin11ISOBrowserComboBox"] -and $sync["WPFWin11ISOBrowserComboBox"].SelectedItem) {
        [string]$sync["WPFWin11ISOBrowserComboBox"].SelectedItem
    } else {
        "None"
    }
    $vietnameseOption = if ($sync["WPFWin11ISOVietnameseComboBox"] -and $sync["WPFWin11ISOVietnameseComboBox"].SelectedItem) {
        [string]$sync["WPFWin11ISOVietnameseComboBox"].SelectedItem
    } elseif ($sync["Win11ISOVietnameseOption"]) {
        [string]$sync["Win11ISOVietnameseOption"]
    } else {
        "None (Default)"
    }
    $taskbarAlignment = if ($sync["WPFWin11ISOTaskbarAlignmentComboBox"] -and $sync["WPFWin11ISOTaskbarAlignmentComboBox"].SelectedItem) {
        [string]$sync["WPFWin11ISOTaskbarAlignmentComboBox"].SelectedItem
    } elseif ($sync["Win11ISOTaskbarAlignment"]) {
        [string]$sync["Win11ISOTaskbarAlignment"]
    } else {
        "Left (WinUtil Default)"
    }
    $injectDrivers  = $sync["WPFWin11ISOInjectDrivers"].IsChecked -eq $true
    $customInstallers = @(
        @($sync["Win11ISOCustomInstallers"]) |
            Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) }
    )

    if ($removeEdge -and $replacementBrowser -eq "None") {
        Write-WinUtilISOLog -Level "WARN" -Message "Warning: Microsoft Edge removal is enabled with no replacement browser selected. Windows will have no preinstalled web browser."
    }

    # A fresh working directory per run; existing-work detection is only for resuming an export
    $workDir = Join-Path $env:TEMP "WinUtil_Win11ISO_$(Get-Date -Format 'yyyyMMdd_HHmmss')"
    if (Test-Path $workDir) {
        $workDir = "$($workDir)_$(([guid]::NewGuid()).ToString('N').Substring(0, 8))"
    }

    $autounattendContent = if ($WinUtilAutounattendXml) {
        $WinUtilAutounattendXml
    } else {
        $toolsXml = Join-Path $PSScriptRoot "..\..\tools\autounattend.xml"
        if (Test-Path $toolsXml) { Get-Content $toolsXml -Raw } else { "" }
    }

    Start-WinUtilJob -Name "ISO modify" -Description "Modifying ISO" -Parameters @{
        IsoPath             = $isoPath
        DriveLetter         = $driveLetter
        WimPath             = $wimPath
        WorkDir             = $workDir
        SelectedWimIndex    = $selectedWimIndex
        SelectedEditionName = $selectedEditionName
        AutounattendContent = $autounattendContent
        InjectDrivers       = $injectDrivers
        BypassHardware      = $bypassHardware
        RemoveEdge          = $removeEdge
        ReplacementBrowser  = $replacementBrowser
        VietnameseOption    = $vietnameseOption
        TaskbarAlignment    = $taskbarAlignment
        CustomInstallers    = $customInstallers
    } -ScriptBlock {
        param($isoPath, $DriveLetter, $WimPath, $workDir, $SelectedWimIndex, $SelectedEditionName, $AutounattendContent, $InjectDrivers, $BypassHardware, $RemoveEdge, $ReplacementBrowser, $VietnameseOption, $TaskbarAlignment, $CustomInstallers)

        Invoke-WPFUIThread -ScriptBlock {
            $sync["WPFWin11ISOModifyButton"].IsEnabled = $false
        }
        $workingLabel = if ($InjectDrivers) { "Modifying install.wim" } else { "Preparing lightweight overlay" }
        Set-WinUtilISOStep -Step "Working" -Label $workingLabel

        $modified = $false
        $fastOverlay = -not $InjectDrivers
        try {
            Write-WinUtilISOLog "Selected edition: $SelectedEditionName (Index $SelectedWimIndex)"
            Write-WinUtilISOLog "Options: Drivers=$InjectDrivers, BypassHardware=$BypassHardware, RemoveEdge=$RemoveEdge, Browser=$ReplacementBrowser, Vietnamese=$VietnameseOption, Taskbar=$TaskbarAlignment, CustomInstallers=$(@($CustomInstallers).Count), FastOverlay=$fastOverlay"
            Write-WinUtilISOLog "Creating working directory: $workDir"

            $sourceImageFileName = Split-Path $WimPath -Leaf
            $logAdapter = {
                param($m)
                if ($m -like "Warning:*") {
                    # The job wrapper records WarningRecord output in the session log. Only
                    # append here to the ISO status control so the same warning is not doubled.
                    Write-WinUtilISOLog -Level "WARN" -Message $m -SkipSessionLog
                    Write-Warning $m
                } else {
                    Write-WinUtilISOLog $m
                }
            }

            if ($fastOverlay) {
                $overlayDir = Join-Path $workDir "overlay"
                New-Item -ItemType Directory -Path $overlayDir -Force | Out-Null
                Step-WinUtilJob -Status "Generating lightweight overlay..." -Percent 25

                $editionId = Get-WinUtilImageEditionId -ImagePath $WimPath -ImageIndex $SelectedWimIndex -EditionName $SelectedEditionName
                Write-WinUtilISOLog "Fast Overlay Mode enabled: skipping full ISO copy to temp storage."
                if ($ReplacementBrowser -and $ReplacementBrowser -ne "None") {
                    Step-WinUtilJob -Status "Downloading & verifying $ReplacementBrowser..." -Percent 40
                }

                $customInstallerBytes = [int64]((
                    @($CustomInstallers) |
                        Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } |
                        ForEach-Object { (Get-Item -LiteralPath $_).Length } |
                        Measure-Object -Sum
                ).Sum)

                $driversInjected = [ref]$false
                Invoke-WinUtilISOScript -ISOContentsDir $overlayDir `
                    -AutoUnattendXml $AutounattendContent `
                    -InjectCurrentSystemDrivers $false `
                    -BypassHardwareRequirements $BypassHardware `
                    -RemoveEdge $RemoveEdge `
                    -ReplacementBrowser $ReplacementBrowser `
                    -VietnameseOption $VietnameseOption `
                    -TaskbarAlignment $TaskbarAlignment `
                    -CustomInstallers $CustomInstallers `
                    -InstallImagePath $WimPath `
                    -InstallImageIndex $SelectedWimIndex `
                    -InstallEditionId $editionId `
                    -Log $logAdapter `
                    -DriversInjected $driversInjected

                Save-WinUtilISOOverlayManifest -WorkDir $workDir -Manifest @{
                    FastOverlay          = $true
                    SourceIsoPath        = $isoPath
                    SourceWimFileName    = $sourceImageFileName
                    OverlayDir           = $overlayDir
                    ContentsDir          = $null
                    SelectedWimIndex     = $SelectedWimIndex
                    EditionId            = $editionId
                    BypassHardware       = [bool]$BypassHardware
                    RemoveEdge           = [bool]$RemoveEdge
                    ReplacementBrowser   = $ReplacementBrowser
                    VietnameseOption     = $VietnameseOption
                    TaskbarAlignment     = $TaskbarAlignment
                    CustomInstallerCount = @($CustomInstallers).Count
                    CustomInstallerBytes = $customInstallerBytes
                    InjectDrivers        = $false
                    CreatedAt            = (Get-Date).ToString("o")
                }

                $sync["Win11ISOWorkDir"]     = $workDir
                $sync["Win11ISOContentsDir"] = $overlayDir

                Step-WinUtilJob -Status "Overlay ready" -Percent 100
                Write-WinUtilISOLog "Lightweight overlay prepared (source ISO kept mounted for fast USB streaming). Choose an output option in the last step."
            } else {
                $isoContents = Join-Path $workDir "iso_contents"
                New-Item -ItemType Directory -Path $isoContents -Force | Out-Null
                Step-WinUtilJob -Status "Copying ISO contents..." -Percent 10

                Write-WinUtilISOLog "Copying ISO contents from $DriveLetter to $isoContents..."
                Invoke-WinUtilRobocopy -Source $DriveLetter -Destination $isoContents -Arguments @("/E","/NFL","/NDL","/NJH","/NJS")
                Write-WinUtilISOLog "ISO contents copied."
                Step-WinUtilJob -Status "Preparing setup media..." -Percent 25

                $localWim = Join-Path $isoContents "sources\$sourceImageFileName"
                if (-not (Test-Path $localWim)) {
                    throw "Copied ISO image file not found: sources\$sourceImageFileName"
                }

                $editionId = Get-WinUtilImageEditionId -ImagePath $localWim -ImageIndex $SelectedWimIndex -EditionName $SelectedEditionName
                Write-WinUtilISOLog "Writing autounattend.xml and edition selection..."
                $customInstallerBytes = [int64]((
                    @($CustomInstallers) |
                        Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } |
                        ForEach-Object { (Get-Item -LiteralPath $_).Length } |
                        Measure-Object -Sum
                ).Sum)

                $driversInjected = [ref]$false
                Invoke-WinUtilISOScript -ISOContentsDir $isoContents `
                    -AutoUnattendXml $AutounattendContent `
                    -InjectCurrentSystemDrivers $InjectDrivers `
                    -BypassHardwareRequirements $BypassHardware `
                    -RemoveEdge $RemoveEdge `
                    -ReplacementBrowser $ReplacementBrowser `
                    -VietnameseOption $VietnameseOption `
                    -TaskbarAlignment $TaskbarAlignment `
                    -CustomInstallers $CustomInstallers `
                    -InstallImagePath $localWim `
                    -InstallImageIndex $SelectedWimIndex `
                    -InstallEditionId $editionId `
                    -Log $logAdapter `
                    -DriversInjected $driversInjected

                if ($driversInjected.Value) {
                    Step-WinUtilJob -Status "Finalizing install image..." -Percent 70
                    Write-WinUtilISOLog "Added current-system drivers to $sourceImageFileName index $SelectedWimIndex."
                } elseif ($InjectDrivers) {
                    Step-WinUtilJob -Status "Preserving install image..." -Percent 70
                    Write-WinUtilISOLog "No current-system drivers were injected into $sourceImageFileName index $SelectedWimIndex; install.wim was left unchanged. Review the warning log entries for details."
                } else {
                    Step-WinUtilJob -Status "Preserving install image..." -Percent 70
                    Write-WinUtilISOLog "Preserved the original $sourceImageFileName without mounting, exporting, or modifying it."
                }

                Save-WinUtilISOOverlayManifest -WorkDir $workDir -Manifest @{
                    FastOverlay          = $false
                    SourceIsoPath        = $isoPath
                    SourceWimFileName    = $sourceImageFileName
                    OverlayDir           = $null
                    ContentsDir          = $isoContents
                    SelectedWimIndex     = $SelectedWimIndex
                    EditionId            = $editionId
                    BypassHardware       = [bool]$BypassHardware
                    RemoveEdge           = [bool]$RemoveEdge
                    ReplacementBrowser   = $ReplacementBrowser
                    VietnameseOption     = $VietnameseOption
                    TaskbarAlignment     = $TaskbarAlignment
                    CustomInstallerCount = @($CustomInstallers).Count
                    CustomInstallerBytes = $customInstallerBytes
                    InjectDrivers        = [bool]$InjectDrivers
                    CreatedAt            = (Get-Date).ToString("o")
                }

                Step-WinUtilJob -Status "Dismounting source ISO..." -Percent 80
                Write-WinUtilISOLog "Dismounting original ISO..."
                Dismount-DiskImage -ImagePath $isoPath -ErrorAction Stop

                $sync["Win11ISOWorkDir"]     = $workDir
                $sync["Win11ISOContentsDir"] = $isoContents

                Step-WinUtilJob -Status "Modification complete" -Percent 100
                Write-WinUtilISOLog "install.wim modification complete. Choose an output option in the last step."
            }

            Set-WinUtilISOStep -Step "Output"
            $modified = $true
        } catch {
            Write-WinUtilISOLog -Level "ERROR" -Message "Modification failed: $_"
            $_.Exception.Data["WinUtilErrorReported"] = $true

            Show-WinUtilMessage -Message "An error occurred during install.wim modification:`n`n$_" -Title "Modification Error" -Button "OK" -Icon "Error" | Out-Null

            throw
        } finally {
            # BeginStop bypasses catch, so cleanup for both failures and user cancellation has
            # to live in finally.
            if (-not $modified) {
                try {
                    $mountedISO = Get-DiskImage -ImagePath $isoPath
                    if ($mountedISO -and $mountedISO.Attached) {
                        Write-WinUtilISOLog "Cleaning up: dismounting source ISO..."
                        Dismount-DiskImage -ImagePath $isoPath -ErrorAction Stop
                    }
                } catch { Write-WinUtilISOLog -Level "WARN" -Message "Could not dismount ISO during cleanup: $_" }

                try {
                    if (Test-Path $workDir) {
                        Write-WinUtilISOLog "Cleaning up: removing temp directory $workDir..."
                        Remove-Item -Path $workDir -Recurse -Force
                    }
                } catch { Write-WinUtilISOLog -Level "WARN" -Message "Could not remove temp directory during cleanup: $_" }

                $sync["Win11ISOImageInfo"] = $null
                $sync["Win11ISODriveLetter"] = $null
                $sync["Win11ISOWimPath"] = $null
                $sync["Win11ISOImagePath"] = $null
            }

            Invoke-WPFUIThread -Parameters @{ Modified = $modified } -ScriptBlock {
                param($Modified)

                $sync["WPFWin11ISOModifyButton"].IsEnabled = [bool]$Modified

                if ($sync["WPFWin11ISOWorkingSection"].IsSelected) {
                    Set-WinUtilISOStep -Step "Select"
                }
            }
        }
    }
}

function Invoke-WinUtilISOCheckExistingWork {
    if ($sync["Win11ISOContentsDir"] -and (Test-Path $sync["Win11ISOContentsDir"])) { return }

    # Nothing to resume while a modification is still producing the working directory. The tab
    # is initialized only once, so arrange another check rather than permanently missing work that
    # appears after this first call.
    if ($sync.ActiveJob) {
        if (-not $sync["Win11ISOExistingWorkRetryPending"]) {
            $sync["Win11ISOExistingWorkRetryPending"] = $true
            Invoke-WinUtilWhenIdle -DelayMilliseconds 500 -Callback {
                $sync["Win11ISOExistingWorkRetryPending"] = $false
                Invoke-WinUtilISOCheckExistingWork
            }
        }
        return
    }
    $sync["Win11ISOExistingWorkRetryPending"] = $false

    $existingWorkDir = Get-Item -Path (Join-Path $env:TEMP "WinUtil_Win11ISO*") |
        Where-Object { $_.PSIsContainer } | Sort-Object LastWriteTime -Descending | Select-Object -First 1

    if (-not $existingWorkDir) { return }

    $manifest = Get-WinUtilISOOverlayManifest -WorkDir $existingWorkDir.FullName
    $resumeDir = $null
    if ($manifest -and $manifest.FastOverlay -and $manifest.OverlayDir -and (Test-Path -LiteralPath $manifest.OverlayDir) -and $manifest.SourceIsoPath -and (Test-Path -LiteralPath $manifest.SourceIsoPath)) {
        $resumeDir = $manifest.OverlayDir
        $sync["Win11ISOImagePath"] = [string]$manifest.SourceIsoPath
    } else {
        $isoContents = Join-Path $existingWorkDir.FullName "iso_contents"
        if (Test-Path -LiteralPath $isoContents) {
            $resumeDir = $isoContents
        }
    }
    if (-not $resumeDir) { return }

    $sync["Win11ISOWorkDir"]     = $existingWorkDir.FullName
    $sync["Win11ISOContentsDir"] = $resumeDir

    Set-WinUtilISOStep -Step "Output"

    $modified = $existingWorkDir.LastWriteTime.ToString("yyyy-MM-dd HH:mm")
    Write-WinUtilISOLog "Existing working directory found: $($existingWorkDir.FullName)"
    Write-WinUtilISOLog "Last modified: $modified - Skipping the earlier steps and resuming at the output step."
    Write-WinUtilISOLog "Click 'Start Over' if you want to start over with a new ISO."

    Show-WinUtilMessage -Message "A previous WinUtil ISO working directory was found:`n`n$($existingWorkDir.FullName)`n`n(Last modified: $modified)`n`nThe output step has been restored so you can save the already-modified image.`n`nClick 'Start Over' there if you want to start over." -Title "Existing Work Found" -Button "OK" -Icon "Info" | Out-Null
}

function Invoke-WinUtilISOCleanAndReset {
    $workDir = $sync["Win11ISOWorkDir"]

    if ($workDir -and (Test-Path $workDir)) {
        $confirm = Show-WinUtilMessage -Message "This will delete the temporary working directory:`n`n$workDir`n`nAnd reset the interface back to the start.`n`nContinue?" -Title "Start Over" -Button "YesNo" -Icon "Warning"
        if ($confirm -ne "Yes") { return }
    }

    Start-WinUtilJob -Name "ISO cleanup" -Description "Cleaning up" -Parameters @{
        WorkDir = $workDir
    } -ScriptBlock {
        param($workDir)

        Invoke-WPFUIThread -ScriptBlock { $sync["WPFWin11ISOCleanResetButton"].IsEnabled = $false }
        Set-WinUtilISOStep -Step "Working" -Label "Starting over" -Reverse

        try {
            $manifest = if ($workDir) { Get-WinUtilISOOverlayManifest -WorkDir $workDir } else { $null }
            $isoToDismount = if ($sync["Win11ISOImagePath"]) { $sync["Win11ISOImagePath"] } elseif ($manifest -and $manifest.SourceIsoPath) { [string]$manifest.SourceIsoPath } else { $null }
            if ($isoToDismount) {
                try {
                    $mountedISO = Get-DiskImage -ImagePath $isoToDismount -ErrorAction SilentlyContinue
                    if ($mountedISO -and $mountedISO.Attached) {
                        Write-WinUtilISOLog "Dismounting source ISO: $isoToDismount"
                        Dismount-DiskImage -ImagePath $isoToDismount -ErrorAction Stop
                    }
                } catch {
                    Write-WinUtilISOLog -Level "WARN" -Message "Could not dismount source ISO during cleanup: $_"
                }
            }

            if ($workDir) {
                $mountDir = Join-Path $workDir "wim_mount"
                try {
                    $mountedImages = Get-WindowsImage -Mounted | Where-Object { $_.Path -like "$workDir*" }
                    if ($mountedImages) {
                        foreach ($img in $mountedImages) {
                            Write-WinUtilISOLog "Dismounting WIM at: $($img.Path) (discarding changes)..."
                            Step-WinUtilJob -Status "Dismounting WIM image..." -Percent 3
                            Dismount-WindowsImage -Path $img.Path -Discard
                            Write-WinUtilISOLog "WIM dismounted successfully."
                        }
                    } elseif (Test-Path $mountDir) {
                        Write-WinUtilISOLog "No mounted WIM reported by Get-WindowsImage. Running DISM /Cleanup-Wim as a precaution..."
                        Step-WinUtilJob -Status "Running DISM cleanup..." -Percent 3
                        & dism /English /Cleanup-Wim | ForEach-Object { Write-WinUtilISOLog $_ }
                    }
                } catch {
                    Write-WinUtilISOLog -Level "WARN" -Message "Could not dismount WIM cleanly. Attempting DISM /Cleanup-Wim fallback: $_"
                    try { & dism /English /Cleanup-Wim | ForEach-Object { Write-WinUtilISOLog $_ } }
                    catch { Write-WinUtilISOLog -Level "WARN" -Message "DISM /Cleanup-Wim also failed: $_" }
                }
            }

            if ($workDir -and (Test-Path $workDir)) {
                Write-WinUtilISOLog "Scanning files to delete in: $workDir"
                Step-WinUtilJob -Status "Scanning files..." -Percent 5

                $allFiles = @(Get-ChildItem -Path $workDir -File -Recurse -Force)
                $allDirs  = @(Get-ChildItem -Path $workDir -Directory -Recurse -Force |
                    Sort-Object { $_.FullName.Length } -Descending)
                $total   = $allFiles.Count
                $deleted = 0

                Write-WinUtilISOLog "Found $total files to delete."

                foreach ($f in $allFiles) {
                    try { Remove-Item -Path $f.FullName -Force } catch { Write-WinUtilISOLog -Level "WARN" -Message "Could not delete $($f.FullName): $_" }
                    $deleted++
                    if ($deleted % 100 -eq 0 -or $deleted -eq $total) {
                        $pct = [math]::Round(($deleted / [Math]::Max($total, 1)) * 85) + 5
                        Step-WinUtilJob -Status "Deleting files in $($f.Directory.Name)... ($deleted / $total)" -Percent $pct
                    }
                }

                foreach ($d in $allDirs) {
                    try { Remove-Item -Path $d.FullName -Force } catch { Write-WinUtilISOLog -Level "WARN" -Message "Could not delete $($d.FullName): $_" }
                }

                try { Remove-Item -Path $workDir -Recurse -Force } catch { Write-WinUtilISOLog -Level "WARN" -Message "Could not delete temp directory ${WorkDir}: $_" }

                if (Test-Path $workDir) {
                    Write-WinUtilISOLog -Level "WARN" -Message "Some items could not be deleted in $workDir"
                } else {
                    Write-WinUtilISOLog "Temp directory deleted successfully."
                }
            } else {
                Write-WinUtilISOLog "No temp directory found - resetting UI."
            }

            Step-WinUtilJob -Status "Resetting UI..." -Percent 95
            Write-WinUtilISOLog "Resetting interface..."

            $sync["Win11ISOWorkDir"]     = $null
            $sync["Win11ISOContentsDir"] = $null
            $sync["Win11ISOImagePath"]   = $null
            $sync["Win11ISODriveLetter"] = $null
            $sync["Win11ISOWimPath"]     = $null
            $sync["Win11ISOImageInfo"]       = $null
            $sync["Win11ISOUSBDisks"]        = $null
            $sync["Win11ISOCustomInstallers"] = @()
            $sync["Win11ISOVietnameseOption"] = "None (Default)"
            $sync["Win11ISOTaskbarAlignment"] = "Left (WinUtil Default)"

            Invoke-WPFUIThread -ScriptBlock {
                $sync["WPFWin11ISOPath"].Text                    = "No ISO selected..."
                $sync["WPFWin11ISOFileInfo"].Visibility          = "Hidden"
                $sync["WPFWin11ISOVerifyResultPanel"].Visibility = "Collapsed"
                $sync["WPFWin11ISOOptionUSB"].Visibility         = "Collapsed"
                $sync["WPFWin11ISODonePanel"].Visibility         = "Collapsed"
                $sync["WPFWin11ISOModifyButton"].IsEnabled       = $true
                if ($sync["WPFWin11ISOBypassHardware"]) { $sync["WPFWin11ISOBypassHardware"].IsChecked = $false }
                if ($sync["WPFWin11ISORemoveEdge"]) { $sync["WPFWin11ISORemoveEdge"].IsChecked = $false }
                if ($sync["WPFWin11ISOBrowserComboBox"] -and $sync["WPFWin11ISOBrowserComboBox"].Items.Count -gt 0) { $sync["WPFWin11ISOBrowserComboBox"].SelectedIndex = 0 }
                if ($sync["WPFWin11ISOVietnameseComboBox"] -and $sync["WPFWin11ISOVietnameseComboBox"].Items.Count -gt 0) { $sync["WPFWin11ISOVietnameseComboBox"].SelectedIndex = 0 }
                if ($sync["WPFWin11ISOTaskbarAlignmentComboBox"] -and $sync["WPFWin11ISOTaskbarAlignmentComboBox"].Items.Count -gt 0) { $sync["WPFWin11ISOTaskbarAlignmentComboBox"].SelectedIndex = 0 }
                Update-WinUtilISOCustomInstallersSummary
                Update-WinUtilISOModifySummary
                $sync["WPFWin11ISOStatusLog"].Text               = "Ready. Please select a Windows 11 ISO to begin."
                Set-WinUtilISOStep -Step "Select"
            }
            Step-WinUtilJob -Hide
        } finally {
            Invoke-WPFUIThread -ScriptBlock {
                $sync["WPFWin11ISOCleanResetButton"].IsEnabled = $true

                if ($sync["WPFWin11ISOWorkingSection"].IsSelected) {
                    Set-WinUtilISOStep -Step "Select"
                }
            }
        }
    }
}

function Clear-WinUtilISOWorkDir {
    <#
    .SYNOPSIS
        Dismounts any source ISO mounted by WinUtil and removes the temporary working directory.
    #>
    param(
        [string]$WorkDir
    )

    $sourceIso = $sync["Win11ISOImagePath"]
    if ($sourceIso) {
        try {
            $mountedISO = Get-DiskImage -ImagePath $sourceIso -ErrorAction SilentlyContinue
            if ($mountedISO -and $mountedISO.Attached) {
                Write-WinUtilISOLog "Dismounting source ISO: $sourceIso"
                Dismount-DiskImage -ImagePath $sourceIso -ErrorAction Stop
            }
        } catch {
            Write-WinUtilISOLog -Level "WARN" -Message "Could not dismount source ISO '$sourceIso' during cleanup: $_"
        }
    }

    if ($WorkDir -and (Test-Path -LiteralPath $WorkDir)) {
        try {
            Remove-Item -LiteralPath $WorkDir -Recurse -Force -ErrorAction Stop
            Write-WinUtilISOLog "Cleaned up temporary working directory: $WorkDir"
        } catch {
            Write-WinUtilISOLog -Level "WARN" -Message "Could not remove temporary working directory '$WorkDir': $_"
        }
    }

    $sync["Win11ISOWorkDir"]     = $null
    $sync["Win11ISOContentsDir"] = $null
    $sync["Win11ISOImagePath"]   = $null
    $sync["Win11ISODriveLetter"] = $null
    $sync["Win11ISOWimPath"]     = $null
    $sync["Win11ISOImageInfo"]   = $null
}

function Invoke-WinUtilISOExport {
    $contentsDir = $sync["Win11ISOContentsDir"]

    if (-not $contentsDir -or -not (Test-Path $contentsDir)) {
        Show-WinUtilMessage -Message "No modified ISO content found.  Please run the modification step first." -Title "Not Ready" -Button "OK" -Icon "Warning" | Out-Null
        return
    }

    Add-Type -AssemblyName System.Windows.Forms

    $dlg = [System.Windows.Forms.SaveFileDialog]::new()
    $dlg.Title            = "Save Modified Windows 11 ISO"
    $dlg.Filter           = "ISO files (*.iso)|*.iso"
    $dlg.FileName         = "Win11_Modified_$(Get-Date -Format 'yyyyMMdd').iso"
    $dlg.InitialDirectory = [System.Environment]::GetFolderPath("Desktop")

    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }

    Start-WinUtilJob -Name "ISO export" -Description "Building ISO" -Parameters @{
        ContentsDir = $contentsDir
        WorkDir     = $sync["Win11ISOWorkDir"]
        OutputISO   = $dlg.FileName
    } -ScriptBlock {
        param($contentsDir, $WorkDir, $outputISO)

        Invoke-WPFUIThread -ScriptBlock { $sync["WPFWin11ISOChooseISOButton"].IsEnabled = $false }
        Set-WinUtilISOStep -Step "Working" -Label "Building the ISO file"

        $mountedIsoByThisRun = [ref]$false
        $mountedIsoPath = $null
        $tempMaterializedDir = $null

        try {
            $oscdimg = Get-WinUtilOscdimgPath
            if (-not $oscdimg) {
                Set-WinUtilISOStep -Step "Output"
                Show-WinUtilMessage -Message "oscdimg.exe could not be found or installed automatically.`n`nPlease install it manually:`n  winget install -e --id Microsoft.OSCDIMG`n`nOr install the Windows ADK from:`nhttps://learn.microsoft.com/windows-hardware/get-started/adk-install" -Title "oscdimg Not Found" -Button "OK" -Icon "Warning" | Out-Null
                throw "oscdimg.exe could not be found or installed automatically."
            }

            $manifest = if ($WorkDir) { Get-WinUtilISOOverlayManifest -WorkDir $WorkDir } else { $null }
            if ($manifest -and $manifest.FastOverlay -and $manifest.SourceIsoPath) {
                $materializedDir = Join-Path $WorkDir "iso_contents"
                Step-WinUtilJob -Status "Materializing full ISO contents for export..." -Percent 5
                Write-WinUtilISOLog "Fast Overlay mode detected: copying mounted source ISO to $materializedDir and merging overlay..."
                $mountedIsoPath = [string]$manifest.SourceIsoPath
                $sourceDrive = Resolve-WinUtilISOSourceDrive -IsoPath $mountedIsoPath -MountedByThisCall $mountedIsoByThisRun
                $tempMaterializedDir = $materializedDir
                New-Item -ItemType Directory -Path $materializedDir -Force | Out-Null
                Invoke-WinUtilRobocopy -Source $sourceDrive -Destination $materializedDir -Arguments @("/E","/NFL","/NDL","/NJH","/NJS")
                Invoke-WinUtilRobocopy -Source ([string]$manifest.OverlayDir) -Destination $materializedDir -Arguments @("/E","/NFL","/NDL","/NJH","/NJS")
                $stalePid = Join-Path $materializedDir "sources\PID.txt"
                if (Test-Path -LiteralPath $stalePid) {
                    Remove-Item -LiteralPath $stalePid -Force -ErrorAction SilentlyContinue
                }
                $contentsDir = $materializedDir
            }

            Write-WinUtilISOLog "Exporting to ISO: $outputISO"
            Step-WinUtilJob -Status "Building ISO..." -Percent 10

            $bootData    = "2#p0,e,b`"$contentsDir\boot\etfsboot.com`"#pEF,e,b`"$contentsDir\efi\microsoft\boot\efisys.bin`""
            $oscdimgArgs = @("-m", "-o", "-u2", "-udfver102", "-bootdata:$bootData", "-l`"CTOS_MODIFIED`"", "`"$contentsDir`"", "`"$outputISO`"")

            Write-WinUtilISOLog "Running oscdimg..."

            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName               = $oscdimg
            $psi.Arguments              = $oscdimgArgs -join " "
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError  = $true
            $psi.UseShellExecute        = $false
            $psi.CreateNoWindow         = $true

            $proc = [System.Diagnostics.Process]::new()
            $proc.StartInfo = $psi

            # stderr is collected as it arrives rather than after the process exits. Reading it
            # last deadlocks: once the stderr pipe fills, oscdimg blocks on its write and stops
            # producing stdout, while this loop waits for stdout that will never come.
            $stderrLines = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
            $proc.EnableRaisingEvents = $true
            $errorHandler = Register-ObjectEvent -InputObject $proc -EventName ErrorDataReceived -Action {
                if ($EventArgs.Data) { $null = $Event.MessageData.Add($EventArgs.Data) }
            } -MessageData $stderrLines

            try {
                $proc.Start() | Out-Null
                $proc.BeginErrorReadLine()

                # Stream stdout line-by-line as oscdimg runs
                while (-not $proc.StandardOutput.EndOfStream) {
                    $line = $proc.StandardOutput.ReadLine()
                    if ($line.Trim()) { Write-WinUtilISOLog $line }
                }

                $proc.WaitForExit()
            } finally {
                Unregister-Event -SourceIdentifier $errorHandler.Name -ErrorAction SilentlyContinue
                $errorHandler | Remove-Job -Force -ErrorAction SilentlyContinue
            }

            foreach ($line in @($stderrLines)) {
                if ($line.Trim()) { Write-WinUtilISOLog -Level "WARN" -Message "[stderr]$line" }
            }

            if ($proc.ExitCode -ne 0) {
                throw "oscdimg exited with code $($proc.ExitCode). Check the status log for details."
            }

            Clear-WinUtilISOWorkDir -WorkDir $WorkDir
            $tempMaterializedDir = $null

            Step-WinUtilJob -Status "ISO exported" -Percent 100
            Write-WinUtilISOLog "ISO exported successfully: $outputISO"
            Invoke-WPFUIThread -Parameters @{ OutputISO = $outputISO } -ScriptBlock {
                param($OutputISO)

                $sync["WPFWin11ISODoneLabel"].Text        = "ISO saved to $OutputISO. Temporary files cleaned up."
                $sync["WPFWin11ISODonePanel"].Visibility  = "Visible"
                $sync["WPFWin11ISOOptionUSB"].Visibility  = "Collapsed"
            }
            Set-WinUtilISOStep -Step "Output"
            Show-WinUtilMessage -Message "ISO exported successfully!`n`n$outputISO" -Title "Export Complete" -Button "OK" -Icon "Info" | Out-Null
        } catch {
            Write-WinUtilISOLog -Level "ERROR" -Message "ISO export failed: $_"
            $_.Exception.Data["WinUtilErrorReported"] = $true
            Set-WinUtilISOStep -Step "Output"
            Show-WinUtilMessage -Message "ISO export failed:`n`n$_" -Title "Error" -Button "OK" -Icon "Error" | Out-Null
            throw
        } finally {
            if ($mountedIsoByThisRun.Value -and $mountedIsoPath) {
                try {
                    $isoImg = Get-DiskImage -ImagePath $mountedIsoPath -ErrorAction SilentlyContinue
                    if ($isoImg -and $isoImg.Attached) {
                        Write-WinUtilISOLog "Dismounting source ISO mounted by this run: $mountedIsoPath"
                        Dismount-DiskImage -ImagePath $mountedIsoPath -ErrorAction Stop
                    }
                } catch {
                    Write-WinUtilISOLog -Level "WARN" -Message "Could not dismount source ISO '$mountedIsoPath': $_"
                }
            }
            if ($tempMaterializedDir -and (Test-Path -LiteralPath $tempMaterializedDir)) {
                Remove-Item -LiteralPath $tempMaterializedDir -Recurse -Force -ErrorAction SilentlyContinue
            }
            Invoke-WPFUIThread -ScriptBlock {
                $sync["WPFWin11ISOChooseISOButton"].IsEnabled = $true

                # Cancellation skips catch, so the working page can still be up here
                if ($sync["WPFWin11ISOWorkingSection"].IsSelected) {
                    Set-WinUtilISOStep -Step "Output"
                }
            }
        }
    }
}

function Find-WinUtilOscdimg {
    <#
    .SYNOPSIS
        Looks for oscdimg.exe in every place it is known to land

    .DESCRIPTION
        PATH first, since that covers an ADK installed anywhere and a manual copy, then the
        default ADK location, then the per-user and machine-scope WinGet locations. Used both
        before and after the install attempt so the current process does not need a PATH refresh.
    #>

    $onPath = Get-Command oscdimg.exe -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }

    foreach ($root in @(
            "${env:ProgramFiles(x86)}\Windows Kits",
            "$env:ProgramFiles\Windows Kits",
            "$env:LOCALAPPDATA\Microsoft\WinGet\Packages",
            "$env:ProgramFiles\WinGet\Packages")) {

        if (-not $root -or -not (Test-Path $root)) { continue }

        $found = Get-ChildItem $root -Recurse -Filter "oscdimg.exe" -ErrorAction SilentlyContinue |
                 Select-Object -First 1 -ExpandProperty FullName
        if ($found) { return $found }
    }

    foreach ($link in @(
            "$env:LOCALAPPDATA\Microsoft\WinGet\Links\oscdimg.exe",
            "$env:ProgramFiles\WinGet\Links\oscdimg.exe")) {
        if ($link -and (Test-Path -LiteralPath $link)) { return $link }
    }

    return $null
}

function Get-WinUtilOscdimgPath {
    <#
    .SYNOPSIS
        Returns the path to oscdimg.exe, installing it through winget when it is missing.
    #>

    $oscdimg = Find-WinUtilOscdimg
    if ($oscdimg) { return $oscdimg }

    Write-WinUtilISOLog "oscdimg.exe not found. Attempting to install via winget..."
    try {
        # First ensure winget is installed and operational
        Install-WinUtilWinget

        $winget = Get-Command winget
        $result = & $winget install -e --id Microsoft.OSCDIMG --accept-package-agreements --accept-source-agreements
        Write-WinUtilISOLog "winget output: $result"

        # The same search as before the install: winget honours a configured scope and package
        # root, so the file does not necessarily land under the per-user package directory
        $oscdimg = Find-WinUtilOscdimg
    } catch {
        Write-WinUtilISOLog -Level "WARN" -Message "winget not available or install failed: $_"
    }

    if ($oscdimg) {
        Write-WinUtilISOLog "oscdimg.exe installed successfully."
    } else {
        # The export caller turns this into the terminating, counted error. Keep this helper
        # context visible without recording the same missing executable as a second error.
        Write-WinUtilISOLog -Level "WARN" -Message "oscdimg.exe still not found after install attempt."
    }
    return $oscdimg
}
