[CmdletBinding()]
param(
    [ValidateSet('Status', 'Apply', 'Restore')][string]$Mode = 'Status',
    [string]$CandidatePath,
    [string]$InstallDirectory = (Join-Path $env:LOCALAPPDATA 'NGENUITY\current')
)

# Match the active binary to a release before choosing a replacement or a backup.
$ErrorActionPreference = 'Stop'
$directory = (Resolve-Path -LiteralPath $InstallDirectory).Path
$root = Split-Path -Parent $directory
$dll = Join-Path $directory 'NGENUITY.dll'
$exe = Join-Path $directory 'NGENUITY.exe'
$engine = Join-Path $directory 'Assets\Services\AudioEngineService\hxn-srv-audio-engine.exe'
$activeHash = (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash
$previousPatchHashes = @(
    '088C8489296053C271B6C717B5FCB39271D62A12CE0DC270361EC5875CF545DD',
    '72DAB32FD4F06D0019C9DD6A10F36225A2144427402820D97CB24B9FB23BC7D2'
)
$original331 = '1D442E93DA2D696C17793F501EE0AC6554DE7B6AF238782BE039603E767F3FD3'
$patch331 = '663AD63C6AB1D1A1C75A4EB9A2F0D8C2106E7C67FD6BBD9492355AFDC844A006'
$original320 = '78048CDFBF5F5A4321425A047F47C267883FCEBC4ADEF791A941E3292FE1F334'
$patch320 = '62987D4345083218F93236143BE5618C81271D54440E5A0CF2E98BAC8F405B9B'
if ($activeHash -in @($original331, $patch331)) {
    $version = '3.3.1'
    $originalHash = $original331
    $patchHash = $patch331
    $marker = '[LocalShutdownFix] NGENUITY 3.3.1 shutdown guard loaded.'
    $requiredFiles = @{
        'NGENUITY.exe'          = '6C16E01C09F8C0FAF7B94CB17B3424D3DC2B49291C3310D57A2D9422E7D69658'
        'NGENUITY.Common.dll'   = 'A7397A7D0AFCA83CEAC42449298CB41D05CE5B14EE7C8C3D751B06C3AAFE97A3'
        'Avalonia.Controls.dll' = '4D86ABE76F58B973E1E245F2B39F26D7CA1F1C35CA4F8F39D5211FA13F77BBFB'
        'NetMQ.dll'             = '5F2AD03A7147DB8D45BD918C136B6C6CCE5985EAE0574F6CD9C33B30D29585E9'
    }
} elseif ($activeHash -in @($original320, $patch320) -or $activeHash -in $previousPatchHashes) {
    $version = '3.2.0'
    $originalHash = $original320
    $patchHash = $patch320
    $marker = '[LocalAudioPatch] NGENUITY 3.2.0 local repair loaded.'
    $requiredFiles = @{
        'NGENUITY.exe'        = '1C0012C0658E0AD81346BFF2EF24C65B93F3C78D433520DC742201F957BF58A8'
        'NGENUITY.Common.dll' = 'D4EAE861D1D1F2596CD9B1C41401BE653F60B72094284AA9E724D8E75708C453'
    }
} else {
    if ($Mode -ne 'Status') { throw '不支持此版本 / Unsupported NGENUITY build.' }
    [pscustomobject]@{
        Version = $null
        ActiveHash = $activeHash
        Original = $false
        Patched = $false
        PreviousPatch = $false
        BackupValid = $false
    }
    return
}
$backup = Join-Path $root "NGENUITY.$version.HP-original.dll"
$session = [Diagnostics.Process]::GetCurrentProcess().SessionId

function Get-NgHash([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Test-NgOriginal([string]$Path) {
    if (!(Test-Path -LiteralPath $Path -PathType Leaf) -or (Get-NgHash $Path) -ne $originalHash) { return $false }
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    return $signature.Status -eq 'Valid' -and $signature.SignerCertificate.Subject -match '^CN=HP Inc\.,'
}

function Get-NgProcess([string]$Path) {
    $name = [IO.Path]::GetFileNameWithoutExtension($Path)
    Get-Process -Name $name -ErrorAction SilentlyContinue | Where-Object {
        $_.SessionId -eq $session -and $_.Path -eq $Path
    }
}

function Get-NgRecentLog {
    $log = Join-Path $root ('Logs\NGENUITY-log-' + (Get-Date -Format yyyyMMdd) + '.txt')
    if (Test-Path -LiteralPath $log -PathType Leaf) {
        Get-Content -LiteralPath $log -Tail 500 -Encoding UTF8
    }
}

function Confirm-NgReady {
    foreach ($item in $requiredFiles.GetEnumerator()) {
        if ((Get-NgHash (Join-Path $directory $item.Key)) -ne $item.Value) {
            throw "文件版本不符 / Unexpected NGENUITY $version file - $($item.Key)"
        }
    }
    if (@(Get-NgProcess (Join-Path $root 'Update.exe')).Count -gt 0) {
        throw 'NGENUITY 正在更新，请稍后重试 / NGENUITY is updating. Retry after it finishes.'
    }
    foreach ($line in (Get-NgRecentLog)) {
        if ($line -match '^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}) .*(firmware.*(updat|flash)|(updat|flash).*firmware)') {
            $time = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss.fff', [cultureinfo]::InvariantCulture)
            if ($time -gt (Get-Date).AddMinutes(-20)) { throw '近期有固件更新活动 / Recent firmware update detected. Retry after the update.' }
        }
    }
}

function Stop-NgInstance {
    $targets = @(Get-NgProcess $exe)
    if ($targets.Count -gt 1) { throw '检测到多个实例，请先退出 / Multiple instances found. Quit NGENUITY first.' }
    if (!$targets.Count) { return }
    $target = $targets[0]
    # Stop the supervising process first, then only its own known helpers.
    $services = @(
        $engine
        (Join-Path $directory 'Assets\Services\hxn-srv-light-engine.exe')
        (Join-Path $directory 'Assets\Services\hxn-srv-communication-hub.exe')
    )
    $children = @(Get-CimInstance -ClassName Win32_Process -Filter ("ParentProcessId = " + $target.Id) |
        Where-Object { $_.ExecutablePath -in $services -and $_.SessionId -eq $session })
    if (!$target.HasExited) {
        $target.Kill()
        if (!$target.WaitForExit(5000)) { throw '退出 NGENUITY 超时 / NGENUITY did not stop in time.' }
    }
    foreach ($child in $children) {
        $helper = Get-Process -Id $child.ProcessId -ErrorAction SilentlyContinue
        if ($helper -and $helper.Path -eq $child.ExecutablePath -and $helper.SessionId -eq $session -and !$helper.WaitForExit(350)) {
            $helper.Kill()
            if (!$helper.WaitForExit(4000)) { throw '退出子进程超时 / A helper did not stop in time.' }
        }
    }
    if (@(Get-NgProcess $exe).Count) { throw 'NGENUITY 已重新启动 / NGENUITY restarted. Please retry.' }
}

function Set-NgAssembly([string]$Source, [string]$ExpectedActive, [string]$ExpectedSource) {
    $staged = Join-Path $directory ('NGENUITY.dll.swap-' + [guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::Copy($Source, $staged, $false)
        if ((Get-NgHash $staged) -ne $ExpectedSource -or (Get-NgHash $dll) -ne $ExpectedActive) {
            throw '文件校验失败 / The file hashes do not match.'
        }
        if (@(Get-NgProcess $exe).Count -or @(Get-NgProcess (Join-Path $root 'Update.exe')).Count) {
            throw 'NGENUITY 或更新程序正在运行 / NGENUITY or its updater is running.'
        }
        [IO.File]::Replace($staged, $dll, [Management.Automation.Language.NullString]::Value)
        if ((Get-NgHash $dll) -ne $ExpectedSource) { throw '替换后文件校验失败 / Replacement verification failed.' }
    } finally {
        if (Test-Path -LiteralPath $staged) { Remove-Item -LiteralPath $staged }
    }
}

function Start-NgInstance([bool]$Patched) {
    $startedAfter = [datetime]::Now.AddMilliseconds(-30)
    $target = Start-Process -FilePath $exe -WorkingDirectory $directory -WindowStyle Hidden -PassThru
    $deadline = $startedAfter.AddSeconds(35)
    $loaded = !$Patched
    $engineStarted = $false
    while ([datetime]::Now -lt $deadline) {
        if ($target.HasExited) { throw 'NGENUITY 启动时意外退出 / NGENUITY exited during startup.' }
        foreach ($line in (Get-NgRecentLog)) {
            if ($line -notmatch '^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}) ') { continue }
            $when = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss.fff', [cultureinfo]::InvariantCulture)
            if ($when -lt $startedAfter) { continue }
            if ($line.Contains($marker)) { $loaded = $true }
            if ($line.Contains('hxn-srv-audio-engine started successfully.')) { $engineStarted = $true }
        }
        if ($loaded -and $engineStarted -and @(Get-NgProcess $engine).Count -eq 1) {
            Start-Sleep -Milliseconds 1200
            if (!$target.HasExited -and @(Get-NgProcess $engine).Count -eq 1) { return }
        }
        Start-Sleep -Milliseconds 600
    }
    throw '启动验证超时 / Could not verify NGENUITY and audio engine startup.'
}

function Invoke-NgSwitch {
    $active = Get-NgHash $dll
    if ($active -ne $activeHash) { throw '文件已变更，请重试 / Installation changed. Retry.' }
    if ($Mode -eq 'Status') {
        [pscustomobject]@{
            Version = $version
            ActiveHash = $active
            PatchHash = $patchHash
            BackupPath = $backup
            PreviousPatch = $active -in $previousPatchHashes
            Original = $active -eq $originalHash
            Patched = $active -eq $patchHash
            BackupValid = Test-NgOriginal $backup
            Running = @(Get-NgProcess $exe).Count -gt 0
        }
        return
    }

    Confirm-NgReady
    $install = $Mode -eq 'Apply'
    if ($install) {
        if ($active -eq $patchHash) {
            if (!(Test-NgOriginal $backup)) { throw '补丁已安装，HP 备份校验失败 / Patch installed, but the HP backup is invalid.' }
            Write-Host '补丁已安装 / Patch already installed.'
            return
        }
        if ($active -eq $originalHash -and !(Test-NgOriginal $dll)) {
            throw '原版签名无效 / The HP signature on the original DLL is invalid.'
        }
        if (!$CandidatePath) { throw '请指定候选文件 / Specify -CandidatePath.' }
        $candidate = (Resolve-Path -LiteralPath $CandidatePath).Path
        if ((Get-NgHash $candidate) -ne $patchHash) { throw '补丁文件校验失败 / Wrong patch for this build.' }
        if (!(Test-Path -LiteralPath $backup)) {
            if ($active -ne $originalHash) { throw '缺少 HP 备份 / The original HP backup is missing.' }
            $temporary = $backup + '.' + [guid]::NewGuid().ToString('N') + '.dll'
            try {
                [IO.File]::Copy($dll, $temporary, $false)
                if (!(Test-NgOriginal $temporary)) { throw '备份签名验证失败 / Backup signature check failed.' }
                [IO.File]::Move($temporary, $backup)
            } finally {
                if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary }
            }
        }
        $source = $candidate
        $replacement = $patchHash
    } else {
        if ($active -eq $originalHash) { Write-Host '当前已是 HP 原版 / The HP original is already installed.'; return }
        if ($active -ne $patchHash -and $active -notin $previousPatchHashes) {
            throw '备份版本不匹配 / The backup does not match this installation.'
        }
        $source = $backup
        $replacement = $originalHash
    }
    if (!(Test-NgOriginal $backup)) { throw 'HP 原版备份校验失败 / Could not verify the original HP backup.' }
    $running = @(Get-NgProcess $exe).Count -gt 0
    $startAfterSwitch = $running -or $version -eq '3.2.0'
    try {
        if ($running) {
            Write-Host '正在重启 NGENUITY，播放会短暂中断 / Restarting NGENUITY. Playback may pause briefly.'
            Stop-NgInstance
        }
        Set-NgAssembly $source $active $replacement
        if ($startAfterSwitch) { Start-NgInstance $install }
    } catch {
        $detail = $_.Exception.Message
        if ($install -and (Get-NgHash $dll) -eq $patchHash) {
            Stop-NgInstance
            Set-NgAssembly $backup $patchHash $originalHash
            Write-Host '已回退到 HP 原版 / Reverted to the original HP DLL.'
        }
        if ($running -and (Get-NgHash $dll) -eq $originalHash -and @(Get-NgProcess $exe).Count -eq 0) {
            Start-NgInstance $false
        }
        throw $detail
    }
    if ($install) { Write-Host '安装完成，已备份 HP 原件 / Patch installed. HP original backed up.' -ForegroundColor Green }
    else { Write-Host '还原完成 / Original HP DLL restored.' -ForegroundColor Green }
    if (!$startAfterSwitch) { Write-Host '下次启动时生效 / Takes effect the next time you start NGENUITY.' }
}

$mutex = [Threading.Mutex]::new($false, 'Local\NGENUITY-LocalPatch-Switch')
$locked = $false
try {
    try { $locked = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $locked = $true }
    if (!$locked) { throw '另一项操作正在进行 / Another installation or restore is in progress.' }
    Invoke-NgSwitch
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
