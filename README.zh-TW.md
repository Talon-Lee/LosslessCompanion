# LosslessCompanion

[English](README.md) | **繁體中文**

![LosslessCompanion](docs/images/splash.png)

LosslessCompanion 是 macOS 上 Apple Music 的伴生播放器。它把你的 Apple Music 播放列表和硬碟上的無損音檔放在同一個介面裡：

- **有本地檔案的歌**：以 Bit-Perfect 獨佔模式直接送到 DAC，每首播完都比對 MD5。
- **只有串流的歌**：交給在背景執行的 Apple Music 播放，DAC 的取樣率會自動跟著每首歌切換。
- **Hog 模式**：Apple Music 的串流也能送進獨佔的 DAC。實測整首歌和本地 FLAC 逐樣本相同（Music 開頭的淡入除外）。
- **自動配對**：依歌名、歌手、專輯與長度，替 Apple Music 的歌找出硬碟上的無損檔案。沒把握的不配，也可以自己挑檔案。
- **完整的專輯頁**：Apple Music 只收了專輯的一部分時，和硬碟上的歌合成一整張，只有本地檔案的歌標示「僅本地」。
- **直接在 Apple Music 播的歌**：播放列也會顯示歌名、封面、進度與規格。
- **自動更新**：有新版時，側欄會出現小標籤，按一下就能下載、換成新版並重新打開。
- **收件匣**：把新歌丟進音樂資料夾裡的「收件匣」，ALAC 自動轉成 FLAC、依 Apple Music 補標籤並放進對應的類別。

可以直接下載安裝檔，也可以自己建置，不需要付費的 Apple Developer 帳號。

## 下載

