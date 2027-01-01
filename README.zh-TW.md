# Lossless Companion Windows 版

[English](README.md) | **繁體中文**

![Lossless Companion](docs/images/splash.png)

Windows 上 Apple Music 的伴生播放器。它把你的 Apple Music 播放列表和硬碟上的無損音檔放在同一個視窗、同一份待播清單裡：

- **有本地檔案的歌**：以 WASAPI 獨佔模式直接送到 DAC，維持檔案原本的格式，不經過 Windows 混音。相同格式的歌會無縫接續。
- **只有串流的歌**：交給在背景執行的 Apple Music 播放。安裝 [AMExclusive](https://github.com/AntiOblivionis/AMExclusive) 後，串流也能以獨佔模式送到 DAC。
- **配對**：自動找出哪些檔案已經在你的 Apple Music 資料庫裡，繁簡中文、不同寫法和不同版本都能辨認。

這個分支是 Windows 版，Mac 版在 [`main`](https://github.com/Talon-Lee/LosslessCompanion/tree/main) 分支。

## 畫面

圖中的音樂庫是虛構的。

| 首頁 | 播放列表與待播清單 |
|---|---|
| ![首頁](docs/images/home-zh.jpg) | ![播放列表與待播清單](docs/images/playlist-queue-zh.jpg) |

| 專輯 | 播放視窗 |
|---|---|
| ![專輯](docs/images/albums-zh.jpg) | ![播放視窗](docs/images/player-zh.jpg) |

## 系統需求

- 64 位元的 Windows 11。Windows 10 2004 以後的版本應該也能用，但沒有測試過。
- 播放串流：Microsoft Store 的 Apple Music App 與訂閱
- 串流獨佔輸出：[AMExclusive](https://github.com/AntiOblivionis/AMExclusive/releases)
- 外接 USB DAC（建議；其他輸出裝置也能播放）

## 安裝

1. 從 [Releases](https://github.com/Talon-Lee/LosslessCompanion/releases) 下載 `LosslessCompanion-<版本>-Setup.exe` 並執行。只會裝在你自己的帳號下，不需要系統管理員權限。
2. 安裝檔沒有數位簽章，Windows SmartScreen 可能會警告發行者不明。發佈說明附有檔案的 SHA-256，可以用 `Get-FileHash` 核對下載的檔案。
3. 之後的新版本會自動安裝：App 會查看 GitHub 上的新版本，核對 SHA-256，在你結束 App 時安裝，也可以在「設定」按按鈕立刻安裝。不需要的話，可以在那裡關閉。
4. 第一次開啟時，加入放音樂的資料夾。Apple Music 資料庫是從 Apple Music App 自己的檔案讀取，只讀取，不會更動。

要聽無損串流，請在 Apple Music 的「設定 › 播放」這樣設定：

| 設定 | 值 | 原因 |
|---|---|---|
| 保真壓縮音訊 | 開啟，串流選「高解析度保真壓縮」 | 否則串流是 AAC 256 kbps |
| 杜比全景聲 | 關閉 | 立體聲 DAC 在獨佔模式下，Apple Music 會跳過杜比全景聲的歌 |
| 音量平衡 | 關閉 | 它會改變樣本的音量 |

設定、配對與快取存放在 `%LOCALAPPDATA%\LosslessCompanion`，解除安裝時會保留。

## 使用方式

- 按兩下歌曲開始播放，或使用頁面上方的「播放」與「隨機播放」。每份播放列表都可以設定本地優先、僅本地或僅 Apple Music。
- **直接在 Apple Music 播放的歌**也會顯示在播放列，可以在這裡換歌與暫停。不需要的話，可以在「設定」關閉。
- **待播清單**：播放列右側的清單圖示。本地與串流的歌可以任意混排。
- **播放視窗**：按播放列的封面或歌名，或按 Ctrl+L。
- **VU 錶**：播放本地檔案時顯示實際音量。獨佔輸出的串流需要下面提到的修改版 AMExclusive；沒有時，會照配對的本地檔案顯示。
- **工作列**：在 App 的工作列按鈕上按右鍵，可以播放、暫停、換歌與結束。
- **訊號路徑**：按音量旁的格式，可以看到從檔案到 DAC 的每一步。
- **未匹配曲目／專輯**：列出在 Apple Music 資料庫裡有相似歌曲的檔案，由你決定。**僅本地**：沒有相似歌曲的檔案。沒有配對到的歌可以按右鍵，用歌名、歌手或檔案位置選擇本地檔案。
- **搜尋**：包含本地檔案、你的 Apple Music 資料庫與 Apple Music 目錄。搜尋目錄時，搜尋文字會送到 Apple 公開的 iTunes Search API。
- 四種主題，各有淺色與深色，介面有繁體中文與英文。所有快捷鍵列在「設定 › 快捷鍵」。

本地檔案支援 FLAC、ALAC、WAV、AIFF 與 CAF，有損格式會隱藏。

## 串流獨佔輸出與 AMExclusive

AMExclusive 是 AntiOblivionis 的獨立專案，不包含在安裝檔裡。Lossless Companion 會和它溝通，讓 DAC 在本地檔案與串流之間交接。

搭配修改過的 AMExclusive 效果最好。修改內容在 [`amexclusive/pause-release.patch`](amexclusive/pause-release.patch)，以它的 34099a9 版本（1.93）為基礎：

- Lossless Companion 一要求，就立刻交還 DAC。
- 下一首是本地檔案時，串流剛好停在兩首歌的交界。
- 暫停後再繼續，不會重複或跳過音樂。
- 待播清單的下一首也是串流時，不會先聽到 Apple Music 自己要接的那一首。
- 回報送往 DAC 的音量，供 VU 錶使用。只測量，不更動任何取樣。

使用 AMExclusive 官方發佈的版本也能播放，但從串流切換到本地檔案需要幾秒，暫停後再繼續可能會重複或漏掉一小段音樂，換歌時也可能先聽到一下 Apple Music 自己的下一首。

## 測試結果

在一台 Windows 11 電腦、一台 USB DAC（CS43198）與 Apple Music 1.7.3.59 上，使用較早的 App 版本與以 AMExclusive 184a595 為基礎的修改：

- 16-bit/44.1 kHz，以及 24-bit 的 44.1、48、88.2、96 kHz 無損串流，都以原本的格式、未經更動地送到獨佔輸出。
- 本地檔案與串流互相切換都在 0.16 秒以內；整張專輯連續播放時 DAC 不會中斷。

在同一台電腦上，使用以 AMExclusive 1.93 為基礎的修改：16-bit/44.1 kHz，以及 24-bit 的 44.1 與 48 kHz 串流都以原本的格式送到獨佔輸出，跳轉、暫停與切換到本地檔案後也沒有斷音。

目前只用模擬的 DAC 與模擬的 Apple Music 測試過：串流的 VU 錶，以及換歌時讓 Apple Music 自己的下一首不出聲。

還沒測試：176.4 與 192 kHz 串流、鍵盤媒體鍵、其他 DAC。

**已知限制**

- 不包含 Mac 版的收件匣、整理檔案與寫入標籤功能。
- 資料庫裡沒有 Apple Music 目錄編號的歌，無法從 App 直接播放。
- Windows 版 Apple Music 沒有提供給其他程式的介面，Lossless Companion 是透過它的視窗點播歌曲，操作時視窗是看不見的，之後會最小化，隨時可以從工作列打開。

## 建置

在 Linux 上建置，需要 .NET 10 SDK、`g++`、`mingw-w64`、`nasm` 與 NSIS。

```bash
native/ffmpeg.sh linux      # FFmpeg，只含音訊解碼器；會自動下載原始碼
native/ffmpeg.sh win64
native/build.sh             # 音訊引擎：lcaudio.dll，以及測試用的 liblcaudio.so
dotnet test tests
./build.sh                  # out/LosslessCompanion 與 out/LosslessCompanion-<版本>-Setup.exe
```

各資料夾的內容與預覽圖的產生方式請見 [README.md](README.md#building)。

## 授權與致謝

與 Mac 版相同，採用 [GNU General Public License v3.0](LICENSE)。

- [FFmpeg](https://ffmpeg.org)，LGPL-2.1 或更新版本：解碼，連結在 `lcaudio.dll` 裡
- [AMExclusive](https://github.com/AntiOblivionis/AMExclusive)，MIT：Apple Music 的獨佔輸出。`amexclusive/` 裡的修改檔採用相同授權。
- [Avalonia](https://avaloniaui.net)、SkiaSharp、.NET、Fluent System Icons，MIT；[OpenCC](https://github.com/BYVoid/OpenCC)，Apache-2.0

所有授權全文都在 `setup/licenses`，也會隨 App 一起安裝。Apple Music 是 Apple Inc. 的商標，本專案與 Apple 無關。

Powered by Talon and Claude.
