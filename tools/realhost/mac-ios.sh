#!/usr/bin/env bash
# 在 GitHub 的 macOS 代管機器上跑一台真的 TailRemote 主機，再讓 iOS 模擬器裡的 TailDesk 連上去。
# 只在 CI 的拋棄式機器上跑。分兩段，中間由工作流程建置 App：
#   mac-ios.sh host   給主機程式螢幕錄製和輔助使用的權限、下載並驗證、啟動、開 Direct、擺好桌面
#   mac-ios.sh run    開模擬器、裝 App、用 Direct 位址連線、截圖、讀 App 自己記的狀態
#
# 權限那一步會直接改這台機器的隱私權限資料庫（TCC）。這只適用於這種用完就丟、
# 已經關掉系統完整性保護的 CI 機器（GitHub 的映像檔也是這樣幫自己的工具開權限）；
# 不要拿去對任何人自己的電腦做。
set -uo pipefail

PHASE="${1:-host}"
VERSION="${TAILREMOTE_VERSION:-v2.1.0}"
REPO="${TAILREMOTE_REPO:-LewisOrton/tailremote}"
BUNDLE_HOST="com.reddawn.tailremote"
BUNDLE_APP="com.example.taildesk"
work="${RUNNER_TEMP:-/tmp}/realhost"
dl="$work/dl"; out="$work/out"
mkdir -p "$dl" "$out"
urlfile="$work/direct-url.txt"
clifile="$work/cli-path.txt"