| 系統 | 安裝檔 | 版本 | 需求 |
|---|---|---|---|
| macOS | [LosslessCompanion-0.4.dmg](https://github.com/Talon-Lee/LosslessCompanion/releases/download/mac-v0.4/LosslessCompanion-0.4.dmg) | 0.4 | macOS 26 或更新版本 |
| Windows | [LosslessCompanion-0.2.0-Setup.exe](https://github.com/Talon-Lee/LosslessCompanion/releases/download/windows-v0.2.0/LosslessCompanion-0.2.0-Setup.exe) | 0.2.0 | 64 位元的 Windows 11 |

兩個安裝檔都沒有經過 Apple 或 Microsoft 認可的開發者簽章，第一次打開時系統會警告：

- **macOS**：打開 dmg 裡的 `LosslessCompanion.pkg`，顯示「未打開」時按「完成」，再到「系統設定 › 隱私權與安全性」，往下捲到「安全性」，按「強制打開」。
- **Windows**：出現 SmartScreen 時按「其他資訊」，再按「仍要執行」。

macOS 的安裝程式會把 App 裝到「應用程式」，也可以一起安裝 Hog 模式需要的 Bridge 虛擬裝置。步驟見[安裝](#安裝)。

各版本的說明與 SHA-256 在 [Releases](https://github.com/Talon-Lee/LosslessCompanion/releases)。Windows 版的原始碼與說明在 [`windows` 分支](https://github.com/Talon-Lee/LosslessCompanion/tree/windows)，以下是 Mac 版的說明。

## 畫面

| 首頁 | 播放列表與待播清單 |
|---|---|
| ![首頁](docs/images/home-zh.png) | ![播放列表與待播清單](docs/images/playlist-queue-zh.png) |

| 專輯 | 播放視窗 |
|---|---|
| ![專輯](docs/images/albums-zh.png) | ![播放視窗](docs/images/player-zh.png) |

| 完整的專輯頁 | 訊號路徑 |
|---|---|
| ![完整的專輯頁](docs/images/album-zh.png) | ![訊號路徑](docs/images/signal-path-zh.png) |

![設定](docs/images/settings-zh.png)

### 動畫

- **選取**：側欄、設定與待播清單的選取底色會滑到新的位置，上面有一道光跟著走。
- **按鍵提示**：游標在播放列與播放視窗的按鍵上停一下，會從按鍵長出提示，寫著名稱與快捷鍵。
- **播放視窗**：從播放列打開時，封面從播放列長大到播放視窗，關閉時縮回去。
- **訊號路徑**：面板從播放列右邊的規格長出來。
- **待播清單**：換歌時，清單和光一起移到新的歌。加入、移除與拖曳時，其他的歌會讓開或補上。清除之後，按鍵原地變成「復原」。
- **換主題與深淺色**：新的顏色從按下的地方以圓形展開。

用鍵盤操作時大多直接到位，不播放動畫。系統開啟「減少動態效果」時，移動與縮放會改成淡入淡出或直接到位。

播放時只更新有變動的部分（狀態、VU 錶指針與波形），不會每秒重算整個頁面，長的播放列表也比較順。

## 系統需求

- macOS 26 或更新版本（每天在 Apple Silicon 的 MacBook Air 上使用；0.3 的安裝與打開也在全新的 Apple Silicon 與 Intel Mac 上測過，其中 Intel 只測過用指令安裝）
- Apple Music App（串流需要 Apple Music 訂閱，並在 Music 的設定裡開啟無損音質）
- 外接 USB DAC（建議；內建喇叭也能播放）
- Xcode 26：只有自己建置 App 時才需要

## 安裝

### 1. 安裝 App

1. 停止播放音樂。下載 [LosslessCompanion-0.4.dmg](https://github.com/Talon-Lee/LosslessCompanion/releases/download/mac-v0.4/LosslessCompanion-0.4.dmg)，打開後按兩下 `LosslessCompanion.pkg`。
2. 安裝程式沒有經過 Apple 公證，所以第一次會被 macOS 擋下。按「完成」，到「系統設定 › 隱私權與安全性」，往下捲到「安全性」，按「強制打開」，再用密碼確認。
3. 照安裝程式的步驟做，需要管理員密碼。App 會裝到「應用程式」。
4. 途中會列出要安裝的項目。「LosslessCompanion Bridge」只有 Hog 模式才需要，不需要可以取消勾選，之後也能再執行一次安裝程式補上。安裝 Bridge 時，所有聲音會中斷幾秒。

**從 0.3 或更早的版本更新**：這些版本沒有自動更新，要手動安裝這一次。先按 ⌘Q 結束 LosslessCompanion，再照上面的步驟安裝。「應用程式」裡的舊版會直接換新，設定與音樂庫資料都會留著。0.2 之後 Bridge 沒有改過，已經裝過的話可以取消勾選，聲音就不會中斷。舊版如果放在別的地方，安裝後請把它刪掉。

因為簽章換了，macOS 很可能會重新詢問一次權限，請都按「允許」。如果系統設定裡顯示打開、App 卻說沒有權限，步驟見 App 的「設定 › 支援」。

**之後的更新**：從 0.4 開始可以直接在 App 裡更新，見[自動更新](#自動更新)。

也可以自己建置：

```bash
xcodebuild -project LosslessCompanion.xcodeproj -scheme LosslessCompanion -configuration Release -derivedDataPath /tmp/lc-build build
```

完成後把 `/tmp/lc-build/Build/Products/Release/LosslessCompanion.app` 複製到「應用程式」或任何你想放的地方。

`-derivedDataPath` 請放在「文件」資料夾以外，放在專案內曾出現建置資料庫的磁碟 I/O 錯誤。

### 2. 安裝 Bridge 虛擬裝置（Hog 模式才需要）

想讓 Apple Music 的串流也獨佔 DAC，才需要這個裝置。沒有它，本地檔案照樣獨佔播放，串流用一般方式播放。

在安裝程式裡勾選「LosslessCompanion Bridge」就會裝好，不用重新開機。接著：

1. 打開 LosslessCompanion。詢問麥克風時按「允許」：App 只讀取 Bridge 的輸入端，不會用到真正的麥克風，也不儲存音訊。
2. 在「設定 › 播放與輸出」的「獨佔輸出裝置」選擇你的 DAC，再確認「設定 › Apple Music」的「Hog 模式」是開啟的（預設就是開啟）。播放串流時，「Hog 模式」下方會顯示「橋接中」與取樣率。

安裝不會改變預設輸出，Bridge 也不會接收系統提示音。只有 Hog 模式橋接時才會暫時設成預設輸出，結束後自動改回你自己最後選的那一台。

**沒有作用時**

- **「Hog 模式」是灰色的，下方顯示「需要先安裝 LosslessCompanion Bridge 虛擬裝置。」**：裝置沒有載入。請重新啟動 Mac；還是一樣的話，再執行一次安裝程式，確認有勾選 Bridge。
- **顯示「橋接沒有啟動：沒有麥克風權限…」**：到「系統設定 › 隱私權與安全性 › 麥克風」打開 LosslessCompanion，再重新打開 App。

**移除 Bridge**：先結束 LosslessCompanion，再到「終端機」執行下面兩行。需要輸入 Mac 的登入密碼（畫面不會顯示任何字），所有聲音會中斷幾秒。

```bash
sudo rm -rf /Library/Audio/Plug-Ins/HAL/LosslessCompanionBridge.driver
```

```bash
sudo killall -9 coreaudiod
```

<details>
<summary>進階：自己建置 Bridge</summary>

用安裝程式裝好的人不需要做這些。

1. 打開「終端機」，安裝 Apple 的 Command Line Tools，不需要 Xcode。跳出視窗時按「安裝」，等它完成。如果顯示已經安裝過，直接做下一步。

   ```bash
   xcode-select --install
   ```

2. 依序執行下面三行，下載原始碼並建置。最後一行出現 `built build/LosslessCompanionBridge.driver` 就是成功，中間的 warning 可以忽略。

   ```bash
   git clone https://github.com/Talon-Lee/LosslessCompanion.git
   ```

   ```bash
   cd LosslessCompanion/Driver
   ```

   ```bash
   ./build.sh
   ```

3. 先停止播放音樂，再安裝。需要管理員帳號，請輸入 Mac 的登入密碼（輸入時畫面不會顯示任何字）。所有聲音會中斷幾秒。

   ```bash
   ./install.sh
   ```

4. 等幾秒，確認裝置已經載入。有一行以 `LOADED` 開頭就是成功，「音訊 MIDI 設定」裡也會出現「LosslessCompanion Bridge」。

   ```bash
   swiftc probe.swift -o probe && ./probe
   ```

5. 按 ⌘Q 結束 LosslessCompanion，再重新打開。

要移除時，在同一個 `Driver` 資料夾執行 `./uninstall.sh`。

</details>

這個裝置的運作方式見 [Driver/README.zh-TW.md](Driver/README.zh-TW.md)。

### 3. 第一次開啟

開啟時會先顯示標誌，接著 macOS 會詢問幾項權限，請都按「允許」：

| 權限 | 用途 |
|---|---|
| 控制「音樂」 | 同步播放列表、播放串流 |
| 「文件」檔案夾 | 讀取本地音樂庫（預設是 `~/Documents/HI-RES`，可在設定裡更改） |
| 媒體與 Apple Music | 讀取 Music 資料庫 |
| 麥克風 | Hog 模式讀取 Bridge 虛擬裝置的輸入端。不會用到真正的麥克風，也不儲存音訊 |
| 系統音訊錄音（選用） | 「驗證串流樣本」在背景檢查 Music 的輸出有沒有被改動，VU 錶與串流的波形也用它量 Apple Music 的音量。不儲存音訊 |
| 通知 | App 在背景時換歌，在螢幕右上角顯示新的歌 |

> **注意**
> - 自己建置的 App 是 ad-hoc 簽章，每次重新建置後 macOS 都會再問一次。
> - 如果畫面一直停在「正在掃描本地音檔」，通常是「文件」的詢問視窗還沒回答。它可能被全螢幕的 App 擋住，也可以到「系統設定 › 隱私權與安全性 › 檔案與檔案夾」直接打開。
> - 沒有給麥克風權限時，Hog 模式不會啟動，Apple Music 會改用一般方式播放，不會變成無聲。

資料存放在 `~/Library/Application Support/LosslessCompanionHog`。

## 使用方式

### 側欄

- **本地音樂庫**：最近加入、歌手、專輯、歌曲、類型、作曲者、合輯、「未匹配曲目／專輯」、「僅本地」與「收件匣」。分類方式和 Apple Music 相同。有配對到 Music 的歌曲用 Music 的資料，其餘用檔案標籤。
- **Apple Music**：Music 資料庫最近加入的 120 張專輯，以及你所有的播放列表。Music 只收了專輯的一部分、硬碟上有其他歌時，專輯頁會列出整張，只有本地檔案的歌標示「僅本地」。
- **歌手頁**：除了本地專輯，也會在「Apple Music 資料庫」列出這位歌手在你 Music 資料庫裡的專輯，點一下打開專輯頁。硬碟上也有的專輯會寫「本地也有」。使用規格篩選時不顯示這一段。
- **搜尋**：結果頁可以切換「本地」（硬碟上的檔案）與「Apple Music」（Music 資料庫，加上 Apple Music 目錄），簡繁體都能找到。目錄來自 Apple 公開的 iTunes 搜尋 API，所以會把搜尋文字送給 Apple；目錄裡的結果會在 Music 打開。專輯、歌手、歌曲與播放列表頁也有各自的搜尋欄。
- **側欄「本地音樂庫」旁的 +**：建立資料夾播放列表。播放列表只記住資料夾，內容會跟著音樂庫更新。

### 播放

- 雙擊歌曲，或按頁首的「播放」「隨機播放」。點一下是選取：用 ↑、↓ 移動，按 Return 播放，按 Esc 取消選取。
- **播放來源**：每張歌單都能選「本地優先」「只播本地」「只用 Apple Music」。歌曲右鍵可以單首改用另一個來源。
- **循環播放**：重複鍵（⌘R）依序是關閉、全部、專輯、單曲。「專輯」播完目前這張的最後一首會回到它的第一首，待播清單裡的其他歌留著不動。專輯頁的「⋯」與專輯卡片的右鍵選單也有「循環播放專輯」，會從第一首開始播。
- 拖曳進度條可以跳到別的位置，按住 Option 拖曳會移動得更細。本地歌曲分析完成後，進度條會顯示響度波形。Apple Music 串流的波形是邊聽邊記下來的：還沒聽過的部分是細線，下次播放直接顯示（需要系統音訊錄音權限，Hog 模式除外）。在播放列上按右鍵可以開關波形與 VU 錶。
- 音量滑桿旁顯示目前的來源（本地或串流）、規格和輸出裝置。點一下會打開訊號路徑。
- 直接在 Apple Music 播歌時，播放列、播放視窗與 Dock 選單會跟著顯示那首歌。這時 App 只跟著顯示，下一首與上一首交給 Music。原本的佇列留在待播清單裡，可以點回去；這時加入待播的歌，等 Music 這首播完就接著播。
- 回到上一頁：按 ⌘[、滑鼠側鍵，或用三指滑動（觸控式軌跡板要設成用三指在頁面之間滑動）。所有快捷鍵都列在「設定 › 快捷鍵」。
- 媒體鍵與控制中心：本地獨佔時由本 App 接手，閒置或顯示直接在 Apple Music 播的歌時，交給 Apple Music。

### 右鍵選單

- 下一首播放、加入待播清單
- 前往本地專輯、前往 Apple Music 專輯
- 在播放列表中顯示：搜尋結果的串流歌曲可以跳到所在的歌單，並標出那一首
- 配對本地音樂：替 Apple Music 歌曲挑一個本地檔案，播放列與待播清單裡的歌也可以。可以用歌名找，或切到「檔案位置」輸入資料夾、檔名、貼上路徑，也可以從 Finder 選檔。正在播放的歌不會中斷，下次播放才換成新的檔案
- 整理檔案、合併專輯、建立資料夾播放列表、輸出打包（專輯）

### 待播清單

按播放列右上角的清單圖示打開，分成「已播放」「正在播放」「接下來」：

- 接下來的歌可以拖曳調整順序。要移除時，把游標移到歌曲上按 ×，或按右鍵。
- 「清除待播」只清掉接下來的歌，正在播放的不會中斷。按下後同一個位置會變成「復原」，8 秒後或換歌時消失。
- 同規格的本地歌曲會接在同一段獨佔播放裡，無縫接續。

### 播放視窗

點播放列的封面或歌名，或按 ⌘L 打開。只顯示目前這首歌，以及它的波形與 VU 錶，蓋在主視窗上。按 Esc 或右上角關閉。

### 訊號路徑

點播放列音量滑桿旁的規格，面板會從那裡展開。點面板外面或按 Esc 關閉：

- **本地播放**：顯示來源格式、解碼方式、輸出格式、是否略過系統混音、裝置與 DAC 音量。
- **Apple Music 串流**：顯示編碼、DAC 格式、音量、音效、裝置與中斷次數。有任何一項會改動聲音時，播放列會出現黃色警告。

### 本地音樂庫工具

- **未匹配曲目／專輯**：列出在 Music 資料庫找不到的本地檔案，可以逐首校閱、手動連結或標記為僅本地。
- **僅本地**：在 Music 資料庫裡完全找不到相近歌曲的本地檔案（例如冷門版本或自己的錄音），連同你標記為僅本地的歌，會從未匹配頁移到這個分類；只有找得到相近候選的才留在「未匹配」等你校閱。標記過的歌可以在這一頁取消標記。Music 資料庫載入之前不會分開。
- **規格篩選**：專輯、歌曲與歌手頁可以依 Hi-Res、取樣率、位元深度、檔案類型篩選。
- **整理檔案**：先預覽，再用 Music 的資料改檔名與標籤。音訊資料一個位元都不會變，修改時間也保留。
- **合併專輯**：把分散在幾個資料夾的同一張專輯合併顯示，也可以選擇真的把檔案搬到一起。
- **輸出打包**：把目前頁面的專輯打包成 ZIP，音檔不壓縮也不轉檔。
- **復原**：整理與合併都能從「設定 › 校閱與整理」復原最近 30 次。

### 收件匣

App 會在音樂資料夾（設定裡的第一個本地資料夾，預設 `~/Documents/HI-RES`）建立「收件匣」資料夾。把歌或整個專輯資料夾放進去，App 會依序：

1. **轉檔**：ALAC 的 m4a 用 macOS 內建的 `afconvert` 轉成同樣位元深度的 FLAC，標籤、歌詞與封面一起帶過去。轉完逐樣本比對，完全一致才把原檔移到垃圾桶。AAC 是有損格式，轉成 FLAC 音質也不會變好，所以維持 m4a。
2. **補標籤**：先找你的 Music 資料庫，找不到再查 Apple 公開的 iTunes 搜尋 API（會送出歌名與歌手名）。歌名、歌手與長度都要對得上才採用。
3. **分類**：歌手已經有資料夾就放進去；新歌手依類型放到對應的類別，例如動畫、J-Pop 放 JPOP，華語流行放 CN & Indie Rock，古典、原聲帶放 Classical & OST，其餘放西洋樂壇。資料夾與檔名沿用「歌手 - 專輯 (年份)/01 - 歌名」的寫法。

有把握的歌直接歸檔；Apple Music 找不到、類別是猜的、或目的地已經有同名檔案的歌，會列在側欄的「收件匣」頁面，可以修改標籤和類別後再歸檔。歸檔記在「檔案整理紀錄」裡，可以復原；復原後的歌回到收件匣，等你確認後才會再歸檔。收件匣不算進音樂庫，處理完才會出現在專輯與歌曲裡。

收件匣的流程參考自 [NexTags](https://github.com/lumakes-apps/NexTags) 的音樂匯入步驟。

### Dock 選單與通知

在 Dock 的 App 圖示上按右鍵，可以看到目前的歌，並操作重複、播放／暫停、下一首與上一首，和 Apple Music 的 Dock 選單一樣。App 在背景時每換一首歌，右上角會跳出通知，顯示歌名、歌手、專輯與封面，點一下回到 App。不想要通知可以在「設定 › 播放與輸出」關掉。

### 自動更新

有新版時，側欄左下角的「設定」旁邊會出現「v0.5 可用」這樣的小標籤。點一下可以看更新內容，再按「更新並重新啟動」，App 會自己下載、檢查、換成新版，再重新打開。

- **一定要你按下才會更新。** 重新打開會中斷播放、清空待播清單，所以 App 不會自己重新啟動。設定、音樂庫資料和 macOS 的權限都會留著。
- **隨時可以手動檢查**：選單「LosslessCompanion › 檢查更新…」，或「設定 › 關於」。不想要某一版可以按「略過此版本」。
- **檢查更新會連到 GitHub**，打開 App 後與之後大約每 12 小時一次，只讀取這個專案公開的版本清單，不送出任何關於你或音樂庫的資料。不想要可以關掉「設定 › 關於 › 自動檢查更新」，之後只有按下「檢查更新…」才會連線。
- **新版換上去之前會檢查** SHA-256 與簽章，不是同一張憑證簽的就不會安裝。新版打不開時會自動換回舊版。
- **更新只換 App，不會換 Bridge。** 很少數的版本需要一起更新 Bridge，視窗會說明，並改成讓你下載安裝檔。
- App 要放在你能修改的資料夾，例如「應用程式」。放在唯讀的磁碟，或直接從 dmg 打開時，也會改成下載安裝檔。

### 設定

側欄左下角的「設定」。上方的搜尋欄可以找到任何一類裡的設定：

- **音樂庫**：新增、移除、重新掃描音樂資料夾，重新讀取所有封面。
- **外觀與語言**：淺色／深色、四種主題（預設、月霧、港灣黎明、雪國）、繁體中文／English（重新開啟 App 後套用）。
- **播放與輸出**：獨佔輸出裝置、預設播放來源、關閉視窗後是否繼續在背景執行、背景播放時顯示歌曲通知。每台 DAC 另外有切換取樣率後的等待時間（歌曲開頭被切掉時調長），以及播放時是否把音量固定為 100%。
- **波形與 VU 錶**：分別開關，並設定 VU 錶的基準。
- **Apple Music**：立即同步播放列表、顯示直接在 Apple Music 播放的歌（預設開啟，只影響顯示，不影響音質）、跟隨 Apple Music 自動播放（關閉時，佇列最後一首播完就暫停 Music）、Hog 模式開關、驗證串流樣本。
- **校閱與整理**：已校閱的配對與檔案整理紀錄。
- **快捷鍵**。
- **支援**：常見問題與解法，按一題就在原地展開，也能用搜尋欄找到。最後一題「回報問題」可以複製版本、裝置與權限狀態，不含個人資料。
- **關於**。

![Hog 模式](docs/images/settings-hog-zh.png)

## Bit-Perfect 的做法

### 本地檔案

- 獨佔（hog）DAC，切到不可混音的整數格式，樣本直接交給驅動程式。
- 每段播放在獨立的輔助程序裡執行，App 被強制結束時也會還原 DAC。
- 每首播完都比對輸出樣本的 MD5，FLAC 還會和檔案內建的 MD5 比對。

### 串流從哪個裝置出來

Music 只會輸出到 macOS 的系統輸出。所以在「設定 › 播放與輸出」選了 DAC 之後，App 播放 Apple Music 時會暫時把系統輸出換成那台 DAC（Hog 模式是 Bridge），停止播放或結束 App 就改回你自己最後選的裝置。Hog 模式會等 Music 停下 10 分鐘，或你換了輸出，才改回。

- 播放中在系統設定或控制中心換了輸出，App 會記住新的選擇，並把聲音拉回 DAC。30 秒內被換走超過 3 次就不再搶，播放列會顯示實際出聲的裝置和警告，下次按播放再試。
- 暫停時換的輸出會照你的，繼續播放時才再接管。Hog 模式在暫停或停止時換輸出，也會立刻交還 DAC。暫停 10 分鐘後也會改回。
- 播放期間，其他 App 的聲音也會從同一台 DAC 出來。
- DAC 沒接上，或選擇「跟隨系統預設」時，App 不會改系統輸出。

### Apple Music（一般模式）

DAC 的取樣率跟著每首歌切換。DAC 的位元深度低於無損歌曲時，App 會換成夠用的格式；只調高、不調低，結束 App 後也不會改回去；DAC 不接受時維持原狀，播放列會顯示警告。調高位元深度目前只用模擬的 DAC 測試過，還沒有在實體的 DAC 上確認。之後由系統把 Music 的浮點輸出轉成 DAC 的格式。這一段由 macOS 處理，App 無法驗證。

### Apple Music（Hog 模式）

1. Apple Music 輸出到 LosslessCompanion Bridge 虛擬裝置。
2. App 獨佔實體 DAC，把 Bridge 收到的樣本原封不動轉送過去。
3. Bridge 的時脈跟著 DAC 走，兩邊相位鎖住，不會多出或少掉樣本。實測 10 分鐘最大誤差 1 個樣本。
4. Music 輸出的浮點數和原始整數只差幾個最小單位（約 −140 dB 以下），四捨五入到來源的位元深度就還原成原樣。

實測：Apple Music 播放〈大風吹〉（ALAC 16-bit／44.1 kHz），送進 DAC 的樣本除了開頭淡入，其餘都和本地 FLAC 逐樣本相同。換到 48 kHz／24-bit 的下一首時，也會自動切換。

**已知限制**

- Music 每次按下播放都會淡入，開頭那一小段本來就和原檔不同。
- 直接在 Music 裡按播放時，開頭約 0.4 秒會在橋接接手前直接送到 DAC。從 App 播放沒有這個問題。
- 橋接時，其他 App 的聲音也會混進 Bridge。
- 本地獨佔播放時，macOS 可能把預設輸出移到 Bridge，這段時間聽不到系統提示音。
- Music 停下 10 分鐘後才交還 DAC。不馬上交還，是因為重新打開橋接要等幾秒，歌才能開始播。想早點空出 DAC，可以換系統輸出、播本地檔案、關掉 Hog 模式或結束 App。

## 開發

```bash
xcodebuild test -project LosslessCompanion.xcodeproj -scheme LosslessCompanion -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/lc-dd
```

單元測試超過 1,100 項，播放流程全部使用假的傳輸層，不會碰到 Music 或音訊裝置。

```
LosslessCompanion/
  App/          進入點、設定、Debug 用的預覽與指令工具
  Engine/       Bit-Perfect 獨佔輸出、輔助程序、Hog 模式橋接（StreamBridge.swift）
  Library/      本地掃描、封面、比對、校閱、檔案整理
  AppleMusic/   AppleScript、歌單同步、取樣率切換、串流檢查
  Playback/     播放協調與傳輸層
  Update/       檢查、下載與替換成新版
  UI/           介面
LosslessCompanionTests/   單元測試
Driver/         LosslessCompanion Bridge 虛擬音訊裝置（BlackHole 改寫）
Installer/      做出 dmg 的腳本與安裝程式的內容
Tools/          時脈漂移、時脈鎖定、橋接與逐樣本比對的量測工具，本機備份用的 checkpoint.sh，以及測試自動更新的 update-test.sh
docs/           說明文件圖片與開發紀錄
```

介面文字以繁體中文為原文，英文翻譯在 `LosslessCompanion/Localizable.xcstrings`，權限提示在 `InfoPlist.xcstrings`。開發過程與驗證紀錄見 [docs/DEVELOPMENT.zh-TW.md](docs/DEVELOPMENT.zh-TW.md)。

### 量測工具

`Tools/` 裡的工具用 `swiftc -O <名稱>.swift -o <名稱>` 建置。會用到 DAC 的工具把它的 UID 寫在檔案開頭，請改成你自己的裝置。

| 工具 | 用途 |
|---|---|
| `drift` | 量 Bridge 和 DAC 的時脈差（ppm） |
| `clocklock` | 讓 Bridge 時脈跟著 DAC，回報相位誤差 |
| `bridge` | 獨立版的橋接，可以把送給 DAC 的樣本錄下來 |
| `feed` | 不經過 Music，直接把音檔寫進 Bridge |
| `compare` | 把錄到的樣本和原始音檔逐樣本比對 |

## 和 LosslessSwitcher 的關係

本 App 的獨佔輸出引擎與播放視窗源自 [LosslessSwitcher](https://github.com/vincentneo/LosslessSwitcher)，並已包含取樣率切換與 Music 卡死偵測，開著本 App 就不需要再執行 LosslessSwitcher。LosslessSwitcher 正在執行時，本 App 會把串流的取樣率切換交給它。

## 授權與致謝

本專案以 [GNU General Public License v3.0](LICENSE) 授權。

- [LosslessSwitcher](https://github.com/vincentneo/LosslessSwitcher)，作者 Vincent Neo，GPL-3.0：獨佔輸出引擎與播放卡片的來源。
- [BlackHole](https://github.com/ExistentialAudio/BlackHole)，作者 Existential Audio，GPL-3.0：Bridge 虛擬裝置的原始碼，原授權見 `Driver/LICENSE-BlackHole`。
- [NexTags](https://github.com/lumakes-apps/NexTags)，MIT：收件匣「轉檔、補標籤、歸檔」的匯入流程參考自它。

Powered by Talon and Claude.
