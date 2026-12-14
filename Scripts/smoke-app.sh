#!/bin/bash
set -euo pipefail

# 切到包根（脚本所在目录的上一级），保证任意 cwd 可跑
cd "$(dirname "$0")/.."

SAMPLE=0
CAPTURE=0
for option in "$@"; do
  case "$option" in
    --isolated) ;; # 兼容旧调用，隔离始终生效
    --sample) SAMPLE=1 ;;
    --capture-menubar) CAPTURE=1 ;;
    *) echo "未知参数：${option}。用法：$0 [--isolated] [--sample] [--capture-menubar]" >&2; exit 2 ;;
  esac
done
umask 077

# 退出时兜底：断言失败路径下不留本脚本拉起的进程与临时目录
# 退出码不依赖 $?（bash 3.2 下未绑定变量 / SIGINT 进入 trap 时 $? 为 0，会谎报成功）：
# 任何到达 trap 的失败路径（断言失败、set -e/-u 致命错误、信号）一律 exit 1，
# 只有脚本末尾显式声明 SMOKE_OK=1 之后的 exit 0 才返回 0
cleanup() {
  if [[ -n "${PID:-}" ]] && kill -0 "$PID" 2>/dev/null; then
    kill "$PID" 2>/dev/null || true
    wait "$PID" 2>/dev/null || true
  fi
  if [[ -n "${TMPDIR_SMOKE:-}" ]]; then
    rm -rf "$TMPDIR_SMOKE" || true
  fi
  if [[ -n "${SMOKE_OK:-}" ]]; then exit 0; fi
  exit 1
}
# 成功标志与本脚本拉起的进程/临时目录只由本脚本设置，先清掉可能从调用方环境继承的同名变量：
# 否则若构建失败或尚未赋值就中断，EXIT trap 的 cleanup 会去 kill 继承的 PID、rm -rf 继承的 TMPDIR_SMOKE
unset SMOKE_OK PID TMPDIR_SMOKE
trap cleanup EXIT

trap 'exit 1' INT TERM HUP
# 构建和运行共用脚本私有的临时目录。
TMPDIR_SMOKE=$(mktemp -d)
APP="$TMPDIR_SMOKE/ChannelMonitor.app"
./Scripts/bundle-app.sh --test-dir "$TMPDIR_SMOKE"
# 始终校验本次构建的包，不能误检旧的 build/ChannelMonitor.app。
plutil -lint "$APP/Contents/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIconFile' "$APP/Contents/Info.plist")" = ChannelMonitor.icns
cmp Assets/ChannelMonitor.icns "$APP/Contents/Resources/ChannelMonitor.icns"
codesign --verify --strict "$APP"

DB="$TMPDIR_SMOKE/smoke.sqlite"

# 只通过当前进程的 NSArgumentDomain 模拟偏好，不改日常使用的偏好。
# 即使开关为开，未完成引导也不能建立数据库。已同意但关闭监测时同样不能新建库。
BIN="$APP/Contents/MacOS/ChannelMonitorApp"
swiftc Tests/CheckLaunch.swift -o "$TMPDIR_SMOKE/check-launch"
check_idle_launch() {
  CHANNELMON_DB_PATH="$DB" "$BIN" -CMOnboardingComplete "$1" -CMMonitoringEnabled "$2" -CMShowInDock "$3" & PID=$!
  "$TMPDIR_SMOKE/check-launch" "$PID" "$3"
  sleep 3
  if ! kill -0 "$PID" 2>/dev/null || [[ -e "$DB" ]]; then
    echo "❌ 空闲启动失败（引导=$1，监测=$2）"
    exit 1
  fi
  kill "$PID"
  wait "$PID" 2>/dev/null || true
  unset PID
  echo "✅ 未建库（引导=$1，监测=$2）"
}
check_idle_launch NO YES YES
check_idle_launch YES NO NO
CHANNELMON_DB_PATH="$DB" "$BIN" -CMOnboardingComplete YES -CMMonitoringEnabled YES -CMRetentionPolicy days7 -CMShowInDock YES & PID=$!

