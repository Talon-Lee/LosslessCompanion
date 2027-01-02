#!/bin/zsh
# 程式內更新的端對端測試：另外建置一份測試用的 App，做出各種版本的安裝檔，實際下載、替換、重新打開。
# 測試用的 App 有自己的 bundle ID、暫存的家目錄，而且是預覽模式，碰不到 Music、DAC、音樂庫與 dist/。
#
# 用法：Tools/update-test.sh [項目…]   不寫就跑 default 那一組；all 再加上 stress、applications、github
#       Tools/update-test.sh list      列出所有項目
# 環境變數：
#   APP      已經建好的測試用 App，不指定就自己建置（沿用 DERIVED 的增量建置）
#   DERIVED  DerivedData 的位置，預設 /tmp/lc-dd-update-e2e
#   ROUNDS   stress 連續更新幾次，預設 20
#   SUFFIX   加在 bundle ID 後面。同時跑好幾份時各給一個，偏好設定才不會互相影響
#   KEEP=1   留下暫存資料夾（失敗時一定會留下）
# 做好的安裝檔與簽好的 App 留在 DERIVED/UpdateTest，App 沒有重新建置就重複使用。
# macOS 第一次打開新程式時由 syspolicyd 檢查，一次塞給它太多會停不下來，之後什麼新程式都打不開。
# 所以項目依序執行，每項之後看它的 CPU，降不下來就停止測試。
set -uo pipefail
setopt null_glob
export COPYFILE_DISABLE=1
zmodload zsh/datetime
repo=${0:A:h:h}
identifier=com.talonlee.LosslessCompanionHog.UpdateTest${SUFFIX:-}
derived=${DERIVED:-/tmp/lc-dd-update-e2e}
certificate=$(sed -n 's/.*static let certificates = \["\([0-9A-F]*\)".*/\1/p' $repo/LosslessCompanion/Update/UpdateVerifier.swift)
entitlements=$repo/Support/LosslessCompanion.entitlements
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

default=(basic mash cancel twocopies window menu othersheet quitmidway
  digest truncated oversized tampered adhoc othercert otherid wrongversion older newersystem
  badfeed offline cutoff ratelimited toomany notfound
  crash late killbefore killafter stays reopened linger holdsoutput hang
  diskfull noswap hfs readonlydisk readonlyfolder installerdmg)
extra=(stress applications github)
if [[ ${1:-} == list ]]; then print -l $default $extra; exit; fi
scenarios=(${@:-$default}); [[ ${1:-} == all ]] && scenarios=($default $extra)
for name in $scenarios; do (( ${default[(Ie)$name]} + ${extra[(Ie)$name]} )) || { echo "沒有這個項目：$name"; exit 2; }; done

work=$(mktemp -d /tmp/lc-update-test.XXXXXX); work=${work:A}
mkdir -p $work/{pkg,home,apps,disks}
log=$work/log
failed=() passed=0 server=

# ---- 收拾：只停掉從這次的暫存資料夾執行的程序 ----

