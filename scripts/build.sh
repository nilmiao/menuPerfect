#!/bin/zsh
# 用法: scripts/build.sh [--install]
#   编译 release 版并打包为 build/MenuPerfect.app；--install 时复制到 /Applications 并启动
# 签名：优先用环境变量 MP_SIGN_IDENTITY 指定的证书，其次登录钥匙串里的 "MenuPerfect Local"（重编译后辅助功能授权不失效），都没有则 ad-hoc
set -e
cd "${0:a:h}/.."
# 编译失败必须中止：否则会拿上一次留下的旧二进制打包安装，看起来像装上了新版
LOG=$(swift build -c release 2>&1) || { print -r -- "$LOG" | grep -E "error" | head -20; echo "编译失败，未安装"; exit 1; }
print -r -- "$LOG" | grep -vE "^\[|^Building|^Compiling|^Write" || true
BIN=$(swift build -c release --show-bin-path)/MenuPerfect
[[ -x $BIN ]] || { echo "编译失败"; exit 1; }
APP=build/MenuPerfect.app
rm -rf $APP && mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp $BIN $APP/Contents/MacOS/
cp "${BIN:h}/mp-drag" $APP/Contents/MacOS/
cp Resources/AppIcon.icns $APP/Contents/Resources/   # 由 scripts/make-icon.sh 生成
VER=$(date +%Y.%m.%d.%H%M)
cat > $APP/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.menuperfect</string>
<key>CFBundleName</key><string>MenuPerfect</string>
<key>CFBundleDisplayName</key><string>MenuPerfect</string>
<key>CFBundleExecutable</key><string>MenuPerfect</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>$VER</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
KC="$HOME/Library/Keychains/login.keychain-db"
IDS=$(security find-identity -p codesigning "$KC" 2>/dev/null)
SIGN=-
for name in ${MP_SIGN_IDENTITY:+"$MP_SIGN_IDENTITY"} "MenuPerfect Local"; do
  if print -r -- "$IDS" | grep -q "\"$name\""; then SIGN=$name; break; fi
done
codesign -s "$SIGN" -f --timestamp=none -i local.menuperfect.drag $APP/Contents/MacOS/mp-drag
codesign -s "$SIGN" -f --timestamp=none $APP
echo "signed with: $SIGN"
echo "built $APP ($(du -sh $APP | cut -f1))"
if [[ "$1" == "--install" ]]; then
  pkill -x MenuPerfect || true
  # 等旧进程真正退出再启动，否则 open 偶发 -600（MacBook Pro 上实测）
  for i in {1..30}; do pgrep -x MenuPerfect >/dev/null || break; sleep 0.1; done
  rm -rf /Applications/MenuPerfect.app && cp -R $APP /Applications/
  for i in 1 2 3; do open /Applications/MenuPerfect.app && { echo "installed & launched"; break; }; sleep 1; done
fi
