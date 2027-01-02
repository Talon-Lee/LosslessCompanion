#!/bin/zsh
# 做出安裝檔：dmg 裡一個 pkg，裝 App，並可勾選 Bridge 虛擬裝置。只產生檔案，不會安裝任何東西。
# 用法：Installer/build.sh <Release 版的 LosslessCompanion.app> <輸出資料夾>
# App 一律用本機的「LosslessCompanion Local Signing」簽，舊版才肯在程式內更新到這一版，權限也才會留著。
# SIGN_IDENTITY=- 改成 ad-hoc，只能自己試裝用，不能發佈。Bridge 一律 ad-hoc，和 Driver/build.sh 相同
set -euo pipefail
export COPYFILE_DISABLE=1
here=${0:A:h}; repo=${here:h}
app=${1:?需要 App 的路徑}; out=${2:?需要輸出資料夾}
[[ -d $app/Contents/MacOS ]] || { echo "找不到 App：$app"; exit 1; }
for arch in arm64 x86_64; do lipo $app/Contents/MacOS/LosslessCompanion -verify_arch $arch || { echo "App 缺少 $arch"; exit 1; }; done
version=$(plutil -extract CFBundleShortVersionString raw $app/Contents/Info.plist)
identifier=$(plutil -extract CFBundleIdentifier raw $app/Contents/Info.plist)
# 和 App 裡 UpdateVerifier 認得的是同一張，只寫在那裡
sources=$repo/LosslessCompanion/Update
certificate=$(sed -n 's/.*static let certificates = \["\([0-9A-F]*\)".*/\1/p' $sources/UpdateVerifier.swift)
identity=${SIGN_IDENTITY:-$certificate}
[[ -n $identity ]] || { echo "UpdateVerifier.swift 裡找不到簽署憑證"; exit 1; }
if [[ $identity != - ]] && ! security find-identity -p codesigning | grep -qi $identity; then
  echo "鑰匙圈裡沒有簽署憑證 $identity。只是要試裝的話，用 SIGN_IDENTITY=-"; exit 1
fi
work=$(mktemp -d); trap 'rm -rf $work' EXIT
mkdir -p $out $work/{app,driver,packages,dmg/Licenses}

# App：用專案的授權檔重新簽署，不帶 Xcode 建置時加上的 get-task-allow
ditto --norsrc --noextattr $app $work/app/LosslessCompanion.app
# 除錯符號裡有這台電腦的原始碼路徑
strip -S $work/app/LosslessCompanion.app/Contents/MacOS/LosslessCompanion 2>/dev/null
codesign --force --options runtime --timestamp=none --entitlements $repo/Support/LosslessCompanion.entitlements \
  -s $identity $work/app/LosslessCompanion.app

# Bridge：授權文字放進 bundle 裡，之後再簽
$repo/Driver/build.sh
ditto --norsrc --noextattr $repo/Driver/build/LosslessCompanionBridge.driver $work/driver/LosslessCompanionBridge.driver
mkdir -p $work/driver/LosslessCompanionBridge.driver/Contents/Resources
sed "s/@VERSION@/$version/g" $here/NOTICE.txt > $work/NOTICE.txt
cp $repo/Driver/LICENSE-BlackHole $work/NOTICE.txt $work/driver/LosslessCompanionBridge.driver/Contents/Resources/
codesign --force --sign - --timestamp=none $work/driver/LosslessCompanionBridge.driver

if LC_ALL=C grep -rqaF /Users/ $work/app $work/driver; then echo "檔案裡有個人路徑，停止"; exit 1; fi

# 固定裝在指定位置：預設的「可搬移」會去覆蓋別處同一個 bundle ID 的 App
package() {  # 名稱 識別碼 安裝位置 其他參數
  local name=$1 id=$2 location=$3; shift 3
  pkgbuild --analyze --root $work/$name $work/$name.plist >/dev/null
  plutil -replace 0.BundleIsRelocatable -bool NO $work/$name.plist
  plutil -replace 0.BundleIsVersionChecked -bool NO $work/$name.plist
  pkgbuild --root $work/$name --component-plist $work/$name.plist --identifier $id --version $version \
    --install-location $location --ownership recommended "$@" $work/packages/$name.pkg
}
package app com.talonlee.LosslessCompanionHog.pkg.app /Applications --scripts $here/scripts-app
package driver com.talonlee.LosslessCompanionHog.pkg.bridge /Library/Audio/Plug-Ins/HAL --scripts $here/scripts

sed "s/@VERSION@/$version/g" $here/distribution.xml > $work/distribution.xml
productbuild --distribution $work/distribution.xml --package-path $work/packages --resources $here/resources \
  $work/dmg/LosslessCompanion.pkg
cp $here/README.txt $work/dmg/README.txt
cp $repo/LICENSE $work/dmg/Licenses/LICENSE.txt
cp $repo/Driver/LICENSE-BlackHole $work/dmg/Licenses/LICENSE-BlackHole.txt
cp $work/NOTICE.txt $work/dmg/Licenses/NOTICE.txt
dmg=$out/LosslessCompanion-$version${SUFFIX:-}.dmg
hdiutil create -volname "LosslessCompanion $version" -srcfolder $work/dmg -format UDZO -ov $dmg >/dev/null
shasum -a 256 $dmg

# 用 App 更新自己時的同一份程式，從做好的 dmg 走一遍：取出、檢查簽章與版本
if [[ $identity == - ]]; then
  echo "注意：這一版是 ad-hoc 簽章，不能用於程式內更新，不要發佈"
else
  swiftc -parse-as-library -enable-bare-slash-regex -o $work/check $here/check.swift \
    $sources/{AppVersion,UpdateFeed,UpdateFailure,UpdateVerifier,UpdateJournal,UpdatePackage}.swift
  $work/check $dmg $identifier $version || { rm -f $dmg; echo "沒有通過檢查，已刪除 $dmg"; exit 1; }
fi
