# HyperX NGENUITY audio and shutdown fixes

[简体中文](README.zh-CN.md)

Unofficial patches for specific Windows x64 builds of HyperX NGENUITY. Check your NGENUITY version before downloading.

| NGENUITY | What the patch addresses | Download |
| --- | --- | --- |
| **3.3.1** | Intermittent audio-engine errors during shutdown | [v1.1.0-rc.1](https://github.com/Sakarytso/ngenuity-audio-shutdown-fix/releases/tag/v1.1.0-rc.1) · [Pre-release ZIP](https://github.com/Sakarytso/ngenuity-audio-shutdown-fix/releases/download/v1.1.0-rc.1/NGENUITY-Quick-Install-v1.1.0-rc.1.zip) |
| **3.2.0** | 8-channel silence on the Cloud III Wireless and shutdown errors | [v1.0.0](https://github.com/Sakarytso/ngenuity-audio-shutdown-fix/releases/tag/v1.0.0) · [Stable ZIP](https://github.com/Sakarytso/ngenuity-audio-shutdown-fix/releases/download/v1.0.0/NGENUITY-3.2.0-Quick-Install.zip) |

## What happens during shutdown

On the affected Windows 11 PC, NGENUITY 3.3.1 tried to restart `hxn-srv-audio-engine.exe` after shutdown began in all seven logged exits. Windows recorded `0xc0000142` popups during four of them. The code means a DLL failed to initialize. [Microsoft NTSTATUS reference](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-erref/596a1078-e883-4972-9bbc-49e60bebca55)

The patch runs cleanup once on confirmed exit and blocks helper restarts, including queued callbacks. Closing the window normally still minimizes it to the tray. An active firmware update can still block exit.

**On 3.2.0**, the 8-channel output could go silent while direct headset playback still worked. The patch retries main or chat output binding when the audio engine reports `-8` for the Cloud III Wireless. It waits **0.3, 1, then 2 seconds** after successive failures and stops retrying on success. The 3.3.1 patch keeps HP’s audio routing. [Original troubleshooting video](https://www.bilibili.com/video/BV1NzK56vERo/)

## Validation and limits

- **3.3.1 · A full Windows shutdown with the patch is pending.** On a test copy, only one of 48 concurrent requests could start cleanup. Three launchers drained 40 queued notifications each without restarting. The installer passed repeat installation, restore, and rollback after a simulated startup failure. The patched methods passed IL verification. A full scan produced the same diagnostics as the original.
- **3.2.0 · Verified on the affected PC.** Windows shut down without the popup, and 8-channel audio recovered automatically when the dropout recurred. A separate native-engine crash with `0xc0000374` is outside the scope of these fixes.

## Method 1 — Quick install

1. Finish any firmware update. Download the ZIP for your version from the table above and choose **Extract All**.
2. Open the extracted folder, double-click **`Install-Patch.cmd`**, and wait for **Patch installed**.

The installer downloads and checks Mono.Cecil. It also downloads portable PowerShell 7.6.9 (about 110 MB) if it cannot reuse a matching installation. It verifies your build and generates an unsigned `NGENUITY.dll` locally. It backs up the HP-signed original before replacing it. Restarting NGENUITY can briefly interrupt playback. If 3.3.1 was closed, the patch takes effect at the next launch.

**To restore the HP original**, double-click **`Restore-HP-original.cmd`** in the extracted folder. The backup is stored one level above `current`, with the NGENUITY version in its filename. An NGENUITY update may replace the patch.

If Windows blocks the scripts, review the download first. If you trust it and the ZIP’s **Properties** show **Unblock**, select it and extract the ZIP again. [Microsoft download guidance](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.utility/unblock-file)

## Method 2 — Build from source

Use PowerShell 7.6.9 and an original installation matching the [builder](BuildPatch.cs) and [installer](Switch-Version.ps1) hashes. From the repository root, run the following commands to verify [Mono.Cecil 0.11.6](https://www.nuget.org/packages/Mono.Cecil/0.11.6), build the patch, run the [3.3.1 shutdown tests](tests/VerifyShutdown.cs) when applicable, and install it.

```powershell
$ErrorActionPreference = 'Stop'
$install = Join-Path $env:LOCALAPPDATA 'NGENUITY\current'
$work = Join-Path $PWD '.build'
New-Item -ItemType Directory -Path $work -Force | Out-Null
$package = Join-Path $work 'Mono.Cecil.0.11.6.zip'
Invoke-WebRequest -Uri 'https://api.nuget.org/v3-flatcontainer/mono.cecil/0.11.6/mono.cecil.0.11.6.nupkg' -OutFile $package
if ((Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash -ne 'D2A23832AAA948BA9A01ACC42B5726E34C5F995958F1B30D45C0E7C70B3A72D5') {
    throw 'Unexpected Mono.Cecil package hash.'
}
$cecil = Join-Path $work 'cecil'
Expand-Archive -LiteralPath $package -DestinationPath $cecil -Force
$candidate = Join-Path $work ('NGENUITY.' + [guid]::NewGuid().ToString('N') + '.dll')
.\Build.ps1 -OriginalDirectory $install -CecilDirectory (Join-Path $cecil 'lib\netstandard2.0') -Destination $candidate
$status = .\Switch-Version.ps1 -Mode Status -InstallDirectory $install
if ((Get-FileHash -LiteralPath $candidate).Hash -ne $status.PatchHash) {
    throw 'Unexpected patch hash.'
}
if ($status.Version -eq '3.3.1') {
    Add-Type -Path .\tests\VerifyShutdown.cs
    [VerifyShutdown331]::Run($candidate, $install)
}
.\Switch-Version.ps1 -Mode Apply -InstallDirectory $install -CandidatePath $candidate
.\Switch-Version.ps1 -Mode Status -InstallDirectory $install
```

Check that `Patched` and `BackupValid` are both `True`. For a custom installation, set `$install` to your `current` directory and use `.\Switch-Version.ps1 -Mode Restore -InstallDirectory $install` to roll back.
