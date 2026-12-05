#!/bin/zsh
# 用法: scripts/make-icon.sh —— 重新生成 Resources/AppIcon.icns（改了 make-icon.swift 的画法后跑一次）
# 自检：结束时用 iconutil 反解 icns，核对 10 个尺寸都在
set -e
cd "${0:a:h}/.."
T=$(mktemp -d)
swift scripts/make-icon.swift $T/1024.png >/dev/null
SET=$T/AppIcon.iconset; mkdir $SET
for s in 16 32 128 256 512; do
  sips -z $s $s $T/1024.png --out $SET/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) $T/1024.png --out $SET/icon_${s}x${s}@2x.png >/dev/null
done
mkdir -p Resources
iconutil -c icns $SET -o Resources/AppIcon.icns
cp $T/1024.png Resources/AppIcon-1024.png
iconutil -c iconset Resources/AppIcon.icns -o $T/check.iconset
n=$(ls $T/check.iconset | wc -l | tr -d ' ')
[[ $n == 10 ]] && echo "OK Resources/AppIcon.icns ($n 个尺寸)" || { echo "FAIL 只有 $n 个尺寸"; exit 1; }
rm -r $T