# 先观察启动窗口，再等待首次采集。
"$TMPDIR_SMOKE/check-launch" "$PID" YES
sleep 8
if ! kill -0 "$PID" 2>/dev/null; then echo "❌ App 未存活（PID $PID 已退出）"; exit 1; fi

# DB 断言（仅 snapshots 与 journal_mode；不断言 baseline/events）
if [[ ! -f "$DB" ]]; then echo "❌ 临时库未生成：$DB"; exit 1; fi
COUNT=$(sqlite3 "$DB" "SELECT COUNT(*) FROM snapshots;")
if ! [[ "$COUNT" =~ ^[0-9]+$ ]] || (( COUNT < 1 )); then
  echo "❌ snapshots 行数断言失败（期望 ≥ 1，实际：'$COUNT'）"; exit 1
fi
MODE=$(sqlite3 "$DB" "PRAGMA journal_mode;")
if [[ "$MODE" != "wal" ]]; then echo "❌ journal_mode 断言失败（期望 wal，实际：'$MODE'）"; exit 1; fi
echo "✅ 临时库：snapshots=${COUNT}，journal_mode=${MODE}"
if (( SAMPLE )); then
  # 主进程短测，仅保存聚合数字，不读取网络端点或进程清单。
  python3 - "$PID" <<'PYTHON'
import subprocess, sys, time
def sample():
    cpu, rss = subprocess.check_output(
        ["/bin/ps", "-p", sys.argv[1], "-o", "time=", "-o", "rss="], text=True).split()
    seconds = 0.0
    for part in cpu.split(":"):
        seconds = 60 * seconds + float(part)
    return time.monotonic(), seconds, int(rss) / 1024
points = [sample()]
for _ in range(6):
    time.sleep(5)
    points.append(sample())
dt = points[-1][0] - points[0][0]
cpu = (points[-1][1] - points[0][1]) * 100 / dt
print(f"主进程 {dt:.1f} 秒，平均 CPU {cpu:.2f}%，RSS 采样峰值 {max(p[2] for p in points):.1f} MiB")
PYTHON
  [[ "$(sqlite3 "$DB" "PRAGMA quick_check;")" == "ok" ]] || exit 1
fi

# 仅在主屏顶部明确留有菜单栏空间时，按屏幕点截取。无法定位则拒绝截图。
if (( CAPTURE )); then
  RECT=$(swift -e '
    import AppKit
    guard let screen = NSScreen.screens.first else { exit(1) }
    let height = Int(NSStatusBar.system.thickness.rounded(.down))
    let reserved = screen.frame.maxY - screen.visibleFrame.maxY
    guard height > 0, CGFloat(height) <= reserved,
          CGFloat(height) < screen.frame.height, screen.frame.width > 0 else { exit(1) }
    print("0,0,\(Int(screen.frame.width)),\(height)")
  ') || { echo "无法确认菜单栏区域，未截图" >&2; exit 1; }
  [[ "$RECT" =~ ^0,0,[1-9][0-9]*,[1-9][0-9]*$ ]] || exit 1
  mkdir -p build
  DEST=$(mktemp -d build/menubar.XXXXXXXX)
  SHOT="$TMPDIR_SMOKE/menubar.png"
  if ! screencapture -x -R"$RECT" "$SHOT" || [[ ! -s "$SHOT" ]]; then
    echo "菜单栏截图失败" >&2
    rmdir "$DEST"
    exit 1
  fi
  chmod 0600 "$SHOT"
  mv "$SHOT" "$DEST/menubar.png"
  echo "菜单栏截图：$DEST/menubar.png"
fi

# 关闭并确认退出
kill "$PID"
sleep 1
if kill -0 "$PID" 2>/dev/null; then echo "❌ App 未退出（PID $PID 仍在运行）"; exit 1; fi

wait "$PID" 2>/dev/null || true
unset PID
# 清理 $TMPDIR_SMOKE 由 EXIT trap 的 cleanup 执行
SMOKE_OK=1
exit 0