# 系統給的路徑有時是 /tmp、有時是 /private/tmp，所以只看後半段
programs() { LC_ALL=en_US.UTF-8 ps -axwwo pid=,comm= | P="$1" awk '{ pid = $1; sub(/^ *[0-9]+ /, "") } index($0, ENVIRON["P"]) { print pid }' }
ours() { programs "/$work:t/"; programs "/Applications/LosslessCompanion Update Test$$/" }
stop_apps() {
  local pids=($(ours)); (( $#pids )) && kill $pids 2>/dev/null
  repeat 50 { [[ -z $(ours) ]] && return; sleep 0.1 }
  pids=($(ours)); (( $#pids )) && kill -9 $pids 2>/dev/null
}
# 先好好卸載，不行才強制：系統可能還在檢查剛從上面執行過的 App
eject() {
  local disk; for disk in $work/disks/*(/); do
    repeat 10 { hdiutil detach -quiet $disk 2>/dev/null && break; sleep 0.5 }
    hdiutil detach -quiet -force $disk 2>/dev/null; rmdir $disk 2>/dev/null
  done
}
unregister() { local app; for app in "$@"; do $lsregister -u $app 2>/dev/null; done }
finish() {
  stop_apps
  [[ -n $server ]] && kill $server 2>/dev/null
  eject
  unregister $work/apps/**/*.app(/) $work/pkg/**/*.app(/)
  rm -rf "/Applications/LosslessCompanion Update Test$$"
  defaults delete $identifier 2>/dev/null
  if (( $#failed )) || [[ -n ${KEEP:-} ]]; then echo "暫存資料夾留在 $work"; else rm -rf $work; fi
}
trap finish EXIT
trap 'exit 130' INT TERM

# ---- 做出各種版本的 App 與安裝檔 ----

if [[ -z ${APP:-} ]]; then
  echo "建置測試用的 App…"
  # 用 Release 的最佳化，只打開 DEBUG 才有的測試入口。一般的 Debug 組建會記下原始碼的路徑，Installer/build.sh 不收
  xcodebuild -project $repo/LosslessCompanion.xcodeproj -scheme LosslessCompanion -configuration Release -derivedDataPath $derived \
    -destination 'generic/platform=macOS' ONLY_ACTIVE_ARCH=NO SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG \
    PRODUCT_BUNDLE_IDENTIFIER=com.talonlee.LosslessCompanionHog.UpdateTest build > $work/build.log 2>&1 \
    || { grep -E 'error:|BUILD' $work/build.log; failed=(build); exit 1; }
  APP=$derived/Build/Products/Release/LosslessCompanion.app
fi
# 改了下面做 App 或安裝檔的方法時，要先刪掉這個資料夾
cache=$derived/UpdateTest/$(cat $APP/Contents/MacOS/LosslessCompanion $APP/Contents/Info.plist | shasum | cut -c1-12)${SUFFIX:-}
if [[ ! -d $cache ]]; then
  rm -rf $derived/UpdateTest; mkdir -p $cache/{dmg,signed}
  # 安裝檔小一點，壓力測試才跑得快；Installer/build.sh 那一項用完整的
  ditto --norsrc --noextattr $APP $cache/universal.bundle
  strip -S $cache/universal.bundle/Contents/MacOS/LosslessCompanion 2>/dev/null
  ditto $cache/universal.bundle $cache/base.bundle
  lipo $cache/base.bundle/Contents/MacOS/LosslessCompanion -thin $(uname -m) -output $work/thin 2>/dev/null \
    && mv $work/thin $cache/base.bundle/Contents/MacOS/LosslessCompanion
fi

sign() {  # bundle 憑證
  if [[ $2 == other ]]; then
    # 另一張自己做的憑證，放在隔離的家目錄裡的鑰匙圈，不動使用者的鑰匙圈清單
    local home=$work/signer keychain=$work/signer/Library/Keychains/test.keychain-db
    if [[ ! -f $keychain ]]; then
      mkdir -p $home/Library/{Keychains,Preferences}
      /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=LC Update Test Other" -addext extendedKeyUsage=critical,codeSigning \
        -addext keyUsage=critical,digitalSignature -keyout $home/key -out $home/crt 2>/dev/null
      /usr/bin/openssl pkcs12 -export -inkey $home/key -in $home/crt -out $home/other.p12 -passout pass:test
      HOME=$home CFFIXED_USER_HOME=$home security create-keychain -p test $keychain
      HOME=$home CFFIXED_USER_HOME=$home security import $home/other.p12 -f pkcs12 -k $keychain -P test -T /usr/bin/codesign >/dev/null
      HOME=$home CFFIXED_USER_HOME=$home security set-key-partition-list -S apple-tool:,apple: -s -k test $keychain >/dev/null 2>&1
      HOME=$home CFFIXED_USER_HOME=$home security list-keychains -d user -s $keychain
    fi
    local hash=$(/usr/bin/openssl x509 -in $home/crt -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
    HOME=$home CFFIXED_USER_HOME=$home security unlock-keychain -p test $keychain
    HOME=$home CFFIXED_USER_HOME=$home codesign --force --options runtime --timestamp=none --entitlements $entitlements --keychain $keychain -s $hash $1 2>/dev/null
  else
    codesign --force --options runtime --timestamp=none --entitlements $entitlements -s $2 $1 2>/dev/null
  fi || { echo "簽署失敗：$1"; exit 1; }
}

make_app() {  # 位置 版本 [憑證] [bundle ID] [最低系統]
  local signed=$cache/signed/${(j:_:)@[2,-1]}${BASE:-}.bundle
  if [[ ! -d $signed ]]; then
    local draft=$work/draft.bundle plist=$work/draft.bundle/Contents/Info.plist
    rm -rf $draft; ditto $cache/${BASE:-base}.bundle $draft
    plutil -replace CFBundleShortVersionString -string $2 $plist
    plutil -replace CFBundleIdentifier -string ${4:-$identifier} $plist
    plutil -replace NSAppTransportSecurity -json '{"NSAllowsArbitraryLoads":true}' $plist
    [[ -n ${5:-} ]] && plutil -replace LSMinimumSystemVersion -string $5 $plist
    sign $draft ${3:-$certificate}
    mv $draft $signed
  fi
  mkdir -p $1:h; rm -rf $1; ditto $signed $1
}

make_dmg() {  # 名稱 版本 [憑證] [bundle ID] [最低系統]；內容的排列和 Installer/build.sh 相同
  local name=$1 dir=$work/pkg/$1; shift
  [[ -f $cache/dmg/$name.dmg ]] && return
  make_app $dir/app/LosslessCompanion.app "$@"
  [[ -n ${TAMPER:-} ]] && printf X | dd of=$dir/app/LosslessCompanion.app/Contents/Resources/AppIcon.icns bs=1 seek=4000 conv=notrunc 2>/dev/null
  mkdir -p $dir/dmg
  pkgbuild --root $dir/app --identifier lc.update.test --version 1 --install-location /Applications $dir/app.pkg >/dev/null 2>&1
  productbuild --package $dir/app.pkg $dir/dmg/LosslessCompanion.pkg >/dev/null 2>&1
  hdiutil create -quiet -volname "LosslessCompanion $name" -srcfolder $dir/dmg -format UDZO -ov $cache/dmg/$name.dmg || { echo "做不出 $name.dmg"; exit 1; }
  unregister $dir/app/LosslessCompanion.app
  rm -rf $dir
}

# 假的 release 清單。每一版寫成 版本=dmg名稱，可以加 ,nodigest ,baddigest ,bigger ,smaller ,http ,slow ,cut
make_feed() {
  python3 -I - $cache ${port:-0} "$@" > $work/feed.json <<'P'
import hashlib, json, pathlib, sys, urllib.parse
cache, port = pathlib.Path(sys.argv[1]), sys.argv[2]
releases = []
for item in sys.argv[3:]:
    (version, name), *options = [item.split(",")[0].split("=")] + item.split(",")[1:]
    data = (cache / "dmg" / f"{name}.dmg").read_bytes()
    size, digest = len(data), hashlib.sha256(data).hexdigest()
    if "baddigest" in options: digest = "0" * 64
    if "bigger" in options: size += 1000
    if "smaller" in options: size -= 1000
    path = urllib.parse.quote(str(cache / "dmg" / f"{name}.dmg"))
    mode = next((o for o in options if o in ("http", "slow", "cut", "closed")), None)
    url = {None: "file://" + path, "closed": "http://127.0.0.1:9" + path}.get(mode, f"http://127.0.0.1:{port}/{mode}{path}")
    asset = {"name": f"LosslessCompanion-{version}.dmg", "state": "uploaded", "size": size, "browser_download_url": url}
    if "nodigest" not in options: asset["digest"] = "sha256:" + digest
    releases.append({"tag_name": f"mac-v{version}", "draft": False, "prerelease": False, "body": "### What's new\n\n- Test",
                     "html_url": f"https://github.com/example/releases/tag/mac-v{version}", "assets": [asset]})
json.dump(releases, sys.stdout)
P
}
feed=file://$work/feed.json

# 連線相關的項目用的本機伺服器：慢慢送、送一半就斷、回應 403／429
start_server() {
  [[ -n $server ]] && return
  python3 -I - $work > $work/port 2>/dev/null <<'P' &
import http.server, pathlib, sys, time, urllib.parse
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        kind, _, rest = self.path.lstrip("/").partition("/")
        if kind.isdigit():
            self.send_response(int(kind)); self.end_headers(); return
        data = pathlib.Path("/" + urllib.parse.unquote(rest)).read_bytes()
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers()
        step = max(1, len(data) // 100)
        for index in range(0, len(data), step):
            if kind == "cut" and index > len(data) // 2: self.connection.close(); return
            try: self.wfile.write(data[index:index + step])
            except OSError: return
            if kind == "slow": time.sleep(0.05)
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
P
  server=$!
  repeat 50 { [[ -s $work/port ]] && break; sleep 0.1 }
  port=$(<$work/port)
}

# ---- 執行與檢查 ----

launch() {  # App 動作 [故意出的錯]
  open -n -g --env CFFIXED_USER_HOME=$work/home --env LC_PREVIEW=home --env LC_PREVIEW_ROOT=1 --env LC_UPDATE_FEED=$feed \
    --env LC_UPDATE_LOG=$log --env LC_UPDATE_RUN="$2" --env LC_UPDATE_FAULT="${3:-}" $1
}
version_of() { plutil -extract CFBundleShortVersionString raw $1/Contents/Info.plist 2>/dev/null }
fingerprint() { (cd $1 && find . -type f -print0 | sort -z | xargs -0 shasum | shasum) }
running() { programs "${1#/private}/Contents/MacOS/LosslessCompanion" }
note() { problems+=("$*") }

expect() {  # 秒數 內容（正規表示式）
  # 新做出來的 App 第一次打開時系統要先掃描，電腦忙的時候可能要一分鐘
  local end=$(( EPOCHREALTIME + $1 * ${PATIENCE:-3} ))
  while (( EPOCHREALTIME < end )); do
    grep -qE -- "$2" $log 2>/dev/null && return 0
    # 已經失敗了就不用等到時間到
    grep -qE 'install ended failed|showing failure|restore failed|helper refused' $log 2>/dev/null && { sleep 0.5; grep -qE -- "$2" $log && return 0; break }
    sleep 0.05
  done
  note "沒有看到「$2」，最後是「$(tail -1 $log)」"; return 1
}
gone() {  # 路徑，秒數
  local end=$(( EPOCHREALTIME + ${2:-5} ))
  while (( EPOCHREALTIME < end )); do [[ -e $1 ]] || return 0; sleep 0.05; done
  return 1
}
# 換完之後應該是哪一版、還在不在執行、有沒有留下東西
verify() {  # App 版本 [running|stopped]
  local app=$1 staging mount count
  [[ $(version_of $app) == $2 ]] || note "磁碟上是 v$(version_of $app)，應該是 v$2"
  codesign --verify --strict --deep $app 2>/dev/null || note "簽章壞了"
  # 帶著隔離標記的話，macOS 會說無法驗證開發者而不讓它打開
  xattr -r $app 2>/dev/null | grep -q com.apple.quarantine && note "新版帶著隔離標記"
  count=$(running $app | wc -l | tr -d ' ')
  [[ $count == ${${3:-running}/running/1} || ( ${3:-} == stopped && $count == 0 ) ]] || note "有 $count 個程序在執行"
  for staging in ${(f)"$(sed -n 's/^[0-9]* v[0-9.]* staging //p' $log)"}; do
    gone $staging || note "暫存資料夾還在：$staging"
    gone $staging:h 1 || note "系統給的資料夾還在：$staging:h"
    mount=$(getconf DARWIN_USER_TEMP_DIR)$staging:t
    gone $mount 1 || note "掛載點還在：$mount"
    hdiutil info | grep -q $staging:t && note "安裝檔還掛載著"
  done
  gone $work/home/Library/Application\ Support/LosslessCompanionHog/Update || note "更新紀錄還在"
  [[ $(ls -A $app:h) == $app:t ]] || note "App 旁邊多了東西：$(ls -A $app:h | tr '\n' ' ')"
  [[ $(cat $work/home/Library/Application\ Support/LosslessCompanionHog/mine.json) == keep ]] || note "使用者資料被動過"
}
# 新版沒有裝上去：舊版一個位元組都沒有變
unchanged() { [[ $(fingerprint $1) == $before ]] || note "舊版被改動了" }

install_old() {  # [資料夾] [版本]
  app=${1:-$work/apps/測試 App 資料夾 (A&B)}/LosslessCompanion.app
  make_app $app ${2:-0.4}
  before=$(fingerprint $app)
}
count() { grep -cE -- "$1" $log }

# 被拒絕的安裝檔：顯示對應的原因，舊版沒有動過、還在執行
refuses() {  # 原因 feed項目…
  install_old; make_feed "${@:2}"; launch $app install
  expect 40 "v0.4 install ended failed\(.*\.$1\)" && verify $app 0.4 && unchanged $app
}
# 新版換上去之後打不開：換回舊版並說明
restores() {  # 故意出的錯 原因
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app install $1
  expect 60 "v0.4 showing failure $2" && verify $app 0.4 && unchanged $app
}

run_basic() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app install; expect 60 "v0.5 settled" && verify $app 0.5
  # Launch Services 多登記一份的話，Dock 的圖示會認錯
  $lsregister -dump | grep -q "path:.*$(sed -n 's/.* staging //p' $log | head -1)" && note "暫存的 App 被登記了"
}
run_mash() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app mash; expect 60 "v0.5 settled" && verify $app 0.5
  [[ $(count ' install 0.5') == 1 && $(count ' quitting') == 1 ]] || note "開始了 $(count ' install 0.5') 次、結束了 $(count ' quitting') 次，都應該是 1"
}
run_cancel() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app cancel; expect 90 "v0.5 settled" && verify $app 0.5
  # 電腦快的時候，後面幾輪還沒按取消就已經要重新打開了，那時不能再取消。所以開始了幾次，除了最後裝好的那次都要取消乾淨
  local started=$(count ' install 0.5') cancelled=$(count 'cancelled phase=idle journal=false')
  (( cancelled >= 3 && cancelled == started - 1 )) || note "開始了 $started 次，取消了 $cancelled 次"
}
# 下載到一半 App 就不見了：下次打開清掉暫存，再更新一次會成功
run_quitmidway() {
  start_server; make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5,slow; launch $app install
  expect 30 " staging " || return; sleep 1.5; stop_apps
  unchanged $app
  [[ -e $(sed -n 's/.* staging //p' $log) ]] || note "沒有在下載途中停掉"
  launch $app ""; expect 30 "found journal preparing" && sleep 1 && verify $app 0.4 && unchanged $app
  stop_apps; make_feed 0.5=0.5; launch $app install; expect 60 "v0.5 settled" && verify $app 0.5
}

run_digest() { make_dmg 0.5 0.5; refuses damaged 0.5=0.5,baddigest }
run_truncated() { make_dmg 0.5 0.5; refuses damaged 0.5=0.5,bigger }
run_oversized() { make_dmg 0.5 0.5; refuses damaged 0.5=0.5,smaller }
# 雜湊對得上（或沒有雜湊），但簽好之後內容被改過
run_tampered() { TAMPER=1 make_dmg tampered 0.5; refuses damaged 0.5=tampered,nodigest }
run_adhoc() { make_dmg adhoc 0.5 -; refuses untrusted 0.5=adhoc }
run_othercert() { make_dmg othercert 0.5 other; refuses untrusted 0.5=othercert }
run_otherid() { make_dmg otherid 0.5 $certificate com.example.Other; refuses untrusted 0.5=otherid }
run_wrongversion() { make_dmg 0.6 0.6; refuses wrongVersion 0.5=0.6 }
run_older() { make_dmg 0.3 0.3; refuses wrongVersion 0.5=0.3 }
run_newersystem() { make_dmg newersystem 0.5 $certificate $identifier 99.0; refuses needsNewerSystem 0.5=newersystem }

checks() {  # 預期的狀態
  launch $app check; expect 50 "result phase=.*$1" && verify $app 0.4 && unchanged $app
}
run_badfeed() { install_old; echo '{"message": "not a list"' > $work/feed.json; checks unreachable }
run_offline() { install_old; feed=http://127.0.0.1:9/feed checks unreachable }
run_ratelimited() { start_server; install_old; feed=http://127.0.0.1:$port/403/ checks rateLimited }
run_toomany() { start_server; install_old; feed=http://127.0.0.1:$port/429/ checks rateLimited }
run_notfound() { start_server; make_dmg 0.5 0.5; refuses network 0.5=0.5,closed }
run_cutoff() {
  start_server; make_dmg 0.5 0.5; refuses network 0.5=0.5,cut
  # 連線恢復後重試
  stop_apps; : > $log; make_feed 0.5=0.5,http; launch $app install; expect 60 "v0.5 settled" && verify $app 0.5
}

run_crash() { restores crash@0.5 crashed }
run_late() { restores late@0.5 crashed }
# App 沒有結束：什麼都不替換，留在原來的程序裡說明
run_stays() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app install stay,quit=2
  expect 40 "v0.4 install ended failed\(.*appDidNotQuit\)" && verify $app 0.4 && unchanged $app
}
# 別的資料夾還有一份同樣的 App 在執行：要打開換好的這一份，另一份不受影響
run_twocopies() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5
  local other=$work/apps/另一份/LosslessCompanion.app; mkdir -p $other:h; cp -Rc $app $other
  launch $other ""; expect 40 "v0.4 result" || return
  local pid=$(running $other); launch $app install
  expect 40 "v0.5 settled" && verify $app 0.5
  [[ -n $pid && $(running $other) == $pid ]] || note "另一份被關掉或重開了"
}
# 重新打開後主視窗要在；還原後要看得到原因。這一項會有視窗來到最前面幾秒
run_window() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app install front
  expect 40 "v0.5 reopened windows=1 sheets=0" && expect 10 "v0.5 settled" && verify $app 0.5
  stop_apps; : > $log; install_old; launch $app install front,crash@0.5
  expect 60 "v0.4 showing failure crashed" && sleep 4 && expect 1 "v0.4 reopened windows=1 sheets=1" && verify $app 0.4
}
# 主視窗關掉之後按選單的「檢查更新…」：只重新開一個主視窗，更新視窗要放得上去
run_menu() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app menu
  expect 40 "reopened windows=" || return
  (( $(count 'closed windows=0') && $(count 'enabled=true') )) || note "主視窗沒關掉，或選單按不到"
  expect 1 "reopened windows=1 sheets=1" && verify $app 0.4
}
# 已經有別的對話框：更新視窗等它關掉才出現；安裝時對話框還開著也要能結束
run_othersheet() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app othersheet
  expect 60 "v0.5 settled" && verify $app 0.5
  (( $(count 'other first=true') )) || note "沒有先留著原本的對話框"
  (( $(count 'update next=true window=true') )) || note "關掉對話框後沒有出現更新視窗"
}
# 輔助程序正要替換時，使用者自己又打開了 App：不能在它執行時換掉
run_reopened() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app install beforeswap=8
  expect 60 "paused beforeswap" || return; launch $app ""
  expect 40 "v0.4 showing failure interrupted" && verify $app 0.4 && unchanged $app
  (( $(count 'helper restoring') )) && note "換過又換回來"
}
# 替換前後輔助程序被殺掉，使用者自己再打開 App
run_killbefore() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app install beforeswap=20
  expect 60 "paused beforeswap" || return; stop_apps; unchanged $app
  launch $app ""; expect 30 "v0.4 showing failure interrupted" && verify $app 0.4 && unchanged $app
}
run_killafter() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app install afterswap=20
  expect 60 "paused afterswap" || return; stop_apps
  launch $app ""; expect 30 "v0.5 settled" && verify $app 0.5
}
# DAC 的輔助程序晚幾秒才結束：等它；一直不結束：放棄並重新打開舊版
run_linger() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; local begin=$EPOCHREALTIME; launch $app install linger=6
  expect 60 "v0.5 settled" && verify $app 0.5
}
run_holdsoutput() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app install linger=30
  expect 60 "helper abandoned outputStillInUse"; stop_apps
  launch $app ""; expect 30 "v0.4 showing failure outputStillInUse" && verify $app 0.4 && unchanged $app
}
# 新版沒有回報但程序還在：當作成功，不能在使用者用到一半時換回去
run_hang() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app install hang@0.5
  expect 120 "helper finished"
  [[ $(version_of $app) == 0.5 && -n $(running $app) ]] || note "新版沒有留著"
  stop_apps; launch $app ""; expect 30 "v0.5 settled" && verify $app 0.5
}

