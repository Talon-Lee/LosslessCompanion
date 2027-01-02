LosslessCompanion

安裝
1. 按兩下 LosslessCompanion.pkg。macOS 會說無法驗證，按「完成」。
2. 打開「系統設定 › 隱私權與安全性」，往下捲到「安全性」，按「強制打開」。
3. 再按兩下 LosslessCompanion.pkg，照安裝程式的步驟做。App 會裝到「應用程式」。
   只有 Hog 模式（Apple Music 也獨佔 DAC）需要 Bridge，不需要可以取消勾選。
   安裝 Bridge 時，所有聲音會中斷幾秒，請先停止播放。

更新
- 從 0.4 開始可以直接在 App 裡更新：側欄左下角出現新版時點一下，或用選單
  「LosslessCompanion › 檢查更新…」。這樣更新不會換 Bridge，也不會中斷其他聲音。
- 用安裝檔更新：先結束 LosslessCompanion，再照上面的步驟安裝。「應用程式」裡的舊版和舊的
  Bridge 會直接換新，設定和音樂庫資料都會留著。
- 舊版如果放在別的地方，安裝後請把它刪掉，只留「應用程式」裡的那一份。

移除
- App：把「應用程式」裡的 LosslessCompanion 丟到垃圾桶。
- Bridge：先結束 LosslessCompanion，在「終端機」執行下面兩行，需要輸入管理員密碼。
  sudo rm -rf /Library/Audio/Plug-Ins/HAL/LosslessCompanionBridge.driver
  sudo killall -9 coreaudiod

----------------------------------------------------------------

Install
1. Double-click LosslessCompanion.pkg. macOS says it cannot verify it; click Done.
2. Open System Settings > Privacy & Security, scroll down to Security and click
   Open Anyway.
3. Double-click LosslessCompanion.pkg again and follow the installer. The app goes
   into Applications. You need the Bridge only for Hog mode, where Apple Music also
   gets exclusive use of the DAC; untick it if you do not want it. Installing it
   stops all sound for a few seconds, so stop playback first.

Update
- From 0.4 on, the app can update itself: click the new version at the bottom left of
  the sidebar, or choose LosslessCompanion > Check for Updates… This does not replace
  the Bridge and does not stop other sound.
- With the installer: quit LosslessCompanion, then install as above. The old version in Applications and
  an old Bridge are replaced; your settings and library data stay.
- If your old version is somewhere else, delete it afterwards and keep only the one
  in Applications.

Remove
- App: move LosslessCompanion from Applications to the Trash.
- Bridge: quit LosslessCompanion, then run these two lines in Terminal. They ask
  for an administrator password.
  sudo rm -rf /Library/Audio/Plug-Ins/HAL/LosslessCompanionBridge.driver
  sudo killall -9 coreaudiod
