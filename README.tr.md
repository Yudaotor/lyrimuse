<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Lyrimuse simgesi">

# Lyrimuse

**Mac için yeniden düşünülmüş masaüstü şarkı sözleri.**

[![İndir](https://img.shields.io/badge/%C4%B0ND%C4%B0R-SON%20S%C3%9CR%C3%9CM-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-TEK%20KOMUTLA%20KURUN-555?style=for-the-badge&logo=homebrew&logoColor=white)](#başlarken) [![Web Sitesi](https://img.shields.io/badge/WEB%20S%C4%B0TES%C4%B0-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/tr/)

**Dil / Language:** [English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Español](README.es.md) | [Français](README.fr.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português (Brasil)](README.pt-BR.md) | [Tiếng Việt](README.vi.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | **Türkçe** | [हिन्दी](README.hi.md) | [Bahasa Indonesia](README.id.md)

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

<p align="center">Lyrimuse’u beğendiyseniz bir <a href="https://github.com/Yudaotor/lyrimuse">yıldız</a> ⭐ verin, daha çok kişi keşfetsin</p>

<p align="center"><a href="#özellikler">Özellikler</a> · <a href="#başlarken">Kurulum</a> · <a href="#sss">SSS</a> · <a href="#sorun-giderme">Sorun giderme</a> · <a href="#kaldırma">Kaldırma</a> · <a href="#lisans-ve-telif-hakkı">Gizlilik ve telif hakkı</a></p>

Lyrimuse, macOS için açık kaynaklı bir masaüstü şarkı sözü uygulamasıdır. Menü çubuğunda çalışır ve parça çalarken şarkı sözlerini kelime kelime vurgular: pencerelerinizin her zaman üstünde yüzerek, menü çubuğunda, çentiğin altındaki Dynamic Island tarzı bir kapsülde, Touch Bar’da ya da tam bir şarkı sözü penceresinde. Apple Music, Spotify, Amazon Music ve YouTube Music uygulaması Kaset dahil toplam 31 çalarla ve tarayıcınızdaki web çalarlarla çalışır; en iyi eşleşmeyi 18 şarkı sözü kaynağından seçer, isterseniz çeviri ve telaffuz da ekler. Ayrıca bir Last.fm dinleme profili tutar ve dinlemelerinizi skroplar.

**LyricsX’ten mi geçiyorsunuz?** Nisan 2022’den beri yeni sürümü çıkmadı. Lyrimuse onun yaptıklarını karşılar, güncellenmeye devam eder ve Çin müzik uygulamaları, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead ve web çalarlar için destek ekler. Ayrıntılar için doğruluğu denetlenmiş [LyricsX ve Lyric Fever karşılaştırmasına](docs/lyrics-apps-comparison.md) bakın.

Apple Silicon veya Intel’de Homebrew ile **kurun**. İlk açılıştaki Gatekeeper uyarısını da sizin yerinize aşar. Kendiniz indirmeyi mi tercih edersiniz? [Son sürümü](https://github.com/Yudaotor/lyrimuse/releases/latest) alın ve [Başlarken](#başlarken) bölümüne bakın.

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.tr.jpg">
  <img src="docs/images/hero-surfaces.tr.jpg" alt="Lyrimuse şarkı sözü görünümleri — Apple Music tarzı şarkı sözü penceresi, Dynamic Island tarzı kapsül, kelime kelime vurgulu yüzen şarkı sözleri, menü çubuğu sözleri, Touch Bar sözleri">
</picture>

<p align="center"><sub>Şarkı sözlerini göstermenin beş yolu: Şarkı Sözü Penceresi, Dynamic Island tarzı kapsül, kelime kelime vurgulu yüzen şarkı sözleri, menü çubuğu ve Touch Bar</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Lyrimuse şarkı sözü motoru — Şarkı Sözü Yöneticisi, her adayın puanlandığı parça bazında karar paneli">
<p align="center"><sub>Şarkı Sözü Yöneticisi ve bir parçanın neden o şarkı sözlerini aldığını, her adayın puanıyla birlikte gösteren panel</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Lyrimuse dinleme profili — Last.fm istatistikleri, listeler, boştayken dinleme özeti, yıllık dinleme ısı haritası">
<p align="center"><sub>Last.fm rakamlarınız ve listeleriniz, hiçbir şey çalmazken gördüğünüz özet ve yılınızın GitHub tarzı ısı haritası</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Lyrimuse ayarları — canlı önizlemeli düzenleyiciler, web çalarları da kapsayan çoklu çalar seçimi, Touch Bar sözleri">
<p align="center"><sub>Yüzen şarkı sözlerini ve Dynamic Island’ı canlı önizlemeyle ayarlayabilir, birden fazla çalar seçebilir, şarkı sözlerini Touch Bar’da da görebilirsiniz</sub></p>

## Özellikler

> Her özelliğin Ayarlar’da nerede olduğu ve kurulumdan sonra açık mı kapalı mı geldiği için **[özellik listesine](docs/feature-list.tr.md)** bakın.

### Otomatik eşleşen, kelime kelime eşzamanlı şarkı sözleri
- Parça çalarken ona ayak uyduran **kelime kelime vurgulama**.
- **18 şarkı sözü kaynağında sizin yerinize arama**: NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB (Türkçe şarkılarda güçlü), LyricFind (YouTube Music üzerinden), Deezer, AMLL (elle derlenmiş bir kelime kelime şarkı sözü veritabanı), Soda Music (kendi kelime kelime zamanlamasıyla), VIBE ve Genie (ikisi de Korece şarkılarda güçlü), PetitLyrics (Japonca şarkılarda güçlü), Zing MP3 (Vietnamca şarkılarda güçlü), Megalobiz (kullanıcıların senkronladığı sözler, yalnızca dinlediğiniz şarkılar için sorulur), Better Lyrics (açık kaynaklı bir tarayıcı eklentisinin herkese açık şarkı sözü önbelleği), Unison (topluluğun oluşturduğu açık şarkı sözü veritabanı) ve hesabınızı Ayarlar’da bağlarsanız Apple Music’in şarkı sözleri. Apple Music’in şarkı sözleri abonelik gerektirir ve parçalarının birçoğunda kelime zamanlaması vardır. Hiçbir zaman kendiniz aramanız gerekmez.
- Özgün sözlerin altında **çeviri ve telaffuz**. Kaynakta topluluk çevirisi varsa o gelir. Yoksa Ayarlar’da “Çeviri Yoksa Otomatik Çevir” ayarını açın (saptanmış olarak kapalıdır); Mac’iniz şarkı sözlerini Apple’ın Translation çerçevesiyle çevirir, böylece sözler bilgisayarınızdan hiç çıkmaz; bu mümkün olmadığında çevrimiçi bir çevirmen devreye girer. “Çeviri Kaynakları” bölümünde hangi çevirmenlerin hangi sırayla kullanılacağını seçersiniz; listede Mac’inizde çeviri yapan Bergamot, kendi API anahtarınızla kullanılan Microsoft, DeepL, Niutrans ve Google ile bağladığınız yapay zekâ modeli de vardır. 20 hedef dil vardır. Telaffuz satır satır belirlenir: içinde tek bir Japonca satır olan Çince bir şarkıda yalnızca o satıra okunuş eklenir, geri kalanına pinyin yağmaz. Kantonca şarkılar, kelimeleri bütün olarak tanıyan Jyutping alır. Güney Min şarkıları kaynağın verdiği okunuşu, yoksa Tâi-lô alır. Japonca için bunun yerine furigana seçebilirsiniz: yalnızca kanjilerin üzerinde hiragana; şarkılardan Japonca öğreniyorsanız kullanışlıdır. Rusça, Tayca, Yunanca ve Hintçe dahil 18 dil daha, her dilin resmî Latin harfli yazımına ya da bir ISO standardına göre okunuş alır. Furigana, pinyin ve Jyutping gibi kelime kelime okunuşlar metnin altında durur; Telaffuz konumu ayarını Üstte yaparsanız metnin üstüne geçer.
- **Düetler şarkıcıya göre ayrılır.** Kaynak (ya da bir AMLL kaydı) hangi satırı kimin söylediğini belirtiyorsa, iki ses tek bir bloğa karışmak yerine her bölüm ayrı gösterilir.
- **Şarkı Sözü Penceresi’nde Apple Music dokunuşları**: ana satırın altında kendi satırında arka vokaller, ikisi de bitene kadar birlikte yanan üst üste binen düet satırları ve Apple Music’teki gibi büyüyüp parlayan uzun tutulan İngilizce kelimeler.
- Şarkı sözleri için **Basitleştirilmiş veya Geleneksel Çince**; uygulamanın kendi dilinden ayrı olarak ayarlanır.
- Ortalığı toparlamak istediğinizde **Şarkı Sözü Yöneticisi**. Her parçanın sözlerine göz atın, onları düzenleyin, silin ya da yeniden arayın; çok sayıda kaydı tek seferde silin, reklamların ve podcast’lerin geride bıraktığı boş kayıtları temizleyin. Bir parçanın zamanlaması kaymışsa yalnızca o parçayı kaydırın. Tek bir düğme hâlâ şarkı sözü olmayan her parçayı yeniden dener; tam yeniden tarama ise tüm arşivinizin şarkı sözlerini geçerli eşleştirme kurallarıyla yeniden seçer. Elle düzelttiğiniz hiçbir şeye dokunulmaz. Düşük Güvenilirlik filtresi, otomatik eşleşen şarkı sözlerinden puanı en düşük olanları listeler; böylece onları tek tek denetleyebilirsiniz. Henüz çalmadığınız parçalar için bile .lrc dosyalarını ya da bütün bir klasörü içe aktarabilir veya bir klasörü izlemeye alabilirsiniz. Yerel bir MP3, M4A, FLAC veya başka bir ses dosyası çalarken şarkı sözlerini dosyaya da yazabilirsiniz; böylece diğer çalarlar da bunları gösterir.
- **Bir parçaya tek şarkı sözü.** Farklı çalarlarda ya da farklı yayımlardan çalınan aynı parça tek parça olarak tanınır: kayıtları şarkı sözlerini ve elle yaptığınız düzenlemeleri paylaşır, dinleme sayıları toplanır. Şarkı Sözü Yöneticisi’ndeki “Bu Parçanın Kayıtları” bunları satır satır karşılaştırır ve yanlışlıkla eşleşmiş olanı ayırır.
- **Şarkı sözlerini doğrudan Şarkı Sözü Penceresi’nden düzeltin.** Başka şarkı sözleri arayın, parçayı yeniden eşleştirin ya da sözleri kendi metin düzenleyicinizde düzenleyin. Kelime kelime şarkı sözlerini düzenlemek yalnızca kelimeleri değiştirir, böylece her kelime zamanlamasını korur.
- Şarkı sözleri zaten önbellekte olan her parça için **çevrimdışı çalışır**.

### Dinleme profili ve skroplama: Last.fm ve ListenBrainz
- **Eksiksiz bir dinleme profili.** Last.fm’i ayarlar kenar çubuğunun üstündeki Last.fm satırından tek tıkla (başvurulacak API Key, kopyalayıp yapıştıracak jeton yok), ListenBrainz’i ise jetonunu yapıştırarak bağlayın; bugünün, son 7 günün ve tüm zamanların toplamlarını, şu an neyin çaldığını ve kapaklarıyla son dinlemelerinizi görürsünüz; her birinin yanında o hizmette beğenmek (ya da beğeniyi geri almak) için bir kalp vardır. Şarkı Sözü Penceresi, kapsül ve Tarayıcıda Şarkı Sözleri, parçayı kaçıncı kez dinlediğinizi gösterebilir. Saptanmış olarak her dinleme Last.fm’e, kataloğundaki eşleşen parça olarak gönderilir; böylece düet künyeleri, Basitleştirilmiş / Geleneksel yazımlar ve “ - Single” ya da “(Remastered)” gibi ekler gerçek parça sayfasına düşer; çaların bildirdiğini aynen göndermek için Ayarlar’da “Ham” seçeneğine geçin. ListenBrainz de aynı eşleştirme modunu kullanır: sanatçı ve parça adı Last.fm’dekiyle aynı yazımla gönderilir, ayrıca MusicBrainz kimlikleri eklenir ([skroplama nasıl çalışır](docs/scrobbling.tr.md)).
- Hem Last.fm’de hem ListenBrainz’de son 7 gün, 30 gün, yıl ya da tüm zamanlar için **en çok dinlenen sanatçılar, albümler ve parçalar**; her birinin önceki döneme göre ne kadar yükselip düştüğüyle birlikte. ListenBrainz listeleri, Last.fm ile aynı sayım yöntemiyle Mac’inizde dinleme geçmişinizden hesaplanır. Bir sanatçıya tıklayarak onun en çok çaldığınız parçalarını görün.
- İki hizmetin sayfasında da kendi sekmesi olan **Geçmişe Bakış**. Birikmiş toplamlarınızla açılır: ilk skroplamanızdan bu yana kaç gün geçtiği, bunların kaçında dinleme olduğu ve günlük ortalama, en yoğun gününüz, mevcut ve en uzun seriniz, bu yılın şimdiye kadarki kısmının önceki bir yılın aynı dönemiyle karşılaştırması ve bir sonraki yuvarlak sayılı dönüm noktasına ne kadar kaldığı. Altında yılın GitHub tarzı ısı haritası (en çok ne çaldığınızı görmek için bir güne tıklayın), saate ve haftanın gününe göre ne zaman dinlediğiniz, en çok dinlediğiniz sanatçıların nereli olduğu ve geçmiş yıllarda bu tarihte ne çaldığınızı gösteren “Geçmişte Bugün” yer alır.
- **Her dinleme önce Mac’inize kaydedilir**, Last.fm’i bağlamadan önce bile. Sonradan bağlayın ve yaklaşık son iki haftanın dinlemelerini tek tıkla gönderin (Last.fm daha eski dinlemeleri kabul etmez). ListenBrainz’e gönderim duraklatılmışken ya da bağlı değilken Mac’inizde kalan dinlemeler de ListenBrainz sayfasından sonradan gönderilebilir.
- **Bir dinlemenin ne zaman sayılacağına siz karar verirsiniz**: Last.fm’in saptanmış ayarı gibi %50’de, %75 ya da %90’da veya yalnızca parça gerçekten bittiğinde; 30 saniyeden kısa parçaların sayılıp sayılmayacağını da seçersiniz. Last.fm ve ListenBrainz’in ikisi için de ayrı ayarları vardır. Bir çaları iki hizmetten birinin dışında da tutabilirsiniz; böylece onun dinlemeleri o geçmişte hiç görünmez.
- Hiçbir şey çalmazken **aynı geçmiş Şarkı Sözü Penceresi’nde de görünür**; böylece boş bir ekran yerine bir özet görürsünüz (aşağıda daha fazlası var). İki hizmet de bağlıysa hangisinden geleceğini İstatistik kaynağı belirler.

### Yüzen sözler, menü çubuğu sözleri, Dynamic Island, Touch Bar ya da tam bir şarkı sözü penceresi
- **Birkaç çalar kullanın ya da seçimi ona bırakın.** Apple Music, Spotify ve Kaset, Otomasyon erişimiyle okunur. QQ Music, NetEase Cloud Music, Kugou Music (Apple Silicon’lı Mac’lerde iPad uygulaması ve Kugou Concept da), Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music ve LX Music, macOS’in MediaRemote’u üzerinden okunur ve izin gerektirmez. Ayarlar’da istediğiniz birleşimi açın ya da otomatik algılamada bırakın; macOS’in Şu An Çalınan olarak gösterdiği neyse onu izler.
- **Apple Music radyosu da çalışır.** Şarkı sözleri bir istasyondaki her parçaya ayak uydurur. Sunucu konuşurken önceki parçayı değil, istasyonun adını ve logosunu görürsünüz. Radyonun kendi zamanlama kaydırması vardır; bir istasyonu bir kez düzeltip unutabilirsiniz.
- **Tarayıcınızdaki çalarlar da.** Tarayıcınızı bir kez eşleyin; YouTube Music ya da Spotify Web diğer çalarlar gibi çalışır; şarkı sözleri sayfanın kendi ilerleme çubuğuyla eşzamanlanır. Chrome, Edge ya da Brave’den uygulama olarak yüklenen YouTube Music ve Spotify da sayılır. Tek tıklık bir test, tarayıcının denetlenip denetlenemeyeceğini baştan söyler. [Lyrimuse uzantısını](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/) yüklediğinizde Firefox, Zen ve Firefox tabanlı diğer tarayıcılar da çalışır. Reklam sırasında kapsül siyaha döner, ne kadar kaldığını ve bunun kaç reklamdan kaçıncısı olduğunu gösterir. YouTube Music reklamlarında bir atlama düğmesi çıkar ya da reklamlar otomatik atlanabilir.
- **Nasıl görmek istediğinizi seçin**; istediğiniz birleşimle ya da hiçbiriyle:
  - istediğiniz yere sürükleyebileceğiniz ya da üst ortaya veya Dock’un hemen üstüne sabitleyebileceğiniz, kenarlıksız tam ekranda çalışan oyunların da üstünde kalan bir masaüstü katmanı;
  - ekranın üstünde Dynamic Island tarzı bir kapsül. Bir stil hazır ayarıyla (Saptanmış, Sade, Kenara Yaslı ya da Tam) başlayabilir ya da kendinizinkini kaydedebilir, Sözlerin Yeri ile sözleri çentiğin altına, iki yanındaki kulaklara ya da menü çubuğu satırının ortasına koyabilir veya hiç göstermeyebilirsiniz. Kapsül albüm kapağını gösterip arkasında bulanıklaştırabilir, tıklamalar içinden geçsin diye şarkı sözü satırını soldurabilir, açarsanız Kilitli Ekran’da görünebilir. Genişletildiğinde, düzenini kendiniz belirlediğiniz bir sıra hızlı işlem düğmesi vardır; uzun basarak ya da sağ tıklayarak bunları olduğu yerde ekleyebilir, kaldırabilir ve taşıyabilirsiniz. Bunlardan biri olan Menü Çubuğu Panelini Aç, paneli kapsülün hemen altında açar. Ses dalgasına tıklayarak çıkış aygıtını değiştirebilir ve ses yüksekliğini ayarlayabilirsiniz;
  - Touch Bar’ı olan bir MacBook Pro’da Touch Bar; satır söylendikçe kayar, isterseniz albüm kapağı ve oynatma denetimleri de eklenir; yazarken yazma önerileri görünsün diye kenara çekilir;
  - Apple Music’in şarkı sözü sayfası örnek alınarak tasarlanmış, yeniden boyutlandırılabilen bir Şarkı Sözü Penceresi: iki sütun, arka planda bulanık bir kapak, geçerli satıra doğru kayan şarkının tamamı, Apple Music’te albümün hareketli kapağı varsa hareketli albüm kapağı ve parçanın döngüsel Spotify Canvas videosu varsa arka plan olarak o video. Kelimeler söylendikçe sizin seçtiğiniz kalınlık, söylenmiş kısım rengi ve hizalamayla dolar; HDR Vurgusu da HDR ekranda söylenmiş kısmı beyazın ötesine taşıyarak parlatabilir. Yazı Ölçeği, Aralık, Söylenmemişi Karart ve Bulanıklık sürgüleri satırların ne kadar büyük olacağını, aralarındaki mesafeyi ve söylenmeyen satırların ne kadar soluklaşıp bulanıklaşacağını belirler; okunuş ve çeviri için ayrı ayrı yazı tipi, kalınlık ve renk seçilebilir.
- **Menü çubuğu sözleri (metin modu).** Geçerli satır doğrudan menü çubuğunda durur. Uzun satırlar yarıda kesilmek yerine kayar (kesmeye geri dönebilirsiniz). İkinci bir satır sonraki satırı, çeviriyi ya da telaffuzu gösterebilir; kapsül de aynısını yapabilir.
- **Denetim Merkezi gibi düzenlediğiniz bir menü çubuğu paneli.** Parça, oynatma denetimleri ve bir kutucuk ızgarası için menü çubuğu simgesine tıklayın. Kutucukları sürükleyin, yeniden boyutlandırın, ekleyin ya da kaldırın; ayarları için birine uzun basın ve alt çubuğu yeniden düzenleyin. Kutucukları Ayarlar’dan da yerleştirebilirsiniz. Paneli bir klavye kestirmesi açar ve panel klavyeyle de kullanılabilir.
- Şarkı Sözü Penceresi’nde ve kapsülde **ilerleme çubuğunu sürükleyerek konum değiştirin**.
- Çaların izin verdiği her durumda doğrudan Şarkı Sözü Penceresi’nde **karıştırma, yineleme, Favori ve ses yüksekliği**: Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Bodian Music, Amazon Music ve tarayıcıdaki YouTube Music bunların bir kısmını ya da tümünü destekler; NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music ve LX Music’te Favori vardır. Favori genişletilmiş kapsülde de vardır ve ona bir klavye kestirmesi atanabilir.
- **Parçayı bulunduğu yerde açın**: “⋯” menüsünden ya da bilgi panelinden. Apple Music uygulamada açılır, Spotify çalan parçaya atlar, KKBOX ise parçayı, albümü ya da sanatçıyı kendi uygulamasında açar. QQ Music, Soda Music, Spotify, Amazon Music ve YouTube Music (Kaset’te çaldığınızda) parça, albüm ya da sanatçı sayfasını web’de açar; NetEase Cloud Music parça sayfasını açar. Lyrimuse bağlantıyı şarkı sözlerini getirirken bulmuş ya da Mac’inizdeki çaların kendi verilerinden okumuştur; yani aranacak bir şey yok.
- **Hiçbir şey çalmazken** Şarkı Sözü Penceresi bugünün ve bu haftanın toplamlarını, bir “Geçmişte Bugün” kartını ve kapaklarıyla son dinlemelerinizi gösterir; her biri Apple Music’teki albüm ya da sanatçı sayfasına bağlanır.
- **Mini Şarkı Sözü Penceresi**: tek satır, iki satır ya da kayan tam şarkı sözlerini gösteren, kendi arka planı, metin rengi, fontu, kalınlığı ve söylenmiş kısım rengi olan küçük bir kart; kelime kelime karaoke yalnızca onun için kapatılabilir.
- **Tarayıcıda Şarkı Sözleri: telefonunuzda, tabletinizde ya da yayınınızda.** Şarkı Sözü Penceresi’ni başka bir aygıttaki tarayıcıda açıp ikinci ekran olarak kullanın; izin verirseniz oynatma denetimleri ve dokunarak atlama da olur. OBS Çıkışı, yüzen şarkı sözlerini yayınınıza saydam bir tarayıcı kaynağı olarak koyar. İkisi de siz yerel ağ erişimine izin verene kadar bu Mac’te kalır; diğer aygıtlar bir QR kodunu tarayarak bağlanır.
- **Parça notları, albüm notları ve sanatçı biyografileri.** Haklarında bilgi almak için Şarkı Sözü Penceresi’nde ya da genişletilmiş kapsülde parça adına, sanatçıya veya albüm adına tıklayın. Albüm notları ve sanatçı biyografileri Apple Music’ten gelir; orada bir şey yoksa Soda Music’ten (Soda Music’te çalınan parçalar, yalnızca Çince arayüz), Kugou Music’ten (Kugou Music’te çalınan parçalar, yalnızca Çince arayüz), NetEase Cloud Music’ten (yalnızca Çince arayüz), YouTube Music’in gösterdiği Wikipedia makalelerinden (arayüz dilinde) ya da Last.fm’den gelir; parça notları QQ Music’ten (yalnızca Çince arayüz) ya da Last.fm’den gelir.
- **İstediğiniz görünüme getirin**: font (sistem fontu ya da kendi .ttf / .otf dosyalarınız), boyut, metin / arka plan / gölge renkleri, kaydedilmiş temalar ya da geçerli albüm kapağından alınan bir renk ve katmanın genişliği; ayrıca akan gökkuşağı renginde şarkı sözleri.
- **Ekran görüntülerinde, kayıtlarda ve ekran paylaşımlarında gizli.** Siz görürsünüz. Başka kimse görmez.
- **Duraklattığınızda kendini gizler**, böylece masaüstünüzde boşuna durmaz. Enstrümantal parçalarda, şarkı sözü olmayan parçalarda ve tam ekran uygulamalarda da kenara çekilebilir; katman, kullandığınız pencerenin bulunduğu ekrana sizinle birlikte geçebilir.

### Günlük ayrıntılar
- **İngilizce, Basitleştirilmiş Çince, Geleneksel Çince, Japonca, Korece, İspanyolca, Fransızca, Almanca, İtalyanca, Brezilya Portekizcesi, Vietnamca, Rusça, Ukraynaca, Tayca, Türkçe ve Hintçe**; dil değişikliği yeniden başlatma gerektirmeden hemen etkili olur. Kulağa tuhaf gelen bir çeviri mi gördünüz? Çekme isteklerinizi bekliyoruz; her dilin `lyrimuse/Localization/` içinde bir stil kılavuzu var.
- **macOS 26’da Liquid Glass.** Ayarlar, menü çubuğu paneli, Şarkı Sözü Penceresi, Şarkı Sözü Yöneticisi ve kurulum kılavuzu onunla yapılmıştır; çoğu, sistemi izlemek yerine açık ya da koyu kalabilir.
- Tüm şarkı sözlerini gizlemekten parçayı beğenmeye kadar her işlem için **klavye kestirmeleri**. Başlangıçta hiçbiri atanmamıştır, tuşları siz seçersiniz. Her işlemin Kestirmeler, Raycast ya da Alfred’den çağırabileceğiniz bir `lyrimuse://` bağlantısı da vardır; Kestirmeler’den çağrılan bir bağlantı çalan parçayı geri döndürebilir ([URL şeması](docs/url-scheme.tr.md)).
- **Ayarlar’da arama.** Kenar çubuğuna yazın; eşleşen satıra kayar ve onu vurgular, gerekirse daraltılmış bir grubu açar.
- **Kendini günceller.** Kendiliğinden ya da siz menü çubuğundan istediğinizde denetler. Güncellemeler Ayarlar’daki Yazılım Güncelleme sayfasından kurulur, sürüm notları ve ilerleme de hemen oradadır; beta sürümlerine katılmayı da seçebilirsiniz. İndirilen bir güncelleme, siz bilgisayar başında değilken ve hiçbir şey çalmıyorken kendiliğinden kurulur; indirilen güncelleme bir gün geçtiği hâlde kurulmamışsa ya da otomatik indirme kapalıyken yeni bir sürüm çıkarsa menü çubuğu simgesinde bir nokta belirir ve bir bildirim sizi haberdar eder.
- **Çalarlarınızla birlikte başlatın**; her çalar için ayrı ve iki yönde de ayarlanır: Lyrimuse açılınca onlar da açılsın, onlar açılınca Lyrimuse açılsın ve isterseniz izlediği tüm çalarlar kapanınca Lyrimuse da kapansın.
- Hiç pencere olmadan, yalnızca menü çubuğu simgesiyle başlamasını isterseniz **Sessizce Başlat**.
- **Yeni bir Mac’e mi geçiyorsunuz?** Tüm kurulumunuzu dışa aktarın ve orada içe aktarın. Bir şeyler ters giderse tanıları tek tıkla dışa aktarma seçeneği de var.

### Ek özellikler (isteğe bağlı)

<details>
<summary>ListenBrainz, Discord durumu, paylaşılabilir bir “şu an çalınan” sayfası ve günlük / haftalık / aylık / yıllık raporlar</summary>

Bunların hepsi siz Ayarlar’da açana kadar kapalıdır:

- **[ListenBrainz](https://listenbrainz.org)’e de skroplayın.** Her dinleme, çalarınızdan yapılan aynı okumayla iki hizmete de gider; böylece iki geçmiş uyumlu kalır. Last.fm Pro ile iPhone’unuzdaki dinlemeler (Last.fm üzerinden kaydedilenler) de ListenBrainz’e kopyalanır; böylece iki ayrı geçmiş yerine iki aygıtı kapsayan tek bir geçmişiniz olur. Last.fm geçmişinizi dışa aktarılmış bir dosyadan da içe aktarabilirsiniz. ListenBrainz sayfasında da Last.fm sayfasındaki istatistikler, listeler ve Geçmişe Bakış vardır; oradan bir dinlemeyi silebilirsiniz, ListenBrainz onu bir sonraki saat başında kaldırır. Gönderimi duraklatabilirsiniz; dinlemeler siz sonradan gönderene kadar Mac’inizde kalır. Gönderilemeyen bir dinleme kuyrukta bekler ve daha sonra yeniden gönderilir. ListenBrainz’in kendi gönderilecek çalarlar listesi vardır (Last.fm’inkinden ayrı) ve ListenBrainz ayrıca Spotify’a bağlıysa ya da Last.fm’den içe aktarıyorsa, yani her parça iki kez kaydedilecekse sizi uyarır.
- **Paylaşabileceğiniz herkese açık bir “şu an çalınan” sayfası**: canlı oynatma, geçmiş, ziyaretçi defteri, tepkiler, ziyaretçi sayacı, ilk 10 sanatçı panosu, plak görünümü, açık ve koyu temalar ve sohbet uygulamalarında düzgün bağlantı önizlemeleri. **[Web Özellikleri Kılavuzu](https://github.com/Yudaotor/nowplaying-workers#readme)** bunu ekran görüntüleriyle adım adım anlatır.
- İstediğiniz kadar kanala gönderilen **günlük, haftalık, aylık ve yıllık dinleme raporları**: Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack ya da genel bir webhook. Her kanal bir test gönderebilir; gönderim geçmişi neyin ulaştığını gösterir.
- **Ne dinlediğinizi Discord’da gösterin.** Profiliniz ve arkadaş listeniz kullandığınız çaları, parçayı, sanatçıyı, albüm kapağını ve bir ilerleme çubuğunu gösterir; parça adı ve sanatçı, o çaların sitesindeki sayfalarına bağlanır. Albüm satırı söylenmekte olan satırı gösterebilir ve en fazla iki düğme ekleyebilirsiniz. Kapağın köşesinde küçük bir Lyrimuse ya da çalar rozeti durur (ya da hiçbiri); duraklatılan bir parça, duraklatma simgesiyle görünmeye devam edebilir. Hangi çalarların sayılacağını siz seçersiniz; parçanın adını vermeden yalnızca çaları gösterebilir ve bir süreliğine gizleyebilirsiniz.

ListenBrainz ve Discord, Ayarlar kenar çubuğunun üst kısmında Last.fm’in altındaki **Bağlı Hizmetler** içindedir, “Web Anlık Bildirimleri” ise **Deneysel** altındadır; “Anlık Bildirimler” diğer bölümlerle birlikte durur. Her kart kendi kurulum adımlarıyla gelir: API anahtarını ya da jetonu nereden alacağınız, bir hesabı nasıl bağlayacağınız, anlık bildirim hizmetiniz için webhook URL’sini nasıl alacağınız. Ayrı bir kılavuzu olan tek şey web sayfasıdır ve onun tamamına ihtiyacınız yok. Yalnızca ListenBrainz kurulu olsa bile sayfa canlı oynatmayı ve geçmişi zaten gösterir; Cloudflare Worker gerekmez. Ziyaretçi defteri, tepkiler, ziyaretçi sayacı, ilk 10 panosu ve daha hızlı güncellemeler de istiyorsanız bir tane kurun; kılavuz bunu anlatır.

</details>

**Özel Şarkı Sözü Kaynakları (deneysel özellik).** **Ayarlar › Deneysel › Özel Şarkı Sözü Kaynakları** altında Mac’inizdeki bir JavaScript dosyasını seçerek veya bir betiğin https URL’sini yapıştırarak şarkı sözü kaynağı ekleyebilirsiniz; Lyrimuse bundan sonra bu kaynağı yerleşik kaynaklarla birlikte sorgular. Eklemeden önce betiğin bildirdiği sunucular ve almak istediği parça kimlikleri listelenir; betik yalnızca siz onayladıktan sonra eklenir. Her kaynak kendi kısıtlı işleminde çalışır ve yalnızca bu sunuculara erişebilir; ayrıntı panelinden bir parça adıyla test edebilirsiniz. Bir betiğin ayarları olabilir; örneğin kendi çalıştırdığınız bir sunucunun adresi ve erişim jetonu. Bunları kaynağın ayrıntı panelinden doldurursunuz; aralarındaki kimlik bilgileri Anahtar Zinciri’nde saklanır ve Lyrimuse bunları betiğe vermeden, betiğin bildirdiği sunuculara gönderdiği isteklere kendisi yerleştirir. Bir betik sizden bir klasör seçmenizi isteyip içindeki .lrc, .ttml ve .txt şarkı sözü dosyalarını da okuyabilir. Bunlar da eklemeden önce listelenir. Bir betik şarkı sözlerinin yanında parçanın sayfasına bir bağlantı, bir kapak ve sanatçı adının yaygın yazılışını da sağlayabilir; kapak ve ad, Lyrimuse bunları başka yerden bulamadığında kullanılır. “Eşleştirme Algoritması” “Sıraya Göre” olarak ayarlıyken açık olan şarkı sözü kaynakları sıranın istediğiniz yerine konabilir. Başka bir kaynağın sözlerini aktarmak yerine kendi sözlerini sağlayan bir kaynak, ayrıntı panelinden “Bağımsız Kaynak” olarak işaretlenebilir (saptanmış olarak kapalı); böylece bu kaynak ve diğer şarkı sözü kaynakları birbirini doğrulayabilir. Bir URL’den eklenen veya betiği bir güncelleme URL’si belirten kaynaklarda güncellemeler, kaynak açıkken veya otomatik olarak kapatıldıktan sonra günde en fazla bir kez otomatik olarak denetlenir (“Güncellemeleri Otomatik Olarak Denetle”yi kapatabilirsiniz); dilediğiniz zaman “Güncellemeleri Denetle”yi de tıklatabilirsiniz. Yeni bir sürüm bulunduğunda yalnızca bildirilir, güncelleyip güncellememeye siz karar verirsiniz ve daha fazla izin isteyen bir güncellemenin yeniden onaylanması gerekir. Bir betik imzalıysa Lyrimuse açık anahtarını kaydeder ve bundan sonra yalnızca aynı anahtarla imzalanmış güncellemeleri kabul eder. Yinelenen hatalar veren veya çok fazla bellek kullanan bir kaynak otomatik olarak kapatılır ve nedeni listede gösterilir; daha önce alınan şarkı sözleri korunur, Şarkı Sözleri › Kaynak bölümünde yeniden işaretlemeniz kaynağı geri getirir, çevrimdışıyken veya sunucusu arızalıyken oluşan hatalar ise sayılmaz. Bir sunucu o gün için 100 veya daha az istek kaldığını bildirdiğinde, kalan istekler çalan parçaya ve elle aramaya ayrılır; arka plandaki aramalar kota sıfırlanana kadar bekler. İstediğiniz kadar kaynak ekleyebilir, aynı anda en fazla 10 tanesini açık tutabilirsiniz. Depoda iki örnek betik bulunur: biri LRCLIB için, diğeri kendi işlettiğiniz bir sunucu için şablon. Bunları olduğu gibi kullanabilir veya kendi betiğinizi yazarken başlangıç noktası olarak alabilirsiniz; nasıl yazılacağı [betik kılavuzunda](docs/plugins/README.md) (İngilizce) anlatılır. Diğer betikleri siz seçip eklersiniz, Lyrimuse bunları incelemez; betiğin kendisiyle ilgili sorunlar için lütfen yazarına başvurun. Bu özellik hâlâ deneyseldir ve betik API’si sonraki sürümlerde değişebilir.

## Başlarken

Sürümler bir Apple Developer ID ile değil, projenin kendi sertifikasıyla imzalanır; bu yüzden aşağıdaki seçeneklerin hiçbiri Apple Developer hesabı gerektirmez. Bunun bedeli, uygulamayı ilk açtığınızda Gatekeeper’ın onun “kimliği belirsiz bir geliştiriciden” geldiğini söylemesidir. Homebrew (Seçenek A) bunu sizin yerinize halleder. Diğer seçeneklerde bu beklenen bir durumdur, hata değildir; Seçenek B bunu bir kerelik nasıl aşacağınızı gösterir.

### Seçenek A: Homebrew ile kurun (önerilir)

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

Bu, kurulumun bir parçası olarak tek seferlik Gatekeeper karantinasını otomatik kaldırır, dolayısıyla ek bir adım yoktur. `brew install` biter bitmez Lyrimuse’u `/Applications` klasöründen (ya da Spotlight ile) açın. `brew upgrade --cask lyrimuse` yeni sürümleri de aynı şekilde alır.

### Seçenek B: Hazır derlenmiş bir sürümü elle indirin

1. [Sürümler sayfasından](https://github.com/Yudaotor/lyrimuse/releases) indirin. **Önce hangi Mac’e sahip olduğunuzu denetleyin** ( → Bu Mac Hakkında → “Çip”: `Apple M…` Apple Silicon, `Intel Core…` Intel demektir):

   | Mac’iniz | İndirilecek dosya |
   | --- | --- |
   | Apple Silicon (M1 ve sonrası) | `Lyrimuse-*-macos-apple-silicon.dmg` veya `.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg` veya `.zip` |
   | İkisi birden, tek indirmeyle (birden çok Mac) | `Lyrimuse-*-macos-universal.dmg` |

   dmg’de bağlamak için çift tıklayın ve `Lyrimuse.app` dosyasını yanındaki `Applications` kısayoluna sürükleyin; zip’te arşivi açın ve `Lyrimuse.app` dosyasını `/Applications` klasörüne sürükleyin. İki biçim de tamamen aynı uygulamayı kurar; indirmeyi doğrulamak isterseniz zip’in yanında bir `.sha256` dosyası gelir (aynı klasörde `shasum -c Lyrimuse-*.zip.sha256`).

   İlk ikisi yalnızca o çipin kodunu taşır; Mac’inize uyanı alın. `-universal` ikisini de taşır. Çoğu kişinin buna ihtiyacı yok: aynı kopyayı farklı çipli birden çok Mac’e kurmak içindir. Boyutu yaklaşık iki katıdır ve Apple Silicon’da macOS 27 ve sonrası, Intel kodu içerdiği için uygulamanın “güncellenmesi gerektiği” uyarısını verebilir (Apple, Rosetta’yı macOS 28’de kaldırıyor; uygulamada aslında bir sorun yoktur).

   **İki mimari de uygulama içi otomatik güncelleme alır.** Akış aynı sürüm için mimari başına bir tane olmak üzere iki kayıt listeler: Apple Silicon’a `-apple-silicon` derlemesi, Intel’e `-intel` olanı sunulur ve Sparkle her makine için kendiliğinden seçer. `-universal` kurduysanız sonraki güncelleme o Mac’i kendi çipinin derlemesine geçirir. (v1.4.0 ve öncesi yalnızca Apple Silicon’a sunuluyordu; Intel kullanıcılarının elle buraya dönmesi gerekiyordu.)
2. İlk açılışta macOS, “Lyrimuse açılamıyor çünkü Apple kötü amaçlı yazılım içerip içermediğini denetleyemiyor” ya da “kimliği belirsiz bir geliştiriciden geliyor” diyerek açmayı reddeder. Bunu bir kez, aşağıdakilerden hangisi size daha rahat geliyorsa onunla aşın:

   - **Terminal (önerilir, her zaman çalışır):**
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     Sonra uygulamayı normal şekilde açın. Bunu her indirme için yalnızca bir kez yapmanız gerekir.
   - **Sistem Ayarları → Gizlilik ve Güvenlik:** Uygulamayı bir kez açmayı deneyin (engellenecektir), sonra **Sistem Ayarları → Gizlilik ve Güvenlik**’i açın, en alta kaydırın ve Lyrimuse uyarısının yanındaki **Yine de Aç**’a tıklayın. Sorulursa bir kez daha onaylayın.
   - **Sağ tık → Aç (yalnızca macOS 14):** Finder’da `Lyrimuse.app` dosyasına sağ tıklayıp **Aç**’ı seçin, sonra iletişim kutusunda bir kez daha onaylayın. Apple bu yolu macOS 15 ile kaldırdı.

   Bunu yalnızca gerçekten güvendiğiniz bir derleme için yapın: bu deponun Sürümler sayfasındaki ya da kendi derlediğiniz bir derleme.

### Hangi seçenekten sonra olursa olsun

Lyrimuse’u `/Applications` klasöründen açın. İlk açılış sihirbazı şu adımlarda size yol gösterir: bir çalar seçme (Apple Music, QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Spotify, Kaset, Pear Desktop, Aeri, Spotube, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana, Serato DJ, IINA, Any Listen, VLC, LX Music, WeRead, Apple Podcasts ya da otomatik algılama), Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana veya VLC’yi seçtiyseniz Otomasyon erişimi verme (diğerleri temel parça bilgilerini okumak için izin gerektirmez) ve şarkı sözü motorunu etkinleştirme (pencere kapalıyken bile şarkı sözleri/kapaklar çözülmeye devam etsin diye). Sihirbazı tamamlayın, şarkı sözleri hemen görünür (daha fazla derleme seçeneği için [lyrimuse/README.md](lyrimuse/README.md) dosyasına bakın).

Şarkı sözleri için gereken bu kadar. İsteğe bağlı ek özellikleri daha sonra, istediğiniz zaman Ayarlar’dan kurabilirsiniz.

<details>
<summary><b>Kurulumu bir yapay zekâya bırakın</b></summary>

Mac’inizde terminali kullanabilen bir yapay zekâ ajanı mı çalıştırıyorsunuz (Claude Code, Codex CLI, Gemini CLI, …)? Aşağıdaki bloğu olduğu gibi ona yapıştırın; Seçenek A/B’deki her şeyi sizin yerinize yapar. Talimatlar yalnızca bu tek uygulamayı kurmasına izin verir. `sudo` kullanmaz, sistem genelindeki güvenlik ayarlarına dokunmaz:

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
<summary><b>Kaynak koddan derleyin</b></summary>

**Tek seferlik ön koşullar** (zaten olanları atlayın):

```bash
xcode-select --install
brew install go
```

İlk komut Xcode’un Command Line Tools araçlarını kurar; `swift --version` zaten çalışıyorsa bunlar sizde vardır. İkincisi Go’yu kurar: 1.21 ve üzeri her sürüm olur, `build.sh` kendisi 1.27.4’e geçer.

Sonra `build.sh` hem uygulamayı hem de şarkı sözü motorunu (`lyrimuse-engine` adlı arka plan işlemi) tek seferde derler:

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

Saptanmış olarak yalnızca bu Mac’in mimarisi derlenir. `./build.sh --universal`, hem arm64 hem x86_64 içeren tek bir uygulama derler.

`build.sh` sonunda paketteki her ikili dosyanın mimarilerini listeler ve hedefle uyuşmayan her şeyi, eksik bir dilim de olsa fazladan bir dilim de olsa işaretler. Sürüm dosyalarını elle hazırlamayın: `./package.sh` her mimariyi bir kez derler ve her biri için zip + sha256 + dmg, ayrıca ikisini birden içeren bir dmg üretir; mimariler yanlışsa paketlemeyi reddeder.

Apple Music, Audirvana ve Serato DJ dışındaki tüm çalarlar ve otomatik algılama ayrıca [ungive/media-control](https://github.com/ungive/media-control) gerektirir. Eksikse `build.sh` onu Homebrew ile otomatik kurar; yani bu da kendiniz yapmanız gereken bir adım değildir.

</details>

## SSS

### Mac masaüstümde her zaman üstte duran yüzen Apple Music şarkı sözlerini nasıl gösterebilirim?
Ayarlar’da masaüstü katmanını açın. Her pencerenin üstünde, tüm masaüstü alanlarında kalır. İstediğiniz yere sürükleyin ya da üst ortaya veya Dock’un hemen üstüne sabitleyin. Şarkı sözlerinde kelime zamanlaması varsa her kelime söylendikçe dolar. Onu ekran görüntülerinden, kayıtlardan ve ekran paylaşımlarından gizleyebilir, müzik duraklatıldığında kaybolmasını sağlayabilirsiniz. Desteklenen diğer çalarlarla ve web çalarlarla da aynı şekilde çalışır; tam liste [aşağıdaki soruda](#spotify-qq-music-ya-da-netease-cloud-music-ile-çalışıyor-mu-yoksa-yalnızca-apple-music-ile-mi).

### Spotify şarkı sözlerini Mac menü çubuğunda gösterebilir miyim?
Evet. Menü çubuğu metin modunu açın; geçerli satır Spotify ya da desteklenen başka herhangi bir çalar için menü çubuğunda görünür. Uzun satırlar kesilmek yerine kayar; ikinci bir satır sonraki satırı, çeviriyi ya da telaffuzu gösterebilir. Bir Spotify hesabı bağlamanız gerekmez. Lyrimuse, Spotify için bir kez Otomasyon erişimi ister; bu ona tam oynatma konumunu verir ve oynatma düğmelerini çalışır hâle getirir. Hayır derseniz şarkı sözleri yine görünür, ama zamanlama macOS’in MediaRemote’undan gelir ve yaklaşık bir saniye kayabilir.

### QQ Music, NetEase Cloud Music, Kugou ya da Soda Music için kelime kelime şarkı sözü gösteriyor mu?
Evet, şarkı sözlerinde kelime zamanlaması olduğu sürece. NetEase Cloud Music, QQ Music, Kugou, Soda Music, AMLL ve Apple Music’te çoğu zaman vardır ve o satırlar kelime kelime dolar. Yalnızca satır zamanlaması olan şarkı sözlerinde satırın tamamı bir anda yanar. Çalar, şarkı sözlerinin nereden geldiğini de sınırlamaz: Soda Music’te çalan bir parça, en yüksek puanı onlar alırsa QQ Music’in kelime kelime şarkı sözlerini alabilir.

### Bunu kurmak için Apple Developer hesabı gerekir mi?
Hayır. Sürümler Apple Developer ID yerine projenin kendi sertifikasıyla imzalanır; bu yüzden ne sizin ne de projenin bir hesaba ihtiyacı var. Yukarıda Başlarken bölümünde anlatılan tek seferlik Gatekeeper adımının nedeni de budur.

### Lyrimuse Mac App Store’da var mı?
Hayır. Homebrew ile kurun (yukarıdaki Seçenek A) ya da [Sürümler sayfasından](https://github.com/Yudaotor/lyrimuse/releases) indirin (Seçenek B). Her iki durumda da sonraki güncellemeler uygulama üzerinden gelir.

### Lyrimuse ücretsiz mi?
Evet. GPL-3.0 altında açık kaynaklıdır. Ücretli sürümü, uygulama içi satın alması ve kaydolunacak bir hesabı yoktur. Last.fm ve diğer hizmetler size kalmış. İşinize yarıyorsa ve desteklemek isterseniz [GitHub’da sponsor olabilir](https://github.com/sponsors/Yudaotor) ya da Alipay veya WeChat Pay ile [geliştiriciye bir kahve ısmarlayabilirsiniz](https://yudaotor.github.io/donate/).

### Sistemin medya odağını başka bir uygulama tutarken QQ Music, NetEase Cloud Music ya da Soda Music’i denetleyebilir miyim?
Evet. Tarayıcıdaki bir video gibi bir şey macOS’in Şu An Çalınan’ını tuttuğunda sistemin medya tuşları ona gider; Lyrimuse bu durumda bunun yerine QQ Music’in, NetEase Cloud Music’in, Kuwo Music’in, MyGo Music’in ya da Cog’un kendi menü çubuğundaki, Soda Music’in ya da Bodian Music’in oynatma çubuğundaki, IINA’nın müzik modu penceresindeki veya Any Listen’in oynatma çubuğundaki oynat/duraklat, önceki ve sonraki düğmelerine basar ve çaları arka planda bırakır. Bunun için Erişilebilirlik erişimi gerekir (Ayarlar → Çalar); bu erişim olmadan o düğmeler ilgili sayfayı açar. Bu durumda konum değiştirme kullanılamaz. macOS 27’de bu izin **Sistem Ayarları → Gizlilik ve Güvenlik → Aygıt Denetimi ve Veri Erişimi** altındadır; önceki sürümler ona **Erişilebilirlik** der. VLC’ye aynı komutlar kendi AppleScript’i üzerinden gider; bunun için Otomasyon erişimi gerekir.

### Spotify, QQ Music ya da NetEase Cloud Music ile çalışıyor mu, yoksa yalnızca Apple Music ile mi?
Hepsiyle; ayrıca Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset (bir YouTube Music uygulaması), açık kaynaklı YouTube Music masaüstü uygulaması Pear Desktop, Rust ile yazılmış yerel YouTube Music istemcisi Aeri (eski adıyla ytm-rs), kataloğunu eklentilerden alan açık kaynaklı müzik istemcisi Spotube, Winamp tarzı çalar Reamp, kayıpsız ve yüksek çözünürlüklü yerel çalar VOX, neredeyse her biçimi çalan ücretsiz yerel çalar Pine Player, Windows’tan taşınmış klasik yerel çalar foobar2000, chiptune ve tracker biçimlerini de çalan açık kaynaklı yerel çalar Cog, büyük arşivler için yapılmış yerel çalar Swinsian, Plex’in kendi sunucunuz için müzik çaları Plexamp, yerel dosyaları çalan ve eklentilerle başka kaynaklar ekleyen açık kaynaklı MyGo Music, odyofiller için yüksek çözünürlüklü çalar Audirvana, profesyonel DJ’lerin sık kullandığı DJ yazılımı Serato DJ, mpv tabanlı açık kaynaklı medya oynatıcı IINA, açık kaynaklı LX Music, açık kaynaklı kişisel müzik oynatıcı Any Listen, VideoLAN’ın açık kaynaklı medya oynatıcısı VLC, sesli kitaplar için WeRead ve macOS’te yerleşik Apple Podcasts ile (bölümler şarkı sayılmaz, ama Podcasts bir bölümün dökümünü önbelleğe almışsa kelime kelime gösterilir; Tam Disk Erişimi gerekir); yani toplam 31 çalar. Ya da macOS’in Şu An Çalınan olarak gösterdiği neyse onu otomatik algılamasına izin verin. Spotify podcast bölümlerinde bölüm adı, program adı ve kapak gösterilir; Spotify’da eşzamanlı döküm varsa kelime kelime gösterilir. Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana ve VLC Otomasyon erişimi ister (Spotify, Kaset, VOX ve Swinsian bunu tam zamanlama ve oynatma düğmeleri için kullanır; Audirvana Şu An Çalınan’a hiçbir şey bildirmez, bu yüzden parça, konumu ve oynatma düğmelerinin hepsi bu erişimden geçer; VLC bunu yalnızca ses düzeyi ve Şu An Çalınan başka bir uygulamadayken oynatma düğmeleri için kullanır). Geri kalan 24 çalar, temel parça bilgilerini macOS’in MediaRemote’u üzerinden okumak için izin gerektirmez; QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music ve Amazon Music’in karıştırma, yineleme ve beğenme düğmeleri ile Reamp, foobar2000 ve Cog’un karıştırma, yineleme ve ses yüksekliği denetimleri Erişilebilirlik erişimi gerektirir; Pine Player konumu yalnızca saniye hassasiyetinde bildirdiği için bu erişimi ilerleme çubuğunu okumak için kullanır. IINA da parça başlarken bildirdiği konum saniyenin birkaç onda biri kadar geride kaldığı için bu erişimle ilerleme çubuğunu okur. Müzik modu penceresi açıkken Lyrimuse bu erişimle o penceredeki tekrar düğmesine, başka bir uygulama Şu An Çalınan’ı tuttuğunda da oynat/duraklat, önceki ve sonraki düğmelerine basar. Any Listen’de bu erişimle oynatma çubuğundaki çalma sırası ve favori düğmelerine, başka bir uygulama Şu An Çalınan’ı tuttuğunda da oynat/duraklat, önceki ve sonraki düğmelerine basar. VLC’nin karıştırma ve yineleme düğmeleri ile sonraki şarkıların sözlerini önceden bulmak için çalma listesinin okunması da bu izni kullanır, ancak yalnızca Lyrimuse bu izne zaten sahipse; bu izin VLC için ayrıca istenmez. KKBOX, StreetVoice, Amazon Music, LX Music ya da Any Listen’de o uygulamanın parça için zaten kaydettiği şarkı sözleri de değerlendirilir ve bu uygulamaların hiçbirine bağlanılmaz.

### KKBOX ya da Amazon Music şarkı sözlerini Mac’imde gösterebilir miyim?
Evet. İkisi de macOS’in MediaRemote’u üzerinden okunur, yani verilecek bir izin yoktur; şarkı sözleri de diğer çalarlarınki gibi yüzen katmanda, menü çubuğunda, kapsülde ve Şarkı Sözü Penceresi’nde görünür. KKBOX ya da Amazon Music parça için zaten şarkı sözü kaydettiyse bunlar da değerlendirilir ve ek ağırlık alır. Lyrimuse iki hizmete de asla giriş yapmaz ve onlara hiçbir şey göndermez. Diğer kaynaklarda da aramaya devam edilir; bunlardan biri kelime kelime zamanlama gibi daha iyi bir şey sunarsa o kazanır.


### LX Music (洛雪音乐) ile çalışıyor mu?
Evet. LX Music, macOS’in MediaRemote’u üzerinden okunur, yani verilecek bir izin yoktur. LX Music’te bir parça çaldığınızda, onun o parça için kaydettiği şarkı sözleri (platformda varsa kelime kelime) de değerlendirilir ve ek ağırlık alır; çaldığınız listedeki sonraki parçaların şarkı sözleri de önceden hazırlanır. Lyrimuse yalnızca Mac’inizdeki LX Music verilerini okur ve ona asla bir şey göndermez.

### Bir YouTube Music masaüstü uygulamasıyla çalışıyor mu?
Evet, Mac için yerel ve açık kaynaklı bir YouTube Music uygulaması olan [Kaset](https://github.com/sozercan/kaset) ile. Kaset, Otomasyon erişimiyle okunur; bu tam zamanlama ve çalışan oynatma düğmeleri sağlar, YouTube Music’in kendi şarkı sözleri de adaylar arasındadır. Açık kaynaklı bir masaüstü istemcisi olan [Pear Desktop](https://github.com/pear-devs/pear-desktop) da ek izin olmadan macOS Şu An Çalınan üzerinden çalışır. Rust ile yazılmış yerel bir YouTube Music istemcisi olan [Aeri](https://github.com/grapedjuice/ytm-rs) (eski adıyla ytm-rs) da aynı şekilde çalışır. Tarayıcıdaki YouTube Music de çalışır, aşağıya bakın.

### Masaüstü şarkı sözleri neye benziyor?
Masaüstünüzde karaoke gibi. Geçerli satır pencerelerinizin üzerinde yüzer, şarkı sözlerinde kelime zamanlaması varsa her kelime söylendikçe dolar; çeviri ya da telaffuz da yanında durabilir. Fontu, boyutu, metin, arka plan ve gölge renklerini ve genişliği değiştirebilir, metin renginin albüm kapağını izlemesini sağlayabilirsiniz. Aynı şarkı sözleri menü çubuğunda, çentiğin altındaki Dynamic Island tarzı bir kapsülde ya da Apple Music tarzı tam bir şarkı sözü penceresinde de, istediğiniz birleşimle gösterilebilir.

### Dynamic Island kapsülü çentiği olmayan bir Mac’te çalışır mı?
Evet. Eski bir MacBook ya da harici ekran gibi çentiği olmayan bir ekranda kapsül, menü çubuğu yüksekliğinde üst ortada durur. Hangi ekranda görüneceğini Ayarlar’da seçersiniz.

### Şarkı sözleri internet bağlantısı olmadan çalışır mı?
Evet, şarkı sözlerini daha önce bulduğu her parça için; bunlar Mac’inizde önbelleğe alınır. Bir parçanın ilk araması için bağlantı gerekir, çevrimiçi çeviri için de.

### Verilerim Mac’imin dışına çıkıyor mu?
Şarkı sözü bulmak için çalan parçayı şarkı sözü kaynaklarına sorması gerekir: NetEase, QQ, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz, Better Lyrics, Unison ve bağladıysanız Apple Music. Özel şarkı sözü kaynağı ekleyip açtıysanız, şarkı sözü aranırken parçanın bilgileri eklediğiniz betiklere de verilir; bir betik bildirdiyse ve siz onayladıysanız çaların sağladığı parça kimlikleri ve diğer şarkı sözü kaynaklarının parça için bulduğu kimlikler de buna dahildir. Her betik yalnızca bildirdiği sunuculara erişebilir. Bir betik için doldurduğunuz ayarlar ve onun için seçtiğiniz klasördeki şarkı sözü dosyaları da bu sunuculara gönderilebilir. Kapaklar, Apple Music bağlantıları ve parçanın künyesindeki sanatçılar iTunes Search API’den, sanatçı adının diğer yazılışları MusicBrainz’den gelir. Adı hizmetten hizmete farklı yazılan ve başka yolla eşleştirilemeyen tek tük parçalarda, bulunmuş şarkı sözünden en çok iki satır arama terimi olarak NetEase’e gönderilir; “Şarkı Sözü Kaynakları”nda NetEase’i kapatırsanız gönderilmez. Makine çevirisi saptanmış olarak kapalıdır; “Çeviri Yoksa Otomatik Çevir” açıkken şarkı sözleri önce Mac’inizde çevrilir, yalnızca Mac’inizin çeviremediği satırlar çevrimiçi bir çevirmene (saptanmış olarak önce Google’ın web çevirisi, ardından MyMemory) gider. Microsoft, DeepL, Niutrans, kendi API anahtarınızla kullanılan Google ya da bir yapay zekâ modeli, şarkı sözlerini yalnızca “Çeviri Kaynakları” bölümünde ayarlarsanız alır. Dinleme geçmişiniz, önbelleğe alınmış şarkı sözleri ve ayarlarınız, Last.fm’i, ListenBrainz’i ya da isteğe bağlı web aktarıcısını bağlamadıkça Mac’inizdeki dosyalarda kalır. Anonim kullanım verileri (sürümler, hangi özelliklerin açık olduğu, çökme özetleri; asla parça adları ya da hesaplar değil) saptanmış olarak günde bir kez gönderilir; bunu Ayarlar › Hakkında’dan kapatabilirsiniz. Tam liste aşağıda, [Lisans ve telif hakkı](#lisans-ve-telif-hakkı) bölümündedir.

### Şarkı sözlerinin Japonca/Korece telaffuzunu ya da Çince çevirisini alabilir miyim?
Evet. Telaffuz satır satır belirlenir; böylece dilleri karıştıran bir parça yalnızca gereken yerlerde okunuş alır. Japonca için romaji ya da furigana (kanjilerin üzerinde hiragana) gösterilebilir. Çeviri, varsa şarkı sözü kaynağının topluluk çevirisinden gelir; yoksa “Çeviri Yoksa Otomatik Çevir” ayarını açtığınızda (saptanmış olarak kapalı) aygıt üzerinde ya da çevrimiçi makine çevirisiyle 20 dilden herhangi birine yapılır.

### Hangi macOS sürümlerini destekliyor?
Apple Silicon ya da Intel’de macOS 14 Sonoma veya sonrası (Sequoia, Tahoe ve daha yenileri). Apple’ın aygıtta çevirisi için macOS 15 Sequoia veya sonrası gerekir; macOS 14’te Mac’inizde çeviri yapmak için “Çeviri Kaynakları” bölümünde Bergamot’u açın.

### Intel Mac’leri destekliyor mu?
Evet, kendi paketiyle (yukarıdaki Seçenek B’ye bakın). Otomatik güncellemeler v1.5.0’dan beri Intel’de de çalışır; yeni sürümler tıpkı Apple Silicon’daki gibi görünür.

### Tarayıcıda çalan YouTube Music ya da Spotify için şarkı sözü gösterebilir mi?
Evet. Ayarlar’da tarayıcınızı bir kez eşleyin; YouTube Music ya da Spotify Web diğer çalarlar gibi çalışır. Şarkı sözleri tahmin yürütmek yerine sayfanın kendi ilerleme çubuğunu izler; tek tıklık bir test de siz karar vermeden önce tarayıcınızın denetlenip denetlenemeyeceğini söyler. Firefox, Zen ve Firefox tabanlı diğer tarayıcılarda önce [Lyrimuse uzantısını](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/) yükleyin.

### Mac’te Apple Music’i Last.fm’e skroplayabilir mi?
Evet, bu uygulamanın diğer yarısı. Last.fm’i Ayarlar’dan tek tıkla bağlayın; Apple Music’ten (ya da desteklenen başka herhangi bir çalardan) her dinleme, canlı bir “şu an çalınan” durumuyla skroplanır. Dinlemeler önce Mac’inize kaydedilir, böylece bağlanmadan önceki dinlemeler kaybolmaz: bağlandıktan sonra yaklaşık son iki haftadaki dinlemeleri göndermek için “Sonradan Gönder” düğmesine tıklayın. Bir dinlemenin ne zaman sayılacağını (%50, %75, %90 ya da parçanın tamamı) seçer, bazı çalarları dışarıda bırakabilir ve aynı anda ListenBrainz’e de gönderebilirsiniz.

### Lyrimuse yanlış şarkı sözünü seçmekten nasıl kaçınıyor?
Yanıt veren ilk kaynağı alıp geçmez. Her kaynaktan gelen her sonuç aynı şekilde puanlanır: parça adı, sanatçı, albüm ve süre ne kadar iyi eşleşiyor, ayrıca kelime zamanlaması olup olmadığı gibi şeyler. En yüksek puan kazanır. Herhangi bir parça için bu kararı, her adayın puanı ve kazananın neden kazandığıyla birlikte görebilirsiniz. Sonradan daha iyi bir eşleşme çıkarsa Lyrimuse kendiliğinden ona geçebilir, ama elle seçtiğiniz şarkı sözleri kilitlenir ve asla değiştirilmez. Elle arama da aynı puanları ve etiketleri gösterir; böylece yanlış bir sürümü seçmeden önce kolayca fark edersiniz.

### Şarkı sözleri eşzamanlı değilse ya da yanlışsa ne yapmalı?
Zamanlama kaymışsa o parça için kaydırın; kaydırma hatırlanır. Şarkı sözleri ya da sürüm yanlışsa elle aramayı açın. Her kaynaktan gelen her sonucu puanıyla birlikte görürsünüz; ne seçerseniz kilitlenir, otomatik eşleştirme onu değiştirmez. Herhangi bir parçanın şarkı sözlerini Şarkı Sözü Yöneticisi’nde elle de düzenleyebilirsiniz.

### Şarkı sözlerini .lrc dosyası olarak kaydedebilir miyim?
Zaten öyle kaydediliyorlar. Şarkı sözü olan her parça için satır zamanlamalı bir `.lrc` dosyası, varsa çeviri için `.tr.lrc` ve telaffuz için `.roma.lrc` oluşturulur. Kelime kelime zamanlama ayrıca kaydedilir; saptanmış biçim TTML’dir. Ayarlar’da başka çalarlar okuyabilsin diye bunu `.yrc` (NetEase’in YRC biçimi), Enhanced LRC, QRC ya da KRC olarak değiştirebilir ve birden fazlasını tutabilirsiniz. Dosyalar `~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/` içindedir; klasörü Ayarlar’dan taşıyabilirsiniz.

### LyricsX hâlâ geliştiriliyor mu, Lyrimuse’un LyricsX ya da Lyric Fever’dan farkı ne?
LyricsX’in son sürümü Nisan 2022’de çıkan v1.6.3’tür. macOS 10.11 ve sonrasını destekler; Apple Music, Spotify ve birkaç eski çalarla çalışır. Lyric Fever Spotify ve Apple Music’e odaklanır ve macOS 15 gerektirir. Lyrimuse macOS 14 gerektirir ve QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead ve LX Music’i, tarayıcınızdaki çalarları, satır bazında pinyin / Kantonca Jyutping / Güney Min Tâi-lô / Japonca ve Korece telaffuzu, bunlara ek olarak Rusça ve Tayca gibi 18 dil daha için okunuşları ve kendi dinleme istatistiklerinizle birlikte Last.fm / ListenBrainz skroplamayı ekler. Yan yana karşılaştırma tablosu [karşılaştırma sayfasındadır](docs/lyrics-apps-comparison.md).

## Sorun giderme

Şarkı sözleri görünmüyorsa Ayarlar’da **Şarkı Sözü Kaynakları**’nı açın ve hangi kaynağa ulaşılamadığını görmek için **Test Et**’e tıklayın. Bu sorunu çözmezse **Tanıları Dışa Aktar**’ı kullanın ve dosyayı bir [sorun kaydına](https://github.com/Yudaotor/lyrimuse/issues) ekleyin; dosya arka plan hizmetinin tam öz denetimini zaten içerir.

<details>
<summary>Komut satırından öz denetim</summary>

Aynı denetim, Terminal’den çalıştırılarak:

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

Ağa bağlanmadan denetlemek için `-local-only`, JSON çıktısı için `-json` ekleyin.

</details>

## Geri bildirim

- **Sorunlar ve fikirler**: uygulamada Ayarlar › Hakkında › **Sorun Bildir**’i açın ya da menü çubuğu simgesine sağ tıklayıp **Yardım › Sorun Bildir…** öğesini seçin. Sürümünüz, macOS’iniz ve geçerli çalarınız önceden doldurulmuş yeni bir GitHub sorun kaydı açılır; bildirim türünü seçin: hata, eksik ya da yanlış şarkı sözü, çalar isteği veya özellik isteği.
- **Bir parçanın şarkı sözleri yanlışsa**: **Şarkı Sözü Yöneticisi**’nde o parça için **Şarkı Sözü Ara**’yı açın ve sol alttaki **Doğru şarkı sözlerini bulamadınız mı? GitHub’da bildirin** bağlantısına tıklayın. Parça ayrıntıları, kullanılan şarkı sözü kaynağı ve sonuç döndüren kaynaklar da bildirime eklenir.
- **Sorular**: Discussions’taki [Q&A kategorisinde](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a) sorun.
- **Diğer kullanıcılarla sohbet**: [Discord sunucusuna](https://discord.gg/N7gVy66Gp3), [Telegram grubuna](https://t.me/lyrimuse) ya da [QQ grubuna](https://qm.qq.com/q/Nb4TlwfnQy) (791558369, Çince) katılın. Soru sormak, sorun bildirmek ya da özellik önermek için de oraları kullanabilirsiniz; Discord’da Çince için ayrı bir sohbet kanalı ve geri bildirim forumu var.
- **GitHub hesabınız yoksa**: yudaotor@qq.com adresine e-posta gönderin. Ayarlar › Hakkında’daki **Sorun Bildir** satırında bulunan zarf düğmesi sürümünüzü ve macOS’i doldurur; adresi kopyalamak için ona sağ tıklayın.
- **Güvenlik sorunları**: herkese açık bir sorun kaydında değil, [SECURITY.md](SECURITY.md) dosyasında anlatıldığı gibi gizlice bildirin.

## Kaldırma

Homebrew ile kurduysanız tek komut yeterlidir. Arka plandaki şarkı sözü motorunu da durdurur:

```bash
brew uninstall --cask lyrimuse
```

Ayarları, şarkı sözü önbelleğini, günlükleri ve anahtar zincirindeki kimlik bilgilerini de silmek için bunun yerine `brew uninstall --zap --cask lyrimuse` kullanın.

Elle kurduysanız **`Lyrimuse.app` dosyasını Çöp Sepeti’ne sürüklemek yetmez**: arka plandaki şarkı sözü motoru sistemde kayıtlı kalır. Önce kaldırma betiğini indirip nelerin kurulu olduğuna bakın:

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`: arka plan hizmetlerini durdurur, verileriniz kalır
- `zsh uninstall.sh --purge`: ayarları, önbellekleri ve günlükleri de siler; önce hepsini listeler ve `yes` yazmanızı ister

Son olarak `Lyrimuse.app` dosyasını Çöp Sepeti’ne sürükleyin.

## Lisans ve telif hakkı

- **Lyrimuse’un kendisi [GPL-3.0](LICENSE) lisanslıdır.** Uygulamayla birlikte gelen açık kaynak bileşenler ve sözlük verileri (media-control, Sparkle, KeyboardShortcuts ve OpenCC, rime-cantonese ve taibun sözlükleri) kendi lisanslarını korur; tam metinler [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) dosyasındadır; bu dosya uygulamaya da eklenmiştir ve **Ayarlar → Hakkında → Üçüncü Taraf Lisansları** yoluyla açılabilir.
- **Şarkı sözleri, kapaklar ve parça meta verileri ilgili hak sahiplerine aittir.** Lyrimuse onları yalnızca arar, önbelleğe alır ve gösterir: herkese açık şarkı sözü API’lerinin döndürdüğü her şey, kendi görüntülemeniz için kendi Mac’inizde (`~/Library/Application Support/me.yudaotor.lyrimuse/`) saklanır. Önbellek istediğiniz zaman Şarkı Sözü Yöneticisi’nden ya da o klasör kaldırılarak silinebilir. Şarkı sözleri Mac’inizden yalnızca sizin açtığınız özellikler üzerinden çıkar: ListenBrainz’e gönderilen dinlemeler şarkının sözlerini içerir, web aktarıcısı geçerli sözleri kendi şimdi çalıyor sayfanıza gönderir Discord durumunuz söylenen satırı gösterebilir ve yedek çevrimiçi çeviri satırları çeviri hizmetine gönderir. Tek istisna, şarkı sözü aramanın kendi parçasıdır: NetEase kaynağı açıkken parçanın adı başka yolla eşleştirilemezse, bulunmuş şarkı sözünden en çok iki satır arama terimi olarak NetEase’e gönderilir. Megalobiz’in şarkı sözleri, yalnızca kişisel ve ticari olmayan kullanım için sunulan herkese açık API’si üzerinden gelir: Lyrimuse ona yalnızca dinlediğiniz ya da kendiniz aradığınız şarkıları sorar, kataloğunu asla toplu indirmez ve şarkı sözü penceresindeki şarkı bilgilerinde, web’deki sözlerde, Şarkı Sözü Yöneticisi’nde ve şarkı sözü aramasında şarkının megalobiz.com’daki söz sayfasına bağlantı verir. Better Lyrics’in şarkı sözleri, bu açık kaynaklı tarayıcı eklentisinin herkese açık önbelleğinden API anahtarı olmadan okunur; önbellekteki sözlerin çoğu aslen Apple Music’ten gelir. [Unison](https://unison.betterlyrics.org/) sözleri API anahtarı olmadan herkese açık API’sinden alınır; göründükleri her yerde Lyrimuse “Lyrics from Unison” ifadesini ve sözleri göndereni belirtir, Unison bir sözü kaldırdığında yerel kopyayı da siler. Bu sözler ListenBrainz’e, web aktarımına veya Discord’a gönderilmez.
- **Lyrimuse bağımsız bir açık kaynak projesidir.** Apple, Tencent (QQ Music), NetEase (NetEase Cloud Music), Kugou, Kuwo, Douyin (Soda Music), KKBOX, Amazon (Amazon Music), China Mobile (Migu Music), Spotify, Kaset, LX Music, Google (YouTube Music, Google Çeviri), Microsoft, DeepL, Niutrans, Last.fm, ListenBrainz, MusicBrainz, LRCLIB, LyricFind, Deezer, Naver (VIBE), KT (Genie), SyncPower (PetitLyrics), VNG (Zing MP3), Megalobiz, Better Lyrics, Unison, AMLL ya da SponsorBlock ile bağlantılı değildir, onlar tarafından onaylanmamıştır ve onlarla ilişkili değildir. Adları ve ticari markaları sahiplerine aittir ve burada yalnızca hangi çalarların, şarkı sözü kaynaklarının ve hizmetlerin söz konusu olduğunu belirtmek için geçer.
- **Mac’inizden çıkan her şey bu kadar.** Her giden istek yerel bir denetim günlüğüne yazılır — yalnızca sunucu ve işlem, asla parametreler ya da kimlik bilgileri değil — ve “Tanıları Dışa Aktar” bu günlüğü de içerir. Ayrıntılar için bir başlığı açın:

<details>
<summary>Şarkı sözü arama</summary>

Şarkı sözü çözümleme, parçanın sanatçısını, adını ve albümünü (kabul eden kaynaklar için süresini de) yukarıdaki 18 şarkı sözü kaynağına gönderir; “Şarkı Sözü Kaynakları”nda kapattığınız kaynaktan artık şarkı sözü istenmez, önbellekteki şarkı sözleri kullanılmaya devam eder. Kaynaklardan üçü açıkken şarkı sözü sağlamanın dışında da kullanılır; kapattığınızda bu da durur. NetEase’ten parçanın albümünün parça listesi istenir; çok az kaynak şarkı sözü döndürdüğünde sanatçı, albüm ve parça adıyla parçanın NetEase’teki kayıtlı adı da aranır, yine bulunamazsa ve elde şarkı sözü metni varsa bunun en çok iki satırı arama terimi olarak NetEase’e gönderilir. QQ Music’ten sanatçı adının yaygın yazılışı (yalnızca sanatçı adı gönderilir), parçanın QQ Music sayfasının bağlantısı ve yedek bir kapak istenir (sanatçı ve parça adı, ardından QQ Music kimliğiyle parçanın ayrıntıları); çalar sanatçıyı bildirmediğinde yalnızca parça adı gönderilir. Apple Music kataloğundan parçanın ISRC’siyle ya da Apple Music parça kimliğiyle özgün adı, künyesindeki sanatçılar ve söylendiği dil istenir; bu istekler anonimdir ve bağlı bir hesap gerektirmez. MusicBrainz ve iTunes Search API şarkı sözü kaynağı değildir, anahtarları da yoktur. MusicBrainz sanatçı adıyla sorgulanır: adında Çince karakter bulunmayan her yeni sanatçı için bir kez Çince ad aranır, şarkı sözü araması yetersiz kaldığında sanatçının kayıtlı diğer yazılışları da aranır (Last.fm’in “Akıllı Eşleştirme” seçeneği, Last.fm kataloğunda parçanın düzgün bir kaydını bulamadığında aynısını yapar; bu durumda sanatçıyı ve parça adını iTunes Search API’ye, sanatçı adı Çince, Japonca ya da Korece yazılmışsa sanatçının İngilizce künye adını bulmak için YouTube Music aramasına da gönderir); Last.fm bağlıyken listeler de ülke/bölge ve bağlantılar için sanatçılarını orada MusicBrainz kimliğiyle, albümün Spotify bağlantısı için albümlerini sanatçının MusicBrainz kimliği ve albüm adıyla arar. Albüm bulunduğunda, listelerdeki parçaların Spotify bağlantıları için bu Spotify albüm kimliğiyle albümün herkese açık Spotify yerleştirme sayfası (open.spotify.com) giriş yapmadan istenir; bu da yalnızca Last.fm bağlıyken olur.

</details>

<details>
<summary>Kapaklar, sanatçı biyografileri ve parça bilgileri</summary>

Lyrimuse ayrıca aynı parçanın farklı sürümlerini ve yazılışlarını tanımak için önbelleğindeki parçaları arka planda karşılaştırır: ISRC ile MusicBrainz’e, Apple Music parça kimliğiyle Apple Music kataloğuna, NetEase şarkı kimliğiyle NetEase’e sorar. Yalnızca bu kimlikler gönderilir ve şarkı sözü kaynakları kapalıyken de bu sürer. iTunes Search API’ye sanatçı, parça adı ve albüm (ya da biliniyorsa Apple Music parça veya albüm kimliği) gönderilir: her yeni parça için bir kez kapak ve Apple Music bağlantısı aranır, çalar albümü bildirmediğinde albüm tamamlanır, şarkı sözü araması yetersiz kaldığında da parçanın künyesindeki sanatçılar ve özgün adı birkaç bölgesel mağazada denetlenir; uygulamanın kapakları ve boşta sayfası da sanatçı + parça adını oraya gönderir. Kaset ya da Pear Desktop’ta, çaların bildirdiği kapak YouTube Music’in görsel sunucusundan (googleusercontent.com) indirilir ve çaldığı her yeni video kimliği, bir podcast bölümü olup olmadığını denetlemek için bir kez YouTube Music’e gönderilir (bunlar parça olarak işlenmez). Aeri’de Lyrimuse’un belirleyebildiği video kimliği aynı şekilde denetlenir; Aeri’nin Stream Deck bağlantısı açıkken Lyrimuse yalnızca Aeri’nin bu Mac’teki kendi bağlantı noktasıyla konuşur. LX Music’in Open API’si açıkken Lyrimuse yalnızca LX Music’in bu Mac’teki kendi bağlantı noktasıyla konuşur; sistemde parçanın kapağı yoksa LX Music’in gösterdiği kapağı bir kez indirir. Albüm notları ve sanatçı biyografileri, albümün ve sanatçının herkese açık Apple Music sayfalarını Apple Music kimlikleriyle ister — hiçbir Apple hesabı kullanılmaz; arayüz Çince olduğunda ve Apple Music’te sanatçı biyografisi ya da albüm notu yoksa, parçanın NetEase Cloud Music kimliğiyle künyedeki sanatçıları ve albümü bulunur, ardından NetEase’in o sanatçı ya da albüm için yazdığı tanıtım, sanatçının ya da albümün kimliğiyle yine giriş yapmadan getirilir. Arayüz Çince olduğunda parça notları da parçanın ayrıntılarını QQ Music şarkı kimliğiyle QQ Music’ten ister, aynı şekilde giriş yapmadan. QQ Music çalarken, sesli kitapları ve diğer sözlü programları parçalardan ayırt etmek için aynı ayrıntılar her arayüz dilinde parça başına bir kez istenir (bunların altyazıları yine görünür, ama skroplanmaz ve parça olarak gösterilmez). Sanatçının doğum ya da kuruluş tarihi ve türleri, sanatçı kimliğiyle Apple Music kataloğundan anonim olarak istenir. NetEase’in sanatçı ve albüm tanıtımları, QQ Music’in parça notları ve Apple Music kataloğuna yapılan bu istek, ilgili şarkı sözü kaynağı kapalıyken gönderilmez; daha önce alınanlar görünmeye devam eder. Apple Music’te albümün hareketli albüm kapağı yoksa, albümün QQ Music albüm kimliği hareketli kapak olup olmadığını denetlemek için QQ Music’e gönderilir; varsa, Şarkı Sözü Penceresi açıkken videonun adresi QQ Music video kimliğiyle istenir ve video, giriş yapmadan QQ Music’in video sunucusundan (tencentmusic.com) indirilir. QQ Music’te de yoksa, parçanın NetEase Cloud Music kimliği, NetEase’in hesabı olmayan ziyaretçilere verdiği anonim misafir kimliğiyle, hareketli kapak olup olmadığını denetlemek için NetEase’e gönderilir; video NetEase’in video sunucusundan (126.net) gelir. Kugou çalarken, parçanın web sayfasını bulmak için sanatçı ve parça adı bir kez, giriş yapmadan Kugou’nun web aramasına gider. Kuwo Music albüm bildirmeden bir şey çalarken, masallar ve sesli kitaplar gibi sözlü içerikleri (bunlar skroplanmaz ve parça olarak ele alınmaz) ayırt etmek için sanatçı ve parça adı Kuwo’nun aramasına gider ve orada bulunan albüm kimliği, o albümün ayrıntıları için bir kez, giriş yapmadan Kuwo’ya gönderilir. Bodian Music çalarken, aynı amaçla parçanın albümünün Kuwo kimliği albüm başına bir kez, yine giriş yapmadan Kuwo’ya gönderilir. Şarkı Sözü Penceresi’nin Spotify Canvas arka planı yalnızca Spotify’ın Mac’inizde tuttuğu önbelleği okur ve Spotify’dan hiçbir şey istemez; orada bulunan bir video, yalnızca videonun adresi gönderilerek Spotify’ın CDN’inden (canvaz.scdn.co) bir kez indirilir. Albüm notları ve sanatçı biyografileri ayrıca albümü sanatçı ve albüm adıyla YouTube Music’te arayabilir (Kaset’te ya da web’deki YouTube Music’te çalınan parçalar, çaların bildirdiği albüm ve sanatçı kimliklerini kullanır) ve albüm ile sanatçı sayfalarındaki Wikipedia açıklamasını getirebilir; Soda Music’te çalınan parçalar için albümün ve sanatçının herkese açık paylaşım sayfaları, Soda Music’in bildirdiği kimliklerle istenir. İkisi de hesap gerektirmez. Arayüz Çince olduğunda, Bodian Music’te çalınan parçalar ve LX Music’in Kuwo’dan çaldığı parçalar için parçanın Kuwo kimliği, albüm ve sanatçı kimliklerini bulmak üzere Kuwo’ya gönderilir; ardından albümün ve sanatçının tanıtımları bu kimliklerle, yine giriş yapmadan istenir. Kugou Music’te çalınan parçalar için motor, çalan dosyanın hangi albüme ait olduğunu Kugou’ya bir kez sorar; arayüz Çince olduğunda Kugou’nun albüm tanıtımı bu albüm kimliğiyle, sanatçı tanıtımı da albüm sanatçısının kimliğiyle, yine giriş yapmadan istenir.

</details>

<details>
<summary>Çeviri</summary>

Makine çevirisi yedeği (saptanmış olarak kapalıdır ve yalnızca aygıt üzerindeki Apple çevirisi kullanılamadığında devreye girer) **şarkı sözü metninin kendisini** parçalar hâlinde önce Google’ın web çevirisi uç noktasına, hâlâ çevrilmemiş kalanı da MyMemory’ye gönderir; MyMemory isteği rastgele üretilmiş bir e-posta parametresi taşır — asla sizinkini değil. Bergamot çeviri modeli (özellik varsayılan olarak kapalıdır) Mozilla’nın sunucularından indirilir; bu sunucular IP adresinizi ve seçtiğiniz dilleri görür. Bu, saptanmış sıradır: “Çeviri Kaynakları” altında sırayı değiştirebilir ve her kaynağı açıp kapatabilirsiniz; çevrimiçi kaynakların tümü kapalıyken şarkı sözleri çeviri için hiçbir yere gönderilmez. Microsoft Translator, DeepL ve Niutrans da aynı listededir ve saptanmış olarak kapalıdır; birini açarsanız sırası geldiğinde metin, girdiğiniz API anahtarıyla birlikte o hizmete de gider; anahtar macOS anahtar zincirinde saklanır. Aynı listedeki Google Çeviri için kendi Google Cloud Translation API anahtarınızı da girebilirsiniz: girdiğinizde, sıra Google’a geldiğinde metin ve anahtar önce Cloud Translation API’ye (translation.googleapis.com) gider, Google’ın web çevirisi uç noktasına yalnızca anahtar reddedilirse ya da bağlanılamazsa gider; bu anahtar da anahtar zincirinde saklanır. Yapay Zekâ Modeli satırı (o da varsayılan olarak kapalı) şarkı sözü metnini ve girdiyseniz API anahtarını, girdiğiniz OpenAI uyumlu adrese gönderir; örneğin OpenAI, Gemini, Claude, DeepSeek, OpenRouter veya Groq. Bu Mac’te çalışan bir modeli (Ollama, LM Studio) gösterirseniz sözler Mac’inizden çıkmaz. Bu anahtar da anahtar zincirinde saklanır.

</details>

<details>
<summary>Müzik videosu bölümleri, DNS sorguları ve güncelleme denetimi</summary>

YouTube Music’te bir müzik videosu oynatılırken, şarkı sözlerinin görüntüyle hizalanması için videonun müzik dışı bölümlerini bulmak üzere video kimliğinin SHA-256 özetinin ilk dört karakteri SponsorBlock’a gider; SponsorBlock bundan hangi video olduğunu anlayamaz. Sistem DNS’i bir şarkı sözü kaynağının alan adını çözemediğinde, alan adı Cloudflare (1.1.1.1) ve Google (8.8.8.8) üzerinden DNS-over-HTTPS ile çözülür. Hakkında sayfası yıldız sayısını GitHub API’sine en fazla altı saatte bir, beta güncellemelerine katıldıysanız sürüm listesini de en fazla saatte bir sorar; güncelleme denetimleri appcast’i ve güncellemeyi GitHub Releases’ten ya da geliştiricinin dl.yudaotor.me adresindeki yansısından getirir (Yazılım Güncelleme › Güncelleme Kaynağı; Otomatik’te Çin anakarasında önce yansı denenir) ve sistem profili göndermez. Last.fm yerleşik API Key ile bağlıyken ve bu anahtarda Pro varken Last.fm sayfası, Pro’nun ne zaman biteceğini göstermek için aynı yansıdan en fazla altı saatte bir küçük bir dosya okur; istek sizinle ilgili hiçbir şey taşımaz.

</details>

<details>
<summary>Anonim kullanım verileri</summary>

“Anonim Kullanım Verilerini Paylaş” saptanmış olarak açıktır (Ayarlar › Hakkında › Tanılar ve Veriler; ilk açılıştaki karşılama ekranında da aynı anahtar vardır). Günde en fazla bir kez geliştiricinin kendi sunucusuna (telemetry.yudaotor.me, bir Cloudflare Worker) şunları gönderir: Mac’inizde üretilmiş rastgele bir kurulum kimliği, Lyrimuse’un yeni mi kurulduğu yoksa eski bir sürümden mi yükseltildiği, Lyrimuse ve macOS sürümleri, çip, Mac’in model tanımlayıcısı (`Mac17,3` gibi) ve yerleşik ekranda çentik varsa çentiğin boyutu, ekranın dokunmayı destekleyip desteklemediği, çentiğin yakınında normal pencerelerin üstünde duran sistem pencerelerinin katmanı, konumu ve boyutu (yalnızca Apple’ın kendi süreçlerinin adı gönderilir), arayüz ve sistem dilleri, macOS ayarlarında belirlenmiş bölge, hangi özelliklerin açık olduğu (gösterim yüzeyleri, seçili çalarlar, hangi yerleşik şarkı sözü kaynaklarının kapalı olduğu, hangi eşleştirme algoritmasının seçili olduğu, çeviri ve telaffuz anahtarları, Lyrimuse’un Dock’ta gösterilip gösterilmediği, oturum açıldığında açılıp açılmadığı ve beta güncellemelerini alıp almadığı, Last.fm gibi hesapların bağlı olup olmadığı, hangi üçüncü taraf çalarlara ve tarayıcılara güvendiğiniz (yalnızca paket kimlikleri), hangi web çalarlarını eşlediğiniz, Lyrimuse’un Homebrew’dan mı yoksa doğrudan indirmeyle mi geldiği, kelime kelime zamanlamanın hangi biçimlerde kaydedildiği (TTML, YRC vb.), saptanmış değerinden değiştirdiğiniz ayarların adları (değerleri değil), menü çubuğu simgesinin stili gibi seçenekli ayarlarda hangi seçeneğin seçili olduğu, Çentik Sözleri’nin genişliğinin, genişletilmiş genişliğinin ve yazı boyutunun hangi aralıkta olduğu ve seçili çalarların hangi izinlerinin eksik olduğu), yazılım güncellemelerinin durumu (otomatik denetleme ile otomatik indirme ve yüklemenin açık olup olmadığı, indirilmiş bir güncellemenin ne kadardır beklediği, son güncelleme denetiminin sonucu, son denetimde ve son indirmede hangi güncelleme kaynaklarının kullanıldığı ve hangisinin seçili olduğu, Lyrimuse’un bir Uygulamalar klasöründen, bir disk görüntüsünden, macOS’in geçici bir konuma taşıdığı bir kopyadan ya da başka bir yerden mi çalıştığı (yol asla gönderilmez) ve ne kadardır çalıştığı), önceki günlerde hangi çalarların müzik çaldığı, uygulamanın kaç kez donduğu (her günün ilk birkaç donması için ayrıca ne kadar sürdüğü, açılıştan ya da uykudan uyanıştan ne kadar sonra olduğu, en son kullanılan çalar, hangi Lyrimuse pencerelerinin açık olduğu, Ayarlar açıksa hangi sayfasının gösterildiği ve donma sırasında o sayfanın düzeninin kaç kez hesaplandığı, sistemin ısıl durumu ve bellek baskısı, bu sırada Lyrimuse’un diskten kaç bellek sayfasını geri okumak zorunda kaldığı, o anda Lyrimuse’un ne kadar bellek kullandığı (aralık olarak), ana iş parçacığının bu sırada ne kadar CPU süresi harcadığı, bir şeyi mi yoksa işlemci sırasını mı beklediği ve hangi öncelikte olduğu, Lyrimuse’un kendi donma denetiminin ne kadar geç çalıştığı, bunun bir hata ayıklama bağlantısıyla bilerek tetiklenmiş bir test donması olup olmadığı, ekranın kilitli ya da kapalı olup olmadığı, Mac’in kilidinin ne kadar önce açıldığı, macOS’un Lyrimuse’un önceliğini düşürüp düşürmediği ve ana iş parçacığının çağrı yığını: sistem işlev adları ve Lyrimuse içindeki kod konumları, ayrıca çalışan programın derleme kimliği; düzelmeyen bir donmada ayrıca en fazla dört başka iş parçacığının aynı biçimdeki çağrı yığınları, iş parçacığı ya da kuyruk adlarıyla), bu donmalardan kaçının ekran kilitliyken ya da öncelik düşükken olduğu, macOS’un bir Lyrimuse penceresinde bitmeyen bir yerleşim döngüsünü kaç kez kestiği (hangi pencere, sınıf adı ve yerleşim aşaması) ve şarkı sözü penceresini kaç kez açtığınız, şarkı sözünü kaç kez kendiniz seçtiğiniz, zamanlamayı kaç kez ayarladığınız, bir şarkı sözü kartı paylaştığınız, şarkı sözünü parça dosyasına yazdığınız ya da Çentik Sözleri’ni genişlettiğiniz (ve bunların kaçının parmakla olduğu), çaldığınız parçaların kaçında kelime eşzamanlı, satır eşzamanlı ya da düz metin şarkı sözü olduğu, kaçının enstrümantal olduğu ya da şarkı sözü bulunamadığı (bulunamayanların kaçında hiçbir şarkı sözü kaynağının yanıt vermediği, bir kaynakta parça olup sözünün olmadığı ya da parçanın hiçbir kaynakta olmadığı), kelime eşzamanlı, satır eşzamanlı ve düz metin şarkı sözlerinin hangi şarkı sözü kaynağından geldiği, kelime ve satır eşzamanlı sözlerin Mac’inizden mi okunduğu yoksa internetten mi alındığı ve şarkı sözü olanların kaçının hangi dilde olduğu (şarkı sözlerinden belirlenir); Lyrimuse ya da şarkı sözü motoru çöktüğünde bir çökme özeti de gönderir (istisna türü ve sinyali, macOS’un işlemi sonlandırma nedeni (yollar çıkarılmıştır; bir pencerenin konumunu ve boyutunu içerebilir), çökmenin olduğu gün, yollar çıkarılmış olarak yığındaki işlev adları, çöken programın derleme kimliği, hangi tür Lyrimuse pencerelerinin açık olduğu, Ayarlar açıksa hangi sayfasının gösterildiği ve bunun bir hata ayıklama bağlantısından bilerek başlatılmış bir test çökmesi olup olmadığı). Önceki günlerin etkinliğiyle birlikte, Lyrimuse’un ve şarkı sözü motorunun her gün kullandığı en yüksek bellek miktarını, gün içinde genellikle kullandığı bellek miktarını, her birinin çalıştığı saat başına harcadığı CPU süresini ve Şarkı Sözü Penceresi ile Ayarlar penceresinin her gün ekranda ne kadar süre göründüğünü de yalnızca aralık olarak (ör. 200–400 MB), hiçbir zaman kesin değer olarak değil gönderir. Her oynatıcı için şarkı sözü zamanlama kaydırmasını da yalnızca aralık olarak gönderir: o oynatıcıda zaman damgalı sözlerin gösterildiği şarkı sayısı ve her şarkının son kaydırması için bunun o gün elle mi ayarlandığı, önceki bir ayardan mı korunduğu yoksa bir radyo istasyonu için mi olduğu, sözleri öne mi yoksa geriye mi aldığı ve ne kadar büyük olduğu (0,3 sn’den az, 0,3–1 sn, 1–3 sn, 3 sn ve üzeri), ayrıca Ayarlar’ın o oynatıcıya uyguladığı zamanlama kaydırmasının aralığı. Şarkı sözlerinin parça dosyalarına yazılmasında ne olduğunu da gün gün sayar; “Parça Dosyalarına Otomatik Yaz” ile “Parça Dosyasına Yaz…” ayrı sayılır: kaç yazmanın başarılı olduğu, kaçında başka bir uygulamanın yazdığı sözlerin değiştirildiği ve kaçının atlandığı ya da başarısız olduğu; neden yalnızca türüyle gönderilir (örneğin dosya bulut depolamada ya da biçimi desteklenmiyor); biçime veya etiketlerine yazılamıyorsa dosya uzantısı da (örneğin M4P) gönderilir, dosya adı veya yolu asla gönderilmez. Lyrimuse’un sıfırdan kurulduğu gün (güncellemeden sonra değil) o güne ait bir özeti de yalnızca bir kez gönderir: kurulum rehberinin nereye kadar ilerlediği ve tamamlanıp tamamlanmadığı, bir oynatıcının algılanıp algılanmadığı, bir şarkının çalınıp çalınmadığı, şarkı sözünün gösterilip gösterilmediği, şarkı sözü penceresinin açılıp açılmadığı, kaç şarkı çalındığı ve bunların kaçında şarkı sözü bulunamadığı (yalnızca aralık olarak) ve rehberin istediği her iznin verilip verilmediği, reddedilip reddedilmediği, istenip henüz yanıtlanmadığı ya da atlanıp atlanmadığı. Asla parça adları, sanatçılar, albümler, yerel yollar, hesap adları ya da kimlik bilgileri göndermez; sunucu IP adreslerini saklamaz, yalnızca Cloudflare’in bunlardan çıkardığı ülke ya da bölgeyi saklar. Kapatırsanız hiçbir şey gönderilmez.

</details>

<details>
<summary>Bağladığınız hesaplar: Last.fm, ListenBrainz, Discord</summary>

Bunun dışında yalnızca kendi bağladığınız hizmetler: Last.fm, ListenBrainz, anlık bildirim platformları, isteğe bağlı web aktarıcısı (ilk 10 sanatçı sayfası sanatçı avatarlarını Deezer’da arar). Discord ayarlarında “Discord’da Göster” açıkken parça adı, sanatçı, albüm, çalar adı, oynatma ilerlemesi, kapak URL’si ve parçaya ve sanatçıya giden bağlantılar (açarsanız söylenmekte olan satır ve düğmelerinizin bağlantıları da) Mac’inizdeki Discord uygulamasına verilir; o da bunları profilinizde gösterir. Kapak, mümkün olduğunda çalarınızın kendisinin sağladığı kapak, kendi web aktarıcınızda zaten bulunan kapak ya da NetEase Cloud Music, QQ Music veya Apple Music’teki aynı resimdir (motor çalarınızın kendi kapağına geçtiğinde, eşleştiklerini denetlemek için o resmin küçük bir önizlemesini bir kez indirir); aksi hâlde Apple Music parça ya da albüm kimliğiyle (veya sanatçı + parça adıyla) iTunes’da aranır, başka hiçbir şeyi olmayan bir video için de videonun YouTube küçük resim URL’si kullanılır. Apple Music ile, sanatçının sayfasını almak için parça kimliği araması aktarıcıda kapak zaten olsa bile çalışır. Bağlandıktan sonra Ayarlar’da gösterilen Discord avatarı (ve takıyorsanız önizleme için avatar dekorasyonunuz) Discord’un görsel sunucusundan (cdn.discordapp.com) indirilir; Ayarlar’daki Discord sayfası açıkken önizleme, kapağı çizmek için durumunuzdaki URL’den indirir.

</details>

<details>
<summary>Çaların kapağı küçükse daha net bir kapak</summary>

Çaların kendi kapağı küçük olduğunda motor, NetEase Cloud Music, QQ Music ya da Apple Music’teki eşleşen kapağın, çaların kendi tuttuğu kapağın (KKBOX’ın ve Amazon Music’in görsel sunucuları ile LX Music ve Bodian Music kapaklarının arkasındaki Kuwo ve Migu görsel sunucuları dahil) ve şarkı sözü kaynaklarının sonuçlarıyla gelen kapakların (Kugou’nun, Soda Music’in ve Deezer’ın görsel sunucuları gibi) küçük resimlerini, aynı resim olup olmadıklarını denetlemek için indirir; bir kapak URL’si boyutunu belirtmiyorsa boyutlarını okumak için görselin başını da getirir. Yalnızca görsel URL’si gönderilir.

</details>

<details>
<summary>Tarayıcıda Şarkı Sözleri ve OBS Çıkışı</summary>

Tarayıcıda Şarkı Sözleri ya da OBS Çıkışı açıkken (ikisi de saptanmış olarak kapalı) Lyrimuse bu Mac’te bir sayfa sunar (değiştirmediğiniz sürece 3939 ve 3940 numaralı bağlantı noktaları); “Yerel Ağ Erişimine İzin Ver” ayarını açana kadar onu yalnızca bu Mac açabilir, açtıktan sonra ağınızda olup bağlantıya sahip aygıtlar (bağlantı rastgele bir anahtar taşır) geçerli şarkı sözlerini, kapağı ve ilerlemeyi görebilir, “Uzaktan Denetime İzin Ver” açıkken oynatmayı da denetleyebilir. Kendiliğinden hiçbir yere bir şey göndermez.

</details>

<details>
<summary>Özel şarkı sözü kaynakları</summary>

Özel şarkı sözü kaynağı ekleyip açtıysanız (Deneysel altında; saptanmış olarak hiç kaynak yoktur), şarkı sözü aranırken eklediğiniz her betik parçanın adını, sanatçısını, albümünü, süresini ve biliniyorsa ISRC kodunu, ayrıca arayüz dilini, seçtiğiniz çeviri dilini ve biliniyorsa şarkının dilini alır; bir betik yalnızca bildirdiği sunuculara istek gönderebilir ve onlara ne göndereceği betiğe bağlıdır. Bir betik ayrıca parça kimliklerini almak istediğini bildirebilir: eklemeden önce gösterilen “Parça Kimlikleri” satırı hangi türleri istediğini listeler ve siz onayladıktan sonra Lyrimuse, çalan parçanın veya ondan sonra sıradaki parçaların şarkı sözlerini ararken çaların sağladığı ilgili kimlikleri de bu betiğe verir. On tür vardır: parçanın Apple Music kataloğundaki kimliği, Spotify parça kimliği, YouTube video kimliği, Amazon Music ASIN’i ve parçanın NetEase, QQ Music, Soda Music, Kugou, Kuwo ve KKBOX’taki şarkı kimliği. Betik yalnızca bildirdiği ve Lyrimuse’un o anda bildiği türleri alır; bunlar çalardan ve çaların Mac’inizde sakladığı verilerden gelir, Lyrimuse bunları bulmak için hiçbir istek göndermez. Aldığı kimliğin türü, betiğe parçanın hangi hizmette çalındığını da gösterir. ISRC de aynı şeyi gösterebilir, çünkü Lyrimuse bunu çalardan yalnızca Spotify ve Amazon Music ile alır. Bir betik ayrıca diğer şarkı sözü kaynaklarının bulduğu kimlikleri almak istediğini bildirebilir; bunlar “Diğer Kaynakların Kimlikleri” satırında listelenir. Siz onayladıktan sonra aynı aramalarda, yerleşik NetEase ve QQ Music kaynaklarının o aramada parça için bulduğu NetEase ve QQ Music şarkı kimliklerini de alır. İlgili kaynak kapalıysa veya parçayı bulamadıysa kimlik verilmez; Lyrimuse bunlar için ek bir istek göndermez. Diğer aramalar (sanatçı veya parça adının başka bir yazılışıyla yeniden denemeler, arka plandaki aramalar, elle arama ve “Test Et” düğmesi) yalnızca yukarıdaki parça bilgilerini göndermeye devam eder; parça kimliklerini paylaşmak istemiyorsanız bunları bildiren bir betik eklemeyin ya da kaynağı kapatın veya silin. Bir betik, sözlerini zaten kullanan parçalar için şarkı sözlerinin yeniden alınmasını isteyebilir (örneğin daha fazla içerik sağlamaya başladığında): böyle bir parça bir sonraki çalınışında Lyrimuse sözleri betikten yeniden ister ve yukarıdaki parça bilgilerini ve betiğin o parça için daha önce döndürdüğü arama sonucunu gönderir. Bir betiğin döndürdüğü sözlere, bildirdiği sunuculardan birindeki bir kapağın adresi eşlik edebilir. Lyrimuse görseli bu adresten şu durumlarda indirir: başka yerden kapak bulamayıp bunu kullandığında ve çaların sağladığı kapak küçük olduğunda, betiğinkinin aynı görselin daha net bir kopyası olup olmadığını denetlemek için; öyleyse o kopya kullanılır. Şarkı Sözü Yöneticisi de betiğin sonuçlarının yanında kapağı göstermek için, örneğin şarkı sözü ararken, onu indirir. Bu indirmelerin hepsi yalnızca betiğin bildirdiği sunuculara gider ve kaynak kapalıyken hiçbiri yapılmaz. Adresin kendisi hiçbir zaman ListenBrainz’e ya da Discord’a gönderilmez ve web aktarıcısı, motorun indirip kendi aktarıcınıza yüklediği kopyayı gösterir. Bir betik ayarlar bildirebilir; bunları kaynağın ayrıntı panelinden doldurursunuz: metin değerleri bu Mac’te şifrelenmeden saklanır ve betik bunları okuyabilir; kimlik bilgileri ise oturum açma anahtar zincirinde saklanır, her kaynak için tek bir öğe vardır ve bu öğe kaynağı sildiğinizde silinir. Lyrimuse bu değerleri betiğe vermez; yalnızca betiğin istediği yerde, bildirdiği sunuculara giden isteklerin başlıklarına yerleştirir. Bir betik bir klasörü okuduğunu da bildirebilir: bir klasör seçtiğinizde betik, o klasördeki ve en fazla iki düzey alttaki alt klasörlerdeki .lrc, .ttml ve .txt dosyalarının adlarını (alt klasör adları dahil), boyutlarını, değiştirilme tarihlerini ve içeriklerini okuyabilir ve bunları bildirdiği sunuculara gönderebilir; klasörün konumu ve içindeki diğer dosyalar betiğe verilmez. “URL Yapıştır…” ile bir kaynak eklediğinizde Lyrimuse betiği girdiğiniz https URL’sinden indirir; güncellemeleri denetlerken ise betiği, betiğin belirttiği güncelleme URL’sinden (belirtmemişse eklendiği URL’den) bir kez daha indirir: “Güncellemeleri Denetle” veya “Güncelle…” düğmesini tıklattığınızda ve “Güncellemeleri Otomatik Olarak Denetle” açıkken (saptanmış olarak açıktır) açık olan veya otomatik olarak kapatılmış her kaynak için günde en fazla bir kez. Bu istekler yalnızca Lyrimuse’un sürüm numarasını taşır: çerez, hesap, parça veya aygıt bilgisi ve yüklü betiğin sürümü yer almaz. Anonim kullanım verileri betiklerinizin adlarını, adreslerini ve sunucularını içermez; onlardan gelen şarkı sözleri tek bir etiket altında sayılır.

</details>

## Proje yapısı

Bu depo uygulamanın kendisidir:

- [`lyrimuse/`](lyrimuse) — uygulamanın kendisi (Swift, SwiftUI + AppKit)
- [`lyrimuse-engine/`](lyrimuse-engine) — şarkı sözlerini/kapakları çözüp uygulamaya ileten arka plan motoru (Go); otomatik olarak derlenip uygulamaya eklenir

<details>
<summary>İsteğe bağlı web sayfası: iki kardeş depo</summary>

İsteğe bağlı web deneyimi iki kardeş depoda yer alır; böylece uygulamaya dokunmadan ikisinden birini fork’layabilirsiniz:

| Depo | Görevi |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | Paylaşılabilir “şu an çalınan” web sayfasının kendisi, ayrıca fork’lamaya hazır bir şablon |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | Arkasındaki Cloudflare Worker aktarıcısı + canlı README rozeti; sıfırdan eksiksiz bir kurulum kılavuzuyla |

```
this repo (app + engine)  ──push──▶  nowplaying-workers (relay)  ◀──read──  nowplaying (web page)
```

</details>

## Teşekkürler

Mac’te masaüstü şarkı sözlerinin neler olabileceğini gösteren [LyricsX](https://github.com/ddddxxx/LyricsX)’e teşekkürler.

<details>
<summary>Lyrimuse’un üzerine kurulduğu açık kaynak projeler ve topluluk verileri</summary>

- [media-control](https://github.com/ungive/media-control) ve [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter): macOS’te neyin çaldığını okuma
- [Sparkle](https://github.com/sparkle-project/Sparkle): uygulama içi güncellemeler
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts): sistem genelinde klavye kestirmeleri
- [OpenCC](https://github.com/BYVoid/OpenCC): Basitleştirilmiş / Geleneksel Çince dönüştürme
- [rime-cantonese](https://github.com/rime/rime-cantonese): Kantonca Jyutping
- [taibun](https://github.com/andreihar/taibun) ve [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase): Güney Min Tâi-lô
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db): topluluk yapımı kelime kelime şarkı sözleri
- [LRCLIB](https://lrclib.net): açık eşzamanlı şarkı sözü veritabanı
- [Better Lyrics](https://better-lyrics.boidu.dev/): açık kaynaklı bir tarayıcı eklentisinin herkese açık şarkı sözü önbelleği
- [Unison](https://unison.betterlyrics.org/): topluluğun oluşturduğu açık şarkı sözü veritabanı; verileri Unison Community License 1.0 kapsamında kullanılır
- [SponsorBlock](https://sponsor.ajay.app): müzik videolarındaki müzik dışı bölümler

</details>

Lisans metinleri [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) dosyasındadır.