disk() {  # 名稱 大小 格式；設定 volume
  volume=$work/disks/$1; mkdir -p $volume
  hdiutil create -quiet -size $2 -fs $3 -volname lc-$1 $work/$1.dmg && hdiutil attach -quiet -nobrowse -mountpoint $volume $work/$1.dmg || note "做不出磁碟映像"
}
# 先通過剩餘空間的檢查一次，再跳過檢查讓它真的寫到滿
run_diskfull() {
  make_dmg 0.5 0.5
  local size=$(du -sm $cache/base.bundle | cut -f1); disk small $(( size + 20 ))m APFS
  install_old $volume/App; make_feed 0.5=0.5
  launch $app install; expect 40 "install ended failed\(.*noSpace\)" && verify $app 0.4 && unchanged $app
  stop_apps; : > $log
  mkfile -n 1m /dev/null 2>/dev/null; dd if=/dev/zero of=$volume/filler bs=1m count=$(( $(df -m $volume | awk 'END{print $4}') - 6 )) 2>/dev/null
  launch $app install nospacecheck; expect 40 "install ended failed\(.*noSpace\)" && verify $app 0.4 && unchanged $app
}
run_noswap() { make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; launch $app install noswap; expect 60 "v0.5 settled" && verify $app 0.5 }
run_hfs() {
  make_dmg 0.5 0.5; disk hfs 400m HFS+; install_old $volume/App; make_feed 0.5=0.5
  launch $app install; expect 60 "v0.5 settled" && verify $app 0.5
  stop_apps; : > $log; install_old $volume/App; launch $app install crash@0.5; expect 60 "v0.4 showing failure crashed" && verify $app 0.4 && unchanged $app
}
# 不能在原地更新的位置：不下載，改成「下載安裝檔」
run_readonlydisk() {
  make_dmg 0.5 0.5; make_feed 0.5=0.5; mkdir -p $work/source $work/disks/readonly; make_app $work/source/App/LosslessCompanion.app 0.4
  hdiutil create -quiet -srcfolder $work/source -volname lc-readonly -format UDZO $work/readonly.dmg
  hdiutil attach -quiet -nobrowse -readonly -mountpoint $work/disks/readonly $work/readonly.dmg; rm -rf $work/source
  app=$work/disks/readonly/App/LosslessCompanion.app; before=$(fingerprint $app)
  launch $app install; expect 30 "result phase=idle available=0.5 window=true installer=readOnlyFolder" && unchanged $app
  (( $(count ' install 0.5') )) && note "不應該開始更新"
}
run_readonlyfolder() {
  make_dmg 0.5 0.5; install_old; make_feed 0.5=0.5; chmod 555 $app:h
  launch $app install; expect 30 "installer=readOnlyFolder" && verify $app 0.4 && unchanged $app
  (( $(count ' install 0.5') )) && note "不應該開始更新"
  chmod 755 $app:h
}

