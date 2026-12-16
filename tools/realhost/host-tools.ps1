# Windows 代管機器上給 android_drive.py 和工作流程用的小工具：整理桌面、截主機畫面、讀游標位置、讀記事本內容。
# 只在 CI 的拋棄式機器上跑。
param(
    [string]$Action = 'desktop',   # desktop | shot | cursor | probe | cursor-selftest | emit | notepad-text | activate | status | foreground | unfocus
    [string]$Path = ''
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$work = Join-Path $env:RUNNER_TEMP 'realhost'
$out = Join-Path $work 'out'
$pidFile = Join-Path $work 'notepad.pid'
New-Item -ItemType Directory -Force $work, $out | Out-Null

Add-Type -AssemblyName System.Windows.Forms, System.Drawing

Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

public static class RhNative {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
    public struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion;
        public short dmDriverVersion;
        public short dmSize;
        public short dmDriverExtra;
        public int dmFields;
        public int dmPositionX;
        public int dmPositionY;
        public int dmDisplayOrientation;
        public int dmDisplayFixedOutput;
        public short dmColor;
        public short dmDuplex;
        public short dmYResolution;
        public short dmTTOption;
        public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel;
        public int dmPelsWidth;
        public int dmPelsHeight;
        public int dmDisplayFlags;
        public int dmDisplayFrequency;
        public int dmICMMethod;
        public int dmICMIntent;
        public int dmMediaType;
        public int dmDitherType;
        public int dmReserved1;
        public int dmReserved2;
        public int dmPanningWidth;
        public int dmPanningHeight;
    }

    [DllImport("user32.dll", CharSet = CharSet.Ansi)]
    public static extern bool EnumDisplaySettings(string device, int mode, ref DEVMODE dm);
    [DllImport("user32.dll", CharSet = CharSet.Ansi)]
    public static extern int ChangeDisplaySettings(ref DEVMODE dm, int flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern bool SystemParametersInfo(int action, int param, string value, int winIni);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr wparam, StringBuilder lparam);
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")]
    public static extern bool MoveWindow(IntPtr hwnd, int x, int y, int w, int h, bool repaint);
    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hwnd, int cmd);
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")]
    public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)]
    public struct CURSORINFO { public int cbSize; public int flags; public IntPtr hCursor; public POINT pt; }
    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT { public uint type; public MOUSEINPUT mi; }

    [DllImport("user32.dll")]
    public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")]
    public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")]
    public static extern bool GetCursorInfo(ref CURSORINFO ci);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint count, INPUT[] inputs, int size);
    [DllImport("user32.dll")]
    public static extern int GetSystemMetrics(int index);

    // 游標位置、看不看得到（flags：0 藏著、1 顯示、2 被觸控或筆壓掉）
    public static string CursorState() {
        POINT p;
        bool ok = GetCursorPos(out p);
        CURSORINFO ci = new CURSORINFO();
        ci.cbSize = Marshal.SizeOf(typeof(CURSORINFO));
        bool ok2 = GetCursorInfo(ref ci);
        return "pos=" + p.X + "," + p.Y + " ok=" + ok + " info_flags=" + (ok2 ? ci.flags.ToString() : "unreadable")
            + " mouse_present=" + GetSystemMetrics(19) + " screen=" + GetSystemMetrics(0) + "x" + GetSystemMetrics(1);
    }

    // 用 SendInput 送一個絕對座標的滑鼠移動（0 到 65535），回傳系統收了幾個事件
    public static uint SendAbsoluteMove(int nx, int ny) {
        INPUT[] a = new INPUT[1];
        a[0].type = 0;
        a[0].mi.dx = nx;
        a[0].mi.dy = ny;
        a[0].mi.dwFlags = 0x0001 | 0x8000;
        return SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
    }

    public static int ForegroundPid() {
        IntPtr h = GetForegroundWindow();
        if (h == IntPtr.Zero) return 0;
        uint pid;
        GetWindowThreadProcessId(h, out pid);
        return (int)pid;
    }

    public static string WindowRect(IntPtr hwnd) {
        RECT r;
        if (!GetWindowRect(hwnd, out r)) return null;
        return r.Left + "," + r.Top + "," + r.Right + "," + r.Bottom;
    }

    public static DEVMODE NewMode() {
        DEVMODE dm = new DEVMODE();
        dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        return dm;
    }

    public static string EditText(IntPtr top) {
        IntPtr edit = FindWindowEx(top, IntPtr.Zero, "Edit", null);
        if (edit == IntPtr.Zero) edit = FindWindowEx(top, IntPtr.Zero, "RichEditD2DPT", null);
        if (edit == IntPtr.Zero) return null;
        int len = (int)SendMessage(edit, 0x000E, IntPtr.Zero, null);
        StringBuilder sb = new StringBuilder(len + 2);
        SendMessage(edit, 0x000D, (IntPtr)(len + 1), sb);
        return sb.ToString();
    }
}
'@

