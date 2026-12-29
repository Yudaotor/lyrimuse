<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Ikon Lyrimuse">

# Lyrimuse

**Lirik desktop, dirancang ulang untuk Mac.**

[![Unduh](https://img.shields.io/badge/Unduh-Versi%20terbaru-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-Instal%20satu%20perintah-555?style=for-the-badge&logo=homebrew&logoColor=white)](#mulai-menggunakan) [![Situs web](https://img.shields.io/badge/Situs%20web-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/id/)

**Bahasa / Language:** [English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Español](README.es.md) | [Français](README.fr.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português (Brasil)](README.pt-BR.md) | [Tiếng Việt](README.vi.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | [Türkçe](README.tr.md) | [हिन्दी](README.hi.md) | **Bahasa Indonesia**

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

<p align="center">Suka Lyrimuse? Beri <a href="https://github.com/Yudaotor/lyrimuse">star</a> ⭐ supaya makin banyak orang menemukannya</p>

<p align="center"><a href="#fitur">Fitur</a> · <a href="#mulai-menggunakan">Instalasi</a> · <a href="#faq">FAQ</a> · <a href="#mengatasi-masalah">Mengatasi masalah</a> · <a href="#menghapus-lyrimuse">Menghapus Lyrimuse</a> · <a href="#lisensi-dan-hak-cipta">Privasi dan hak cipta</a></p>

Lyrimuse adalah aplikasi lirik desktop open source untuk macOS. Aplikasi ini berjalan di menu bar dan menyorot lirik kata demi kata mengikuti lagu yang sedang diputar. Liriknya bisa mengambang di atas semua jendela, tampil di menu bar, di kapsul bergaya Dynamic Island di bawah notch, di Touch Bar, atau di jendela lirik penuh. Lyrimuse mendukung 31 pemutar, termasuk Apple Music, Spotify, Amazon Music, dan Kaset (aplikasi YouTube Music), ditambah pemutar web di browser, lalu memilih lirik yang paling cocok dari 18 sumber lirik, lengkap dengan terjemahan dan romanisasi kalau kamu perlu. Lyrimuse juga punya profil mendengarkan Last.fm dan men-scrobble lagu yang kamu putar.

**Pindah dari LyricsX?** LyricsX belum merilis versi baru lagi sejak April 2022. Lyrimuse mencakup apa yang dulu dilakukan LyricsX, terus diperbarui, dan menambah dukungan untuk pemutar musik berbahasa Mandarin, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead, dan pemutar web. Rinciannya ada di [perbandingan dengan LyricsX dan Lyric Fever](docs/lyrics-apps-comparison.md) yang sudah dicek faktanya satu per satu.

**Instal** lewat Homebrew, untuk Apple Silicon maupun Intel. Cara ini sekaligus membereskan peringatan Gatekeeper saat aplikasi pertama kali dibuka. Lebih suka mengunduh sendiri? Ambil [rilis terbaru](https://github.com/Yudaotor/lyrimuse/releases/latest), lalu ikuti langkah di [Mulai menggunakan](#mulai-menggunakan).

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.jpg">
  <img src="docs/images/hero-surfaces.jpg" alt="Tampilan lirik Lyrimuse: jendela lirik bergaya Apple Music, kapsul bergaya Dynamic Island, lirik mengambang dengan sorotan kata demi kata, lirik di menu bar, lirik di Touch Bar">
</picture>

<p align="center"><sub>Lima cara menampilkan lirik: Lyrics Window, kapsul bergaya Dynamic Island, lirik mengambang dengan sorotan kata demi kata, menu bar, dan Touch Bar</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Mesin lirik Lyrimuse: Lyrics Manager dan panel keputusan per lagu yang memberi skor pada setiap kandidat">
<p align="center"><sub>Lyrics Manager, dan panel yang menjelaskan kenapa sebuah lagu mendapat lirik itu, lengkap dengan skor setiap kandidat</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Profil mendengarkan Lyrimuse: statistik Last.fm, top chart, ringkasan saat tidak ada lagu yang diputar, heatmap mendengarkan setahun">
<p align="center"><sub>Angka dan chart Last.fm kamu, ringkasan yang muncul saat tidak ada lagu yang diputar, dan heatmap setahun ala GitHub</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Pengaturan Lyrimuse: editor dengan pratinjau langsung, pilihan banyak pemutar termasuk pemutar web, lirik di Touch Bar">
<p align="center"><sub>Lirik mengambang dan Dynamic Island bisa kamu atur sambil melihat pratinjau langsung, pemutarnya bisa lebih dari satu, dan lirik juga tampil di Touch Bar</sub></p>

## Fitur

> Letak setiap fitur di Settings, dan apakah fitur itu aktif atau tidak setelah instalasi, ada di **[daftar fitur](docs/feature-list.md)** (dalam bahasa Inggris).

### Lirik tersinkron kata demi kata, dicocokkan otomatis
- **Sorotan kata demi kata** yang terus mengikuti lagu.
- **18 sumber lirik, dicarikan untukmu**: NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB, LyricFind (lewat YouTube Music), Deezer, AMLL (database lirik kata demi kata yang disusun manual), Soda Music (dengan timing per kata miliknya sendiri), VIBE dan Genie (keduanya kuat untuk lagu Korea), PetitLyrics (kuat untuk lagu Jepang), Zing MP3 (kuat untuk lagu Vietnam), Megalobiz (disinkronkan oleh penggunanya, hanya dicek untuk lagu yang kamu putar), Better Lyrics (cache lirik publik dari sebuah ekstensi browser open source), Unison (database lirik terbuka yang dibangun komunitasnya), dan lirik Apple Music kalau kamu menghubungkan akunmu di Settings. Lirik Apple Music butuh langganan, dan banyak lagunya punya timing per kata. Kamu tidak perlu mencari sendiri.
- **Terjemahan dan romanisasi** di bawah lirik asli. Kalau sumbernya punya terjemahan dari komunitas, itu yang dipakai. Kalau tidak ada, nyalakan Translate When None Is Provided di Settings (default-nya mati), dan Mac kamu akan menerjemahkan lirik dengan framework Translation milik Apple, jadi liriknya tidak keluar dari komputermu. Penerjemah online baru dipakai kalau cara itu tidak bisa. Di Translation Sources kamu memilih penerjemah mana yang dipakai dan urutannya. Di daftar itu juga ada Bergamot, yang menerjemahkan langsung di Mac kamu, Microsoft Translator, DeepL, Niutrans, dan Google dengan API key milikmu sendiri, serta model AI apa pun yang kamu hubungkan. Tersedia 20 bahasa tujuan, termasuk bahasa Indonesia. Romanisasi ditentukan baris demi baris: lagu Mandarin dengan satu baris bahasa Jepang hanya mendapat cara baca di baris itu, bukan pinyin di seluruh lagu. Lagu Kanton mendapat Jyutping yang mengenali kata utuh. Lagu Hokkien mendapat cara baca Hokkien dari sumbernya, atau Tâi-lô kalau sumbernya tidak punya. Untuk bahasa Jepang kamu bisa memilih furigana: hiragana hanya di atas kanji, enak dipakai kalau kamu belajar bahasa Jepang dari lagu. Delapan belas bahasa lain, termasuk Rusia, Thai, Yunani, dan Hindi, juga mendapat cara baca, mengikuti romanisasi resmi tiap bahasa atau standar ISO. Cara baca per kata seperti furigana, pinyin, dan Jyutping tampil di bawah teks, atau di atasnya kalau Reading Position kamu atur ke Above.
- **Duet dipisah per penyanyi.** Kalau sumbernya (atau entri AMLL) menandai siapa menyanyikan baris yang mana, setiap bagian ditampilkan sendiri-sendiri, bukan dua suara yang menumpuk jadi satu.
- **Detail khas Apple Music di Lyrics Window**: vokal latar punya baris sendiri di bawah baris utama, baris duet yang bertumpuk menyala bersama sampai keduanya selesai, dan kata bahasa Inggris yang dinyanyikan panjang membesar dan bercahaya seperti di Apple Music.
- **Aksara Mandarin Sederhana atau Tradisional** untuk lirik, diatur terpisah dari bahasa aplikasinya.
- **Lyrics Manager**, untuk saat kamu ingin berbenah. Jelajahi, edit, hapus, atau cari ulang lirik lagu apa pun, hapus banyak sekaligus, dan bersihkan entri kosong yang ditinggalkan iklan dan podcast. Kalau timing satu lagu meleset, geser lagu itu saja. Satu tombol mencoba lagi semua lagu yang belum punya lirik, dan pemindaian ulang penuh memilih ulang lirik seluruh koleksimu dengan aturan pencocokan terbaru. Apa pun yang sudah kamu perbaiki sendiri tidak disentuh. Filter Low Confidence menampilkan lirik hasil pencocokan otomatis dengan skor paling rendah, jadi kamu bisa mengeceknya satu per satu. Kamu juga bisa mengimpor file .lrc atau satu folder sekaligus, bahkan untuk lagu yang belum pernah kamu putar, atau meminta Lyrimuse memantau sebuah folder. Saat file MP3, M4A, FLAC, atau audio lokal lain sedang diputar, Lyrimuse juga bisa menulis liriknya ke dalam file itu supaya pemutar lain ikut menampilkannya.
- **Satu lagu, satu lirik.** Lagu yang sama di pemutar berbeda atau dari rilis berbeda dikenali sebagai satu lagu: entri-entrinya berbagi lirik dan hasil editanmu, dan jumlah pemutarannya digabung. Entries for This Song di Lyrics Manager membandingkannya baris demi baris dan bisa memisahkan entri yang salah cocok.
- **Perbaiki lirik langsung dari Lyrics Window.** Cari lirik lain, cocokkan ulang lagunya, atau edit di editor teks kesukaanmu. Mengedit lirik kata demi kata hanya mengubah kata-katanya, jadi timing setiap kata tetap terjaga.
- **Bisa dipakai offline** untuk lagu yang liriknya sudah tersimpan di cache.

### Profil mendengarkan dan scrobbling: Last.fm dan ListenBrainz
- **Profil mendengarkan yang lengkap.** Hubungkan Last.fm dengan sekali klik dari baris Last.fm di bagian atas sidebar Settings (tanpa mengajukan API key, tanpa menyalin token), atau ListenBrainz dengan menempelkan tokennya, dan kamu mendapat total hari ini, 7 hari terakhir, dan sepanjang waktu, lagu yang sedang diputar, serta daftar lagu yang baru kamu putar lengkap dengan sampulnya, masing-masing dengan tombol hati untuk menyukai lagu itu (atau membatalkannya) di layanan tersebut. Lyrics Window, kapsul, dan Web Lyrics bisa menunjukkan sudah keberapa kalinya kamu mendengarkan lagu ini. Secara default, setiap pemutaran dikirim ke Last.fm sebagai lagu yang cocok di katalognya, jadi lagu dengan kredit duet, ejaan aksara Mandarin Sederhana / Tradisional, atau embel-embel seperti " - Single" atau "(Remastered)" tetap masuk ke halaman lagu yang benar. Pilih Raw di Settings kalau kamu mau mengirim persis seperti yang dilaporkan pemutar. ListenBrainz punya Matching Mode yang sama: ejaan artis dan judul yang dikirim sama dengan Last.fm, ditambah ID MusicBrainz ([cara kerja scrobbling](docs/scrobbling.md)).
- **Artis, album, dan lagu teratas** untuk 7 hari, 30 hari, setahun terakhir, atau sepanjang waktu, di Last.fm maupun ListenBrainz, masing-masing dengan perubahan peringkatnya dari periode sebelumnya. Chart ListenBrainz dihitung di Mac kamu dari riwayat mendengarkanmu, dengan cara yang sama seperti Last.fm. Klik nama artis untuk melihat lagunya yang paling sering kamu putar.
- **Footprint**, tab tersendiri di halaman kedua layanan. Bagian atasnya berisi angka-angka totalmu: sudah berapa hari sejak scrobble pertama, berapa hari yang ada pemutarannya dan rata-rata per hari, hari paling ramai, streak saat ini dan yang terpanjang, tahun ini sejauh ini dibandingkan dengan rentang yang sama di salah satu tahun sebelumnya, dan berapa lagi sampai angka bulat berikutnya. Di bawahnya ada heatmap setahun ala GitHub (klik satu hari untuk melihat apa yang paling sering kamu putar), jam dan hari kamu biasa mendengarkan, asal artis teratasmu, dan "On This Day", yang berisi lagu yang kamu putar pada tanggal ini di tahun-tahun sebelumnya.
- **Setiap pemutaran disimpan dulu di Mac kamu**, bahkan sebelum Last.fm terhubung. Hubungkan belakangan, lalu kirim pemutaran sekitar dua minggu terakhir dengan sekali klik (Last.fm tidak menerima yang lebih lama). ListenBrainz punya Backfill sendiri untuk pemutaran yang disimpan Mac kamu selama layanan itu dijeda atau belum terhubung.
- **Kamu yang menentukan kapan sebuah pemutaran dihitung**: di 50% seperti default Last.fm, di 75% atau 90%, atau hanya kalau lagunya benar-benar selesai, dan apakah lagu di bawah 30 detik ikut dihitung. Last.fm dan ListenBrainz punya pengaturan masing-masing untuk keduanya. Kamu juga bisa mengecualikan sebuah pemutar dari salah satu layanan, jadi pemutarannya tidak pernah masuk ke riwayat di sana.
- **Riwayat yang sama muncul di Lyrics Window** saat tidak ada lagu yang diputar, jadi yang kamu lihat adalah ringkasan, bukan layar kosong (selengkapnya di bawah). Kalau kedua layanan terhubung, Stats Source menentukan datanya diambil dari mana.

### Lirik mengambang, lirik di menu bar, Dynamic Island, Touch Bar, atau jendela lirik penuh
- **Pakai beberapa pemutar, atau biarkan Lyrimuse yang memilih.** Apple Music, Spotify, dan Kaset dibaca dengan izin Automation. QQ Music, NetEase Cloud Music, Kugou Music (di Mac Apple Silicon juga aplikasi iPad-nya dan Kugou Concept), Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, dan LX Music dibaca lewat MediaRemote milik macOS dan tidak butuh izin apa pun. Aktifkan kombinasi mana saja di Settings, atau biarkan di deteksi otomatis, dan Lyrimuse mengikuti apa pun yang ditampilkan macOS sebagai Now Playing.
- **Radio Apple Music juga bisa.** Liriknya mengikuti setiap lagu di stasiun itu. Saat penyiar sedang bicara, yang tampil adalah nama dan logo stasiunnya, bukan lagu sebelumnya. Radio punya offset timing sendiri, jadi cukup atur sekali untuk satu stasiun lalu lupakan.
- **Pemutar di browser juga bisa.** Pasangkan browser sekali saja, dan YouTube Music atau Spotify Web bekerja seperti pemutar lainnya, dengan lirik yang mengikuti progress bar di halamannya. YouTube Music dan Spotify yang dipasang sebagai aplikasi dari Chrome, Edge, atau Brave juga termasuk. Tes sekali klik langsung memberi tahu apakah browser itu bisa dikontrol. Firefox, Zen, dan browser lain berbasis Firefox juga bisa setelah kamu memasang [ekstensi Lyrimuse](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/). Selama iklan, kapsul berubah hitam dan menunjukkan sisa waktunya dan sudah iklan ke berapa dari total berapa. Iklan YouTube Music mendapat tombol lewati, atau bisa dilewati otomatis.
- **Pilih cara menampilkannya**, dalam kombinasi apa pun atau tanpa tampilan sama sekali:
  - overlay di desktop yang bisa kamu seret ke mana saja, atau disematkan di tengah atas layar atau tepat di atas Dock, dan tetap tampil di atas game yang berjalan dalam mode borderless full screen;
  - kapsul bergaya Dynamic Island di bagian atas layar. Mulai dari preset gaya (Default, Minimal, Flush, atau Full) atau simpan gayamu sendiri, dan pakai Show Lyrics In untuk menaruh lirik di bawah notch, di sisi kiri dan kanan notch, di tengah baris menu bar, atau tidak sama sekali. Kapsul bisa menampilkan sampul album dan memburamkannya di latar belakang, memudarkan baris liriknya supaya klik tembus ke bawahnya, dan tampil di Lock Screen kalau kamu menyalakannya. Saat dibuka, ada sebaris tombol aksi cepat yang susunannya kamu atur sendiri; tekan lama atau klik kanan untuk menambah, menghapus, dan memindahkannya langsung di situ. Salah satunya, Open Menu Bar Panel, membuka panel tepat di bawah kapsul. Klik gelombang audionya untuk mengganti perangkat output dan mengatur volume;
  - Touch Bar di MacBook Pro yang memilikinya, dengan baris lirik yang bergulir mengikuti nyanyian, ditambah sampul album dan kontrol pemutaran kalau kamu mau, dan menyingkir saat kamu mengetik supaya saran ketikan tetap terlihat;
  - Lyrics Window yang ukurannya bisa diubah, meniru halaman lirik Apple Music: dua kolom, sampul buram di latar belakang, seluruh lagu bergulir ke baris yang sedang dinyanyikan, sampul album bergerak kalau Apple Music punya versi bergeraknya, dan video Canvas Spotify yang berulang sebagai latar belakang kalau lagunya punya. Kata-kata terisi warna saat dinyanyikan, dengan ketebalan, warna, dan perataan pilihanmu, dan HDR Highlight bisa membuat bagian yang sudah dinyanyikan menyala lebih terang dari putih di layar HDR. Slider Font Scale, jarak, peredupan, dan Blur mengatur seberapa besar barisnya, seberapa jauh jaraknya, dan seberapa pudar baris yang tidak sedang dinyanyikan, sementara romanisasi dan terjemahan bisa punya font, ketebalan, dan warna masing-masing.
- **Lirik di menu bar (mode teks).** Baris yang sedang dinyanyikan tampil langsung di menu bar. Baris panjang bergulir, tidak terpotong di tengah (bisa dikembalikan ke mode potong). Baris kedua bisa menampilkan baris berikutnya, terjemahan, atau romanisasi, dan kapsul juga bisa begitu.
- **Panel menu bar yang bisa kamu susun seperti Control Center.** Klik ikon di menu bar untuk melihat lagu, kontrol pemutaran, dan deretan tile. Seret, ubah ukuran, tambah, atau hapus tile, tekan lama untuk membuka pengaturannya, dan susun ulang bar bagian bawah. Tile juga bisa ditata dari Settings. Panel ini bisa dibuka dengan pintasan dan dipakai sepenuhnya dari keyboard.
- **Seret progress bar untuk berpindah posisi lagu**, di Lyrics Window dan di kapsul.
- **Shuffle, repeat, Favorite, dan volume** langsung di Lyrics Window, selama pemutarnya mengizinkan: Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Bodian Music, Amazon Music, dan YouTube Music di browser masing-masing mendukung sebagian atau semuanya, sedangkan NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, dan LX Music punya Favorite. Favorite juga ada di kapsul yang sedang dibuka, dan bisa diberi pintasan.
- **Buka lagu di tempat asalnya** dari menu "⋯" atau panel info. Apple Music terbuka di aplikasinya, Spotify langsung menuju lagu yang sedang diputar, dan KKBOX membuka lagu, album, atau artis di aplikasinya sendiri. QQ Music, Soda Music, Spotify, Amazon Music, dan YouTube Music (kalau kamu memutarnya di Kaset) membuka halaman lagu, album, atau artis di web, dan NetEase Cloud Music membuka halaman lagunya. Tautannya sudah ditemukan Lyrimuse saat mengambil lirik atau dibaca dari data pemutar di Mac kamu, jadi tidak ada yang perlu dicari.
- **Saat tidak ada lagu yang diputar**, Lyrics Window menampilkan total hari ini dan minggu ini, kartu "On This Day", dan lagu yang baru kamu putar lengkap dengan sampulnya, masing-masing terhubung ke halaman album atau artisnya di Apple Music.
- **Lyrics Window mini**: kartu kecil yang menampilkan satu baris, dua baris, atau seluruh lirik yang bergulir, dengan latar belakang, warna teks, font, ketebalan, dan warna nyanyian sendiri; efek karaoke kata demi kata bisa dimatikan khusus di sini.
- **Web Lyrics di HP, tablet, atau siaran streaming.** Buka Lyrics Window di browser perangkat lain dan jadikan layar kedua, dengan kontrol pemutaran dan ketuk untuk melompat ke baris tertentu kalau kamu mengizinkannya. OBS Output menampilkan lirik mengambang di siaran streaming kamu sebagai browser source transparan. Keduanya hanya bisa dibuka di Mac ini sampai kamu mengizinkan akses jaringan lokal, dan perangkat lain terhubung dengan memindai kode QR.
- **Catatan lagu, catatan album, dan biografi artis.** Klik judul, nama artis, atau nama album di Lyrics Window atau di kapsul yang sedang dibuka untuk membacanya. Catatan album dan biografi artis berasal dari Apple Music, atau kalau di sana tidak ada, dari Soda Music (lagu yang diputar di Soda Music, hanya untuk antarmuka bahasa Mandarin), Kugou Music (lagu yang diputar di Kugou Music, hanya untuk antarmuka bahasa Mandarin), NetEase Cloud Music (hanya untuk antarmuka bahasa Mandarin), artikel Wikipedia yang ditampilkan YouTube Music (dalam bahasa antarmuka), atau Last.fm; catatan lagu berasal dari QQ Music (hanya untuk antarmuka bahasa Mandarin) atau Last.fm.
- **Atur tampilannya sesukamu**: font (font sistem, atau file .ttf / .otf milikmu), ukuran, warna teks / latar belakang / bayangan, tema tersimpan atau warna yang diambil dari sampul album yang sedang diputar, dan lebar overlay, ditambah warna lirik pelangi yang mengalir.
- **Tidak terlihat di tangkapan layar, rekaman, dan saat berbagi layar.** Kamu tetap melihatnya. Orang lain tidak.
- **Menyembunyikan diri saat lagu dijeda**, jadi tidak memenuhi desktop tanpa guna. Lyrimuse juga bisa menyingkir untuk lagu instrumental, lagu tanpa lirik, dan aplikasi layar penuh, dan overlay-nya bisa ikut ke layar tempat jendela yang sedang kamu pakai.

### Detail sehari-hari
- **Antarmuka dalam bahasa Inggris, Mandarin Sederhana, Mandarin Tradisional, Jepang, Korea, Spanyol, Prancis, Jerman, Italia, Portugis Brasil, Vietnam, Rusia, Ukraina, Thai, Turki, dan Hindi**, dan pergantian bahasanya langsung berlaku tanpa memulai ulang aplikasi. Bahasa Indonesia belum tersedia, jadi pakai saja antarmuka bahasa Inggris; nama menu dan pengaturan di halaman ini juga mengikuti versi itu. Menemukan terjemahan yang janggal? Pull request selalu diterima; setiap bahasa punya panduan gaya di `lyrimuse/Localization/`.
- **Liquid Glass di macOS 26.** Settings, panel menu bar, Lyrics Window, Lyrics Manager, dan panduan penyiapan dibuat dengan Liquid Glass, dan sebagian besarnya bisa tetap terang atau gelap tanpa mengikuti sistem.
- **Pintasan keyboard** untuk setiap aksi, dari menyembunyikan semua lirik sampai menyukai lagu. Awalnya tidak ada yang dipasang, jadi kamu sendiri yang memilih tombolnya. Setiap aksi juga punya tautan `lyrimuse://` yang bisa kamu panggil dari Shortcuts, Raycast, atau Alfred, dan dari Shortcuts, sebuah tautan bisa mengembalikan data lagu yang sedang diputar ([Skema URL](docs/url-scheme.md)).
- **Pencarian di Settings.** Ketik di sidebar, dan Settings bergulir ke baris yang cocok lalu menyorotnya, sambil membuka grup yang terlipat kalau perlu.
- **Memperbarui diri sendiri.** Lyrimuse mengecek pembaruan sendiri, atau saat kamu memintanya dari menu bar. Pembaruan dipasang dari halaman Software Update di Settings, lengkap dengan catatan rilis dan progresnya, dan kamu bisa ikut mencoba versi beta. Pembaruan yang sudah diunduh terpasang sendiri saat kamu sedang tidak di depan Mac dan tidak ada lagu yang diputar. Kalau sudah sehari belum terpasang, atau ada versi baru saat unduhan otomatis dimatikan, muncul titik di ikon menu bar dan sebuah notifikasi.
- **Mulai bersama pemutarmu**, diatur per pemutar dan ke dua arah: buka pemutar saat Lyrimuse dibuka, buka Lyrimuse saat pemutar dibuka, dan kalau mau, tutup Lyrimuse setelah semua pemutar yang diikutinya ditutup.
- **Launch Silently** kalau kamu ingin Lyrimuse mulai tanpa jendela sama sekali, cukup ikon di menu bar.
- **Pindah ke Mac baru?** Ekspor seluruh pengaturanmu lalu impor di sana. Kalau ada yang bermasalah, tersedia juga ekspor diagnostik sekali klik.

### Fitur tambahan (opsional)

<details>
<summary>ListenBrainz, status Discord, halaman now playing yang bisa dibagikan, dan ringkasan harian / mingguan / bulanan / tahunan</summary>

Semuanya mati sampai kamu menyalakannya di Settings:

- **Scrobble juga ke [ListenBrainz](https://listenbrainz.org).** Setiap pemutaran dikirim ke kedua layanan dari pembacaan pemutar yang sama, jadi kedua riwayatnya tetap selaras. Dengan Last.fm Pro, pemutaran dari iPhone kamu (yang tercatat lewat Last.fm) ikut disalin ke ListenBrainz, jadi hasil akhirnya satu riwayat untuk kedua perangkat, bukan dua. Kamu juga bisa mengimpor riwayat Last.fm dari file hasil ekspor. Halamannya punya statistik, chart, dan footprint yang sama dengan halaman Last.fm, dan kamu bisa menghapus catatan pemutaran di sana; ListenBrainz benar-benar menghapusnya di awal jam berikutnya. Pengiriman bisa dijeda, dan pemutarannya tetap di Mac kamu sampai kamu menjalankan Backfill. Catatan yang gagal terkirim menunggu di antrean dan dikirim lagi nanti. ListenBrainz punya daftar pemutar sendiri yang dikirim (terpisah dari Last.fm), dan kamu diberi peringatan kalau akun ListenBrainz-mu juga terhubung ke Spotify atau sedang mengimpor dari Last.fm, karena setiap lagu akan tercatat dua kali.
- **Halaman "now playing" publik yang bisa kamu bagikan**: pemutaran langsung, riwayat, buku tamu, reaksi, penghitung pengunjung, papan 10 artis teratas, tampilan piringan hitam, tema terang dan gelap, serta pratinjau tautan yang rapi di aplikasi chat. **[Panduan Fitur Web](https://github.com/Yudaotor/nowplaying-workers#readme)** menjelaskannya langkah demi langkah dengan tangkapan layar.
- **Ringkasan mendengarkan harian, mingguan, bulanan, dan tahunan**, dikirim ke sebanyak mungkin kanal yang kamu mau: Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack, atau webhook umum. Setiap kanal bisa mengirim pesan tes, dan riwayat pengiriman menunjukkan apa saja yang sudah sampai.
- **Tampilkan lagu yang kamu dengarkan di Discord.** Profil dan daftar temanmu menampilkan pemutar yang kamu pakai, lagu, artis, sampul album, dan progress bar, dan judul lagu serta nama artisnya tertaut ke halaman masing-masing di situs pemutar itu. Baris album bisa menampilkan lirik yang sedang dinyanyikan, dan kamu bisa menambahkan sampai dua tombol. Lencana kecil Lyrimuse atau pemutarnya ada di sudut sampul (atau tanpa lencana), dan lagu yang dijeda bisa tetap tampil dengan ikon jeda. Kamu menentukan pemutar mana yang ditampilkan, bisa menampilkan nama pemutarnya saja tanpa judul lagu, dan bisa menyembunyikannya sementara.

ListenBrainz dan Discord ada di **Linked Platforms** di bagian atas sidebar Settings, di bawah Last.fm, Web Push ada di **Labs**, dan Push Alerts ada di kelompok bagian lainnya. Setiap kartu dilengkapi langkah penyiapannya sendiri: di mana mendapatkan API key atau token, cara menghubungkan akun, cara mendapatkan URL webhook untuk layanan push kamu. Hanya halaman web yang punya panduan terpisah, dan kamu tidak perlu semuanya. Dengan ListenBrainz saja, halamannya sudah menampilkan pemutaran langsung dan riwayat tanpa Cloudflare Worker. Pasang Worker kalau kamu juga mau buku tamu, reaksi, penghitung pengunjung, papan 10 teratas, dan pembaruan yang lebih cepat; caranya ada di panduan itu.

</details>

**Sumber lirik kustom (eksperimental).** Di **Settings › Labs › Custom Lyrics Sources** kamu bisa menambahkan sumber lirik dengan memilih file JavaScript di Mac kamu atau menempelkan URL https sebuah skrip, lalu Lyrimuse memakainya bersama sumber bawaan. Host yang dideklarasikan skrip, serta ID lagu yang ingin diterimanya, ditampilkan sebelum kamu menambahkannya, dan skrip baru ditambahkan setelah kamu mengonfirmasi. Setiap sumber berjalan di prosesnya sendiri yang dibatasi dan hanya bisa menjangkau host tersebut, dan kamu bisa mengetesnya dengan judul lagu dari panel detailnya. Skrip bisa punya pengaturan, misalnya alamat dan token akses server yang kamu jalankan sendiri, yang kamu isi dari panel detail sumber itu; kredensial di antaranya disimpan di Keychain, dan Lyrimuse memasukkannya ke permintaan yang dikirim skrip ke host yang dideklarasikan tanpa menyerahkannya ke skrip. Skrip juga bisa memintamu memilih sebuah folder dan membaca file lirik .lrc, .ttml, dan .txt di dalamnya. Ini pun ditampilkan sebelum kamu menambahkan sumbernya. Selain lirik, skrip bisa menyediakan tautan ke halaman lagu, sampul, dan ejaan umum nama artis; sampul dan nama itu dipakai kalau Lyrimuse tidak menemukannya di tempat lain. Kalau Matching Algorithm diatur ke Priority Order, sumber yang aktif bisa ditempatkan di urutan mana saja. Sumber yang menyediakan liriknya sendiri, bukan meneruskan lirik dari sumber lain, bisa ditandai sebagai Independent Source di panel detailnya (default-nya mati), supaya sumber itu dan sumber lirik lain bisa saling menguatkan. Sumber yang ditambahkan dari URL, atau yang skripnya mencantumkan URL pembaruan, dicek pembaruannya paling banyak sekali sehari selama sumber itu aktif, atau setelah dimatikan otomatis (Check for Updates Automatically bisa kamu matikan), dan kamu bisa mengklik Check for Updates kapan saja; versi baru hanya diberitahukan, memperbaruinya terserah kamu, dan pembaruan yang meminta akses lebih banyak harus dikonfirmasi lagi. Kalau sebuah skrip ditandatangani, Lyrimuse mengingat kunci publiknya dan sejak itu hanya menerima pembaruan yang ditandatangani dengan kunci yang sama. Sumber yang terus gagal atau memakai terlalu banyak memori dimatikan otomatis, dan daftarnya menunjukkan alasannya; lirik yang sudah ditemukannya tetap disimpan, mencentangnya lagi di Lyrics › Source mengaktifkannya kembali, dan kesalahan saat kamu offline atau servernya mati tidak dihitung. Kalau server melaporkan jatah permintaan hari itu tinggal 100 atau kurang, sisanya disimpan untuk lagu yang sedang diputar dan pencarian manual, dan pencarian di latar belakang menunggu sampai kuotanya direset. Jumlah yang ditambahkan tidak dibatasi, dan paling banyak 10 bisa aktif sekaligus. Repositori ini menyertakan dua skrip contoh, satu untuk LRCLIB dan satu templat untuk server yang kamu jalankan sendiri. Kamu bisa memakainya apa adanya atau sebagai titik awal untuk skripmu sendiri; [panduan skrip](docs/plugins/README.md) menjelaskan cara menulisnya. Skrip lain kamu pilih dan tambahkan sendiri, dan Lyrimuse tidak meninjaunya; untuk masalah pada skripnya, silakan hubungi pembuatnya. Fitur ini masih eksperimental, dan antarmuka skripnya bisa berubah di versi mendatang.

## Mulai menggunakan

Rilis Lyrimuse ditandatangani dengan sertifikat milik proyek ini sendiri, bukan Apple Developer ID, jadi tidak satu pun opsi di bawah ini membutuhkan akun Apple Developer. Konsekuensinya, saat aplikasi pertama kali dibuka, Gatekeeper akan bilang aplikasinya "from an unidentified developer" (dari pengembang yang tidak dikenal). Homebrew (Opsi A) membereskannya untukmu. Di opsi lain, peringatan ini wajar, bukan bug, dan Opsi B menjelaskan cara melewatinya, cukup sekali.

### Opsi A: Instal lewat Homebrew (disarankan)

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

Cara ini otomatis menghapus karantina Gatekeeper sebagai bagian dari instalasi, jadi tidak ada langkah lanjutan. Buka Lyrimuse dari `/Applications` (atau Spotlight) begitu `brew install` selesai. `brew upgrade --cask lyrimuse` mengambil rilis baru dengan cara yang sama.

### Opsi B: Unduh rilis siap pakai secara manual

1. Unduh dari [halaman Releases](https://github.com/Yudaotor/lyrimuse/releases). **Cek dulu jenis Mac kamu** (menu Apple → About This Mac / Mengenai Mac Ini → "Chip": `Apple M…` berarti Apple Silicon, `Intel Core…` berarti Intel):

   | Mac kamu | Unduhan |
   | --- | --- |
   | Apple Silicon (M1 dan yang lebih baru) | `Lyrimuse-*-macos-apple-silicon.dmg` atau `.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg` atau `.zip` |
   | Keduanya dari satu unduhan (untuk beberapa Mac) | `Lyrimuse-*-macos-universal.dmg` |

   Untuk dmg, klik dua kali untuk membukanya lalu seret `Lyrimuse.app` ke pintasan `Applications` di sebelahnya; untuk zip, ekstrak lalu seret `Lyrimuse.app` ke `/Applications`. Kedua format memasang aplikasi yang persis sama, dan zip-nya disertai `.sha256` kalau kamu ingin memverifikasi unduhannya (`shasum -c Lyrimuse-*.zip.sha256` dari folder yang sama).

   Dua yang pertama hanya berisi kode untuk chip tersebut, jadi pilih yang sesuai dengan Mac kamu. `-universal` berisi keduanya. Kebanyakan orang tidak membutuhkannya: versi ini untuk memasang salinan yang sama di beberapa Mac dengan chip berbeda. Ukurannya sekitar dua kali lipat, dan di Apple Silicon, macOS 27 ke atas bisa memperingatkan bahwa aplikasinya "needs to be updated" (perlu diperbarui) karena berisi kode Intel (Apple menghapus Rosetta di macOS 28; aplikasinya sendiri tidak bermasalah).

   **Kedua arsitektur mendapat pembaruan otomatis di dalam aplikasi.** Feed pembaruannya mencantumkan dua entri untuk versi yang sama, satu per arsitektur: Apple Silicon mendapat build `-apple-silicon`, Intel mendapat build `-intel`, dan Sparkle memilih sendiri sesuai mesinnya. Kalau kamu memasang `-universal`, pembaruan berikutnya mengganti aplikasi di Mac itu dengan build untuk chipnya. (v1.4.0 dan sebelumnya hanya melayani Apple Silicon; pengguna Intel harus kembali ke sini dan mengunduh sendiri.)
2. Saat pertama kali dibuka, macOS akan menolak dengan pesan "Lyrimuse can't be opened because Apple cannot check it for malicious software" atau "is from an unidentified developer." Lewati sekali saja dengan salah satu cara berikut, pilih yang paling nyaman buatmu:

   - **Terminal (disarankan, selalu berhasil):**
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     Setelah itu buka aplikasinya seperti biasa. Kamu hanya perlu melakukannya sekali per unduhan.
   - **System Settings → Privacy & Security** (Pengaturan Sistem → Privasi & Keamanan)**:** Coba buka aplikasinya sekali (pasti diblokir), lalu buka **System Settings → Privacy & Security**, gulir ke paling bawah, dan klik **Open Anyway** (Tetap Buka) di sebelah peringatan Lyrimuse. Konfirmasi sekali lagi kalau diminta.
   - **Klik kanan → Open (hanya macOS 14):** Di Finder, klik kanan `Lyrimuse.app` dan pilih **Open** (Buka), lalu konfirmasi sekali lagi di dialognya. Sejak macOS 15, Apple menghapus cara ini.

   Lakukan ini hanya untuk build yang benar-benar kamu percaya: yang dari halaman Releases repositori ini, atau yang kamu build sendiri.

### Setelah opsi mana pun

Buka Lyrimuse dari `/Applications`. Panduan penyiapan awal memandumu memilih pemutar (Apple Music, QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Spotify, Kaset, Pear Desktop, Aeri, Spotube, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana, Serato DJ, IINA, Any Listen, VLC, LX Music, WeRead, Apple Podcasts, atau deteksi otomatis), memberi izin Automation kalau kamu memilih Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana, atau VLC (yang lain tidak butuh izin untuk membaca info dasar lagu), dan mengaktifkan mesin liriknya (supaya lirik dan sampul tetap dicari meskipun jendelanya ditutup). Selesaikan panduan itu dan lirik langsung muncul (opsi build lainnya ada di [lyrimuse/README.md](lyrimuse/README.md)).

Untuk lirik, itu saja yang kamu perlukan. Fitur tambahan bisa disiapkan belakangan dari Settings, kapan pun kamu mau.

<details>
<summary><b>Serahkan instalasi ke AI</b></summary>

Punya agen AI yang bisa memakai Terminal di Mac kamu (Claude Code, Codex CLI, Gemini CLI, …)? Tempelkan blok di bawah ini apa adanya, dan agen itu akan mengerjakan semua langkah di Opsi A/B untukmu. Instruksinya hanya mengizinkan instalasi satu aplikasi ini. Agen itu tidak akan memakai `sudo` atau menyentuh pengaturan keamanan sistem:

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
<summary><b>Build dari kode sumber</b></summary>

**Prasyarat, cukup sekali** (lewati yang sudah kamu punya):

```bash
xcode-select --install
brew install go
```

Perintah pertama memasang Command Line Tools dari Xcode; kalau `swift --version` sudah jalan, berarti kamu sudah punya. Perintah kedua memasang Go. Versi apa pun mulai 1.21 bisa dipakai, dan `build.sh` akan pindah sendiri ke 1.27.4.

Setelah itu `build.sh` membangun aplikasi sekaligus mesin liriknya (proses latar belakang bernama `lyrimuse-engine`) dalam satu langkah:

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

Secara default yang dibangun hanya arsitektur Mac ini. `./build.sh --universal` membangun satu aplikasi berisi arm64 dan x86_64.

Di akhir, `build.sh` menampilkan arsitektur setiap binary di dalam bundle dan menandai apa pun yang tidak sesuai target, baik ada slice yang kurang maupun berlebih. Jangan merakit file rilis secara manual: `./package.sh` membangun tiap arsitektur satu kali dan menghasilkan zip + sha256 + dmg untuk masing-masing, ditambah satu dmg berisi keduanya, dan menolak mengemas kalau arsitekturnya salah.

Semua pemutar kecuali Apple Music, Audirvana, dan Serato DJ, juga deteksi otomatis, membutuhkan [ungive/media-control](https://github.com/ungive/media-control). `build.sh` memasangnya otomatis lewat Homebrew kalau belum ada, jadi ini pun tidak perlu kamu kerjakan sendiri.

</details>

## FAQ

### Bagaimana cara menampilkan lirik Apple Music yang mengambang di desktop Mac dan selalu di atas?
Nyalakan overlay desktop di Settings. Overlay ini tetap di atas semua jendela, di semua Space. Seret ke mana saja, atau sematkan di tengah atas layar atau tepat di atas Dock. Kalau liriknya punya timing per kata, setiap kata terisi warna saat dinyanyikan. Kamu bisa menyembunyikannya dari tangkapan layar, rekaman, dan saat berbagi layar, dan membuatnya menghilang selama musik dijeda. Pemutar lain yang didukung dan pemutar web cara kerjanya sama; daftarnya ada di [pertanyaan di bawah](#apakah-bisa-dipakai-dengan-spotify-qq-music-atau-netease-cloud-music-atau-hanya-apple-music).

### Bisakah lirik Spotify tampil di menu bar Mac?
Bisa. Nyalakan mode teks menu bar dan baris yang sedang dinyanyikan muncul di menu bar, untuk Spotify atau pemutar lain yang didukung. Baris panjang bergulir, tidak terpotong, dan baris kedua bisa menampilkan baris berikutnya, terjemahan, atau romanisasi. Kamu tidak perlu menghubungkan akun Spotify. Lyrimuse meminta izin Automation ke Spotify satu kali, supaya posisi pemutarannya tepat dan tombol pemutarannya berfungsi. Kalau kamu menolak, liriknya tetap tampil, tetapi timing-nya diambil dari MediaRemote milik macOS dan bisa meleset sekitar satu detik.

### Apakah lirik kata demi kata tampil untuk QQ Music, NetEase Cloud Music, Kugou, atau Soda Music?
Ya, selama liriknya punya timing per kata. Lirik dari NetEase Cloud Music, QQ Music, Kugou, Soda Music, AMLL, dan Apple Music sering memilikinya, dan baris-baris itu terisi kata demi kata. Lirik yang hanya punya timing per baris menyala sebaris penuh sekaligus. Pemutarnya juga tidak membatasi asal liriknya: lagu yang diputar di Soda Music bisa saja memakai lirik kata demi kata dari QQ Music kalau skornya paling tinggi.

### Apakah saya butuh akun Apple Developer untuk memasangnya?
Tidak. Rilisnya ditandatangani dengan sertifikat milik proyek ini sendiri, bukan Apple Developer ID, jadi kamu maupun proyek ini tidak membutuhkannya. Itu juga alasan adanya langkah Gatekeeper satu kali yang dijelaskan di Mulai menggunakan di atas.

### Apakah Lyrimuse ada di Mac App Store?
Tidak. Pasang lewat Homebrew (Opsi A di atas) atau unduh dari [halaman Releases](https://github.com/Yudaotor/lyrimuse/releases) (Opsi B). Apa pun caranya, setelah itu pembaruan datang lewat aplikasinya.

### Apakah Lyrimuse gratis?
Ya. Lyrimuse open source dengan lisensi GPL-3.0. Tidak ada versi berbayar, tidak ada pembelian dalam aplikasi, dan tidak perlu membuat akun. Last.fm dan layanan lainnya terserah kamu. Kalau Lyrimuse berguna dan kamu ingin mendukungnya, kamu bisa [menjadi sponsor di GitHub](https://github.com/sponsors/Yudaotor) atau [mentraktir pembuatnya kopi](https://yudaotor.github.io/donate/) lewat Alipay atau WeChat Pay.

### Bisakah saya mengontrol QQ Music, NetEase Cloud Music, atau Soda Music saat aplikasi lain memegang fokus media sistem?
Bisa. Saat sesuatu seperti video di browser memegang Now Playing macOS, tombol media sistem tertuju ke sana. Lyrimuse lalu menekan tombol putar/jeda, sebelumnya, dan berikutnya di menu bar milik QQ Music, NetEase Cloud Music, Kuwo Music, MyGo Music, atau Cog sendiri, di bar pemutaran Soda Music atau Bodian Music, di jendela mode musik IINA, atau di bar pemutar Any Listen, sementara pemutarnya tetap di latar belakang. Ini membutuhkan izin Accessibility (Settings → Players); tanpa izin itu, tombol-tombol tersebut membuka halaman Players di Settings. Berpindah posisi lagu tidak tersedia dalam kondisi ini. Di macOS 27.3 ke atas, izinnya ada di **System Settings → Privacy & Security → System & App Protection Override** (Pengabaian Perlindungan Sistem & App), tempat kamu bisa mengizinkan semua aplikasi atau hanya pemutar yang kamu pilih; di macOS 27.0–27.2 halamannya bernama **Device Control and Data Access** (Kontrol Perangkat dan Akses Data), dan di versi sebelumnya **Accessibility** (Aksesibilitas). VLC menerima perintah yang sama lewat AppleScript miliknya sendiri, yang membutuhkan izin Automation.

### Apakah bisa dipakai dengan Spotify, QQ Music, atau NetEase Cloud Music, atau hanya Apple Music?
Semuanya bisa, ditambah Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset (aplikasi YouTube Music), Pear Desktop (aplikasi desktop YouTube Music open source), Aeri (dulu ytm-rs, klien YouTube Music native yang ditulis dengan Rust), Spotube (klien musik open source yang mengambil katalognya dari plugin), Reamp (pemutar bergaya Winamp), VOX (pemutar lokal lossless dan hi-res), Pine Player (pemutar lokal gratis yang memutar hampir semua format), foobar2000 (pemutar lokal klasik yang diporting dari Windows), Cog (pemutar lokal open source yang juga memutar format chiptune dan tracker), Swinsian (pemutar lokal untuk koleksi besar), Plexamp (pemutar musik Plex untuk servermu sendiri), MyGo Music (open source, memutar file lokal dan menambah sumber lain lewat plugin), Audirvana (pemutar hi-res untuk audiophile), Serato DJ (software DJ yang banyak dipakai DJ profesional), IINA (pemutar media open source berbasis mpv), LX Music (open source), Any Listen (pemutar musik pribadi open source), VLC (pemutar media open source dari VideoLAN), WeRead untuk buku audio, dan Apple Podcasts bawaan macOS, yang episodenya tidak diperlakukan sebagai lagu, tetapi kalau Podcasts sudah menyimpan transkrip episodenya di cache, transkrip itu tampil kata demi kata (butuh Full Disk Access). Jadi totalnya 31 pemutar. Atau biarkan Lyrimuse mendeteksi otomatis apa pun yang ditampilkan macOS sebagai Now Playing. Episode podcast Spotify menampilkan judul episode, nama acara, dan gambarnya, dan kalau Spotify punya transkrip tersinkron, transkripnya tampil kata demi kata. Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana, dan VLC meminta izin Automation (Spotify, Kaset, VOX, dan Swinsian memakainya untuk timing yang tepat dan tombol pemutaran; Audirvana tidak melaporkan apa pun ke Now Playing, jadi lagu, posisi, dan tombol pemutarannya semua lewat izin ini; VLC hanya memakainya untuk volume dan untuk tombol pemutaran saat aplikasi lain memegang Now Playing). 24 sisanya tidak butuh izin untuk membaca info dasar lagu lewat MediaRemote milik macOS; tombol shuffle, repeat, dan suka untuk QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, dan Amazon Music, serta shuffle, repeat, dan volume untuk Reamp, foobar2000, dan Cog, butuh izin Accessibility; Pine Player memakainya untuk membaca progress bar-nya, karena posisi yang dilaporkannya hanya sampai satuan detik. IINA juga memakainya untuk membaca progress bar-nya, karena posisi yang dilaporkannya di awal lagu terlambat beberapa persepuluh detik. Saat jendela mode musiknya terbuka, Lyrimuse juga memakainya untuk menekan tombol loop di jendela itu, serta tombol putar/jeda, sebelumnya, dan berikutnya saat aplikasi lain memegang Now Playing. Any Listen memakainya untuk menekan tombol urutan pemutaran dan favorit di bar pemutarnya, serta tombol putar/jeda, sebelumnya, dan berikutnya saat aplikasi lain memegang Now Playing. Tombol shuffle dan repeat VLC, dan pembacaan playlist-nya untuk menyiapkan lirik lagu-lagu berikutnya, juga memakainya, tetapi hanya kalau Lyrimuse memang sudah punya izin ini; izinnya tidak pernah diminta khusus untuk VLC. Untuk KKBOX, StreetVoice, Amazon Music, LX Music, atau Any Listen, lirik yang sudah disimpan aplikasi itu untuk lagunya ikut dipertimbangkan, dan tidak satu pun dari layanan itu dihubungi.

### Bisakah lirik KKBOX atau Amazon Music tampil di Mac?
Bisa. Keduanya dibaca lewat MediaRemote milik macOS, jadi tidak ada izin yang perlu diberikan, dan liriknya tampil di overlay, menu bar, kapsul, dan Lyrics Window seperti pemutar lainnya. Kalau KKBOX atau Amazon Music sudah menyimpan lirik untuk lagunya, lirik itu ikut dipertimbangkan dan mendapat bobot lebih. Lyrimuse tidak pernah masuk ke akun kedua layanan itu atau mengirim apa pun ke sana. Sumber lain tetap dicari, jadi kalau salah satunya punya yang lebih baik, misalnya dengan timing per kata, itu yang menang.


### Apakah bisa dipakai dengan LX Music (洛雪音乐)?
Bisa. LX Music dibaca lewat MediaRemote milik macOS, jadi tidak ada izin yang perlu diberikan. Saat kamu memutar lagu di LX Music, lirik yang disimpannya untuk lagu itu (kata demi kata kalau platformnya punya) ikut dipertimbangkan dan mendapat bobot lebih, dan lirik untuk lagu-lagu berikutnya di daftar yang sedang kamu putar disiapkan lebih dulu. Lyrimuse hanya membaca data LX Music di Mac kamu dan tidak pernah mengirim apa pun ke sana.

### Apakah bisa dipakai dengan aplikasi desktop YouTube Music?
Bisa, dengan [Kaset](https://github.com/sozercan/kaset), aplikasi YouTube Music native dan open source untuk Mac. Kaset dibaca dengan izin Automation, yang memberi timing tepat dan tombol pemutaran yang berfungsi, dan lirik milik YouTube Music ikut jadi kandidat. [Pear Desktop](https://github.com/pear-devs/pear-desktop), klien desktop open source, juga bisa, lewat Now Playing macOS tanpa izin tambahan. [Aeri](https://github.com/grapedjuice/ytm-rs) (dulu ytm-rs), klien YouTube Music native yang ditulis dengan Rust, bekerja dengan cara yang sama. YouTube Music di browser juga bisa, lihat di bawah.

### Seperti apa tampilan lirik di desktop?
Seperti karaoke di desktop. Baris yang sedang dinyanyikan mengambang di atas jendela-jendelamu, setiap kata terisi warna saat dinyanyikan kalau liriknya punya timing per kata, dan terjemahan atau romanisasi bisa tampil bersamanya. Kamu bisa mengubah font, ukuran, warna teks, latar belakang, dan bayangan, serta lebarnya, dan membuat warna teks mengikuti sampul album. Lirik yang sama juga bisa tampil di menu bar, di kapsul bergaya Dynamic Island di bawah notch, atau di jendela lirik penuh bergaya Apple Music, dalam kombinasi apa pun.

### Apakah kapsul Dynamic Island bisa dipakai di Mac tanpa notch?
Bisa. Di layar tanpa notch, seperti MacBook lama atau monitor eksternal, kapsulnya ada di tengah atas, setinggi menu bar. Kamu memilih layar mana yang dipakai di Settings.

### Apakah liriknya tetap jalan tanpa koneksi internet?
Ya, untuk lagu yang liriknya sudah pernah ditemukan, karena lirik itu tersimpan di Mac kamu. Pencarian pertama untuk sebuah lagu butuh koneksi, begitu juga terjemahan online.

### Apakah ada data saya yang keluar dari Mac?
Untuk menemukan lirik, Lyrimuse harus bertanya ke sumber lirik tentang lagu yang sedang diputar: NetEase, QQ, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz, Better Lyrics, Unison, dan Apple Music kalau kamu menghubungkannya. Kalau kamu sudah menambahkan sumber lirik kustom dan sumber itu aktif, detail lagu yang sedang dicari juga dikirim ke skrip yang kamu tambahkan, bersama ID lagu dari pemutar dan ID yang ditemukan sumber lirik lain untuk lagu itu, kalau skripnya mendeklarasikannya dan kamu sudah mengonfirmasinya, dan setiap skrip hanya bisa menjangkau host yang dideklarasikannya. Pengaturan yang kamu isi untuk sebuah skrip dan file lirik di folder yang kamu pilihkan untuknya juga bisa dikirim ke host tersebut. Sampul album, tautan Apple Music, dan artis yang tercantum di sebuah lagu berasal dari iTunes Search API, dan ejaan lain dari nama artis berasal dari MusicBrainz. Sesekali ada lagu yang judulnya ditulis berbeda di berbagai layanan dan tidak bisa dicocokkan dengan cara lain; untuk lagu seperti itu, paling banyak dua baris lirik yang sudah ditemukan dikirim ke NetEase sebagai kata kunci pencarian. Kalau NetEase dimatikan di Lyrics Sources, ini tidak dilakukan. Terjemahan mesin secara default mati; dengan Translate When None Is Provided aktif, lirik diterjemahkan dulu di Mac kamu, dan hanya baris yang tidak bisa diterjemahkan di sana yang dikirim ke penerjemah online (secara default terjemahan web Google, lalu MyMemory). Microsoft, DeepL, Niutrans, Google dengan API key milikmu, atau model AI hanya menerima lirik kalau kamu menyiapkannya di Translation Sources. Riwayat mendengarkan, lirik di cache, dan pengaturanmu tetap berupa file di Mac kamu kecuali kamu menghubungkan Last.fm, ListenBrainz, atau relay web opsional. Data penggunaan anonim (versi, fitur mana yang aktif, ringkasan crash; tidak pernah judul lagu atau akun) dikirim sekali sehari secara default, dan kamu bisa mematikannya di Settings › About. Daftar lengkapnya ada di [Lisensi dan hak cipta](#lisensi-dan-hak-cipta) di bawah.

### Bisakah saya mendapat romanisasi Jepang/Korea atau terjemahan bahasa Indonesia untuk liriknya?
Bisa. Romanisasi ditentukan baris demi baris, jadi lagu dengan bahasa campuran hanya mendapat cara baca di bagian yang memang perlu. Bahasa Jepang bisa menampilkan romaji atau furigana (hiragana di atas kanji). Terjemahan diambil dari terjemahan komunitas di sumber liriknya kalau ada, atau dari terjemahan mesin di Mac maupun online setelah kamu menyalakan Translate When None Is Provided (default-nya mati), ke salah satu dari 20 bahasa, termasuk bahasa Indonesia.

### Versi macOS mana yang didukung?
macOS 14 Sonoma ke atas (Sequoia, Tahoe, dan yang lebih baru), di Apple Silicon maupun Intel. Terjemahan di perangkat milik Apple butuh macOS 15 Sequoia ke atas; di macOS 14, nyalakan Bergamot di Translation Sources untuk menerjemahkan di Mac kamu.

### Apakah Mac Intel didukung?
Ya, dengan paketnya sendiri (lihat Opsi B di atas). Pembaruan otomatis juga jalan di Intel sejak v1.5.0, jadi versi baru muncul sama seperti di Apple Silicon.

### Bisakah lirik tampil untuk YouTube Music atau Spotify yang diputar di browser?
Bisa. Pasangkan browser sekali di Settings, dan YouTube Music atau Spotify Web bekerja seperti pemutar lainnya. Liriknya mengikuti progress bar di halaman itu, bukan tebakan, dan tes sekali klik memberi tahu di awal apakah browsermu bisa dikontrol. Di Firefox, Zen, dan browser lain berbasis Firefox, pasang dulu [ekstensi Lyrimuse](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/).

### Bisakah Lyrimuse men-scrobble Apple Music ke Last.fm di Mac?
Bisa, itu separuh lainnya dari aplikasi ini. Hubungkan Last.fm dengan sekali klik dari Settings, dan setiap pemutaran dari Apple Music (atau pemutar lain yang didukung) di-scrobble, lengkap dengan status "now playing" langsung. Pemutaran disimpan dulu di Mac kamu, jadi yang terjadi sebelum kamu menghubungkannya tidak hilang: setelah terhubung, klik Backfill untuk mengirim pemutaran sekitar dua minggu terakhir. Kamu memilih kapan sebuah pemutaran dihitung (50%, 75%, 90%, atau seluruh lagu), bisa mengecualikan beberapa pemutar, dan bisa mengirim ke ListenBrainz sekaligus.

### Bagaimana Lyrimuse menghindari lirik yang salah?
Lyrimuse tidak asal memakai sumber yang pertama menjawab. Setiap hasil dari setiap sumber diberi skor dengan cara yang sama: seberapa cocok judul, artis, album, dan durasinya, ditambah hal lain seperti ada tidaknya timing per kata. Skor tertinggi yang menang. Kamu bisa melihat keputusan itu untuk lagu apa pun, dengan skor setiap kandidat dan alasan pemenangnya menang. Kalau belakangan muncul yang lebih cocok, Lyrimuse bisa menggantinya sendiri, tetapi lirik yang kamu pilih sendiri dikunci dan tidak pernah diganti. Pencarian manual menunjukkan skor dan label yang sama, jadi versi yang salah mudah dikenali sebelum kamu memilihnya.

### Bagaimana kalau liriknya tidak sinkron atau salah?
Kalau timing-nya meleset, geser untuk lagu itu; offset-nya diingat. Kalau liriknya salah atau versinya salah, buka pencarian manual. Kamu akan melihat semua hasil dari semua sumber beserta skornya, dan apa pun yang kamu pilih akan dikunci, jadi pencocokan otomatis tidak akan menggantinya. Kamu juga bisa mengedit lirik lagu apa pun di Lyrics Manager.

### Bisakah liriknya disimpan sebagai file .lrc?
Sudah otomatis. Setiap lagu yang punya lirik mendapat file `.lrc` dengan timing per baris, ditambah `.tr.lrc` untuk terjemahan dan `.roma.lrc` untuk romanisasi kalau ada. Timing kata demi kata disimpan terpisah, secara default sebagai TTML. Di Settings kamu bisa menggantinya ke `.yrc` (format YRC dari NetEase), Enhanced LRC, QRC, atau KRC supaya bisa dibaca pemutar lain, dan menyimpan lebih dari satu format. File-filenya ada di `~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/`, dan foldernya bisa kamu pindahkan di Settings.

### Apakah LyricsX masih dikembangkan, dan apa bedanya Lyrimuse dengan LyricsX atau Lyric Fever?
Rilis terakhir LyricsX adalah v1.6.3, pada April 2022. LyricsX berjalan di macOS 10.11 ke atas dan bekerja dengan Apple Music, Spotify, dan beberapa pemutar lama. Lyric Fever berfokus pada Spotify dan Apple Music dan butuh macOS 15. Lyrimuse butuh macOS 14 dan menambahkan QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead, dan LX Music, pemutar di browser, pinyin / Jyutping Kanton / Tâi-lô Hokkien / romanisasi Jepang dan Korea per baris ditambah cara baca untuk 18 bahasa lain seperti Rusia dan Thai, serta scrobbling Last.fm / ListenBrainz dengan statistik mendengarkanmu sendiri. Tabel perbandingannya ada di [halaman perbandingan](docs/lyrics-apps-comparison.md).

## Mengatasi masalah

Kalau liriknya tidak muncul, buka **Lyrics Sources** di Settings dan klik **Test** untuk melihat sumber mana yang tidak bisa dijangkau. Kalau itu belum menyelesaikan masalahnya, pakai **Export Diagnostics** dan lampirkan filenya ke sebuah [issue](https://github.com/Yudaotor/lyrimuse/issues); file itu sudah berisi hasil pemeriksaan lengkap layanan latar belakangnya.

<details>
<summary>Pemeriksaan lewat baris perintah</summary>

Pemeriksaan yang sama, dijalankan dari Terminal:

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

Tambahkan `-local-only` supaya tidak memakai jaringan, atau `-json` untuk keluaran JSON.

</details>

## Masukan

- **Masalah dan ide**: di aplikasi, buka Settings › About › **Report an Issue**, atau klik kanan ikon menu bar dan pilih **Help › Report an Issue…**. Sebuah issue GitHub baru akan terbuka dengan versi aplikasi, macOS, dan pemutar yang sedang dipakai sudah terisi; pilih jenis laporannya: bug, lirik tidak ada atau salah, permintaan pemutar, atau permintaan fitur.
- **Lirik salah untuk satu lagu**: buka **Search for Lyrics** untuk lagu itu di **Lyrics Manager**, lalu klik **Can't find the right lyrics? Report it on GitHub** di kiri bawah. Detail lagunya, sumber lirik yang sedang dipakai, dan sumber yang memberi hasil ikut disertakan.
- **Pertanyaan**: tanyakan di [kategori Q&A](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a) di Discussions.
- **Ngobrol dengan pengguna lain**: gabung ke [server Discord](https://discord.gg/N7gVy66Gp3), [grup Telegram](https://t.me/lyrimuse), atau [grup QQ](https://qm.qq.com/q/Nb4TlwfnQy) (791558369, berbahasa Mandarin). Di sana kamu juga bisa bertanya, melaporkan masalah, atau mengusulkan fitur; di Discord, bahasa Mandarin punya kanal obrolan dan forum masukan tersendiri.
- **Tidak punya akun GitHub**: kirim email ke yudaotor@qq.com. Tombol amplop di baris **Report an Issue** di Settings › About otomatis mengisi versi aplikasi dan macOS kamu; klik kanan tombol itu untuk menyalin alamatnya.
- **Masalah keamanan**: laporkan secara tertutup seperti dijelaskan di [SECURITY.md](SECURITY.md), jangan di issue publik.

## Menghapus Lyrimuse

Kalau kamu menginstalnya lewat Homebrew, satu perintah saja cukup. Mesin lirik di latar belakang ikut berhenti:

```bash
brew uninstall --cask lyrimuse
```

Kalau pengaturan, cache lirik, log, dan kredensial di Keychain juga mau dihapus, pakai `brew uninstall --zap --cask lyrimuse` sebagai gantinya.

Kalau kamu menginstalnya secara manual, **menyeret `Lyrimuse.app` ke Trash (Tong Sampah) saja tidak cukup**: mesin lirik di latar belakang masih terdaftar di sistem. Unduh dulu skrip penghapusnya dan lihat apa saja yang terpasang:

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`: menghentikan layanan latar belakang, datamu tetap ada
- `zsh uninstall.sh --purge`: ikut menghapus pengaturan, cache, dan log; daftarnya ditampilkan dulu dan kamu diminta mengetik `yes`

Terakhir, seret `Lyrimuse.app` ke Trash.

## Lisensi dan hak cipta

- **Lyrimuse sendiri berlisensi [GPL-3.0](LICENSE).** Komponen open source dan data kamus yang disertakan di dalam aplikasi (media-control, Sparkle, KeyboardShortcuts, serta kamus OpenCC, rime-cantonese, dan taibun) tetap memakai lisensinya masing-masing; teks lengkapnya ada di [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES), yang juga disertakan di aplikasi dan bisa dibuka dari **Settings → About → Third-party licenses**.
- **Lirik, sampul album, dan metadata lagu adalah milik pemegang haknya masing-masing.** Lyrimuse hanya mencari, menyimpannya di cache, dan menampilkannya: apa pun yang dikembalikan API lirik publik disimpan di Mac kamu sendiri (`~/Library/Application Support/me.yudaotor.lyrimuse/`) untuk kamu lihat sendiri. Cache-nya bisa dihapus kapan saja dari Lyrics Manager atau dengan menghapus folder itu. Lirik hanya keluar dari Mac kamu lewat fitur yang kamu nyalakan: catatan pemutaran yang dikirim ke ListenBrainz menyertakan lirik lagunya, relay web mengirim lirik yang sedang tampil ke halaman now playing milikmu, status Discord bisa menampilkan baris yang sedang dinyanyikan, dan terjemahan online cadangan mengirim baris liriknya ke penerjemah. Satu-satunya pengecualian adalah bagian dari pencarian lirik itu sendiri: saat sumber NetEase aktif dan tidak ada cara lain yang cocok untuk judul sebuah lagu, paling banyak dua baris lirik yang sudah ditemukan dikirim ke NetEase sebagai kata kunci pencarian. Lirik dari Megalobiz diambil lewat API publiknya, yang diperuntukkan bagi penggunaan pribadi dan nonkomersial: Lyrimuse hanya menanyakan lagu yang kamu putar atau kamu cari sendiri, tidak pernah mengunduh katalognya secara massal, dan menautkan ke halaman lirik lagu itu di megalobiz.com dari info lagu di Lyrics Window, halaman lirik web, Lyrics Manager, dan pencarian lirik. Lirik dari Better Lyrics dibaca dari cache publik ekstensi browser open source tersebut, tanpa API key; sebagian besar isi cache-nya aslinya berasal dari Apple Music. Lirik dari [Unison](https://unison.betterlyrics.org/) diambil dari API publiknya tanpa API key; di mana pun lirik itu muncul, Lyrimuse menampilkan “Lyrics from Unison” dan siapa yang mengirimkannya, dan menghapus salinan lokalnya kalau Unison menurunkan lirik tersebut. Lirik itu tidak dikirim ke ListenBrainz, relay web, atau Discord.
- **Lyrimuse adalah proyek open source yang independen.** Lyrimuse tidak berafiliasi dengan, didukung oleh, atau terhubung dengan Apple, Tencent (QQ Music), NetEase (NetEase Cloud Music), Kugou, Kuwo, Douyin (Soda Music), KKBOX, Amazon (Amazon Music), China Mobile (Migu Music), Spotify, Kaset, LX Music, Google (YouTube Music, Google Translate), Microsoft, DeepL, Niutrans, Last.fm, ListenBrainz, MusicBrainz, LRCLIB, LyricFind, Deezer, Naver (VIBE), KT (Genie), SyncPower (PetitLyrics), VNG (Zing MP3), Megalobiz, Better Lyrics, Unison, AMLL, atau SponsorBlock. Nama dan merek dagangnya adalah milik pemiliknya masing-masing dan disebut di sini hanya untuk menjelaskan pemutar, sumber lirik, dan layanan mana yang terlibat.
- **Inilah semua yang keluar dari Mac kamu.** Setiap permintaan keluar dicatat di log audit lokal, hanya host dan operasinya, tidak pernah parameter atau kredensialnya, dan log itu disertakan oleh "Export diagnostics". Buka salah satu untuk melihat rinciannya:

<details>
<summary>Pencarian lirik</summary>

Pencarian lirik mengirim artis, judul, dan album lagu (ditambah durasinya, untuk sumber yang menerimanya) ke 18 sumber lirik di atas; sumber yang kamu matikan di Lyrics Sources tidak lagi dimintai lirik, dan lirik yang sudah ada di cache tetap dipakai. Tiga di antaranya melakukan lebih dari sekadar menyediakan lirik selama aktif, dan itu juga berhenti saat kamu mematikannya. NetEase dimintai daftar lagu dari album lagu tersebut; kalau terlalu sedikit sumber yang memberi lirik, artis, album, dan judulnya juga dipakai untuk mencari judul yang dicantumkan NetEase untuk lagu itu, dan kalau tetap tidak ada hasil sementara sebagian teks lirik sudah didapat, paling banyak dua barisnya dikirim ke NetEase sebagai kata kunci pencarian. QQ Music dimintai ejaan umum nama artis (hanya nama artis yang dikirim) serta tautan halaman QQ Music lagu itu dan sampul cadangan (artis dan judul, lalu detail lagu berdasarkan ID QQ Music-nya); kalau pemutar tidak melaporkan artis, hanya judulnya yang dikirim. Katalog Apple Music dimintai judul lagu dalam bahasa aslinya, artis yang tercantum, dan bahasa yang dinyanyikan, berdasarkan ISRC atau ID lagu Apple Music; permintaan ini anonim dan tidak membutuhkan akun yang terhubung. MusicBrainz dan iTunes Search API bukan sumber lirik dan tidak punya sakelar. MusicBrainz ditanya berdasarkan nama artis: sekali untuk nama Mandarin setiap artis baru yang namanya tidak mengandung aksara Han, dan untuk ejaan lain artis yang terdaftar saat pencarian lirik kurang berhasil (pencocokan Smart Last.fm melakukan hal yang sama kalau tidak menemukan entri yang tepat untuk sebuah lagu di katalog Last.fm, lalu juga mengirim artis dan judul ke iTunes Search API dan, kalau nama artisnya dalam bahasa Mandarin, Jepang, atau Korea, ke pencarian YouTube Music, untuk menemukan nama yang dipakai artis itu dalam bahasa Inggris); dengan Last.fm terhubung, chart juga mencari artisnya di sana berdasarkan ID MusicBrainz untuk negara/wilayah dan tautan, dan albumnya berdasarkan ID MusicBrainz artis ditambah nama album untuk tautan Spotify album itu. Setelah albumnya ditemukan, halaman embed Spotify publiknya (open.spotify.com) diminta berdasarkan ID album Spotify itu untuk mendapatkan tautan Spotify lagu-lagu di chart, tanpa login; ini pun hanya terjadi kalau Last.fm terhubung.

</details>

<details>
<summary>Sampul, biografi artis, dan data lagu</summary>

Di latar belakang, Lyrimuse juga memeriksa lagu-lagu di cache-nya untuk mengenali versi dan ejaan berbeda dari lagu yang sama: berdasarkan ISRC ke MusicBrainz, berdasarkan ID lagu Apple Music ke katalog Apple Music, dan berdasarkan ID lagu NetEase ke NetEase. Hanya ID tersebut yang dikirim, dan ini tetap berjalan meskipun sumber liriknya dimatikan. iTunes Search API menerima artis, judul, dan album (atau ID lagu atau album Apple Music kalau sudah diketahui): sekali per lagu baru untuk sampul album dan tautan Apple Music, untuk melengkapi nama album kalau pemutar tidak melaporkannya, dan, saat pencarian lirik kurang berhasil, untuk memeriksa artis yang tercantum dan judul bahasa asli lagu itu di beberapa toko regional; sampul album dan halaman saat tidak ada lagu di aplikasi juga mengirim artis + judul ke sana. Dengan Kaset atau Pear Desktop, sampul yang dilaporkannya diunduh dari server gambar YouTube Music (googleusercontent.com), dan setiap ID video baru yang diputarnya dikirim sekali ke YouTube Music untuk memeriksa apakah itu episode podcast (episode podcast tidak diperlakukan sebagai lagu). Dengan Aeri, ID video yang bisa dikenali Lyrimuse diperiksa dengan cara yang sama, dan kalau koneksi Stream Deck-nya dinyalakan, Lyrimuse hanya berkomunikasi dengan port milik Aeri di Mac ini. Kalau Open API milik LX Music dinyalakan, Lyrimuse hanya berkomunikasi dengan port milik LX Music di Mac ini, dan kalau sistem tidak punya sampul untuk lagunya, Lyrimuse mengunduh sampul yang ditunjuk LX Music, satu kali. Catatan album dan biografi artis meminta halaman Apple Music publik album dan artis berdasarkan ID Apple Music-nya, tanpa melibatkan akun Apple; kalau antarmukanya berbahasa Mandarin dan Apple Music tidak punya biografi artis atau catatan album, ID lagu NetEase Cloud Music dipakai untuk mencari artis yang tercantum dan albumnya, lalu pengantar NetEase untuk artis atau album itu diambil berdasarkan ID-nya, juga tanpa login. Kalau antarmukanya berbahasa Mandarin, catatan lagu juga meminta detail lagu dari QQ Music berdasarkan ID lagu QQ Music-nya, sama-sama tanpa login. Selama QQ Music memutar lagu, detail yang sama diminta satu kali per lagu dalam bahasa antarmuka apa pun, untuk membedakan buku audio dan program lisan lainnya dari lagu (subtitle-nya tetap tampil, tetapi tidak di-scrobble atau ditampilkan sebagai lagu). Tanggal lahir atau tanggal terbentuk dan genre seorang artis diminta dari katalog Apple Music berdasarkan ID artisnya, secara anonim. Pengantar artis dan album NetEase, catatan lagu QQ Music, dan permintaan ke katalog Apple Music tersebut dilewati selama sumber lirik yang bersangkutan dimatikan; yang sudah diambil tetap tampil. Kalau Apple Music tidak punya sampul bergerak untuk albumnya, ID album QQ Music-nya dikirim ke QQ Music untuk memeriksa apakah ada sampul animasi; kalau ada, alamat videonya diminta berdasarkan ID video QQ Music-nya selama Lyrics Window terbuka, dan videonya diunduh dari server video QQ Music (tencentmusic.com), tanpa login. Kalau QQ Music juga tidak punya, ID lagu NetEase Cloud Music-nya dikirim ke NetEase untuk memeriksanya, dengan identitas tamu anonim yang diberikan NetEase kepada pengunjung tanpa akun; videonya diambil dari server video NetEase (126.net). Selama Kugou memutar lagu, artis dan judulnya dikirim sekali ke pencarian web Kugou untuk menemukan halaman web lagu itu, tanpa login. Selama Kuwo Music memutar sesuatu yang dilaporkannya tanpa album, artis dan judulnya dikirim ke pencarian Kuwo, dan ID album yang ditemukan di sana dikirim sekali ke Kuwo untuk mendapatkan detail album itu, untuk mengenali konten lisan seperti cerita dan buku audio (tidak dihitung sebagai pemutaran atau diperlakukan sebagai lagu), tanpa login. Selama Bodian Music memutar lagu, ID album Kuwo lagu itu dikirim ke Kuwo sekali per album untuk tujuan yang sama, juga tanpa login. Latar belakang Spotify Canvas di Lyrics Window hanya membaca cache yang disimpan Spotify di Mac kamu dan tidak meminta apa pun ke Spotify; video yang ditemukan di sana diunduh sekali dari CDN Spotify (canvaz.scdn.co), dan yang dikirim hanya alamat videonya. Catatan album dan biografi artis juga bisa mencari albumnya di YouTube Music berdasarkan nama artis dan album (lagu yang diputar di Kaset atau YouTube Music versi web memakai ID album dan artis yang dilaporkan pemutarnya) dan mengambil deskripsi Wikipedia di halaman album dan artisnya; untuk lagu yang diputar di Soda Music, halaman berbagi publik album dan artisnya diminta berdasarkan ID yang dilaporkan Soda Music. Keduanya tidak membutuhkan akun. Kalau antarmukanya berbahasa Mandarin, untuk lagu yang diputar di Bodian Music dan lagu yang diputar LX Music dari Kuwo, ID Kuwo lagu itu dikirim ke Kuwo untuk mencari ID album dan artisnya, lalu pengantar album dan artisnya diminta berdasarkan ID tersebut, juga tanpa login. Untuk lagu yang diputar di Kugou Music, mesin lirik bertanya sekali ke Kugou file yang sedang diputar itu milik album mana; kalau antarmukanya berbahasa Mandarin, pengantar album dari Kugou lalu diminta berdasarkan ID album itu dan pengantar artisnya berdasarkan ID artis album tersebut, juga tanpa login.

</details>

<details>
<summary>Terjemahan</summary>

Terjemahan mesin cadangan (default-nya mati, dan hanya dipakai kalau terjemahan Apple di perangkat tidak tersedia) mengirim **teks liriknya sendiri**, per bagian, ke endpoint terjemahan web Google lebih dulu dan sisanya yang belum diterjemahkan ke MyMemory; permintaan ke MyMemory membawa parameter e-mail yang dibuat acak, bukan e-mail kamu. Mengunduh model terjemahan Bergamot (fitur ini secara default mati) mengambilnya dari server Mozilla, yang melihat alamat IP kamu dan bahasa mana yang kamu pilih. Itu urutan default-nya: di Translation Sources kamu bisa mengubah urutan sumbernya dan menyalakan atau mematikan masing-masing, dan kalau semua sumber online dimatikan, tidak ada lirik yang dikirim keluar untuk diterjemahkan. Microsoft Translator, DeepL, dan Niutrans ada di daftar yang sama, default-nya mati; kalau kamu menyalakan salah satunya, teks lirik juga dikirim ke sana saat gilirannya tiba, bersama API key yang kamu masukkan, yang disimpan di Keychain macOS. Baris Google di daftar itu juga menerima API key Google Cloud Translation milikmu: kalau diisi, giliran Google mengirim teks lirik dan key itu ke Cloud Translation API (translation.googleapis.com) lebih dulu, dan ke endpoint web hanya kalau key-nya ditolak atau tidak tersedia; key itu juga disimpan di Keychain. Baris AI Model (default-nya juga mati) mengirim teks lirik, dan API key kalau kamu mengisinya, ke alamat kompatibel OpenAI yang kamu isi, seperti OpenAI, Gemini, Claude, DeepSeek, OpenRouter, atau Groq; arahkan ke model yang berjalan di Mac ini (Ollama, LM Studio) dan liriknya tetap di Mac kamu. Key itu juga disimpan di Keychain.

</details>

<details>
<summary>Segmen video musik, kueri DNS, dan pemeriksaan pembaruan</summary>

Selama video musik diputar di YouTube Music, empat karakter pertama dari hash SHA-256 ID videonya dikirim ke SponsorBlock untuk menemukan bagian non-musik di video itu supaya liriknya pas dengan gambarnya; dari situ SponsorBlock tidak bisa tahu video mana yang dimaksud. Kalau DNS sistem tidak bisa menemukan domain sebuah sumber lirik, domain itu dicari lewat DNS-over-HTTPS via Cloudflare (1.1.1.1) dan Google (8.8.8.8). Halaman About menanyakan jumlah star ke GitHub API paling banyak sekali setiap enam jam, dan, kalau kamu ikut pembaruan beta, daftar rilis paling banyak sekali sejam; pengecekan pembaruan mengambil appcast dan pembaruannya dari GitHub Releases, atau dari mirror milik pembuatnya di dl.yudaotor.me (Software Update › Update Source; di Automatic, mirror dicoba lebih dulu di Tiongkok daratan), dan tidak mengirim profil sistem. Selama Last.fm terhubung dengan API Key bawaan dan key itu punya Pro, halaman Last.fm membaca sebuah file kecil dari mirror yang sama paling banyak sekali setiap enam jam untuk menunjukkan kapan Pro berakhir; permintaan itu tidak membawa apa pun tentang kamu.

</details>

<details>
<summary>Data penggunaan anonim</summary>

“Share Anonymous Usage Data” secara default aktif (Settings › About › Diagnostics & Data; layar sambutan saat pertama kali dibuka punya sakelar yang sama). Paling banyak sekali sehari, fitur ini mengirim ke server milik pembuatnya (telemetry.yudaotor.me, sebuah Cloudflare Worker) ID instalasi acak yang dibuat di Mac kamu, apakah Lyrimuse baru dipasang atau diperbarui dari versi lama, versi Lyrimuse dan macOS, chipnya, pengenal model Mac (seperti `Mac17,3`) dan, kalau layar bawaannya punya notch, ukurannya, apakah layarnya mendukung sentuhan, serta lapisan, posisi, dan ukuran jendela sistem di dekat notch yang berada di atas jendela biasa (hanya proses milik Apple yang disebut namanya), bahasa antarmuka dan bahasa sistem, wilayah yang diatur di pengaturan macOS, fitur mana yang aktif (bentuk tampilan, pemutar yang dipilih, sumber lirik bawaan mana yang dimatikan, algoritma pencocokan yang dipilih, sakelar terjemahan dan cara baca, apakah Lyrimuse tampil di Dock, dibuka saat login, dan menerima pembaruan beta, apakah akun seperti Last.fm terhubung, pemutar dan browser pihak ketiga mana yang kamu percayai (hanya bundle ID), pemutar web mana yang kamu pasangkan, apakah Lyrimuse berasal dari Homebrew atau unduhan langsung, format penyimpanan timing kata demi kata (TTML, YRC, dan seterusnya), nama pengaturan yang kamu ubah dari default-nya (bukan nilainya), opsi mana yang dipilih di pengaturan pilihan ganda seperti gaya ikon menu bar, rentang lebar, lebar saat diperluas, dan ukuran font Notch Lyrics, dan izin mana yang belum dimiliki pemutar yang dipilih), keadaan pembaruan perangkat lunak (apakah pengecekan otomatis serta pengunduhan dan pemasangan otomatis aktif, sudah berapa lama pembaruan yang diunduh menunggu, hasil pengecekan pembaruan terakhir, sumber pembaruan yang dipakai pengecekan dan pengunduhan terakhir serta sumber yang dipilih, apakah Lyrimuse berjalan dari folder Applications, disk image, salinan yang dipindahkan macOS ke lokasi sementara, atau tempat lain (path-nya tidak pernah dikirim), dan sudah berapa lama Lyrimuse berjalan), pemutar mana yang memutar musik di hari-hari sebelumnya, berapa kali aplikasinya hang (untuk beberapa hang pertama setiap hari, juga berapa lama berlangsungnya, seberapa cepat setelah aplikasi dibuka atau Mac bangun dari tidur, pemutar yang terakhir dipakai, jendela Lyrimuse mana yang terbuka, halaman Settings mana yang tampil dan berapa kali halaman itu ditata ulang selama hang, kalau Settings sedang terbuka, keadaan suhu dan tekanan memori sistem, berapa banyak halaman memori yang harus dibaca kembali Lyrimuse dari disk sementara itu, berapa banyak memori yang dipakai Lyrimuse saat itu (sebagai rentang), berapa banyak waktu CPU yang dipakai thread utama Lyrimuse selama hang, apakah thread itu sedang menunggu sesuatu atau menunggu giliran prosesor dan dengan prioritas berapa, seberapa terlambat pemeriksaan hang Lyrimuse sendiri berjalan, apakah itu hang uji coba yang sengaja dimulai dari tautan debug, apakah layarnya terkunci atau mati, sudah berapa lama sejak Mac dibuka kuncinya, apakah macOS menurunkan prioritas Lyrimuse, dan call stack thread utama: nama fungsi sistem dan offset kode di dalam Lyrimuse, beserta build ID program yang sedang berjalan; untuk hang yang tidak pernah pulih, juga call stack hingga empat thread lain dalam bentuk yang sama, dengan nama thread atau antreannya) dan berapa banyak dari hang itu yang terjadi saat layar terkunci atau prioritasnya diturunkan, berapa kali macOS menghentikan tata letak sebuah jendela Lyrimuse supaya tidak berulang tanpa henti (jendela mana, nama kelasnya, dan tahap tata letaknya), dan berapa kali kamu membuka Lyrics Window, memilih lirik sendiri, menyesuaikan timing, membagikan kartu lirik, menulis lirik ke file lagu, atau memperluas Notch Lyrics (dan berapa kali di antaranya dengan jari), serta berapa banyak lagu yang kamu putar yang punya lirik dengan timing per kata, dengan timing per baris, atau teks biasa, yang instrumental, atau yang tidak mendapat lirik (dan berapa di antaranya karena tidak ada sumber lirik yang merespons, karena ada sumber yang punya lagunya tetapi tidak punya liriknya, atau karena tidak ada sumber yang punya lagunya), dari sumber lirik mana lirik per kata, per baris, dan teks biasa itu berasal, apakah yang per kata dan per baris dibaca dari Mac kamu atau diambil online, dan berapa banyak yang punya lirik dalam tiap bahasa (dinilai dari liriknya); saat Lyrimuse atau mesin liriknya crash, dikirim juga ringkasan crash (jenis exception dan sinyalnya, alasan macOS mengakhiri prosesnya (path dihapus; bisa menyertakan posisi dan ukuran sebuah jendela), hari kejadiannya, nama fungsi di stack dengan path dihapus, build ID program yang crash, jenis jendela Lyrimuse yang terbuka dan halaman Settings yang tampil kalau sedang terbuka, dan apakah itu crash uji coba yang sengaja dimulai dari tautan debug). Bersama aktivitas hari-hari sebelumnya, dikirim juga, hanya sebagai rentang (seperti 200–400 MB) dan tidak pernah angka persisnya, memori terbanyak yang dipakai Lyrimuse dan mesin liriknya setiap hari, berapa yang biasanya dipakai masing-masing sepanjang hari, berapa banyak waktu CPU yang dipakai masing-masing per jam berjalan, dan berapa lama Lyrics Window dan jendela Settings terlihat di layar setiap hari. Dikirim juga, per pemutar dan hanya sebagai rentang, offset timing lirik: berapa banyak lagu yang menampilkan lirik tersinkron di pemutar itu dan, untuk offset akhir setiap lagu, apakah disesuaikan sendiri hari itu, dipertahankan dari kalibrasi sebelumnya, atau diatur untuk stasiun radio, apakah liriknya tampil lebih awal atau lebih lambat, dan seberapa besar (di bawah 0,3 detik, 0,3–1 detik, 1–3 detik, 3 detik atau lebih), ditambah rentang offset timing yang diterapkan Settings pada pemutar itu. Dihitung juga, per hari, apa yang terjadi saat lirik ditulis ke file lagu, terpisah untuk “Write to Song Files Automatically” dan “Write to Song File…”: berapa yang berhasil ditulis, berapa yang menggantikan lirik yang ditulis aplikasi lain, dan berapa yang dilewati atau gagal, hanya dengan jenis alasannya (misalnya filenya ada di penyimpanan cloud atau formatnya tidak didukung), ditambah ekstensi file (misalnya M4P) jika format atau tagnya tidak bisa ditulisi, dan tidak pernah nama atau path filenya. Pada hari Lyrimuse baru dipasang (bukan setelah pembaruan), dikirim juga ringkasan satu kali tentang hari itu: sejauh mana panduan penyiapan dijalani dan apakah diselesaikan, apakah ada pemutar yang terdeteksi, lagu yang diputar, lirik yang tampil, dan Lyrics Window yang dibuka, berapa banyak lagu yang diputar dan berapa di antaranya yang tidak mendapat lirik (hanya sebagai rentang), dan apakah setiap izin yang diminta panduan itu diberikan, ditolak, sudah diminta tetapi belum dijawab, atau dilewati. Judul lagu, artis, album, path lokal, nama akun, atau kredensial tidak pernah dikirim; servernya tidak menyimpan alamat IP, hanya negara atau wilayah yang disimpulkan Cloudflare darinya. Matikan, dan tidak ada yang dikirim.

</details>

<details>
<summary>Akun yang kamu hubungkan: Last.fm, ListenBrainz, Discord</summary>

Di luar itu, hanya layanan yang kamu hubungkan sendiri: Last.fm, ListenBrainz, platform notifikasi push, relay web opsional (yang halaman 10 artis teratasnya mencari avatar artis di Deezer). Dengan ListenBrainz terhubung, Lyrimuse membaca jumlah pemutaran publikmu, pemutaran terbaru, chart dan statistik wilayah artis yang dihitung ListenBrainz, dan pemutaranmu pada hari-hari yang tampil di On This Day atau dibuka dari heatmap, semuanya berdasarkan nama pengguna (tanpa tokenmu); sampul untuk pemutaran dan chart tersebut diambil dari Cover Art Archive (coverartarchive.org), yang hanya menerima ID MusicBrainz rilisnya. Untuk menghitung berapa kali kamu memutar sebuah lagu dan menggambar heatmap-mu, Lyrimuse meminta ListenBrainz sekali untuk mengekspor riwayat mendengarkanmu (dengan tokenmu; ListenBrainz mengirimi kamu email saat ekspornya siap, dan Lyrimuse menghapusnya setelah diunduh), atau membaca daftar pemutaran publikmu halaman demi halaman kalau ekspornya gagal; setelah itu hanya pemutaran baru yang dibaca. Saat kamu menjalankan Backfill untuk pemutaran yang tersimpan di Mac kamu, Lyrimuse lebih dulu membaca pemutaran publikmu untuk periode yang sama (untuk melewati yang sudah dimiliki ListenBrainz), lalu mengirim sisanya dengan tokenmu. Saat kamu mengimpor file riwayat Last.fm (diekspor dengan lastfm.ghan.nl atau lastfmstats.com), file itu hanya dibaca di Mac kamu dan tidak pernah diunggah: Lyrimuse membaca pemutaran publikmu untuk periode yang sama dan hanya mengirim pemutaran yang belum dimiliki ListenBrainz, dengan tokenmu. Untuk memperingatkan soal duplikat, Lyrimuse menanyakan ke ListenBrainz, dengan tokenmu, layanan musik mana yang terhubung ke akunmu. Selama situsnya mengimpor dari Last.fm, atau selama kamu mengikuti langkah impor di situs itu, Lyrimuse juga menanyakan ke ListenBrainz, tanpa tokenmu, sudah sejauh mana impornya. Kalau Matching Mode diatur ke Smart atau Custom, artis, judul, dan album setiap pemutaran dicari dulu di ListenBrainz, dengan tokenmu, sebelum dikirim, untuk menemukan ID MusicBrainz-nya. Kalau judul atau artisnya dicocokkan dengan entri katalog (Smart selalu melakukannya), artis dan judulnya juga dicari di Last.fm, dengan cara yang sama seperti pencocokan Smart Last.fm di atas, meskipun Last.fm tidak terhubung. Menghapus sebuah catatan pemutaran mengirim waktunya dan ID ListenBrainz-nya, dengan tokenmu. Saat kamu menyukai sebuah lagu di ListenBrainz, ID rekaman MusicBrainz-nya atau ID ListenBrainz untuk tag tersebut dikirim dengan tokenmu; kalau keduanya belum diketahui, "now playing" berisi artis, judul, dan album dikirim lebih dulu untuk mendapatkannya. Kalau "Show on Discord" dinyalakan di pengaturan Discord, judul, artis, album, nama pemutar, progres pemutaran, URL sampul, dan tautan ke lagu dan artisnya (ditambah baris yang sedang dinyanyikan dan tautan tombolmu, kalau kamu menyalakannya) diserahkan ke aplikasi Discord di Mac kamu, yang menampilkannya di profilmu; sebisa mungkin sampulnya adalah yang disediakan pemutarmu sendiri, yang sudah ada di relay web milikmu, atau gambar yang sama di NetEase Cloud Music, QQ Music, atau Apple Music (saat mesin lirik beralih ke sampul milik pemutarmu, thumbnail gambar itu diunduh sekali untuk memeriksa kecocokannya); kalau tidak, sampul dicari di iTunes berdasarkan ID lagu atau album Apple Music (atau berdasarkan artis + judul), dan untuk video yang tidak punya apa-apa lagi, dipakai URL thumbnail YouTube video itu. Dengan Apple Music, pencarian berdasarkan ID lagu juga berjalan saat relay sudah punya sampulnya, untuk mendapatkan halaman artisnya. Setelah terhubung, avatar Discord yang tampil di Settings (dan, kalau kamu memakainya, dekorasi avatarmu untuk pratinjau) diunduh dari server gambar Discord (cdn.discordapp.com), dan selama halaman Discord di Settings terbuka, pratinjaunya mengunduh sampul dari URL di statusmu untuk menggambarnya.

</details>

<details>
<summary>Sampul yang lebih tajam kalau sampul dari pemutar terlalu kecil</summary>

Kalau sampul dari pemutarnya sendiri kecil, mesin lirik mengunduh thumbnail sampul yang cocok di NetEase Cloud Music, QQ Music, atau Apple Music, thumbnail sampul yang disimpan pemutar itu sendiri (termasuk server gambar KKBOX dan Amazon Music, serta server gambar Kuwo dan Migu di balik sampul LX Music dan Bodian Music), dan thumbnail sampul yang disertakan di hasil sumber lirik (seperti server gambar Kugou, Soda Music, dan Deezer), untuk memeriksa apakah gambarnya sama; kalau URL sampul tidak mencantumkan ukurannya, bagian awal gambarnya juga diambil untuk membaca dimensinya. Hanya URL gambarnya yang dikirim.

</details>

<details>
<summary>Web Lyrics dan OBS Output</summary>

Dengan Web Lyrics atau OBS Output aktif (keduanya secara default mati), Lyrimuse menyajikan sebuah halaman di Mac ini (port 3939 dan 3940 kecuali kamu mengubahnya); hanya Mac ini yang bisa membukanya sampai kamu menyalakan "Allow Local Network Access", dan setelah itu perangkat di jaringanmu yang punya tautannya (tautan itu membawa kunci acak) bisa melihat lirik, sampul, dan progres saat ini, dan, kalau "Allow Remote Control" aktif, mengontrol pemutaran. Halaman itu sendiri tidak mengirim apa pun ke mana pun.

</details>

<details>
<summary>Sumber lirik kustom</summary>

Kalau kamu sudah menambahkan sumber lirik kustom dan sumber itu aktif (di Labs; tidak ada satu pun sampai kamu menambahkannya), setiap skrip yang kamu tambahkan menerima judul, artis, album, dan durasi lagu yang sedang dicari serta ISRC-nya kalau diketahui, beserta bahasa antarmuka, bahasa terjemahan yang kamu pilih, dan bahasa lagunya kalau diketahui; sebuah skrip hanya bisa mengirim permintaan ke host yang dideklarasikannya, dan apa yang dikirimnya ke sana terserah skrip itu. Sebuah skrip juga bisa mendeklarasikan bahwa ia membutuhkan ID lagu: baris Track IDs yang tampil sebelum kamu menambahkannya mencantumkan jenis yang dimintanya, dan setelah kamu mengonfirmasi, Lyrimuse juga memberinya ID yang sesuai dari pemutar saat mencari lirik untuk lagu yang sedang diputar atau lagu-lagu berikutnya di antrean. Ada sepuluh jenis: ID lagu di katalog Apple Music, ID lagu Spotify, ID video YouTube, ASIN Amazon Music, dan ID lagu di NetEase, QQ Music, Soda Music, Kugou, Kuwo, dan KKBOX. Skrip hanya mendapat jenis yang dideklarasikannya dan yang diketahui Lyrimuse saat itu; ID-nya berasal dari pemutar dan data yang disimpannya di Mac ini, dan Lyrimuse tidak membuat permintaan apa pun untuk mencarinya. Jenis ID yang diterima sebuah skrip juga memberi tahu skrip itu di layanan mana lagunya diputar. ISRC bisa memberi tahu hal yang sama, karena Lyrimuse hanya mendapatkannya dari pemutar untuk Spotify dan Amazon Music. Sebuah skrip juga bisa mendeklarasikan bahwa ia membutuhkan ID yang ditemukan sumber lirik lain, yang tercantum di baris IDs from Other Sources: setelah kamu mengonfirmasi, pencarian yang sama juga memberinya ID lagu NetEase dan QQ Music yang ditemukan sumber bawaan NetEase dan QQ Music untuk lagu itu dalam pencarian tersebut. ID itu tidak ada kalau sumbernya dimatikan atau tidak menemukan lagunya, dan Lyrimuse tidak membuat permintaan tambahan untuk mendapatkannya. Pencarian lain (percobaan ulang dengan ejaan artis atau judul yang berbeda, pencarian di latar belakang, pencarian manual, dan tombol Test) tetap hanya mengirim detail lagu di atas; kalau kamu tidak ingin membagikan ID lagu, jangan tambahkan skrip yang mendeklarasikannya, atau matikan atau hapus sumbernya. Sebuah skrip bisa meminta supaya lagu yang sudah memakai liriknya diambil ulang, misalnya setelah skrip itu mulai menyediakan lebih banyak: saat lagu seperti itu diputar lagi, Lyrimuse meminta liriknya lagi ke skrip itu, dengan mengirim detail lagu di atas dan hasil pencarian yang dulu dikembalikan skrip itu untuk lagu tersebut. Lirik dari sebuah skrip bisa disertai alamat sampul di salah satu host yang dideklarasikannya. Lyrimuse mengunduh gambar dari alamat itu saat tidak menemukan sampul di tempat lain dan memakai yang ini, dan saat sampul dari pemutarnya kecil, untuk memeriksa apakah sampul dari skrip itu salinan yang lebih tajam dari gambar yang sama; kalau ya, salinan itu yang dipakai. Lyrics Manager juga mengunduhnya untuk menampilkan sampul di sebelah hasil dari skrip itu, misalnya saat kamu mencari lirik. Semua unduhan ini hanya menuju host yang dideklarasikan skrip, dan tidak dilakukan selama sumbernya dimatikan. Alamatnya sendiri tidak pernah dikirim ke ListenBrainz atau Discord, dan relay web menampilkan salinan yang diunduh mesin lirik lalu diunggah ke relay milikmu. Sebuah skrip bisa mendeklarasikan pengaturan, yang kamu isi dari panel detail sumbernya: nilai teks disimpan tanpa enkripsi di Mac ini dan skripnya bisa membacanya; kredensial disimpan di keychain login kamu, satu item per sumber, dihapus saat kamu menghapus sumbernya, dan Lyrimuse tidak menyerahkan nilainya ke skrip, melainkan hanya memasukkannya, di tempat yang diminta skrip, ke header permintaan yang menuju host yang dideklarasikannya. Sebuah skrip juga bisa mendeklarasikan bahwa ia membaca sebuah folder: setelah kamu memilihnya, skrip bisa membaca nama (termasuk nama subfolder), ukuran, waktu perubahan, dan isi file .lrc, .ttml, dan .txt di folder itu dan di subfolder hingga dua tingkat di bawahnya, dan boleh mengirimkannya ke host yang dideklarasikannya; lokasi folder dan file lain di dalamnya tidak diberikan ke skrip. Saat kamu menambahkan sumber dengan Paste URL…, Lyrimuse mengunduh skrip dari URL https yang kamu masukkan; untuk mengecek pembaruan, Lyrimuse mengunduhnya sekali lagi dari URL pembaruan yang dicantumkan skrip (atau, kalau tidak ada, dari URL tempat skrip itu ditambahkan): saat kamu mengklik Check for Updates atau Update…, dan, selama Check for Updates Automatically aktif (default-nya aktif), paling banyak sekali sehari untuk setiap sumber yang aktif atau yang dimatikan otomatis. Permintaan ini hanya membawa nomor versi Lyrimuse: tanpa cookie, tanpa akun, tanpa detail lagu atau perangkat, dan tanpa versi skrip yang kamu pasang. Data penggunaan anonim tidak pernah menyertakan nama, alamat, atau host skripmu, dan menghitung lirik yang dikembalikannya di bawah satu label yang sama.

</details>

## Struktur proyek

Repositori ini berisi aplikasinya:

- [`lyrimuse/`](lyrimuse): aplikasinya sendiri (Swift, SwiftUI + AppKit)
- [`lyrimuse-engine/`](lyrimuse-engine): mesin latar belakang yang mencari lirik dan sampul lalu mengirimkannya ke aplikasi (Go); dibangun dan disertakan ke dalam aplikasi secara otomatis

<details>
<summary>Halaman web opsional: dua repositori pendamping</summary>

Fitur web opsional ada di dua repositori pendamping, jadi kamu bisa mem-fork salah satunya tanpa menyentuh aplikasinya:

| Repositori | Peran |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | Halaman web "now playing" yang bisa dibagikan, ditambah templat siap fork |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | Relay Cloudflare Worker + lencana README langsung di baliknya, dengan panduan penyiapan lengkap dari nol |

```
this repo (app + engine)  ──push──▶  nowplaying-workers (relay)  ◀──read──  nowplaying (web page)
```

</details>

## Kredit

Terima kasih kepada [LyricsX](https://github.com/ddddxxx/LyricsX), yang menunjukkan seperti apa lirik desktop di Mac bisa dibuat.

<details>
<summary>Proyek open source dan data komunitas yang menjadi dasar Lyrimuse</summary>

- [media-control](https://github.com/ungive/media-control) dan [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter): membaca apa yang sedang diputar di macOS
- [Sparkle](https://github.com/sparkle-project/Sparkle): pembaruan di dalam aplikasi
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts): pintasan global
- [OpenCC](https://github.com/BYVoid/OpenCC): konversi aksara Mandarin Sederhana / Tradisional
- [rime-cantonese](https://github.com/rime/rime-cantonese): Jyutping Kanton
- [taibun](https://github.com/andreihar/taibun) dan [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase): Tâi-lô Hokkien
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db): lirik kata demi kata buatan komunitas
- [LRCLIB](https://lrclib.net): database terbuka lirik tersinkron
- [Better Lyrics](https://better-lyrics.boidu.dev/): cache lirik publik dari sebuah ekstensi browser open source
- [Unison](https://unison.betterlyrics.org/): database lirik terbuka yang dibangun komunitasnya; datanya dipakai di bawah Unison Community License 1.0
- [SponsorBlock](https://sponsor.ajay.app): bagian non-musik di video musik

</details>

Teks lisensinya ada di [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).