section() { printf '\n===== %s =====\n' "$1"; }
redact() { sed -E 's/(token=)[A-Za-z0-9_.~%+\/=-]+/\1<redacted>/g; s/("?(direct_?)?token"?[[:space:]]*[:=][[:space:]]*"?)[A-Za-z0-9_.~%+\/=-]{6,}/\1<redacted>/g'; }
# limited <秒> <指令…>：逾時就結束那個指令
limited() { local s="$1"; shift; perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@" 2>&1 | head -c 8000 | redact; echo "[exit ${PIPESTATUS[0]}]"; }
quiet() { local s="$1"; shift; perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@" 2>/dev/null; }
emit() {
  # 把圖印進紀錄（base64），沒有下載產物的地方也看得到
  local f="$1"
  [ -f "$f" ] || { echo "no file to emit: $f"; return 0; }
  echo "-----BEGIN SHOT $(basename "$f")-----"
  base64 < "$f" | fold -w 1000
  echo "-----END SHOT-----"
}
hostshot() {
  # 主機自己的螢幕（縮到長邊 1400）
  local f="$out/$1"
  screencapture -x "$f" 2>/dev/null && sips -Z 1400 "$f" >/dev/null 2>&1
  [ -f "$f" ] && echo "host screenshot: $1" || echo "host screenshot failed: $1"
}

grant() {
  # 在兩份隱私權限資料庫各放一筆「允許」：照抄一筆現成的允許紀錄，只換服務和對象
  local db="$1" svc="$2" pre="$3"
  local sql="CREATE TEMP TABLE t AS SELECT * FROM access WHERE auth_value=2 LIMIT 1;
UPDATE t SET service='$svc', client='$BUNDLE_HOST', client_type=0, auth_value=2, csreq=NULL, indirect_object_identifier='UNUSED', last_modified=CAST(strftime('%s','now') AS INTEGER);
INSERT OR REPLACE INTO access SELECT * FROM t;"
  if $pre sqlite3 "$db" "$sql" 2>&1 | head -3; then :; fi
}

if [ "$PHASE" = "host" ]; then
  section machine
  sw_vers 2>&1 | tr '\n' ' '; echo
  csrutil status 2>&1 || true
  system_profiler SPDisplaysDataType 2>/dev/null | grep -E 'Resolution|Virtual' | sed 's/^ *//' || true
  ip="$(ipconfig getifaddr en0 2>/dev/null || true)"
  echo "en0: $ip"

  section 'privacy database: allow the host app (CI machine only)'
  sysdb="/Library/Application Support/com.apple.TCC/TCC.db"
  usrdb="$HOME/Library/Application Support/com.apple.TCC/TCC.db"
  sudo sqlite3 "$sysdb" '.schema access' 2>&1 | head -c 1200; echo
  for svc in kTCCServiceScreenCapture kTCCServiceAccessibility kTCCServicePostEvent kTCCServiceListenEvent; do
    grant "$sysdb" "$svc" sudo
    grant "$usrdb" "$svc" ""
  done
  sudo sqlite3 "$sysdb" "select service, client, client_type, auth_value from access where client='$BUNDLE_HOST'" 2>&1 | head -8
  sqlite3 "$usrdb" "select service, client, client_type, auth_value from access where client='$BUNDLE_HOST'" 2>&1 | head -8
  # macOS 15 另外有一份「可以略過系統視窗選擇器」的核可清單
  appr="$HOME/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
  for key in "/Applications/TailRemote.app/Contents/MacOS/TailRemote" "/Applications/TailRemote.app/Contents/MacOS/tailremote" "$BUNDLE_HOST"; do
    defaults write "$appr" "$key" -date "2099-01-01 00:00:00 +0000" 2>&1 | head -2 || true
  done
  defaults read "$appr" 2>/dev/null | sed -E 's/^/  /' | head -12 || true
  sudo killall -9 replayd 2>/dev/null || true
  sudo killall tccd 2>/dev/null || true
  killall tccd 2>/dev/null || true

  section 'download and verify'
  gh release download "$VERSION" -R "$REPO" -D "$dl" -p '*.dmg' -p '*SHA256*' -p '*.sha256' 2>&1 | head -5
  dmg="$(ls "$dl"/*.dmg 2>/dev/null | head -1)"
  if [ -z "$dmg" ]; then echo 'MAC_RESULT: no dmg in the release'; exit 1; fi
  sum="$(shasum -a 256 "$dmg" | awk '{print $1}')"
  if cat "$dl"/*SHA256* "$dl"/*.sha256 2>/dev/null | grep -qi "$sum"; then
    echo "  $(basename "$dmg"): sha256 matches the published sum"
  else
    echo 'MAC_RESULT: stopped, the download does not match its published checksum'; exit 1
  fi

  section install
  mnt="$work/mnt"; mkdir -p "$mnt"
  hdiutil attach "$dmg" -nobrowse -readonly -mountpoint "$mnt" 2>&1 | tail -1
  appsrc="$(ls -d "$mnt"/*.app 2>/dev/null | head -1)"
  if [ -z "$appsrc" ]; then echo 'MAC_RESULT: no .app in the dmg'; exit 1; fi
  appdst="/Applications/$(basename "$appsrc")"
  cp -R "$appsrc" "$appdst"
  hdiutil detach "$mnt" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' -c 'Print :CFBundleShortVersionString' "$appdst/Contents/Info.plist" 2>&1 | head -2
  ls "$appdst/Contents/MacOS" | sed 's/^/  /'
  cli="$appdst/Contents/MacOS/tailremote"
  [ -x "$cli" ] || cli="$(find "$appdst/Contents" -type f -perm +111 -iname '*tailremote*' 2>/dev/null | head -1)"
  if [ -z "$cli" ] || [ ! -x "$cli" ]; then echo 'MAC_RESULT: no command-line tool found in the app'; exit 1; fi
  printf '%s' "$cli" > "$clifile"

  section 'desktop: wallpaper'
  # 這台機器的桌面預設是全黑。換成系統內建的桌布，畫面才看得出是桌面
  wall=''
  for f in '/System/Library/Desktop Pictures/Sequoia.heic' '/System/Library/Desktop Pictures/Sonoma.heic' '/System/Library/Desktop Pictures/Ventura Graphic.heic' '/System/Library/Desktop Pictures/Monterey Graphic.heic'; do
    [ -f "$f" ] && { wall="$f"; break; }
  done
  if [ -z "$wall" ]; then
    wall="$(find '/System/Library/Desktop Pictures' -maxdepth 1 -type f \( -name '*.heic' -o -name '*.jpg' -o -name '*.png' \) 2>/dev/null | sort | head -1)"
  fi
  ls '/System/Library/Desktop Pictures' 2>/dev/null | head -12
  if [ -n "$wall" ]; then
    echo "wallpaper: $(basename "$wall")"
    quiet 20 osascript -e "tell application \"System Events\" to tell every desktop to set picture to \"$wall\"" || echo 'wallpaper not set'
    sleep 3
  else
    echo 'no built-in wallpaper found'
  fi

  section 'desktop: a TextEdit window in front'
  desk="$work/desk"; mkdir -p "$desk"
  doc="$desk/TailDesk real-host test.rtf"
  cat > "$doc" <<RTF
{\rtf1\ansi\deff0{\fonttbl{\f0\fnil Menlo-Regular;}}
\f0\fs44 TailDesk real-host test\par
\fs30\par
Host: TailRemote ${VERSION} on a GitHub Actions macOS runner\par
Client: TailDesk (this repository) in an iOS simulator\par
Mode: Direct, same machine\par
\par
Text typed on the phone appears below:\par
\par
}
RTF
  open -a TextEdit "$doc" 2>&1 | head -2
  sleep 6
  quiet 15 osascript -e 'tell application "TextEdit" to activate' -e 'tell application "System Events" to tell process "TextEdit" to set position of window 1 to {60, 70}' -e 'tell application "System Events" to tell process "TextEdit" to set size of window 1 to {760, 520}' 2>&1 | head -3 || echo 'window placement skipped'
  # 游標移到文件最後
  quiet 10 osascript -e 'tell application "System Events" to key code 125 using command down' || echo 'cursor move skipped'

  section start
  ( perl -e 'alarm shift; exec @ARGV' 90 "$cli" start --headless > "$out/start.txt" 2>&1 & )
  for _ in 1 2 3 4 5 6 7 8 9 10; do lsof -nP -iTCP:7443 -iTCP:7444 -sTCP:LISTEN >/dev/null 2>&1 && break; sleep 3; done
  redact < "$out/start.txt" | head -20
  if ! pgrep -f 'TailRemote.app' >/dev/null 2>&1; then
    echo 'host process is not running after start --headless, trying plain start'
    ( perl -e 'alarm shift; exec @ARGV' 90 "$cli" start > "$out/start2.txt" 2>&1 & )
    sleep 15
    redact < "$out/start2.txt" | head -20
  fi

  section 'direct on'
  raw="$(perl -e 'alarm shift; exec @ARGV' 30 "$cli" direct on 2>&1)"
  url="$(printf '%s\n' "$raw" | grep -Eo 'https?://[0-9.]+:[0-9]+/?\?token=[A-Za-z0-9_.~%+/=-]+' | head -1)"
  if [ -z "$url" ]; then
    raw2="$(perl -e 'alarm shift; exec @ARGV' 20 "$cli" url 2>&1)"
    url="$(printf '%s\n' "$raw2" | grep -Eo 'https?://[0-9.]+:[0-9]+/?\?token=[A-Za-z0-9_.~%+/=-]+' | head -1)"
  fi
  if [ -n "$url" ]; then
    token="${url##*token=}"
    echo "::add-mask::$token"
    printf '%s' "$url" > "$urlfile"
    chmod 600 "$urlfile"
    echo "direct url: $(printf '%s' "$url" | redact) (token length ${#token})"
  else
    printf '%s\n' "$raw" | redact | head -10
  fi
  sleep 5

  section status
  status="$(perl -e 'alarm shift; exec @ARGV' 25 "$cli" status 2>&1 | redact)"
  printf '%s\n' "$status" | head -40
  section listening
  lsof -nP -iTCP:7443 -iTCP:7444 -sTCP:LISTEN 2>/dev/null | awk '{print "  " $1, $2, $9}' || true
  section 'privacy database after start'
  sudo sqlite3 "$sysdb" "select service, client, client_type, auth_value from access where client like '%ailremote%'" 2>&1 | head -8
  hostshot mac-host-start.png
  emit "$out/mac-host-start.png"
  section 'windows on screen'
  quiet 15 osascript -e 'tell application "System Events" to get the name of every process whose visible is true' 2>&1 | head -3 || true

  section gate
  if [ ! -s "$urlfile" ]; then echo 'MAC_GATE: no Direct URL'; exit 1; fi
  if ! lsof -nP -iTCP:7444 -sTCP:LISTEN >/dev/null 2>&1; then echo 'MAC_GATE: nothing listens on 7444'; exit 1; fi
  if printf '%s' "$status" | grep -qi 'Enable Screen Recording'; then
    echo 'MAC_GATE: the host still asks for Screen Recording permission; stopping before the iOS build'
    exit 1
  fi
  echo 'MAC_GATE: host is listening and does not ask for Screen Recording'
  exit 0
fi

if [ "$PHASE" = "run" ]; then
  : "${SIM_DEVICE:?SIM_DEVICE is not set}"
  app="${APP_PATH:-$RUNNER_TEMP/dd/Build/Products/Debug-iphonesimulator/TailDesk.app}"
  if [ ! -s "$urlfile" ]; then echo 'IOS_RESULT: no Direct URL from the host step'; exit 1; fi
  url="$(cat "$urlfile")"
  token="${url##*token=}"
  echo "::add-mask::$token"
  base="${url%%\?*}"; base="${base%/}"
  echo "address: $base (token length ${#token})"

  section simulator
  xcrun simctl boot "$SIM_DEVICE" 2>/dev/null || true
  xcrun simctl bootstatus "$SIM_DEVICE" -b | tail -1
  xcrun simctl install "$SIM_DEVICE" "$app"
  # 狀態列固定成乾淨的樣子
  xcrun simctl status_bar "$SIM_DEVICE" override --time '9:41' --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 2>/dev/null || true

  simshot() {
    local f="$out/$1"
    xcrun simctl io "$SIM_DEVICE" screenshot "$f" >/dev/null 2>&1 && sips -Z 1400 "$f" >/dev/null 2>&1
    [ -f "$f" ] && echo "phone screenshot: $1" || echo "phone screenshot failed: $1"
  }
  alive() { xcrun simctl spawn "$SIM_DEVICE" launchctl list 2>/dev/null | grep -qi taildesk; }

  section 'host answers on the Direct port'
  code="$(curl -s -o /dev/null -m 8 -w '%{http_code}' "$base/api/status" || true)"
  echo "GET /api/status without a token -> HTTP $code"

  section 'connect from the app'
  hostshot mac-host-before.png
  xcrun simctl terminate "$SIM_DEVICE" "$BUNDLE_APP" 2>/dev/null || true
  data="$(xcrun simctl get_app_container "$SIM_DEVICE" "$BUNDLE_APP" data 2>/dev/null || true)"
  [ -n "$data" ] && rm -f "$data/Documents/connect-trace.txt"
  typed='Hello from TailDesk on iOS'
  xcrun simctl launch "$SIM_DEVICE" "$BUNDLE_APP" -connectAddress "$base" -connectToken "$token" -connectType "$typed" -connectTypeDelay 8 -connectKeysDelay 22 -connectLandscapeDelay 38 >/dev/null
  data="$(xcrun simctl get_app_container "$SIM_DEVICE" "$BUNDLE_APP" data 2>/dev/null || true)"
  trace="$data/Documents/connect-trace.txt"
  sleep 1
  simshot ios-rh-01-connecting.png
  connected=0
  for i in $(seq 1 30); do
    sleep 1
    if [ -f "$trace" ] && grep -q 'state=connected' "$trace"; then connected=1; break; fi
    if [ -f "$trace" ] && grep -q 'state=failed' "$trace"; then break; fi
    alive || { echo 'the app is no longer running'; break; }
  done
  echo "connected=$connected after about ${i}s"
  sleep 3
  simshot ios-rh-02-session.png
  hostshot mac-host-connected.png
  sleep 9
  simshot ios-rh-03-typed.png
  hostshot mac-host-typed.png
  sleep 7
  simshot ios-rh-04-keys.png
  sleep 16
  simshot ios-rh-05-landscape.png
  sleep 3
  simshot ios-rh-06-landscape-later.png

  section 'app trace (states and seconds only)'
  if [ -f "$trace" ]; then redact < "$trace" | head -40; else echo 'no trace file'; fi
  section 'text in the host document'
  doctext="$(perl -e 'alarm shift; exec @ARGV or exit 127' 15 osascript -e 'tell application "TextEdit" to get text of document 1' 2>&1 || true)"
  printf '%s\n' "$doctext" | tail -4
  typed_ok=0
  printf '%s' "$doctext" | grep -q "$typed" && typed_ok=1

  section 'host status while connected'
  if [ -s "$clifile" ]; then limited 20 "$(cat "$clifile")" status | head -30; fi

  section 'demo screens (corner tag)'
  for state in session keys unstable reconnecting connecting error settings; do
    xcrun simctl terminate "$SIM_DEVICE" "$BUNDLE_APP" 2>/dev/null || true
    xcrun simctl launch "$SIM_DEVICE" "$BUNDLE_APP" -demo "$state" >/dev/null
    sleep 5
    simshot "ios-demo-$state.png"
  done
  xcrun simctl terminate "$SIM_DEVICE" "$BUNDLE_APP" 2>/dev/null || true
  xcrun simctl launch "$SIM_DEVICE" "$BUNDLE_APP" >/dev/null
  sleep 6
  simshot ios-connect.png

  echo '-----BEGIN RESULTS-----'
  echo "IOS_RESULT: connected=$connected typed_text_on_host=$typed_ok"
  echo '-----END RESULTS-----'
  for f in "$out"/ios-rh-*.png "$out"/mac-host-before.png "$out"/mac-host-connected.png "$out"/mac-host-typed.png "$out"/ios-demo-*.png "$out"/ios-connect.png; do emit "$f"; done
  [ "$connected" = "1" ] || exit 1
  exit 0
fi

echo "unknown phase: $PHASE"
exit 2
