# Lyrimuse, Last.fm’e ve ListenBrainz’e nasıl skroplar

*[English](scrobbling.md) · [简体中文](scrobbling.zh-CN.md) · [日本語](scrobbling.ja.md) · [한국어](scrobbling.ko.md) · [Español](scrobbling.es.md) · [Français](scrobbling.fr.md) · [Deutsch](scrobbling.de.md) · [Italiano](scrobbling.it.md) · [Português (Brasil)](scrobbling.pt-BR.md) · [Tiếng Việt](scrobbling.vi.md) · [Русский](scrobbling.ru.md) · [Українська](scrobbling.uk.md) · [ไทย](scrobbling.th.md) · **Türkçe** · [हिन्दी](scrobbling.hi.md)*

Lyrimuse dinlemelerinizi Last.fm’e, ListenBrainz’e ya da ikisine birden gönderebilir. Bir dinlemenin sayılıp sayılmadığına iki hizmet için de §1’deki kurallar karar verir ve ikisi de onu çaların aynı okumasından alır. Her hizmetin kendi gönderme zamanı, kısa parça anahtarı, çalar listesi ve eşleştirme modu vardır. §2, §4 ve §5 yalnızca Last.fm’i anlatır; §7 ListenBrainz’i anlatır.

## 1. Bir dinleme ne zaman sayılır

Bir dinleme, aşağıdaki koşulların **tümü** sağlandığında gönderilir:

| Kural | Değer |
|---|---|
| Yeterince uzun çalındı | parçanın yarısı, en fazla 240 saniye; uzunluk bilinmiyorsa 240 saniye. Her hizmet için daha geç noktalar seçilebilir; bkz. §1b |
| Parça yeterince uzun | `≥ 30s` (uzunluğu bilinmeyen parçalar geçer). Kapatılabilir; bkz. §1a |
| Reklam değil | Spotify reklam araları algılanır ve atlanır |

Çalma durumu 5 saniyede bir okunur ve geçen süre gerçek saate göre birikir; böylece duraklatınca sayım durur, ileri sarmak da süreyi şişirmez. İki okuma arasında 60 saniyeden fazla zaman geçmişse (Mac uyku moduna geçmişse veya motor yeniden başlatılmışsa) bu aralık sayıma eklenmez, atılır.

