#!/usr/bin/env bash
# Music Linux（amd64）打包脚本：生成 .deb 与便携 .tar.gz，并解包校验图标主色、图标字体与 desktop。
# 用法：在仓库根目录执行 bash _setup/package_deb.sh
# 可选环境变量：OUT 指定输出目录，FLUTTER_ROOT 指定 Flutter 根目录。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT/src"
SRC_DIR="$(pwd)"
BUNDLE=build/linux/x64/release/bundle
OUT="${OUT:-$REPO_ROOT/发布}"
DELIVERY="$OUT/交付"
TMP_ROOT="${TMPDIR:-/tmp}/music-deb-build"
VERSION=$(python3 - <<'PY'
import re
t = open('lib/src/app_version.dart', encoding='utf-8').read()
date = re.search(r"date\s*=\s*'([^']+)'", t).group(1)
pre = re.search(r"pre\s*=\s*(\d+)", t).group(1)
channel = re.search(r"channel\s*=\s*'([^']+)'", t).group(1)
print(f"{date}.{pre}" if channel == 'debug' else date)
PY
)
STAGE="$TMP_ROOT/music_${VERSION}_amd64"
DEB_NAME="Music-Linux-${VERSION}-amd64.deb"
PORTABLE_NAME="Music-Linux-Portable-${VERSION}-amd64.tar.gz"
PORTABLE_TOP="Music-Linux-Portable-${VERSION}-amd64"

rm -rf "$STAGE"
mkdir -p "$STAGE/DEBIAN" "$STAGE/opt/music" "$STAGE/usr/bin" "$STAGE/usr/share/applications" "$STAGE/usr/share/icons/hicolor/512x512/apps"
# 打包前强制用当前源码图标覆盖 bundle 资源，禁止复用旧缓存图标。
mkdir -p "$BUNDLE/data/flutter_assets/assets"
cp -f assets/app_icon.png "$BUNDLE/data/flutter_assets/assets/app_icon.png"
# 图标字体审计：随包字体必须覆盖源码全部 Icons.*（含 notifications_active_rounded）。
FLUTTER_ROOT="${FLUTTER_ROOT:-/home/user/Downloads/flutter}"
DART_BIN="$FLUTTER_ROOT/bin/dart"
if [ ! -x "$DART_BIN" ]; then
  DART_BIN="$FLUTTER_ROOT/bin/cache/dart-sdk/bin/dart"
fi
if [ ! -x "$DART_BIN" ] && command -v dart >/dev/null 2>&1; then
  DART_BIN="$(command -v dart)"
fi
if [ ! -x "$DART_BIN" ]; then
  echo "缺少 dart，无法执行图标字体审计：$DART_BIN" >&2
  exit 1
fi
# 睡眠定时唯一事实源在 Rust 核心库：打包前强制检查 libmusic_core.so 与必需符号。
CORE_LIB="$BUNDLE/lib/libmusic_core.so"
if [ ! -f "$CORE_LIB" ]; then
  echo "缺少 Rust 核心库：$CORE_LIB；请先在 src/rust 构建 Linux amd64 版并复制到 bundle/lib" >&2
  exit 1
fi
CORE_SYMBOLS="$(nm -D --defined-only "$CORE_LIB" 2>/dev/null || true)"
for sym in sleep_timer_command sleep_timer_snapshot sleep_timer_free_string; do
  if ! printf '%s\n' "$CORE_SYMBOLS" | grep -q "[[:space:]]${sym}$"; then
    echo "Rust 核心库缺少必需导出符号：${sym}（$CORE_LIB）" >&2
    exit 1
  fi
done
FLUTTER_ROOT="$FLUTTER_ROOT" "$DART_BIN" run tool/icon_font_audit.dart \
  --font "$BUNDLE/data/flutter_assets/fonts/MaterialIcons-Regular.otf"
