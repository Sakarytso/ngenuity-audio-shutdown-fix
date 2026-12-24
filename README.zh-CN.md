# HyperX NGENUITY 音频与关机报错修复

[English](README.md)

这是适用于 Windows x64 版 HyperX NGENUITY 特定构建的非官方补丁。请先确认软件版本，再选择对应的安装包。

| NGENUITY 版本 | 适用问题 | 下载 |
| --- | --- | --- |
| **3.3.1** | 关机时偶尔弹出音频引擎错误 | [v1.1.0-rc.1](https://github.com/Sakarytso/ngenuity-audio-shutdown-fix/releases/tag/v1.1.0-rc.1) · [预发布版 ZIP](https://github.com/Sakarytso/ngenuity-audio-shutdown-fix/releases/download/v1.1.0-rc.1/NGENUITY-Quick-Install-v1.1.0-rc.1.zip) |
| **3.2.0** | 飓风 3 无线耳机 8 声道失声、关机报错 | [v1.0.0](https://github.com/Sakarytso/ngenuity-audio-shutdown-fix/releases/tag/v1.0.0) · [稳定版 ZIP](https://github.com/Sakarytso/ngenuity-audio-shutdown-fix/releases/download/v1.0.0/NGENUITY-3.2.0-Quick-Install.zip) |

## 为什么关机时偶尔报错

在出现故障的 Windows 11 电脑上，NGENUITY 3.3.1 的 7 次退出记录中，每次都能看到退出开始后又启动了音频引擎 `hxn-srv-audio-engine.exe`。其中 4 次，Windows 记录了 `0xc0000142` 弹窗。该错误码表示 DLL 初始化失败。[微软错误码文档](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-erref/596a1078-e883-4972-9bbc-49e60bebca55)

补丁会在确认退出后执行一次清理，并阻止子进程重启，包括已经排队的重启请求。平时点击关闭按钮仍会收起到系统托盘，固件更新期间仍可阻止退出。

**3.2.0 版另含失声修复。** 飓风 3 无线（Cloud III Wireless）使用 8 声道时可能失声，切换到耳机直连仍能播放。主输出或聊天输出绑定返回 `-8` 时，补丁会在每次失败后依次等待 **0.3、1、2 秒**重试，成功即停止。3.3.1 版沿用 HP 的音频输出逻辑。[原排查视频](https://www.bilibili.com/video/BV1NzK56vERo/)

## 验证与边界

- **3.3.1 · 安装补丁后的整机关机仍待实测。** 在测试副本上，48 个并发退出请求中只有一个能启动清理，音频、灯光、通信三个服务各处理了 40 个排队通知，均未重新启动。重复安装、还原和模拟启动失败后的自动回退均通过测试。改动涉及的方法通过了 IL 校验，完整扫描的诊断结果与原版一致。
- **3.2.0 · 已在故障电脑上实测。** 实际关机时未再出现弹窗，正常使用中 8 声道再次失声时能自动恢复。另一次音频引擎崩溃（`0xc0000374`）超出补丁的修复范围。

## 方法 1｜双击安装

1. 请先完成固件更新。从上表下载与软件版本对应的 ZIP，右键选择 **全部解压缩**。
2. 打开解压后的文件夹，双击 **`Install-Patch.cmd`**，等窗口显示 **安装完成**。

安装器会联网下载并校验 Mono.Cecil。若电脑上没有可复用的 PowerShell 7.6.9，还会下载约 110 MB 的便携版。安装器会核对版本，在本机生成未签名的 `NGENUITY.dll`，并在替换前备份带 HP 签名的原件。重启 NGENUITY 时声音会短暂停顿。如果安装时 3.3.1 已关闭，补丁会在下次启动时生效。

**恢复 HP 原版**时，双击解压目录中的 **`Restore-HP-original.cmd`**。备份位于 `current` 的上一级目录，文件名带有 NGENUITY 版本号。软件更新可能会覆盖补丁。

如果 Windows 阻止脚本运行，请先核对下载来源和文件内容。确认信任后，如 ZIP 的 **属性** 页中有 **解除锁定**，勾选并重新解压。[微软关于下载文件的说明](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.utility/unblock-file)

## 方法 2｜从源码构建

使用 PowerShell 7.6.9，确保原版安装文件符合[构建脚本](BuildPatch.cs)和[安装脚本](Switch-Version.ps1)的校验要求。在仓库根目录执行以下命令，校验 [Mono.Cecil 0.11.6](https://www.nuget.org/packages/Mono.Cecil/0.11.6)、构建并安装补丁。检测到 3.3.1 时还会运行[关机测试](tests/VerifyShutdown.cs)。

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

安装后，`Patched` 和 `BackupValid` 应均为 `True`。如使用自定义安装目录，请将 `$install` 设为对应的 `current` 文件夹，回滚时运行 `.\Switch-Version.ps1 -Mode Restore -InstallDirectory $install`。