Bu eşikler [Last.fm’in skroplama yönergeleriyle](https://www.last.fm/api/scrobbling) uyumludur.

### 1a. 30 saniyeden kısa parçalar

Ayarlar → Last.fm → *Kurallar* → **30 Saniyeden Kısa Parçaları Skropla** (`scrobble_short_tracks`, saptanmış olarak **kapalı**). Last.fm’in *“The track must be longer than 30 seconds”* (parça 30 saniyeden uzun olmalıdır) kuralı istemci tarafında uygulanan bir kuraldır: sunucu kısa parçaları reddetmez ve “çok kısa” için bir yok sayma kodu da yoktur. Yaygın skroplayıcıların hepsi bu kurala uyar, Lyrimuse da saptanmış olarak uyar. Bu ayarı açarsanız kısa parçalar, yarısı çalınmış olma kuralını geçtiğinde sayılır (20 saniyelik bir parça için 10 saniye yeter). Bu anahtar yalnızca Last.fm içindir. ListenBrainz’in kendi anahtarı vardır: **30 Saniyeden Kısa Parçaları Gönder** (§7b), o da saptanmış olarak kapalıdır.

### 1b. Skroplama zamanı

Ayarlar → Last.fm → *Kurallar* → **Skroplama Zamanı** (`lastfm_scrobble_point`, saptanmış: **%50**). Bir dinlemenin Last.fm’e skroplanması için parçanın ne kadarının çalınmış olması gerektiğini belirler:

| Ayar | Değer | Ne zaman skroplanır |
|---|---|---|
| **%50** (saptanmış) | `50` | Yukarıdaki Last.fm kuralı: parçanın yarısı, en fazla 4 dakika |
| %75 / %90 | `75` / `90` | Parça uzunluğunun %75’i / %90’ı çalındığında; yalnızca çalınan süre sayılır, 4 dakika sınırı yoktur |
| Parça Sonu | `end` | Parça sonuna kadar çalındığında; ileri atlamak sayılmaz |

Last.fm’in kuralı bir alt sınırdır, bu yüzden %50’nin altında bir ayar yoktur. Bu ayar yalnızca Last.fm içindir: ListenBrainz’in aynı dört seçeneği olan kendi **Gönderme Zamanı** ayarı vardır (§7b) ve web aktarıcısı her zaman %50 noktasında gönderir. Seçilen noktadan önce atlanan bir parça o hizmete hiçbir şey göndermez; bu kaybolan bir skroplama değil, ayarın işini yapmasıdır. Uzunluğu bilinmeyen parçalar saptanmış kurala uyar.

*Parça Sonu*, parça değiştiğinde son gözlenen çalma konumuna bakılarak belirlenir: sona 12 saniyeden az kalmışsa (kısa parçalarda uzunluğun %10’u) parça sonuna kadar çalınmış sayılır; böylece çaların çapraz geçişi veya boşluksuz geçiş skroplamayı engellemez.

## 2. Last.fm’e neler gönderilir

`track.scrobble` geçmişinize kalıcı bir kayıt yazar; `track.updateNowPlaying` ise “şu an dinliyor” göstergesini ayarlar ve hiçbir şey saklamaz.

| Alan | `track.scrobble` | `track.updateNowPlaying` |
|---|---|---|
| `artist` | ✅ | ✅ |
| `track` | ✅ | ✅ |
| `timestamp` | ✅ | — |
| `album` | boş değilse | boş değilse |
| `duration` | biliniyorsa | biliniyorsa |

Last.fm’e bunlardan başka hiçbir şey gitmez. Last.fm API’si bir skroplamada `mbid`, `albumArtist`, `trackNumber`, `chosenByUser`, `streamId` ve `context` alanlarını da kabul eder; Lyrimuse bunların hiçbirini göndermez.

## 3. Neler yeniden yazılmaz

İki hizmetin de *Ham* modunda sanatçı, parça ve albüm adları tam olarak çaların bildirdiği gibi gönderilir. (İki hizmette de *Akıllı* ve *Özel* modlar adları değiştirebilir; bkz. §4 ve §7c.)
Uygulanan tek işlem görünmez karakter temizliğidir: bölünemez boşluklar ve tam genişlikli boşluklar sıradan boşluğa dönüştürülür, sıfır genişlikli karakterler ve BOM’lar silinir, art arda gelen boşluklar teke indirilir, baştaki ve sondaki boşluklar kırpılır. Bu temizlik yapılmazsa görünmez bir bölünemez boşluk Last.fm’de ayrı bir sanatçı kaydı oluşturur.

Görünen hiçbir şey değiştirilmez: büyük/küçük harf, Geleneksel ya da Basitleştirilmiş Çince, parantez içindeki alt başlıklar ve birden çok sanatçılı künyeler olduğu gibi kalır. `PRINCE` yine `PRINCE`, `無所謂` yine `無所謂` olarak kalır; `一口 (The Day You Left Me)` da alt başlığını korur.

Mevcut kurulumlar neden *Ham* modda kalıyor ve *Akıllı* neden yalnızca katalogda zaten olan bir girişi alıyor (§4):

- Lyrimuse eskiden tam olarak bunu yapıyordu. Yaklaşık 2.500 parçalık gerçek bir arşivin denetiminde, aralarında `USA for Africa` → `Xtc Planet` ve `LBI利比` → `Safehse` de bulunan yaklaşık 200 yeniden yazılmış sanatçı adı çıktı. Herkese açık bir Last.fm sanatçı sayfasına yazılmış skroplamalar sonradan düzeltilemez; düzeltme veritabanı dondurulmuştur.
- Last.fm’in skroplama kılavuzu bunu iki kez söyler: *“Do not use the corrections returned by the now playing service as input for the scrobble request, unless they have been explicitly approved by the user.”* (Kullanıcı açıkça onaylamadıkça, “now playing” hizmetinin döndürdüğü düzeltmeleri skroplama isteğinde girdi olarak kullanmayın.) `autocorrect` bayrağı ise [eski bir özellik olarak belgelenmiştir](https://support.last.fm/t/scrobbles-of-japanese-artists-getting-separated-by-romanization-of-their-name/119906).
- İncelenen dokuz açık kaynak skroplayıcıdan (Web Scrobbler, Pano Scrobbler, Navidrome, Maloja, rescrobbled, mpdscribble, mpdas, Koito, multi-scrobbler) hiçbiri saptanmış olarak sanatçı adlarını dış bir sorguya göre yeniden yazmaz.

## 4. Eşleştirme modu

Bu bölüm Last.fm ile ilgilidir. ListenBrainz aynı modları, aynı katalog sorgusunu ve aynı yazımı kullanır (§7c).
Ayarlar → Last.fm → *Kurallar* → **Eşleştirme Modu** (`~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-features.json` içindeki `lastfm_match_mode`):

| Mod | Değer | Etkisi |
|---|---|---|
| **Akıllı** (yeni kurulumlarda saptanmış) | `smart` | Bu parçanın Last.fm kataloğundaki kaydını bulur ve o kaydın sanatçısını ve parça adını gönderir (aşağıya bakın) |
| Özel | `custom` | Hangi kısımların değişebileceğini siz seçersiniz; aşağıya bakın |
| **Ham** (mevcut kurulumlarda saptanmış) | `raw` | Tam olarak çaların bildirdiği gönderilir, ağ isteği yapılmaz |

*Özel*, her alan için bir tane olmak üzere iki satır ekler:

| Satır | Seçenek | Etkisi |
|---|---|---|
| **Parça Adı** | Eşleşme | Parça adı katalog kaydındaki yazımla değiştirilebilir ve albüm adından ` - Single` / ` - EP` çıkarılır (`lastfm_match_track`) |
| | Ham | Parça adı bildirildiği gibi gönderilir |
| **Sanatçı** | Eşleşme | Sanatçı adı katalog kaydındaki yazımla değiştirilebilir (`lastfm_match_artist`) |
| | Yalnızca İlki | Ortak bir künyeyi ilk sanatçıya kısaltır (`Khalil Fong & Fiona Sit` → `Khalil Fong`); yalnızca metin işlemedir, ağ isteği yapılmaz (`lastfm_match_first_artist_only`) |
| | Ham | Sanatçı adı bildirildiği gibi gönderilir |

İki satırdan yalnızca birinde *Eşleşme* seçiliyse **bir aday ancak diğer alan zaten eşleşiyorsa kabul edilir**; yoksa katalogda bulunmayan bir birleşim ortaya çıkar ve dinleme yine tek dinleyicisi siz olan hayalet bir kayda düşer.

*Yalnızca İlki* ile *Eşleşme* farklı çalışır: *Yalnızca İlki* **yalnızca hiçbir şey eşleşmediğinde** uygulanır. Eşleşen bir yazım zaten Last.fm’in tanıdığı kayıttır; onu kısaltmak var olmayan bir kayıt üretir: `Hall & Oates / Maneater` (800 bin dinleyici) `Hall` olurdu. Bu yüzden Parça Adı *Ham* ile Sanatçı *Yalnızca İlki* birleşimi, eski *Yalnızca ilki* moduyla bayt bayt aynıdır ve yine ağ isteği yapmaz.

Bir `lyrimuse-features.json` dosyasının zaten bulunduğu her kurulumda saptanmış mod *Ham* olarak kalır, çünkü bir künyeyi kısaltmak geri alınamaz: Fiona Sit’i geçmişinizden siler. Navidrome’un aynı adlı seçeneği (`Lastfm.ScrobbleFirstArtistOnly`) de saptanmış olarak kapalıdır.

Bölme temkinlidir: `/`, `,` ve `&` işaretlerinden ayrı ele alınır; böylece `K/DA` ve `AC/DC`, `K` ve `AC` olarak bölünmez.

### Akıllı mod

Çaların bildirdiği ad ile Last.fm kataloğunun aynı ses kaydına verdiği ad çoğu zaman aynı karakterlerden oluşmaz; olduğu gibi gönderilen dinleme “hayalet” bir kayda düşer: MBID yok, albüm yok, süre sıfır, tek dinleyici var, o da siz. David Tao’nun 《那个女孩》 parçasında ölçüldü: çalar `陶喆, 卢广仲 / 那个女孩` bildirir ve Last.fm’de bu hiç yoktur; Basitleştirilmiş `陶喆 / 那个女孩` kaydının 126 dinleyicisi vardır; parçanın asıl kaydı ise Geleneksel **`陶喆 / 那個女孩`: 889 dinleyici, 4.580 dinleme, katalogda kayıtlı bir süre**. Last.fm’in kendi `autocorrect` özelliği işe yaramaz: Geleneksel ve Basitleştirilmiş Çince arasında eşleme yapmaz.

Bu yüzden *Akıllı*, göndermeden önce parçayı sorgular:

1. Bildirildiği hâliyle `track.getInfo`. **Kaydın bir MBID’si varsa** hiçbir şeye dokunulmaz, hiçbir zaman. MBID, gerçek bir katalog kimliğinin en güçlü işaretidir ve doğru künyelenmiş bir ortak çalışmanın (Hall & Oates) “daha çok dinleyici” gerekçesiyle solo bir sayfaya taşınmasını önleyen de odur.
2. Yoksa adaylar **tam olarak üç yerden** toplanır: bildirildiği hâliyle, künyedeki ilk sanatçı ve o sanatçının, parça adı aynı anahtara indirgenen kayıtları (`artist.getTopTracks`; zaten dinleyici sayısına göre sıralıdır).
3. Last.fm’in gerçekten kataloğunda bulunan adaylar (MBID’si, en az 500 dinleyicisi veya katalogda süresi olanlar; hayalet bir kaydın bu üçünden hiçbiri yoktur) arasında en çok dinleneni kazanır, süresi doğrulanır ve onun sanatçısı ile parça adı gönderilir; karar bir kez verilir, hep korunur. Uygun aday yoksa bildirildiği gibi gönderilir ve 90 gün sonra yeniden denetlenir.

`track.search` bilerek **kullanılmaz**: metni harfiyen arar; bu yüzden ne Geleneksel kaydı bulur ne de `张泽熙 / 那个女孩` gibi adı aynı ama şarkısı farklı sonuçları dışarıda bırakır. Parça adı indirgemesi yalnızca tek bir ses kaydının yazım farklarını birleştirir: Geleneksel ve Basitleştirilmiş Çince, varyant karakterler, aksan işaretleri, konuk sanatçı künyeleri (`(feat. X)`) ve yeniden yayın etiketleri (`(Remastered 2014)`, `(Bonus Track)`). **Live, Remix, akustik ve enstrümantal işaretleri her zaman korunur**: bunlar farklı ses kayıtlarıdır. Kazanan aday ayrıca bir süre denetiminden de geçmelidir (iki tarafın da süresi biliniyorsa ve aradaki fark 8 saniyeyi aşıyorsa reddedilir).

240 gerçek parça üzerinde ölçüldü: 33 parça yeniden yazıldı, 162 parça olduğu gibi gönderildi, 45 parçada karar verilemedi. Örnekler:

| Bildirilen | Gönderilen | Dinleyici |
|---|---|---|
| `周杰倫 / 手写的从前` | `周杰倫 / 手寫的從前` | 100 → 4.515 |
| `Wang Leehom / 奇遇的起点` | `王力宏 / 奇遇的起點` | 1 → 144 |
| `SZA & Phoebe Bridgers / Ghost in the Machine` | `SZA / Ghost in the Machine (feat. Phoebe Bridgers)` | 175 → 856.376 |
| `PRINCE / Walk Don't Walk (2023 Remaster)` | `Prince / Walk Don't Walk` | 231 → 16.178 |

Herhangi bir sorgu hatasında (ağ, istek sınırı, bozuk yanıt, ulaşılamayan parça listesi) etiketler bildirildiği gibi gönderilir ve hiçbir şey önbelleğe alınmaz; böylece geçici bir aksaklık hiçbir zaman kalıcı bir karara dönüşmez. Kararlar, onlara yol açan kanıtlarla birlikte `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-lastfm-catalog.json` dosyasında tutulur; her şeyin yeniden kararlaştırılması için dosyayı silin.

Eski anahtarlar hâlâ okunur ama artık yazılmaz ve davranış değişmeden taşınır: `lastfm_scrobble_artist_mode` için `smart` → Akıllı, `all` → Ham, `first` ise Parça Adı Ham, Sanatçı Yalnızca İlki olarak ayarlanmış Özel olur; daha eski mantıksal değer `lastfm_scrobble_first_artist_only=true`, `first` ile eşdeğerdir.

## 5. Last.fm skroplaması başarısız olursa

Hatalar sınıflandırılır, çünkü doğru tepki duruma göre değişir. Aşağıda “günlüğe yazılır”, dinlemenin yerel bir günlüğe yazıldığı anlamına gelir; **sonradan gönderme** bu dinlemeleri daha sonra gönderebilir. Sonradan gönderme, son dinlemelerinizin altındaki “gönderilecek dinleme” sayısının yanındaki **Sonradan Gönder** ile elle başlatılır.

| Ne oldu | Ne yapıyoruz |
|---|---|
| İsteğin Mac’inizden hiç çıkmadığı kesin (DNS, bağlantı kurulamadı) | Günlüğe yazılır; sonradan gönderme onu gönderebilir |
| Sunucu, kesinlikle saklanmadığı anlamına gelen bir nedenle reddetti (geçersiz kimlik bilgileri, istek sınırı) | Günlüğe yazılır; sonradan gönderme onu gönderebilir |
| Gönderildi ama sonucu bilinmiyor (zaman aşımı, kopan bağlantı, belirsiz sunucu hatası) | Günlüğe yazılır, ama sonradan gönderme onu **hiçbir zaman** otomatik olarak yeniden denemez |
| Sunucu parçayı aldı ve içeriğin kendisini reddetti | Günlüğe yazılmaz; sunucunun bildirdiği asıl neden gösterilir |

Üçüncü satırın nedeni şu: zaman aşımı, Last.fm’in dinlemeyi sakladığı ve yalnızca onayın kaybolduğu anlamına gelebilir. Yeniden denemek elle silinmesi gereken bir kopya oluşturur; bu yüzden belirsiz bir hata hiçbir zaman otomatik olarak yeniden denenmez.

Sonradan gönderme yalnızca **13 gün** geriye uzanır. Bir dinleme bir kez denendikten sonra gerçek zamanlı yol onu bir daha göndermez: dinleme, istek başarılı olduktan *sonra* değil, istek gönderilmeden *önce* denendi olarak işaretlenir; böylece istek sırasında yaşanan bir çökme ikinci bir gönderime yol açamaz.

## 6. Birleştirme nerede yapılır

Last.fm çaların bildirdiğini alır; bu yüzden aynı kişiyi hem `Khalil Fong` hem `方大同` olarak bildiren bir arşiv orada iki sanatçı gösterir.

Lyrimuse içinde dinleme sayıları, listeler ve “N. dinleme” numaraları bunları birleştirir: Geleneksel/Basitleştirilmiş Çince indirgemesi, adların Latin harfli yazımları için takma adlar, katalog eklerinin ayıklanması (`(Remastered 2014)`, `(feat. …)`, `(Explicit)`) ve sanatçı başına bir takma ad tablosu sayesinde. Birleştirme göndermeden önce değil yerelde yapılır, çünkü yerelde yanlış bir birleştirme bir yenilemeyle geri alınır, yanlış bir skroplama ise herkese açık bir sayfada kalıcı bir değişikliktir.

## 7. ListenBrainz

Ayarlar → Bağlı Hizmetler → ListenBrainz. Kullanıcı jetonunuzu yapıştırarak bağlanırsınız; Lyrimuse kaydetmeden önce jetonu ListenBrainz’de doğrular. Bir dinlemenin sayılıp sayılmadığını §1 belirler. Aşağıdaki ayarlar yalnızca ListenBrainz’e aittir, değiştirmek Last.fm’i etkilemez.

### 7a. Neler gönderilir

Biten bir dinleme, `listened_at` zamanıyla birlikte `single` olarak gönderilir. `playing_now` profilinizdeki “şimdi çalıyor” satırını gösterir ve hiçbir şey saklamaz.

| Alan | Ne zaman |
|---|---|
| `artist_name`, `track_name` | her zaman |
| `release_name` | çalar bir albüm bildirdiğinde ya da Apple Music kataloğunda bir albüm bulunduğunda |
| `duration_ms` | biliniyorsa |
| `media_player`, `submission_client`, `submission_client_version`, `source` | her zaman; `source` `mac`, iPhone’dan kopyalanan dinlemeler için `iphone` |
| `isrc` | çalar ISRC’yi bildirdiğinde ya da ISRC doğrulandığında |
| `recording_mbid` | bu ISRC MusicBrainz’de tek bir kayda denk geldiğinde ya da *Akıllı* / *Özel* kaydı bulduğunda (§7c) |
| `artist_mbids`, `release_mbid` | *Akıllı* / *Özel* bunları bulduğunda (§7c) |
| `spotify_id`, `origin_url`, `music_service` | yalnızca bu dinleme Spotify’da (uygulamada veya web çalarda) yapıldıysa |
| `lyrics`, `lyrics_tr`, `lyrics_roma`, `lyrics_yrc` | önbellekte varsa: şarkı sözü, çeviri, Latin harfli okunuş ve kelime kelime zamanlama. Bir dinleme en fazla 10 KB olabilir, bu yüzden sığana kadar bu listenin sonundan başlanarak çıkarılır |
| `cover_url`, `accent_color`, şarkı bağlantıları (`apple_music_url`, `spotify_url` vb.), `cover_source`, `lyrics_source` | biliniyorsa. Özel şarkı sözü kaynağından gelen kapak hiç gönderilmez, özel kaynağın adı yalnızca `plugin` olarak gönderilir |
| `progress_ms`, `progress_ts`, `playback_rate` | canlı ilerleme çubukları için çalma konumu |

### 7b. Kurallar

Hepsi ListenBrainz sayfasındadır: ilk anahtar üstte, hesabın altında, gerisi *Kurallar* altında. Anahtarlar `lyrimuse-features.json` dosyasındadır.

| Ayar | Anahtar | Saptanmış | Etkisi |
|---|---|---|---|
| **Dinlemeleri ListenBrainz’e Gönder** | `listenbrainz_submit` | açık | Kapalıyken hiçbir şey gönderilmez, “şimdi çalıyor” bile; yeniden gönderme kuyruğu bekler. Gönderme zamanına ulaşan her dinleme bunun yerine yerel günlüğe yazılır; anahtar kapalıyken bile **Yerel Dinlemeleri Sonradan Gönder** ile istediğiniz zaman gönderin (§7e) |
| **Gönderme Zamanı** | `listenbrainz_scrobble_point` | %50 | %50 / %75 / %90 / Parça Sonu, §1b’deki gibi değerlendirilir |
| **30 Saniyeden Kısa Parçaları Gönder** | `listenbrainz_short_tracks` | kapalı | §1a’daki gibi |
| **Gönderilecek Çalarlar** | `listenbrainz_excluded_bundles` | tüm çalarlar | Burada kapatılan çalar ListenBrainz’e hiçbir şey göndermez. Last.fm’in *Skroplanacak Çalarlar* listesinden ayrıdır |
| **Eşleştirme Modu** | `listenbrainz_write_mode` | Akıllı | bkz. §7c |

Jeton yokken de dinlemeler, gönderim duraklatıldığındaki gibi yerel günlüğe yazılır.

### 7c. Eşleştirme modu

| Mod | Değer | Etkisi |
|---|---|---|
| **Akıllı** (saptanmış) | `smart` | Sanatçı, başlık ve albüm Last.fm’deki *Akıllı* ile aynı yazımla gider (§4): Last.fm katalog kaydının sanatçısı ve başlığı, albümden ` - Single` / ` - EP` kaldırılır; Last.fm bağlı olmasa da sorgulanır. ListenBrainz’in özgün etiketler için bulduğu kayıt `recording_mbid` ve `artist_mbids` ekler, albüm adı tutarsa `release_mbid` de eklenir; sanatçı ya da başlık değiştiyse yalnızca kayıt yeni yazımla da tutuyorsa || Özel | `custom` | *Başlık* ve *Sanatçı* ayrı ayrı ayarlanır, seçenekler ve sonuçlar Last.fm’deki *Özel* ile aynıdır (§4); MusicBrainz kimlikleri Akıllı’daki gibi eklenir || Ham | `raw` | Tam olarak çaların bildirdiği, sorgu yapılmaz |

Sorgu, ListenBrainz’in kendi `GET /1/metadata/lookup/` uç noktasıdır; jetonunuzla gönderilir ve en fazla 3 saniye beklenir. Sonuçlar 7 gün, hiçbir şey bulunamadıysa 1 gün önbellekte tutulur. Zaman aşımı, hata, sonuç olmaması ya da hem sanatçısı hem başlığı etiketlerden farklı bir sonuç gelmesi durumunda dinleme bildirildiği gibi gider. ISRC zaten başka bir kaydı gösteriyorsa ISRC esas alınır. Mod, dinleme gerçekten gönderildiği anda uygulanır; bu yüzden kuyruktaki ve sonradan gönderilen dinlemeler o anda seçili olan modu kullanır. Gönderilmiş dinlemeler hiçbir zaman değiştirilmez. Mevcut kurulumlarda da saptanmış mod Akıllı’dır.

### 7d. Gönderim başarısız olursa

| Ne oldu | Ne yapıyoruz |
|---|---|
| Parça hâlâ çalıyor | 15 sn, 30 sn ve 1 dk sonra yeniden dener, ardından her 2 dakikada bir |
| Parça bitti | Dinleme yeniden gönderme kuyruğuna (`lyrimuse-lb-retry.json`) girer, her 5 dakikada bir sırayla yeniden gönderilir |
| Kuyrukta 1.000’den fazla dinleme var | En eskiler bir arşive (`lyrimuse-lb-unsent.jsonl`) taşınır, kuyruk boşalınca 200’er 200’er geri alınır |
| ListenBrainz içeriği reddetti (400 / 413) | Yeniden denenmez; özgün içerik arşivde kalır |
| Jeton reddedildi (401 / 403) | Dinlemeler kuyrukta bekler, bir bildirim çıkar ve kenar çubuğundaki ListenBrainz satırı kırmızıya döner. Yeni jetonla gönderim sürer |
| İstek sınırı (429) | Tüm gönderimler ortak bir bekleme süresine uyar: 30 sn, ardından 1, 2, 4 ve 8 dakika |

Yeniden göndermek güvenlidir, çünkü ListenBrainz aynı kullanıcı, zaman damgası ve parça adı için tek bir dinleme saklar: dinleme aslında ulaştıysa ve yalnızca yanıt kaybolduysa, yeniden gönderim ikinci bir kayıt oluşturmaz. Kuyruktaki en eski dinleme 30 dakika beklediğinde kenar çubuğundaki satır turuncuya döner.

### 7e. Yerel Dinlemeleri Sonradan Gönder

**Yerel Dinlemeleri Sonradan Gönder** (sayfanın üstünde, hesabın altında), yerel günlükteki dinlemelerden ListenBrainz’de henüz olmayanları gönderir: gönderim duraklatılmışken ya da jeton yokken yazılanlar ve Last.fm bağlı olmadığı ya da bir skroplama başarısız olduğu için yazılanlar. Test parçalarını, 30 saniyeden kısa parçaları (*30 Saniyeden Kısa Parçaları Gönder* açık değilse), *Gönderilecek Çalarlar*’da kapatılan çalarların dinlemelerini ve hâlâ kuyrukta ya da arşivde olanları atlar. Göndermeden önce aynı döneme ait herkese açık dinlemelerinizi okur; aynı saniyedeki ya da 10 saniye içinde aynı başlık veya sanatçıya sahip bir dinleme zaten var sayılır. Kalanlar `import` olarak, istek başına en fazla 1.000 dinleme halinde gönderilir. Hesabın altındaki kapsül kaç dinlemenin beklediğini gösterir; tıklayınca bu dinlemeler tarih aralığıyla listelenir (zaman, sanatçı, başlık, çalar) ve göndermek istemediklerinizi silebilirsiniz (yalnızca ListenBrainz’e gönderilmez). Yanındaki **Sonradan Gönder**’e tıklayana kadar hiçbir şey gönderilmez.

**Dosyadan İçe Aktar** (*Kurallar* kartında), kendi dışa aktardığınız bir Last.fm geçmişi için aynısını yapar: lastfm.ghan.nl veya lastfmstats.com ile dışa aktarılmış bir JSON veya CSV dosyası seçin (Last.fm'in kendi veri dışa aktarımı desteklenmez). Dosya yalnızca Mac'inizde okunur. Lyrimuse, dosyanın kapsadığı döneme ait herkese açık dinlemelerinizi okur ve yukarıdaki kuralın aynısıyla zaten var olanları ayırır; ardından satır, ListenBrainz'de olmayan kaç dinleme olduğunu ve tarih aralığını gösterir, bunları liste hâlinde görebilirsiniz. **Sonradan Gönder**'e tıklayana kadar hiçbir şey gönderilmez: dinlemeler `import` olarak, istek başına en fazla 1.000 adet gider; durdurup daha sonra sürdürebilirsiniz ve bir kez gönderilen dinleme yeniden gönderilmez. Hesabınız için ListenBrainz web sitesinde Last.fm içe aktarımı açıkken satır devre dışı kalır, çünkü bu dinlemeler iki kez kaydedilirdi.

### 7f. Bir dinlemeyi silmek

ListenBrainz sayfasında son dinlemelerden birine sağ tıklayıp **Bu Dinlemeyi Sil…** seçeneğini seçin. Lyrimuse jetonunuzla `POST /1/delete-listen` gönderir ve dinlemenin zamanını ve `recording_msid` değerini iletir. ListenBrainz dinlemeyi bir sonraki saat başında siler; Lyrimuse onu kendi sayımlarından hemen çıkarır. Last.fm’in skroplama silmek için herkese açık bir API’si yoktur, bu yüzden Last.fm sayfasında bu öğe bulunmaz.

### 7g. Last.fm’den geçiş

ListenBrainz başta boştur: yalnızca bağladıktan sonra gönderilenler oradadır. Şimdiye kadar yalnızca Last.fm kullandıysanız:

1. ListenBrainz’i bağlayın. Bundan sonra her dinleme iki hizmete de gider.
2. Last.fm geçmişinizi lastfm.ghan.nl veya lastfmstats.com ile JSON veya CSV olarak dışa aktarın. *Dosyadan İçe Aktar* satırındaki **Dışa Aktarma Sayfasını Aç…** ikisini de listeler; ikisi de bireylerin geliştirdiği üçüncü taraf araçlardır. lastfmstats.com'da indirmeden önce sayfanın yüklenmesinin bitmesini bekleyin, yoksa dosya eksik olur.
3. **Dosyadan İçe Aktar**’da dosyayı seçip **Sonradan Gönder**’e tıklayın (§7e). ListenBrainz’de zaten olan dinlemeler atlanır.

Last.fm bağlıyken ve henüz bir şey içe aktarılmadıysa ListenBrainz sayfasındaki *Öneriler* bu adımları gösterir; gerek kalmayınca oradan gizleyebilirsiniz.

ListenBrainz’de 200 veya daha az dinleme varsa aynı menüde **ListenBrainz Sitesinde İçe Aktar…** da bulunur: ListenBrainz’in kendi Last.fm içe aktarıcısı, dosya gerekmez. İçe aktarıcı her yeni Last.fm scrobble’ını almaya devam eder, bu yüzden her dinleme iki kez kaydedilir; *Öneriler* sizi beş adımda yönlendirir: ListenBrainz’e göndermeyi duraklatın (dinlemeler bu Mac’te kalır), sitede Last.fm’i bağlayıp “Start import from” alanını boş bırakın, “Synced” görünene kadar bekleyin (satır ilerlemeyi gösterir), sitede Last.fm bağlantısını kesin, ardından göndermeyi sürdürüp sonradan gönderin (§7e). Site Last.fm’den içe aktarırken Lyrimuse hâlâ gönderiyorsa yinelenme uyarısı **ListenBrainz’e Göndermeyi Duraklat** seçeneğini sunar.

İki hesap da bağlıyken *Kurallar* kartındaki **Last.fm’den eşitle**, son 30 günde yalnızca Last.fm’de olan dinlemeleri §7e’deki kuralla ekler; daha eskileri için Dosyadan İçe Aktar’ı kullanın. Last.fm’deki skroplarınızı okuduğu için Last.fm Pro gerekir; Pro yoksa satır Dosyadan İçe Aktar’ı gösterir. **Otomatik eşitle** bunu saatte bir, yalnızca açtıktan sonraki dinlemeler için çalıştırır.

Lyrimuse tüm dinleme geçmişinizi bir ListenBrainz dışa aktarımıyla okur: ilk seferde ve ListenBrainz’de Lyrimuse’un görmediği çok sayıda dinleme olduğunda (örneğin bir içe aktarmadan sonra) yeniden, en fazla günde bir kez. Her dışa aktarma bittiğinde ListenBrainz size bir e-posta gönderir; bir şey yapmanız gerekmez. Bu sırada sayfa başlığında “Dinleme geçmişi dışa aktarılıyor” görünür.

## 8. Sık sorulan sorular

**Lyrimuse’u skroplama olmadan kullanabilir miyim?**
Evet, saptanmış durum budur: Ayarlar’da Last.fm’i ya da ListenBrainz’i bağlayana kadar hiçbir şey skroplanmaz. Şarkı sözü ve kapak bulmak ayrı bir iştir: bir hesap bağlı olsun ya da olmasın, sanatçı ve parça adını herkese açık şarkı sözü sağlayıcılarına (Netease, QQ, Kugou, LRCLIB, AMLL) gönderir. Bu kaynaklar Ayarlar’da daraltılabilir veya kapatılabilir.

**Neden aynı sanatçı Last.fm profilimde iki kez görünüyor?**
Çalarınız iki farklı ad bildirdi ve ikisi de bildirildiği gibi gönderildi. Lyrimuse bunları kendi istatistiklerinde birleştirir; Last.fm’de birleştirmek için oradaki skroplamaları düzenlemeniz gerekir.

**Adlar göndermeden önce düzeltilebilir mi?**
Evet, ama kendi yazdığınız kurallarla değil, bir kataloğa göre. Last.fm’de *Akıllı* (yeni kurulumlarda saptanmış) sanatçıyı ve başlığı bu parçanın Last.fm kataloğundaki yazılışıyla gönderir; *Özel* ile başlığın mı, sanatçının mı değişeceğini ya da yalnızca ilk sanatçının mı gönderileceğini seçersiniz (§4). Mevcut kurulumlar *Ham* modda kalır; bunu Ayarlar → Last.fm → *Kurallar* → **Eşleştirme Modu** bölümünden değiştirebilirsiniz. ListenBrainz’de aynı modlar vardır ve aynı yazım gönderilir (§7c). Kendi değiştirme kurallarınızı yazacağınız bir tablo yoktur.

**iPhone’umdaki dinlemeler ne olacak?**
Lyrimuse bunları hiçbir zaman Last.fm’e göndermez; oraya Apple’ın kendi skroplamasıyla ulaşırlar. Lyrimuse bunları geri okur, böylece istatistiklerde Mac’teki dinlemelerle birlikte görünürler. ListenBrainz bağlıysa onları `source` değeri `iphone` olacak şekilde ListenBrainz’e de kopyalar. İkisi de skroplarınızı Last.fm’den geri okuduğu için Last.fm Pro gerektirir; Pro yoksa iPhone dinlemeleri yalnızca Last.fm’de kalır.

**Sanatçılar adları yeniden yazmadan Last.fm’de birleştirilebilir mi?**
API üzerinden olmaz. Last.fm’in `mbid` parametresi bir sanatçıyı değil, bir *parçayı* tanımlar; bu yüzden iki adı da olduğu gibi bırakıp “bu iki ad aynı kişi” demeye yarayan bir alan yoktur.

**Yerel dinleme günlüğü skroplamalarımı ikinci kez kaydeder mi?**
Hayır. Bir dinlemeyi yalnızca Last.fm bağlı değilse ya da Last.fm’e skroplama başarısız olduysa, veya dinleme gönderme zamanına ulaştığı anda ListenBrainz duraklatılmış ya da bağlı değilse kaydeder. Bu satırlar Sonradan Gönder’e tıklayana kadar Mac’inizde kalır. İki hizmet de bağlı ve sorunsuz çalışıyorsa günlük boş kalır.

---

*Kaynak kodu: [`lyrimuse-engine/lastfm.go`](../lyrimuse-engine/lastfm.go)
(`resolveScrobbleArtist`, `scrobble`, `updateNowPlaying`),
[`lyrimuse-engine/poller.go`](../lyrimuse-engine/poller.go)
(`listenThreshold`, `recordFailedMirror`),
[`lyrimuse-engine/lb.go`](../lyrimuse-engine/lb.go) (`lbMetaWith`, `submit`),
[`lyrimuse-engine/lbwritemode.go`](../lyrimuse-engine/lbwritemode.go) (`applyLBWriteMode`),
[`lyrimuse-engine/lbpending.go`](../lyrimuse-engine/lbpending.go) (`settleLBPending`),
[`lyrimuse-engine/lbretry.go`](../lyrimuse-engine/lbretry.go),
[`lyrimuse-engine/lbbackfill.go`](../lyrimuse-engine/lbbackfill.go).*
