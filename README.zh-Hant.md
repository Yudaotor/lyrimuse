<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Lyrimuse 圖像">

# Lyrimuse

**桌面歌詞，為 Mac 全新構想。**

[![下載](https://img.shields.io/badge/%E4%B8%8B%E8%BC%89-%E6%9C%80%E6%96%B0%E7%89%88-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-%E4%B8%80%E8%A1%8C%E5%AE%89%E8%A3%9D-555?style=for-the-badge&logo=homebrew&logoColor=white)](#快速開始) [![官網](https://img.shields.io/badge/%E5%AE%98%E7%B6%B2-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/zh-Hant/)

**語言 / Language:** [English](README.md) | [简体中文](README.zh-CN.md) | **繁體中文** | [日本語](README.ja.md) | [한국어](README.ko.md) | [Español](README.es.md) | [Français](README.fr.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português (Brasil)](README.pt-BR.md) | [Tiếng Việt](README.vi.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | [Türkçe](README.tr.md) | [हिन्दी](README.hi.md) | [Bahasa Indonesia](README.id.md)

![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-blue)
![Architecture](https://img.shields.io/badge/arch-Apple%20Silicon%20%2B%20Intel-blue)
[![Latest release](https://img.shields.io/github/v/release/Yudaotor/lyrimuse)](https://github.com/Yudaotor/lyrimuse/releases/latest)
[![Last commit](https://img.shields.io/github/last-commit/Yudaotor/lyrimuse/dev)](https://github.com/Yudaotor/lyrimuse/commits/dev)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![Sponsor](https://img.shields.io/badge/Sponsor-%E2%9D%A4-ea4aaa?logo=githubsponsors&logoColor=white)](https://github.com/sponsors/Yudaotor)
[![Discord](https://img.shields.io/badge/Discord-Join-5865F2?logo=discord&logoColor=white)](https://discord.gg/N7gVy66Gp3)
[![Telegram](https://img.shields.io/badge/Telegram-Join-26A5E4?logo=telegram&logoColor=white)](https://t.me/lyrimuse)
[![QQ](https://img.shields.io/badge/QQ-Join-1EBAFC?logo=qq&logoColor=white)](https://qm.qq.com/q/Nb4TlwfnQy)

</div>

https://github.com/user-attachments/assets/f9416bca-8e13-49c0-9295-654130a9b0f9

<p align="center">喜歡 Lyrimuse 的話，歡迎給個 <a href="https://github.com/Yudaotor/lyrimuse">star</a> ⭐，讓更多人發現它</p>

<p align="center"><a href="#功能特色">功能特色</a> · <a href="#快速開始">安裝</a> · <a href="#常見問題">常見問題</a> · <a href="#疑難排解">疑難排解</a> · <a href="#解除安裝">解除安裝</a> · <a href="#授權與版權說明">隱私權與版權</a></p>

Lyrimuse 是一款開源的 Mac 桌面歌詞軟體。它待在選單列裡，跟著播放逐字標亮歌詞，可以常駐最上層、浮在所有視窗之上，也可以放進選單列、瀏海下的動態島膠囊、觸控列或完整的歌詞視窗。支援 Apple Music、Spotify、KKBOX、Amazon Music、YouTube Music 播放器 Kaset 等三十一款播放器和瀏覽器裡的網頁播放器，並從十八個歌詞來源中評分挑選最合適的版本，還能顯示翻譯和讀音。另外還內建 Last.fm 聆聽檔案與播放記錄。

**從 LyricsX 過來？** LyricsX 自 2022 年 4 月後就沒有再發布新版本。Lyrimuse 涵蓋了它的核心功能並持續更新，還補上了華語播放器、KKBOX、街聲、Amazon Music、Kaset、Pear Desktop、Aeri、Spotube、Reamp、Pine Player、foobar2000、Cog、Plexamp、MyGo Music、Serato DJ、IINA、Any Listen、VLC、微信讀書和網頁播放器的支援。詳細差異見這份逐項查證過的[與 LyricsX、Lyric Fever 的對比](docs/lyrics-apps-comparison.zh-CN.md)（簡體中文）。

**安裝：** 推薦用 Homebrew，Apple Silicon 和 Intel 通用，還會順手處理第一次打開時的 Gatekeeper 攔截。想手動安裝，可以從[最新 Release](https://github.com/Yudaotor/lyrimuse/releases/latest) 下載，步驟見[快速開始](#快速開始)。

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.zh-Hant.jpg">
  <img src="docs/images/hero-surfaces.zh-Hant.jpg" alt="Lyrimuse 歌詞顯示形態——歌詞視窗、動態島膠囊、桌面浮動歌詞（逐字填色）、選單列歌詞、觸控列歌詞">
</picture>

<p align="center"><sub>五種顯示方式：歌詞視窗、動態島膠囊、逐字填色的桌面浮動歌詞、選單列歌詞、觸控列歌詞</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Lyrimuse 歌詞引擎——歌詞管理、逐首歌的解析決策面板（每個候選都有評分）">
<p align="center"><sub>歌詞管理，還有一個面板告訴你這首歌為什麼用了這份歌詞，每個候選都有評分</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Lyrimuse 聆聽檔案——Last.fm 統計、排行榜、閒置聆聽總覽、全年熱力圖">
<p align="center"><sub>Last.fm 數據和排行榜、沒在播歌時的聆聽總覽，還有一張 GitHub 那樣的全年熱力圖</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Lyrimuse 設定——即時預覽編輯台、播放器多選（含網頁播放器）、觸控列歌詞">
<p align="center"><sub>浮動歌詞和動態島都能邊調邊看預覽，播放器可以多選，觸控列上也能看歌詞</sub></p>

## 功能特色

> 每一項功能在設定的哪裡、安裝後預設開著還是關著，請見 **[功能清單](docs/feature-list.zh-Hant.md)**。

### 逐字同步歌詞，自動配對正確的版本
- **逐字填色**，跟著歌一起走。
- **十八個歌詞來源，自動幫你查**：網易雲音樂、QQ 音樂、酷狗、酷我、咪咕、LRCLIB、LyricFind（經 YouTube Music）、Deezer、AMLL（人工校對的逐字歌詞庫）、汽水音樂（官方逐字）、VIBE 和 Genie（韓文歌多）、PetitLyrics（日文歌多）、Zing MP3（越南歌多）、Megalobiz（使用者貢獻的逐行歌詞，只查你在聽的歌）、Better Lyrics（開源瀏覽器擴充功能的公開歌詞快取）、Unison（Better Lyrics 營運的開放社群歌詞庫）、Apple Music 自己的歌詞（在設定裡連上帳號才有）。Apple Music 的歌詞需要訂閱，很多歌還帶逐字時間軸。你不用自己去搜尋。
- **翻譯和讀音**顯示在原文下面。歌詞來源自帶社群翻譯就用它的；沒有的話，可以在設定裡打開「無譯文時自動翻譯」（預設關閉）：由你的 Mac 用 Apple 系統翻譯來翻，歌詞不出本機，本機翻不了再用線上翻譯。用哪幾家、按什麼順序在「翻譯來源」裡排，還可以加上在本機翻譯的 Bergamot，用自己 API Key 的 Microsoft、DeepL、小牛翻譯和 Google，或者自己接的 AI 模型。譯文有 20 種語言可選。讀音是一行一行判斷的：中文歌裡夾了一句日文，就只給那一句標讀音，不會給整首歌標上拼音；粵語歌會按詞標粵拼；閩南語歌標歌詞來源給的閩南語讀音，沒有就標台羅；日文歌可以改成只給漢字標平假名，跟著歌學日文更順手。俄文、泰文、希臘文、印地文等十八種語言也能標讀音，按各語言的官方羅馬化體系或 ISO 標準寫。假名、拼音、粵拼這類逐字讀音預設標在字的下方，「注音位置」選「上方」就標到字的上方。
- **對唱按歌手分開顯示**。只要歌詞來源（或 AMLL）標了哪句是誰唱的，兩個人的詞就不會擠成一團。
- **歌詞視窗裡有 Apple Music 那些細節**：和聲單獨一行放在主句下方，對唱裡重疊的兩句一起亮到唱完，英文拖長音的字會像 Apple Music 那樣放大、發光。
- **歌詞可以單獨切換簡體或繁體**，跟 App 介面用什麼語言無關。
- **「歌詞管理」視窗**，用來整理歌詞：瀏覽、手動修改、刪除、重新搜尋任何一首，可以多選批次刪除，廣告、Podcast 留下的空記錄也能一次清掉。某首歌時間對不上，可以單獨幫它調偏移。還沒找到歌詞的歌可以一鍵全部重試，整個曲庫也能按現在的比對規則重新挑一遍，你手動改過的不會被動到。側邊欄的「低可信」一項列出自動比對裡得分最低的那些歌詞，方便逐首核對。也可以匯入 .lrc 檔案或整個資料夾（還沒播過的歌也能先存著），或者讓它監看一個資料夾。播放本機 MP3、M4A、FLAC 等檔案時，還能把歌詞寫進檔案，其他播放器也能顯示。
- **同一首歌只用一份歌詞。** 同一首歌在不同播放器裡播、或出自不同的專輯版本，都認作同一首：各條目共用歌詞和你的手動修改，播放次數合在一起算。歌詞管理裡的「同曲條目」能逐行對比這幾條，認錯的可以拆出去。
- **在歌詞視窗裡直接修歌詞**：搜尋別的歌詞、重新自動比對，或者用你自己的文字編輯器改。改逐字歌詞時只改字，每個字的時間不動。
- **離線也能看**：快取過的歌詞不連線也能顯示。

### 聆聽檔案與播放記錄：Last.fm 和 ListenBrainz
- **一份完整的聆聽檔案**。在設定側邊欄頂部的「Last.fm 帳號」一行一鍵連上 Last.fm（不用自己申請 API Key，也不用複製權杖），或者貼上權杖連上 ListenBrainz，就能看到今天、近 7 天和總共聽了多少，此刻正在播什麼，還有帶封面的最近播放，每一首都能點愛心，在那一邊標喜歡或者取消。歌詞視窗、動態島和網頁歌詞能顯示這首歌是第幾次聽。預設按 Last.fm 曲庫裡的正式條目送出，合唱署名、簡繁寫法、「- Single」「(Remastered)」這類尾巴都會對齊到真正的歌曲頁；想完全原樣送出，可以在設定裡切到「原始」。ListenBrainz 的比對模式跟它一樣，歌手和歌名按同樣的寫法傳送，另附 MusicBrainz ID（[Scrobble 規則詳解](docs/scrobbling.zh-CN.md)）。
- **歌手、專輯、歌曲排行榜**，Last.fm 和 ListenBrainz 都能看近 7 天、近 30 天、近一年或全部，每一項都標出比上一期升了還是降了。ListenBrainz 的排行榜由本機依你的聆聽歷史計算，口徑跟 Last.fm 一樣。點開一位歌手，能看到你最常聽他的哪幾首。
- **「足跡」**，兩邊的頁面裡都單獨一個分頁。最上面是一本總帳：從第一次記錄算起的第幾天、有記錄的天數和日均、單日最多、目前和最長的連續天數、今年到現在跟往年同期比，還有離下一個整數里程碑差多少。下面依序是 GitHub 那樣的全年熱力圖（點某一天能看當天聽得最多的歌）、按小時和星期幾統計的聆聽時段、常聽歌手來自哪些國家和地區，最後是「那年今日」，看看往年的今天你在聽什麼。
- **每次播放都先記在本機**，還沒連 Last.fm 也照記。之後連上，點一下「補交」就能把大約兩週內的這些傳上去（更早的 Last.fm 不收）。ListenBrainz 暫停提交或沒連上時記下的播放，也能在 ListenBrainz 頁補交。
- **聽到多少才算一次，你來定**：按 Last.fm 預設的 50%，或者 75%、90%，或者整首播完才算；短於 30 秒的曲目算不算也能選。Last.fm 和 ListenBrainz 各設一份。也可以把某個播放器排除在其中一邊外面，它播的歌就不會進那一邊的記錄。
- **這份記錄在歌詞視窗裡也看得到**：沒在播歌的時候，視窗會顯示聆聽總覽，而不是一片空白（後面細說）。兩邊都連著時，用「統計來源」選讀哪一邊。

### 桌面浮動歌詞、選單列歌詞、動態島、觸控列、完整歌詞視窗
- **播放器可以多選，也可以自動偵測**。Apple Music、Spotify 和 Kaset 透過「自動化」權限讀取；QQ 音樂、網易雲音樂、酷狗音樂（Apple 晶片 Mac 上的 iPad 版、概念版也行）、酷我音樂、波點音樂、汽水音樂、KKBOX、街聲、Amazon Music、洛雪音樂走 macOS 的 MediaRemote，不需要權限。在設定裡隨意組合，或者留在自動偵測，macOS 顯示哪個在「正在播放」就跟哪個。
- **Apple Music 電台也能用**。電台裡每首歌的歌詞都跟得上；主持人說話的時候顯示電台名稱和台標，不會停在上一首。電台有自己的時間偏移，常聽的電台調一次就好。
- **瀏覽器裡的播放器也能用**。把慣用的瀏覽器配對一次，YouTube Music 或 Spotify 網頁版就跟別的播放器一樣，歌詞按網頁自己的進度列走。從 Chrome、Edge 或 Brave 安裝成 App 的 YouTube Music、Spotify 也一樣。有個一鍵自我檢測，能先告訴你這個瀏覽器到底能不能被控制。Firefox、Zen 等採用 Firefox 核心的瀏覽器也能用，先安裝 [Lyrimuse 擴充功能](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/)就行。播廣告時動態島會變黑，顯示還剩多久、這是第幾則廣告；YouTube Music 的廣告還會出現一顆跳過按鈕，也可以設成自動略過。
- **怎麼顯示，你來選**（可以同時開好幾種，也可以都不開）：
  - 桌面浮動歌詞：拖到哪裡就停在哪裡，也可以固定在螢幕頂部置中，或者 Dock 上方置中，遊戲無邊框全螢幕時也蓋得住；
  - 動態島膠囊：貼在螢幕頂部，可以從「預設」「極簡」「貼頂」「完整」四套樣式預設集起步，也能存自己的；「歌詞放在」可選下方、瀏海兩側的兩耳、選單列那一行正中，或者不顯示。可以顯示專輯封面，還能把封面模糊後鋪在背景裡，指標壓上歌詞列時可以變淡、讓點擊穿到下層，開啟後還能在鎖定畫面上顯示。展開後頂部那排快捷按鈕能自己排，長按或按右鍵就能就地增刪、換位，其中「打開選單列面板」會把面板彈在動態島正下方；點音浪能切換輸出裝置、調整音量；
  - 觸控列歌詞：有觸控列的 MacBook Pro 上，目前這句跟著唱到的地方捲動，想要的話還能顯示封面和播放控制，在輸入框裡打字時還能自動收起、露出輸入法候選字；
  - 歌詞視窗：照著 Apple Music 歌詞頁做的，大小可調，左右兩欄，模糊的封面鋪底，整首歌詞跟著捲到目前這句；Apple Music 有動態封面的專輯，封面也會動；在 Spotify 上有循環短片（Canvas）的歌，背景換成這段短片。歌詞逐字填色，字重、已唱顏色和對齊方式都能自己調整；在 HDR 螢幕上，「HDR 高亮」還能讓已唱的部分亮過一般白色。字級縮放、間距、未唱變暗、模糊幾根滑桿能調歌詞多大、多疏，沒在唱的那幾行有多淡多糊；讀音和譯文還能各自設定字體、粗細和顏色。
- **選單列歌詞（文字模式）**：目前這句直接顯示在選單列上。句子太長會捲動顯示，不會截成半句（想截斷也可以改回去）。還能多加一行，顯示下一句、譯文或讀音，動態島膠囊也可以這樣。
- **選單列面板，像「控制中心」一樣自己排**：點選單列圖示打開，裡面是正在播放的歌、播放控制和一格格的元件。格子可以拖移、調整大小、加入或移除，長按就能調對應的設定，底列也能自己排，這些格子在設定視窗裡也能排；還可以用快速鍵打開面板、用鍵盤操作。
- **拖進度列就能跳**，歌詞視窗和動態島上都行。
- **隨機、循環、喜歡和音量**，在歌詞視窗裡就能調，播放器允許的都接上了：Apple Music、Spotify、Kaset、QQ 音樂、酷我音樂、波點音樂、Amazon Music 和瀏覽器裡的 YouTube Music，各自支援其中幾項或全部；網易雲音樂、酷狗音樂、酷我音樂、波點音樂、汽水音樂和洛雪音樂支援喜歡。動態島展開後也有喜歡按鈕，還能綁快速鍵。
- **一鍵打開這首歌的頁面**：在「⋯」選單或簡介面板裡按一下。Apple Music 直接在 App 裡打開，Spotify 跳到正在播的這首，KKBOX 在它自己的 App 裡打開這首歌、專輯或歌手；QQ 音樂、汽水音樂、Spotify、Amazon Music 和 YouTube Music（用 Kaset 播的時候）打開歌曲、專輯或歌手的網頁，網易雲音樂打開歌曲的網頁。連結是查歌詞時找好的，或是從播放器自己存在你 Mac 上的資料裡讀的，不用再搜尋。
- **沒在播歌的時候**，歌詞視窗會顯示今天和本週聽了多少、「那年今日」，還有一份帶封面的最近播放，按一下就跳到 Apple Music 裡對應的專輯或歌手頁。
- **迷你歌詞視窗**：一張小卡片，單行只放目前這句、雙行加上下一句、多行整頁捲動；背景、文字顏色、字體、粗細和已唱顏色都單獨調整，逐字的卡拉OK效果也能單獨關掉。
- **網頁歌詞：手機、平板當副螢幕，或放進直播。** 在別的裝置的瀏覽器裡打開歌詞視窗，當副螢幕用；允許的話還能在網頁上控制播放、點歌詞跳轉。「OBS 輸出」把浮動歌詞做成透明背景的瀏覽器來源，疊到直播畫面上。兩者都只在這台 Mac 上能開啟，打開「允許區域網路存取」後，別的裝置掃 QR 碼就能連上。
- **歌曲、專輯和歌手簡介**：在歌詞視窗或展開的動態島上點歌名、歌手名、專輯名就能看。專輯和歌手的內容來自 Apple Music，Apple Music 沒有時依序改用汽水音樂（用汽水播放的歌，僅限中文介面）、酷狗音樂（用酷狗播放的歌，僅限中文介面）、網易雲音樂（僅限中文介面）、YouTube Music 上的維基百科條目（依介面語言）或 Last.fm 的；歌曲簡介來自 QQ 音樂（僅限中文介面）或 Last.fm。
- **外觀隨你改**：字體（跟隨系統，或者匯入自己的 .ttf / .otf）、字級、文字／背景／陰影顏色（可以存成主題，也可以讓文字顏色跟著專輯封面變）、浮動視窗寬度，還有沿著歌詞流動的彩虹色。
- **螢幕快照、螢幕錄製、螢幕分享時自動隱藏**，你自己照樣看得見，別人看不到。
- **暫停時自動收起**，不會一直佔著桌面。純音樂、沒有歌詞或有 App 全螢幕時也可以讓開，浮動歌詞還能跟著你正在用的那個視窗換到它所在的螢幕。

### 日常用起來的細節
- **繁體中文、簡體中文、英文、日文、韓文、西班牙文、法文、德文、義大利文、巴西葡萄牙文、越南文、俄文、烏克蘭文、泰文、土耳其文、印地文介面**，切換馬上生效，不用重新啟動。翻譯有不順的地方歡迎提 PR，各語言的翻譯規範在 `lyrimuse/Localization/`。
- **macOS 26 上用液態玻璃。** 設定、選單列面板、歌詞視窗、歌詞管理和設定引導都換成了液態玻璃，其中大部分還能固定淺色或深色，不跟著系統。
- **全域快速鍵**，從隱藏全部歌詞到喜歡目前這首，每個常用動作都能綁，預設一個鍵都不佔，用哪個你自己決定。每個動作也有對應的 `lyrimuse://` 連結，捷徑、Raycast、Alfred 都能呼叫，捷徑還能透過連結取回正在播放的歌（[URL Scheme 說明](docs/url-scheme.zh-CN.md)）。
- **設定可以搜尋**：在側欄裡打字，會直接捲到對應的那一項並反白，藏在摺疊區裡的也會自己展開。
- **自動更新**：它會自己檢查（也可以在選單列裡手動檢查），在設定的「軟體更新」頁裡安裝，更新說明和進度都在那一頁。想嘗鮮可以打開「接收測試版更新」。下載好的更新會在你離開、沒在放歌時自己裝好；下載好放滿一天還沒裝，或者關了自動下載時查到新版本，選單列圖示上會出現一個圓點，還會發一則通知。
- **跟播放器一起啟動**，每個播放器單獨設定，兩個方向都行：打開 Lyrimuse 時順便打開播放器，打開播放器時順便打開 Lyrimuse；還可以在它跟著的播放器都退出以後，自己也跟著退出。
- **靜默啟動**：不想一啟動就跳出視窗的話，打開它，啟動時只留選單列圖示。
- **換新 Mac**：把整套設定匯出，再到新電腦上匯入就行。出了問題還能一鍵匯出診斷資訊。

### 附加功能（可選）

<details>
<summary>ListenBrainz 同步、Discord 狀態、可分享的「正在聽什麼」網頁、日報 / 週報 / 月報 / 年度小結</summary>

下面這些預設都關著，想用哪個就在設定裡打開哪個：

- **同時同步到 [ListenBrainz](https://listenbrainz.org)**。每次播放都用同一份讀到的播放狀態，分別送給 Last.fm 和 ListenBrainz，兩邊的記錄不會對不上。有 Last.fm Pro 時，iPhone 上經 Last.fm 記下的播放也會自動轉進 ListenBrainz，Mac 和 iPhone 的記錄就合成了一份。以前的 Last.fm 歷史也可以從匯出的檔案匯入。ListenBrainz 頁跟 Last.fm 頁一樣有統計、排行榜和足跡，還能刪掉一筆聆聽，ListenBrainz 整點後生效。可以暫停提交，期間的播放記在本機，之後補交。沒送出去的聆聽進待重送佇列，稍後再送。ListenBrainz 有自己的一份「提交聆聽的播放器」（跟 Last.fm 那份分開），能補交本機記下的播放；ListenBrainz 網站上連著 Spotify 或正從 Last.fm 匯入、每首會記兩次時也會提醒你。
- **一個能分享出去的「正在聽什麼」網頁**：即時播放、歷史記錄、留言牆、表情回應、訪客計數、Top10 歌手排行榜、黑膠唱片效果、深淺色主題，傳到聊天軟體裡還會展開成預覽卡片。效果展示和從零搭建的步驟見 **[網頁玩法教學](https://github.com/Yudaotor/nowplaying-workers#readme)**。
- **日報、週報、月報和年度聆聽小結**，推播到你設定的管道，可以同時設定多個（Bark、ntfy、Server酱、飛書、釘釘、企業微信、Telegram、Discord、Slack，或通用 Webhook）。每個管道都能傳送測試，推播記錄裡看得到是否送達。
- **在 Discord 上顯示你正在聽的歌**。個人檔案和好友列表裡顯示你在用的播放器、歌名、歌手、專輯封面和進度條，點歌名、歌手打開這個播放器網站上對應的頁面；專輯那一行可以換成正在唱的這句歌詞，還能加最多兩個按鈕。封面角上可以帶 Lyrimuse 或播放器的小圖像，暫停時留著的話換成暫停圖像。哪些播放器算、暫停時留不留、角標放什麼，都可以自己選；也可以只顯示播放器、不寫是哪首歌，還能暫時隱藏一段時間。

ListenBrainz 和 Discord 在設定側邊欄最上方 Last.fm 下面的「關聯平台」裡，網頁推送在「實驗室」裡，推播提醒是側邊欄裡跟其他分類並列的一項。每張卡片都附有分步說明：去哪申請 API Key 或權杖、怎麼連線帳號、怎麼拿到推播平台的 Webhook 位址。只有網頁那項單獨寫了一份教學，而且也不是非架不可：只設定好 ListenBrainz，網頁就已經能顯示即時播放和歷史記錄，不用部署 Cloudflare Worker。想要留言牆、表情回應、訪客計數、Top10 歌手排行榜和更快的更新，再照著教學部署一個。

</details>

**自訂歌詞來源（實驗功能）。** 在「設定 › 實驗室 › 自訂歌詞來源」裡，可以選擇本機的一個 JavaScript 檔案，或貼上指令碼的 https 網址，把它新增為歌詞來源，之後 Lyrimuse 尋找歌詞時會連同內建來源一起查詢它。新增前會列出指令碼宣告要存取的主機和它要接收的曲目 ID，確認後才會新增。每個來源在獨立的受限程序中執行，只能存取這些主機；在它的詳細資訊面板裡可以輸入歌名測試。指令碼可以附帶設定項目（例如自架伺服器的網址和存取權杖），由你在來源的詳細資訊面板裡填寫；其中的憑證儲存在鑰匙圈中，由 Lyrimuse 填入送往指令碼所宣告主機的請求，不交給指令碼。指令碼也可以請你選擇一個資料夾，讀取其中的 .lrc、.ttml、.txt 歌詞檔案。這些同樣在新增前列出。除了歌詞，指令碼還可以提供歌曲頁面的連結、封面和歌手名的常用寫法，其中封面和歌手名在 Lyrimuse 沒有從別處取得時使用。比對演算法選「順序優先」時，已啟用的來源可以排在順序中的任意位置。歌詞由它自己提供、並非轉發其他歌詞來源的來源，可以在詳細資訊面板開啟「獨立來源」（預設關閉），讓它與其他歌詞來源互相印證。從網址新增或指令碼自帶更新網址的來源，啟用期間、以及被自動停用後，每天最多自動檢查一次更新（可以關閉「自動檢查更新」），也可以隨時按下「檢查更新」；發現新版本只會提示，是否更新由你決定，新版本要求更多權限時需要重新確認。帶有簽章的指令碼，Lyrimuse 會記下它的公開金鑰，之後只接受同一把金鑰簽章的更新。來源連續發生錯誤或記憶體用量過高時會自動停用，並在清單中寫明原因；已取得的歌詞保留，在「歌詞 › 來源」裡重新勾選即可恢復，離線和對方伺服器故障時發生的錯誤不計入。對方伺服器告知當日只剩 100 次以內時，剩下的次數留給正在播放的歌曲和手動搜尋，背景查詢暫停到額度重置。新增數量不限，最多同時啟用 10 個。儲存庫附帶兩個範例指令碼：LRCLIB 和自架伺服器範本，可以直接使用，也可以作為編寫的起點，寫法請見[編寫說明](docs/plugins/README.zh-CN.md)（簡體中文）。其他指令碼由你自行選擇和新增，Lyrimuse 不對其進行審核；指令碼本身的問題請聯絡其作者。此功能仍在實驗階段，指令碼介面可能在後續版本中變更。

## 快速開始

Lyrimuse 的發布包用的是專案自己的簽章憑證，不是 Apple 開發者 ID，所以下面哪種裝法都用不到 Apple 開發者帳號。代價是第一次打開時，Gatekeeper 會提示「來自身分不明的開發者」。用 Homebrew 裝（方案 A）會自動處理掉；用其他方式裝的話，看到這個提示是正常的，不是 bug，方案 B 裡寫了怎麼一次解決。

### 方案 A：用 Homebrew 安裝（推薦）

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

安裝過程中會自動清掉這次的 Gatekeeper 隔離標記，不需要額外操作。`brew install` 跑完，直接從 `/Applications`（或者 Spotlight）打開 Lyrimuse 就行。以後有新版本，`brew upgrade --cask lyrimuse` 同樣能自動處理。

### 方案 B：手動下載預先建置的版本

1. 去 [Releases 頁面](https://github.com/Yudaotor/lyrimuse/releases) 下載。**先看清自己是哪種 Mac**（左上角  → 關於這台 Mac →「晶片」：`Apple M…` 是 Apple Silicon，`Intel Core…` 是 Intel）：

   | 你的 Mac | 下載這份 |
   | --- | --- |
   | Apple Silicon（M1 及以後） | `Lyrimuse-*-macos-apple-silicon.dmg` 或 `.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg` 或 `.zip` |
   | 兩種都有，想用同一份安裝 | `Lyrimuse-*-macos-universal.dmg` |

   dmg 按兩下掛載後把 `Lyrimuse.app` 拖移到旁邊的 `Applications` 上；zip 解壓後把 `Lyrimuse.app` 拖移進 `/Applications`。兩種格式裝出來完全是同一個 App，zip 還附帶一份 `.sha256`，想核對下載完整性就在同一目錄裡跑 `shasum -c Lyrimuse-*.zip.sha256`。

   前兩份各自只含對應晶片的程式碼，按自己的 Mac 選一份就行。`-universal` 兩種都有，一般不需要，適合給多台不同晶片的 Mac 統一安裝。它的體積大約是前兩份的兩倍，在 Apple Silicon 的 macOS 27 及以後還可能因為含 Intel 程式碼而提示「需要更新 App」（Apple 要在 macOS 28 移除 Rosetta；App 本身沒問題）。

   **兩種架構都有 App 內自動更新。** 更新來源裡為同一個版本登記了兩條，各自對應一種架構：Apple Silicon 收到 `-apple-silicon` 那份，Intel 收到 `-intel` 那份，Sparkle 按機器自己挑，你不用管。裝了 `-universal` 的，下次自動更新會換成這台 Mac 對應晶片的那份。（v1.4.0 及更早只服務 Apple Silicon，Intel 使用者當時得回這個頁面手動下載。）
2. 第一次打開時 macOS 會拒絕執行，提示「Lyrimuse 已損毀，無法打開」或「來自身分不明的開發者」。用下面任何一種方式解鎖一次即可：

   - **終端機指令（推薦，永遠有效）：**
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     然後正常打開即可，每份下載只需要做一次。
   - **系統設定 → 隱私權與安全性：** 先試著打開一次（會被攔下），再打開**系統設定 → 隱私權與安全性**，捲到最底部，按 Lyrimuse 警告旁邊的「強制打開」，對話框裡再確認一次。
   - **按右鍵 → 打開（只適用於 macOS 14）：** 在 Finder 裡按右鍵 `Lyrimuse.app`，選擇「打開」，對話框裡再確認一次。macOS 15 起蘋果取消了這個辦法。

   只對你真正信任的建置版本執行這幾條指令，比如這個儲存庫自己 Releases 頁面下載的，或者你自己建置的那份。

### 不管選哪種方案

從 `/Applications` 打開 Lyrimuse，首次啟動的設定引導會帶你完成：選播放器（Apple Music、QQ 音樂、網易雲音樂、酷狗音樂、酷我音樂、波點音樂、汽水音樂、KKBOX、街聲、Amazon Music、Spotify、Kaset、Pear Desktop、Aeri、Spotube、Reamp、VOX、Pine Player、foobar2000、Cog、Swinsian、Plexamp、MyGo Music、Audirvana、Serato DJ、IINA、Any Listen、VLC、洛雪音樂、微信讀書、Apple Podcast，或者自動偵測），選了 Apple Music、Spotify、Kaset、VOX、Swinsian、Audirvana 或 VLC 的話再授予對它的「自動化」權限（其他幾個讀取基本曲目資訊不需要權限），以及啟用它的歌詞引擎（在背景常駐，這樣就算把視窗關掉，歌詞／封面也會持續解析）。走完引導歌詞馬上就會顯示出來（更多建置選項見 [lyrimuse/README.md](lyrimuse/README.md)）。

看歌詞只需要這些。上面那些附加功能，之後想用了再到設定裡打開就行。

<details>
<summary><b>把安裝交給 AI</b></summary>

如果你的 Mac 上跑著能執行終端機指令的 AI 助理（Claude Code、Codex CLI、Gemini CLI 等），把下面這段話**原樣**貼給它，方案 A／B 的所有步驟它都會替你做完。這段話只允許它安裝這一個 App，全程不用 `sudo`，也不碰系統級安全設定：

```text
請在這台 Mac 上安裝 Lyrimuse——一個開源的 macOS 選單列歌詞 App
（https://github.com/Yudaotor/lyrimuse），嚴格按以下規則執行：

1. 首選路徑（如果有 `brew`）：
     brew tap yudaotor/lyrimuse
     brew trust --cask yudaotor/lyrimuse/lyrimuse
     brew install --cask lyrimuse
   如果這台機器的 Homebrew 沒有 trust 子指令，跳過那一行——舊版本不需要。
2. 沒裝 Homebrew 的話，不要替我安裝 Homebrew。改走手動路徑：先用 `uname -m`
   確認晶片架構，去 https://github.com/Yudaotor/lyrimuse/releases 下載最新版本
   對應的檔案——arm64 下載 `Lyrimuse-v<版本>-macos-apple-silicon.zip`，x86_64 下載
   `Lyrimuse-v<版本>-macos-intel.zip`——用同處提供的 `.sha256` 檔案驗證
   （`shasum -c`），解壓後把 `Lyrimuse.app` 移進 /Applications，然後只對這
   一個 App 清除 Gatekeeper 隔離標記：
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
3. 安全紅線：全程不用 `sudo`（這裡沒有任何一步需要它）；絕不執行
   `spctl --master-disable` 或任何全域關閉 Gatekeeper 的操作；除
   /Applications/Lyrimuse.app 外不得對任何東西清除隔離標記。
4. 除非我明確要求，不要從原始碼建置。
5. 啟動它（`open -a Lyrimuse`），並確認在執行（`pgrep -x lyrimuse` 能印出 PID）。
6. 首次啟動會彈出設定引導——那部分由我自己按：告訴我它會讓我選播放器、
   （選了 Apple Music、Spotify、Kaset、VOX、Swinsian、Audirvana 或 VLC 時）
   授權對它們的「自動化」取用、以及啟用背景的歌詞引擎，然後把控制權交還給我。
最後用中文回報你做了什麼、有沒有失敗的步驟。
```

</details>

<details>
<summary><b>自己建置</b></summary>

**一次性前置依賴**（已經裝過的可以跳過）：

```bash
xcode-select --install
brew install go
```

第一條裝 Xcode 的 Command Line Tools，`swift --version` 能跑就說明已經裝過。第二條裝 Go，任何 ≥1.21 的版本都行，`build.sh` 會自動切到 1.27.4。

裝好之後，`build.sh` 會一次性把 App 和它的歌詞引擎都建置好：

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

預設只建置目前這台機器的架構，`./build.sh --universal` 建置 arm64 + x86_64 兩種都有的包。

`build.sh` 最後會把包裡每個二進位檔的架構列出來，跟目標不符（缺一半、或多帶了一份）都會回報。發佈資產不要手工打，用 `./package.sh`，它自己會把兩種架構各建置一次、各出一套 zip + sha256 + dmg，再出一個兩種都有的 dmg，架構不符直接拒絕打包。

除了 Apple Music、Audirvana 和 Serato DJ，其他播放來源（包括自動偵測）都額外需要 [ungive/media-control](https://github.com/ungive/media-control)。本機沒裝的話 `build.sh` 會自動用 Homebrew 裝一次，這一步也不需要你自己動手。

</details>

## 常見問題

### Mac 上怎麼讓 Apple Music 的歌詞浮動在桌面、一直置頂？
在設定裡打開桌面浮動歌詞就行。它浮在所有視窗上面，切換桌面也會跟著。可以拖到任何位置，也可以固定在螢幕頂部置中，或者 Dock 上方置中。歌詞帶逐字時間軸的話，唱到哪個字就亮到哪個字。螢幕快照、螢幕錄製和螢幕分享時可以讓它只有你自己看得見，暫停時也能自動收起。其他播放器和網頁播放器都一樣，支援哪些見[下面這一問](#只支援-apple-music-嗎spotifyqq-音樂網易雲音樂能用嗎)。

### Spotify 的歌詞能顯示在 Mac 選單列上嗎？
可以。打開選單列文字模式，目前這句歌詞就顯示在選單列上，Spotify 和其他支援的播放器都可以。句子太長會捲動，不會被截斷；還能多加一行，顯示下一句、譯文或讀音。不用登入 Spotify 帳號。Lyrimuse 會請求一次控制 Spotify 的「自動化」權限，有了它進度才精確，播放按鈕也才能用；不給的話歌詞照樣顯示，只是進度改從 macOS 的 MediaRemote 讀，可能差一秒左右。

### QQ 音樂、網易雲、酷狗、汽水音樂能顯示逐字歌詞嗎？
可以，只要歌詞本身帶逐字時間軸。網易雲、QQ 音樂、酷狗、汽水音樂、AMLL 和 Apple Music 的歌詞大多有，這些會一個字一個字地亮；只有逐行時間的就整行亮。用哪個播放器聽，也不影響去哪裡找歌詞：在汽水音樂裡播放的歌，如果 QQ 音樂那份逐字歌詞分數最高，最後用的就是它。

### 裝這個需要 Apple 開發者帳號嗎？
不需要。發布包用的是專案自己的簽章憑證，不是 Apple 開發者 ID，你不需要開發者帳號，這個專案也沒有。第一次打開要過一下 Gatekeeper 也是這個原因，見上面的「快速開始」。

### Mac App Store 上有嗎？
沒有。用 Homebrew 裝（上面的方案 A），或者到 [Releases 頁面](https://github.com/Yudaotor/lyrimuse/releases) 下載（方案 B）。不管哪種，之後的更新都在 App 裡完成。

### Lyrimuse 免費嗎？
免費。它是 GPL-3.0 開源的，沒有付費版，沒有 App 內購買，也不用註冊帳號。Last.fm 這些帳號連不連都隨你。如果它幫到了你、想支持一下，可以在 [GitHub Sponsors](https://github.com/sponsors/Yudaotor) 上贊助，或者用支付寶、微信[請作者喝杯咖啡](https://yudaotor.github.io/donate/)。

### QQ 音樂、網易雲音樂、汽水音樂失去系統媒體焦點時還能控制嗎？
能。瀏覽器裡的影片這類 App 占著系統的「正在播放」時，系統的播放鍵會落到它身上；這時 Lyrimuse 改按 QQ 音樂、網易雲音樂、酷我音樂、MyGo Music、Cog 自己選單列裡，汽水音樂、波點音樂播放列上，IINA 音樂模式視窗裡，或 Any Listen 播放列上的播放 / 暫停、上一首、下一首，播放器留在背景。這要「輔助使用」權限（設定 → 播放器），沒授權時按這幾顆鍵會打開那一頁；這時拖移進度列跳轉不了。macOS 27.3 起這項權限在 **系統設定 → 隱私權與安全性 → 覆蓋系統與App防護**，可以允許全部 App，也可以只允許選取的播放器；27.0～27.2 那一頁叫 **裝置控制和資料取用**，更早的版本叫 **輔助使用**。VLC 則改發它自己的 AppleScript，要「自動化」權限。

### 只支援 Apple Music 嗎，Spotify、QQ 音樂、網易雲音樂能用嗎？
都能用，另外還有酷狗音樂、酷我音樂、波點音樂、汽水音樂、KKBOX、街聲、Amazon Music、YouTube Music 播放器 Kaset、開源的 YouTube Music 桌面用戶端 Pear Desktop、用 Rust 寫的原生 YouTube Music 用戶端 Aeri（原名 ytm-rs）、曲庫由外掛提供的開源音樂用戶端 Spotube、仿 Winamp 的 Reamp、主打無損和高解析音質的本機播放器 VOX、免費且格式支援很全的本機播放器 Pine Player、從 Windows 移植來的老牌本機播放器 foobar2000、連遊戲音樂和 tracker 模組格式都能播的開源本機播放器 Cog、為大型曲庫設計的本機播放器 Swinsian、播放自建 Plex 伺服器曲庫的 Plexamp、播放本機檔案並靠外掛接入其他音源的開源播放器 MyGo Music、面向發燒友的高解析音訊播放器 Audirvana、專業 DJ 常用的 DJ 軟體 Serato DJ、基於 mpv 的開源影音播放器 IINA、開源的洛雪音樂、開源的私人音樂播放器 Any Listen、VideoLAN 出品的開源全能播放器 VLC、聽書用的微信讀書和 macOS 內建的 Apple Podcast（單集不當作歌曲，但「Podcast」已快取逐字稿的單集會逐字顯示逐字稿，需要完整磁碟取用權限），一共三十一個播放器，還有瀏覽器裡的網頁版 YouTube Music / Spotify；也可以交給自動偵測，macOS 顯示哪個在「正在播放」就跟哪個。Spotify 的 Podcast 單集會顯示單集名稱、節目名稱和封面，Spotify 有同步逐字稿的單集還會逐字顯示逐字稿。Apple Music、Spotify、Kaset、VOX、Swinsian、Audirvana 和 VLC 需要「自動化」權限（Spotify、Kaset、VOX 和 Swinsian 用它取得精確進度、控制播放；Audirvana 不向系統「正在播放」回報，曲目、進度和播放控制全靠它；VLC 只用它調音量，以及在別的 App 佔著「正在播放」時控制播放），其他二十四個透過 macOS 的 MediaRemote 讀取基本曲目資訊，不需要權限；QQ 音樂、網易雲音樂、酷狗音樂、酷我音樂、波點音樂、汽水音樂和 Amazon Music 的隨機、循環、喜歡這類按鍵，以及 Reamp、foobar2000 和 Cog 的隨機、循環和音量，要「輔助使用」權限；Pine Player 回報的進度只到整秒，Lyrimuse 用這項權限讀它介面上的進度條校準。IINA 開播時回報的進度會慢零點幾秒，同樣用這項權限讀它視窗裡的進度條校準。它的音樂模式視窗開著時，循環按鈕和失去系統媒體焦點時的播放 / 暫停、上一首、下一首也靠這項權限按視窗裡的鍵。Any Listen 的隨機、循環、喜歡按鈕和失去系統媒體焦點時的播放 / 暫停、上一首、下一首，同樣靠這項權限按它播放列上的鍵。VLC 的隨機、循環按鈕，以及讀取它的播放清單提前查好接下來幾首的歌詞，也用這項權限，只在 Lyrimuse 已有這項權限時才啟用，不會為 VLC 另外請求授權。用 KKBOX、街聲、Amazon Music、洛雪音樂或 Any Listen 播放時，它們自己存下的這首歌詞也會拿來比較，Lyrimuse 不會向這幾家發出任何請求。

### KKBOX、Amazon Music 在 Mac 上能顯示桌面歌詞嗎？
可以。這兩家都透過 macOS 的 MediaRemote 讀取，不用給權限，歌詞和其他播放器一樣能顯示在桌面浮動視窗、選單列、動態島膠囊和歌詞視窗裡。如果 KKBOX 或 Amazon Music 自己已經存了這首歌的歌詞，也會拿來一起比較，並且額外加分。Lyrimuse 不登入這兩家的帳號，也不向它們發出請求。其他歌詞來源照樣會查，哪家的版本更好（例如帶逐字時間軸），就用哪家的。


### 能搭配洛雪音樂使用嗎？
可以。洛雪音樂透過 macOS 的 MediaRemote 讀取，不用給權限。用它播放時，它自己存下的這首歌詞（平台有逐字的就帶逐字）也會拿來比較，並且額外加分；正在播的清單裡接下來那幾首會提前查好歌詞。Lyrimuse 只讀它存在你 Mac 上的資料，不向它發出任何請求。

### 有能用的 YouTube Music 桌面播放器嗎？
有：[Kaset](https://github.com/sozercan/kaset)，一個開源的 Mac 原生 YouTube Music 播放器。Kaset 透過「自動化」權限讀取，進度精確，也能控制播放，YouTube Music 自己的歌詞也會列入候選。開源的桌面用戶端 [Pear Desktop](https://github.com/pear-devs/pear-desktop) 也可以，透過 macOS 的「正在播放」讀取，不需要額外權限。用 Rust 寫的原生用戶端 [Aeri](https://github.com/grapedjuice/ytm-rs)（原名 ytm-rs）同樣可以。在瀏覽器裡聽 YouTube Music 同樣可以，見下文。

### Mac 桌面歌詞是什麼效果？
就像桌面上的卡拉 OK。目前這句浮在所有視窗上面，歌詞帶逐字時間軸的話，唱到哪個字就亮到哪個字，需要的話譯文或讀音跟在原文旁邊。字體、字級、文字／背景／陰影顏色和寬度都能調，文字顏色還可以跟著專輯封面變。同樣的歌詞也能放進選單列、瀏海下的動態島膠囊，或者一個仿 Apple Music 的完整歌詞視窗，幾種可以同時開。

### 沒有瀏海的 Mac 也能用動態島膠囊嗎？
可以。在沒有瀏海的螢幕上（例如舊款 MacBook 或外接顯示器），膠囊會貼在螢幕頂部置中，跟選單列一樣高。放在哪個螢幕上，可以在設定裡選。

### 沒有網路能看歌詞嗎？
找過一次歌詞的歌就能看，歌詞已經快取在你的 Mac 上了。第一次幫一首歌找歌詞，還有線上翻譯，都需要網路。

### 我的資料會傳到外面嗎？
找歌詞時，得把正在播的這首歌拿去問各個歌詞來源：網易雲、QQ、酷狗、酷我、咪咕、LRCLIB、LyricFind、Deezer、AMLL、汽水音樂、VIBE、Genie、PetitLyrics、Zing MP3、Megalobiz、Better Lyrics、Unison，連了帳號的話還有 Apple Music。新增並啟用自訂歌詞來源後，尋找歌詞時這首歌的資訊也會交給你新增的指令碼，指令碼宣告並經你確認後還包括播放器提供的曲目 ID 和其他歌詞來源為這首歌找到的曲目 ID；指令碼只能存取它宣告的主機。你為指令碼填寫的設定項目和所選資料夾中的歌詞檔案，也可能被它傳送到這些主機。封面、Apple Music 連結和歌曲的署名從 iTunes Search 查，歌手的其他寫法從 MusicBrainz 查。少數歌的歌名在各平台寫法不同、別的辦法都對不上時，會從已找到的歌詞裡取最多兩句，作為搜尋關鍵字發給網易雲；在「歌詞來源」裡關掉網易雲就不會發。機器翻譯預設關閉；打開「無譯文時自動翻譯」後先在本機翻譯，本機翻不了的句子才會送給線上翻譯（預設先 Google 網頁翻譯，再 MyMemory）。Microsoft、DeepL、小牛翻譯、用你自己 API Key 的 Google 和 AI 模型，只有你在「翻譯來源」裡設定好才會收到歌詞。你的聆聽記錄、快取的歌詞和設定都存在你 Mac 上的檔案裡，除非你自己連上 Last.fm、ListenBrainz 或那個可選的網頁中繼。匿名使用資料（版本、開了哪些功能、當機摘要，不含歌名和帳號）預設每天傳送一次，可以在 設定 › 關於 裡關掉。完整清單見下面的「[授權與版權說明](#授權與版權說明)」。

### 能標日文／韓文讀音，或者翻中文嗎？
可以。讀音是一行一行判斷的，幾種語言混著唱的歌，只會在該標的行上標，粵語歌還會標粵拼，閩南語歌標閩南語讀音；日文可以標羅馬拼音，也可以只給漢字標平假名。翻譯優先用歌詞來源自帶的社群翻譯，沒有就用本機或線上的機器翻譯，可以翻成 20 種語言。

### 支援哪些 macOS 版本？
macOS 14 Sonoma 以上（Sequoia、Tahoe 以及更新的版本都可以），Apple Silicon 和 Intel 都支援。Apple 系統翻譯需要 macOS 15 Sequoia 以上；macOS 14 要在本機翻譯，在「翻譯來源」裡打開 Bergamot。

### 支援 Intel Mac 嗎？
支援，有單獨的安裝包（見上面方案 B）。從 v1.5.0 起，Intel 版也能在 App 裡自動更新，有新版本時跟 Apple Silicon 一樣會提示你。

### 瀏覽器裡播放的 YouTube Music / Spotify 網頁版能顯示歌詞嗎？
可以。在設定裡把慣用的瀏覽器配對一次，YouTube Music 或 Spotify 網頁版就能像別的播放器一樣用。歌詞跟著網頁自己的進度列走，不是估出來的；配對之前還能一鍵自我檢測，先看看這個瀏覽器能不能被控制。Firefox、Zen 等採用 Firefox 核心的瀏覽器要先安裝 [Lyrimuse 擴充功能](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/)。

### Mac 上能把 Apple Music 的播放記錄同步到 Last.fm 嗎？
可以，這是它除了歌詞之外的另一半。在設定裡一鍵連上 Last.fm，Apple Music（以及其他支援的播放器）的每次播放都會記錄上去，還會即時顯示「正在播放」。每次播放都先記在本機，所以連上之前聽的歌也不會遺漏，連上以後點「補交」就能把大約兩週內的傳上去。聽到多少算一次可以選 50%、75%、90% 或者整首播完，某些播放器可以排除在外，也可以同時送到 ListenBrainz。

### 怎麼確保配對到的歌詞是對的？
它不會哪個來源先回傳就用哪個。所有來源回傳的結果放在一起，按同一套標準評分：歌名、歌手、專輯、時長對不對得上，再加上有沒有逐字時間軸這類品質因素，分數最高的勝出。每首歌都能看到這個過程：有個面板列出每份候選的分數，以及最後那份為什麼勝出。之後要是某個來源出了更乾淨、更完整的版本，Lyrimuse 可以自動換過去；你親手選的歌詞會被鎖定，不會被自動替換。手動搜尋裡也顯示同樣的分數和標註，選錯版本一眼就能看出來。

### 歌詞不同步或者找錯了怎麼辦？
時間對不上，就幫這首歌調個偏移，以後再播這首都會記住。歌詞不對或者版本不對，就打開手動搜尋，所有歌詞來源的結果連同分數都列在那裡；你選中的那份會被鎖定，自動配對不會再換掉它。任何一首歌的歌詞也都能在「歌詞管理」裡自己修改。

### 能把歌詞存成 .lrc 檔案嗎？
本來就存著。每首找到歌詞的歌都有一份逐行時間的 `.lrc`；有譯文、讀音的，另外還有 `.tr.lrc` 和 `.roma.lrc`。逐字時間軸單獨存一份，預設是 TTML；可以在設定裡改成 `.yrc`（網易雲的 YRC 格式）、增強 LRC、QRC 或 KRC，方便其他播放器讀，也可以幾種同時存。檔案放在 `~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/`，位置可以在設定裡改。

### LyricsX 還在維護嗎？Lyrimuse 和 LyricsX、Lyric Fever 有什麼差別？
LyricsX 最後一個版本是 2022 年 4 月的 v1.6.3，支援 macOS 10.11 以上，能搭配 Apple Music、Spotify 和幾個老牌播放器使用。Lyric Fever 主要做 Spotify 和 Apple Music，需要 macOS 15 以上。Lyrimuse 需要 macOS 14 以上，另外支援 QQ 音樂、網易雲音樂、酷狗、酷我、波點音樂、汽水音樂、KKBOX、街聲、Amazon Music、Kaset、Pear Desktop、Aeri、Spotube、Reamp、Pine Player、foobar2000、Cog、Plexamp、MyGo Music、Serato DJ、IINA、Any Listen、VLC、微信讀書、洛雪音樂和瀏覽器裡的播放器，能逐行標拼音、粵拼、台羅、日文和韓文的羅馬拼音，以及俄文、泰文等另外十八種語言的讀音，還能把播放記錄（scrobble）送到 Last.fm / ListenBrainz，並在本機統計你的聆聽數據。逐項查證過的對照表見[對比頁](docs/lyrics-apps-comparison.zh-CN.md)（簡體中文）。

## 疑難排解

歌詞出不來時，先在設定的「歌詞來源」裡按「測試」，看看是哪個來源連不上。還解決不了的話，用「匯出診斷」匯出一份診斷資訊，附在 [issue](https://github.com/Yudaotor/lyrimuse/issues) 裡。診斷裡已經附上了背景服務的完整自我檢查結果。

<details>
<summary>命令列自我檢查</summary>

同樣的檢查，也可以在終端機裡跑：

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

加 `-local-only` 不連線，加 `-json` 輸出 JSON。

</details>

## 回報問題

- **問題與建議**：在 App 裡打開設定 › 關於 › 回報問題，或在選單列圖像上按右鍵，選擇「輔助說明」›「回報問題…」。會打開 GitHub 的新增 issue 頁面，版本、系統與正在使用的播放器已經填好，選一類填寫即可：問題回報、歌詞搜不到或不對、想支援一個播放器、功能建議。
- **某首歌的歌詞不對**：在歌詞管理裡打開這首歌的「搜尋候選歌詞」，按一下左下角的「找不到正確的歌詞？到 GitHub 回報」，歌名、歌手、專輯、目前使用的歌詞來源與有結果的來源會一併帶上。
- **使用上的疑問**：到討論區的[問答分類](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a)提問。
- **與其他使用者交流**：加入 [Discord 伺服器](https://discord.gg/N7gVy66Gp3)、[Telegram 群組](https://t.me/lyrimuse) 或 [QQ 群](https://qm.qq.com/q/Nb4TlwfnQy)（群號 791558369），也可以在裡面提問、回報問題與提出建議。中文使用者在 Discord 有獨立的「中文交流」頻道與「反馈」論壇。
- **沒有 GitHub 帳號**：寄信到 yudaotor@qq.com。設定 › 關於 裡「回報問題」那一行的郵件圖像會自動附上版本與系統資訊，按右鍵可拷貝位址。
- **安全性問題**：依 [SECURITY.md](SECURITY.md) 的方式私下回報，不要公開提交 issue。

## 解除安裝

用 Homebrew 裝的，一條指令就夠，背景的歌詞引擎會一起停掉：

```bash
brew uninstall --cask lyrimuse
```

設定、歌詞快取、記錄檔和鑰匙圈裡的憑證也想刪掉，就用 `brew uninstall --zap --cask lyrimuse`。

手動裝的，**光把 `Lyrimuse.app` 拖進垃圾桶不算解除安裝乾淨**，背景的歌詞引擎還註冊在系統裡。先下載解除安裝指令碼，看一眼裝了什麼：

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`：停掉背景服務，資料留著
- `zsh uninstall.sh --purge`：連設定、快取、記錄檔一起刪，刪之前會列清單並要求輸入 `yes`

最後把 `Lyrimuse.app` 拖進垃圾桶。

## 授權與版權說明

- **Lyrimuse 本身以 [GPL-3.0](LICENSE) 授權。** 隨 App 一起發佈的開源元件與詞典資料（media-control、Sparkle、KeyboardShortcuts、OpenCC、rime-cantonese 與 taibun 詞典）各自保留原授權條款，全文見 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)；這個檔案也打進了 App 包裡，**設定 → 關於 → 第三方授權**能直接打開。
- **歌詞、封面與曲目資訊的版權歸各自的權利人所有。** Lyrimuse 只做檢索、快取與顯示：公開歌詞介面回傳什麼，就存在你自己 Mac 上的 `~/Library/Application Support/me.yudaotor.lyrimuse/` 裡給你自己看，快取隨時可以在「歌詞管理」裡刪，或者直接刪掉那個檔案夾。歌詞只經你自己開啟的功能離開這台 Mac：送往 ListenBrainz 的收聽紀錄帶著這首的歌詞，網頁中繼把目前歌詞推到你自己的正在播放頁，Discord 狀態可以顯示正在唱的那句，線上備援翻譯把要翻的句子送給翻譯服務。只有一種情況例外，它屬於找歌詞本身：網易雲歌詞來源開著、別的辦法都對不上這首歌的歌名時，會從已找到的歌詞裡取最多兩句，作為搜尋關鍵字發給網易雲。Megalobiz 的歌詞經它的公開介面取得，介面只限個人、非商業使用：Lyrimuse 只查你在聽或自己搜尋的歌，從不批次下載它的曲庫；歌詞視窗的歌曲資訊、網頁歌詞、「歌詞管理」和搜尋歌詞裡，來源 Megalobiz 都連到這首歌在 megalobiz.com 上的歌詞頁。Better Lyrics 的歌詞讀自這款開源瀏覽器擴充功能的公開快取，不帶 API 金鑰；它快取的歌詞大多原本來自 Apple Music。[Unison](https://unison.betterlyrics.org/) 的歌詞來自它的公開介面，不帶 API 金鑰；顯示它的歌詞時都會註明「Lyrics from Unison」和提交者，它撤下某份歌詞後，本機存的那份也會刪掉。這些歌詞不傳送到 ListenBrainz、網頁中繼和 Discord。
- **Lyrimuse 是獨立的開源專案**，與 Apple、騰訊（QQ 音樂）、網易（網易雲音樂）、酷狗、酷我、抖音（汽水音樂）、KKBOX、Amazon（Amazon Music）、中國移動（咪咕音樂）、Spotify、Kaset、洛雪音樂、Google（YouTube Music、Google 翻譯）、Microsoft、DeepL、小牛翻譯、Last.fm、ListenBrainz、MusicBrainz、LRCLIB、LyricFind、Deezer、Naver（VIBE）、KT（Genie）、SyncPower（PetitLyrics）、VNG（Zing MP3）、Megalobiz、Better Lyrics、Unison、AMLL、SponsorBlock 均無隸屬、合作或背書關係。這些名稱和商標歸各自所有者，這裡提到它們只是為了說明支援哪些播放器、歌詞來源和用到的服務。
- **會離開你 Mac 的只有這些。** 每一筆對外請求都記進本機稽核記錄檔（只記網域和操作名，不記參數和憑證），「匯出診斷資訊」裡能看到。點開看每一類：

<details>
<summary>查歌詞</summary>

解析歌詞時把歌手、歌名、專輯（部分來源還帶時長）發給上面十八個歌詞來源；在「歌詞來源」裡關掉的來源不再用來找歌詞，已經快取的歌詞照常使用。其中三家在開著時還有別的用途，關掉後同樣不再發。網易雲用來查這首歌所在專輯的曲目表；找到歌詞的來源太少時，還會按歌手、專輯和歌名查這首歌在網易雲登記的歌名，這樣仍沒查到、手上又已有歌詞文字時，取其中最多兩句作為搜尋關鍵字發給網易雲。QQ 音樂用來查歌手的常用寫法（只發歌手名）、這首歌的 QQ 音樂頁面連結和備用封面（發歌手和歌名，找到後按 QQ 音樂的歌曲 ID 取詳情）；播放器沒報歌手時只發歌名。Apple Music 的曲庫用來查這首歌的原文歌名、署名和演唱語言，發的是歌曲的 ISRC 或 Apple Music 曲目 ID，用匿名身分，不需要連接帳號。MusicBrainz 和 iTunes Search 不是歌詞來源，沒有開關。MusicBrainz 按歌手名查：每遇到一位名字裡沒有漢字的新歌手查一次中文名，歌詞沒找全時再查這位歌手登記的其他寫法（Last.fm 智慧比對在 Last.fm 曲庫裡找不到這首歌的正式條目時也會這樣查，同時把歌手和歌名發給 iTunes Search；歌手名是中文、日文或韓文時，還會發給 YouTube Music 搜尋，找這位歌手的英文署名）；連上 Last.fm 後，排行榜裡的歌手還會按 MusicBrainz ID 查國家／地區和相關連結，排行榜裡的專輯按歌手的 MusicBrainz ID 加專輯名查這張專輯的 Spotify 連結。查到這張專輯後，為了替排行榜裡的歌曲配上 Spotify 連結，還會按這個 Spotify 專輯 ID 請求 Spotify 公開的專輯嵌入頁（open.spotify.com），不需要登入；這一項同樣只在連上 Last.fm 後才有。

</details>

<details>
<summary>封面、歌手簡介和曲目資料</summary>

Lyrimuse 還會在背景核對快取裡的歌，用來認出同一首歌的不同版本和寫法：按 ISRC 問 MusicBrainz，按 Apple Music 曲目 ID 問 Apple Music 曲庫，按網易雲歌曲 ID 問網易雲，發出去的只有這些編號，歌詞來源關著時也照常進行。iTunes Search 收到的是歌手、歌名和專輯（已知 Apple Music 曲目或專輯 ID 時按 ID 查）：每首新歌查一次封面和 Apple Music 連結，播放器沒報專輯時補專輯名，歌詞沒找全時再到幾個地區的商店核對這首歌的署名和原文歌名；App 的封面與閒置頁也把歌手加歌名發給它。用 Kaset 或 Pear Desktop 放歌時,它們報的封面從 YouTube Music 的圖床(googleusercontent.com)下載,每條新的影片 ID 還會發給 YouTube Music 問一次是不是 Podcast 單集(Podcast 不當成歌)。用 Aeri 播歌時，認得出的影片 ID 同樣問一次；開了它的 Stream Deck 連線時，Lyrimuse 只連這台 Mac 上 Aeri 自己的連接埠。開了洛雪音樂的開放 API 時，Lyrimuse 只連這台 Mac 上洛雪自己的連接埠；系統那邊沒有這首的封面時，按洛雪給的位址下載一次。專輯介紹和歌手簡介按 Apple Music 的專輯 ID、歌手 ID 請求它們的公開頁面，不需要登入 Apple 帳號；介面是中文、Apple Music 又沒有歌手簡介或專輯介紹時，還會按這首歌在網易雲音樂的歌曲 ID 查它的署名和所在專輯，再按歌手 ID、專輯 ID 取網易雲的歌手介紹、專輯介紹，同樣不需要登入；介面是中文時，歌曲簡介還會按這首歌在 QQ 音樂的歌曲 ID 請求它的歌曲詳情，也不需要登入；用 QQ 音樂播歌時，不論介面語言，每首都會按同一個 ID 問一次歌曲詳情，用來認出有聲書、有聲節目（它們照常顯示字幕，但不記收聽、不當成歌）。歌手的出生日期或成立時間、音樂類型按歌手 ID 向 Apple Music 的曲庫查，用匿名身分。網易雲的歌手介紹和專輯介紹、QQ 音樂的歌曲簡介，還有 Apple Music 曲庫的這一項，在對應的歌詞來源關著時不再請求，已經取到的照常顯示。Apple Music 沒有這張專輯的動態封面時，會按這張專輯在 QQ 音樂的專輯 ID 詢問它有沒有動態封面；有的話，歌詞視窗開著時按影片 ID 請求影片位址，從 QQ 音樂的影片伺服器（tencentmusic.com）下載這段影片，同樣不需要登入。QQ 音樂也沒有時，會按這首在網易雲的歌曲 ID 詢問網易雲，用的是網易雲發給未登入訪客的訪客身分，不需要你的帳號；影片從網易雲的影片伺服器（126.net）下載。用酷狗播歌時，還會把歌手和歌名送到酷狗網頁版的搜尋，找出這首的網頁歌曲頁，不需要登入。用酷我音樂播歌、它沒報這首的專輯時，會把歌手和歌名送到酷我的搜尋，再按搜到的專輯 ID 問一次這張專輯的資訊，用來認出故事、有聲書這類說話內容（它們不記收聽、不當成歌），不需要登入。用波點音樂播歌時，出於同樣的目的，會按這首歌所在專輯的酷我 ID 問一次，每張專輯只問一次，同樣不需要登入。歌詞視窗的 Spotify Canvas 背景只讀 Spotify 存在你 Mac 上的快取，不向 Spotify 要；找到的短片從 Spotify 的圖床（canvaz.scdn.co）下載一次，送出去的只有短片網址。專輯介紹、歌手簡介還會按歌手名加專輯名在 YouTube Music 搜尋這張專輯（用 Kaset 或 YouTube Music 網頁版播放的歌直接用播放器給的專輯、歌手 ID），再取它專輯頁、歌手頁上的維基百科介紹；用汽水音樂播放的歌，按汽水給的專輯、歌手 ID 請求它們的公開分享頁。這兩處都不需要帳號。介面是中文時，用波點音樂播放的歌、洛雪音樂播放的來自酷我的歌，會按這首歌在酷我的 ID 查出它的專輯、歌手 ID，再按這兩個 ID 請求酷我的專輯介紹、歌手介紹，同樣不需要登入。用酷狗音樂播放的歌，引擎會按正在播放的檔案向酷狗問一次它屬於哪張專輯；介面是中文時，再按這張專輯的 ID 請求酷狗的專輯介紹、按專輯歌手的 ID 請求歌手介紹，同樣不需要登入。

</details>

<details>
<summary>翻譯</summary>

機器翻譯備用（預設關，且只在裝置端 Apple 翻譯不可用時）會把**歌詞內文**分塊先送給 Google 網頁翻譯，還沒翻出來的再送給 MyMemory；送給 MyMemory 的請求附一個隨機產生的電子郵件參數，不是你的。下載 Bergamot 翻譯模型（功能預設關）時從 Mozilla 的伺服器取檔案，對方看得到你的 IP 和選了哪種語言。以上是預設順序：在「翻譯來源」裡可以調整順序、逐個開關，連線的來源全部關掉後，歌詞不會為翻譯送出去。Microsoft Translator、DeepL 和小牛翻譯也在這張列表裡，預設關；打開後輪到它時，歌詞內文也會送給它，同時帶上你填的 API Key；Key 存在 macOS 鑰匙圈裡。列表裡的 Google 翻譯也可以填你自己的 Google Cloud Translation API Key：填了以後輪到 Google 時，歌詞內文和這把 Key 先送給 Cloud Translation API（translation.googleapis.com），Key 被拒或連不上時才改送 Google 網頁翻譯；這把 Key 同樣存在鑰匙圈裡。「AI 模型」那一列同樣預設關閉：歌詞內文（填了 API Key 時連同 Key）送給你填的 OpenAI 相容位址，例如 OpenAI、Gemini、Claude、DeepSeek、OpenRouter、Groq；填的是這台 Mac 上執行的模型（Ollama、LM Studio）時，歌詞不會離開你的 Mac。這把 Key 也存在鑰匙圈裡。

</details>

<details>
<summary>MV 片段、網域解析和檢查更新</summary>

YouTube Music 播放 MV 時，會把影片 ID 的 SHA-256 雜湊前 4 碼送給 SponsorBlock，查出 MV 裡不是音樂的片段、讓歌詞對上畫面——SponsorBlock 憑這幾碼分辨不出是哪支影片。系統 DNS 解析不了歌詞來源的網域時改走 DNS over HTTPS，解析請求發給 Cloudflare（1.1.1.1）和 Google（8.8.8.8）。「關於」頁最多每 6 小時向 GitHub API 查一次 Star 數，開啟「接收測試版更新」後最多每小時查一次 Release 列表；檢查更新只從 GitHub Releases 或作者的鏡像 dl.yudaotor.me 拉 appcast 和更新包（軟體更新 › 更新來源；自動模式在中國大陸先試鏡像），不上報系統資訊。用內建 API Key 連著 Last.fm、這把 key 開通了 Pro 時，Last.fm 頁最多每 6 小時從同一個鏡像讀一個小檔案來顯示 Pro 到期日，請求裡不帶任何你的資訊。

</details>

<details>
<summary>匿名使用資料</summary>

「傳送匿名使用資料」預設開著（設定 › 關於 › 診斷與資料，首次啟動的歡迎頁上也能關）：每天最多一次，傳給作者自己的伺服器（telemetry.yudaotor.me，跑在 Cloudflare Worker 上），內容是本機隨機產生的安裝 ID、這台是新安裝的還是從舊版本升級上來的、Lyrimuse 和 macOS 的版本、晶片、Mac 機型識別碼（如 `Mac17,3`）、內建螢幕有瀏海時瀏海的尺寸、螢幕是否支援觸控、瀏海附近高於一般視窗的系統視窗的層級、位置和尺寸（只回報蘋果內建程序的名稱）、介面語言和系統語言、系統設定裡的地區、開著哪些功能（顯示方式、勾選的播放器、關掉了哪幾個內建歌詞來源、比對演算法選的是哪一種、譯文和讀音開關、「在 Dock 中顯示」「登入時啟動」「測試版更新」開了沒、連沒連 Last.fm 這類帳號、信任了哪些第三方播放器和瀏覽器（只傳 bundle id）、網頁版配了哪些平台、是用 Homebrew 安裝的還是直接下載的、逐字時間軸存成哪幾種格式（TTML、YRC 這類）、改過預設值的設定項名稱（不含改成了什麼）、多選一的設定（如選單列圖像樣式）選的是哪一項、動態島的寬度、展開寬度和字級各落在哪一級距、勾選的播放器缺哪些權限），軟體更新的狀態（自動檢查和自動下載並安裝開了沒、已下載好的更新等了多久、上次檢查更新的結果、上次檢查和上次下載各用了哪個更新來源、更新來源設的哪一檔、Lyrimuse 是從「應用程式」檔案夾、磁碟映像檔、被系統暫時搬到別處的副本還是其他位置執行的（不含路徑）、這次執行了多久），以及前幾天在哪些播放器裡放過歌、卡頓次數（每天前幾次另附概況：卡了多久、啟動或喚醒後多久、最近用的播放器、開著哪些 Lyrimuse 視窗、設定視窗開著時停在哪一頁、卡住期間這頁排了幾次版面、系統溫度狀態和記憶體壓力、這段期間 Lyrimuse 從磁碟讀回記憶體分頁的次數、當時 Lyrimuse 占用記憶體的級距、主執行緒在卡頓期間用掉的 CPU 時間、當時在等什麼還是排隊等處理器以及優先順序是多少、Lyrimuse 自己的卡頓檢查晚了多久、是不是用除錯連結刻意造成的測試卡頓、當時是否鎖定螢幕、螢幕關閉或被系統調低了優先順序、離上次解鎖多久，以及主執行緒呼叫堆疊：系統函式名稱和 Lyrimuse 內的程式碼偏移，還有正在執行的程式的建置 ID；沒恢復的卡頓另帶最多四條其他執行緒的呼叫堆疊，形式相同，附執行緒或佇列名稱）及其中鎖定螢幕或被調低優先順序時的次數，Lyrimuse 視窗版面配置反覆重算被系統打斷的次數（哪個視窗、視窗類別名稱、版面配置階段），打開歌詞視窗、手動選用歌詞、調時間偏移、分享歌詞卡、寫入歌曲檔案、展開動態島各幾次（展開動態島另傳其中幾次是手指點開的），放過的歌裡拿到逐字、逐行、純文字歌詞，純音樂和沒找到歌詞的各幾首，沒找到的裡沒有歌詞來源回應、有來源收錄但沒有歌詞、哪個來源都沒有這首的各幾首，逐字、逐行、純文字那幾首各來自哪個歌詞來源，逐字和逐行的是讀自本機還是連網取得的，有歌詞的依歌詞判斷的語言各幾首；Lyrimuse 或歌詞引擎當機時，還會傳一份當機摘要（例外類型和訊號、系統給出的終止原因（路徑已去掉，裡面可能有視窗的位置和尺寸）、當機發生在哪一天、呼叫堆疊上的函式名稱（路徑已去掉）、當機程式的建置 ID、當時開著哪幾種 Lyrimuse 視窗、設定視窗開著時停在哪一頁，以及是不是用除錯連結刻意造成的測試當機）。隨前幾天的活動一起，還會傳 Lyrimuse 和歌詞引擎每天用到的最高記憶體、平時常駐的記憶體、每執行一小時用掉的 CPU 時間，以及歌詞視窗和設定視窗每天在螢幕上看得見多久，都只傳級距（例如 200–400 MB），不傳確切數字。還會依播放器傳歌詞時間偏移的級距：這個播放器上顯示過帶時間軸歌詞的有幾首，每首歌最後的偏移是當天手動調的、沿用之前校準的還是電台那一檔，往提前還是延後、落在哪一級（不到 0.3 秒、0.3–1 秒、1–3 秒、3 秒以上），以及設定裡這個播放器用的時間軸偏移落在哪一級，同樣不傳確切數字。還會依天數寫入歌曲檔案的結果，「自動寫入歌曲檔案」和「寫入歌曲檔案…」分開數：寫成了幾次、幾次換掉了其他軟體寫的歌詞、幾次略過或沒寫成，原因只傳類別（例如檔案在雲端硬碟裡、格式不支援），格式或標籤無法寫入時另傳副檔名（例如 M4P），不傳檔名和路徑。新安裝的那天（升級上來的不算），另傳一次當天的小結：引導走到了哪一步、有沒有走完，有沒有偵測到播放器、播過歌、顯示過歌詞、打開過歌詞視窗，播了幾首歌、其中幾首沒找到歌詞（只傳級距），引導裡要的每項權限是給了、拒了、問過還沒有結論，還是略過了。不傳歌名、歌手、專輯、本機路徑、帳號名稱和憑證；伺服器不存 IP，只記 Cloudflare 依 IP 判斷的國家或地區。關掉後什麼都不傳。

</details>

<details>
<summary>你連接的帳號：Last.fm、ListenBrainz、Discord</summary>

除此之外只有你主動連線的 Last.fm、ListenBrainz、推播平台和網頁中繼（中繼的 Top10 歌手頁會向 Deezer 查歌手頭像）。開啟 Discord 設定裡的「在 Discord 上顯示」後，歌名、歌手、專輯、播放器名稱、播放進度、封面網址和這首歌、這位歌手的頁面連結（開啟的話，還有正在唱的這句歌詞和你那幾個按鈕的連結）會交給你 Mac 上的 Discord，由它顯示在你的個人檔案上；封面優先用播放器自己給的網址、你自己網頁中繼上已有的那張，或網易雲 / QQ 音樂 / Apple Music 上跟本機封面是同一張圖的網址（引擎換上本機封面時下載一次那邊的縮圖來核對）；都沒有時按 Apple Music 曲目或專輯 ID（沒有就按歌手加歌名）向 iTunes 查一張；播放的是影片、仍然沒有時用這支影片在 YouTube 上的截圖網址；用 Apple Music 播放時，中繼上已有封面也照樣按曲目 ID 問一次，要的是歌手頁；連上之後，設定裡顯示的 Discord 頭像（戴著頭像框時連同頭像框，畫在預覽裡）從 Discord 的圖片伺服器（cdn.discordapp.com）下載；打開設定裡的 Discord 頁時，預覽按狀態裡那張封面的網址下載這張圖來畫。

</details>

<details>
<summary>封面太小時換清晰的</summary>

本機封面太小時，引擎會下載網易雲 / QQ 音樂 / Apple Music 上的那張、播放器自己記著的那張（含 KKBOX、Amazon Music 的圖床，以及洛雪音樂、波點音樂的封面所在的酷我、咪咕圖床）、以及各歌詞來源結果裡帶的封面（如酷狗、汽水音樂、Deezer 的圖床）的縮圖，比對是不是同一張圖；網址裡沒寫尺寸的，還會取圖片開頭量一下尺寸——送出去的只有這張圖的網址。

</details>

<details>
<summary>網頁歌詞和 OBS 輸出</summary>

開啟「網頁歌詞」或「OBS 輸出」（都預設關）後，這台 Mac 上會提供一個網頁（連接埠預設是 3939 和 3940）；不開「允許區域網路存取」時只有這台 Mac 能開啟，開了之後同一網路裡拿到連結（帶隨機金鑰）的裝置能看到目前的歌詞、封面和進度，開了「允許遠端控制」還能控制播放。它不主動往外送任何東西。

</details>

<details>
<summary>自訂歌詞來源</summary>

新增並啟用自訂歌詞來源（在實驗室裡，預設沒有任何來源）後，尋找歌詞時會把這首歌的歌名、歌手、專輯、時長和已知的 ISRC，連同介面語言、你選的譯文語言和已知的歌曲語言，交給你新增的每個指令碼；指令碼只能向它宣告的主機送出請求，送出哪些內容由指令碼決定。指令碼還可以宣告要接收曲目 ID：新增前顯示的「曲目 ID」一列會列出它要的種類，你確認後，Lyrimuse 尋找正在播放的歌曲和排在它後面的歌曲的歌詞時，會把播放器提供的對應 ID 一併交給這個指令碼。共十種：Apple Music 曲庫裡的曲目 ID、Spotify 曲目 ID、YouTube 影片 ID、Amazon Music 的 ASIN，以及網易雲音樂、QQ 音樂、汽水音樂、酷狗、酷我和 KKBOX 的歌曲 ID，只給指令碼宣告過、Lyrimuse 當時已知的那幾種；它們來自播放器和它儲存在本機的資料，Lyrimuse 不會為此連線查詢。指令碼收到哪一種 ID，也就知道這首歌是用哪個服務播放的。ISRC 也可能透露這一點：播放器這邊只有 Spotify 和 Amazon Music 會提供它。指令碼還可以宣告要接收其他歌詞來源找到的 ID，顯示在「其他來源的 ID」一列：你確認後，在同樣這些查詢裡，它還會收到內建的網易雲、QQ 音樂來源這一次為這首歌找到的歌曲 ID。對應的來源關著或沒找到這首歌時沒有，Lyrimuse 也不會為此多送請求。其他查詢（換用歌手名或歌名的其他寫法重查、背景查詢、手動搜尋和「測試」按鈕）仍只送出上面那些歌曲資訊；不想提供曲目 ID，可以不新增宣告了它的指令碼，或者關閉、刪除這個來源。指令碼可以要求為已經採用它歌詞的歌曲重新取一次歌詞（例如它開始提供更多內容時）：這樣的歌曲再次播放時，Lyrimuse 會向它再取一次，送出上面那些歌曲資訊和它當初為這首歌傳回的搜尋結果。指令碼傳回的歌詞可以附帶封面網址，網址須在它宣告的主機上。Lyrimuse 會從這個網址下載圖片：沒有從別處找到封面、用它作封面時；本機封面太小時，下載它來比對是不是同一張圖的更清晰版本，是的話改用它。歌詞管理在指令碼的結果旁顯示封面時（例如搜尋歌詞）也會下載它。這些下載都只連到它宣告的主機，來源關著時不下載。這個位址本身不會送給 ListenBrainz 和 Discord，網頁中繼顯示的是引擎下載後傳到你的中繼上的那一份。指令碼可以宣告設定項目，由你在來源的詳細資訊面板裡填寫：文字類的值以明文儲存在這台 Mac 上，指令碼可以讀取；憑證儲存在登入鑰匙圈中，每個來源一個項目，移除來源時一併刪除，Lyrimuse 不把它的值交給指令碼，只依指令碼的要求填入送往它所宣告主機的請求標頭。指令碼還可以宣告要讀取一個資料夾：你選定後，指令碼可以讀取這個資料夾及其兩層以內子資料夾中 .lrc、.ttml、.txt 檔案的名稱（含子資料夾名稱）、大小、修改時間和內容，並可能把它們傳送到它宣告的主機；資料夾的位置和其中的其他檔案不會交給它。用「貼上網址…」新增來源時，Lyrimuse 按你填寫的 https 網址下載指令碼；檢查更新時，向指令碼指定的更新網址（未指定時為新增時的網址）再下載一次：在你按下「檢查更新」或「更新…」時，以及「自動檢查更新」開著（預設開啟）時對每個已啟用或被自動停用的來源每天最多一次。這幾種請求只帶 Lyrimuse 的版本號，不含 Cookie、帳號、歌曲和裝置資訊，也不含已安裝指令碼的版本。匿名使用資料不含這些指令碼的名稱、位址和主機，它們取得的歌詞只合併記為一類。

</details>

## 專案結構

本儲存庫就是 App 本身：

- [`lyrimuse/`](lyrimuse) —— App 本體（Swift，SwiftUI + AppKit）
- [`lyrimuse-engine/`](lyrimuse-engine) —— 背景引擎，負責解析歌詞／封面並餵給 App（Go）；建置時自動打包進 App

<details>
<summary>可選的網頁體驗：兩個兄弟儲存庫</summary>

可選的網頁體驗拆在兩個獨立的兄弟儲存庫裡，想 fork 哪個都不用碰 App：

| 儲存庫 | 角色 |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | 可分享的「正在聽什麼」網頁本體，外帶一份可直接 fork 的模板 |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | 網頁背後的 Cloudflare Worker 中繼 + 即時 README 徽章，配完整的從零搭建教學 |

```
本儲存庫 (App + 歌詞引擎)  ──推送──▶  nowplaying-workers (中繼)  ◀──讀取──  nowplaying (網頁)
```

</details>

## 致謝

感謝 [LyricsX](https://github.com/ddddxxx/LyricsX)，它讓人看到了 Mac 上的桌面歌詞可以做成什麼樣子。

<details>
<summary>Lyrimuse 用到的開源專案和社群資料</summary>

- [media-control](https://github.com/ungive/media-control) 與 [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)：讀取 macOS 的「正在播放」
- [Sparkle](https://github.com/sparkle-project/Sparkle)：App 內更新
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts)：全域快速鍵
- [OpenCC](https://github.com/BYVoid/OpenCC)：簡繁轉換
- [rime-cantonese](https://github.com/rime/rime-cantonese)：粵拼
- [taibun](https://github.com/andreihar/taibun) 與 [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase)：閩南語台羅
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db)：社群校對的逐字歌詞
- [LRCLIB](https://lrclib.net)：開放的同步歌詞庫
- [Better Lyrics](https://better-lyrics.boidu.dev/)：開源瀏覽器擴充功能的公開歌詞快取
- [Unison](https://unison.betterlyrics.org/)：Better Lyrics 營運的開放社群歌詞庫，資料按 Unison Community License 1.0 使用
- [SponsorBlock](https://sponsor.ajay.app)：MV 裡非音樂片段的標註

</details>

各自的授權條款全文見 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)。
