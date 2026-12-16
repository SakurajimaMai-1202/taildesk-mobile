# Windows 代管機器這一頭的通道：裝 WireGuard、先佔住 UDP 埠等對方、把通道開起來、放行防火牆、印診斷。
# 只在 CI 的拋棄式機器上跑。私鑰和設定檔留在 RUNNER_TEMP\realhost\tunnel，不放進會上傳的資料夾，也不印出來。
param(
    [string]$Action = 'diag',     # install | hold | wait-peer | up | diag | down
    [int]$Port = 51820,
    [int]$WaitSeconds = 480
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$work = Join-Path $env:RUNNER_TEMP 'realhost'
$out = Join-Path $work 'out'
$dir = Join-Path $work 'tunnel'
New-Item -ItemType Directory -Force $work, $out, $dir | Out-Null

$name = 'rh-host'                                   # 設定檔的檔名就是通道和網路卡的名字
$service = 'WireGuardTunnel$' + $name
$tool = Join-Path $PSScriptRoot 'tunnel.py'
$mine = Join-Path $dir 'tunnel-host.json'           # 這個檔案會當成 artifact 交給另一台
$peer = Join-Path $dir 'tunnel-client.json'
$dl = Join-Path $dir 'dl'
$ghErr = Join-Path $dir 'gh.err'
$key = Join-Path $dir 'host.key'
$conf = Join-Path $dir ($name + '.conf')
$pidFile = Join-Path $dir 'hold.pid'
$holdLog = Join-Path $out 'tunnel-hold.log'
$holdErr = Join-Path $out 'tunnel-hold.err.log'
$wgDir = Join-Path $env:ProgramFiles 'WireGuard'
$wgExe = Join-Path $wgDir 'wireguard.exe'
$wg = Join-Path $wgDir 'wg.exe'
$clientIp = '10.9.0.2'

function Section([string]$t) { Write-Host ""; Write-Host "===== $t =====" }
function Say([string]$s) { Write-Host $s }
function Show($table) { $table | Out-String -Width 200 | Write-Host }

function Show-WgLog([int]$Last = 25) {
    # WireGuard 自己的紀錄。裡面會有對方的對外位址，印之前每個 IPv4 都只留前兩段；紀錄裡沒有私鑰。
    if (-not (Test-Path $wgExe)) { return }
    $f = Join-Path $dir 'wireguard-dump.log'
    Start-Process -FilePath $wgExe -ArgumentList '/dumplog' -RedirectStandardOutput $f -Wait -WindowStyle Hidden -ErrorAction SilentlyContinue
    if (Test-Path $f) {
        Get-Content $f | Select-Object -Last $Last | ForEach-Object { Say ('wireguard log: ' + ($_ -replace '(\d{1,3}\.\d{1,3})\.\d{1,3}\.\d{1,3}', '$1.x.x')) }
        Remove-Item -Force $f -ErrorAction SilentlyContinue
    }
}

function Install-FromMsi() {
    # 官方下載頁列出目前的 MSI；挑版本最高的 amd64，驗過簽章才裝
    $base = 'https://download.wireguard.com/windows-client/'
    $page = (Invoke-WebRequest -Uri $base -UseBasicParsing -TimeoutSec 60).Content
    $names = [regex]::Matches($page, 'wireguard-amd64-\d+\.\d+\.\d+\.msi') | ForEach-Object { $_.Value } | Sort-Object -Unique
    if (-not $names) { throw 'no amd64 MSI is listed on the download page' }
    $pick = $names | Sort-Object { [version](($_ -replace '^wireguard-amd64-', '') -replace '\.msi$', '') } -Descending | Select-Object -First 1
    $msi = Join-Path $dir $pick
    Invoke-WebRequest -Uri ($base + $pick) -OutFile $msi -UseBasicParsing -TimeoutSec 180
    $sig = Get-AuthenticodeSignature -FilePath $msi
    $signer = ''
    if ($sig.SignerCertificate) { $signer = $sig.SignerCertificate.Subject }
    Say "downloaded $pick ($((Get-Item $msi).Length) bytes), signature status: $($sig.Status), signer: $signer"
    if ($sig.Status -ne 'Valid' -or $signer -notmatch 'WireGuard LLC') { throw 'the MSI signature is not a valid WireGuard LLC signature' }
    # DO_NOT_LAUNCH=1：裝完不要開圖形介面
    $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart', 'DO_NOT_LAUNCH=1') -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw "msiexec exit code $($p.ExitCode)" }
}

function Do-Install() {
    Section 'WireGuard for Windows'
    if (Test-Path $wgExe) {
        Say 'WIREGUARD_INSTALL: already present'
    } else {
        try {
            Install-FromMsi
        } catch {
            Say "official MSI route failed: $($_.Exception.Message)"
        }
        if (-not (Test-Path $wgExe)) {
            Say 'trying the Chocolatey package instead'
            & choco install wireguard -y --no-progress 2>&1 | Select-Object -Last 15 | ForEach-Object { Say "choco: $_" }
        }
    }
    if ((Test-Path $wgExe) -and (Test-Path $wg)) {
        $v = (& $wg --version 2>&1 | Select-Object -First 1)
        Say "WIREGUARD_INSTALL: ok ($v)"
        exit 0
    }
    Say 'WIREGUARD_INSTALL: failed, wireguard.exe or wg.exe is not under Program Files\WireGuard'
    exit 1
}

function Do-Hold() {
    Section 'hold the UDP port and publish the outside address'
    $urlFile = Join-Path $work 'direct-url.txt'
    Remove-Item -Force $mine, $peer -ErrorAction SilentlyContinue
    $py = (Get-Command python).Source
    $argList = @("`"$tool`"", 'hold', '--role', 'host', '--port', "$Port", '--out', "`"$mine`"", '--peer-file', "`"$peer`"",
        '--wg', "`"$wg`"", '--private-key-file', "`"$key`"", '--url-file', "`"$urlFile`"", '--max-seconds', '600')
    # 分離出去跑：這一步結束以後它還要繼續佔著埠，等對方的檔案出現
    $p = Start-Process -FilePath $py -ArgumentList $argList -RedirectStandardOutput $holdLog -RedirectStandardError $holdErr -PassThru -WindowStyle Hidden
    Set-Content -Path $pidFile -Value $p.Id
    for ($i = 0; $i -lt 60; $i++) {
        if ((Test-Path $mine) -or $p.HasExited) { break }
        Start-Sleep -Seconds 1
    }
    if (Test-Path $holdLog) { Get-Content $holdLog | ForEach-Object { Say "hold: $_" } }
    if (Test-Path $holdErr) { Get-Content $holdErr | Select-Object -Last 10 | ForEach-Object { Say "hold stderr: $_" } }
    if (-not (Test-Path $mine)) {
        Say 'TUNNEL_PUBLISH: failed, no endpoint file was written'
        exit 1
    }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    "RH_PUBLISHED=$now" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
    Say 'TUNNEL_PUBLISH: endpoint file ready for upload'
    exit 0
}

function Do-WaitPeer() {
    Section 'wait for the other runner'
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    $tries = 0
    while ((Get-Date) -lt $deadline) {
        $tries++
        Remove-Item -Recurse -Force $dl -ErrorAction SilentlyContinue
        & gh run download $env:GITHUB_RUN_ID -R $env:GITHUB_REPOSITORY -n tunnel-client -D $dl 2> $ghErr | Out-Null
        $got = Join-Path $dl 'tunnel-client.json'
        if (Test-Path $got) {
            # 同一個 run 重跑時上一次的檔案還在，太舊的不要
            & python $tool check-peer --file $got --role client
            if ($LASTEXITCODE -eq 0) {
                # 先下載到別的資料夾再搬過來，佔埠的程式不會讀到寫一半的檔案
                Move-Item -Force $got $peer
                break
            }
        }
        Start-Sleep -Seconds 6
    }
    if (-not (Test-Path $peer)) {
        Say "TUNNEL_PEER: the client's endpoint file did not appear within $WaitSeconds s ($tries tries)"
        if (Test-Path $ghErr) { Say "last answer from gh: $(Get-Content $ghErr | Select-Object -Last 1)" }
        exit 1
    }
    Say "TUNNEL_PEER: the client's endpoint file arrived after $tries tries"
    # 佔埠的程式看到對方的檔案就會自己結束，把埠讓給 WireGuard
    $holdPid = 0
    if (Test-Path $pidFile) { $holdPid = [int](Get-Content $pidFile | Select-Object -First 1) }
    for ($i = 0; $i -lt 30; $i++) {
        if (-not $holdPid -or -not (Get-Process -Id $holdPid -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Seconds 1
    }
    if ($holdPid -and (Get-Process -Id $holdPid -ErrorAction SilentlyContinue)) {
        Say 'the hold process is still running after 30 s; stopping it so WireGuard can bind the port'
        Stop-Process -Id $holdPid -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path $holdLog) { Get-Content $holdLog | Select-Object -Last 6 | ForEach-Object { Say "hold: $_" } }
    exit 0
}

function Open-Firewall() {
    Section 'firewall'
    Get-NetFirewallRule -DisplayName 'rh tunnel*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    # 通道另一頭（只有 10.9.0.2）可以連進來；WireGuard 自己的 UDP 埠另外開，沒通過金鑰驗證的封包它本來就不理
    New-NetFirewallRule -DisplayName 'rh tunnel peer' -Direction Inbound -Action Allow -RemoteAddress $clientIp -Profile Any | Out-Null
    New-NetFirewallRule -DisplayName 'rh tunnel udp' -Direction Inbound -Action Allow -Protocol UDP -LocalPort $Port -Profile Any | Out-Null
    # 主機程式第一次開始聽的時候，Windows 可能自己替它建了「封鎖」規則（沒有人去按那個詢問視窗）。
    # 封鎖規則比允許規則優先，所以把針對那支程式的封鎖規則停用。
    $disabled = 0
    $listen = Get-NetTCPConnection -LocalPort 7444 -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($listen) {
        $path = (Get-Process -Id $listen.OwningProcess -ErrorAction SilentlyContinue).Path
        Say "the host program listening on 7444: pid $($listen.OwningProcess), bound to $($listen.LocalAddress)"
        if ($path) {
            $blocks = @(Get-NetFirewallRule -Direction Inbound -Action Block -Enabled True -ErrorAction SilentlyContinue)
            Say "enabled inbound block rules on this machine: $($blocks.Count)"
            foreach ($r in $blocks) {
                $app = ($r | Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue).Program
                if ($app -and ($app -ieq $path)) {
                    Disable-NetFirewallRule -Name $r.Name -ErrorAction SilentlyContinue
                    $disabled++
                }
            }
        }
    } else {
        Say 'nothing is listening on TCP 7444 on this machine'
    }
    Say "FIREWALL_RESULT: allow rules added for $clientIp and UDP $Port; block rules for the host program disabled: $disabled"
}

function Enable-WeakHost() {
    Section 'weak host model'
    # 手機那頭會照網址連這台機器的區網位址，封包卻是從通道的網路卡進來、回應也要從通道出去。
    # Windows 預設不收也不送這種封包，所以每張 IPv4 網路卡都開 weak host。
    foreach ($i in Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue) {
        & netsh interface ipv4 set interface "$($i.ifIndex)" weakhostsend=enabled weakhostreceive=enabled | Out-Null
    }
    Show (Get-NetIPInterface -AddressFamily IPv4 | Sort-Object ifIndex | Format-Table ifIndex, InterfaceAlias, WeakHostSend, WeakHostReceive, NlMtu, ConnectionState)
    $t = Get-NetIPInterface -AddressFamily IPv4 -InterfaceAlias $name -ErrorAction SilentlyContinue
    if ($t) { Say "WEAK_HOST_RESULT: $name send=$($t.WeakHostSend) receive=$($t.WeakHostReceive)" } else { Say "WEAK_HOST_RESULT: no interface named $name" }
}

function Do-Up() {
    Section 'bring the tunnel up'
    & python $tool conf --role host --mine $mine --peer $peer --private-key-file $key --out $conf
    if ($LASTEXITCODE -ne 0) { Say 'TUNNEL_UP: failed, the config could not be written'; exit 1 }
    # wireguard.exe 是視窗程式，要用 Start-Process -Wait 才等得到結束碼
    $p = Start-Process -FilePath $wgExe -ArgumentList @('/installtunnelservice', "`"$conf`"") -Wait -PassThru
    Say "wireguard.exe /installtunnelservice exit code $($p.ExitCode)"
    $ok = $false
    for ($i = 0; $i -lt 30; $i++) {
        $s = Get-Service -Name $service -ErrorAction SilentlyContinue
        $a = Get-NetAdapter -Name $name -ErrorAction SilentlyContinue
        if ($s -and $s.Status -eq 'Running' -and $a) { $ok = $true; break }
        Start-Sleep -Seconds 1
    }
    $s = Get-Service -Name $service -ErrorAction SilentlyContinue
    Say "tunnel service: $(if ($s) { $s.Status } else { 'not installed' }); adapter present: $([bool](Get-NetAdapter -Name $name -ErrorAction SilentlyContinue))"
    if (-not $ok) {
        Show-WgLog 30
        Say 'TUNNEL_UP: failed, the tunnel service or its adapter did not come up'
        exit 1
    }
    Enable-WeakHost
    Open-Firewall
    Section 'handshake'
    $left = 120
    if ($env:RH_PUBLISHED) {
        $left = [int]$env:RH_PUBLISHED + 480 - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        if ($left -lt 30) { $left = 30 }
    }
    & python $tool wait-handshake --wg $wg --iface $name --timeout $left
    if ($LASTEXITCODE -ne 0) {
        & python $tool status --wg $wg --iface $name
        Show-WgLog 30
        Say 'TUNNEL_UP: no handshake with the client, giving up'
        exit 1
    }
    Say 'TUNNEL_UP: ok'
    exit 0
}

function Do-Diag() {
    Section 'tunnel status (no keys)'
    if (Test-Path $wg) { & python $tool status --wg $wg --iface $name } else { Say 'wg.exe is not installed' }
    $s = Get-Service -Name $service -ErrorAction SilentlyContinue
    Say "tunnel service: $(if ($s) { $s.Status } else { 'not installed' })"
    Show-WgLog 15
    Section 'ping through the tunnel'
    $replies = @(& ping.exe -n 3 -w 2000 $clientIp | Select-String 'TTL=').Count
    Say "PING_CHECK: $clientIp answered $replies of 3"
    Section 'addresses'
    Show (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Sort-Object ifIndex | Format-Table ifIndex, InterfaceAlias, IPAddress, PrefixLength)
    Show (Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue | Sort-Object ifIndex | Format-Table ifIndex, InterfaceAlias, WeakHostSend, WeakHostReceive, NlMtu, ConnectionState)
    Section 'firewall'
    Show (Get-NetFirewallProfile -ErrorAction SilentlyContinue | Format-Table Name, Enabled, DefaultInboundAction, DefaultOutboundAction)
    Show (Get-NetConnectionProfile -ErrorAction SilentlyContinue | Format-Table InterfaceAlias, NetworkCategory, IPv4Connectivity)
    Show (Get-NetFirewallRule -DisplayName 'rh tunnel*' -ErrorAction SilentlyContinue | Format-Table DisplayName, Enabled, Direction, Action, Profile)
    Section 'listeners'
    Show (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -in 7444, 7460 } | Format-Table LocalAddress, LocalPort, OwningProcess)
    exit 0
}

function Do-Down() {
    Section 'take the tunnel down'
    if (Test-Path $pidFile) {
        $holdPid = [int](Get-Content $pidFile | Select-Object -First 1)
        if ($holdPid -and (Get-Process -Id $holdPid -ErrorAction SilentlyContinue)) { Stop-Process -Id $holdPid -Force -ErrorAction SilentlyContinue }
    }
    if ((Test-Path $wgExe) -and (Get-Service -Name $service -ErrorAction SilentlyContinue)) {
        $p = Start-Process -FilePath $wgExe -ArgumentList @('/uninstalltunnelservice', $name) -Wait -PassThru
        Say "wireguard.exe /uninstalltunnelservice exit code $($p.ExitCode)"
    }
    Get-NetFirewallRule -DisplayName 'rh tunnel*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    Remove-Item -Force $key, $conf -ErrorAction SilentlyContinue
    Say 'TUNNEL_DOWN: done'
    exit 0
}

switch ($Action) {
    'install' { Do-Install }
    'hold' { Do-Hold }
    'wait-peer' { Do-WaitPeer }
    'up' { Do-Up }
    'diag' { Do-Diag }
    'down' { Do-Down }
    default { Say "unknown action: $Action"; exit 2 }
}
