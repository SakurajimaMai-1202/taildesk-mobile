#!/usr/bin/env bash
# Linux 代管機器這一頭的通道：裝 WireGuard 工具、先佔住 UDP 埠等對方、把通道開起來、印診斷。
# 只在 CI 的拋棄式機器上跑。私鑰和設定檔留在 $RUNNER_TEMP/realhost/tunnel，不放進會上傳的資料夾，也不印出來。
#
#   tunnel-linux.sh prepare   裝工具，開始佔埠，寫出要交給另一台的 tunnel-client.json
#   tunnel-linux.sh up        等主機那台的 tunnel-host.json，寫設定檔，開通道，等握手
#   tunnel-linux.sh diag      通道狀態、ping、TCP 7444、路由
#   tunnel-linux.sh down      收掉通道
set -euo pipefail

action="${1:-diag}"
port="${RH_TUNNEL_PORT:-51820}"
peer_wait="${RH_PEER_WAIT:-600}"
work="${RUNNER_TEMP:?RUNNER_TEMP is not set}/realhost"
out="$work/out"
dir="$work/tunnel"
mkdir -p "$out" "$dir"
chmod 700 "$dir"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tool="$here/tunnel.py"
name="rh-client"                      # 設定檔的檔名就是介面的名字
mine="$dir/tunnel-client.json"        # 這個檔案會當成 artifact 交給另一台
peer="$dir/tunnel-host.json"
key="$dir/client.key"
conf="$dir/$name.conf"
routes="$dir/routes.json"
pid_file="$dir/hold.pid"
hold_log="$out/tunnel-hold.log"
host_ip="10.9.0.1"

section() { printf '\n===== %s =====\n' "$1"; }

hold_running() {
  [ -s "$pid_file" ] && kill -0 "$(cat "$pid_file")" 2>/dev/null
}

do_prepare() {
  section "WireGuard tools"
  sudo apt-get update -y >"$out/apt-wireguard.log" 2>&1 || true
  if ! sudo apt-get install -y --no-install-recommends wireguard-tools >>"$out/apt-wireguard.log" 2>&1; then
    tail -n 20 "$out/apt-wireguard.log"
    echo "WIREGUARD_INSTALL: failed, apt could not install wireguard-tools"
    exit 1
  fi
  echo "WIREGUARD_INSTALL: ok ($(wg --version | head -n 1))"
  # 核心模組載不起來就裝使用者空間的版本，wg-quick 會自己改用它
  if sudo modprobe wireguard 2>/dev/null; then
    echo "WIREGUARD_KERNEL: module loaded"
  else
    echo "WIREGUARD_KERNEL: module not available, installing wireguard-go"
    if ! sudo apt-get install -y --no-install-recommends wireguard-go >>"$out/apt-wireguard.log" 2>&1; then
      tail -n 20 "$out/apt-wireguard.log"
      echo "WIREGUARD_INSTALL: failed, no kernel module and wireguard-go could not be installed"
      exit 1
    fi
  fi

  section "hold the UDP port and publish the outside address"
  rm -f "$mine" "$peer"
  # 分離出去跑：這一步結束以後它還要繼續佔著埠，等對方的檔案出現
  PYTHONUNBUFFERED=1 nohup setsid python3 "$tool" hold --role client --port "$port" \
    --out "$mine" --peer-file "$peer" --private-key-file "$key" --max-seconds 720 \
    >"$hold_log" 2>&1 </dev/null &
  echo "$!" >"$pid_file"
  for _ in $(seq 1 60); do
    [ -s "$mine" ] && break
    hold_running || break
    sleep 1
  done
  sed 's/^/hold: /' "$hold_log"
  if [ ! -s "$mine" ]; then
    echo "TUNNEL_PUBLISH: failed, no endpoint file was written"
    exit 1
  fi
  echo "TUNNEL_PUBLISH: endpoint file ready for upload"
}