cp -a "$BUNDLE/." "$STAGE/opt/music/"
ln -s /opt/music/music "$STAGE/usr/bin/music"
# 图标：按 hicolor 规范铺多个尺寸 + pixmaps，桌面/任务栏/开始菜单都能取到同一张应用图标
for sz in 48 128 256 512; do
  mkdir -p "$STAGE/usr/share/icons/hicolor/${sz}x${sz}/apps"
  STAGE="$STAGE" python3 - "$sz" <<'PY'
import os, sys
from PIL import Image
sz = int(sys.argv[1])
out = f"{os.environ['STAGE']}/usr/share/icons/hicolor/{sz}x{sz}/apps/music.png"
im = Image.open("assets/app_icon.png").convert("RGBA")
im.resize((sz, sz), Image.LANCZOS).save(out)
PY
done
mkdir -p "$STAGE/usr/share/pixmaps"
cp assets/app_icon.png "$STAGE/usr/share/pixmaps/music.png"

cat > "$STAGE/usr/share/applications/music.desktop" <<'DESKTOP'
[Desktop Entry]
Name=音乐
GenericName=Music Player
Comment=跨平台在线音乐播放器
Exec=/opt/music/music %U
Icon=music
Terminal=false
Type=Application
Categories=AudioVideo;Audio;Player;
StartupNotify=true
StartupWMClass=io.github.ciaotanjiajun.music
MimeType=audio/mpeg;audio/flac;audio/x-flac;audio/wav;audio/x-wav;audio/ogg;audio/aac;audio/mp4;
DESKTOP

SIZE=$(du -sk "$STAGE" | cut -f1)
cat > "$STAGE/DEBIAN/control" <<CONTROL
Package: music
Version: ${VERSION}
Section: sound
Priority: optional
Architecture: amd64
Installed-Size: $SIZE
Depends: libc6 (>= 2.35), libstdc++6, libgtk-3-0, libmpv1 | libmpv2, libglu1-mesa | libglu1, libasound2 | libasound2t64, xdg-utils, libayatana-appindicator3-1 | libappindicator3-1
Maintainer: Rinagi <106035468+ciaotanjiajun@users.noreply.github.com>
Homepage: https://github.com/ciaotanjiajun/Music
Description: 音乐 - 跨平台在线音乐播放器
 插件化在线音源为核心体验，三平台通用。
CONTROL

(cd "$STAGE" && find . -type f ! -path './DEBIAN/*' -print0 | sort -z | xargs -0 md5sum > DEBIAN/md5sums)

cat > "$STAGE/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
fi
if command -v update-icon-caches >/dev/null 2>&1; then
  update-icon-caches /usr/share/icons/hicolor >/dev/null 2>&1 || true
fi
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications >/dev/null 2>&1 || true
fi
if command -v xdg-desktop-menu >/dev/null 2>&1; then
  xdg-desktop-menu forceupdate >/dev/null 2>&1 || true
fi
if command -v kbuildsycoca5 >/dev/null 2>&1; then
  kbuildsycoca5 --noincremental >/dev/null 2>&1 || true
elif command -v kbuildsycoca6 >/dev/null 2>&1; then
  kbuildsycoca6 --noincremental >/dev/null 2>&1 || true
fi
exit 0
POSTINST
cp "$STAGE/DEBIAN/postinst" "$STAGE/DEBIAN/postrm"
chmod 755 "$STAGE/DEBIAN/postinst" "$STAGE/DEBIAN/postrm"
mkdir -p "$OUT" "$DELIVERY"
dpkg-deb --build --root-owner-group "$STAGE" "$OUT/$DEB_NAME"
cp "$OUT/$DEB_NAME" "$DELIVERY/"

