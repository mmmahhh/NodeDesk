#!/bin/zsh
# 打包 DMG：编 Release 版（ad-hoc 签名，未公证），输出 build/NodeDesk-<版本>.dmg
# 用法：scripts/make-dmg.sh
set -euo pipefail
cd "${0:A:h}/.."

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
version=$(awk -F'"' '/MARKETING_VERSION/ {print $2; exit}' project.yml)
# 编译和组装放在临时目录：仓库在 iCloud 同步的目录里，文件会被加上扩展属性，codesign 会拒绝
work="${TMPDIR:-/tmp}/NodeDesk-release"
derived="$work/DerivedData"
stage="$work/dmg"
mkdir -p build
dmg="$PWD/build/NodeDesk-${version}.dmg"

xcodegen -q
xcodebuild -project NodeDesk.xcodeproj -scheme NodeDesk -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$derived" CODE_SIGN_IDENTITY=- build -quiet

rm -rf "$stage" "$dmg"
mkdir -p "$stage"
cp -R "$derived/Build/Products/Release/NodeDesk.app" "$stage/"
ln -s /Applications "$stage/Applications"
codesign --verify --deep --strict "$stage/NodeDesk.app"
hdiutil create -volname "NodeDesk ${version}" -srcfolder "$stage" -ov -format UDZO "$dmg" -quiet
hdiutil verify "$dmg" -quiet
echo "$dmg"