do_up() {
  section "wait for the other runner"
  local deadline=$((SECONDS + peer_wait)) tries=0
  while [ "$SECONDS" -lt "$deadline" ]; do
    tries=$((tries + 1))
    rm -rf "$dir/dl"
    # 先下載到別的資料夾再搬過來，佔埠的程式不會讀到寫一半的檔案
    if gh run download "$GITHUB_RUN_ID" -R "$GITHUB_REPOSITORY" -n tunnel-host -D "$dir/dl" >/dev/null 2>"$dir/gh.err" \
      && [ -s "$dir/dl/tunnel-host.json" ] \
      && python3 "$tool" check-peer --file "$dir/dl/tunnel-host.json" --role host; then
      mv -f "$dir/dl/tunnel-host.json" "$peer"
      break
    fi
    sleep 6
  done
  if [ ! -s "$peer" ]; then
    echo "TUNNEL_PEER: the host's endpoint file did not appear within $peer_wait s ($tries tries)"
    echo "last answer from gh: $(tail -n 1 "$dir/gh.err" 2>/dev/null || true)"
    exit 1
  fi
  echo "TUNNEL_PEER: the host's endpoint file arrived after $tries tries"

  # 佔埠的程式看到對方的檔案就會自己結束，把埠讓給 WireGuard
  for _ in $(seq 1 30); do
    hold_running || break
    sleep 1
  done
  if hold_running; then
    echo "the hold process is still running after 30 s; stopping it so WireGuard can bind the port"
    kill "$(cat "$pid_file")" 2>/dev/null || true
    sleep 1
  fi
  tail -n 6 "$hold_log" | sed 's/^/hold: /'

  section "bring the tunnel up"
  # 這台機器自己的位址和預設閘道：主機那頭的區網位址如果跟它們一樣，就不能導進通道
  local avoid
  avoid="$(ip -4 -o addr show | awk '{print $4}' | cut -d/ -f1 | tr '\n' ' ') $(ip -4 route show default | awk '{print $3}' | tr '\n' ' ')"
  python3 "$tool" conf --role client --mine "$mine" --peer "$peer" --private-key-file "$key" \
    --out "$conf" --routes-out "$routes" --avoid "$avoid"
  # wg-quick 會印它執行的每個指令，裡面沒有金鑰
  if ! sudo wg-quick up "$conf"; then
    echo "TUNNEL_UP: failed, wg-quick could not bring the interface up"
    exit 1
  fi

  section "handshake"
  if ! python3 "$tool" wait-handshake --iface "$name" --sudo --timeout 180; then
    python3 "$tool" status --iface "$name" --sudo || true
    echo "TUNNEL_UP: no handshake with the host, giving up"
    exit 1
  fi
  echo "TUNNEL_UP: ok"
}

do_diag() {
  section "tunnel status (no keys)"
  python3 "$tool" status --iface "$name" --sudo || true

  section "ping through the tunnel"
  local replies
  replies="$(ping -c 3 -W 2 "$host_ip" 2>/dev/null | grep -c 'ttl=' || true)"
  echo "PING_CHECK: $host_ip answered $replies of 3"

  section "TCP 7444 through the tunnel"
  local targets=(--tcp "$host_ip:7444") lan=""
  if [ -s "$routes" ]; then
    lan="$(python3 -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1])).get("routed", [])))' "$routes" || true)"
  fi
  for ip in $lan; do
    targets+=(--tcp "$ip:7444")
  done
  python3 "$tool" probe "${targets[@]}" || true

  section "addresses and routes"
  ip -4 -o addr show | awk '{print $2, $4}' || true
  ip -4 route show dev "$name" 2>/dev/null || echo "no routes on $name"
  for ip in $host_ip $lan; do
    ip -4 route get "$ip" 2>/dev/null | head -n 1 || true
  done
}

do_down() {
  section "take the tunnel down"
  if hold_running; then
    kill "$(cat "$pid_file")" 2>/dev/null || true
  fi
  if [ -f "$conf" ] && ip link show "$name" >/dev/null 2>&1; then
    sudo wg-quick down "$conf" || true
  fi
  rm -f "$key" "$conf"
  echo "TUNNEL_DOWN: done"
}

case "$action" in
  prepare) do_prepare ;;
  up) do_up ;;
  diag) do_diag ;;
  down) do_down ;;
  *) echo "unknown action: $action"; exit 2 ;;
esac
