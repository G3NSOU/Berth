#!/bin/bash
# 组装 Berth.app（通用二进制、品牌图标、ad-hoc 签名），并出 zip 与 dmg
set -euo pipefail
cd "$(dirname "$0")/.."
VER=${VER:-1.1}
BUILD=${BUILD:-2}

build_flags=(-c release --arch arm64 --arch x86_64 -Xswiftc -file-prefix-map -Xswiftc "$PWD=.")
swift build "${build_flags[@]}"
BIN=$(swift build "${build_flags[@]}" --show-bin-path)/Berth
lipo -info "$BIN"

APP=dist/Berth.app
rm -rf dist/Berth.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Berth"
cp assets/Berth.icns "$APP/Contents/Resources/Berth.icns"
# 菜单栏那枚图形改成程序里现场矢量画（读位图实测多占 ~12MB footprint），
# dist/icon/menubarTemplate*.png 只留作网页/文档用的素材，不再进 App
cp README.md "$APP/Contents/Resources/README.md"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Berth</string>
    <key>CFBundleDisplayName</key><string>Berth</string>
    <key>CFBundleIdentifier</key><string>com.g3nsou.berth</string>
    <key>CFBundleExecutable</key><string>Berth</string>
    <key>CFBundleIconFile</key><string>Berth</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VER</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSLocalNetworkUsageDescription</key><string>发现办公室内网的 NAS，并连接你勾选的 SMB 共享。</string>
    <key>NSBonjourServices</key><array><string>_smb._tcp</string></array>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>办公室内网共享常驻工具</string>
</dict>
</plist>
PLIST

codesign --force --options runtime --timestamp=none -s - "$APP" >/dev/null 2>&1 || codesign --force -s - "$APP"
codesign -dv "$APP" 2>&1 | head -3
plutil -lint "$APP/Contents/Info.plist" >/dev/null && echo "Info.plist OK"
plutil -p "$APP/Contents/Info.plist" | grep -E "CFBundleIconFile|LSUIElement"

cd dist
rm -f "Berth-$VER.zip"
# 说明和 App 一起打包，也别让它俩走散
zip -qry "Berth-$VER.zip" Berth.app

# 2) dmg：卷宗里放 App +  Applications 软链接 + 说明，拖一下即装
STAGE=dmg-staging
rm -rf "$STAGE" "Berth-$VER.dmg"
mkdir -p "$STAGE"
cp -R Berth.app "$STAGE/Berth.app"
cp -f ../README.md "$STAGE/README.md"
ln -s /Applications "$STAGE/Applications"
# 卷宗自己的图标：Finder 认 .VolumeIcon.icns + 目录的 C 标志位
cp -f ../assets/Berth.icns "$STAGE/.VolumeIcon.icns"
SetFile -a C "$STAGE"
hdiutil create -volname "Berth $VER" -srcfolder "$STAGE" -ov -format UDZO "Berth-$VER.dmg" >/dev/null
rm -rf "$STAGE"
hdiutil imageinfo "Berth-$VER.dmg" | grep -E "^Format:|Checksum Type" | sed 's/^/  /'

echo "=== 体积 ==="
du -sh Berth.app "Berth-$VER.zip" "Berth-$VER.dmg" | sed 's/\t/  /'
lipo -info Berth.app/Contents/MacOS/Berth