# 打包后解包核验：music.png 与 flutter_assets/assets/app_icon.png 必须回到浅紫底 #EADDFF / 音符 #625B71，
# 且不含旧深紫渐变 #7B5DE5 附近颜色。
VERIFY_DIR="$TMP_ROOT/verify-${VERSION}"
rm -rf "$VERIFY_DIR"
mkdir -p "$VERIFY_DIR"
dpkg-deb -x "$OUT/$DEB_NAME" "$VERIFY_DIR"
python3 - "$VERIFY_DIR" <<'PY'
import hashlib, os, sys
from collections import Counter
from PIL import Image

root = sys.argv[1]
BG = (234, 221, 255)   # #EADDFF
NOTE = (98, 91, 113)   # #625B71
OLD = (123, 93, 229)   # #7B5DE5
targets = [
    ('usr/share/icons/hicolor/48x48/apps/music.png', False),
    ('usr/share/icons/hicolor/128x128/apps/music.png', False),
    ('usr/share/icons/hicolor/256x256/apps/music.png', False),
    ('usr/share/icons/hicolor/512x512/apps/music.png', False),
    ('opt/music/data/flutter_assets/assets/app_icon.png', True),
    ('usr/share/pixmaps/music.png', True),
]
for rel, is_master in targets:
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        raise SystemExit(f'打包后缺少图标：{p}')
    im = Image.open(p).convert('RGBA')
    if im.width != im.height:
        raise SystemExit(f'{p} 非正方形 {im.size}')
    if is_master and im.size != (1024, 1024):
        raise SystemExit(f'{p} 母版尺寸应为 1024x1024，实际 {im.size}')
    if not is_master and rel.startswith('usr/share/icons/hicolor/'):
        want = int(rel.split('/')[-3].split('x')[0])
        if im.size != (want, want):
            raise SystemExit(f'{p} 尺寸应为 {want}x{want}，实际 {im.size}')
    pixels = im.getdata()
    opaque = [(r, g, b) for r, g, b, a in pixels if a > 200]
    cnt = Counter(opaque)
    total = len(opaque)
    bg = cnt[BG]
    note = cnt[NOTE]
    old_hits = sum(1 for (r, g, b) in opaque
                   if abs(r - OLD[0]) <= 12 and abs(g - OLD[1]) <= 12 and abs(b - OLD[2]) <= 12)
    if bg / total < 0.55 or note / total < (0.06 if is_master else 0.018):
        raise SystemExit(f'{p} 主色面积不符：背景#EADDFF={bg}/{total}，音符#625B71={note}/{total}')
    if cnt.most_common(1)[0][0] != BG:
        raise SystemExit(f'{p} 主导颜色不是 #EADDFF：top={cnt.most_common(3)}')
    if cnt[OLD] > 0 or old_hits > 0:
        raise SystemExit(f'{p} 仍含旧深紫 #7B5DE5 或邻近颜色：exact={cnt[OLD]} near={old_hits}')
    xs = []; ys = []
    weight_sum = 0.0; weighted_x = 0.0
    for y in range(im.height):
        for x in range(im.width):
            r, g, b, a = im.getpixel((x, y))
            cov = max(0.0, min(1.0, (BG[0] - r) / float(BG[0] - NOTE[0]))) * (a / 255.0)
            if cov > 0:
                weight_sum += cov; weighted_x += cov * x
            if a >= 200 and r < 180 and g < 180 and b < 190 and (r + g + b) < 520:
                xs.append(x); ys.append(y)
    if not xs:
        raise SystemExit(f'{p} 缺少深藕荷音符')
    if weight_sum <= 0:
        raise SystemExit(f'{p} 无法计算着色面积重心')
    bw = max(xs) - min(xs) + 1
    bh = max(ys) - min(ys) + 1
    aspect = bw / bh
    cx = (min(xs) + max(xs)) / 2
    cy = (min(ys) + max(ys)) / 2
    longest = max(bw, bh)
    longest_ratio = longest / im.width
    center_bbox_x = cx / im.width
    center_bbox_y = cy / im.height
    centroid_x = weighted_x / weight_sum
    centroid_ratio = centroid_x / im.width
    centroid_off = abs(centroid_ratio - 0.5)
    left_margin = min(xs)
    right_margin = im.width - 1 - max(xs)
    # QQ 图标主体基准：最长边占画布 48%–52%；光学校正后校验着色面积重心而非 bbox 中心。
    if not (0.48 <= longest_ratio <= 0.52):
        raise SystemExit(f'{p} 音符主体最长边比例异常 {longest_ratio:.4f}，要求 0.48–0.52，拒绝旧版 56.6% 比例 bbox={bw}x{bh}')
    if is_master:
        if not (0.87 <= aspect <= 0.96):
            raise SystemExit(f'{p} 音符宽高比异常 bbox={bw}x{bh} aspect={aspect:.3f}')
        if centroid_off > 0.005 or abs(center_bbox_y - 0.5) > 0.005:
            raise SystemExit(f'{p} 母版音符重心/垂直中心偏差超限 centroid_x={centroid_ratio:.4f} bbox_cy={center_bbox_y:.4f}')
        margin_delta = (left_margin - right_margin) / im.width
        if not (0.044 <= margin_delta <= 0.078):
            raise SystemExit(f'{p} 母版光学校正留白异常 left={left_margin} right={right_margin}')
    else:
        if not (0.75 <= aspect <= 1.10):
            raise SystemExit(f'{p} 音符宽高比异常 bbox={bw}x{bh} aspect={aspect:.3f}')
        tol = max(0.005, 1.0 / im.width)
        if not (0.50 <= center_bbox_x <= 0.56 and 0.45 <= center_bbox_y <= 0.58):
            raise SystemExit(f'{p} 音符 bbox 位置异常 ({center_bbox_x:.4f},{center_bbox_y:.4f})')
        if centroid_off > tol:
            raise SystemExit(f'{p} 着色面积重心偏差超限 centroid_x={centroid_ratio:.4f} tol={tol:.4f}')
    if is_master and hashlib.sha256(open(p, 'rb').read()).hexdigest() != hashlib.sha256(open('assets/app_icon.png', 'rb').read()).hexdigest():
        raise SystemExit(f'{p} 与仓库唯一母版 assets/app_icon.png 字节不一致')
    print(f'ICON CHECK PASS {rel}: size={im.size} bg={bg}/{total} note={note}/{total} bbox={bw}x{bh} longest={longest_ratio:.4f} centroid_x={centroid_ratio:.4f} margins=({left_margin},{right_margin})')
