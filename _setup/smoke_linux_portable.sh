#!/usr/bin/env bash
# Linux 便携包解压启动冒烟测试：校验单一顶层目录、可执行权限、完整运行目录，
# 并在 xvfb 下实际启动 ./music 一段时间确认进程存活不崩溃。
set -euo pipefail
TARBALL=${1:?usage: smoke_linux_portable.sh <Music-Linux-Portable-*.tar.gz>}
[ -f "$TARBALL" ] || { echo "SMOKE FAIL missing tarball $TARBALL" >&2; exit 1; }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
tar -xzf "$TARBALL" -C "$TMP"
mapfile -t entries < <(find "$TMP" -mindepth 1 -maxdepth 1 | sort)
if [ "${#entries[@]}" -ne 1 ] || [ ! -d "${entries[0]}" ]; then
  echo "SMOKE FAIL expected single top-level directory, got ${#entries[@]} entries" >&2
  exit 1
fi
TOP="${entries[0]}"
for required in music lib/libapp.so lib/libflutter_linux_gtk.so data/flutter_assets data/icudtl.dat; do
  if [ ! -e "$TOP/$required" ]; then
    echo "SMOKE FAIL missing $required in portable bundle" >&2
    exit 1
  fi
done
if [ ! -x "$TOP/music" ]; then
  echo "SMOKE FAIL music is not executable" >&2
  exit 1
fi
LOG="$TMP/smoke.log"
set +e
if command -v xvfb-run >/dev/null 2>&1; then
  (cd "$TOP" && timeout 12s xvfb-run -a ./music >"$LOG" 2>&1)
else
  (cd "$TOP" && timeout 12s ./music >"$LOG" 2>&1)
fi
CODE=$?
set -e
if [ "$CODE" -ne 124 ] && [ "$CODE" -ne 0 ]; then
  echo "SMOKE FAIL process exited early with code $CODE" >&2
  cat "$LOG" >&2
  exit 1
fi
if grep -qiE 'segmentation fault|core dumped|Failed to load|error while loading shared libraries' "$LOG"; then
  echo "SMOKE FAIL error signature in startup log" >&2
  cat "$LOG" >&2
  exit 1
fi
echo "SMOKE PASS top=$(basename "$TOP") exit=$CODE log_tail:"
tail -n 5 "$LOG" || true