function Screenshot([string]$file) {
    try {
        $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
        $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
        $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose(); $bmp.Dispose()
        Write-Host "host screenshot: $(Split-Path $file -Leaf) $($b.Width)x$($b.Height)"
    } catch { Write-Host "host screenshot failed: $($_.Exception.Message)" }
}

function Emit-Shot([string]$file) {
    # 把圖用 base64 印進紀錄，沒有下載產物的地方也看得到
    if (-not (Test-Path $file)) { Write-Host "no file to emit: $file"; return }
    $data = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($file))
    Write-Host "-----BEGIN SHOT $(Split-Path $file -Leaf)-----"
    for ($i = 0; $i -lt $data.Length; $i += 1000) {
        Write-Host $data.Substring($i, [Math]::Min(1000, $data.Length - $i))
    }
    Write-Host '-----END SHOT-----'
}

function Notepad-Process() {
    if (-not (Test-Path $pidFile)) { return $null }
    $id = [int]((Get-Content $pidFile -Raw).Trim())
    return Get-Process -Id $id -ErrorAction SilentlyContinue
}

function Activate-Notepad() {
    $p = Notepad-Process
    if (-not $p) { Write-Host 'notepad: not running'; return }
    $ok = $false
    try {
        $sh = New-Object -ComObject WScript.Shell
        $ok = $sh.AppActivate($p.Id)
        Start-Sleep -Milliseconds 400
        if ($ok) { $sh.SendKeys('^{END}') }
    } catch { Write-Host "activate failed: $($_.Exception.Message)" }
    if (-not $ok) { [void][RhNative]::SetForegroundWindow($p.MainWindowHandle) }
    Write-Host "notepad activated: $ok"
}

