#!/usr/bin/env bash
# 在 archlinux 容器裡跑：裝主機套件，問它需要什麼。每一步有時間上限。
set -uo pipefail
pkg="$1"
section() { printf '\n===== %s =====\n' "$1"; }
redact() { sed -E 's/(token=)[A-Za-z0-9_.~%+\/=-]+/\1<redacted>/g'; }

section 'package metadata'
pacman -Qip "$pkg" 2>&1 | grep -E '^(Name|Version|Depends On|Optional Deps|Installed Size|Architecture)' | head -30
echo 'files (first 40):'
pacman -Qlp "$pkg" 2>&1 | awk '{print "  " $2}' | grep -v '/$' | head -40

section install
timeout 420 pacman -Syu --noconfirm --needed libva-utils > /tmp/sync.log 2>&1; echo "[sync exit $?]"; tail -3 /tmp/sync.log
timeout 420 pacman -U --noconfirm "$pkg" > /tmp/install.log 2>&1; echo "[install exit $?]"; tail -12 /tmp/install.log

section 'hardware encoders visible in here'
ls -l /dev/dri 2>&1 | head -5
timeout 20 vainfo 2>&1 | tail -8

useradd -m probe 2>/dev/null || true
run() { timeout "$1" su probe -c "XDG_RUNTIME_DIR=/tmp/xdg-probe $2" 2>&1 | head -c 6000 | redact; echo "[exit ${PIPESTATUS[0]}]"; }
mkdir -p /tmp/xdg-probe && chown probe /tmp/xdg-probe && chmod 700 /tmp/xdg-probe

section '--help'
run 20 'tailremote --help'
section status
run 25 'tailremote status'
section 'up --headless'
run 60 'tailremote up --headless'
section 'status after up'
run 25 'tailremote status'
section listening
(command -v ss >/dev/null && ss -ltn 2>/dev/null | grep -E ':(7443|7444)\b') || echo 'nothing is listening on 7443 or 7444'
section result
if command -v ss >/dev/null && ss -ltn 2>/dev/null | grep -qE ':7444\b'; then echo 'LINUX_RESULT: listening on 7444'; else echo 'LINUX_RESULT: not listening on 7444'; fi
