<#
.SYNOPSIS
    Optional Arabic Mod Patcher / Restorer for LEGO Marvel Super Heroes (Xbox 360 GAME.DAT).
.DESCRIPTION
    Non-destructively patches Xbox 360 GAME.DAT with Arabic TEXT.CSV and Arabic NFNT (font_nxg.ft2),
    or restores GAME.DAT to its exact original bit-for-bit English state using the ~500 KB backup.
    Supports merging directly from a Steam PC Arabic-modded GAME.DAT OR pre-extracted Arabic files.
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$GameDatPath,

    [string]$ArabicCsvPath = "",
    [string]$ArabicNfntPath = "",
    [string]$SteamGameDatPath = "",

    [switch]$Restore
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $GameDatPath)) {
    throw "GAME.DAT not found: $GameDatPath"
}

$gameDir = Split-Path -Parent (Resolve-Path -LiteralPath $GameDatPath)
$backupDir = Join-Path $gameDir "ArabicMod_Backup"
$backupFile = Join-Path $backupDir "GAME.DAT.orig.bak"

# ============================================================
# RESTORE MODE: 100% bit-for-bit original English restoration
# ============================================================
if ($Restore) {
    if (-not (Test-Path -LiteralPath $backupFile)) {
        throw "Backup file not found: $backupFile (GAME.DAT may already be original English)."
    }

    $bak = [IO.File]::ReadAllBytes($backupFile)
    $magicBak = [Text.Encoding]::ASCII.GetString($bak, 0, 8)
    if ($magicBak -ne "LMARBAK1") {
        throw "Invalid backup file format."
    }

    $origLen       = [BitConverter]::ToInt64($bak, 8)
    $origFooterOff = [BitConverter]::ToInt32($bak, 16)
    $origFooterSz  = [BitConverter]::ToInt32($bak, 20)

    if ($bak.Length -ne (24 + $origFooterSz)) {
        throw "Backup file size mismatch."
    }

    $fs = [IO.File]::Open($GameDatPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        # Restore original 8-byte header
        $fs.Position = 0
        $fs.Write($bak, 16, 8)

        # Restore original footer at original offset
        $fs.Position = $origFooterOff
        $fs.Write($bak, 24, $origFooterSz)

        # Truncate back to exact original length
        $fs.SetLength($origLen)
        $fs.Flush()
    } finally {
        $fs.Dispose()
    }

    Write-Host "[OK] Restored GAME.DAT to exact original English state ($origLen bytes)."
    exit 0
}

# ============================================================
# Helper: Inspect TT Games .DAT (magic -5) to find TEXT.CSV & NFNT
# ============================================================
function Find-DatEntryIndices {
    param([IO.FileStream]$Fs, [byte[]]$Footer)

    $magic = [BitConverter]::ToInt32($Footer, 0)
    $count = [BitConverter]::ToInt32($Footer, 4)
    if ($magic -ne -5) {
        throw "Unsupported TT Games .DAT footer magic: $magic (expected -5)."
    }

    $csvIdx = -1
    $nfntIdx = -1
    $probe = New-Object byte[] 32

    for ($i = 0; $i -lt $count; $i++) {
        $eOff = 8 + ($i * 16)
        $rawOff = [BitConverter]::ToUInt32($Footer, $eOff)
        $packed = [BitConverter]::ToUInt32($Footer, $eOff + 4)
        $rawSz  = [BitConverter]::ToUInt32($Footer, $eOff + 8)
        $flags  = [BitConverter]::ToUInt32($Footer, $eOff + 12)

        if ($flags -ne 0 -or $packed -ne $rawSz) { continue }

        # TEXT.CSV is ~3.0 - 4.5 MB, starts with "LABEL","PLATFORM"
        if ($csvIdx -lt 0 -and $rawSz -gt 2000000 -and $rawSz -lt 6000000) {
            $Fs.Position = ([int64]$rawOff) -shl 8
            $null = $Fs.Read($probe, 0, 20)
            $head = [Text.Encoding]::ASCII.GetString($probe, 0, 18)
            if ($head -eq '"LABEL","PLATFORM"') {
                $csvIdx = $i
            }
        }

        # font_nxg.ft2 (NFNT) is ~1.05 MB, bytes 8..11 == "TNFN"
        if ($nfntIdx -lt 0 -and $rawSz -gt 1048704 -and $rawSz -lt 1100000) {
            $Fs.Position = ([int64]$rawOff) -shl 8
            $null = $Fs.Read($probe, 0, 16)
            $tag = [Text.Encoding]::ASCII.GetString($probe, 8, 4)
            if ($tag -eq "TNFN") {
                $nfntIdx = $i
            }
        }

        if ($csvIdx -ge 0 -and $nfntIdx -ge 0) { break }
    }

    return @{ Count = $count; CsvIdx = $csvIdx; NfntIdx = $nfntIdx }
}