switch ($Action) {
    'shot' { Screenshot $Path; break }

    'cursor' {
        $c = [System.Windows.Forms.Cursor]::Position
        Write-Host "CURSOR $($c.X),$($c.Y)"
        break
    }

    'probe' {
        # desktop-smoke 的 pointer-check 每一步之後叫這個：游標在哪、最前面的視窗是誰，順手存一張畫面
        $step = ($Path -replace '[^A-Za-z0-9_-]', '')
        $fg = [RhNative]::ForegroundPid()
        $name = ''
        if ($fg -gt 0) {
            $fp = Get-Process -Id $fg -ErrorAction SilentlyContinue
            if ($fp) { $name = $fp.ProcessName }
        }
        Write-Host "PROBE step=$step $([RhNative]::CursorState()) foreground=$name"
        if ($step) { Screenshot (Join-Path $out "pc-$step.png") }
        break
    }
    'cursor-selftest' {
        # 這台機器上「被程式移動的游標」讀不讀得到：先直接設位置，再用 SendInput 送絕對移動，各讀一次
        Write-Host "SELFTEST start $([RhNative]::CursorState())"
        $r1 = [RhNative]::SetCursorPos(200, 150)
        Start-Sleep -Milliseconds 200
        Write-Host "SELFTEST after SetCursorPos(200,150) returned=$r1 $([RhNative]::CursorState())"
        $n = [RhNative]::SendAbsoluteMove(49151, 16383)
        $err = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
        Start-Sleep -Milliseconds 200
        Write-Host "SELFTEST after SendInput absolute (0.75,0.25) accepted=$n lasterror=$err $([RhNative]::CursorState())"
        break
    }
    'emit' { Emit-Shot $Path; break }
    'notepad-text' {
        $p = Notepad-Process
        if (-not $p) { Write-Host 'NOTEPAD_TEXT_UNAVAILABLE: notepad is not running'; break }
        $t = [RhNative]::EditText($p.MainWindowHandle)
        if ($null -eq $t) { Write-Host 'NOTEPAD_TEXT_UNAVAILABLE: no edit control found'; break }
        Write-Host '-----BEGIN NOTEPAD TEXT-----'
        Write-Host $t
        Write-Host '-----END NOTEPAD TEXT-----'
        break
    }

    'activate' { Activate-Notepad; break }

    'foreground' {
        # 現在最前面的視窗屬於哪個程式，還有記事本的位置：手機點一下之後用來看主機有沒有收到點擊
        $fg = [RhNative]::ForegroundPid()
        $name = ''
        if ($fg -gt 0) {
            $fp = Get-Process -Id $fg -ErrorAction SilentlyContinue
            if ($fp) { $name = $fp.ProcessName }
        }
        Write-Host "FOREGROUND pid=$fg name=$name"
        $p = Notepad-Process
        if ($p) {
            Write-Host "NOTEPAD_PID $($p.Id)"
            $rect = [RhNative]::WindowRect($p.MainWindowHandle)
            if ($rect) { Write-Host "NOTEPAD_RECT $rect" }
        } else { Write-Host 'notepad: not running' }
        break
    }

    'unfocus' {
        # 把檔案總管的視窗叫到最前面，讓記事本不是最前面的視窗
        $ok = $false
        try {
            $sh = New-Object -ComObject WScript.Shell
            $shell = New-Object -ComObject Shell.Application
            foreach ($win in $shell.Windows()) {
                try {
                    $title = [string]$win.LocationName
                    if ($title) { $ok = $sh.AppActivate($title) }
                    if (-not $ok) { $ok = [RhNative]::SetForegroundWindow([IntPtr][long]$win.HWND) }
                } catch {}
                if ($ok) { break }
            }
        } catch { Write-Host "unfocus failed: $($_.Exception.Message)" }
        Start-Sleep -Milliseconds 500
        Write-Host "explorer window activated: $ok"
        break
    }

    'status' {
        $cliFile = Join-Path $work 'cli.txt'
        if (-not (Test-Path $cliFile)) { Write-Host 'status: no command-line tool recorded'; break }
        $cli = (Get-Content $cliFile -Raw).Trim()
        $o = (& $cli status 2>&1 | Out-String)
        $o = $o -replace '(?i)(token=)[A-Za-z0-9_\-\.~%+/=]+', '$1<redacted>'
        Write-Host $o
        break
    }

    'desktop' {
        $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
        Write-Host "screen before: $($b.Width)x$($b.Height)"

        # 解析度換成 16:9：手機橫著看比較接近一般螢幕。機器不支援就維持原樣。
        try {
            $modes = @()
            $i = 0
            while ($true) {
                $dm = [RhNative]::NewMode()
                if (-not [RhNative]::EnumDisplaySettings([NullString]::Value, $i, [ref]$dm)) { break }
                $modes += "$($dm.dmPelsWidth)x$($dm.dmPelsHeight)"
                $i++
            }
            $uniq = $modes | Select-Object -Unique
            Write-Host "modes: $($uniq -join ' ')"
            $want = @('1280x720', '1366x768', '1280x800') | Where-Object { $uniq -contains $_ } | Select-Object -First 1
            if ($want) {
                $w, $h = $want -split 'x'
                $i = 0
                $done = $false
                while (-not $done) {
                    $dm = [RhNative]::NewMode()
                    if (-not [RhNative]::EnumDisplaySettings([NullString]::Value, $i, [ref]$dm)) { break }
                    if ($dm.dmPelsWidth -eq [int]$w -and $dm.dmPelsHeight -eq [int]$h -and $dm.dmBitsPerPel -eq 32) {
                        $r = [RhNative]::ChangeDisplaySettings([ref]$dm, 1)
                        Write-Host "ChangeDisplaySettings $want -> $r"
                        $done = $true
                    }
                    $i++
                }
                Start-Sleep -Seconds 3
            } else {
                Write-Host 'no 16:9 mode offered, keeping the current one'
            }
        } catch { Write-Host "resolution change failed: $($_.Exception.Message)" }
        $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
        Write-Host "screen now: $($b.Width)x$($b.Height)"

        # 這台機器自己帶的預設桌布
        $wall = 'C:\Windows\Web\Wallpaper\Windows\img0.jpg'
        if (Test-Path $wall) {
            $r = [RhNative]::SystemParametersInfo(20, 0, $wall, 3)
            Write-Host "wallpaper set: $r"
        } else { Write-Host 'no stock wallpaper on this machine' }

        if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) {
            Write-Host 'explorer shell is not running, starting it'
            Start-Process explorer.exe
            Start-Sleep -Seconds 8
        } else { Write-Host 'explorer shell is running' }

        # 先把機器上原本開著的視窗都縮小，桌面上只留下面開的兩個
        try { (New-Object -ComObject Shell.Application).MinimizeAll(); Start-Sleep -Seconds 1 } catch { Write-Host "minimize failed: $($_.Exception.Message)" }

        # 檔案總管開這個專案的資料夾，放右邊
        try {
            Start-Process explorer.exe $env:GITHUB_WORKSPACE
            Start-Sleep -Seconds 5
            $shell = New-Object -ComObject Shell.Application
            foreach ($win in $shell.Windows()) {
                try {
                    $win.Left = [int]($b.Width * 0.47); $win.Top = [int]($b.Height * 0.14)
                    $win.Width = [int]($b.Width * 0.50); $win.Height = [int]($b.Height * 0.70)
                } catch {}
            }
        } catch { Write-Host "explorer window failed: $($_.Exception.Message)" }

        # 記事本放左邊，字放大，手機上才看得清楚
        $desk = Join-Path $work 'desk'
        New-Item -ItemType Directory -Force $desk | Out-Null
        $doc = Join-Path $desk 'taildesk-real-host.txt'
        $text = @(
            'TailDesk real-host test',
            '',
            "Host: TailRemote $env:TAILREMOTE_VERSION on a GitHub Actions Windows runner",
            'Client: TailDesk (this repository) in an Android emulator on a second runner',
            'Mode: Direct, through a WireGuard tunnel between the two runners',
            '',
            'Text typed on the phone appears below:',
            '',
            ''
        ) -join "`r`n"
        [System.IO.File]::WriteAllText($doc, $text, (New-Object System.Text.UTF8Encoding $false))
        $key = 'HKCU:\Software\Microsoft\Notepad'
        New-Item -Path $key -Force | Out-Null
        Set-ItemProperty -Path $key -Name 'lfFaceName' -Value 'Consolas'
        Set-ItemProperty -Path $key -Name 'iPointSize' -Value 150 -Type DWord
        Set-ItemProperty -Path $key -Name 'fWrap' -Value 1 -Type DWord
        Set-ItemProperty -Path $key -Name 'iWindowPosX' -Value ([int]($b.Width * 0.03)) -Type DWord
        Set-ItemProperty -Path $key -Name 'iWindowPosY' -Value ([int]($b.Height * 0.07)) -Type DWord
        Set-ItemProperty -Path $key -Name 'iWindowPosDX' -Value ([int]($b.Width * 0.52)) -Type DWord
        Set-ItemProperty -Path $key -Name 'iWindowPosDY' -Value ([int]($b.Height * 0.62)) -Type DWord
        $np = Start-Process notepad.exe -ArgumentList "`"$doc`"" -PassThru
        Start-Sleep -Seconds 4
        Set-Content -Path $pidFile -Value $np.Id -NoNewline
        $np.Refresh()
        if ($np.MainWindowHandle -ne [IntPtr]::Zero) {
            [void][RhNative]::MoveWindow($np.MainWindowHandle, [int]($b.Width * 0.03), [int]($b.Height * 0.07), [int]($b.Width * 0.52), [int]($b.Height * 0.62), $true)
        }
        Write-Host "notepad pid $($np.Id) window $($np.MainWindowHandle)"
        Activate-Notepad
        Start-Sleep -Seconds 1
        Screenshot (Join-Path $out 'rh-host-desktop.png')
        Emit-Shot (Join-Path $out 'rh-host-desktop.png')
        break
    }

    default { Write-Host "unknown action: $Action" }
}
exit 0
