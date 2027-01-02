function Get-WinUtilISOConstants {
    <#
    .SYNOPSIS
        Returns runspace-safe immutable constants for Win11 Creator USB creation.
    #>
    return [ordered]@{
        UefiNtfsImageSize     = [int]1048576
        UefiNtfsImageSha256   = "72683fa1250eeea772d3399277b434d4e55ba8dd0dc926e52d817e701fc2eb9e"
        UsbRobocopyThreads    = [int]8
        GptBasicDataGuid      = "{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}"
        GptPreWriteAttributes = "0x8000000000000000"
        GptLockedAttributes   = "0x8000000000000000"
    }
}

function Get-WinUtilByteArraySha256 {
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-WinUtilUSBTotalContentBytes {
    <#
    .SYNOPSIS
        Computes total content bytes across the Windows ISO source, optional Fast Overlay, and bundled custom installers.
    #>
    param(
        [Parameter(Mandatory)][string]$StreamSource,
        [string]$OverlayDir = ""
    )

    [int64]$sourceBytes = 0
    if (Test-Path -LiteralPath $StreamSource) {
        $sourceSum = (Get-ChildItem -LiteralPath $StreamSource -File -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($sourceSum) { $sourceBytes = [int64]$sourceSum }
    }

    [int64]$overlayBytes = 0
    if ($OverlayDir -and (Test-Path -LiteralPath $OverlayDir)) {
        $overlaySum = (Get-ChildItem -LiteralPath $OverlayDir -File -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($overlaySum) { $overlayBytes = [int64]$overlaySum }
    }

    $installersRoot = if ($OverlayDir -and (Test-Path -LiteralPath $OverlayDir)) { $OverlayDir } else { $StreamSource }
    $installersDir = Join-Path $installersRoot 'sources\$OEM$\$Docs\Public\Desktop\Installers'
    [int64]$customInstallerBytes = 0
    if (Test-Path -LiteralPath $installersDir) {
        $instSum = (Get-ChildItem -LiteralPath $installersDir -File -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($instSum) { $customInstallerBytes = [int64]$instSum }
    }

    return [pscustomobject]@{
        SourceBytes          = $sourceBytes
        OverlayBytes         = $overlayBytes
        CustomInstallerBytes = $customInstallerBytes
        TotalBytes           = ($sourceBytes + $overlayBytes)
    }
}

function Assert-WinUtilUSBDiskCapacity {
    <#
    .SYNOPSIS
        Validates that a disk can fit the GPT overhead, 1 MiB UEFI:NTFS partition, and ISO content.
    #>
    param(
        [Parameter(Mandatory)][int]$DiskNumber,
        [Parameter(Mandatory)][int64]$DiskSizeBytes,
        [Parameter(Mandatory)][int64]$ContentSizeBytes,
        [int64]$CustomInstallerBytes = 0
    )

    $oneMiB = [int64]1048576
    $minNtfsBytes = [int64]64 * $oneMiB
    $ntfsOverheadBytes = [int64]32 * $oneMiB
    $usableEnd = [int64]([Math]::Floor(($DiskSizeBytes - $oneMiB) / $oneMiB) * $oneMiB)
    $part1Size = $usableEnd - (2 * $oneMiB)

    if ($part1Size -lt $minNtfsBytes) {
        throw "Disk $DiskNumber is too small for Windows 11 GPT NTFS + UEFI:NTFS layout (usable NTFS partition: $([math]::Round($part1Size / 1MB, 1)) MB, minimum: 64 MB)."
    }

    $requiredBytes = $ContentSizeBytes + $ntfsOverheadBytes
    if ($part1Size -lt $requiredBytes) {
        $installerDetail = if ($CustomInstallerBytes -gt 0) {
            " (including $([math]::Round($CustomInstallerBytes / 1GB, 2)) GB of bundled custom installers)"
        } else {
            ""
        }
        throw "Disk $DiskNumber is too small for the selected image$installerDetail. Required (with NTFS/GPT/UEFI:NTFS overhead): $([math]::Round($requiredBytes / 1GB, 2)) GB, available: $([math]::Round($part1Size / 1GB, 2)) GB."
    }

    return [pscustomobject]@{
        Part1SizeBytes = $part1Size
        Part1SizeMB    = [int][Math]::Floor($part1Size / $oneMiB)
    }
}

function Select-WinUtilUSBPartitions {
    <#
    .SYNOPSIS
        Selects the NTFS data partition and 1 MiB UEFI:NTFS partition by size and role rather than position.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Partitions,
        [int64]$ExpectedUefiSizeBytes = 1048576
    )

    $msrGuid = "{e3c9e316-0b5c-4db8-817d-f92df000b952}"
    $minNtfsBytes = [int64]64 * 1048576

    $uefiMatches = @($Partitions | Where-Object { [int64]$_.Size -eq $ExpectedUefiSizeBytes })
    if ($uefiMatches.Count -ne 1) {
        throw "Expected exactly 1 UEFI:NTFS partition of $ExpectedUefiSizeBytes bytes, found $($uefiMatches.Count)."
    }
    $uefiPart = $uefiMatches[0]

    $ntfsMatches = @($Partitions | Where-Object {
        $_.PartitionNumber -ne $uefiPart.PartitionNumber -and
        ([string]$_.GptType).ToLowerInvariant() -ne $msrGuid -and
        ([string]$_.Type) -ne "Reserved" -and
        [int64]$_.Size -ge $minNtfsBytes
    })
    if ($ntfsMatches.Count -ne 1) {
        throw "Expected exactly 1 NTFS data partition (>= 64 MiB, excluding MSR/Reserved), found $($ntfsMatches.Count)."
    }

    return [pscustomobject]@{
        NtfsPartition = $ntfsMatches[0]
        UefiPartition = $uefiPart
    }
}

function Get-WinUtilUefiNtfsImageBytes {
    <#
    .SYNOPSIS
        Loads the pinned 1 MiB Rufus UEFI:NTFS image bytes and verifies exact length and SHA-256.
    #>
    $constants = Get-WinUtilISOConstants
    $bytes = $null
    $embeddedBase64 = Get-Variable -Name WinUtilUefiNtfsImgBase64 -ValueOnly -ErrorAction SilentlyContinue
    $syncVar = Get-Variable -Name sync -ValueOnly -ErrorAction SilentlyContinue

    if ($embeddedBase64) {
        $bytes = [Convert]::FromBase64String([string]$embeddedBase64)
    } elseif ($syncVar -and $syncVar.configs -and $syncVar.configs["uefiNtfsImgBase64"]) {
        $bytes = [Convert]::FromBase64String([string]$syncVar.configs["uefiNtfsImgBase64"])
    } else {
        $candidatePaths = @()
        if ($PSScriptRoot) {
            $candidatePaths += (Join-Path $PSScriptRoot "..\..\res\uefi-ntfs.img")
        }
        $candidatePaths += (Join-Path (Get-Location).Path "res\uefi-ntfs.img")
        foreach ($path in $candidatePaths) {
            if ($path -and (Test-Path -LiteralPath $path)) {
                $bytes = [IO.File]::ReadAllBytes($path)
                break
            }
        }
    }

    if (-not $bytes) {
        throw "Pinned UEFI:NTFS image asset (res\uefi-ntfs.img / embedded Base64) was not found."
    }
    if ($bytes.Length -ne $constants.UefiNtfsImageSize) {
        throw "UEFI:NTFS image size mismatch: expected $($constants.UefiNtfsImageSize) bytes, got $($bytes.Length)."
    }

    $hash = Get-WinUtilByteArraySha256 -Bytes $bytes
    if ($hash -ne $constants.UefiNtfsImageSha256) {
        throw "UEFI:NTFS image SHA-256 mismatch: expected $($constants.UefiNtfsImageSha256), got $hash."
    }

    return $bytes
}

function Initialize-WinUtilRawDiskIOType {
    if ("WinUtil.RawDiskIO" -as [type]) { return }

    Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace WinUtil
{
    public static class RawDiskIO
    {
        private const uint GENERIC_READ = 0x80000000;
        private const uint GENERIC_WRITE = 0x40000000;
        private const uint FILE_SHARE_READ = 0x00000001;
        private const uint FILE_SHARE_WRITE = 0x00000002;
        private const uint OPEN_EXISTING = 3;
        private const uint FILE_FLAG_NO_BUFFERING = 0x20000000;
        private const uint FILE_FLAG_WRITE_THROUGH = 0x80000000;
        private const int FILE_BEGIN = 0;
        private const uint FSCTL_LOCK_VOLUME = 0x00090018;
        private const uint FSCTL_UNLOCK_VOLUME = 0x0009001C;
        private const uint FSCTL_DISMOUNT_VOLUME = 0x00090020;

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(
            string lpFileName,
            uint dwDesiredAccess,
            uint dwShareMode,
            IntPtr lpSecurityAttributes,
            uint dwCreationDisposition,
            uint dwFlagsAndAttributes,
            IntPtr hTemplateFile);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetFilePointerEx(
            SafeFileHandle hFile,
            long liDistanceToMove,
            out long lpNewFilePointer,
            int dwMoveMethod);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool WriteFile(
            SafeFileHandle hFile,
            IntPtr lpBuffer,
            uint nNumberOfBytesToWrite,
            out uint lpNumberOfBytesWritten,
            IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool ReadFile(
            SafeFileHandle hFile,
            IntPtr lpBuffer,
            uint nNumberOfBytesToRead,
            out uint lpNumberOfBytesRead,
            IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool FlushFileBuffers(SafeFileHandle hFile);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool DeviceIoControl(
            SafeFileHandle hDevice,
            uint dwIoControlCode,
            IntPtr lpInBuffer,
            uint nInBufferSize,
            IntPtr lpOutBuffer,
            uint nOutBufferSize,
            out uint lpBytesReturned,
            IntPtr lpOverlapped);

        public static bool TryDismountVolume(string volumePath)
        {
            if (string.IsNullOrWhiteSpace(volumePath))
                return false;

            string normalized = volumePath.TrimEnd('\\');
            if (string.IsNullOrEmpty(normalized))
                return false;

            using (SafeFileHandle handle = CreateFileW(
                normalized,
                GENERIC_READ | GENERIC_WRITE,
                FILE_SHARE_READ | FILE_SHARE_WRITE,
                IntPtr.Zero,
                OPEN_EXISTING,
                0,
                IntPtr.Zero))
            {
                if (handle.IsInvalid)
                    return false;

                uint bytesReturned;
                bool locked = DeviceIoControl(handle, FSCTL_LOCK_VOLUME, IntPtr.Zero, 0, IntPtr.Zero, 0, out bytesReturned, IntPtr.Zero);
                bool dismounted = DeviceIoControl(handle, FSCTL_DISMOUNT_VOLUME, IntPtr.Zero, 0, IntPtr.Zero, 0, out bytesReturned, IntPtr.Zero);
                if (locked)
                {
                    DeviceIoControl(handle, FSCTL_UNLOCK_VOLUME, IntPtr.Zero, 0, IntPtr.Zero, 0, out bytesReturned, IntPtr.Zero);
                }
                return dismounted;
            }
        }

        public static IntPtr AlignPointer(IntPtr rawPointer, int alignment)
        {
            long align = Math.Max(alignment, 4096);
            long addr = rawPointer.ToInt64();
            long aligned = (addr + align - 1) & ~(align - 1);
            return new IntPtr(aligned);
        }

        public static void WriteSectorAligned(int diskNumber, long byteOffset, byte[] data)
        {
            if (byteOffset < 0 || (byteOffset % 512) != 0)
                throw new ArgumentException("byteOffset must be non-negative and 512-byte aligned.");
            if (data == null || data.Length == 0 || (data.Length % 512) != 0)
                throw new ArgumentException("data length must be non-empty and 512-byte aligned.");

            string path = @"\\.\PhysicalDrive" + diskNumber;
            IntPtr rawBuffer = IntPtr.Zero;
            using (SafeFileHandle handle = CreateFileW(
                path,
                GENERIC_READ | GENERIC_WRITE,
                FILE_SHARE_READ | FILE_SHARE_WRITE,
                IntPtr.Zero,
                OPEN_EXISTING,
                FILE_FLAG_WRITE_THROUGH | FILE_FLAG_NO_BUFFERING,
                IntPtr.Zero))
            {
                if (handle.IsInvalid)
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Failed to open " + path + " for raw write.");

                long newPos;
                if (!SetFilePointerEx(handle, byteOffset, out newPos, FILE_BEGIN))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Failed to seek on " + path + ".");

                try
                {
                    int alignment = 4096;
                    rawBuffer = Marshal.AllocHGlobal(data.Length + alignment);
                    IntPtr alignedBuffer = AlignPointer(rawBuffer, alignment);
                    Marshal.Copy(data, 0, alignedBuffer, data.Length);

                    uint written;
                    if (!WriteFile(handle, alignedBuffer, (uint)data.Length, out written, IntPtr.Zero) || written != (uint)data.Length)
                        throw new Win32Exception(Marshal.GetLastWin32Error(), "Raw write failed on " + path + " (wrote " + written + "/" + data.Length + " bytes).");
                }
                finally
                {
                    if (rawBuffer != IntPtr.Zero)
                        Marshal.FreeHGlobal(rawBuffer);
                }

                if (!FlushFileBuffers(handle))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "FlushFileBuffers failed on " + path + ".");
            }
        }

        public static byte[] ReadSectorAligned(int diskNumber, long byteOffset, int length)
        {
            if (byteOffset < 0 || (byteOffset % 512) != 0)
                throw new ArgumentException("byteOffset must be non-negative and 512-byte aligned.");
            if (length <= 0 || (length % 512) != 0)
                throw new ArgumentException("length must be positive and 512-byte aligned.");

            string path = @"\\.\PhysicalDrive" + diskNumber;
            IntPtr rawBuffer = IntPtr.Zero;
            using (SafeFileHandle handle = CreateFileW(
                path,
                GENERIC_READ,
                FILE_SHARE_READ | FILE_SHARE_WRITE,
                IntPtr.Zero,
                OPEN_EXISTING,
                FILE_FLAG_NO_BUFFERING,
                IntPtr.Zero))
            {
                if (handle.IsInvalid)
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Failed to open " + path + " for raw read.");

                long newPos;
                if (!SetFilePointerEx(handle, byteOffset, out newPos, FILE_BEGIN))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Failed to seek on " + path + ".");

                try
                {
                    int alignment = 4096;
                    rawBuffer = Marshal.AllocHGlobal(length + alignment);
                    IntPtr alignedBuffer = AlignPointer(rawBuffer, alignment);

                    uint read;
                    if (!ReadFile(handle, alignedBuffer, (uint)length, out read, IntPtr.Zero) || read != (uint)length)
                        throw new Win32Exception(Marshal.GetLastWin32Error(), "Raw read failed on " + path + " (read " + read + "/" + length + " bytes).");

                    byte[] buffer = new byte[length];
                    Marshal.Copy(alignedBuffer, buffer, 0, length);
                    return buffer;
                }
                finally
                {
                    if (rawBuffer != IntPtr.Zero)
                        Marshal.FreeHGlobal(rawBuffer);
                }
            }
        }
    }
}
"@
}

function Get-WinUtilEligibleUSBDisks {
    <#
    .SYNOPSIS
        Returns only removable USB disks containing no OS, System, Boot, or Pagefile partitions.
    #>
    $systemDriveLetter = if ($env:SystemDrive) { $env:SystemDrive.TrimEnd(':') } else { 'C' }
    $usbDisks = @(Get-Disk | Where-Object { $_.BusType -eq "USB" -and -not $_.IsBoot -and -not $_.IsSystem -and -not $_.IsOffline } | Sort-Object Number)
    $eligible = [System.Collections.Generic.List[object]]::new()

    foreach ($disk in $usbDisks) {
        $partitions = @(Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue)
        $hasProtected = $false
        foreach ($p in $partitions) {
            if ($p.IsBoot -or $p.IsSystem -or $p.IsPagefile -or ($p.DriveLetter -and [string]$p.DriveLetter -eq $systemDriveLetter)) {
                $hasProtected = $true
                break
            }
        }
        if (-not $hasProtected) {
            $eligible.Add($disk)
        }
    }

    return @($eligible)
}

function Get-WinUtilDiskFingerprint {
    param([Parameter(Mandatory)][int]$DiskNumber)

    $disk = Get-Disk -Number $DiskNumber -ErrorAction Stop
    $parts = @(Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue | Sort-Object PartitionNumber | ForEach-Object {
        "$($_.PartitionNumber)|$($_.Offset)|$($_.Size)|$($_.GptType)|$($_.Type)|$($_.DriveLetter)"
    })
    $layoutRaw = $parts -join ";"
    $layoutBytes = [System.Text.Encoding]::UTF8.GetBytes($layoutRaw)
    $layoutHash = Get-WinUtilByteArraySha256 -Bytes $layoutBytes

    return [pscustomobject]@{
        DiskNumber          = [int]$disk.Number
        UniqueId            = [string]$disk.UniqueId
        SerialNumber        = ([string]$disk.SerialNumber).Trim()
        Model               = ([string]$disk.FriendlyName).Trim()
        Size                = [int64]$disk.Size
        BusType             = [string]$disk.BusType
        IsBoot              = [bool]$disk.IsBoot
        IsSystem            = [bool]$disk.IsSystem
        PartitionLayoutHash = $layoutHash
    }
}

function Test-WinUtilDiskFingerprintMatch {
    param(
        [Parameter(Mandatory)][pscustomobject]$Before,
        [Parameter(Mandatory)][pscustomobject]$After
    )

    $mismatches = [System.Collections.Generic.List[string]]::new()
    foreach ($field in @("DiskNumber", "UniqueId", "SerialNumber", "Model", "Size", "BusType", "IsBoot", "IsSystem", "PartitionLayoutHash")) {
        if ([string]$Before.$field -ne [string]$After.$field) {
            $mismatches.Add("$field changed ('$($Before.$field)' -> '$($After.$field)')")
        }
    }
    return [pscustomobject]@{
        IsMatch    = ($mismatches.Count -eq 0)
        Mismatches = @($mismatches)
    }
}

function Invoke-WinUtilISORefreshUSBDrives {
    $combo     = $sync["WPFWin11ISOUSBDriveComboBox"]
    $removable = @(Get-WinUtilEligibleUSBDisks)

    $combo.Items.Clear()

    if ($removable.Count -eq 0) {
        [void]$combo.Items.Add("No eligible USB drives detected.")
        $combo.SelectedIndex = 0
        $sync["Win11ISOUSBDisks"] = @()
        Write-WinUtilISOLog "No eligible USB drives detected."
        return
    }

    if ($removable.Count -ge 2) {
        [void]$combo.Items.Add("Select a USB drive...")
    }

    foreach ($disk in $removable) {
        $sizeGB = [math]::Round($disk.Size / 1GB, 1)
        $serial = ([string]$disk.SerialNumber).Trim()
        $serialLabel = if ($serial) { " | S/N: $serial" } else { "" }
        [void]$combo.Items.Add("Disk $($disk.Number): $($disk.FriendlyName)  [$sizeGB GB] - $($disk.PartitionStyle)$serialLabel")
    }

    # For 2+ disks, index 0 is the placeholder prompt so a disk is NEVER auto-selected.
    $combo.SelectedIndex = 0
    Write-WinUtilISOLog "Found $($removable.Count) eligible USB drive(s)."
    $sync["Win11ISOUSBDisks"] = $removable
}

function Get-WinUtilFreeDriveLetter {
    <#
    .SYNOPSIS
        Returns the first unused drive letter between D and Z, or $null when there is none.
    #>

    $used = (Get-PSDrive -PSProvider FileSystem).Name
    foreach ($c in [char[]](68..90)) {
        if ($used -notcontains [string]$c) { return $c }
    }
    return $null
}

function Invoke-WinUtilISOWriteUSB {
    $contentsDir = $sync["Win11ISOContentsDir"]
    $workDir     = $sync["Win11ISOWorkDir"]
    $usbDisks    = @($sync["Win11ISOUSBDisks"])

    if (-not $contentsDir -or -not (Test-Path -LiteralPath $contentsDir)) {
        Show-WinUtilMessage -Message "No modified ISO content or overlay found. Please run Step 2 first." -Title "Not Ready" -Button "OK" -Icon "Warning" | Out-Null
        return
    }

    $combo = $sync["WPFWin11ISOUSBDriveComboBox"]
    $selectedItemText = [string]$combo.SelectedItem

    if ($usbDisks.Count -eq 0) {
        Show-WinUtilMessage -Message "No eligible USB drives detected. Connect a removable USB drive and click Refresh." -Title "No Drive Available" -Button "OK" -Icon "Warning" | Out-Null
        return
    }

    $targetDisk = $null
    if ($selectedItemText -match 'Disk\s+(\d+):') {
        $selectedDiskNum = [int]$Matches[1]
        $targetDisk = $usbDisks | Where-Object { $_.Number -eq $selectedDiskNum } | Select-Object -First 1
    }

    if (-not $targetDisk) {
        Show-WinUtilMessage -Message "Please explicitly select a target USB drive from the dropdown." -Title "No Drive Selected" -Button "OK" -Icon "Warning" | Out-Null
        return
    }

    $diskNum = [int]$targetDisk.Number

    # Capture pre-wipe fingerprint BEFORE confirmation dialog
    try {
        $preFingerprint = Get-WinUtilDiskFingerprint -DiskNumber $diskNum
    } catch {
        Show-WinUtilMessage -Message "Could not inspect target Disk $diskNum`:`n`n$_" -Title "Disk Inspection Failed" -Button "OK" -Icon "Error" | Out-Null
        return
    }

    if ($preFingerprint.BusType -ne "USB" -or $preFingerprint.IsBoot -or $preFingerprint.IsSystem) {
        Show-WinUtilMessage -Message "Refusing to erase Disk $diskNum because it is not an eligible removable USB data disk." -Title "Blocked Disk" -Button "OK" -Icon "Error" | Out-Null
        return
    }

    $sizeGB = [math]::Round($preFingerprint.Size / 1GB, 2)
    $serialDisplay = if ($preFingerprint.SerialNumber) { $preFingerprint.SerialNumber } else { "(unavailable)" }

    $confirmMsg = @(
        "ALL data on the following USB drive will be PERMANENTLY ERASED:"
        ""
        "  Disk Number : Disk $($preFingerprint.DiskNumber)"
        "  Model       : $($preFingerprint.Model)"
        "  Capacity    : $sizeGB GB ($($preFingerprint.Size) bytes)"
        "  Serial      : $serialDisplay"
        ""
        "Are you sure you want to continue?"
    ) -join "`n"

    $confirm = Show-WinUtilMessage -Message $confirmMsg -Title "Confirm USB Erase" -Button "YesNo" -Icon "Warning"
    if ($confirm -ne "Yes") {
        Write-WinUtilISOLog "USB write cancelled by user."
        return
    }

    # Immediate TOCTOU check right after confirmation
    try {
        $postConfirmFingerprint = Get-WinUtilDiskFingerprint -DiskNumber $diskNum
    } catch {
        Show-WinUtilMessage -Message "Target disk changed or disappeared after confirmation. Aborting safely without modifying any disk." -Title "Disk Changed" -Button "OK" -Icon "Error" | Out-Null
        return
    }
    $postConfirmCheck = Test-WinUtilDiskFingerprintMatch -Before $preFingerprint -After $postConfirmFingerprint
    if (-not $postConfirmCheck.IsMatch) {
        $reason = $postConfirmCheck.Mismatches -join "; "
        Write-WinUtilISOLog -Level "ERROR" -Message "Target disk changed after confirmation: $reason"
        Show-WinUtilMessage -Message "Target disk changed after confirmation. Aborting safely without wiping any disk.`n`nDetails: $reason" -Title "Disk Changed" -Button "OK" -Icon "Error" | Out-Null
        return
    }

    Start-WinUtilJob -Name "USB write" -Description "Writing USB drive" -Parameters @{
        DiskNumber     = $diskNum
        ContentsDir    = $contentsDir
        WorkDir        = $workDir
        PreFingerprint = $preFingerprint
    } -ScriptBlock {
        param($DiskNumber, $contentsDir, $WorkDir, $PreFingerprint)

        Invoke-WPFUIThread -ScriptBlock { $sync["WPFWin11ISOWriteUSBButton"].IsEnabled = $false }
        Set-WinUtilISOStep -Step "Working" -Label "Writing the USB drive"

        $constants = Get-WinUtilISOConstants
        $stage = "Init"
        $diskWiped = $false
        $mountedIsoByThisRun = [ref]$false
        $mountedIsoPath = $null
        $tempFiles = [System.Collections.Generic.List[string]]::new()

        try {
            # Late-partitioning prerequisite checks BEFORE touching the disk
            $stage = "UEFI_NTFS_Asset_Validated"
            Write-WinUtilISOLog "Validating pinned UEFI:NTFS bootloader image..."
            $uefiNtfsBytes = Get-WinUtilUefiNtfsImageBytes
            Write-WinUtilISOLog "UEFI:NTFS image verified ($($uefiNtfsBytes.Length) bytes, SHA-256 matched)."

            $manifest = if ($WorkDir) { Get-WinUtilISOOverlayManifest -WorkDir $WorkDir } else { $null }
            $fastOverlay = [bool]($manifest -and $manifest.FastOverlay -and $manifest.OverlayDir)
            $streamSource = $contentsDir
            $overlayDir = $null
            if ($fastOverlay) {
                $stage = "ISO_Mounted"
                $mountedIsoPath = [string]$manifest.SourceIsoPath
                $streamSource = Resolve-WinUtilISOSourceDrive -IsoPath $mountedIsoPath -MountedByThisCall $mountedIsoByThisRun
                $overlayDir = [string]$manifest.OverlayDir
                if (-not (Test-Path -LiteralPath $overlayDir)) {
                    throw "Overlay directory not found: $overlayDir"
                }
            }

            $sourceWimPath = Join-Path $streamSource "sources\install.wim"
            $sourceEsdPath = Join-Path $streamSource "sources\install.esd"
            $sourceImageFile = if (Test-Path -LiteralPath $sourceWimPath) { $sourceWimPath } elseif (Test-Path -LiteralPath $sourceEsdPath) { $sourceEsdPath } else { $null }
            if (-not $sourceImageFile) {
                throw "No sources\install.wim or sources\install.esd found at '$streamSource'."
            }
            $sourceImageLeaf = Split-Path -Path $sourceImageFile -Leaf
            $sourceImageSize = (Get-Item -LiteralPath $sourceImageFile).Length

            # Pre-wipe disk revalidation (TOCTOU) and capacity check BEFORE diskpart clean
            $stage = "Disk_Revalidated"
            Step-WinUtilJob -Status "Re-validating target disk..." -Percent 5
            $currentFingerprint = Get-WinUtilDiskFingerprint -DiskNumber $DiskNumber
            if ($currentFingerprint.BusType -ne "USB" -or $currentFingerprint.IsBoot -or $currentFingerprint.IsSystem) {
                throw "Target Disk $DiskNumber failed removable USB safety check."
            }
            $matchResult = Test-WinUtilDiskFingerprintMatch -Before $PreFingerprint -After $currentFingerprint
            if (-not $matchResult.IsMatch) {
                throw "Target disk changed after confirmation: $($matchResult.Mismatches -join '; ')"
            }

            $contentSizeInfo = Get-WinUtilUSBTotalContentBytes -StreamSource $streamSource -OverlayDir $(if ($fastOverlay -and $overlayDir) { $overlayDir } else { "" })
            $contentSizeBytes = $contentSizeInfo.TotalBytes
            if ($contentSizeInfo.CustomInstallerBytes -gt 0) {
                Write-WinUtilISOLog "Including $([math]::Round($contentSizeInfo.CustomInstallerBytes / 1MB, 1)) MB of bundled custom installers in USB capacity check."
            }
            $diskLayout = Assert-WinUtilUSBDiskCapacity -DiskNumber $DiskNumber -DiskSizeBytes $currentFingerprint.Size -ContentSizeBytes $contentSizeBytes -CustomInstallerBytes $contentSizeInfo.CustomInstallerBytes

            # Phase 1: Clean disk
            $stage = "Disk_Wiped"
            $diskWiped = $true
            Write-WinUtilISOLog "Starting direct GPT NTFS + UEFI:NTFS write to Disk $DiskNumber..."
            Step-WinUtilJob -Status "Cleaning USB drive..." -Percent 10

            $dpFile1 = Join-Path $env:TEMP "winutil_diskpart_$(Get-Random).txt"
            $tempFiles.Add($dpFile1)
            "select disk $DiskNumber`nclean`nexit" | Set-Content -Path $dpFile1 -Encoding ASCII
            Write-WinUtilISOLog "Running diskpart clean on Disk $DiskNumber..."
            $dpCleanOut = diskpart /s $dpFile1
            $dpCleanOut | Where-Object { $_ -match '\S' } | ForEach-Object { Write-WinUtilISOLog "  diskpart: $_" }

            if (($dpCleanOut -join ' ') -match 'device is not ready') {
                Write-WinUtilISOLog "Disk $DiskNumber was not ready; waiting 5 seconds and retrying clean..."
                Start-Sleep -Seconds 5
                Update-Disk -Number $DiskNumber
                $dpFile1b = Join-Path $env:TEMP "winutil_diskpart_$(Get-Random).txt"
                $tempFiles.Add($dpFile1b)
                "select disk $DiskNumber`nclean`nexit" | Set-Content -Path $dpFile1b -Encoding ASCII
                diskpart /s $dpFile1b | Where-Object { $_ -match '\S' } | ForEach-Object { Write-WinUtilISOLog "  diskpart: $_" }
            }

            # Phase 2: Initialize GPT and create aligned Partition 1 (NTFS) + Partition 2 (exact 1 MiB UEFI:NTFS)
            $stage = "GPT_Created"
            Step-WinUtilJob -Status "Creating GPT dual-partition layout..." -Percent 20
            Start-Sleep -Seconds 2
            Update-Disk -Number $DiskNumber
            $diskObj = Get-Disk -Number $DiskNumber
            if ($diskObj.PartitionStyle -eq 'RAW') {
                Initialize-Disk -Number $DiskNumber -PartitionStyle GPT
                Write-WinUtilISOLog "Disk $DiskNumber initialized as GPT."
            } else {
                Set-Disk -Number $DiskNumber -PartitionStyle GPT
                Write-WinUtilISOLog "Disk $DiskNumber converted to GPT (was $($diskObj.PartitionStyle))."
            }

            $part1SizeMB = $diskLayout.Part1SizeMB

            $dpFile2 = Join-Path $env:TEMP "winutil_diskpart2_$(Get-Random).txt"
            $tempFiles.Add($dpFile2)
            @(
                "select disk $DiskNumber"
                "create partition primary offset=1024 size=$part1SizeMB"
                "create partition primary size=1"
                "gpt attributes=$($constants.GptPreWriteAttributes)"
                "exit"
            ) | Set-Content -Path $dpFile2 -Encoding ASCII
            Write-WinUtilISOLog "Creating Partition 1 ($part1SizeMB MB NTFS) and Partition 2 (1 MiB UEFI:NTFS, locked NO_DRIVE_LETTER)..."
            diskpart /s $dpFile2 | Where-Object { $_ -match '\S' } | ForEach-Object { Write-WinUtilISOLog "  diskpart: $_" }

            Start-Sleep -Seconds 3
            Update-Disk -Number $DiskNumber
            $partitions = @(Get-Partition -DiskNumber $DiskNumber | Sort-Object PartitionNumber)
            $selectedParts = Select-WinUtilUSBPartitions -Partitions $partitions -ExpectedUefiSizeBytes $constants.UefiNtfsImageSize
            $ntfsPart = $selectedParts.NtfsPartition
            $uefiPart = $selectedParts.UefiPartition
            $part2ActualSize = [int64]$uefiPart.Size
            if ($part2ActualSize -ne $constants.UefiNtfsImageSize) {
                throw "Partition 2 size mismatch: expected $($constants.UefiNtfsImageSize) bytes, got $part2ActualSize bytes."
            }

            # Ensure Partition 2 has no drive letter and stays locked before any data copy or raw write
            if ($uefiPart.DriveLetter) {
                try {
                    Remove-PartitionAccessPath -DiskNumber $DiskNumber -PartitionNumber $uefiPart.PartitionNumber -AccessPath "$($uefiPart.DriveLetter):" -ErrorAction SilentlyContinue
                } catch {}
                $dpHide2 = Join-Path $env:TEMP "winutil_diskpart_hide_$(Get-Random).txt"
                $tempFiles.Add($dpHide2)
                @(
                    "select disk $DiskNumber"
                    "select partition $($uefiPart.PartitionNumber)"
                    "gpt attributes=$($constants.GptLockedAttributes)"
                    "exit"
                ) | Set-Content -Path $dpHide2 -Encoding ASCII
                diskpart /s $dpHide2 | Where-Object { $_ -match '\S' } | ForEach-Object { Write-WinUtilISOLog "  diskpart: $_" }
                Update-Disk -Number $DiskNumber
            }
            Write-WinUtilISOLog "Partition $($uefiPart.PartitionNumber) locked with GPT attributes $($constants.GptLockedAttributes) (no drive letter)."

            # Phase 3: Format Partition 1 as NTFS (no WIM splitting required!)
            $stage = "NTFS_Formatted"
            $volLabel = "W11-" + (Get-Date).ToString('yyMMdd')
            Step-WinUtilJob -Status "Formatting Partition 1 as NTFS..." -Percent 30
            Write-WinUtilISOLog "Formatting Partition $($ntfsPart.PartitionNumber) as NTFS (label: $volLabel)..."
            Get-Partition -DiskNumber $DiskNumber -PartitionNumber $ntfsPart.PartitionNumber |
                Format-Volume -FileSystem NTFS -NewFileSystemLabel $volLabel -Force -Confirm:$false | Out-Null

            Start-Sleep -Seconds 2
            Update-Disk -Number $DiskNumber
            try {
                if ($ntfsPart.DriveLetter) {
                    Remove-PartitionAccessPath -DiskNumber $DiskNumber -PartitionNumber $ntfsPart.PartitionNumber -AccessPath "$($ntfsPart.DriveLetter):" -ErrorAction SilentlyContinue
                }
            } catch {}

            $usbLetter = Get-WinUtilFreeDriveLetter
            if (-not $usbLetter) { throw "No free drive letters (D-Z) available to assign to the USB data partition." }
            Set-Partition -DiskNumber $DiskNumber -PartitionNumber $ntfsPart.PartitionNumber -NewDriveLetter $usbLetter
            Write-WinUtilISOLog "Assigned drive letter $usbLetter to NTFS data partition (Partition $($ntfsPart.PartitionNumber))."

            $usbDrive = "${usbLetter}:"
            $retries = 0
            while (-not (Test-Path -LiteralPath $usbDrive) -and $retries -lt 6) {
                $retries++
                Write-WinUtilISOLog "Waiting for $usbDrive to become accessible (attempt $retries/6)..."
                Start-Sleep -Seconds 2
            }
            if (-not (Test-Path -LiteralPath $usbDrive)) { throw "Drive $usbDrive is not accessible after letter assignment." }

            # Capacity check before copy
            $usbVolume = Get-Volume -DriveLetter $usbLetter
            $partitionFreeBytes = [int64]$usbVolume.SizeRemaining
            Write-WinUtilISOLog "Content size: $([math]::Round($contentSizeBytes / 1GB, 2)) GB. USB NTFS free: $([math]::Round($partitionFreeBytes / 1GB, 2)) GB."
            if ($contentSizeBytes -gt $partitionFreeBytes) {
                throw "Insufficient free space on USB NTFS partition. Required: $([math]::Round($contentSizeBytes / 1GB, 2)) GB, available: $([math]::Round($partitionFreeBytes / 1GB, 2)) GB."
            }

            # Phase 5: High-speed direct streaming (/J for large WIM/ESD + bounded /MT for remaining files)
            $stage = "ISO_Streamed"
            Step-WinUtilJob -Status "Streaming $sourceImageLeaf (unbuffered I/O)..." -Percent 55
            $usbSourcesDir = Join-Path $usbDrive "sources"
            New-Item -ItemType Directory -Path $usbSourcesDir -Force | Out-Null
            Write-WinUtilISOLog "Streaming $sourceImageLeaf directly with robocopy /J (no WIM splitting)..."
            Invoke-WinUtilRobocopy -Source (Join-Path $streamSource "sources") -Destination $usbSourcesDir -Arguments @($sourceImageLeaf, "/J", "/NFL", "/NDL", "/NJH", "/NJS")

            Step-WinUtilJob -Status "Streaming remaining Windows 11 files..." -Percent 70
            Write-WinUtilISOLog "Streaming remaining files with robocopy /E /MT:$($constants.UsbRobocopyThreads)..."
            Invoke-WinUtilRobocopy -Source $streamSource -Destination $usbDrive -Arguments @("/E", "/XF", "install.wim", "install.esd", "/MT:$($constants.UsbRobocopyThreads)", "/NFL", "/NDL", "/NJH", "/NJS")

            # Phase 6: Merge lightweight overlay when in Fast Overlay mode
            if ($fastOverlay -and $overlayDir) {
                $stage = "Overlay_Merged"
                Step-WinUtilJob -Status "Applying WinUtil overlay..." -Percent 85
                Write-WinUtilISOLog "Merging lightweight overlay from $overlayDir onto $usbDrive..."
                Invoke-WinUtilRobocopy -Source $overlayDir -Destination $usbDrive -Arguments @("/E", "/NFL", "/NDL", "/NJH", "/NJS")
                $stalePid = Join-Path $usbDrive "sources\PID.txt"
                if (Test-Path -LiteralPath $stalePid) {
                    Remove-Item -LiteralPath $stalePid -Force -ErrorAction SilentlyContinue
                }
            }

            # Phase 7: Mandatory Post-Write Verification Checklist
            $stage = "Post_Write_Verified"
            Step-WinUtilJob -Status "Flushing and verifying USB drive..." -Percent 92
            Write-WinUtilISOLog "Flushing NTFS volume cache for $usbLetter`:..."
            Write-VolumeCache -DriveLetter $usbLetter

            # Check 1: NTFS Partition 1 readable
            $verifyVol = Get-Volume -DriveLetter $usbLetter -ErrorAction Stop
            if ($verifyVol.FileSystem -ne "NTFS") {
                throw "Post-write verification failed: Partition 1 filesystem is '$($verifyVol.FileSystem)', expected 'NTFS'."
            }

            # Check 2: install.wim / install.esd
            $destImageFile = Join-Path $usbDrive "sources\$sourceImageLeaf"
            if (-not (Test-Path -LiteralPath $destImageFile)) {
                throw "Post-write verification failed: missing $destImageFile."
            }
            $destImageSize = (Get-Item -LiteralPath $destImageFile).Length
            if ($destImageSize -ne $sourceImageSize) {
                throw "Post-write verification failed: $sourceImageLeaf byte size mismatch (expected $sourceImageSize, got $destImageSize)."
            }

            # Check 3: Critical boot files
            foreach ($rel in @("efi\boot\bootx64.efi", "efi\microsoft\boot\bcd", "sources\boot.wim")) {
                $checkPath = Join-Path $usbDrive $rel
                if (-not (Test-Path -LiteralPath $checkPath) -or (Get-Item -LiteralPath $checkPath).Length -le 0) {
                    throw "Post-write verification failed: missing or empty critical boot file '$rel'."
                }
            }

            # Check 4: Overlay files + Negative Invariant check
            $destUnattend = Join-Path $usbDrive "autounattend.xml"
            if (-not (Test-Path -LiteralPath $destUnattend)) {
                throw "Post-write verification failed: missing autounattend.xml."
            }
            if (-not (Test-Path -LiteralPath (Join-Path $usbDrive 'sources\$OEM$'))) {
                throw "Post-write verification failed: missing sources\`$OEM`$."
            }
            if ($contentSizeInfo.CustomInstallerBytes -gt 0) {
                $destInstallersDir = Join-Path $usbDrive 'sources\$OEM$\$Docs\Public\Desktop\Installers'
                if (-not (Test-Path -LiteralPath $destInstallersDir) -or @(Get-ChildItem -LiteralPath $destInstallersDir -File -ErrorAction SilentlyContinue).Count -eq 0) {
                    throw "Post-write verification failed: missing bundled custom installers at '$destInstallersDir'."
                }
            }
            if ($manifest -and $manifest.EditionId -and -not (Test-Path -LiteralPath (Join-Path $usbDrive "sources\ei.cfg"))) {
                throw "Post-write verification failed: missing sources\ei.cfg."
            }
            if ($manifest -and ($manifest.BypassHardware -eq $false)) {
                $unattendBody = (Get-Content -LiteralPath $destUnattend -Raw) -replace '<!--[\s\S]*?-->', ''
                if ($unattendBody -match 'LabConfig|BypassTPMCheck|BypassSecureBootCheck|BypassRAMCheck|BypassCPUCheck|BypassStorageCheck|AllowUpgradesWithUnsupportedTPMOrCPU') {
                    throw "Post-write verification failed: negative invariant violated (hardware bypass key found in autounattend.xml)."
                }
            }

            # Phase 7: Verify Partition 1 first, then raw-write pre-locked Partition 2 without any subsequent rescan
            $verifyPart2 = Get-Partition -DiskNumber $DiskNumber -PartitionNumber $uefiPart.PartitionNumber -ErrorAction Stop
            if ($verifyPart2.Size -ne $constants.UefiNtfsImageSize) {
                throw "Post-write verification failed: Partition 2 size is $($verifyPart2.Size) bytes (expected $($constants.UefiNtfsImageSize))."
            }
            if ($verifyPart2.DriveLetter) {
                try {
                    Remove-PartitionAccessPath -DiskNumber $DiskNumber -PartitionNumber $uefiPart.PartitionNumber -AccessPath "$($verifyPart2.DriveLetter):" -ErrorAction SilentlyContinue
                } catch {}
                $verifyPart2 = Get-Partition -DiskNumber $DiskNumber -PartitionNumber $uefiPart.PartitionNumber -ErrorAction Stop
                if ($verifyPart2.DriveLetter) {
                    throw "Post-write verification failed: Partition 2 unexpectedly has drive letter '$($verifyPart2.DriveLetter)'."
                }
            }

            Initialize-WinUtilRawDiskIOType
            foreach ($accessPath in @($verifyPart2.AccessPaths)) {
                if ($accessPath -and ([string]$accessPath) -like '\\?\Volume{*') {
                    $null = [WinUtil.RawDiskIO]::TryDismountVolume([string]$accessPath)
                }
            }

            $stage = "UEFI_NTFS_Written"
            Step-WinUtilJob -Status "Writing UEFI:NTFS bootloader..." -Percent 95
            $part2Offset = [int64]$verifyPart2.Offset
            Write-WinUtilISOLog "Raw-writing verified UEFI:NTFS image to pre-locked Partition $($uefiPart.PartitionNumber) at offset $part2Offset..."
            [WinUtil.RawDiskIO]::WriteSectorAligned($DiskNumber, $part2Offset, $uefiNtfsBytes)

            # Check 5: Immediate raw SHA-256 read-back without any subsequent rescan
            $stage = "Post_Write_Verified"
            $readBackBytes = [WinUtil.RawDiskIO]::ReadSectorAligned($DiskNumber, $part2Offset, $constants.UefiNtfsImageSize)
            $readBackHash = Get-WinUtilByteArraySha256 -Bytes $readBackBytes
            if ($readBackHash -ne $constants.UefiNtfsImageSha256) {
                throw "Post-write verification failed: Partition 2 SHA-256 mismatch (expected $($constants.UefiNtfsImageSha256), got $readBackHash)."
            }

            Write-WinUtilISOLog "Post-write verification passed (all 6 checks OK, UEFI:NTFS SHA-256 verified)."
            Clear-WinUtilISOWorkDir -WorkDir $WorkDir
            Step-WinUtilJob -Status "USB write complete" -Percent 100
            Write-WinUtilISOLog "USB drive is ready for use."

            Invoke-WPFUIThread -Parameters @{ DiskNumber = $DiskNumber } -ScriptBlock {
                param($DiskNumber)

                $sync["WPFWin11ISODoneLabel"].Text = "Disk $DiskNumber is ready to boot from (GPT NTFS + UEFI:NTFS). Temporary files cleaned up."
                $sync["WPFWin11ISODonePanel"].Visibility = "Visible"
                $sync["WPFWin11ISOOptionUSB"].Visibility = "Collapsed"
            }
            Set-WinUtilISOStep -Step "Output"
            Show-WinUtilMessage -Message "USB drive created and verified successfully!`n`nYou can now boot from Disk $DiskNumber to install Windows 11." -Title "USB Ready" -Button "OK" -Icon "Info" | Out-Null
        } catch {
            if ($diskWiped) {
                Write-WinUtilISOLog -Level "ERROR" -Message "USB write FAILED at stage '$stage' (after disk wipe; no rollback attempted): $_"
            } else {
                Write-WinUtilISOLog -Level "ERROR" -Message "USB write FAILED at stage '$stage' (target disk left untouched): $_"
            }
            $_.Exception.Data["WinUtilErrorReported"] = $true
            Set-WinUtilISOStep -Step "Output"
            Show-WinUtilMessage -Message "USB write failed at stage '$stage':`n`n$_" -Title "USB Write Error" -Button "OK" -Icon "Error" | Out-Null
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
                    Write-WinUtilISOLog -Level "WARN" -Message "Could not dismount streamed source ISO '$mountedIsoPath': $_"
                }
            }
            foreach ($tf in $tempFiles) {
                if ($tf -and (Test-Path -LiteralPath $tf)) {
                    Remove-Item -LiteralPath $tf -Force -ErrorAction SilentlyContinue
                }
            }
            Invoke-WPFUIThread -ScriptBlock {
                $sync["WPFWin11ISOWriteUSBButton"].IsEnabled = $true

                # Cancellation skips catch, so the working page can still be up here
                if ($sync["WPFWin11ISOWorkingSection"].IsSelected) {
                    Set-WinUtilISOStep -Step "Output"
                }
            }
        }
    }
}
