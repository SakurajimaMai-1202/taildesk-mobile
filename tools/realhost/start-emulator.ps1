# 在 GitHub 的 Windows 代管機器上啟動 Android 模擬器（背景執行），確認它真的活著。
# 只在 CI 的拋棄式機器上跑。
#   -Mode start    依序試幾組顯示設定，哪一組撐過 45 秒就用哪一組，寫進 emulator.pid / emulator.cfg
#   -Mode ensure   後面的步驟用：行程不在了就用「不掛在這個步驟底下」的方式重開一次
param(
    [string]$Mode = 'start',
    [string]$Avd = 'ci'
)

$ErrorActionPreference = 'Continue'
$tmp = $env:RUNNER_TEMP
$emu = Join-Path $env:ANDROID_HOME 'emulator\emulator.exe'
$pidFile = Join-Path $tmp 'emulator.pid'
$cfgFile = Join-Path $tmp 'emulator.cfg'
$log = Join-Path $tmp 'emulator.log'

$common = @('-no-window', '-no-audio', '-no-boot-anim', '-no-snapshot', '-memory', '2048', '-verbose', '-gpu', 'swiftshader_indirect')
# 前三輪：這種機器上 WHPX 建不起分割區（hr=c0350005），-cores 1 一樣，
# 這版 qemu 也不收 kernel-irqchip=off（行程還會掛著不結束，上一輪被當成活著，白等了 15 分鐘）。
# 所以直接不用硬體加速：很慢，用比較輕的舊版 Android 映像。
$configs = @(
    @{ name = 'no-accel'; avd = "$Avd-tcg"; args = @('-cores', '2', '-accel', 'off') }
)
$fatal = 'failed to initialize|Invalid parameter|Possible accelerators|requires hardware acceleration|Failed to setup partition'

function Emu-Args($cfg) { return @('-avd', $cfg.avd) + $common + $cfg.args }

function Key-Lines {
    foreach ($f in @($log, "$log.err")) {
        if (Test-Path $f) {
            Select-String -Path $f -Pattern 'WHPX|whpx|ERROR|FATAL|PANIC|accel|hypervisor|Hypervisor' -ErrorAction SilentlyContinue |
                Select-Object -First 14 | ForEach-Object { $l = $_.Line; if ($l.Length -gt 260) { $l = $l.Substring(0, 260) }; Write-Host "key: $l" }
        }
    }
}

function Tail-Logs([int]$n) {
    foreach ($f in @($log, "$log.err")) {
        if (Test-Path $f) {
            Write-Host "--- $(Split-Path $f -Leaf) (last $n lines)"
            Get-Content $f -Tail $n | ForEach-Object { if ($_.Length -gt 300) { $_.Substring(0, 300) } else { $_ } }
        }
    }
}

function Crash-Events([datetime]$since) {
    try {
        Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 2; StartTime = $since } -MaxEvents 4 -ErrorAction Stop |
            ForEach-Object { Write-Host ("event: " + $_.ProviderName + ': ' + (($_.Message -split "`n" | Select-Object -First 6) -join ' | ')) }
    } catch { Write-Host 'no application error events' }
}

function Emulator-Processes {
    Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^(emulator|qemu-system)' } |
        ForEach-Object { "$($_.ProcessName)#$($_.Id)" }
}

function Start-Direct($cfg) {
    # 不讓執行器把它算成這個步驟的行程
    $env:RUNNER_TRACKING_ID = ''
    # 模擬器自己的開關：沒有硬體加速時，要明說才肯用純軟體模擬
    $env:ANDROID_I_WANT_MY_TCG = 'yes'
    Remove-Item $log, "$log.err" -ErrorAction SilentlyContinue
    $p = Start-Process -FilePath $emu -ArgumentList (Emu-Args $cfg) -RedirectStandardOutput $log -RedirectStandardError "$log.err" -PassThru -WindowStyle Hidden
    $null = $p.Handle
    return $p
}