# 真的用 Installer/build.sh 做出來的安裝檔
run_installerdmg() {
  BASE=universal make_app $work/pkg/real/LosslessCompanion.app 0.5
  $repo/Installer/build.sh $work/pkg/real/LosslessCompanion.app $work/pkg/out > $work/installer.log 2>&1 || { note "Installer/build.sh 失敗：$(tail -2 $work/installer.log)"; return }
  mv $work/pkg/out/LosslessCompanion-0.5.dmg $cache/dmg/real.dmg; rm -rf $work/pkg/{real,out}
  install_old; make_feed 0.5=real; launch $app install; expect 60 "v0.5 settled" && verify $app 0.5
}

# 連續更新：每一輪都是上一輪裝好的那一版去更新下一版
run_stress() {
  local rounds=${ROUNDS:-20} index version worst=0 begin took
  for (( index = 1; index <= rounds; index++ )); do make_dmg 1.$index 1.$index; done
  install_old "" 1.0
  for (( index = 1; index <= rounds; index++ )); do
    : > $log; make_feed 1.$index=1.$index; begin=$EPOCHREALTIME
    launch $app install; expect 60 "v1.$index settled" || break
    took=$(( EPOCHREALTIME - begin )); (( took > worst )) && worst=$took
    verify $app 1.$index; policy_calms || note "syspolicyd 停不下來"; (( $#problems )) && { note "第 $index 輪"; break }
    stop_apps
  done
  detail=$(printf '%d／%d 輪，最慢一輪 %.1f 秒' $(( index - 1 )) $rounds $worst)
}
run_applications() {
  make_dmg 0.5 0.5; make_feed 0.5=0.5; install_old "/Applications/LosslessCompanion Update Test$$"
  launch $app install; expect 60 "v0.5 settled" && verify $app 0.5
  stop_apps; unregister $app; rm -rf $app:h
}
# 真的問一次 GitHub，只讀取。bundle ID 不同（v0.3 還是 ad-hoc 簽章），所以找得到、下載得到，但要被拒絕
run_github() {
  feed="https://api.github.com/repos/Talon-Lee/LosslessCompanion/releases?per_page=100"
  install_old "" 0.2; launch $app install
  expect 120 "v0.2 install ended failed\(.*untrusted\)" && verify $app 0.2 && unchanged $app
  local found=$(sed -n 's/.* install \([0-9.]*\)$/\1/p' $log); detail="找到 v$found"
  [[ -n $found ]] || return
  stop_apps; : > $log; install_old "" $found; launch $app check; expect 60 "result phase=upToDate" && verify $app $found
  feed=file://$work/feed.json
}

# 系統檢查新程式的程序：用掉的秒數，以及現在是不是忙不完
policy_time() { ps -axo time=,comm= | awk '$2 ~ /\/syspolicyd$/ { split($1, t, ":"); print int(t[1] * 60 + t[2]) }' }
policy_calms() {
  repeat 24 { (( $(ps -axo %cpu=,comm= | awk '$2 ~ /\/syspolicyd$/ { print int($1) }') < 60 )) && return 0; sleep 2.5 }
  return 1
}

mkdir -p $work/home/Library/Application\ Support/LosslessCompanionHog
policy_start=$(policy_time)
print -n keep > $work/home/Library/Application\ Support/LosslessCompanionHog/mine.json
for name in $scenarios; do
  policy_calms || { echo "syspolicyd 忙了一分鐘都沒有停，不再繼續。它沒有恢復的話：sudo killall syspolicyd"; failed+=(syspolicyd); break }
  problems=() detail= begin=$EPOCHREALTIME policy=$(policy_time)
  : > $log; defaults delete $identifier 2>/dev/null; rm -rf $work/home/Library/Application\ Support/LosslessCompanionHog/Update
  run_$name
  # 更新視窗自己會擋下結束的要求，沒有開著就等於沒測到
  (( $(count 'quitting sheet=false') )) && note "結束 App 時更新視窗沒有開著"
  cp $log $work/$name.log; stop_apps
  # 這一項自己的 App 用完就收掉
  unregister $work/{apps,disks}/**/*.app(/); eject; rm -rf $work/apps/*
  local_time=$(printf '%.1f' $(( EPOCHREALTIME - begin )))
  if (( $#problems )); then failed+=($name); echo "✗ $name（${local_time} 秒，syspolicyd $(( $(policy_time) - policy )) 秒）$detail"; printf '    %s\n' $problems; echo "    紀錄：$work/$name.log"
  else (( passed++ )); echo "✓ $name（${local_time} 秒，syspolicyd $(( $(policy_time) - policy )) 秒）$detail"; fi
done
echo; echo "通過 $passed，失敗 $#failed${failed:+：$failed}。syspolicyd 一共用了 $(( $(policy_time) - policy_start )) 秒"
exit $(( $#failed > 0 ))
