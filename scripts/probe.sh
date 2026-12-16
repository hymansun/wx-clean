#!/usr/bin/env bash
# 通过 LaunchServices 启动 WXProbe.app，使屏幕录制、辅助功能权限归属到 WXProbe 自身，
# 而不是终端或代理进程。输出重定向到文件后回显。
# 用法：scripts/probe.sh env | windows | request-permissions | snap [...] | ocr <png> [...]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/WXProbe.app"
[ -d "$APP" ] || { echo "未找到 $APP，请先运行 scripts/bundle.sh" >&2; exit 1; }
LOG="$ROOT/build/logs"
mkdir -p "$LOG"
OUT="$LOG/stdout.txt"
ERR="$LOG/stderr.txt"
: > "$OUT"
: > "$ERR"
ARGS=("$@")
if [ "${1:-}" = "snap" ] && [[ " $* " != *" --out "* ]]; then
  ARGS+=(--out "$ROOT/samples")
fi
open -W -n --stdout "$OUT" --stderr "$ERR" "$APP" --args "${ARGS[@]}"
cat "$OUT"
if [ -s "$ERR" ]; then cat "$ERR" >&2; fi
