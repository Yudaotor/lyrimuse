<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Lyrimuse icon">

# Lyrimuse

**Macのために生まれ変わったデスクトップ歌詞**

[![ダウンロード](https://img.shields.io/badge/%E3%83%80%E3%82%A6%E3%83%B3%E3%83%AD%E3%83%BC%E3%83%89-%E6%9C%80%E6%96%B0%E7%89%88-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-1%E8%A1%8C%E3%81%A7%E3%82%A4%E3%83%B3%E3%82%B9%E3%83%88%E3%83%BC%E3%83%AB-555?style=for-the-badge&logo=homebrew&logoColor=white)](#はじめに) [![公式サイト](https://img.shields.io/badge/%E5%85%AC%E5%BC%8F%E3%82%B5%E3%82%A4%E3%83%88-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/ja/)

**言語 / Language:** [English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-Hant.md) | **日本語** | [한국어](README.ko.md) | [Español](README.es.md) | [Français](README.fr.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português (Brasil)](README.pt-BR.md) | [Tiếng Việt](README.vi.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | [Türkçe](README.tr.md) | [हिन्दी](README.hi.md) | [Bahasa Indonesia](README.id.md)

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

https://github.com/user-attachments/assets/88b951ee-4ecf-4985-b1cb-eee6afdd5510

<p align="center">Lyrimuseが気に入ったら、もっと多くの人に見つけてもらえるよう、<a href="https://github.com/Yudaotor/lyrimuse">スター</a>⭐をお願いします</p>

<p align="center"><a href="#機能">機能</a> · <a href="#はじめに">インストール</a> · <a href="#よくある質問">よくある質問</a> · <a href="#トラブルシューティング">トラブルシューティング</a> · <a href="#アンインストール">アンインストール</a> · <a href="#ライセンスと著作権">プライバシーと著作権</a></p>

Lyrimuseは、macOS向けのオープンソースのデスクトップ歌詞アプリです。メニューバーに常駐し、曲の再生に合わせて歌詞を単語ごとにハイライトします。表示場所は、すべてのウインドウの最前面に浮かぶフローティング表示、メニューバー、ノッチ下のDynamic Island風カプセル、Touch Bar、そして独立した歌詞ウインドウから選べます。Apple Music、Spotify、Amazon Music、YouTube MusicアプリのKasetなど31のプレーヤーと、ブラウザのWebプレーヤーに対応し、18の歌詞ソースから最も合う歌詞を選びます。必要なら翻訳やローマ字も表示できます。さらに、Last.fmのリスニングプロフィールを表示し、再生をScrobbleします。

**LyricsXからの乗り換えにも**。LyricsXは2022年4月以降、新しいリリースが出ていません。Lyrimuseは、LyricsXでできたことをカバーしたうえでアップデートを続けており、中国語圏のプレーヤー、KKBOX、StreetVoice、Amazon Music、Kaset、Pear Desktop、Aeri、Spotube、Reamp、Pine Player、foobar2000、Cog、Plexamp、MyGo Music、Serato DJ、IINA、Any Listen、VLC、WeRead、Webプレーヤーにも対応しています。詳しくは、事実確認済みの[LyricsXおよびLyric Feverとの比較](docs/lyrics-apps-comparison.md)をご覧ください。

**インストール**はHomebrewで行えます（Apple Silicon、Intelの両方に対応）。初回起動時のGatekeeperの警告も自動で解除されます。自分でダウンロードしたい場合は、[最新リリース](https://github.com/Yudaotor/lyrimuse/releases/latest)を入手し、[はじめに](#はじめに)をご覧ください。

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.ja.jpg">
  <img src="docs/images/hero-surfaces.ja.jpg" alt="Lyrimuseの歌詞表示 — Apple Music風の歌詞ウインドウ、Dynamic Island風カプセル、単語ごとにハイライトするフローティング表示、メニューバーの歌詞、Touch Barの歌詞">
</picture>

<p align="center"><sub>歌詞の表示方法は5通り：歌詞ウインドウ、Dynamic Island風カプセル、単語ごとにハイライトするフローティング表示、メニューバー、Touch Bar</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Lyrimuseの歌詞エンジン — 歌詞マネージャ、すべての候補をスコア付けした曲ごとの選定パネル">
<p align="center"><sub>歌詞マネージャと、その曲がなぜその歌詞になったのかを全候補のスコア付きで示すパネル</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Lyrimuseのリスニングプロフィール — Last.fmの統計、トップチャート、再生していないときのリスニング概要、年間リスニングヒートマップ">
<p align="center"><sub>Last.fmの数字とチャート、何も再生していないときに表示される概要、そしてGitHub風の年間ヒートマップ</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Lyrimuseの設定 — ライブプレビュー付きの設定画面、Webプレーヤーも選べる複数選択のプレーヤーピッカー、Touch Barの歌詞">
<p align="center"><sub>フローティング歌詞もDynamic Islandも、プレビューを見ながら調整できます。プレーヤーは複数選べて、Touch Barにも歌詞を表示できます</sub></p>

## 機能

> 各機能が設定のどこにあり、インストール直後にオンかオフかは、こちらをご覧ください：**[機能一覧](docs/feature-list.ja.md)**

### 自動でマッチする、単語ごとに同期した歌詞
- **単語ごとのハイライト**が、再生中の曲に遅れずについていきます。
- **18の歌詞ソースを自動で検索**：NetEase Cloud Music、QQ Music、Kugou、Kuwo、Migu、LRCLIB、LyricFind（YouTube Music経由）、Deezer、AMLL（有志が手作業で整えた単語ごとの歌詞データベース）、Soda Music（独自の単語ごとのタイミング）、VIBEとGenie（どちらも韓国語の曲に強い）、PetitLyrics（日本語の曲に強い）、Zing MP3（ベトナム語の曲に強い）、Megalobiz（ユーザーが同期した歌詞、再生中の曲だけを検索）、Better Lyrics（オープンソースのブラウザ拡張機能の公開歌詞キャッシュ）、Unison（ユーザーが共同で作るオープンな歌詞データベース）、そして設定でアカウントを接続すればApple Musicの歌詞も使えます。Apple Musicの歌詞はサブスクリプションが必要で、多くの曲に単語ごとのタイミングがあります。自分で検索する必要はありません。
- **翻訳とローマ字**を元の歌詞の下に表示します。ソースにコミュニティ翻訳があればそれを使います。ない場合は、設定で「翻訳がない場合に自動で翻訳」をオンにすると（デフォルトはオフ）、MacがAppleのTranslationフレームワークで歌詞を翻訳するので、歌詞がコンピュータの外に出ることはありません。それができないときはオンライン翻訳が代わりに使われます。どの翻訳サービスをどの順番で使うかは「翻訳ソース」で選べます。Mac上で翻訳するBergamot、自分のAPIキーで使うMicrosoft、DeepL、Niutrans、Google、自分で接続するAIモデルも加えられます。翻訳先は20言語です。ローマ字は行ごとに判断します。中国語の曲に日本語の行が1行だけあれば、その行にだけ読みが付き、残りの行にピンインが付くことはありません。広東語の曲には、単語単位で読みを判断する粤拼（Jyutping）が付きます。閩南語の曲には歌詞ソースの閩南語の読みが付き、ない場合は台羅（Tâi-lô）が付きます。日本語の曲は、ローマ字の代わりに漢字にだけふりがな（ひらがな）を付けることもできます。さらにロシア語、タイ語、ギリシャ語、ヒンディー語など18言語にも、各言語の公式ローマ字表記またはISO規格に沿った読みが付きます。ふりがな、ピンイン、粤拼のように文字ごとに付く読みは文字の下に表示され、「読みの位置」を「上」にすると文字の上に表示されます。
- **デュエットを歌い手ごとに分けて表示**：ソース（またはAMLLのエントリ）にどの行を誰が歌うかの指定があれば、2人の声を1つのブロックにまとめず、パートごとに分けて表示します。
- **歌詞ウインドウのApple Musicらしい演出**：バックグラウンドボーカルはメインの行の下に別の行で表示し、重なり合うデュエットの行は両方が歌い終わるまで一緒に光り、長く伸ばす英語の単語はApple Musicと同じようにふくらんで輝きます。
- 歌詞の**簡体字・繁体字**を、アプリ自体の言語とは別に設定できます。
- **歌詞マネージャ**で歌詞を整理できます。どの曲の歌詞も閲覧、編集、削除、再検索ができ、まとめて削除したり、広告やポッドキャストが残した空のエントリを片付けたりもできます。1曲だけタイミングがずれていれば、その曲だけずらせます。歌詞がまだない曲はボタン1つですべて再試行でき、フルスキャンをかければ現在のマッチング規則でライブラリ全体の歌詞を選び直します。手で直したものはそのまま残ります。「低信頼度」フィルタには、自動で選ばれた歌詞のうちスコアが最も低いものが並ぶので、1曲ずつ確認できます。.lrcファイルやフォルダごと読み込むこともでき（まだ再生していない曲の歌詞も保存できます）、フォルダを監視させることもできます。ローカルのMP3、M4A、FLACなどのファイルを再生中は、歌詞をファイルに書き込んで、ほかのプレーヤーでも表示させることもできます。
- **1曲に1つの歌詞**：同じ曲を別のプレーヤーや別のリリースで再生しても、1曲として認識されます。それらのエントリは歌詞と手動の編集を共有し、再生回数は合算されます。歌詞マネージャの「同じ曲のエントリ」では、エントリを行ごとに比較し、誤ってマッチしたものを切り離せます。
- **歌詞ウインドウから直接歌詞を修正**できます。別の歌詞を検索したり、曲をマッチし直したり、お使いのテキストエディタで編集したりできます。単語ごとの歌詞を編集しても変わるのは単語だけなので、各単語のタイミングはそのまま保たれます。
- 歌詞がすでにキャッシュされている曲なら**オフラインでも動作**します。

### リスニングプロフィールとScrobble：Last.fmとListenBrainz
- **充実したリスニングプロフィール**：設定サイドバー最上部のLast.fmの行からワンクリックでLast.fmに接続でき（API Keyを申請する必要も、トークンをコピー＆ペーストする必要もありません）、ListenBrainzにはトークンを貼り付けて接続します。今日・過去7日間・全期間の合計、いま再生中の曲、アートワーク付きの最近の再生が見られます。各曲のハートで、そのサービスのLoveを付けたり外したりできます。歌詞ウインドウ、カプセル、Web歌詞には、その曲を何回目に聴いているかを表示できます。デフォルトでは、各再生はLast.fmのカタログ上で一致する曲として送信されるので、デュエットのクレジット、簡体字・繁体字の表記違い、「 - Single」や「(Remastered)」のような末尾があっても、本来の曲ページに記録されます。設定で「そのまま」に切り替えると、プレーヤーが報告した内容をそのまま送ります。ListenBrainzのマッチングモードも同じで、アーティスト名と曲名はLast.fmと同じ表記で送り、MusicBrainzのIDも付けます（[Scrobbleの仕組み](docs/scrobbling.ja.md)）。
- **トップアーティスト、アルバム、曲**をLast.fmでもListenBrainzでも過去7日間・30日間・1年間・全期間で表示し、それぞれ前の期間からどれだけ順位が動いたかも示します。ListenBrainzのランキングは、Last.fmと同じ数え方でこのMacが再生履歴から集計します。アーティストをクリックすると、そのアーティストの曲のうちよく聴いているものが見られます。
- **足跡**は、どちらのサービスのページでも独立したタブです。最初に通算の数字が並びます：最初のScrobbleから何日経ったか、そのうち再生があった日数と1日平均、最も多く聴いた日、現在と最長の連続記録、今年ここまでの合計と過去の年の同じ期間との比較、次のキリのいい節目までの残り。その下には、GitHub風の年間ヒートマップ（日をクリックすると、その日に最もよく聴いた曲が見られます）、時間帯・曜日ごとの聴き方、トップアーティストの出身地、そして過去の同じ日付に聴いた曲を振り返る「過去のこの日」があります。
- **すべての再生はまずMacに保存**されます。Last.fmに接続する前でも同じです。後から接続しても、直近およそ2週間分をワンクリックで送信できます（Last.fmはそれより古い再生を受け付けません）。ListenBrainzの送信を一時停止していた間や未接続の間にMacに残った再生も、ListenBrainzのページから後から送信できます。
- **再生をカウントするタイミングを選べます**：Last.fmのデフォルトと同じ50%、75%、90%、または曲を最後まで聴いたときだけ。30秒未満の曲を数えるかどうかも選べます。どちらもLast.fmとListenBrainzで別々に設定します。特定のプレーヤーをどちらかのサービスから除外して、その再生がそちらの履歴に残らないようにすることもできます。
- 何も再生していないときは、**同じ履歴が歌詞ウインドウにも表示**されるので、空白の画面ではなく概要が見られます（詳しくは後述）。両方のサービスに接続している場合は、「統計の取得元」でどちらを表示するかを選べます。

### フローティング表示、メニューバーの歌詞、Dynamic Island、Touch Bar、または歌詞ウインドウ
- **複数のプレーヤーに対応、自動選択も可能**：Apple Music、Spotify、Kasetはオートメーション権限で読み取ります。QQ Music、NetEase Cloud Music、Kugou Music（Apple Silicon搭載MacではiPad版とKugou Conceptも）、Kuwo Music、Bodian Music、Soda Music、KKBOX、StreetVoice、Amazon Music、LX MusicはmacOSのMediaRemote経由で読み取るため、権限は不要です。設定で好きな組み合わせをオンにするか、自動検出のままにしておけば、macOSが「再生中」として表示しているものに追従します。
- **Apple Musicのラジオにも対応**：ステーションで流れる曲ごとに歌詞が追従します。ホストが話している間は、前の曲ではなくステーションの名前とロゴを表示します。ラジオには専用のタイミングオフセットがあるので、ステーションごとに一度合わせれば、あとは気にする必要はありません。
- **ブラウザのプレーヤーにも対応**：ブラウザを一度ペアリングすれば、YouTube MusicやSpotify Webもほかのプレーヤーと同じように使え、歌詞はページ自体の再生バーに同期します。Chrome、Edge、BraveからアプリとしてインストールしたYouTube MusicやSpotifyも同じように使えます。ブラウザを操作できるかどうかは、ワンクリックのテストで事前に確認できます。FirefoxやZenなど、Firefoxベースのブラウザでも、[Lyrimuse拡張機能](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/)をインストールすれば使えます。広告の間はカプセルが黒くなり、残り時間と、何本中何本目の広告かを表示します。YouTube Musicの広告にはスキップボタンが付き、自動でスキップすることもできます。
- **表示方法を選べます**。どれを組み合わせても、どれも使わなくてもかまいません：
  - デスクトップのフローティング表示。好きな場所にドラッグでき、画面上部中央やDockのすぐ上に固定することもできます。ボーダーレスのフルスクリーンで動いているゲームの上にも表示されます。
  - 画面上部のDynamic Island風カプセル。スタイルのプリセット（デフォルト、ミニマル、上端、フル）から始めることも、自分の設定を保存することもできます。「歌詞の表示位置」では、歌詞をノッチの下、ノッチの両側の耳、メニューバーの行の中央のどこに置くか、または表示しないかを選べます。アルバムアートを表示したり、カプセルの背後にぼかして敷いたりできます。歌詞の行にポインタを重ねると薄くなってクリックを下に通す設定や、ロック画面への表示もできます。展開時の上部に並ぶクイック操作ボタンも自分で配置でき、長押しか右クリックでその場で追加、削除、並べ替えができます。そのうちの「メニューバーのパネルを開く」は、カプセルのすぐ下にパネルを開きます。オーディオ波形をクリックすると、出力装置の切り替えと音量の調整ができます。
  - Touch Bar搭載のMacBook ProではTouch Bar。歌われるのに合わせて行がスクロールし、必要ならアルバムアートと再生コントロールも表示できます。テキストを入力している間は自動でしまい、入力候補が見えるようにもできます。
  - サイズを変えられる歌詞ウインドウ。Apple Musicの歌詞ページを手本にした2カラム構成で、背景にはぼかしたアートワークを敷き、現在の行に合わせて曲全体がスクロールします。Apple Musicにそのレコードのモーションアートワークがあればアルバムアートが動き、曲にループするSpotify Canvasの動画があればそれを背景に表示します。単語は歌われるのに合わせて塗られ、太さ、歌唱済みの色、揃え方は自由に設定できます。HDRディスプレイでは「HDRハイライト」で歌唱済みの部分を白よりも明るく光らせることができます。「文字サイズの倍率」「間隔」「未歌唱行の暗さ」「ぼかし」のスライダで、行の大きさと間隔、まだ歌われていない行をどれだけ暗くぼかすかを調整でき、ローマ字と翻訳にはそれぞれ別のフォント、太さ、色を設定できます。
- **メニューバーの歌詞（テキストモード）**：現在の行がメニューバーに直接表示されます。長い行は途中で切れずにスクロールします（切って表示する方式に戻すこともできます）。2行目に次の行、翻訳、ローマ字を表示でき、カプセルでも同じことができます。
- **コントロールセンターのように並べられるメニューバーパネル**：メニューバーのアイコンをクリックすると、再生中の曲、再生コントロール、タイルのグリッドが開きます。タイルはドラッグ、サイズ変更、追加、削除ができ、長押しでそのタイルの設定を変えられます。下部のバーも並べ替えられ、タイルの配置は設定からも変えられます。ショートカットでパネルを開いて、キーボードで操作することもできます。
- 歌詞ウインドウとカプセルでは、**再生バーをドラッグしてシーク**できます。
- 歌詞ウインドウで**シャッフル、リピート、お気に入り、音量**を直接操作できます（プレーヤーが対応している範囲で）。Apple Music、Spotify、Kaset、QQ Music、Kuwo Music、Bodian Music、Amazon Music、ブラウザのYouTube Musicはそれぞれその一部またはすべてに対応し、NetEase Cloud Music、Kugou Music、Kuwo Music、Bodian Music、Soda Music、LX Musicはお気に入りに対応しています。お気に入りは展開したカプセルにもあり、ショートカットを割り当てることもできます。
- 「⋯」メニューや情報パネルから**曲を元のサービスで開けます**。Apple Musicはアプリで開き、Spotifyは再生中の曲にジャンプし、KKBOXは曲、アルバム、アーティストをKKBOX自身のアプリで開きます。QQ Music、Soda Music、Spotify、Amazon Music、YouTube Music（Kasetで再生している場合）はWeb上の曲、アルバム、アーティストのページを開き、NetEase Cloud Musicは曲のページを開きます。リンクはLyrimuseが歌詞の取得時に見つけたもの、またはMac上のプレーヤー自身のデータから読み取ったものなので、検索する必要はありません。
- **何も再生していないとき**は、歌詞ウインドウに今日と今週の合計、「過去のこの日」カード、アートワーク付きの最近の再生が表示されます。それぞれの再生は、Apple Musicのアルバムやアーティストのページにリンクしています。
- **歌詞ウインドウのミニサイズ**：1行、2行、またはスクロールする歌詞全体を表示する小さなカードです。背景、文字の色、フォント、太さ、歌唱済みの色を個別に設定でき、単語ごとのカラオケ表示はミニサイズだけオフにすることもできます。
- **スマートフォンやタブレット、配信でWeb歌詞**：別のデバイスのブラウザで歌詞ウインドウを開き、セカンドスクリーンとして使えます。許可すれば、再生コントロールやタップでのジャンプも使えます。「OBS出力」を使えば、フローティング歌詞を透明なブラウザソースとして配信に載せられます。どちらもローカルネットワークからのアクセスを許可するまではこのMac内だけで動作し、ほかのデバイスはQRコードを読み取って接続します。
- **曲の解説、アルバムの解説、アーティストの紹介**：歌詞ウインドウや展開したカプセルで曲名、アーティスト名、アルバム名をクリックすると、それぞれの説明を読めます。アルバムの解説とアーティストの紹介はApple Musicから取得し、Apple Musicにない場合はSoda Music（Soda Musicで再生した曲、中国語インターフェイスのみ）、Kugou Music（Kugou Musicで再生した曲、中国語インターフェイスのみ）、NetEase Cloud Music（中国語インターフェイスのみ）、YouTube Musicが表示するWikipediaの記事（インターフェイスの言語）、またはLast.fmから取得します。曲の解説はQQ Music（中国語インターフェイスのみ）またはLast.fmから取得します。
- **見た目を好みに合わせて**：フォント（システムフォント、またはお手持ちの.ttf／.otfファイル）、サイズ、文字・背景・影の色、保存したテーマや現在のアルバムアートから取った色、フローティング表示の幅を変えられます。歌詞の色には流れるレインボーもあります。
- **スクリーンショット、録画、画面共有には映りません**。自分には見えますが、ほかの人には見えません。
- **一時停止すると自動で隠れる**ので、何もしないままデスクトップに居座ることはありません。インストゥルメンタル、歌詞のない曲、フルスクリーンのアプリのときに隠すこともでき、フローティング表示を、使用中のウインドウがある画面に追従させることもできます。

### 日々の使い勝手
- **英語、簡体字中国語、繁体字中国語、日本語、韓国語、スペイン語、フランス語、ドイツ語、イタリア語、ポルトガル語（ブラジル）、ベトナム語、ロシア語、ウクライナ語、タイ語、トルコ語、ヒンディー語**に対応し、切り替えは再起動なしですぐに反映されます。不自然な訳を見つけたら、プルリクエストを歓迎します。各言語のスタイルガイドは`lyrimuse/Localization/`にあります。
- **macOS 26のLiquid Glass**：設定、メニューバーのパネル、歌詞ウインドウ、歌詞マネージャ、セットアップガイドはLiquid Glassで作られており、その多くはシステムに合わせず、ライトまたはダークに固定することもできます。
- すべての操作に**キーボードショートカット**を割り当てられます。すべての歌詞を隠す操作から、曲をお気に入りにする操作まで対応しています。初期状態では何も設定されていないので、キーは自分で選べます。また、すべての操作に`lyrimuse://`リンクがあり、ショートカット、Raycast、Alfredから呼び出せます。ショートカットからなら、リンクで再生中の曲の情報を受け取ることもできます（[URL Scheme](docs/url-scheme.ja.md)）。
- **設定内を検索**：サイドバーに入力すると、該当する行までスクロールしてハイライトし、必要なら折りたたまれたグループも開きます。
- **自動アップデート**：自動で確認するほか、メニューバーから手動で確認することもできます。アップデートは設定の「ソフトウェアアップデート」ページからインストールでき、リリースノートと進行状況もそこに表示されます。ベータ版を受け取るよう選ぶこともできます。ダウンロード済みのアップデートは、Macから離れていて何も再生していないときに自動でインストールされます。ダウンロードから1日たってもインストールされていないとき、または自動ダウンロードをオフにしていて新しいバージョンが出たときは、メニューバーのアイコンに点が付き、通知でもお知らせします。
- **プレーヤーと連動して起動**：プレーヤーごとに、どちら向きにも設定できます。Lyrimuseを開いたときにプレーヤーを開く、プレーヤーを開いたときにLyrimuseを開く、そして必要なら、追従しているプレーヤーがすべて終了したらLyrimuseも終了する、という設定です。
- **サイレント起動**を使えば、ウインドウを一切開かず、メニューバーのアイコンだけで起動できます。
- **新しいMacへの移行**：設定一式を書き出して、新しいMacで読み込めます。問題が起きたときのために、ワンクリックで診断情報を書き出す機能もあります。

### オプションの追加機能

<details>
<summary>ListenBrainz、Discordのステータス、共有できる再生中ページ、日次・週次・月次・年次のまとめ</summary>

以下はすべて、設定でオンにするまでオフのままです：

- **[ListenBrainz](https://listenbrainz.org)にもScrobble**：すべての再生を、プレーヤーの同じ読み取り結果から両方のサービスに送るので、2つの履歴が食い違いません。Last.fm Proがあれば、iPhoneでの再生（Last.fm経由で記録されたもの）もListenBrainzにコピーされるので、2台のデバイスの履歴が2つに分かれず、1つにまとまります。書き出したファイルからLast.fmの履歴を読み込むこともできます。ListenBrainzのページにもLast.fmのページと同じ統計、ランキング、足跡があり、再生を削除することもできます（ListenBrainzでは次の正時に反映されます）。送信は一時停止でき、その間の再生はMacに残るので後から送信できます。送信に失敗した再生はキューで待ち、あとで再送されます。ListenBrainzに送信するプレーヤーはLast.fmとは別に選べます。ListenBrainzがSpotifyに接続済み、またはLast.fmから読み込み中で、すべての曲が二重に記録される場合は通知されます。
- **共有できる公開の「再生中」ページ**：リアルタイムの再生状況、履歴、ゲストブック、リアクション、訪問者カウンター、トップ10アーティストのボード、レコード盤風の見た目、ライト／ダークテーマ、チャットアプリでのきちんとしたリンクプレビュー。スクリーンショット付きの説明は、こちらをご覧ください：**[Web機能ガイド](https://github.com/Yudaotor/nowplaying-workers#readme)**
- **日次・週次・月次・年次のリスニングまとめ**を、好きなだけの送信先に送れます：Bark、ntfy、ServerChan、Feishu、DingTalk、WeCom、Telegram、Discord、Slack、または汎用のWebhook。送信先ごとにテスト送信ができ、配信履歴で何が届いたかを確認できます。
- **聴いている曲をDiscordに表示**：プロフィールやフレンドリストに、使っているプレーヤー、曲、アーティスト、アルバムアート、再生バーが表示され、曲名とアーティストはそのプレーヤーのサイトのページにリンクします。アルバムの行には歌われている歌詞の行を表示でき、ボタンを2つまで追加できます。アートワークの角には小さなLyrimuseまたはプレーヤーのバッジが付き（なしも可）、一時停止中の曲を一時停止アイコン付きで表示し続けることもできます。対象にするプレーヤーを選べるほか、曲名を出さずにプレーヤーだけを表示したり、しばらく非表示にしたりもできます。

ListenBrainzとDiscordは設定サイドバーの上部、Last.fmの下の**連携サービス**に、Webプッシュは**ラボ**の中に、プッシュ通知はほかのセクションと並んであります。各カードにはそれぞれ設定手順が付いています：APIキーやトークンの入手先、アカウントの接続方法、プッシュサービスのWebhook URLの取得方法など。別途ガイドがあるのはWebページだけで、そのすべてが必要なわけでもありません。ListenBrainzを設定するだけで、Cloudflare Workerなしでもページにリアルタイムの再生状況と履歴が表示されます。ゲストブック、リアクション、訪問者カウンター、トップ10ボード、より速い更新も使いたい場合はWorkerをデプロイしてください。その手順もガイドにあります。

</details>

**カスタム歌詞ソース（試験的な機能）**：**設定 › ラボ › カスタム歌詞ソース**で、Mac上のJavaScriptファイルを選ぶか、スクリプトのhttps URLをペーストして、歌詞ソースとして追加できます。追加したソースは、Lyrimuseが歌詞を検索するときに内蔵ソースとあわせて照会されます。追加の前に、スクリプトが宣言しているアクセス先のホストと、受け取りを求めているトラックIDが一覧表示され、確認してはじめて追加されます。各ソースは個別の制限されたプロセスで実行され、アクセスできるのはそれらのホストだけです。詳細パネルでは、曲名を入力してテストできます。スクリプトには設定項目（自分で運用するサーバーのアドレスやアクセストークンなど）を持たせることができ、ソースの詳細パネルで入力します。このうち認証情報はキーチェーンに保存され、スクリプトが宣言したホストへのリクエストにLyrimuseが入れます。スクリプトには渡されません。スクリプトはフォルダの選択を求めて、その中の.lrc、.ttml、.txtの歌詞ファイルを読み取ることもできます。これらも追加の前に一覧表示されます。スクリプトは歌詞とあわせて、曲のページへのリンク、アートワーク、アーティスト名の一般的な表記も提供できます。アートワークとアーティスト名は、Lyrimuseがほかから取得できなかった場合に使われます。マッチングアルゴリズムが「優先順位」のときは、オンにしているソースを順番のどこにでも配置できます。ほかのソースの歌詞を転送するのではなく独自の歌詞を提供するソースは、詳細パネルで「独立したソース」をオンにすると（デフォルトはオフ）、ほかの歌詞ソースと互いに裏付け合えるようになります。URLから追加したソースや、スクリプトがアップデート用URLを指定しているソースは、オンにしている間と、自動でオフになった後は、1日に1回までアップデートが自動で確認されます（「アップデートを自動的に確認」をオフにできます）。「アップデートを確認」をクリックすれば、いつでも確認できます。新しいバージョンが見つかっても知らせるだけで、アップデートするかどうかは自分で決められます。新しいバージョンがより多くの権限を求める場合は、あらためて確認が必要です。署名付きのスクリプトでは、Lyrimuseがその公開鍵を記録し、以後は同じ鍵で署名されたアップデートだけを受け入れます。エラーが続いたソースやメモリ使用量が多すぎるソースは自動でオフになり、理由がリストに表示されます。取得済みの歌詞はそのまま残り、「歌詞 › ソース」でもう一度チェックすれば再び使われます。オフラインのときや相手のサーバーの障害によるエラーは数えません。サーバーがその日の残りリクエスト数を100回以下と伝えてきた場合、残りは再生中の曲と手動検索のために取っておき、バックグラウンドでの検索は上限がリセットされるまで止まります。追加できる数に制限はなく、同時にオンにできるのは10個までです。リポジトリには、LRCLIB用と、自分で運用するサーバー用テンプレートの2つのサンプルスクリプトが含まれています。そのまま使うことも、自作するときの出発点にすることもできます。書き方は[作成ガイド](docs/plugins/README.md)（英語）をご覧ください。それ以外のスクリプトはご自身で選んで追加するもので、Lyrimuseによる審査は行っていません。スクリプト自体の問題については、その作者にお問い合わせください。この機能はまだ試験段階にあり、スクリプトのAPIは今後のバージョンで変更される可能性があります。

## はじめに

リリースはApple Developer IDではなくプロジェクト独自の証明書で署名されているため、以下のどの方法でもApple Developerアカウントは関係ありません。その代わり、初めてアプリを開くときにGatekeeperが「開発元が未確認」と表示します。Homebrew（方法A）ならこれを自動で解除します。ほかの方法では想定どおりの動作でバグではなく、一度だけ回避する方法を方法Bで説明しています。

### 方法A：Homebrewでインストール（推奨）

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

インストールの過程で一度きりのGatekeeperの隔離（quarantine）が自動で解除されるので、追加の手順はありません。`brew install`が終わったら、すぐに`/Applications`（またはSpotlight）からLyrimuseを開けます。新しいリリースも`brew upgrade --cask lyrimuse`で同じように入手できます。

### 方法B：ビルド済みのリリースを手動でダウンロード

1. [Releasesページ](https://github.com/Yudaotor/lyrimuse/releases)から入手します。**まずお使いのMacの種類を確認してください**（ → このMacについて →「チップ」：`Apple M…`ならApple Silicon、`Intel Core…`ならIntel）：

   | お使いのMac | ダウンロード |
   | --- | --- |
   | Apple Silicon（M1以降） | `Lyrimuse-*-macos-apple-silicon.dmg`または`.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg`または`.zip` |
   | 両方（1つのファイルを複数のMacで使う場合） | `Lyrimuse-*-macos-universal.dmg` |

   dmgの場合は、ダブルクリックしてマウントし、`Lyrimuse.app`を隣にある`Applications`のショートカットにドラッグします。zipの場合は、展開して`Lyrimuse.app`を`/Applications`にドラッグします。どちらの形式でもインストールされるアプリはまったく同じです。zipには、ダウンロードを検証したい場合のための`.sha256`が付いています（同じフォルダで`shasum -c Lyrimuse-*.zip.sha256`）。

   上の2つにはそのチップ用のコードだけが入っているので、お使いのMacに合うほうを選んでください。`-universal`には両方が入っています。ほとんどの方には必要ありません。チップの異なる複数のMacに同じファイルからインストールするためのものです。サイズは約2倍で、Apple SiliconのmacOS 27以降ではIntelコードを含むためにアプリが「アップデートが必要」と警告されることがあります（AppleはmacOS 28でRosettaを廃止します。アプリ自体に問題があるわけではありません）。

   **どちらのアーキテクチャでもアプリ内の自動アップデートに対応しています**。配信フィードには同じバージョンのエントリがアーキテクチャごとに1つずつあり、Apple Siliconには`-apple-silicon`のビルドが、Intelには`-intel`のビルドが配信され、Sparkleがマシンごとに自動で選びます。`-universal`をインストールした場合は、次のアップデートでそのMacのチップ用のビルドに切り替わります。（v1.4.0以前はApple Silicon向けにしか配信しておらず、Intelのユーザーは手動でここに戻ってくる必要がありました。）
2. 初回起動時、macOSは「“Lyrimuse”は、悪質なソフトウェアかどうかをAppleでは確認できないため、開けません」や「開発元が未確認」と表示して、開くのを拒否します。次のうち使いやすい方法で、一度だけ解除してください：

   - **ターミナル（推奨、確実に効きます）**：
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     そのあと、通常どおりアプリを開きます。この操作はダウンロードごとに一度だけで済みます。
   - **システム設定 → プライバシーとセキュリティ**：一度アプリを開こうとして（ブロックされます）、**システム設定 → プライバシーとセキュリティ**を開き、一番下までスクロールして、Lyrimuseの警告の横にある**このまま開く**をクリックします。確認を求められたら、もう一度確定します。
   - **右クリック → 開く（macOS 14のみ）**：Finderで`Lyrimuse.app`を右クリックして**開く**を選び、ダイアログでもう一度確定します。macOS 15以降、Appleはこの方法を廃止しました。

   これは本当に信頼できるビルド、つまりこのリポジトリのReleasesページのもの、または自分でビルドしたものに対してだけ行ってください。

### どの方法でも、そのあとは

`/Applications`からLyrimuseを開きます。初回起動時のウィザードが、プレーヤーの選択（Apple Music、QQ Music、NetEase Cloud Music、Kugou Music、Kuwo Music、Bodian Music、Soda Music、KKBOX、StreetVoice、Amazon Music、Spotify、Kaset、Pear Desktop、Aeri、Spotube、Reamp、VOX、Pine Player、foobar2000、Cog、Swinsian、Plexamp、MyGo Music、Audirvana、Serato DJ、IINA、Any Listen、VLC、LX Music、WeRead、Apple Podcast、または自動検出）、Apple Music、Spotify、Kaset、VOX、Swinsian、Audirvana、VLCを選んだ場合のオートメーション権限の許可（ほかのプレーヤーは、基本的な曲情報の読み取りに権限は不要です）、歌詞エンジンの有効化（ウインドウを閉じていても歌詞やアートワークの取得が続くようにするため）を順に案内します。ウィザードを終えると、すぐに歌詞が表示されます（ほかのビルドオプションは[lyrimuse/README.md](lyrimuse/README.md)を参照してください）。

歌詞を表示するだけなら、これで準備は完了です。オプションの追加機能は、必要になったときにいつでも設定から設定できます。

<details>
<summary><b>インストールをAIに任せる</b></summary>

Mac上でターミナルを使えるAIエージェント（Claude Code、Codex CLI、Gemini CLIなど）をお使いなら、下のブロックをそのまま貼り付けてください。方法A／Bの手順をすべて代わりに実行してくれます。この指示で許可しているのはこのアプリ1つのインストールだけで、`sudo`を使ったり、システム全体のセキュリティ設定に触れたりはしません：

```text
Please install Lyrimuse — an open-source macOS menu-bar lyrics app
(https://github.com/Yudaotor/lyrimuse) — on this Mac, following these rules exactly:

1. Preferred path (if `brew` exists):
     brew tap yudaotor/lyrimuse
     brew trust --cask yudaotor/lyrimuse/lyrimuse
     brew install --cask lyrimuse
   If this Homebrew doesn't know the `trust` subcommand, skip that line — older
   versions don't need it.
2. If Homebrew is not installed, do NOT install Homebrew. Instead: check the CPU
   with `uname -m`, download the latest release asset from
   https://github.com/Yudaotor/lyrimuse/releases — `Lyrimuse-v<version>-macos-apple-silicon.zip`
   for arm64, `Lyrimuse-v<version>-macos-intel.zip` for x86_64 — verify it against
   its `.sha256` file (`shasum -c`), unzip, move `Lyrimuse.app` into
   /Applications, then clear the Gatekeeper quarantine flag on that one app only:
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
3. Safety rails: no `sudo` anywhere (nothing here needs it); never run
   `spctl --master-disable` or otherwise weaken Gatekeeper system-wide; never
   remove the quarantine flag from anything except /Applications/Lyrimuse.app.
4. Do not build from source unless I explicitly ask.
5. Launch it (`open -a Lyrimuse`) and verify it is running (`pgrep -x lyrimuse`
   prints a PID).
6. A first-run wizard will appear — that part is mine to click through. Tell me
   it will ask me to pick a music player, to grant Automation access (only if I
   pick Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana or VLC), and to
   enable the background lyrics engine — then hand control back to me.
Finally, report what you did and anything that failed.
```

</details>

<details>
<summary><b>ソースからビルド</b></summary>

**最初に一度だけ必要なもの**（すでにあるものは飛ばしてください）：

```bash
xcode-select --install
brew install go
```

1行目はXcodeのCommand Line Toolsを入れます。`swift --version`が動くなら、すでに入っています。2行目はGoを入れます。1.21以降ならどのバージョンでもよく、`build.sh`が自動で1.27.4に切り替えます。

あとは`build.sh`が、アプリとその歌詞エンジン（`lyrimuse-engine`という名前のバックグラウンドプロセス）を一度にビルドします：

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

標準ではこのMacのアーキテクチャだけをビルドします。`./build.sh --universal`なら、arm64とx86_64の両方を含むアプリになります。

`build.sh`は最後に、バンドル内のすべてのバイナリのアーキテクチャを一覧表示し、スライスが足りない、あるいは余分にあるなど、ターゲットと一致しないものがあれば指摘します。リリース用のファイルを手作業で組み立てないでください。`./package.sh`は各アーキテクチャを一度ずつビルドし、それぞれのzip + sha256 + dmgと、両方を含むdmgを作成します。アーキテクチャが正しくなければ、パッケージ化を拒否します。

Apple Music、Audirvana、Serato DJ以外のプレーヤーと自動検出には、さらに[ungive/media-control](https://github.com/ungive/media-control)が必要です。見つからない場合は`build.sh`がHomebrewで自動的にインストールするので、これも自分で行う必要はありません。

</details>

## よくある質問

### Apple Musicの歌詞を、Macのデスクトップに常に最前面でフローティング表示するには？
設定でデスクトップのフローティング歌詞をオンにします。すべてのウインドウより手前に、すべての操作スペースで表示されます。好きな場所にドラッグするか、画面上部中央やDockのすぐ上に固定できます。歌詞に単語ごとのタイミングがあれば、歌われるのに合わせて単語が塗られていきます。スクリーンショット、録画、画面共有に映らないようにしたり、音楽の一時停止中に消したりもできます。対応しているほかのプレーヤーでも、Webプレーヤーでも同じです。対応プレーヤーの一覧は[下の質問](#spotifyqq-musicnetease-cloud-musicにも対応していますかそれともapple-musicだけですか)にあります。

### Spotifyの歌詞をMacのメニューバーに表示できますか？
はい。メニューバーのテキストモードをオンにすると、Spotifyでもほかの対応プレーヤーでも、現在の行がメニューバーに表示されます。長い行は途中で切れずにスクロールし、2行目に次の行、翻訳、ローマ字を表示できます。Spotifyのアカウントを接続する必要はありません。LyrimuseはSpotifyへのオートメーション権限を一度だけ求めます。これで正確な再生位置がわかり、再生ボタンも使えるようになります。許可しなくても歌詞は表示されますが、タイミングはmacOSのMediaRemoteから得るため、1秒ほどずれることがあります。

### QQ Music、NetEase Cloud Music、Kugou、Soda Musicで単語ごとの歌詞は表示されますか？
はい、歌詞に単語ごとのタイミングがあれば表示されます。NetEase Cloud Music、QQ Music、Kugou、Soda Music、AMLL、Apple Musicの歌詞にはタイミングがあることが多く、その行は単語ごとに塗られていきます。行単位のタイミングしかない歌詞は、1行がまとめて光ります。また、歌詞の取得元はプレーヤーに縛られません。Soda Musicで再生している曲でも、スコアが最も高ければQQ Musicの単語ごとの歌詞が使われることがあります。

### インストールにApple Developerアカウントは必要ですか？
いいえ。リリースはApple Developer IDではなくプロジェクト独自の証明書で署名されているので、あなたにもプロジェクトにもアカウントは必要ありません。上の「はじめに」で説明している、一度きりのGatekeeperの手順が必要なのもこのためです。

### LyrimuseはMac App Storeにありますか？
いいえ。Homebrew（上の方法A）でインストールするか、[Releasesページ](https://github.com/Yudaotor/lyrimuse/releases)からダウンロードしてください（方法B）。どちらの場合も、その後のアップデートはアプリ内で届きます。

### Lyrimuseは無料ですか？
はい。GPL-3.0のオープンソースです。有料版、アプリ内課金、登録が必要なアカウントはありません。Last.fmなどのサービスを使うかどうかはあなた次第です。役に立っていて応援したいと思ったら、[GitHubでスポンサーになる](https://github.com/sponsors/Yudaotor)か、AlipayやWeChat Payで[作者にコーヒーをおごる](https://yudaotor.github.io/donate/)こともできます。

### ほかのアプリがシステムのメディアフォーカスを持っているときでも、QQ Music、NetEase Cloud Music、Soda Musicを操作できますか？
はい。ブラウザの動画などがmacOSの「再生中」を握っていると、システムのメディアキーはそちらに送られます。そのときLyrimuseは、QQ Music、NetEase Cloud Music、Kuwo Music、MyGo Music、Cog自身のメニューバー、Soda MusicやBodian Musicの再生バー、IINAのミュージックモードウインドウ、あるいはAny Listenの再生バーにある再生／一時停止、前へ、次へを代わりに押し、プレーヤーはバックグラウンドのままにします。これにはアクセシビリティの権限が必要です（設定 → プレーヤー）。権限がない場合、これらのボタンを押すとそのページが開きます。この状態ではシークは使えません。macOS 27ではこの権限は**システム設定 → プライバシーとセキュリティ → デバイスの制御とデータへのアクセス**にあり、それ以前のリリースでは**アクセシビリティ**という名前です。VLCには同じ操作をVLC自身のAppleScriptで送ります。こちらはオートメーション権限が必要です。

### Spotify、QQ Music、NetEase Cloud Musicにも対応していますか？それともApple Musicだけですか？
すべてに対応しています。さらにKugou Music、Kuwo Music、Bodian Music、Soda Music、KKBOX、StreetVoice、Amazon Music、Kaset（YouTube Musicアプリ）、オープンソースのYouTube MusicデスクトップアプリPear Desktop、Rust製のネイティブなYouTube MusicクライアントAeri（旧称ytm-rs）、曲のカタログをプラグインで追加するオープンソースの音楽クライアントSpotube、Winamp風のプレーヤーReamp、ロスレスやハイレゾに強いローカルプレーヤーVOX、ほぼすべてのフォーマットを再生できる無料のローカルプレーヤーPine Player、Windowsから移植された定番のローカルプレーヤーfoobar2000、ゲーム音楽やトラッカー形式まで再生できるオープンソースのローカルプレーヤーCog、大規模ライブラリ向けのローカルプレーヤーSwinsian、自前のサーバーにあるライブラリを再生するPlexの音楽プレーヤーPlexamp、ローカルファイルを再生し、ほかの音源はプラグインで追加できるオープンソースのMyGo Music、オーディオファイル向けのハイレゾプレーヤーAudirvana、プロのDJがよく使うDJソフトSerato DJ、mpvベースのオープンソースのメディアプレーヤーIINA、オープンソースのLX Music、オープンソースの個人向け音楽プレーヤーAny Listen、VideoLANが開発するオープンソースのメディアプレーヤーVLC、オーディオブックを聴くためのWeRead、macOSに内蔵のApple Podcast（エピソードは曲として扱いませんが、Apple Podcastが文字起こしを保存しているエピソードは単語ごとに表示します。フルディスクアクセスが必要です）にも対応し、全部で31のプレーヤーに対応しています。macOSが「再生中」として表示しているものを自動検出させることもできます。Spotifyのポッドキャストは、エピソード名、番組名、カバーアートを表示し、Spotifyに同期された文字起こしがあるエピソードは単語ごとに表示します。Apple Music、Spotify、Kaset、VOX、Swinsian、Audirvana、VLCはオートメーション権限を求めます（Spotify、Kaset、VOX、Swinsianは正確なタイミングと再生ボタンのために使います。Audirvanaは「再生中」に何も報告しないため、曲情報、再生位置、再生ボタンをすべてこの権限で扱います。VLCは音量と、ほかのアプリが「再生中」を握っているときの再生ボタンにだけ使います）。残りの24のプレーヤーは、macOSのMediaRemote経由で基本的な曲情報を読み取るのに権限は不要です。ただし、QQ Music、NetEase Cloud Music、Kugou Music、Kuwo Music、Bodian Music、Soda Music、Amazon Musicのシャッフル、リピート、お気に入りのボタンと、Reamp、foobar2000、Cogのシャッフル、リピート、音量にはアクセシビリティの権限が必要です。Pine Playerは再生位置を秒単位でしか報告しないため、再生バーを読み取るのにこの権限を使います。IINAも曲の再生開始時に報告する位置が1秒未満遅れるため、この権限で再生バーを読み取ります。ミュージックモードウインドウが開いているときは、この権限でそのウインドウのリピートボタンを押し、ほかのアプリが「再生中」を握っているときは再生／一時停止、前へ、次へも押します。Any Listenでは、この権限で再生バーの再生順序ボタンとお気に入りボタンを押し、ほかのアプリが「再生中」を握っているときは再生／一時停止、前へ、次へも押します。VLCのシャッフルとリピートのボタン、それにプレイリストを読んで次の曲の歌詞を先に用意する機能もこの権限を使いますが、Lyrimuseにすでにこの権限があるときだけ有効になり、VLCのために許可を求めることはありません。KKBOX、StreetVoice、Amazon Music、LX Music、Any Listenでは、そのアプリが曲について保存済みの歌詞も候補に入りますが、それらのサービスに接続することは一切ありません。

### KKBOXやAmazon Musicの歌詞をMacで表示できますか？
はい。どちらもmacOSのMediaRemote経由で読み取るので、許可が必要な権限はなく、歌詞はほかのプレーヤーと同じようにフローティング表示、メニューバー、カプセル、歌詞ウインドウに表示されます。KKBOXやAmazon Musicが曲の歌詞をすでに保存していれば、それも候補に入り、重みが加算されます。Lyrimuseがどちらのサービスにサインインしたり、何かを送信したりすることはありません。ほかのソースも引き続き検索されるので、単語ごとのタイミングがあるなど、よりよい歌詞があればそちらが選ばれます。


### LX Music（洛雪音乐）に対応していますか？
はい。LX MusicはmacOSのMediaRemote経由で読み取るので、許可が必要な権限はありません。LX Musicで曲を再生すると、LX Musicがその曲について保存した歌詞（プラットフォームにあれば単語ごと）も候補に入って重みが加算され、再生中のリストの次の曲の歌詞も前もって用意されます。LyrimuseはMac上のLX Musicのデータを読み取るだけで、LX Musicに何かを送信することはありません。

### YouTube Musicのデスクトップアプリに対応していますか？
はい。Mac向けのネイティブでオープンソースのYouTube Musicアプリ、[Kaset](https://github.com/sozercan/kaset)に対応しています。Kasetはオートメーション権限で読み取るため、タイミングが正確で再生ボタンも使え、YouTube Music自身の歌詞も候補に入ります。オープンソースのデスクトップクライアント[Pear Desktop](https://github.com/pear-devs/pear-desktop)にも対応しており、macOSの「再生中」から読み取るので追加の権限は不要です。Rust製のネイティブなYouTube Musicクライアント[Aeri](https://github.com/grapedjuice/ytm-rs)（旧称ytm-rs）も同じように対応しています。ブラウザのYouTube Musicにも対応しています（後述）。

### デスクトップの歌詞はどんな見た目ですか？
デスクトップ上のカラオケのような見た目です。現在の行がウインドウの上に浮かび、歌詞に単語ごとのタイミングがあれば歌われるのに合わせて単語が塗られ、翻訳やローマ字を並べて表示することもできます。フォント、サイズ、文字・背景・影の色、幅を変えられ、文字の色をアルバムアートに合わせることもできます。同じ歌詞をメニューバー、ノッチ下のDynamic Island風カプセル、Apple Music風の歌詞ウインドウにも、好きな組み合わせで表示できます。

### Dynamic Islandのカプセルは、ノッチのないMacでも使えますか？
はい。古いMacBookや外部ディスプレイなど、ノッチのない画面では、カプセルは画面上部中央にメニューバーと同じ高さで表示されます。どの画面に表示するかは設定で選べます。

### インターネットに接続していなくても歌詞は表示されますか？
はい。すでに歌詞が見つかっている曲なら、歌詞がMacにキャッシュされているので表示されます。曲の歌詞を初めて探すときと、オンライン翻訳を使うときはインターネット接続が必要です。

### データがMacの外に送られることはありますか？
歌詞を見つけるには、再生中の曲について歌詞ソースに問い合わせる必要があります：NetEase、QQ、Kugou、Kuwo、Migu、LRCLIB、LyricFind、Deezer、AMLL、Soda Music、VIBE、Genie、PetitLyrics、Zing MP3、Megalobiz、Better Lyrics、Unison、そして接続している場合はApple Music。カスタム歌詞ソースを追加してオンにすると、歌詞の検索時に、その曲の情報が追加したスクリプトにも渡されます。スクリプトが宣言し、追加時に確認した場合は、プレーヤーが提供するトラックIDと、ほかの歌詞ソースがその曲について見つけたトラックIDも含まれます。スクリプトがアクセスできるのは宣言したホストだけです。スクリプトのために入力した設定項目や、選択したフォルダ内の歌詞ファイルも、それらのホストに送信されることがあります。アートワーク、Apple Musicのリンク、曲にクレジットされたアーティストはiTunes Search APIから、アーティスト名の別表記はMusicBrainzから取得します。サービスによって曲名の表記が異なり、ほかの方法では一致させられない一部の曲では、すでに見つかった歌詞から最大2行を検索語としてNetEaseに送信します。「歌詞ソース」でNetEaseをオフにすると送信されません。機械翻訳はデフォルトではオフです。「翻訳がない場合に自動で翻訳」をオンにすると、まずMac上で翻訳し、Macで翻訳できなかった行だけがオンライン翻訳（デフォルトではGoogleのWeb翻訳、次にMyMemory）に送られます。Microsoft、DeepL、Niutrans、自分のAPIキーで使うGoogle、AIモデルに歌詞が送られるのは、「翻訳ソース」で設定した場合だけです。再生履歴、キャッシュした歌詞、設定は、Last.fm、ListenBrainz、またはオプションのWebリレーを接続しない限り、Mac上のファイルに保存されたままです。匿名の使用状況データ（バージョン、オンにしている機能、クラッシュの概要。曲名やアカウントは含みません）はデフォルトで1日1回送信され、設定 › 情報 でオフにできます。完全な一覧は、下の[ライセンスと著作権](#ライセンスと著作権)にあります。

### 歌詞の日本語・韓国語のローマ字や、中国語の翻訳は表示できますか？
はい。ローマ字は行ごとに判断するので、複数の言語が混ざった曲でも、必要な行にだけ読みが付きます。日本語はローマ字のほか、漢字にだけふりがなを付けることもできます。翻訳は、歌詞ソースにコミュニティ翻訳があればそれを使い、ない場合は「翻訳がない場合に自動で翻訳」（デフォルトはオフ）をオンにすると、デバイス上またはオンラインの機械翻訳で、20言語のいずれかに翻訳します。

### どのバージョンのmacOSに対応していますか？
macOS 14 Sonoma以降（Sequoia、Tahoe、およびそれ以降）で、Apple SiliconとIntelの両方に対応しています。Appleのデバイス上での翻訳にはmacOS 15 Sequoia以降が必要です。macOS 14では、「翻訳ソース」でBergamotをオンにするとMac上で翻訳できます。

### Intel Macに対応していますか？
はい。専用のパッケージがあります（上の方法Bを参照）。v1.5.0からはIntelでも自動アップデートが使えるので、Apple Siliconと同じように新しいバージョンが届きます。

### ブラウザで再生しているYouTube MusicやSpotifyの歌詞を表示できますか？
はい。設定でブラウザを一度ペアリングすれば、YouTube MusicやSpotify Webもほかのプレーヤーと同じように使えます。歌詞は推測ではなくページ自体の再生バーに追従し、ブラウザを操作できるかどうかは、使い始める前にワンクリックのテストで確認できます。FirefoxやZenなど、Firefoxベースのブラウザでは、先に[Lyrimuse拡張機能](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/)をインストールしてください。

### MacでApple MusicをLast.fmにScrobbleできますか？
はい、それがこのアプリのもう半分の役割です。設定からワンクリックでLast.fmに接続すれば、Apple Music（またはほかの対応プレーヤー）のすべての再生がScrobbleされ、リアルタイムの「再生中」ステータスも表示されます。再生はまずMacに保存されるので、接続前の再生も失われません。接続後に「後から送信」をクリックすると、直近およそ2週間分を送信できます。再生をカウントするタイミング（50%、75%、90%、または曲の最後まで）を選んだり、一部のプレーヤーを除外したり、ListenBrainzにも同時に送信したりできます。

### Lyrimuseは、間違った歌詞を選ばないようにどうしていますか？
最初に応答したソースの歌詞をそのまま使うわけではありません。すべてのソースのすべての結果を同じ基準でスコア付けします。曲名、アーティスト、アルバム、長さがどれだけ一致するか、さらに単語ごとのタイミングがあるかどうかなどです。最もスコアの高いものが選ばれます。どの曲についても、すべての候補のスコアと、選ばれた理由を見ることができます。あとでよりよい候補が見つかれば、Lyrimuseが自動で切り替えることもありますが、手動で選んだ歌詞はロックされ、置き換えられることはありません。手動検索でも同じスコアとラベルが表示されるので、選ぶ前に違うバージョンを簡単に見分けられます。

### 歌詞がずれている、または間違っている場合は？
タイミングがずれている場合は、その曲だけずらしてください。オフセットは記憶されます。歌詞自体が違う、またはバージョンが違う場合は、手動検索を開きます。すべてのソースの結果がスコア付きで表示され、選んだものはロックされるので、自動マッチングで差し替えられることはありません。歌詞マネージャでは、どの曲の歌詞も手で編集できます。

### 歌詞を.lrcファイルとして保存できますか？
すでに保存されています。歌詞のある曲にはすべて行単位のタイミング付きの`.lrc`ファイルが作られ、翻訳やローマ字がある場合は、それぞれ`.tr.lrc`と`.roma.lrc`も作られます。単語ごとのタイミングは別に保存され、デフォルトではTTML形式です。設定で`.yrc`（NetEaseのYRC形式）、Enhanced LRC、QRC、KRCに切り替えてほかのプレーヤーで読めるようにしたり、複数の形式を保存したりできます。ファイルは`~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/`にあり、フォルダの場所は設定で変更できます。

### LyricsXは今もメンテナンスされていますか？LyrimuseはLyricsXやLyric Feverと何が違いますか？
LyricsXの最後のリリースは、2022年4月のv1.6.3です。macOS 10.11以降で動作し、Apple Music、Spotify、いくつかの古いプレーヤーに対応しています。Lyric FeverはSpotifyとApple Musicに特化しており、macOS 15が必要です。LyrimuseはmacOS 14が必要で、さらにQQ Music、NetEase Cloud Music、Kugou、Kuwo、Bodian Music、Soda Music、KKBOX、StreetVoice、Amazon Music、Kaset、Pear Desktop、Aeri、Spotube、Reamp、Pine Player、foobar2000、Cog、Plexamp、MyGo Music、Serato DJ、IINA、Any Listen、VLC、WeRead、LX Music、ブラウザのプレーヤーに対応し、行ごとのピンイン／広東語の粤拼／閩南語の台羅／日本語と韓国語のローマ字、ロシア語やタイ語など18言語の読み、自分のリスニング統計付きのLast.fm／ListenBrainzへのScrobbleを備えています。項目ごとの比較表は[比較ページ](docs/lyrics-apps-comparison.md)にあります。

## トラブルシューティング

歌詞が表示されない場合は、設定の**歌詞ソース**を開いて**テスト**をクリックし、接続できないソースを確認してください。それでも解決しない場合は、**診断情報を書き出す**を使い、そのファイルを[Issue](https://github.com/Yudaotor/lyrimuse/issues)に添付してください。ファイルにはバックグラウンドサービスの完全なセルフチェックがすでに含まれています。

<details>
<summary>コマンドラインでのセルフチェック</summary>

同じチェックをターミナルから実行できます：

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

`-local-only`を付けるとネットワークに接続せず、`-json`を付けるとJSONで出力します。

</details>

## フィードバック

- **問題やアイデア**：アプリで設定 › 情報 › **問題を報告**を開くか、メニューバーのアイコンを右クリックして**ヘルプ › 問題を報告…** を選びます。バージョン、macOS、現在のプレーヤーが入力済みの新しいGitHub Issueが開くので、報告の種類を選んでください：バグ、歌詞がない・間違っている、プレーヤーの追加リクエスト、機能リクエスト。
- **1曲だけ歌詞が間違っている**：**歌詞マネージャ**でその曲の**歌詞の候補を検索**を開き、左下の**正しい歌詞が見つかりませんか？GitHubで報告できます**をクリックします。曲の情報、使用中の歌詞ソース、結果を返したソースが一緒に送られます。
- **質問**：Discussionsの[Q&Aカテゴリ](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a)で質問してください。
- **ほかのユーザーと交流**：[Discordサーバ](https://discord.gg/N7gVy66Gp3)、[Telegramグループ](https://t.me/lyrimuse)、[QQグループ](https://qm.qq.com/q/Nb4TlwfnQy)（グループ番号 791558369、中国語）に参加してください。そこでも質問、問題の報告、機能の提案ができます。Discordには中国語専用のチャットチャンネルとフィードバックフォーラムもあります。
- **GitHubアカウントがない場合**：yudaotor@qq.comにメールしてください。設定 › 情報の**問題を報告**の行にある封筒ボタンを使うと、バージョンとmacOSが入力されます。右クリックするとアドレスをコピーできます。
- **セキュリティの問題**：公開のIssueではなく、[SECURITY.md](SECURITY.md)に記載の方法で非公開で報告してください。

## アンインストール

Homebrewでインストールした場合は、コマンド1つで済みます。バックグラウンドの歌詞エンジンも一緒に止まります：

```bash
brew uninstall --cask lyrimuse
```

設定、歌詞キャッシュ、ログ、キーチェーンの認証情報も削除するには、代わりに`brew uninstall --zap --cask lyrimuse`を使ってください。

手動でインストールした場合、**`Lyrimuse.app`をゴミ箱に入れるだけでは不十分**です。バックグラウンドの歌詞エンジンがシステムに登録されたまま残ります。まずアンインストール用のスクリプトをダウンロードして、何がインストールされているかを確認します：

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`：バックグラウンドサービスを止め、データは残します
- `zsh uninstall.sh --purge`：設定、キャッシュ、ログも削除します。削除する前に一覧を表示し、`yes`の入力を求めます

最後に`Lyrimuse.app`をゴミ箱に入れます。

## ライセンスと著作権

- **Lyrimuse本体は[GPL-3.0](LICENSE)です**。アプリに同梱しているオープンソースのコンポーネントと辞書データ（media-control、Sparkle、KeyboardShortcuts、OpenCC、rime-cantonese、taibunの辞書）は、それぞれ独自のライセンスに従います。全文は[THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)にあり、アプリにも同梱されていて、**設定 → 情報 → サードパーティのライセンス**から開けます。
- **歌詞、アートワーク、曲のメタデータは、それぞれの権利者に帰属します**。Lyrimuseはそれらを検索し、キャッシュし、表示するだけです。公開されている歌詞APIが返したものは、あなた自身が閲覧するために、あなたのMac（`~/Library/Application Support/me.yudaotor.lyrimuse/`）に保存されます。キャッシュは、歌詞マネージャから、またはそのフォルダを削除することで、いつでも削除できます。歌詞がMacの外に出るのは、自分でオンにした機能を通じてだけです。ListenBrainzに送る再生記録には曲の歌詞が含まれ、Webリレーは再生中の歌詞を自分の再生中ページへ送り、Discordのステータスには歌っている行を表示でき、オンラインの予備翻訳は訳す行を翻訳サービスへ送ります。例外は1つだけで、歌詞の検索そのものに含まれます。NetEaseのソースがオンで、ほかの方法では曲名を一致させられないとき、すでに見つかった歌詞から最大2行を検索語としてNetEaseに送信します。Megalobizの歌詞は公開APIから取得しており、このAPIは個人的・非営利の利用に限られます。Lyrimuseは再生している曲と自分で検索した曲についてだけ問い合わせ、カタログを一括ダウンロードすることはありません。歌詞ウインドウの曲情報、Web歌詞、歌詞マネージャ、歌詞の検索では、出典のMegalobizからmegalobiz.com上のその曲の歌詞ページにリンクします。Better Lyricsの歌詞は、このオープンソースのブラウザ拡張機能の公開キャッシュからAPIキーなしで読み取っています。キャッシュされている歌詞の多くは、もともとApple Musicのものです。[Unison](https://unison.betterlyrics.org/)の歌詞は公開APIからAPIキーなしで取得します。表示するときは必ず「Lyrics from Unison」と投稿者を明記し、Unisonが歌詞を取り下げた場合はMacに保存した分も削除します。これらの歌詞はListenBrainz、Webリレー、Discordには送りません。
- **Lyrimuseは独立したオープンソースプロジェクトです**。Apple、Tencent（QQ Music）、NetEase（NetEase Cloud Music）、Kugou、Kuwo、Douyin（Soda Music）、KKBOX、Amazon（Amazon Music）、China Mobile（Migu Music）、Spotify、Kaset、LX Music、Google（YouTube Music、Google翻訳）、Microsoft、DeepL、Niutrans、Last.fm、ListenBrainz、MusicBrainz、LRCLIB、LyricFind、Deezer、Naver（VIBE）、KT（Genie）、SyncPower（PetitLyrics）、VNG（Zing MP3）、Megalobiz、Better Lyrics、Unison、AMLL、SponsorBlockとは提携しておらず、承認を受けてもおらず、関係もありません。これらの名称と商標は各所有者に帰属し、ここではどのプレーヤー、歌詞ソース、サービスが関わっているかを示すためにのみ記載しています。
- **Macの外に送られるのは、以下ですべてです**。すべての外向きリクエストはローカルの監査ログに記録され（ホストと操作のみで、パラメータや認証情報は記録しません）、「診断情報を書き出す」に含まれます。項目を開くと詳細が見られます：

<details>
<summary>歌詞の検索</summary>

歌詞の検索では、曲のアーティスト、曲名、アルバム（受け付けるソースには再生時間も）を上記の18の歌詞ソースに送信します。「歌詞ソース」でオフにしたソースには歌詞を問い合わせず、キャッシュ済みの歌詞は引き続き使います。そのうち3つのソースは、オンの間は歌詞の取得以外にも使われ、オフにするとそれも止まります。NetEaseには、曲が収録されたアルバムの収録曲の一覧を問い合わせます。歌詞が見つかったソースが少ないときは、アーティスト、アルバム、曲名を使って、NetEaseに登録されている曲名も調べます。それでも見つからず、歌詞のテキストがすでに手元にある場合は、そこから最大2行を検索語としてNetEaseに送信します。QQ Musicには、アーティスト名の一般的な表記（送信するのはアーティスト名だけです）と、曲のQQ Musicページへのリンクおよび予備のアートワーク（アーティストと曲名を送信し、見つかった曲の詳細をQQ MusicのIDで取得します）を問い合わせます。プレーヤーがアーティストを報告しないときは、曲名だけを送信します。Apple Musicのカタログには、曲のISRCまたはApple Musicの曲IDで、原語の曲名、クレジットされたアーティスト、歌唱言語を問い合わせます。このリクエストは匿名で、アカウントの接続は必要ありません。MusicBrainzとiTunes Search APIは歌詞ソースではなく、オン／オフの設定はありません。MusicBrainzにはアーティスト名で問い合わせます。名前に漢字を含まない新しいアーティストごとに一度、中国語名を調べ、歌詞が十分に見つからなかったときは、そのアーティストの登録されている別表記も調べます（Last.fmのスマートマッチングも、Last.fmのカタログに曲の正規の項目が見つからないときに同じことをします。その際、アーティストと曲名をiTunes Search APIにも送信し、アーティスト名が中国語、日本語、韓国語の場合は、英語でのクレジット表記を調べるためにYouTube Musicの検索にも送信します）。Last.fmを接続している場合、チャートでは国・地域とリンクを得るためにMusicBrainz IDでアーティストを検索し、アルバムのSpotifyリンクを得るためにアーティストのMusicBrainz IDとアルバム名でアルバムを検索します。アルバムが見つかると、チャートの曲のSpotifyリンクを得るために、そのSpotifyアルバムIDでSpotifyの公開されている埋め込みページ（open.spotify.com）を取得します。サインインはせず、これもLast.fmを接続している場合だけです。

</details>

<details>
<summary>アートワーク、アーティスト紹介、曲の情報</summary>

また、同じ曲の別バージョンや別表記を見分けるために、キャッシュにある曲をバックグラウンドで照合します。ISRCでMusicBrainzに、Apple Musicの曲IDでApple Musicのカタログに、NetEaseの曲IDでNetEaseに問い合わせます。送信するのはこれらのIDだけで、歌詞ソースがオフでも行われます。iTunes Search APIには、アーティスト、曲名、アルバム（Apple Musicの曲IDやアルバムIDがわかっている場合はそのID）を送信します。新しい曲ごとに一度アートワークとApple Musicのリンクを調べ、プレーヤーがアルバムを報告しないときはアルバムを補い、歌詞が十分に見つからなかったときは、いくつかの地域のストアで曲にクレジットされたアーティストと原語の曲名を確認します。アプリのアートワークと待機ページも、アーティストと曲名をiTunes Search APIに送信します。KasetやPear Desktopでは、プレーヤーが報告するアートワークをYouTube Musicの画像サーバ（googleusercontent.com）からダウンロードし、新しく再生する動画IDごとに一度、ポッドキャストのエピソードかどうかを確認するためにYouTube Musicに送信します（エピソードは曲として扱いません）。Aeriでは、Lyrimuseが特定できた動画IDを同じように確認し、AeriのStream Deck連携をオンにしている場合、LyrimuseはこのMac上のAeri自身のポートとだけ通信します。LX MusicのOpen APIをオンにしている場合、LyrimuseはこのMac上のLX Music自身のポートとだけ通信し、システムに曲のアートワークがないときは、LX Musicが示すアートワークを一度だけダウンロードします。アルバムの解説とアーティストの紹介は、Apple MusicのIDで、アルバムとアーティストの公開されているApple Musicのページを取得します。Appleアカウントは使いません。インターフェイスが中国語で、Apple Musicにアーティストの紹介やアルバムの解説がない場合は、曲のNetEase Cloud Music IDを使ってクレジットされたアーティストとアルバムを調べ、そのIDでNetEaseのアーティストまたはアルバムの紹介を取得します。こちらもサインインはしません。インターフェイスが中国語の場合、曲の解説のために、QQ Musicの曲IDで曲の詳細をQQ Musicに要求します。これもサインインはしません。QQ Musicで再生している間は、オーディオブックなどの音声番組を曲と区別するために、インターフェイスの言語にかかわらず、曲ごとに一度同じ詳細を要求します（音声番組の字幕は表示されますが、Scrobbleされず、曲としても表示されません）。アーティストの生年月日または結成時期とジャンルは、アーティストのIDでApple Musicのカタログに匿名で要求します。NetEaseのアーティストとアルバムの紹介、QQ Musicの曲の解説、およびApple Musicのカタログへのこのリクエストは、対応する歌詞ソースがオフの間は行われず、すでに取得した内容は引き続き表示されます。Apple Musicにそのアルバムの動くアルバムアートがない場合は、アニメーションするアートワークがあるかどうかを確認するために、アルバムのQQ MusicアルバムIDをQQ Musicに送信します。ある場合は、歌詞ウインドウを開いている間にQQ Musicの動画IDで動画のアドレスを要求し、QQ Musicの動画サーバ（tencentmusic.com）から動画をダウンロードします。サインインはしません。QQ Musicにもない場合は、アカウントを持たない訪問者にNetEaseが割り当てる匿名のゲストIDで、曲のNetEase Cloud Music IDをNetEaseに送信して確認します。動画はNetEaseの動画サーバ（126.net）から取得します。Kugouで再生している間は、曲のWebページを見つけるために、アーティストと曲名をKugouのWeb検索に一度だけ送信します。サインインはしません。Kuwo Musicがアルバムなしで報告するものを再生している間は、物語やオーディオブックなどの音声番組を見分けるために、アーティストと曲名をKuwoの検索に送信し、そこで見つかったアルバムIDをKuwoに一度だけ送信してそのアルバムの詳細を要求します（音声番組はScrobbleされず、曲としても扱われません）。Bodian Musicで再生している間も、同じ目的で、曲が収録されているアルバムのKuwo IDをアルバムごとに一度だけKuwoに送信します。サインインはしません。歌詞ウインドウのSpotify Canvas背景は、SpotifyがMac上に保持しているキャッシュを読むだけで、Spotifyには何も要求しません。そこで見つかった動画はSpotifyのCDN（canvaz.scdn.co）から一度だけダウンロードし、送信するのは動画のアドレスだけです。アルバムの解説とアーティストの紹介では、アーティスト名とアルバム名でYouTube Musicのアルバムを検索し（KasetやWeb版YouTube Musicで再生した曲は、プレーヤーが報告するアルバムIDとアーティストIDを使います）、アルバムとアーティストのページにあるWikipediaの説明を取得することもあります。Soda Musicで再生した曲については、Soda Musicが報告するIDで、アルバムとアーティストの公開共有ページを要求します。どちらもアカウントは不要です。インターフェイスが中国語の場合、Bodian Musicで再生した曲と、LX MusicがKuwoから再生する曲については、曲のKuwo IDをKuwoに送信してアルバムIDとアーティストIDを調べ、そのIDでアルバムとアーティストの紹介を要求します。これもサインインはしません。Kugou Musicで再生した曲については、再生中のファイルがどのアルバムに属するかを、エンジンがKugouに一度だけ問い合わせます。インターフェイスが中国語の場合は、そのアルバムIDでKugouのアルバム紹介を、アルバムアーティストのIDでアーティストの紹介を要求します。これもサインインはしません。

</details>

<details>
<summary>翻訳</summary>

機械翻訳による代替手段（デフォルトはオフで、Appleのデバイス上の翻訳が使えない場合にのみ使用）は、**歌詞のテキストそのもの**を分割して、まずGoogleのWeb翻訳エンドポイントに送り、それでも翻訳されなかった部分をMyMemoryに送ります。MyMemoryへのリクエストには、ランダムに生成したメールアドレスのパラメータが含まれます。あなたのメールアドレスではありません。Bergamotの翻訳モデル（機能はデフォルトでオフ）はMozillaのサーバーからダウンロードし、その際にIPアドレスと選んだ言語が相手に伝わります。以上はデフォルトの順序です。「翻訳ソース」で順序を変えたり、それぞれをオン／オフにしたりでき、オンラインのソースをすべてオフにすると、翻訳のために歌詞が送信されることはありません。Microsoft Translator、DeepL、Niutransも同じリストにあり、デフォルトはオフです。オンにすると、順番が来たときに歌詞のテキストが、入力したAPIキーとともにそのサービスへ送られます。APIキーはmacOSのキーチェーンに保存されます。同じリストのGoogle 翻訳には、自分のGoogle Cloud Translation APIキーも入力できます。入力すると、Googleの順番が来たときに歌詞のテキストとキーがまずCloud Translation API（translation.googleapis.com）へ送られ、キーが拒否されたりつながらなかったりしたときだけGoogleのWeb翻訳エンドポイントへ送られます。このキーもキーチェーンに保存されます。「AIモデル」の行も初期設定はオフで、オンにすると歌詞のテキスト（APIキーを入力した場合はキーも）を、入力したOpenAI互換のアドレス（OpenAI、Gemini、Claude、DeepSeek、OpenRouter、Groqなど）に送ります。このMacで動かしているモデル（Ollama、LM Studio）を指定した場合、歌詞はMacの外に出ません。このキーもキーチェーンに保存されます。

</details>

<details>
<summary>ミュージックビデオの区間、名前解決、アップデートの確認</summary>

YouTube Musicでミュージックビデオを再生している間は、歌詞を映像に合わせるために、動画IDのSHA-256ハッシュの先頭4文字をSponsorBlockに送り、動画の音楽以外の区間を調べます。SponsorBlockは、そこからどの動画かを特定できません。システムのDNSで歌詞ソースのドメインを名前解決できない場合は、Cloudflare（1.1.1.1）とGoogle（8.8.8.8）経由のDNS-over-HTTPSで名前解決します。「情報」ページは、最大で6時間に1回GitHub APIにスター数を問い合わせ、ベータ版のアップデートを選んでいる場合は、最大で1時間に1回リリース一覧を問い合わせます。アップデートの確認ではGitHub Releases、または作者のミラー dl.yudaotor.me からappcastとアップデートを取得し（ソフトウェアアップデート › アップデートの取得元。「自動」では中国本土でミラーを先に使います）、システムプロファイルは送信しません。内蔵API KeyでLast.fmに接続していて、そのキーがProの場合、Last.fmのページは最大で6時間に1回、同じミラーから小さなファイルを読み込んでProの期限を表示します。このリクエストにあなたの情報は含まれません。

</details>

<details>
<summary>匿名の使用状況データ</summary>

「匿名の使用状況データを送信」はデフォルトでオンです（設定 › 情報 › 診断とデータ。初回起動時のようこそ画面にも同じスイッチがあります）。最大で1日1回、作者自身のサーバ（telemetry.yudaotor.me、Cloudflare Worker）に、Mac上で生成したランダムなインストールID、新規インストールか旧バージョンからのアップデートか、LyrimuseとmacOSのバージョン、チップ、Macのモデル識別子（`Mac17,3`など）と、内蔵ディスプレイにノッチがある場合はその寸法、ディスプレイがタッチに対応しているか、ノッチ付近で通常のウインドウより上にあるシステムウインドウのレイヤー、位置、寸法（名前を送るのはApple自身のプロセスだけ）、インターフェイスとシステムの言語、macOSの設定で選んだ地域、どの機能がオンになっているか（表示場所、選択したプレーヤー、オフにした内蔵歌詞ソース、選んでいるマッチングアルゴリズム、翻訳と読みのスイッチ、「Dockに表示」「ログイン時に起動」「ベータ版のアップデート」がオンか、Last.fmなどのアカウントが接続されているかどうか、信頼したサードパーティ製プレーヤーとブラウザ（バンドルIDのみ）、Web版でペアリングしたプラットフォーム、Homebrewで入れたか直接ダウンロードしたか、単語ごとのタイミングをどの形式で保存しているか（TTML、YRCなど）、初期値から変えた設定の名前（変更後の値は含みません）、メニューバーアイコンのスタイルのように選択肢から選ぶ設定でどれを選んでいるか、ノッチの歌詞の幅・展開時の幅・フォントサイズがどの範囲か、選択したプレーヤーに足りない権限）、ソフトウェアアップデートの状態（自動確認と自動ダウンロード・インストールがオンか、ダウンロード済みのアップデートがどれくらい待っているか、前回のアップデート確認の結果、前回の確認と前回のダウンロードでどの取得元を使ったかと取得元の設定、Lyrimuse を「アプリケーション」フォルダ、ディスクイメージ、macOS が一時的な場所に移したコピー、それ以外のどこから実行しているか〔パスは含みません〕、今回どれくらい起動し続けているか）、前日までにどのプレーヤーで音楽が再生されたか、アプリが何回応答しなくなったか（1 日の最初の数回は概要も：止まっていた長さ、起動やスリープ解除からの時間、最後に使ったプレーヤー、開いていた Lyrimuse のウインドウ、設定が開いていた場合は表示していたページとフリーズ中にそのページのレイアウトが走った回数、システムの温度状態とメモリプレッシャー、その間に Lyrimuse がディスクからメモリページを読み戻した回数、その時点でLyrimuseが使っていたメモリ量（範囲のみ）、その間にメインスレッドが使った CPU 時間、メインスレッドが何かを待っていたか・CPU の順番待ちだったかとその優先度、Lyrimuse 自身のフリーズ検知がどれだけ遅れて動いたか、デバッグ用リンクでわざと起こしたテスト用の停止かどうか、画面がロックされていたか・消えていたか、最後のロック解除からの時間、macOS に Lyrimuse の優先度を下げられていたか、メインスレッドのコールスタック〔システム関数名と Lyrimuse 内のコードオフセット〕、実行中のプログラムのビルドID、回復しなかったフリーズではほかのスレッド最大4本のコールスタック〔同じ形式、スレッド名またはキュー名付き〕）、そのうち画面ロック中や優先度が下がっていた間の回数、Lyrimuse のウインドウでレイアウト計算が止まらなくなり macOS が打ち切った回数（どのウインドウか、クラス名、レイアウトの段階）、歌詞ウインドウを開いた・歌詞を手動で選んだ・タイミングを調整した・歌詞カードを共有した・歌詞を曲ファイルに書き込んだ・ノッチの歌詞を展開した回数（展開はそのうち指でタップした回数も）、再生した曲のうち単語単位・行単位・テキストのみの歌詞が付いた曲、インストゥルメンタル、歌詞が見つからなかった曲がそれぞれ何曲か、見つからなかった曲のうち、どの歌詞ソースからも応答がなかった曲、ソースに曲はあるが歌詞がない曲、どのソースにも曲がない曲がそれぞれ何曲か、単語単位・行単位・テキストのみの歌詞がどの歌詞ソースから来たか、単語単位・行単位の歌詞をこのMacから読み込んだかネットから取得したか、歌詞のある曲を歌詞から判定した言語ごとの曲数を送信します。Lyrimuseまたは歌詞エンジンがクラッシュしたときは、クラッシュの概要（例外の種類とシグナル、macOSが示した終了理由（パスは除去。ウインドウの位置や寸法が含まれることがあります）、発生した日、スタック上の関数名（パスは除去）、クラッシュしたプログラムのビルドID、開いていたLyrimuseのウインドウの種類、設定を開いていた場合は表示していたページ、デバッグリンクから意図的に起こしたテストのクラッシュかどうか）も送信します。前日までのアクティビティと一緒に、Lyrimuseと歌詞エンジンがその日に使ったメモリの最大値と普段の使用量、稼働1時間あたりに使ったCPU時間、歌詞ウインドウと設定ウインドウがその日に画面に見えていた時間も送信します。いずれも範囲（200〜400 MBなど）だけで、正確な値は送りません。プレーヤーごとの歌詞タイミングのずれ補正も範囲だけで送信します：そのプレーヤーで時刻付きの歌詞を表示した曲数と、各曲の最終的な補正がその日に手動で調整したものか、以前の調整をそのまま使ったものか、ラジオ局用のものか、歌詞を早めるか遅らせるか、その大きさ（0.3秒未満、0.3〜1秒、1〜3秒、3秒以上）、設定でそのプレーヤーに使われるタイミング補正の範囲です。正確な値は送りません。曲ファイルへの歌詞の書き込みがどうなったかも1日ごとに数えて送信します（「曲ファイルに自動で書き込む」と「曲ファイルに書き込む…」は別々に数えます）：書き込めた回数、他のアプリが書き込んだ歌詞を置き換えた回数、スキップまたは失敗した回数で、理由は種類だけ（ファイルがクラウドストレージにある、形式に対応していない など）を送り、形式やタグに書き込めない場合は拡張子（M4P など）も送りますが、ファイル名やパスは送りません。新しくインストールした日（アップデート後ではなく）には、その日のまとめを1回だけ送信します：初期設定ガイドがどこまで進み最後まで終わったか、プレーヤーを検出したか、曲を再生したか、歌詞を表示したか、歌詞ウインドウを開いたか、再生した曲数とそのうち歌詞が見つからなかった曲数（範囲のみ）、ガイドが求めた各権限を許可したか・拒否したか・尋ねたがまだ答えがないか・スキップしたか。曲名、アーティスト、アルバム、ローカルのパス、アカウント名、認証情報は決して送信しません。サーバはIPアドレスを保存せず、Cloudflareがそこから割り出した国・地域だけを保持します。オフにすれば何も送信されません。

</details>

<details>
<summary>接続したアカウント：Last.fm、ListenBrainz、Discord</summary>

それ以外は、あなた自身が接続したサービスだけです：Last.fm、ListenBrainz、プッシュ通知のプラットフォーム、オプションのWebリレー（そのトップ10アーティストのページは、Deezerでアーティストのアバターを検索します）。Discordの設定で「Discordに表示」をオンにすると、曲名、アーティスト、アルバム、プレーヤー名、再生の進行状況、アートワークのURL、曲とアーティストへのリンク（オンにしていれば、歌われている行とボタンのリンクも）がMac上のDiscordアプリに渡され、プロフィールに表示されます。アートワークは、可能であれば、プレーヤー自身が提供するもの、あなたのWebリレーにすでにあるもの、またはNetEase Cloud Music、QQ Music、Apple Music上の同じ画像を使います（エンジンがプレーヤー自身のアートワークに切り替える際は、一致するかを確認するために、その画像のサムネールを一度ダウンロードします）。それ以外の場合は、Apple Musicの曲IDまたはアルバムID（あるいはアーティストと曲名）でiTunesを検索し、ほかに何もない動画では、その動画のYouTubeのサムネールURLを使います。Apple Musicでは、アーティストのページを得るために、リレーにすでにアートワークがある場合も曲IDでの検索を行います。接続後は、設定に表示するDiscordのアバター（アバターデコレーションを付けている場合は、プレビュー用にそれも）をDiscordの画像サーバ（cdn.discordapp.com）からダウンロードし、設定のDiscordページを開いている間は、プレビューを描くために、ステータス内のURLからアートワークをダウンロードします。

</details>

<details>
<summary>アートワークが小さいときの差し替え</summary>

プレーヤー自身のアートワークが小さい場合、エンジンは、NetEase Cloud Music、QQ Music、Apple Music上の一致するアートワーク、プレーヤー自身が保持するアートワーク（KKBOXとAmazon Musicの画像サーバ、LX MusicとBodian Musicのアートワークの元になっているKuwoとMiguの画像サーバを含む）、歌詞ソースの結果に付いてくるアートワーク（Kugou、Soda Music、Deezerの画像サーバなど）のサムネールをダウンロードし、同じ画像かどうかを確認します。アートワークのURLにサイズが示されていない場合は、画像の先頭部分を取得して寸法を読み取ります。送信するのは画像のURLだけです。

</details>

<details>
<summary>Web歌詞とOBS出力</summary>

Web歌詞またはOBS出力をオンにすると（どちらもデフォルトはオフ）、LyrimuseはこのMac上でページを提供します（変更しない限りポート3939と3940）。「ローカルネットワークからのアクセスを許可」をオンにするまでは、このMacからしか開けません。オンにすると、リンク（ランダムなキーを含みます）を知っているネットワーク上のデバイスが、現在の歌詞、アートワーク、進行状況を見られるようになり、「リモートコントロールを許可」をオンにしていれば再生を操作することもできます。Lyrimuseが自分から何かを送信することはありません。

</details>

<details>
<summary>カスタム歌詞ソース</summary>

カスタム歌詞ソース（ラボ内、初期状態では1つもありません）を追加してオンにすると、歌詞の検索時に、曲名、アーティスト、アルバム、再生時間、判明している場合はISRCに加えて、インターフェイスの言語、選択した翻訳言語、判明している場合は曲の言語が、追加した各スクリプトに渡されます。スクリプトがリクエストを送信できるのは宣言したホストだけで、何を送信するかはスクリプトが決めます。スクリプトはトラックIDの受け取りを宣言することもできます。追加の前に表示される「トラックID」の行に求めている種類が示され、確認すると、再生中の曲とそのあとに続く曲の歌詞を検索するときに、プレーヤーが提供する該当のIDもそのスクリプトに渡されます。種類は10あり、Apple Musicのカタログでの曲ID、Spotifyの曲ID、YouTubeのビデオID、Amazon MusicのASIN、およびNetEase、QQ Music、Soda Music、Kugou、Kuwo、KKBOXそれぞれの曲IDです。渡されるのは、スクリプトが宣言していて、その時点でLyrimuseが把握しているものだけです。IDはプレーヤーと、プレーヤーがこのMacに保存しているデータから得たもので、Lyrimuseがそのためにリクエストを送ることはありません。受け取ったIDの種類から、スクリプトはその曲がどのサービスで再生されているかも分かります。ISRCからも同じことが分かる場合があります。プレーヤーからISRCが得られるのはSpotifyとAmazon Musicだけだからです。スクリプトは、ほかの歌詞ソースが見つけたIDの受け取りも宣言でき、その場合は「ほかのソースのID」の行に示されます。確認すると、同じ検索のときに、内蔵のNetEaseとQQ Musicのソースがその検索でその曲について見つけた曲IDも渡されます。該当のソースがオフのときや曲が見つからなかったときは渡されず、Lyrimuseがそのために追加のリクエストを送ることもありません。それ以外の検索（アーティスト名や曲名の別表記での再検索、バックグラウンドでの検索、手動検索、「テスト」ボタン）で渡されるのは、これまでどおり上記の曲情報だけです。トラックIDを渡したくない場合は、宣言しているスクリプトを追加しないか、そのソースをオフにするか削除してください。スクリプトは、すでにその歌詞を使っている曲について、歌詞の再取得を求めることができます（提供する内容が増えたときなど）。そうした曲が次に再生されると、Lyrimuseは上記の曲情報と、以前その曲についてスクリプトが返した検索結果を渡して、歌詞をもう一度取得します。スクリプトが返す歌詞には、宣言したホスト上のアートワークのアドレスを添えることができます。Lyrimuseがそのアドレスから画像をダウンロードするのは、ほかでアートワークが見つからず、これをアートワークとして使う場合と、プレーヤーから得たアートワークが小さいときに、同じ画像のより鮮明なものかどうかを確かめる場合で、そうであればこちらに切り替えます。歌詞マネージャも、スクリプトの結果の横にアートワークを表示するとき（歌詞の検索など）にダウンロードします。これらのダウンロードはどれも宣言したホストにだけ接続し、ソースがオフのときは行いません。このアドレス自体はListenBrainzにもDiscordにも送らず、Webリレーには、エンジンがダウンロードして自分のリレーにアップロードしたコピーが表示されます。スクリプトは設定項目を宣言でき、ソースの詳細パネルで入力します。テキストの値は暗号化されずにこのMacに保存され、スクリプトが読み取れます。認証情報はログインキーチェーンに保存されます（ソースごとに1項目で、ソースを削除すると一緒に削除されます）。Lyrimuseはその値をスクリプトに渡さず、スクリプトの指定に従って、宣言されたホストへのリクエストのヘッダに入れるだけです。スクリプトはフォルダの読み取りも宣言できます。フォルダを選択すると、スクリプトはそのフォルダと2階層までのサブフォルダにある.lrc、.ttml、.txtファイルの名前（サブフォルダ名を含む）、サイズ、変更日時、内容を読み取ることができ、宣言したホストに送信することもあります。フォルダの場所や、その中のほかのファイルはスクリプトに渡されません。「URLをペースト…」でソースを追加するときは、入力したhttps URLからLyrimuseがスクリプトをダウンロードします。アップデートを確認するときは、スクリプトが指定するアップデート用URL（指定がなければ追加時のURL）からもう一度ダウンロードします。これが行われるのは、「アップデートを確認」または「アップデート…」をクリックしたときと、「アップデートを自動的に確認」がオン（デフォルトではオン）の間、オンにしているソースと自動でオフになったソースごとに1日に1回までです。これらのリクエストに含まれるのはLyrimuseのバージョン番号だけで、Cookie、アカウント、曲やデバイスの情報、インストール済みスクリプトのバージョンは含まれません。匿名の使用状況データには、これらのスクリプトの名前、アドレス、ホストは含まれず、スクリプトから取得した歌詞は1つの区分にまとめて集計されます。

</details>

## プロジェクト構成

このリポジトリはアプリ本体です：

- [`lyrimuse/`](lyrimuse) — アプリ本体（Swift、SwiftUI + AppKit）
- [`lyrimuse-engine/`](lyrimuse-engine) — 歌詞やアートワークを取得してアプリに渡すバックグラウンドエンジン（Go）。自動でビルドされ、アプリに同梱されます

<details>
<summary>オプションのWebページ：2つの関連リポジトリ</summary>

オプションのWeb機能は2つの関連リポジトリにあるので、アプリに手を加えずにどちらでもフォークできます：

| リポジトリ | 役割 |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | 共有できる「再生中」Webページ本体と、すぐにフォークできるテンプレート |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | その裏で動くCloudflare Workerのリレーと、ライブ更新されるREADMEバッジ。ゼロから始める完全なセットアップガイド付き |

```
this repo (app + engine)  ──push──▶  nowplaying-workers (relay)  ◀──read──  nowplaying (web page)
```

</details>

## クレジット

Macのデスクトップ歌詞がどうあり得るかを示してくれた[LyricsX](https://github.com/ddddxxx/LyricsX)に感謝します。

<details>
<summary>Lyrimuseを支えるオープンソースプロジェクトとコミュニティのデータ</summary>

- [media-control](https://github.com/ungive/media-control)と[mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)：macOSで再生中の曲の読み取り
- [Sparkle](https://github.com/sparkle-project/Sparkle)：アプリ内アップデート
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts)：グローバルショートカット
- [OpenCC](https://github.com/BYVoid/OpenCC)：簡体字・繁体字の変換
- [rime-cantonese](https://github.com/rime/rime-cantonese)：広東語の粤拼
- [taibun](https://github.com/andreihar/taibun)と[ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase)：閩南語の台羅（Tâi-lô）
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db)：コミュニティが作成した単語ごとの歌詞
- [LRCLIB](https://lrclib.net)：オープンな同期歌詞データベース
- [Better Lyrics](https://better-lyrics.boidu.dev/)：オープンソースのブラウザ拡張機能の公開歌詞キャッシュ
- [Unison](https://unison.betterlyrics.org/)：ユーザーが共同で作るオープンな歌詞データベース。データはUnison Community License 1.0に基づいて利用しています
- [SponsorBlock](https://sponsor.ajay.app)：ミュージックビデオ内の音楽以外の区間

</details>

ライセンスの全文は[THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)にあります。