desktop = open(os.path.join(root, 'usr/share/applications/music.desktop'), encoding='utf-8').read()
if '\nIcon=music\n' not in desktop or 'Type=Application' not in desktop:
    raise SystemExit('music.desktop 的 Icon=music / Type=Application 不正确')
print('DESKTOP CHECK PASS Icon=music')
PY

# Linux 便携版：完整 bundle 打成单一顶层目录 tar.gz，保留可执行权限。
PORTABLE_ROOT="$TMP_ROOT/portable-${VERSION}"
rm -rf "$PORTABLE_ROOT"
mkdir -p "$PORTABLE_ROOT/$PORTABLE_TOP"
cp -a "$BUNDLE/." "$PORTABLE_ROOT/$PORTABLE_TOP/"
chmod 755 "$PORTABLE_ROOT/$PORTABLE_TOP/music"
tar -C "$PORTABLE_ROOT" -czf "$OUT/$PORTABLE_NAME" "$PORTABLE_TOP"
cp "$OUT/$PORTABLE_NAME" "$DELIVERY/"

ls -lh "$OUT/$DEB_NAME" "$OUT/$PORTABLE_NAME"
sha256sum "$OUT/$DEB_NAME" "$OUT/$PORTABLE_NAME"
dpkg-deb -I "$OUT/$DEB_NAME" | sed -n '1,28p'
echo "--- portable top-level entries"
tar -tzf "$OUT/$PORTABLE_NAME" | awk -F/ 'NF>1 {print $1}' | sort -u