function Read-DatEntryBytes {
    param([IO.FileStream]$Fs, [byte[]]$Footer, [int]$Index)
    $eOff = 8 + ($Index * 16)
    $rawOff = [BitConverter]::ToUInt32($Footer, $eOff)
    $rawSz  = [BitConverter]::ToUInt32($Footer, $eOff + 8)
    $buf = New-Object byte[] $rawSz
    $Fs.Position = ([int64]$rawOff) -shl 8
    $readTotal = 0
    while ($readTotal -lt $rawSz) {
        $n = $Fs.Read($buf, $readTotal, $rawSz - $readTotal)
        if ($n -le 0) { throw "Unexpected EOF reading entry $Index" }
        $readTotal += $n
    }
    return $buf
}

# If -SteamGameDatPath was provided, extract Arabic CSV + NFNT on the fly and merge with X360 CSV
if ($SteamGameDatPath -ne "") {
    if (-not (Test-Path -LiteralPath $SteamGameDatPath)) {
        throw "Steam GAME.DAT not found: $SteamGameDatPath"
    }

    Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Text;

public class TTTextCsvMerger {
    public static List<List<string>> ParseBody(string body) {
        var rows = new List<List<string>>();
        var row = new List<string>();
        var sb = new StringBuilder();
        bool inQuotes = false;
        int i = 0, n = body.Length;
        while (i < n) {
            char c = body[i];
            if (inQuotes) {
                if (c == '"') {
                    if (i + 1 < n && body[i + 1] == '"') { sb.Append('"'); i += 2; }
                    else { inQuotes = false; i++; }
                } else { sb.Append(c); i++; }
            } else {
                if (c == '"' && sb.Length == 0) { inQuotes = true; i++; }
                else if (c == ',') { row.Add(sb.ToString()); sb.Clear(); i++; }
                else if (c == '\r' || c == '\n') {
                    if (c == '\r' && i + 1 < n && body[i + 1] == '\n') i += 2; else i++;
                    if (row.Count > 0 || sb.Length > 0) { row.Add(sb.ToString()); sb.Clear(); rows.Add(row); row = new List<string>(); }
                } else { sb.Append(c); i++; }
            }
        }
        if (row.Count > 0 || sb.Length > 0) { row.Add(sb.ToString()); rows.Add(row); }
        return rows;
    }

    public static string SerializeBody(List<List<string>> rows) {
        var sb = new StringBuilder(4 * 1024 * 1024);
        for (int r = 0; r < rows.Count; r++) {
            var row = rows[r];
            for (int c = 0; c < row.Count; c++) {
                if (c > 0) sb.Append(',');
                sb.Append('"');
                sb.Append(row[c].Replace("\"", "\"\""));
                sb.Append('"');
            }
            sb.Append("\r\n");
            if (r == 0) sb.Append("\r\n");
        }
        return sb.ToString();
    }
}
"@

    Write-Host "Extracting Arabic TEXT.CSV and NFNT from Steam GAME.DAT..."
    $sfs = [IO.File]::OpenRead($SteamGameDatPath)
    try {
        $shdr = New-Object byte[] 8
        $null = $sfs.Read($shdr, 0, 8)
        $sfOff = [BitConverter]::ToInt32($shdr, 0)
        $sfSz  = [BitConverter]::ToInt32($shdr, 4)
        $sFooter = New-Object byte[] $sfSz
        $sfs.Position = $sfOff
        $null = $sfs.Read($sFooter, 0, $sfSz)
        $sInfo = Find-DatEntryIndices -Fs $sfs -Footer $sFooter
        if ($sInfo.CsvIdx -lt 0 -or $sInfo.NfntIdx -lt 0) {
            throw "Could not locate TEXT.CSV or NFNT in Steam GAME.DAT."
        }
        $pcCsvBytes  = Read-DatEntryBytes -Fs $sfs -Footer $sFooter -Index $sInfo.CsvIdx
        $nfntBytes   = Read-DatEntryBytes -Fs $sfs -Footer $sFooter -Index $sInfo.NfntIdx
    } finally {
        $sfs.Dispose()
    }

    # Read X360 original CSV to merge cleanly
    $xfs = [IO.File]::OpenRead($GameDatPath)
    try {
        $xhdr = New-Object byte[] 8
        $null = $xfs.Read($xhdr, 0, 8)
        $xfOff = [BitConverter]::ToInt32($xhdr, 0)
        $xfSz  = [BitConverter]::ToInt32($xhdr, 4)
        $xFooterTmp = New-Object byte[] $xfSz
        $xfs.Position = $xfOff
        $null = $xfs.Read($xFooterTmp, 0, $xfSz)
        $xInfoTmp = Find-DatEntryIndices -Fs $xfs -Footer $xFooterTmp
        $xCsvBytes = Read-DatEntryBytes -Fs $xfs -Footer $xFooterTmp -Index $xInfoTmp.CsvIdx
    } finally {
        $xfs.Dispose()
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $pcRaw = $utf8NoBom.GetString($pcCsvBytes)
    $xRaw  = $utf8NoBom.GetString($xCsvBytes)
    $marker = "`n`n *** DONE *** "
    $pcRows = [TTTextCsvMerger]::ParseBody($pcRaw.Substring(0, $pcRaw.LastIndexOf($marker)))
    $xIdxMark = $xRaw.LastIndexOf($marker)
    $xRows  = [TTTextCsvMerger]::ParseBody($xRaw.Substring(0, $xIdxMark))
    $xTail  = $xRaw.Substring($xIdxMark)

    $pcExact = @{}
    $pcByLabel = @{}
    for ($i = 1; $i -lt $pcRows.Count; $i++) {
        $r = $pcRows[$i]
        if ($r.Count -lt 5) { continue }
        $pcExact[($r[0] + '|' + $r[1])] = $r
        if (-not $pcByLabel.ContainsKey($r[0])) { $pcByLabel[$r[0]] = $r }
    }
    $mergedCount = 0
    for ($i = 1; $i -lt $xRows.Count; $i++) {
        $xr = $xRows[$i]
        if ($xr.Count -lt 5) { continue }
        $pr = $pcExact[($xr[0] + '|' + $xr[1])]
        if ($null -eq $pr) { $pr = $pcByLabel[$xr[0]] }
        if ($null -ne $pr) {
            $xr[3] = $pr[3]
            $xr[4] = $pr[4]
            $mergedCount++
        }
    }
    $csvBytes = $utf8NoBom.GetBytes(([TTTextCsvMerger]::SerializeBody($xRows)) + $xTail)
    Write-Host "Merged $mergedCount / $($xRows.Count - 1) Xbox 360 rows from Steam Arabic mod."
} else {
    if (-not (Test-Path -LiteralPath $ArabicCsvPath)) { throw "Arabic CSV not found: $ArabicCsvPath" }
    if (-not (Test-Path -LiteralPath $ArabicNfntPath)) { throw "Arabic NFNT not found: $ArabicNfntPath" }
    $csvBytes  = [IO.File]::ReadAllBytes($ArabicCsvPath)
    $nfntBytes = [IO.File]::ReadAllBytes($ArabicNfntPath)
}

# Sanity-check payload headers before touching GAME.DAT
if ([Text.Encoding]::ASCII.GetString($csvBytes, 0, 18) -ne '"LABEL","PLATFORM"') {
    throw "Arabic CSV payload does not start with valid TT Games CSV header."
}
if ([Text.Encoding]::ASCII.GetString($nfntBytes, 8, 4) -ne "TNFN") {
    throw "Arabic NFNT payload does not contain valid TNFN header."
}

# ============================================================
# PATCH MODE: Save backup (first time only) & patch GAME.DAT
# ============================================================
if (Test-Path -LiteralPath $backupFile) {
    Write-Host "Existing backup detected — restoring clean baseline before re-patching..."
    & $PSCommandPath -GameDatPath $GameDatPath -Restore
}

$fs = [IO.File]::Open($GameDatPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
try {
    $origLen = $fs.Length
    $hdr = New-Object byte[] 8
    $fs.Position = 0
    $null = $fs.Read($hdr, 0, 8)
    $origFooterOff = [BitConverter]::ToInt32($hdr, 0)
    $origFooterSz  = [BitConverter]::ToInt32($hdr, 4)

    if (($origFooterOff + $origFooterSz) -ne $origLen) {
        throw "Unexpected GAME.DAT layout: footerOff($origFooterOff) + footerSz($origFooterSz) != fileLen($origLen)"
    }

    $footer = New-Object byte[] $origFooterSz
    $fs.Position = $origFooterOff
    $null = $fs.Read($footer, 0, $origFooterSz)

    $info = Find-DatEntryIndices -Fs $fs -Footer $footer
    if ($info.CsvIdx -lt 0 -or $info.NfntIdx -lt 0) {
        throw "Failed to locate TEXT.CSV (idx=$($info.CsvIdx)) or NFNT (idx=$($info.NfntIdx)) in Xbox 360 GAME.DAT."
    }
    Write-Host ("Located Xbox 360 entries: TEXT.CSV idx=$($info.CsvIdx), NFNT idx=$($info.NfntIdx) (total=$($info.Count))")

    # 1. Write exact reversible backup BEFORE modifying GAME.DAT
    if (-not (Test-Path -LiteralPath $backupDir)) {
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    }
    $bakMs = New-Object IO.MemoryStream
    $bakMagic = [Text.Encoding]::ASCII.GetBytes("LMARBAK1")
    $bakMs.Write($bakMagic, 0, 8)
    $bakMs.Write([BitConverter]::GetBytes([int64]$origLen), 0, 8)
    $bakMs.Write($hdr, 0, 8)
    $bakMs.Write($footer, 0, $origFooterSz)
    [IO.File]::WriteAllBytes($backupFile, $bakMs.ToArray())
    $bakMs.Dispose()
    Write-Host "[OK] Saved reversible backup: $backupFile"

    # 2. Align append position to 256 bytes starting at origFooterOff
    $padZeros = New-Object byte[] 256
    $pos = [int64]$origFooterOff
    $rem = [int]($pos % 256)
    if ($rem -ne 0) {
        $pad = 256 - $rem
        $fs.Position = $pos
        $fs.Write($padZeros, 0, $pad)
        $pos += $pad
    }

    # 3. Write Arabic TEXT.CSV
    $csvOff = $pos
    $fs.Position = $csvOff
    $fs.Write($csvBytes, 0, $csvBytes.Length)
    $pos += $csvBytes.Length
    $rem = [int]($pos % 256)
    if ($rem -ne 0) {
        $pad = 256 - $rem
        $fs.Write($padZeros, 0, $pad)
        $pos += $pad
    }

    # 4. Write Arabic NFNT
    $nfntOff = $pos
    $fs.Position = $nfntOff
    $fs.Write($nfntBytes, 0, $nfntBytes.Length)
    $pos += $nfntBytes.Length
    $rem = [int]($pos % 256)
    if ($rem -ne 0) {
        $pad = 256 - $rem
        $fs.Write($padZeros, 0, $pad)
        $pos += $pad
    }

    # 5. Update footer entries for TEXT.CSV and NFNT
    $csvEntryOff = 8 + ($info.CsvIdx * 16)
    [Array]::Copy([BitConverter]::GetBytes([uint32]($csvOff -shr 8)), 0, $footer, $csvEntryOff, 4)
    [Array]::Copy([BitConverter]::GetBytes([uint32]$csvBytes.Length), 0, $footer, $csvEntryOff + 4, 4)
    [Array]::Copy([BitConverter]::GetBytes([uint32]$csvBytes.Length), 0, $footer, $csvEntryOff + 8, 4)
    [Array]::Copy([BitConverter]::GetBytes([uint32]0), 0, $footer, $csvEntryOff + 12, 4)

    $nfntEntryOff = 8 + ($info.NfntIdx * 16)
    [Array]::Copy([BitConverter]::GetBytes([uint32]($nfntOff -shr 8)), 0, $footer, $nfntEntryOff, 4)
    [Array]::Copy([BitConverter]::GetBytes([uint32]$nfntBytes.Length), 0, $footer, $nfntEntryOff + 4, 4)
    [Array]::Copy([BitConverter]::GetBytes([uint32]$nfntBytes.Length), 0, $footer, $nfntEntryOff + 8, 4)
    [Array]::Copy([BitConverter]::GetBytes([uint32]0), 0, $footer, $nfntEntryOff + 12, 4)

    # 6. Write updated footer at newFooterOff
    $newFooterOff = [int32]$pos
    $fs.Position = $newFooterOff
    $fs.Write($footer, 0, $origFooterSz)
    $newLen = $pos + $origFooterSz
    $fs.SetLength($newLen)

    # 7. Update 8-byte header at offset 0
    $fs.Position = 0
    $fs.Write([BitConverter]::GetBytes($newFooterOff), 0, 4)
    $fs.Write([BitConverter]::GetBytes($origFooterSz), 0, 4)
    $fs.Flush()

    Write-Host ("[OK] Patched GAME.DAT successfully!")
    Write-Host ("     TEXT.CSV -> offset 0x{0:X} ({1} bytes)" -f $csvOff, $csvBytes.Length)
    Write-Host ("     NFNT     -> offset 0x{0:X} ({1} bytes)" -f $nfntOff, $nfntBytes.Length)
    Write-Host ("     Footer   -> offset 0x{0:X} ({1} bytes)" -f $newFooterOff, $origFooterSz)
    Write-Host ("     New size -> {0} bytes (was {1} bytes)" -f $newLen, $origLen)
} finally {
    $fs.Dispose()
}