function Start-Detached($cfg) {
    # 透過系統的行程服務開，不是這個步驟的子行程
    $cmdFile = Join-Path $tmp 'run-emulator.cmd'
    $line = '"' + $emu + '" ' + ((Emu-Args $cfg) -join ' ') + ' > "' + $log + '" 2> "' + $log + '.err"'
    Set-Content -Path $cmdFile -Encoding ascii -Value @(
        '@echo off',
        ('set "ANDROID_AVD_HOME=' + $env:ANDROID_AVD_HOME + '"'),
        ('set "ANDROID_HOME=' + $env:ANDROID_HOME + '"'),
        ('set "ANDROID_SDK_ROOT=' + $env:ANDROID_HOME + '"'),
        'set "ANDROID_I_WANT_MY_TCG=yes"',
        $line
    )
    $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = ('cmd.exe /c "' + $cmdFile + '"'); CurrentDirectory = $tmp }
    Write-Host "detached start: return $($r.ReturnValue), pid $($r.ProcessId)"
    return $r.ProcessId
}

function Config-ByName([string]$name) {
    $c = $configs | Where-Object { $_.name -eq $name } | Select-Object -First 1
    if (-not $c) { $c = $configs[0] }
    return $c
}

if ($Mode -eq 'start') {
    foreach ($cfg in $configs) {
        $since = Get-Date
        $p = Start-Direct $cfg
        Write-Host "attempt '$($cfg.name)': pid $($p.Id)"
        $alive = $true
        for ($i = 0; $i -lt 9; $i++) {
            Start-Sleep -Seconds 5
            if ($p.HasExited) { $alive = $false; break }
        }
        if ($alive) {
            $bad = $null
            foreach ($f in @($log, "$log.err")) {
                if (-not $bad -and (Test-Path $f)) { $bad = Select-String -Path $f -Pattern $fatal -ErrorAction SilentlyContinue | Select-Object -First 1 }
            }
            if ($bad) {
                # 行程還在，但 qemu 已經放棄了：不算活著，把這次開的行程收掉
                Write-Host "attempt '$($cfg.name)' is still running but qemu gave up: $($bad.Line)"
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^qemu-system' } | Stop-Process -Force -ErrorAction SilentlyContinue
                $alive = $false
            }
        }
        if ($alive) {
            Set-Content -Path $pidFile -Value $p.Id
            Set-Content -Path $cfgFile -Value $cfg.name
            Write-Host "EMULATOR_START: alive after 45 s with '$($cfg.name)' (avd $($cfg.avd)); processes: $((Emulator-Processes) -join ' ')"
            exit 0
        }
        Write-Host "attempt '$($cfg.name)' exited after about $([int]((Get-Date) - $since).TotalSeconds) s, exit code $($p.ExitCode)"
        Key-Lines
        Tail-Logs 8
        Crash-Events $since
    }
    Write-Host '::error::模擬器每一組設定都起不來'
    Write-Host 'EMULATOR_START: every configuration exited'
    exit 1
}

if ($Mode -eq 'ensure') {
    $running = Emulator-Processes
    if ($running) { Write-Host "EMULATOR_ENSURE: still running ($($running -join ' '))"; exit 0 }
    Write-Host 'EMULATOR_ENSURE: the emulator from the previous step is gone, starting it detached'
    Tail-Logs 15
    $name = if (Test-Path $cfgFile) { (Get-Content $cfgFile -Raw).Trim() } else { '' }
    $null = Start-Detached (Config-ByName $name)
    Start-Sleep -Seconds 30
    $running = Emulator-Processes
    if ($running) { Write-Host "EMULATOR_ENSURE: detached emulator is running ($($running -join ' '))"; exit 0 }
    Tail-Logs 25
    Write-Host '::error::模擬器用分離的方式也開不起來'
    exit 1
}

Write-Host "unknown mode: $Mode"
exit 2
