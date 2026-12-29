<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Biểu tượng Lyrimuse">

# Lyrimuse

**Lời bài hát trên màn hình nền, thiết kế lại cho máy Mac.**

[![Tải về](https://img.shields.io/badge/T%E1%BA%A3i%20v%E1%BB%81-B%E1%BA%A3n%20m%E1%BB%9Bi%20nh%E1%BA%A5t-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-C%C3%A0i%20b%E1%BA%B1ng%20m%E1%BB%99t%20l%E1%BB%87nh-555?style=for-the-badge&logo=homebrew&logoColor=white)](#bắt-đầu) [![Trang web](https://img.shields.io/badge/Trang%20web-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/vi/)

**Ngôn ngữ / Language:** [English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Español](README.es.md) | [Français](README.fr.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português (Brasil)](README.pt-BR.md) | **Tiếng Việt** | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | [Türkçe](README.tr.md) | [हिन्दी](README.hi.md) | [Bahasa Indonesia](README.id.md)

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

<p align="center">Nếu thích Lyrimuse, bạn hãy tặng một <a href="https://github.com/Yudaotor/lyrimuse">sao</a> ⭐ để nhiều người biết đến ứng dụng hơn</p>

<p align="center"><a href="#tính-năng">Tính năng</a> · <a href="#bắt-đầu">Cách cài</a> · <a href="#câu-hỏi-thường-gặp">Câu hỏi thường gặp</a> · <a href="#khắc-phục-sự-cố">Khắc phục sự cố</a> · <a href="#gỡ-cài-đặt">Gỡ cài đặt</a> · <a href="#giấy-phép-và-bản-quyền">Quyền riêng tư và bản quyền</a></p>

Lyrimuse là ứng dụng lời bài hát trên màn hình nền, mã nguồn mở, dành cho macOS. Ứng dụng nằm trên thanh menu và tô sáng lời theo từng chữ khi bài hát phát: nổi phía trên mọi cửa sổ, trên thanh menu, trong khung kiểu Dynamic Island dưới tai thỏ, trên Touch Bar hoặc trong một cửa sổ lời đầy đủ. Lyrimuse hoạt động với 31 trình phát, gồm Apple Music, Spotify, Amazon Music và ứng dụng YouTube Music Kaset, cùng các trình phát web trong trình duyệt, và chọn kết quả khớp nhất từ 18 nguồn lời bài hát, kèm bản dịch và phát âm khi bạn cần. Ứng dụng còn lưu hồ sơ nghe nhạc Last.fm và scrobble các lượt phát của bạn.

**Chuyển từ LyricsX sang?** LyricsX không có bản phát hành mới nào kể từ tháng 4 năm 2022. Lyrimuse làm được những gì LyricsX từng làm, vẫn liên tục được cập nhật, và hỗ trợ thêm các trình phát tiếng Trung, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead và trình phát web. Chi tiết có trong [bản so sánh với LyricsX và Lyric Fever](docs/lyrics-apps-comparison.md), mọi điểm đều đã được kiểm chứng.

**Cài đặt** bằng Homebrew, trên Apple Silicon hoặc Intel. Homebrew cũng tự xử lý giúp bạn cảnh báo Gatekeeper ở lần mở đầu tiên. Muốn tự tải về? Lấy [bản phát hành mới nhất](https://github.com/Yudaotor/lyrimuse/releases/latest) rồi xem [Bắt đầu](#bắt-đầu).

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.vi.jpg">
  <img src="docs/images/hero-surfaces.vi.jpg" alt="Các cách hiển thị lời của Lyrimuse — cửa sổ lời kiểu Apple Music, khung kiểu Dynamic Island, lời nổi tô sáng theo từng chữ, lời trên thanh menu, lời trên Touch Bar">
</picture>

<p align="center"><sub>Năm cách hiển thị lời: Cửa sổ lời, khung kiểu Dynamic Island, lời nổi tô sáng theo từng chữ, thanh menu và Touch Bar</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Công cụ lời bài hát của Lyrimuse — Quản lý lời, bảng quyết định chọn lời cho từng bài với điểm của mọi ứng viên">
<p align="center"><sub>Quản lý lời, và bảng cho biết vì sao một bài hát nhận được lời hiện tại, kèm điểm của từng ứng viên</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Hồ sơ nghe nhạc của Lyrimuse — thống kê Last.fm, bảng xếp hạng, tổng quan khi không phát nhạc, bản đồ nhiệt nghe nhạc cả năm">
<p align="center"><sub>Số liệu và bảng xếp hạng Last.fm của bạn, phần tổng quan hiện ra khi không phát gì, và bản đồ nhiệt kiểu GitHub cho cả năm</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Cài đặt Lyrimuse — trình chỉnh sửa có xem trước trực tiếp, chọn nhiều trình phát kể cả trình phát web, lời trên Touch Bar">
<p align="center"><sub>Lời nổi và Dynamic Island đều có bản xem trước trực tiếp khi chỉnh, bạn có thể chọn nhiều trình phát, và Touch Bar cũng hiện lời</sub></p>

## Tính năng

> Mỗi tính năng nằm ở đâu trong Cài đặt, và bật hay tắt sau khi cài: xem **[danh sách tính năng](docs/feature-list.vi.md)**.

### Lời theo từng chữ đồng bộ, tự động tìm khớp
- **Tô sáng theo từng chữ**, bám sát bài hát khi đang phát.
- **18 nguồn lời bài hát, tự tìm giúp bạn**: NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB, LyricFind (qua YouTube Music), Deezer, AMLL (cơ sở dữ liệu lời theo từng chữ do cộng đồng tuyển chọn thủ công), Soda Music (có thời gian theo từng chữ riêng), VIBE và Genie (cả hai mạnh về nhạc Hàn), PetitLyrics (mạnh về nhạc Nhật), Zing MP3 (mạnh về nhạc Việt), Megalobiz (lời do người dùng đồng bộ, chỉ tra cho bài bạn đang nghe), Better Lyrics (bộ nhớ đệm lời bài hát công khai của một tiện ích trình duyệt mã nguồn mở), Unison (kho lời mở do cộng đồng xây dựng), và lời bài hát của Apple Music nếu bạn kết nối tài khoản trong Cài đặt. Lời của Apple Music cần gói đăng ký, và nhiều bài trong đó có thời gian theo từng chữ. Bạn không bao giờ phải tự tìm.
- **Bản dịch và phát âm** ngay dưới lời gốc. Nếu nguồn có bản dịch của cộng đồng, bạn nhận bản đó. Nếu không, hãy bật “Tự dịch khi không có bản dịch” trong Cài đặt (mặc định tắt), máy Mac sẽ dịch lời bằng framework Translation của Apple nên lời không rời khỏi máy tính của bạn, và một trình dịch trực tuyến sẽ thay thế khi cách đó không dùng được. Trong “Nguồn dịch”, bạn chọn dùng trình dịch nào và theo thứ tự nào; danh sách còn có Bergamot dịch ngay trên máy Mac, Microsoft, DeepL, Niutrans và Google dùng khóa API của bạn, cùng mô hình AI do bạn kết nối. Có 20 ngôn ngữ đích. Lyrimuse chọn phát âm theo từng dòng: một bài tiếng Trung có một dòng tiếng Nhật chỉ có phát âm ở đúng dòng đó, chứ không phải pinyin khắp các dòng còn lại. Bài tiếng Quảng Đông có Jyutping nhận biết theo cả từ. Bài tiếng Mân Nam có phát âm do nguồn cung cấp, nếu không có thì dùng Tâi-lô. Với tiếng Nhật, bạn có thể chọn furigana thay cho romaji: hiragana chỉ đặt trên chữ Hán, tiện nếu bạn học tiếng Nhật qua bài hát. Thêm 18 ngôn ngữ khác, gồm tiếng Nga, tiếng Thái, tiếng Hy Lạp và tiếng Hindi, cũng có phát âm, theo cách La-tinh hóa chính thức của từng ngôn ngữ hoặc theo một tiêu chuẩn ISO. Phát âm theo từng chữ như furigana, pinyin và Jyutping nằm dưới chữ, hoặc nằm trên nếu bạn đặt “Vị trí phiên âm” là “Bên trên”.
- **Song ca tách theo người hát.** Khi nguồn (hoặc một mục AMLL) đánh dấu ai hát dòng nào, mỗi phần hiện riêng thay vì hai giọng dồn vào một khối.
- **Những nét Apple Music trong Cửa sổ lời**: bè nền nằm trên dòng riêng dưới dòng chính, các dòng song ca chồng nhau cùng sáng lên cho đến khi cả hai hát xong, và những từ tiếng Anh ngân dài phồng lên, phát sáng như cách Apple Music làm.
- **Chữ Giản thể hoặc Phồn thể** cho lời tiếng Trung, đặt riêng, không phụ thuộc ngôn ngữ của ứng dụng.
- **Quản lý lời**, khi bạn muốn sắp xếp lại. Duyệt, sửa, xóa hoặc tìm lại lời cho bất kỳ bài nào, xóa nhiều bài cùng lúc, và dọn các mục trống do quảng cáo và podcast để lại. Nếu thời gian của một bài bị lệch, chỉ chỉnh riêng bài đó. Một nút thử lại mọi bài vẫn chưa có lời, và lần quét lại toàn bộ chọn lại lời cho cả thư viện theo quy tắc khớp hiện tại. Những gì bạn đã sửa tay đều được giữ nguyên. Bộ lọc “Độ tin cậy thấp” liệt kê những lời được tự động khớp có điểm thấp nhất, để bạn kiểm tra từng bài. Bạn cũng có thể nhập tệp .lrc hoặc cả một thư mục, kể cả cho bài chưa từng phát, hoặc để ứng dụng theo dõi một thư mục. Khi đang phát tệp MP3, M4A, FLAC hoặc định dạng âm thanh khác trên máy, ứng dụng còn có thể ghi lời vào tệp để trình phát khác cũng hiển thị được.
- **Một bài hát, một bộ lời.** Lyrimuse nhận ra cùng một bài hát dù phát trong các trình phát khác nhau hay từ các bản phát hành khác nhau: các mục của bài dùng chung lời và những chỉnh sửa tay của bạn, và lượt phát được cộng dồn. “Mục cùng bài” trong Quản lý lời so sánh các mục theo từng dòng và tách riêng mục bị khớp nhầm.
- **Sửa lời ngay từ Cửa sổ lời.** Tìm lời khác, tìm lại cho bài hát, hoặc sửa trong trình soạn thảo văn bản của bạn. Khi sửa lời theo từng chữ, chỉ phần chữ thay đổi, nên mọi chữ vẫn giữ nguyên thời gian của nó.
- **Hoạt động ngoại tuyến** với mọi bài đã có lời trong bộ nhớ đệm.

### Hồ sơ nghe nhạc và scrobble: Last.fm và ListenBrainz
- **Hồ sơ nghe nhạc đầy đủ.** Kết nối Last.fm bằng một cú bấm ở dòng Last.fm trên cùng thanh bên Cài đặt (không cần xin API Key, không cần sao chép và dán token), hoặc kết nối ListenBrainz bằng cách dán token của nó, bạn sẽ có tổng số lượt phát hôm nay, 7 ngày qua và từ trước đến nay, bài đang phát lúc này, và các lượt phát gần đây kèm ảnh bìa, mỗi lượt có nút trái tim để yêu thích (hoặc bỏ yêu thích) trên dịch vụ đó. Cửa sổ lời, khung Dynamic Island và Lời trên web có thể cho biết đây là lần thứ mấy bạn nghe bài này. Theo mặc định, mỗi lượt phát được gửi lên Last.fm dưới dạng bài tương ứng trong danh mục của Last.fm, nên tên nghệ sĩ song ca, cách viết Giản thể / Phồn thể và các đuôi như “ - Single” hay “(Remastered)” đều về đúng trang bài hát thật; chuyển sang “Nguyên bản” trong Cài đặt để gửi đúng những gì trình phát báo. ListenBrainz dùng cùng chế độ khớp: tên nghệ sĩ và tên bài được gửi theo cùng cách viết như với Last.fm, kèm ID MusicBrainz ([cách scrobble hoạt động](docs/scrobbling.vi.md)).
- **Nghệ sĩ, album và bài hát hàng đầu** trong 7 ngày, 30 ngày, một năm qua hoặc từ trước đến nay, trên cả Last.fm lẫn ListenBrainz, mỗi mục kèm mức tăng giảm so với kỳ trước. Bảng xếp hạng ListenBrainz được tính ngay trên máy Mac từ lịch sử nghe của bạn, theo cùng cách đếm với Last.fm. Bấm vào một nghệ sĩ để xem những bài của họ mà bạn nghe nhiều nhất.
- **Dấu chân**, một thẻ riêng trên trang của cả hai dịch vụ. Mở đầu là các con số tích lũy: đã bao nhiêu ngày kể từ lần scrobble đầu tiên, bao nhiêu ngày trong đó có nghe nhạc và trung bình mỗi ngày, ngày nghe nhiều nhất, chuỗi hiện tại và chuỗi dài nhất, năm nay tính đến giờ so với cùng kỳ một năm trước, và bạn còn cách cột mốc tròn số tiếp theo bao xa. Bên dưới là bản đồ nhiệt cả năm kiểu GitHub (bấm vào một ngày để xem bạn nghe gì nhiều nhất), bạn nghe vào giờ nào và thứ mấy, các nghệ sĩ hàng đầu đến từ đâu, và “Ngày này năm xưa” với những gì bạn đã nghe vào ngày này các năm trước.
- **Mọi lượt phát đều được lưu trên máy Mac trước**, kể cả trước khi bạn kết nối Last.fm. Kết nối sau rồi gửi khoảng hai tuần gần nhất chỉ bằng một cú bấm (Last.fm không nhận lượt phát cũ hơn). Những lượt phát máy Mac giữ lại trong lúc tạm dừng gửi lên ListenBrainz hoặc chưa kết nối cũng có thể gửi bù từ trang ListenBrainz.
- **Bạn quyết định khi nào một lượt phát được tính**: ở mức 50% như mặc định của Last.fm, ở 75% hoặc 90%, hoặc chỉ khi bài hát thực sự phát hết, và bài ngắn hơn 30 giây có được tính hay không. Last.fm và ListenBrainz mỗi bên có cài đặt riêng cho cả hai. Bạn cũng có thể loại một trình phát khỏi một trong hai dịch vụ để lượt phát của nó không bao giờ xuất hiện trong lịch sử đó.
- **Cùng lịch sử đó cũng hiện trong Cửa sổ lời** khi không phát gì, nên bạn thấy phần tổng quan thay vì một màn hình trống (xem thêm bên dưới). Khi cả hai dịch vụ đều đã kết nối, Nguồn thống kê quyết định lấy từ bên nào.

### Lời nổi, lời trên thanh menu, Dynamic Island, Touch Bar hoặc cửa sổ lời đầy đủ
- **Dùng nhiều trình phát, hoặc để Lyrimuse tự chọn.** Lyrimuse đọc Apple Music, Spotify và Kaset qua quyền Tự động hóa. QQ Music, NetEase Cloud Music, Kugou Music (cả bản iPad và Kugou Concept trên máy Mac dùng Apple Silicon), Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music và LX Music được đọc qua MediaRemote của macOS và không cần quyền nào. Bật bất kỳ tổ hợp nào trong Cài đặt, hoặc để ở chế độ tự động nhận diện, ứng dụng sẽ theo trình phát mà macOS đang hiển thị là Đang phát.
- **Radio Apple Music cũng dùng được.** Lời theo kịp từng bài trên một đài. Khi người dẫn chương trình đang nói, bạn thấy tên và logo của đài chứ không phải bài trước đó. Radio có độ lệch thời gian riêng, nên bạn chỉ cần chỉnh một đài một lần rồi không phải bận tâm nữa.
- **Trình phát trong trình duyệt cũng vậy.** Ghép đôi trình duyệt một lần, YouTube Music hoặc Spotify Web sẽ hoạt động như mọi trình phát khác, với lời đồng bộ theo chính thanh tiến trình của trang. YouTube Music và Spotify được cài thành ứng dụng từ Chrome, Edge hoặc Brave cũng vậy. Một bài kiểm tra bằng một cú bấm cho bạn biết ngay từ đầu trình duyệt có điều khiển được hay không. Firefox, Zen và các trình duyệt khác dựa trên Firefox cũng dùng được, chỉ cần cài [tiện ích Lyrimuse](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/). Trong lúc có quảng cáo, khung Dynamic Island chuyển sang màu đen và cho biết còn bao lâu, đây là quảng cáo thứ mấy trên tổng số bao nhiêu. Quảng cáo YouTube Music có nút bỏ qua, hoặc có thể được bỏ qua tự động.
- **Chọn cách bạn muốn xem**, kết hợp tùy ý hoặc không dùng cách nào:
  - lời nổi trên màn hình nền mà bạn có thể kéo đến bất cứ đâu, hoặc ghim ở chính giữa phía trên hay ngay trên Dock, và vẫn nằm trên các trò chơi chạy toàn màn hình không viền;
  - khung kiểu Dynamic Island ở phía trên màn hình. Bắt đầu từ một kiểu có sẵn (Mặc định, Tối giản, Sát mép hoặc Đầy đủ) hoặc lưu kiểu của riêng bạn, và dùng “Lời hiện ở” để đặt lời dưới tai thỏ, ở hai bên tai thỏ, ở giữa hàng thanh menu, hoặc không hiện. Khung có thể hiện ảnh bìa album và làm mờ ảnh đó phía sau khung, làm nhạt dòng lời để cú bấm xuyên qua được, và hiện trên Màn hình khóa nếu bạn bật. Khi mở rộng, khung có một hàng nút thao tác nhanh do bạn tự sắp xếp, hoặc nhấn giữ hay bấm chuột phải để thêm, bỏ và di chuyển nút ngay tại chỗ; một trong số đó, “Mở bảng thanh menu”, mở bảng ngay bên dưới khung. Bấm vào sóng âm của khung để đổi thiết bị đầu ra và chỉnh âm lượng;
  - Touch Bar trên những chiếc MacBook Pro có Touch Bar, với dòng lời cuộn theo khi hát, kèm ảnh bìa album và nút điều khiển phát nếu bạn muốn, và tự thu lại khi bạn gõ chữ để hiện gợi ý nhập;
  - Cửa sổ lời có thể đổi kích thước, mô phỏng trang lời bài hát của Apple Music, với hai cột, ảnh bìa làm mờ ở nền, cả bài cuộn theo dòng hiện tại, ảnh bìa động khi Apple Music có ảnh bìa chuyển động cho album, và video Spotify Canvas lặp lại của bài hát làm nền khi bài có video này. Chữ được tô dần khi hát, với độ đậm, màu đã hát và căn chỉnh do bạn chọn, và “Tô sáng HDR” có thể làm phần đã hát sáng hơn cả màu trắng trên màn hình HDR. Các thanh trượt “Tỷ lệ cỡ chữ”, “Giãn cách”, “Làm tối dòng chưa hát” và “Làm mờ” chỉnh độ lớn của dòng, khoảng cách giữa các dòng, và mức tối, mờ của những dòng chưa hát; phát âm và bản dịch có thể dùng phông chữ, độ đậm và màu riêng.
- **Lời trên thanh menu (chế độ chữ).** Dòng hiện tại nằm ngay trên thanh menu. Dòng dài sẽ cuộn thay vì bị cắt giữa chừng (bạn có thể chuyển lại kiểu cắt). Hàng thứ hai có thể hiện dòng tiếp theo, bản dịch hoặc phát âm, và khung Dynamic Island cũng làm được như vậy.
- **Bảng trên thanh menu, tự sắp xếp như Trung tâm điều khiển.** Bấm biểu tượng trên thanh menu để xem bài hát, nút điều khiển phát và một lưới ô. Bạn có thể kéo, đổi kích thước, thêm hoặc bỏ ô, nhấn giữ một ô để chỉnh cài đặt của nó và sắp xếp lại thanh dưới cùng. Bạn cũng có thể sắp xếp các ô trong Cài đặt. Có phím tắt để mở bảng, và dùng được bằng bàn phím.
- **Kéo thanh tiến trình để tua**, trong Cửa sổ lời và trong khung Dynamic Island.
- **Xáo trộn, lặp lại, Ưa thích và âm lượng** ngay trong Cửa sổ lời, với những trình phát cho phép: Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Bodian Music, Amazon Music và YouTube Music trong trình duyệt hỗ trợ một phần hoặc tất cả, còn NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music và LX Music có Ưa thích. Ưa thích cũng có trong khung Dynamic Island khi mở rộng, và có thể gán phím tắt.
- **Mở bài hát tại nơi của nó** từ menu “⋯” hoặc bảng thông tin. Apple Music mở trong ứng dụng, Spotify chuyển đến bài đang phát, còn KKBOX mở bài hát, album hoặc nghệ sĩ trong ứng dụng của chính nó. QQ Music, Soda Music, Spotify, Amazon Music và YouTube Music (khi bạn phát trong Kaset) mở trang bài hát, album hoặc nghệ sĩ trên web, còn NetEase Cloud Music mở trang bài hát. Lyrimuse đã có liên kết từ lúc tải lời hoặc đọc được từ dữ liệu của chính trình phát trên máy Mac, nên không cần tìm gì cả.
- **Khi không phát gì**, Cửa sổ lời hiện tổng số hôm nay và tuần này, thẻ “Ngày này năm xưa” và các lượt phát gần đây kèm ảnh bìa, mỗi lượt liên kết đến trang album hoặc nghệ sĩ trong Apple Music.
- **Cửa sổ lời cỡ mini**: một thẻ nhỏ hiện một dòng, hai dòng hoặc toàn bộ lời cuộn, với nền, màu chữ, phông chữ, độ đậm và màu đã hát riêng; có thể tắt hiệu ứng karaoke theo từng chữ cho riêng cỡ này.
- **Lời trên web cho điện thoại, máy tính bảng hoặc buổi phát trực tiếp.** Mở Cửa sổ lời trong trình duyệt trên thiết bị khác và dùng làm màn hình thứ hai, với nút điều khiển phát và chạm để nhảy đến dòng nếu bạn cho phép. “Đầu ra OBS” đưa lời nổi vào buổi phát trực tiếp dưới dạng nguồn trình duyệt trong suốt. Cả hai chỉ dùng được trên máy Mac này cho đến khi bạn cho phép truy cập mạng cục bộ, và các thiết bị khác kết nối bằng cách quét mã QR.
- **Giới thiệu bài hát, giới thiệu album và tiểu sử nghệ sĩ.** Bấm vào tên bài, nghệ sĩ hoặc album trong Cửa sổ lời hoặc khung Dynamic Island mở rộng để đọc về chúng. Giới thiệu album và tiểu sử nghệ sĩ lấy từ Apple Music, hoặc, khi Apple Music không có, từ Soda Music (bài phát trong Soda Music, chỉ khi giao diện tiếng Trung), Kugou Music (bài phát trong Kugou Music, chỉ khi giao diện tiếng Trung), NetEase Cloud Music (chỉ khi giao diện tiếng Trung), các bài Wikipedia mà YouTube Music hiển thị (theo ngôn ngữ giao diện) hoặc Last.fm; giới thiệu bài hát lấy từ QQ Music (chỉ khi giao diện tiếng Trung) hoặc Last.fm.
- **Tùy chỉnh theo ý bạn**: phông chữ (phông hệ thống, hoặc tệp .ttf / .otf của riêng bạn), cỡ chữ, màu chữ / nền / bóng, chủ đề đã lưu hoặc màu lấy từ ảnh bìa album hiện tại, độ rộng của lời nổi, cùng màu lời cầu vồng chuyển động.
- **Ẩn khi chụp màn hình, quay màn hình và chia sẻ màn hình.** Bạn vẫn thấy, người khác thì không.
- **Tự ẩn khi bạn tạm dừng**, để không nằm trên màn hình nền mà chẳng làm gì. Ứng dụng cũng có thể tránh sang một bên khi phát nhạc không lời hoặc bài không có lời, và khi có ứng dụng toàn màn hình, và lời nổi có thể theo bạn sang màn hình chứa cửa sổ bạn đang dùng.

### Những chi tiết hằng ngày
- **Tiếng Anh, tiếng Trung Giản thể, tiếng Trung Phồn thể, tiếng Nhật, tiếng Hàn, tiếng Tây Ban Nha, tiếng Pháp, tiếng Đức, tiếng Ý, tiếng Bồ Đào Nha (Brazil), tiếng Việt, tiếng Nga, tiếng Ukraina, tiếng Thái, tiếng Thổ Nhĩ Kỳ và tiếng Hindi**, và đổi ngôn ngữ có hiệu lực ngay, không cần khởi động lại. Thấy chỗ dịch còn vụng? Pull request luôn được chào đón; mỗi ngôn ngữ có một hướng dẫn văn phong trong `lyrimuse/Localization/`.
- **Liquid Glass trên macOS 26.** Cài đặt, bảng thanh menu, Cửa sổ lời, Quản lý lời và hướng dẫn thiết lập đều dùng Liquid Glass, và hầu hết có thể giữ giao diện sáng hoặc tối thay vì theo hệ thống.
- **Phím tắt** cho mọi thao tác, từ ẩn toàn bộ lời đến thích bài hát. Mặc định không gán phím nào, nên bạn tự chọn phím. Mọi thao tác cũng có liên kết `lyrimuse://` để gọi từ ứng dụng Phím tắt, Raycast hoặc Alfred, và từ Phím tắt, một liên kết có thể trả về bài đang phát ([URL Scheme](docs/url-scheme.vi.md)).
- **Tìm kiếm trong Cài đặt.** Gõ vào thanh bên, ứng dụng sẽ cuộn đến hàng khớp và tô sáng hàng đó, mở cả nhóm đang thu gọn nếu cần.
- **Tự cập nhật.** Ứng dụng tự kiểm tra, hoặc kiểm tra khi bạn yêu cầu từ thanh menu. Bản cập nhật được cài từ trang Cập nhật phần mềm trong Cài đặt, có ghi chú phát hành và tiến trình ngay tại đó, và bạn có thể chọn nhận bản beta. Bản cập nhật đã tải sẽ tự cài khi bạn không dùng máy và không có gì đang phát, và nếu đã tải xong một ngày mà vẫn chưa cài, hoặc có phiên bản mới trong lúc tự động tải về đang tắt, một dấu chấm hiện trên biểu tượng thanh menu và một thông báo sẽ cho bạn biết.
- **Khởi động cùng trình phát**, đặt riêng cho từng trình phát và theo cả hai chiều: mở trình phát khi Lyrimuse mở, mở Lyrimuse khi trình phát mở, và nếu muốn, thoát Lyrimuse khi mọi trình phát mà ứng dụng theo dõi đều đã thoát.
- **Khởi động ẩn** nếu bạn muốn ứng dụng khởi động mà không mở cửa sổ nào, chỉ có biểu tượng trên thanh menu.
- **Chuyển sang máy Mac mới?** Xuất toàn bộ thiết lập rồi nhập vào máy mới. Nếu có sự cố, còn có nút xuất chẩn đoán chỉ bằng một cú bấm.

### Tiện ích tùy chọn

<details>
<summary>ListenBrainz, trạng thái Discord, trang “đang phát” để chia sẻ, và bản tổng kết theo ngày / tuần / tháng / năm</summary>

Tất cả đều tắt cho đến khi bạn bật trong Cài đặt:

- **Scrobble cả lên [ListenBrainz](https://listenbrainz.org).** Mỗi lượt phát được gửi đến cả hai dịch vụ từ cùng một lần đọc trình phát, nên hai lịch sử luôn khớp nhau. Khi có Last.fm Pro, lượt phát từ iPhone (ghi qua Last.fm) cũng được sao chép sang ListenBrainz, nên bạn có một lịch sử chung cho cả hai thiết bị thay vì hai. Bạn cũng có thể nhập lịch sử Last.fm từ tệp đã xuất. Trang ListenBrainz có cùng thống kê, bảng xếp hạng và dấu chân như trang Last.fm, và bạn có thể xóa một lượt phát ở đó; ListenBrainz xóa nó vào đầu giờ tiếp theo. Bạn có thể tạm dừng gửi, các lượt phát sẽ ở lại trên máy Mac cho đến khi bạn gửi bù. Lượt phát gửi không thành công sẽ chờ trong hàng đợi và được gửi lại sau. ListenBrainz có danh sách trình phát được gửi riêng (tách khỏi danh sách của Last.fm) và cảnh báo khi ListenBrainz cũng đang kết nối với Spotify hoặc nhập từ Last.fm, khiến mỗi bài bị ghi hai lần.
- **Trang “đang phát” công khai để chia sẻ**: trạng thái phát trực tiếp, lịch sử, sổ lưu bút, biểu cảm, bộ đếm lượt truy cập, bảng 10 nghệ sĩ hàng đầu, giao diện đĩa than, chủ đề sáng và tối, cùng bản xem trước liên kết đầy đủ trong các ứng dụng trò chuyện. **[Hướng dẫn tính năng web](https://github.com/Yudaotor/nowplaying-workers#readme)** giải thích từng bước kèm ảnh chụp màn hình.
- **Tổng kết nghe nhạc hằng ngày, hằng tuần, hằng tháng và hằng năm**, gửi đến bao nhiêu kênh tùy thích: Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack hoặc webhook chung. Mỗi kênh có thể gửi thử, và lịch sử gửi cho biết những gì đã đến nơi.
- **Hiện bài bạn đang nghe trên Discord.** Hồ sơ và danh sách bạn bè của bạn hiện trình phát bạn đang dùng, bài hát, nghệ sĩ, ảnh bìa album và thanh tiến trình, còn tên bài và nghệ sĩ liên kết đến trang của chúng trên trang web của trình phát đó. Dòng album có thể hiện dòng lời đang hát, và bạn có thể thêm tối đa hai nút. Một huy hiệu nhỏ của Lyrimuse hoặc của trình phát nằm ở góc ảnh bìa (hoặc không có), và bài đang tạm dừng có thể vẫn hiện kèm biểu tượng tạm dừng. Bạn chọn trình phát nào được tính, có thể chỉ hiện trình phát mà không nêu tên bài, và có thể tạm ẩn một lúc.

ListenBrainz và Discord nằm trong **Dịch vụ liên kết** ở đầu thanh bên của Cài đặt, ngay dưới Last.fm, “Đẩy web” nằm trong **Thử nghiệm**, còn “Thông báo đẩy” nằm cùng các mục khác. Mỗi thẻ đi kèm các bước thiết lập riêng: lấy khóa API hoặc token ở đâu, kết nối tài khoản thế nào, lấy URL webhook cho dịch vụ đẩy ra sao. Trang web là phần duy nhất có hướng dẫn riêng, và bạn không cần làm hết. Chỉ cần thiết lập ListenBrainz, trang đã hiện trạng thái phát trực tiếp và lịch sử, không cần Cloudflare Worker. Hãy triển khai một Worker nếu bạn muốn thêm sổ lưu bút, biểu cảm, bộ đếm lượt truy cập, bảng 10 nghệ sĩ hàng đầu và cập nhật nhanh hơn; hướng dẫn có nói cách làm.

</details>

**Nguồn lời bài hát tùy chỉnh (tính năng thử nghiệm).** Trong **Cài đặt › Thử nghiệm › Nguồn lời bài hát tùy chỉnh**, bạn có thể thêm nguồn lời bài hát bằng cách chọn một tệp JavaScript trên máy Mac hoặc dán URL https của một tập lệnh; từ đó, Lyrimuse sẽ truy vấn nguồn này cùng với các nguồn tích hợp. Trước khi thêm, các máy chủ mà tập lệnh khai báo và các ID bài hát mà nó muốn nhận sẽ được liệt kê, và tập lệnh chỉ được thêm sau khi bạn xác nhận. Mỗi nguồn chạy trong một tiến trình riêng bị giới hạn và chỉ truy cập được các máy chủ đó; trong bảng chi tiết của nguồn, bạn có thể nhập tên bài để kiểm tra. Tập lệnh có thể kèm các mục cài đặt, chẳng hạn địa chỉ và mã truy cập của máy chủ do bạn tự vận hành; bạn điền chúng trong bảng chi tiết của nguồn. Trong đó, Lyrimuse lưu thông tin đăng nhập trong Chuỗi khóa và tự điền vào các yêu cầu mà tập lệnh gửi đến những máy chủ nó khai báo, không giao cho tập lệnh. Tập lệnh cũng có thể đề nghị bạn chọn một thư mục và đọc các tệp lời bài hát .lrc, .ttml và .txt trong đó. Lyrimuse cũng liệt kê những mục này trước khi bạn thêm. Ngoài lời bài hát, tập lệnh còn có thể cung cấp liên kết đến trang của bài hát, ảnh bìa và cách viết thông dụng của tên nghệ sĩ; Lyrimuse dùng ảnh bìa và tên nghệ sĩ này khi chưa tìm được ở nơi khác. Khi “Thuật toán khớp” đặt là “Theo thứ tự ưu tiên”, bạn có thể đặt các nguồn đang bật ở bất kỳ vị trí nào trong thứ tự. Với nguồn tự cung cấp lời thay vì chuyển tiếp lời từ nguồn khác, bạn có thể bật “Nguồn độc lập” trong bảng chi tiết (mặc định tắt) để nguồn này và các nguồn lời bài hát khác xác nhận lẫn nhau. Với nguồn được thêm từ URL, hoặc có tập lệnh chỉ định URL cập nhật, Lyrimuse tự động kiểm tra bản cập nhật nhiều nhất mỗi ngày một lần khi nguồn đang bật hoặc sau khi nguồn bị tự động tắt (bạn có thể tắt “Tự động kiểm tra bản cập nhật”), và bạn có thể bấm “Kiểm tra bản cập nhật” bất cứ lúc nào; khi có phiên bản mới, Lyrimuse chỉ thông báo, bạn quyết định có cập nhật hay không, và bản cập nhật yêu cầu thêm quyền phải được xác nhận lại. Nếu tập lệnh có chữ ký, Lyrimuse ghi nhớ khóa công khai của nó và từ đó chỉ chấp nhận bản cập nhật được ký bằng cùng khóa đó. Nguồn bị lỗi liên tiếp hoặc dùng quá nhiều bộ nhớ sẽ tự động tắt, và danh sách sẽ ghi rõ lý do; lời bài hát đã lấy được vẫn được giữ, chỉ cần chọn lại nguồn trong Lời bài hát › Nguồn là nguồn hoạt động trở lại, và lỗi xảy ra khi ngoại tuyến hoặc khi máy chủ của nguồn gặp sự cố không được tính. Khi máy chủ báo trong ngày chỉ còn từ 100 yêu cầu trở xuống, số còn lại được dành cho bài đang phát và tìm kiếm thủ công, còn các lượt tìm trong nền sẽ chờ đến khi hạn mức được đặt lại. Số lượng nguồn thêm vào không giới hạn, và có thể bật tối đa 10 nguồn cùng lúc. Kho mã có sẵn hai tập lệnh mẫu: một cho LRCLIB và một mẫu dành cho máy chủ do bạn tự vận hành. Bạn có thể dùng ngay hoặc lấy làm điểm khởi đầu để tự viết; cách viết có trong [hướng dẫn viết tập lệnh](docs/plugins/README.md) (tiếng Anh). Các tập lệnh khác do bạn tự chọn và thêm vào, Lyrimuse không kiểm duyệt chúng; nếu tập lệnh gặp vấn đề, vui lòng liên hệ tác giả của tập lệnh đó. Tính năng này vẫn đang trong giai đoạn thử nghiệm, và API tập lệnh có thể thay đổi trong các phiên bản sau.

## Bắt đầu

Các bản phát hành được ký bằng chứng chỉ riêng của dự án, không phải Apple Developer ID, nên không cách nào dưới đây cần tài khoản Apple Developer. Đổi lại, lần đầu bạn mở ứng dụng, Gatekeeper sẽ báo ứng dụng “đến từ một nhà phát triển chưa được xác định”. Homebrew (Cách A) xử lý việc này giúp bạn. Với các cách khác, đây là điều bình thường, không phải lỗi, và Cách B chỉ cách vượt qua một lần.

### Cách A: Cài bằng Homebrew (khuyên dùng)

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

Quá trình cài đặt tự động gỡ cờ cách ly Gatekeeper một lần, nên không cần bước nào tiếp theo. Mở Lyrimuse từ `/Applications` (hoặc Spotlight) ngay sau khi `brew install` chạy xong. `brew upgrade --cask lyrimuse` nhận các bản phát hành mới theo cùng cách.

### Cách B: Tự tải bản phát hành dựng sẵn

1. Tải từ [trang Releases](https://github.com/Yudaotor/lyrimuse/releases). **Trước tiên hãy kiểm tra máy Mac của bạn** ( → Giới thiệu về máy Mac này → “Chip”: `Apple M…` là Apple Silicon, `Intel Core…` là Intel):

   | Máy Mac của bạn | Tải về |
   | --- | --- |
   | Apple Silicon (M1 trở lên) | `Lyrimuse-*-macos-apple-silicon.dmg` hoặc `.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg` hoặc `.zip` |
   | Cả hai loại, chỉ một lần tải (nhiều máy Mac) | `Lyrimuse-*-macos-universal.dmg` |

   Với dmg, bấm đúp để gắn ảnh đĩa rồi kéo `Lyrimuse.app` vào lối tắt `Applications` bên cạnh; với zip, giải nén rồi kéo `Lyrimuse.app` vào `/Applications`. Cả hai định dạng cài cùng một ứng dụng, và bản zip kèm tệp `.sha256` nếu bạn muốn xác minh bản tải về (`shasum -c Lyrimuse-*.zip.sha256` trong cùng thư mục).

   Hai bản đầu chỉ chứa mã cho đúng loại chip đó, nên hãy chọn bản khớp với máy Mac của bạn. `-universal` chứa cả hai. Đa số mọi người không cần đến: bản này dành cho việc cài cùng một tệp lên nhiều máy Mac có chip khác nhau. Dung lượng gấp khoảng hai lần, và trên Apple Silicon, từ macOS 27 trở đi hệ thống có thể cảnh báo ứng dụng “cần được cập nhật” vì chứa mã Intel (Apple sẽ loại bỏ Rosetta trong macOS 28; ứng dụng thực ra không có vấn đề gì).

   **Cả hai kiến trúc đều được tự động cập nhật trong ứng dụng.** Nguồn cập nhật liệt kê hai mục cho cùng một phiên bản, mỗi mục cho một kiến trúc: Apple Silicon nhận bản `-apple-silicon`, Intel nhận bản `-intel`, và Sparkle tự chọn theo từng máy. Nếu bạn đã cài `-universal`, lần cập nhật tiếp theo sẽ chuyển máy Mac đó sang bản dành cho chip của nó. (Từ v1.4.0 trở về trước chỉ phục vụ Apple Silicon; người dùng Intel phải tự quay lại đây tải.)
2. Ở lần mở đầu tiên, macOS sẽ từ chối mở ứng dụng, với thông báo “Apple không thể xác minh rằng ‘Lyrimuse’ không chứa phần mềm độc hại…” hoặc “…đến từ một nhà phát triển chưa được xác định”. Hãy gỡ chặn một lần, bằng cách nào bạn thấy thoải mái nhất:

   - **Terminal (khuyên dùng, luôn hiệu quả):**
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     Sau đó mở ứng dụng như bình thường. Mỗi lần tải về chỉ cần làm một lần.
   - **Cài đặt hệ thống → Quyền riêng tư & Bảo mật:** Thử mở ứng dụng một lần (ứng dụng sẽ bị chặn), sau đó mở **Cài đặt hệ thống → Quyền riêng tư & Bảo mật**, cuộn xuống cuối và bấm **Vẫn mở** bên cạnh cảnh báo về Lyrimuse. Xác nhận thêm một lần nếu được hỏi.
   - **Bấm chuột phải → Mở (chỉ trên macOS 14):** Trong Finder, bấm chuột phải vào `Lyrimuse.app` rồi chọn **Mở**, sau đó xác nhận một lần nữa trong hộp thoại. Từ macOS 15, Apple đã bỏ cách này.

   Chỉ làm vậy với bản dựng bạn thực sự tin tưởng: bản từ trang Releases của kho này, hoặc bản do chính bạn dựng.

### Sau khi cài bằng bất kỳ cách nào

Mở Lyrimuse từ `/Applications`. Trình hướng dẫn lần đầu sẽ dẫn bạn chọn trình phát (Apple Music, QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Spotify, Kaset, Pear Desktop, Aeri, Spotube, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana, Serato DJ, IINA, Any Listen, VLC, LX Music, WeRead, Apple Podcasts hoặc tự động nhận diện), cấp quyền Tự động hóa nếu bạn chọn Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana hoặc VLC (các trình phát khác không cần quyền để đọc thông tin bài hát cơ bản), và bật công cụ lời bài hát (để lời bài hát/ảnh bìa vẫn được tìm ngay cả khi cửa sổ đã đóng). Hoàn tất trình hướng dẫn là lời bài hát hiện ra ngay (xem [lyrimuse/README.md](lyrimuse/README.md) để biết thêm tùy chọn dựng).

Chỉ vậy là đủ để có lời bài hát. Các tiện ích tùy chọn có thể thiết lập sau trong Cài đặt, bất cứ khi nào bạn muốn.

<details>
<summary><b>Giao việc cài đặt cho AI</b></summary>

Bạn đang dùng một AI agent có thể dùng Terminal trên máy Mac (Claude Code, Codex CLI, Gemini CLI, …)? Dán nguyên khối bên dưới vào agent đó, nó sẽ làm mọi việc trong Cách A/B giúp bạn. Hướng dẫn chỉ cho phép agent cài đúng ứng dụng này. Agent sẽ không dùng `sudo` hay động đến các cài đặt bảo mật toàn hệ thống:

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
<summary><b>Dựng từ mã nguồn</b></summary>

**Điều kiện cần, chỉ thiết lập một lần** (bỏ qua những gì bạn đã có):

```bash
xcode-select --install
brew install go
```

Lệnh đầu cài Command Line Tools của Xcode; nếu `swift --version` đã chạy được thì bạn đã có rồi. Lệnh thứ hai cài Go, phiên bản nào từ 1.21 trở lên cũng được, `build.sh` tự chuyển sang 1.27.4.

Sau đó `build.sh` dựng cả ứng dụng lẫn công cụ lời bài hát (tiến trình nền tên `lyrimuse-engine`) trong một lần:

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

Mặc định chỉ dựng cho kiến trúc của máy Mac này. `./build.sh --universal` dựng một ứng dụng có cả arm64 và x86_64.

Cuối cùng, `build.sh` liệt kê kiến trúc của mọi tệp nhị phân trong gói và đánh dấu những gì không khớp với mục tiêu, dù là thiếu một slice hay thừa một slice. Đừng tự ghép tệp phát hành bằng tay: `./package.sh` dựng mỗi kiến trúc một lần và tạo zip + sha256 + dmg cho từng kiến trúc, thêm một dmg chứa cả hai, và từ chối đóng gói nếu kiến trúc sai.

Trừ Apple Music, Audirvana và Serato DJ, mọi trình phát còn lại và cả tự động nhận diện đều cần thêm [ungive/media-control](https://github.com/ungive/media-control). `build.sh` tự cài công cụ này qua Homebrew nếu còn thiếu, nên đây cũng không phải bước bạn cần tự làm.

</details>

## Câu hỏi thường gặp

### Làm sao để lời Apple Music nổi trên màn hình nền máy Mac, luôn ở trên cùng?
Bật lời nổi trên màn hình nền trong Cài đặt. Lời nổi luôn nằm trên mọi cửa sổ, ở mọi Space. Kéo đến bất cứ đâu bạn thích, hoặc ghim ở chính giữa phía trên hay ngay trên Dock. Nếu lời có thời gian theo từng chữ, mỗi chữ được tô dần khi hát. Bạn có thể ẩn lời nổi khi chụp màn hình, quay màn hình và chia sẻ màn hình, và cho lời nổi biến mất khi nhạc tạm dừng. Các trình phát khác được hỗ trợ và trình phát web cũng hoạt động y hệt; danh sách có ở [câu hỏi bên dưới](#lyrimuse-có-hoạt-động-với-spotify-qq-music-hoặc-netease-cloud-music-không-hay-chỉ-với-apple-music).

### Có thể hiện lời Spotify trên thanh menu của máy Mac không?
Có. Bật chế độ chữ trên thanh menu, dòng hiện tại sẽ xuất hiện trên thanh menu, cho Spotify hay bất kỳ trình phát nào được hỗ trợ. Dòng dài sẽ cuộn thay vì bị cắt, và hàng thứ hai có thể hiện dòng tiếp theo, bản dịch hoặc phát âm. Bạn không cần kết nối tài khoản Spotify. Lyrimuse xin quyền Tự động hóa cho Spotify một lần, để biết chính xác vị trí phát và để các nút điều khiển phát hoạt động. Nếu bạn từ chối, lời vẫn hiện, nhưng thời gian lấy từ MediaRemote của macOS và có thể lệch khoảng một giây.

### Có lời theo từng chữ cho QQ Music, NetEase Cloud Music, Kugou hoặc Soda Music không?
Có, miễn là lời có thời gian theo từng chữ. NetEase Cloud Music, QQ Music, Kugou, Soda Music, AMLL và Apple Music thường có, và những dòng đó được tô dần theo từng chữ. Lời chỉ có thời gian theo dòng sẽ sáng cả dòng cùng lúc. Trình phát cũng không giới hạn nguồn lời: một bài đang phát trong Soda Music vẫn có thể nhận lời theo từng chữ của QQ Music nếu lời đó đạt điểm cao nhất.

### Có cần tài khoản Apple Developer để cài đặt không?
Không. Các bản phát hành được ký bằng chứng chỉ riêng của dự án thay vì Apple Developer ID, nên cả bạn lẫn dự án đều không cần tài khoản này. Đó cũng là lý do có bước Gatekeeper một lần, như mô tả ở phần Bắt đầu phía trên.

### Lyrimuse có trên Mac App Store không?
Không. Cài bằng Homebrew (Cách A ở trên) hoặc tải từ [trang Releases](https://github.com/Yudaotor/lyrimuse/releases) (Cách B). Dù chọn cách nào, sau đó bản cập nhật đều đến qua ứng dụng.

### Lyrimuse có miễn phí không?
Có. Lyrimuse là phần mềm mã nguồn mở theo giấy phép GPL-3.0. Không có phiên bản trả phí, không có mua hàng trong ứng dụng và không cần đăng ký tài khoản. Có dùng Last.fm và các dịch vụ khác hay không là tùy bạn. Nếu thấy hữu ích và muốn ủng hộ, bạn có thể [tài trợ trên GitHub](https://github.com/sponsors/Yudaotor) hoặc [mời tác giả một ly cà phê](https://yudaotor.github.io/donate/) qua Alipay hoặc WeChat Pay.

### Có điều khiển được QQ Music, NetEase Cloud Music hoặc Soda Music khi ứng dụng khác đang giữ quyền điều khiển phương tiện của hệ thống không?
Có. Khi một thứ như video trong trình duyệt đang chiếm mục Đang phát của macOS, các phím phương tiện của hệ thống sẽ điều khiển nó; khi đó Lyrimuse sẽ bấm phát/tạm dừng, bài trước và bài tiếp theo trên thanh menu của chính QQ Music, NetEase Cloud Music, Kuwo Music, MyGo Music hoặc Cog, trên thanh phát của Soda Music hoặc Bodian Music, trong cửa sổ chế độ nhạc của IINA, hoặc trên thanh phát của Any Listen, mà vẫn để trình phát chạy nền. Việc này cần quyền Trợ năng (Cài đặt → Trình phát); nếu chưa có, các nút đó sẽ mở trang cài đặt này. Ở trạng thái này không tua được. Trên macOS 27, quyền này nằm trong **Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Điều khiển thiết bị và truy cập dữ liệu**; các phiên bản trước gọi là **Trợ năng**. Với VLC, các lệnh này được gửi qua AppleScript của chính nó, cần quyền Tự động hóa.

### Lyrimuse có hoạt động với Spotify, QQ Music hoặc NetEase Cloud Music không, hay chỉ với Apple Music?
Hoạt động với tất cả các trình phát đó, cùng Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset (một ứng dụng YouTube Music), Pear Desktop (ứng dụng YouTube Music mã nguồn mở cho máy tính), Aeri (tên cũ là ytm-rs, ứng dụng YouTube Music gốc viết bằng Rust), Spotube (ứng dụng nghe nhạc mã nguồn mở, lấy danh mục bài hát qua plugin), trình phát kiểu Winamp Reamp, trình phát nhạc cục bộ lossless và hi-res VOX, trình phát nhạc cục bộ miễn phí Pine Player phát được gần như mọi định dạng, trình phát nhạc cục bộ kinh điển foobar2000 chuyển từ Windows sang, trình phát nhạc cục bộ mã nguồn mở Cog phát được cả định dạng chiptune và tracker, trình phát nhạc cục bộ Swinsian dành cho thư viện nhạc lớn, trình phát nhạc Plexamp của Plex cho máy chủ riêng, trình phát mã nguồn mở MyGo Music (phát tệp cục bộ, thêm nguồn khác qua plugin), trình phát hi-res Audirvana dành cho người mê âm thanh, phần mềm DJ Serato DJ (được các DJ chuyên nghiệp dùng nhiều), IINA (trình phát đa phương tiện mã nguồn mở dựa trên mpv), LX Music mã nguồn mở, Any Listen (trình phát nhạc cá nhân mã nguồn mở), VLC (trình phát đa phương tiện mã nguồn mở của VideoLAN), WeRead để nghe sách nói, và Apple Podcasts có sẵn trong macOS (các tập không được coi là bài hát, nhưng nếu Podcasts đã lưu sẵn bản ghi lời của một tập, bản đó hiện theo từng từ; cần quyền Truy cập toàn bộ ổ đĩa), tổng cộng 31 trình phát. Hoặc để Lyrimuse tự động nhận diện bất cứ thứ gì macOS hiển thị là Đang phát. Các tập podcast trên Spotify hiện tên tập, tên chương trình và ảnh bìa, và nếu Spotify có bản ghi lời đồng bộ, bản đó hiện theo từng từ. Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana và VLC xin quyền Tự động hóa (Spotify, Kaset, VOX và Swinsian dùng quyền này để có thời gian chính xác và các nút điều khiển phát; Audirvana không báo gì cho Đang phát nên bài hát, vị trí phát và các nút điều khiển đều đi qua quyền này; VLC chỉ dùng quyền này để chỉnh âm lượng và cho các nút điều khiển phát khi ứng dụng khác đang giữ Đang phát). 24 trình phát còn lại không cần quyền để đọc thông tin bài hát cơ bản qua MediaRemote của macOS; nút xáo trộn, lặp lại và thích của QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music và Amazon Music, cùng xáo trộn, lặp lại và âm lượng của Reamp, foobar2000 và Cog, cần quyền Trợ năng; Pine Player dùng quyền này để đọc thanh tiến trình, vì trình phát này chỉ báo vị trí chính xác đến từng giây. IINA cũng dùng quyền này để đọc thanh tiến trình, vì vị trí nó báo lúc bắt đầu bài chậm vài phần mười giây. Khi cửa sổ chế độ nhạc đang mở, Lyrimuse còn dùng quyền này để bấm nút lặp lại trong cửa sổ đó, và khi một ứng dụng khác chiếm mục Đang phát thì bấm cả phát/tạm dừng, bài trước và bài tiếp theo. Any Listen dùng quyền này để bấm nút thứ tự phát và nút yêu thích trên thanh phát của nó, và khi một ứng dụng khác chiếm mục Đang phát thì bấm cả phát/tạm dừng, bài trước và bài tiếp theo. Nút xáo trộn, lặp lại của VLC và việc đọc danh sách phát của nó để tìm trước lời các bài tiếp theo cũng dùng quyền này, nhưng chỉ khi Lyrimuse đã có sẵn quyền đó; Lyrimuse không bao giờ xin quyền này chỉ vì VLC. Với KKBOX, StreetVoice, Amazon Music, LX Music hoặc Any Listen, lời mà ứng dụng đó đã lưu cho bài hát cũng được xem xét, và Lyrimuse không bao giờ liên hệ với ứng dụng nào trong số đó.

### Có hiện được lời KKBOX hoặc Amazon Music trên máy Mac không?
Có. Cả hai được đọc qua MediaRemote của macOS, nên không cần cấp quyền gì, và lời của chúng hiện trong lời nổi, thanh menu, khung Dynamic Island và Cửa sổ lời như mọi trình phát khác. Nếu KKBOX hoặc Amazon Music đã lưu lời cho bài hát, lời đó cũng được xem xét và được cộng thêm điểm. Lyrimuse không bao giờ đăng nhập vào hai dịch vụ này hay gửi cho chúng bất cứ thứ gì. Các nguồn khác vẫn được tìm, nên nếu một nguồn có kết quả tốt hơn, chẳng hạn có thời gian theo từng chữ, nguồn đó sẽ thắng.


### Có hoạt động với LX Music (洛雪音乐) không?
Có. LX Music được đọc qua MediaRemote của macOS, nên không cần cấp quyền gì. Khi bạn phát một bài trong LX Music, lời mà LX Music đã lưu cho bài đó (theo từng chữ khi nền tảng có) cũng được xem xét và được cộng thêm điểm, và các bài tiếp theo trong danh sách bạn đang phát được chuẩn bị lời trước. Lyrimuse chỉ đọc dữ liệu của LX Music trên máy Mac và không bao giờ gửi gì cho ứng dụng này.

### Có hoạt động với ứng dụng YouTube Music trên máy tính không?
Có, với [Kaset](https://github.com/sozercan/kaset), một ứng dụng YouTube Music gốc, mã nguồn mở cho máy Mac. Lyrimuse đọc Kaset qua quyền Tự động hóa, nhờ đó có thời gian chính xác và các nút điều khiển phát hoạt động, và lời của chính YouTube Music nằm trong số các ứng viên. [Pear Desktop](https://github.com/pear-devs/pear-desktop), ứng dụng máy tính mã nguồn mở, cũng dùng được qua mục Đang phát của macOS, không cần thêm quyền. [Aeri](https://github.com/grapedjuice/ytm-rs) (tên cũ là ytm-rs), ứng dụng YouTube Music gốc viết bằng Rust, cũng dùng được theo cách tương tự. YouTube Music trong trình duyệt cũng dùng được, xem bên dưới.

### Lời trên màn hình nền trông như thế nào?
Giống karaoke trên màn hình nền. Dòng hiện tại nổi trên các cửa sổ, mỗi chữ được tô dần khi hát nếu lời có thời gian theo từng chữ, và bản dịch hoặc phát âm có thể nằm cùng. Bạn có thể đổi phông chữ, cỡ chữ, màu chữ, màu nền, màu bóng và độ rộng, và để màu chữ theo ảnh bìa album. Lời cũng có thể hiện trên thanh menu, trong khung kiểu Dynamic Island dưới tai thỏ, hoặc trong cửa sổ lời đầy đủ kiểu Apple Music, kết hợp tùy ý.

### Khung Dynamic Island có hoạt động trên máy Mac không có tai thỏ không?
Có. Trên màn hình không có tai thỏ, như MacBook đời cũ hoặc màn hình ngoài, khung nằm ở chính giữa phía trên, cao bằng thanh menu. Bạn chọn màn hình hiển thị khung trong Cài đặt.

### Lời bài hát có hoạt động khi không có kết nối internet không?
Có, với mọi bài mà ứng dụng đã tìm được lời, vì lời đó được lưu trong bộ nhớ đệm trên máy Mac. Lần tra cứu đầu tiên cho một bài cần kết nối mạng, dịch trực tuyến cũng vậy.

### Dữ liệu của tôi có rời khỏi máy Mac không?
Để tìm lời, ứng dụng phải hỏi các nguồn lời về bài đang phát: NetEase, QQ, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz, Better Lyrics, Unison, và Apple Music nếu bạn đã kết nối. Khi bạn đã thêm và bật nguồn lời bài hát tùy chỉnh, thông tin của bài hát đang được tìm lời cũng được chuyển cho các tập lệnh bạn đã thêm, kèm theo ID bài hát do trình phát cung cấp và ID mà các nguồn lời bài hát khác tìm được cho bài hát nếu tập lệnh khai báo và bạn đã xác nhận, và mỗi tập lệnh chỉ truy cập được các máy chủ mà nó khai báo. Tập lệnh cũng có thể gửi đến các máy chủ đó những mục cài đặt bạn điền cho nó và các tệp lời bài hát trong thư mục bạn chọn cho nó. Ảnh bìa, liên kết Apple Music và các nghệ sĩ được ghi tên của bài hát lấy từ iTunes Search API, còn các cách viết khác của tên nghệ sĩ lấy từ MusicBrainz. Với một số ít bài có tên được viết khác nhau giữa các dịch vụ và không thể khớp bằng cách nào khác, tối đa hai câu trong lời đã tìm được sẽ được gửi đến NetEase làm từ khóa tìm kiếm; nếu bạn tắt NetEase trong “Nguồn lời bài hát” thì không gửi. Dịch máy tắt theo mặc định; khi bật “Tự dịch khi không có bản dịch”, lời được dịch trên máy Mac trước, và chỉ những câu máy không dịch được mới được gửi đến trình dịch trực tuyến (mặc định là dịch trên web của Google, sau đó là MyMemory). Microsoft, DeepL, Niutrans, Google dùng khóa API của bạn hoặc mô hình AI chỉ nhận lời bài hát khi bạn thiết lập chúng trong “Nguồn dịch”. Lịch sử nghe, lời trong bộ nhớ đệm và cài đặt nằm trong các tệp trên máy Mac, trừ khi bạn kết nối Last.fm, ListenBrainz hoặc trạm chuyển tiếp web tùy chọn. Dữ liệu sử dụng ẩn danh (phiên bản, tính năng nào đang bật, tóm tắt sự cố; không bao giờ có tên bài hát hay tài khoản) được gửi mỗi ngày một lần theo mặc định, và bạn có thể tắt trong Cài đặt › Giới thiệu. Danh sách đầy đủ nằm ở phần [Giấy phép và bản quyền](#giấy-phép-và-bản-quyền) bên dưới.

### Có phát âm tiếng Nhật/tiếng Hàn hoặc bản dịch tiếng Trung cho lời bài hát không?
Có. Lyrimuse chọn phát âm theo từng dòng, nên bài hát pha trộn nhiều ngôn ngữ chỉ có phát âm ở đúng chỗ cần. Tiếng Nhật có thể hiện romaji hoặc furigana (hiragana trên chữ Hán). Bản dịch lấy từ bản dịch cộng đồng của nguồn lời khi có, nếu không thì từ dịch máy trên thiết bị hoặc trực tuyến sau khi bạn bật “Tự dịch khi không có bản dịch” (mặc định tắt), sang bất kỳ ngôn ngữ nào trong 20 ngôn ngữ.

### Lyrimuse hỗ trợ những phiên bản macOS nào?
macOS 14 Sonoma trở lên (Sequoia, Tahoe và mới hơn), trên Apple Silicon hoặc Intel. Tính năng dịch trên máy của Apple cần macOS 15 Sequoia trở lên; trên macOS 14, hãy bật Bergamot trong “Nguồn dịch” để dịch trên máy Mac.

### Có hỗ trợ máy Mac Intel không?
Có, với gói cài đặt riêng (xem Cách B ở trên). Tự động cập nhật cũng hoạt động trên Intel từ v1.5.0, nên phiên bản mới xuất hiện giống như trên Apple Silicon.

### Có hiện được lời cho YouTube Music hoặc Spotify phát trong trình duyệt không?
Có. Ghép đôi trình duyệt một lần trong Cài đặt, YouTube Music hoặc Spotify Web sẽ hoạt động như mọi trình phát khác. Lời bám theo chính thanh tiến trình của trang thay vì đoán, và bài kiểm tra bằng một cú bấm cho bạn biết trước khi bắt tay vào việc trình duyệt có điều khiển được hay không. Với Firefox, Zen và các trình duyệt khác dựa trên Firefox, hãy cài [tiện ích Lyrimuse](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/) trước.

### Có scrobble Apple Music lên Last.fm trên máy Mac được không?
Có, đó là nửa còn lại của ứng dụng. Kết nối Last.fm bằng một cú bấm trong Cài đặt, mọi lượt phát từ Apple Music (hoặc bất kỳ trình phát nào được hỗ trợ) đều được scrobble, kèm trạng thái “đang phát” trực tiếp. Lượt phát được lưu trên máy Mac trước, nên những lượt trước khi bạn kết nối không bị mất: sau khi kết nối, bấm “Gửi bù” để gửi những lượt trong khoảng hai tuần gần nhất. Bạn chọn khi nào một lượt phát được tính (50%, 75%, 90% hoặc cả bài), có thể loại trừ một số trình phát, và có thể gửi cả lên ListenBrainz cùng lúc.

### Lyrimuse làm thế nào để tránh chọn sai lời?
Lyrimuse không lấy nguồn đầu tiên trả lời. Mọi kết quả từ mọi nguồn đều được chấm điểm theo cùng một cách: tên bài, nghệ sĩ, album và thời lượng khớp đến đâu, cộng thêm những yếu tố như có thời gian theo từng chữ hay không. Điểm cao nhất thắng. Bạn có thể xem quyết định đó cho bất kỳ bài nào, với điểm của mọi ứng viên và lý do kết quả thắng được chọn. Nếu sau này có kết quả khớp hơn, Lyrimuse có thể tự chuyển sang, nhưng lời bạn chọn tay sẽ bị khóa và không bao giờ bị thay. Tìm thủ công hiện cùng điểm số và nhãn đó, nên bạn dễ nhận ra phiên bản sai trước khi chọn.

### Nếu lời bị lệch thời gian hoặc sai thì sao?
Nếu thời gian bị lệch, hãy chỉnh độ lệch cho bài đó; độ lệch sẽ được ghi nhớ. Nếu sai lời hoặc sai phiên bản, hãy mở tìm thủ công. Bạn sẽ thấy mọi kết quả từ mọi nguồn kèm điểm, và lời bạn chọn sẽ bị khóa, nên tính năng tự động khớp không thay nó. Bạn cũng có thể sửa tay lời của bất kỳ bài nào trong Quản lý lời.

### Có lưu lời thành tệp .lrc được không?
Lời vốn đã được lưu như vậy. Mỗi bài có lời đều có một tệp `.lrc` với thời gian theo dòng, cùng `.tr.lrc` cho bản dịch và `.roma.lrc` cho phát âm khi có. Thời gian theo từng chữ được lưu riêng, mặc định ở dạng TTML. Trong Cài đặt, bạn có thể chuyển sang `.yrc` (định dạng YRC của NetEase), LRC nâng cao, QRC hoặc KRC để trình phát khác đọc được, và giữ nhiều định dạng cùng lúc. Các tệp nằm trong `~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/`, và bạn có thể chuyển thư mục này sang chỗ khác trong Cài đặt.

### LyricsX còn được duy trì không, và Lyrimuse khác LyricsX hay Lyric Fever ở điểm nào?
Bản phát hành cuối cùng của LyricsX là v1.6.3, vào tháng 4 năm 2022. LyricsX chạy trên macOS 10.11 trở lên và hoạt động với Apple Music, Spotify và vài trình phát cũ. Lyric Fever tập trung vào Spotify và Apple Music và cần macOS 15. Lyrimuse cần macOS 14 và bổ sung QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead và LX Music, các trình phát trong trình duyệt, phát âm theo từng dòng (pinyin / Jyutping tiếng Quảng Đông / Tâi-lô tiếng Mân Nam / phát âm tiếng Nhật và tiếng Hàn) cùng phát âm cho 18 ngôn ngữ khác như tiếng Nga và tiếng Thái, và scrobble lên Last.fm / ListenBrainz kèm thống kê nghe nhạc của riêng bạn. Bảng so sánh chi tiết có trên [trang so sánh](docs/lyrics-apps-comparison.md).

## Khắc phục sự cố

Nếu lời không hiện, mở **Nguồn lời bài hát** trong Cài đặt và bấm **Kiểm tra** để xem nguồn nào không kết nối được. Nếu vẫn chưa ổn, dùng **Xuất chẩn đoán** và đính kèm tệp vào một [issue](https://github.com/Yudaotor/lyrimuse/issues); tệp đã gồm toàn bộ kết quả tự kiểm tra của dịch vụ nền.

<details>
<summary>Tự kiểm tra bằng dòng lệnh</summary>

Cùng phép kiểm tra đó, chạy từ Terminal:

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

Thêm `-local-only` để không dùng mạng, hoặc `-json` để xuất ra JSON.

</details>

## Phản hồi

- **Sự cố và ý tưởng**: trong ứng dụng, mở Cài đặt › Giới thiệu › **Báo cáo sự cố**, hoặc bấm chuột phải vào biểu tượng trên thanh menu rồi chọn **Trợ giúp › Báo cáo sự cố…**. Thao tác này mở một issue mới trên GitHub, điền sẵn phiên bản, macOS và trình phát hiện tại của bạn; chọn loại báo cáo: lỗi, thiếu hoặc sai lời, yêu cầu hỗ trợ trình phát, hoặc yêu cầu tính năng.
- **Sai lời cho một bài**: mở **Tìm lời bài hát** cho bài đó trong **Quản lý lời** rồi bấm **Không tìm thấy lời đúng? Hãy báo trên GitHub** ở góc dưới bên trái. Thông tin bài hát, nguồn lời đang dùng và các nguồn đã trả về kết quả sẽ được gửi kèm.
- **Câu hỏi**: hỏi trong [mục Q&A](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a) của Discussions.
- **Trò chuyện với người dùng khác**: tham gia [máy chủ Discord](https://discord.gg/N7gVy66Gp3), [nhóm Telegram](https://t.me/lyrimuse) hoặc [nhóm QQ](https://qm.qq.com/q/Nb4TlwfnQy) (791558369, bằng tiếng Trung). Bạn cũng có thể đặt câu hỏi, báo sự cố hoặc đề xuất tính năng ở đó; trên Discord còn có kênh trò chuyện và diễn đàn phản hồi riêng cho tiếng Trung.
- **Không có tài khoản GitHub**: gửi email đến yudaotor@qq.com. Nút phong bì trên hàng **Báo cáo sự cố** trong Cài đặt › Giới thiệu sẽ điền sẵn phiên bản và macOS của bạn; bấm chuột phải vào nút để sao chép địa chỉ.
- **Vấn đề bảo mật**: báo cáo riêng tư theo hướng dẫn trong [SECURITY.md](SECURITY.md), không đăng trong issue công khai.

## Gỡ cài đặt

Nếu cài bằng Homebrew, chỉ cần một lệnh. Lệnh này dừng luôn công cụ lời bài hát chạy nền:

```bash
brew uninstall --cask lyrimuse
```

Muốn xóa cả cài đặt, bộ nhớ đệm lời, nhật ký và thông tin đăng nhập trong Chuỗi khóa thì dùng `brew uninstall --zap --cask lyrimuse` thay cho lệnh trên.

Nếu cài thủ công, **chỉ kéo `Lyrimuse.app` vào Thùng rác là chưa đủ**: công cụ lời bài hát chạy nền vẫn còn đăng ký trong hệ thống. Trước tiên hãy tải script gỡ cài đặt về và xem đang có những gì:

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`: dừng các dịch vụ nền, giữ lại dữ liệu của bạn
- `zsh uninstall.sh --purge`: xóa cả cài đặt, bộ nhớ đệm và nhật ký; script liệt kê trước rồi yêu cầu bạn gõ `yes`

Cuối cùng, kéo `Lyrimuse.app` vào Thùng rác.

## Giấy phép và bản quyền

- **Bản thân Lyrimuse theo giấy phép [GPL-3.0](LICENSE).** Các thành phần mã nguồn mở và dữ liệu từ điển đi kèm trong ứng dụng (media-control, Sparkle, KeyboardShortcuts, cùng từ điển OpenCC, rime-cantonese và taibun) giữ giấy phép riêng của chúng; toàn văn nằm trong [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES), tệp này cũng được đóng gói trong ứng dụng và có thể mở từ **Cài đặt → Giới thiệu → Giấy phép của bên thứ ba**.
- **Lời bài hát, ảnh bìa và siêu dữ liệu bài hát thuộc về chủ sở hữu quyền tương ứng.** Lyrimuse chỉ tra cứu, lưu đệm và hiển thị chúng: những gì các API lời bài hát công khai trả về được lưu trên chính máy Mac của bạn (`~/Library/Application Support/me.yudaotor.lyrimuse/`) để bạn tự xem. Bạn có thể xóa bộ nhớ đệm bất cứ lúc nào từ Quản lý lời hoặc bằng cách xóa thư mục đó. Lời bài hát chỉ rời khỏi máy Mac qua các tính năng bạn tự bật: lượt phát gửi lên ListenBrainz có kèm lời bài hát, chuyển tiếp web gửi lời đang phát đến trang đang phát của riêng bạn, trạng thái Discord có thể hiện câu đang hát, và dịch trực tuyến dự phòng gửi các câu cần dịch tới dịch vụ dịch. Ngoại lệ duy nhất nằm ngay trong việc tìm lời: khi nguồn NetEase đang bật và không thể khớp tên bài bằng cách nào khác, tối đa hai câu trong lời đã tìm được sẽ được gửi đến NetEase làm từ khóa tìm kiếm. Lời từ Megalobiz được lấy qua API công khai của nó, chỉ dành cho mục đích cá nhân, phi thương mại: Lyrimuse chỉ hỏi về bài bạn đang nghe hoặc tự tìm, không bao giờ tải hàng loạt kho lời của nó, và dẫn về trang lời của bài đó trên megalobiz.com từ thông tin bài hát trong cửa sổ lời, lời trên web, Quản lý lời và tìm lời. Lời từ Better Lyrics được đọc từ bộ nhớ đệm công khai của tiện ích trình duyệt mã nguồn mở đó, không dùng khóa API; phần lớn nội dung trong bộ nhớ đệm vốn lấy từ Apple Music. Lời từ [Unison](https://unison.betterlyrics.org/) lấy từ API công khai của họ, không dùng khóa API; ở mọi nơi hiện lời này, Lyrimuse đều ghi “Lyrics from Unison” và người gửi, đồng thời xóa bản lưu trên máy khi Unison gỡ lời. Lời này không được gửi tới ListenBrainz, trang web chuyển tiếp hay Discord.
- **Lyrimuse là dự án mã nguồn mở độc lập.** Lyrimuse không liên kết với, không được chứng thực bởi và không có quan hệ với Apple, Tencent (QQ Music), NetEase (NetEase Cloud Music), Kugou, Kuwo, Douyin (Soda Music), KKBOX, Amazon (Amazon Music), China Mobile (Migu Music), Spotify, Kaset, LX Music, Google (YouTube Music, Google Translate), Microsoft, DeepL, Niutrans, Last.fm, ListenBrainz, MusicBrainz, LRCLIB, LyricFind, Deezer, Naver (VIBE), KT (Genie), SyncPower (PetitLyrics), VNG (Zing MP3), Megalobiz, Better Lyrics, Unison, AMLL hay SponsorBlock. Tên và nhãn hiệu thuộc về chủ sở hữu của chúng và chỉ xuất hiện ở đây để nêu những trình phát, nguồn lời và dịch vụ có liên quan.
- **Đây là mọi thứ rời khỏi máy Mac của bạn.** Mọi yêu cầu gửi ra ngoài đều được ghi vào nhật ký kiểm tra cục bộ — chỉ máy chủ và thao tác, không bao giờ có tham số hay thông tin đăng nhập — và “Xuất chẩn đoán” có kèm nhật ký này. Mở từng mục để xem chi tiết:

<details>
<summary>Tìm lời</summary>

Khi tìm lời, Lyrimuse gửi nghệ sĩ, tên bài và album của bài hát (cùng thời lượng, với các nguồn chấp nhận) đến 18 nguồn lời bài hát nêu trên; nguồn nào bạn tắt trong “Nguồn lời bài hát” sẽ không còn được hỏi lời nữa, còn lời đã lưu trong bộ nhớ đệm vẫn được dùng. Ba nguồn trong số đó, khi đang bật, còn được dùng cho việc khác ngoài lấy lời, và việc này cũng dừng khi bạn tắt chúng. NetEase được hỏi danh sách bài của album chứa bài hát; khi quá ít nguồn trả về lời, nghệ sĩ, album và tên bài còn được dùng để tra tên mà NetEase ghi cho bài hát, và nếu vẫn không tìm thấy mà đã có sẵn văn bản lời, tối đa hai câu trong đó sẽ được gửi đến NetEase làm từ khóa tìm kiếm. QQ Music được hỏi cách viết thông dụng của tên nghệ sĩ (chỉ gửi tên nghệ sĩ), cùng liên kết đến trang của bài trên QQ Music và một ảnh bìa dự phòng (nghệ sĩ và tên bài, sau đó là thông tin chi tiết của bài theo ID QQ Music); khi trình phát không báo nghệ sĩ thì chỉ gửi tên bài. Danh mục Apple Music được hỏi tên gốc của bài, các nghệ sĩ được ghi tên và ngôn ngữ trình bày, theo ISRC của bài hoặc ID bài hát Apple Music; các yêu cầu này ẩn danh và không cần kết nối tài khoản. MusicBrainz và iTunes Search API không phải là nguồn lời bài hát và không có công tắc. MusicBrainz được tra theo tên nghệ sĩ: một lần để tìm tên tiếng Trung cho mỗi nghệ sĩ mới có tên không chứa chữ Hán, và tra thêm các cách viết khác đã đăng ký của nghệ sĩ khi việc tìm lời chưa đủ kết quả (tính năng “Khớp thông minh” của Last.fm cũng làm vậy khi không tìm thấy mục chính thức của bài hát trong danh mục của Last.fm, và khi đó còn gửi nghệ sĩ và tên bài đến iTunes Search API, và nếu tên nghệ sĩ viết bằng tiếng Trung, tiếng Nhật hoặc tiếng Hàn thì gửi cả đến tìm kiếm của YouTube Music, để tìm tên nghệ sĩ được ghi bằng tiếng Anh); khi đã kết nối Last.fm, các bảng xếp hạng còn tra cứu nghệ sĩ của chúng tại đó theo MusicBrainz ID để lấy quốc gia/khu vực và liên kết, và tra album theo MusicBrainz ID của nghệ sĩ cùng tên album để lấy liên kết Spotify của album. Khi đã tìm thấy album, trang nhúng Spotify công khai của album (open.spotify.com) được yêu cầu theo ID album Spotify đó để lấy liên kết Spotify cho các bài trong bảng xếp hạng, không cần đăng nhập; việc này cũng chỉ diễn ra khi đã kết nối Last.fm.

</details>

<details>
<summary>Ảnh bìa, tiểu sử nghệ sĩ và thông tin bài hát</summary>

Lyrimuse cũng đối chiếu ở chế độ nền các bài trong bộ nhớ đệm để nhận ra các phiên bản và cách viết khác nhau của cùng một bài: theo ISRC với MusicBrainz, theo ID bài hát Apple Music với danh mục Apple Music, và theo ID bài hát NetEase với NetEase. Chỉ các ID này được gửi đi, và việc này vẫn diễn ra khi các nguồn lời bài hát đang tắt. iTunes Search API nhận nghệ sĩ, tên bài và album (hoặc ID bài hát hay ID album Apple Music khi đã biết): một lần cho mỗi bài mới để lấy ảnh bìa và liên kết Apple Music, để bổ sung album khi trình phát không báo, và khi việc tìm lời chưa đủ kết quả thì để kiểm tra các nghệ sĩ được ghi tên và tên gốc của bài ở một vài cửa hàng khu vực; ảnh bìa của ứng dụng và trang khi không phát cũng gửi nghệ sĩ + tên bài đến đó. Với Kaset hoặc Pear Desktop, ảnh bìa mà trình phát báo được tải về từ máy chủ hình ảnh của YouTube Music (googleusercontent.com), và mỗi ID video mới mà Kaset phát được gửi đến YouTube Music một lần để kiểm tra xem đó có phải là một tập podcast không (những tập này không được coi là bài hát). Với Aeri, ID video mà Lyrimuse xác định được cũng được kiểm tra theo cách đó, và khi bật kết nối Stream Deck của Aeri, Lyrimuse chỉ giao tiếp với cổng riêng của Aeri trên máy Mac này. Khi bật Open API của LX Music, Lyrimuse chỉ giao tiếp với cổng riêng của LX Music trên máy Mac này, và khi hệ thống không có ảnh bìa cho bài hát, Lyrimuse tải ảnh bìa mà LX Music chỉ đến, một lần. Giới thiệu album và tiểu sử nghệ sĩ yêu cầu trang Apple Music công khai của album và nghệ sĩ theo Apple Music ID — không dùng tài khoản Apple nào; khi giao diện bằng tiếng Trung và Apple Music không có tiểu sử nghệ sĩ hay giới thiệu album, NetEase Cloud Music ID của bài hát được dùng để tra các nghệ sĩ được ghi tên và album của bài, rồi lấy phần giới thiệu nghệ sĩ hoặc album đó của NetEase theo ID, cũng không cần đăng nhập. Với giao diện tiếng Trung, giới thiệu bài hát cũng yêu cầu thông tin chi tiết của bài từ QQ Music theo ID bài hát QQ Music, cũng không cần đăng nhập. Khi QQ Music đang phát, thông tin chi tiết đó được yêu cầu một lần cho mỗi bài ở mọi ngôn ngữ giao diện, để phân biệt sách nói và các chương trình nói khác với bài hát (phụ đề của chúng vẫn hiện, nhưng chúng không được scrobble hay hiển thị như một bài hát). Ngày sinh hoặc ngày thành lập và thể loại của nghệ sĩ được yêu cầu từ danh mục Apple Music theo ID nghệ sĩ, một cách ẩn danh. Phần giới thiệu nghệ sĩ và album của NetEase, giới thiệu bài hát của QQ Music và yêu cầu này gửi đến danh mục Apple Music sẽ không được thực hiện khi nguồn lời bài hát tương ứng đang tắt; nội dung đã lấy trước đó vẫn hiển thị. Khi Apple Music không có ảnh bìa động cho album, ID album QQ Music của album được gửi đến QQ Music để kiểm tra ảnh bìa động; nếu có, địa chỉ video được yêu cầu theo ID video QQ Music trong lúc Cửa sổ lời đang mở, và video được tải từ máy chủ video của QQ Music (tencentmusic.com), không cần đăng nhập. Nếu QQ Music cũng không có, NetEase Cloud Music ID của bài hát được gửi đến NetEase để kiểm tra, dưới danh tính khách ẩn danh mà NetEase cấp cho khách truy cập không có tài khoản; video lấy từ máy chủ video của NetEase (126.net). Khi Kugou đang phát, nghệ sĩ và tên bài được gửi đến tìm kiếm web của Kugou một lần để tìm trang web của bài hát, không cần đăng nhập. Khi Kuwo Music đang phát nội dung mà nó báo không kèm album, nghệ sĩ và tên bài được gửi đến tìm kiếm của Kuwo, rồi ID album tìm được ở đó được gửi đến Kuwo một lần để hỏi thông tin của album đó, nhằm nhận ra nội dung nói như truyện kể và sách nói (chúng không được scrobble hay xem như bài hát), không cần đăng nhập. Khi Bodian Music đang phát, ID trên Kuwo của album chứa bài hát được gửi đến Kuwo một lần cho mỗi album với cùng mục đích, cũng không cần đăng nhập. Nền Spotify Canvas của Cửa sổ lời chỉ đọc bộ nhớ đệm mà Spotify lưu trên máy Mac và không yêu cầu gì từ Spotify; video tìm thấy ở đó được tải một lần từ CDN của Spotify (canvaz.scdn.co), chỉ gửi địa chỉ của video. Giới thiệu album và tiểu sử nghệ sĩ cũng có thể tìm album trên YouTube Music theo tên nghệ sĩ và tên album (bài phát trong Kaset hoặc YouTube Music trên web dùng ID album và ID nghệ sĩ mà trình phát báo) và lấy mô tả Wikipedia trên trang album và trang nghệ sĩ; với bài phát trong Soda Music, trang chia sẻ công khai của album và nghệ sĩ được yêu cầu theo các ID mà Soda Music báo. Cả hai đều không cần tài khoản. Với giao diện tiếng Trung, đối với bài phát trong Bodian Music và bài mà LX Music phát từ Kuwo, Kuwo ID của bài được gửi đến Kuwo để tra ID album và ID nghệ sĩ, rồi phần giới thiệu album và nghệ sĩ được yêu cầu theo các ID đó, cũng không cần đăng nhập. Với bài phát trong Kugou Music, công cụ lời bài hát hỏi Kugou một lần xem tệp đang phát thuộc album nào; với giao diện tiếng Trung, phần giới thiệu album của Kugou sau đó được yêu cầu theo ID album đó và phần giới thiệu nghệ sĩ theo ID của nghệ sĩ album, cũng không cần đăng nhập.

</details>

<details>
<summary>Dịch</summary>

Dịch máy dự phòng (mặc định tắt, và chỉ dùng khi không có bản dịch trên thiết bị của Apple) gửi **chính văn bản lời bài hát**, theo từng đoạn, đến điểm cuối dịch trên web của Google trước, và phần nào vẫn chưa dịch được thì gửi đến MyMemory; yêu cầu gửi MyMemory mang một tham số e-mail được tạo ngẫu nhiên — không bao giờ là e-mail của bạn. Mô hình dịch Bergamot (tính năng mặc định tắt) được tải về từ máy chủ của Mozilla, nơi thấy được địa chỉ IP và ngôn ngữ bạn chọn. Đó là thứ tự mặc định: trong “Nguồn dịch”, bạn có thể đổi thứ tự và bật hoặc tắt từng nguồn; khi tắt hết các nguồn trực tuyến, lời bài hát không được gửi đi để dịch. Microsoft Translator, DeepL và Niutrans cũng nằm trong danh sách này, mặc định tắt; nếu bạn bật một dịch vụ, lời cũng được gửi đến đó khi tới lượt, cùng với khóa API bạn đã nhập; khóa được lưu trong chuỗi khóa macOS. Google Dịch trong cùng danh sách cũng nhận khóa API Google Cloud Translation của riêng bạn: khi đã nhập, tới lượt Google thì lời và khóa được gửi trước đến Cloud Translation API (translation.googleapis.com), chỉ khi khóa bị từ chối hoặc không kết nối được mới gửi đến điểm cuối dịch trên web của Google; khóa này cũng được lưu trong chuỗi khóa. Hàng Mô hình AI (cũng tắt theo mặc định) gửi lời bài hát, kèm khóa API nếu bạn đã nhập, đến địa chỉ tương thích OpenAI mà bạn điền, chẳng hạn OpenAI, Gemini, Claude, DeepSeek, OpenRouter hay Groq; nếu bạn trỏ đến mô hình chạy ngay trên máy Mac này (Ollama, LM Studio), lời bài hát không rời khỏi máy. Khóa này cũng được lưu trong chuỗi khóa.

</details>

<details>
<summary>Phân đoạn video âm nhạc, phân giải tên miền và kiểm tra cập nhật</summary>

Khi một video âm nhạc phát trong YouTube Music, bốn ký tự đầu tiên của mã băm SHA-256 của ID video được gửi đến SponsorBlock để tìm các đoạn không phải nhạc của video, giúp lời khớp với hình; từ đó SponsorBlock không thể biết đó là video nào. Khi DNS của hệ thống không phân giải được tên miền của một nguồn lời, tên miền đó được phân giải bằng DNS-over-HTTPS qua Cloudflare (1.1.1.1) và Google (8.8.8.8). Trang Giới thiệu hỏi GitHub API số sao tối đa sáu giờ một lần, và nếu bạn chọn nhận bản cập nhật beta, hỏi danh sách bản phát hành tối đa mỗi giờ một lần; việc kiểm tra bản cập nhật tải appcast và bản cập nhật từ GitHub Releases hoặc từ máy chủ nhân bản của tác giả tại dl.yudaotor.me (Cập nhật phần mềm › Nguồn cập nhật; ở chế độ Tự động, Trung Quốc đại lục thử máy chủ nhân bản trước) và không gửi hồ sơ hệ thống. Khi Last.fm được kết nối bằng API Key tích hợp và khóa đó có Pro, trang Last.fm đọc một tệp nhỏ từ cùng máy chủ nhân bản tối đa sáu giờ một lần để hiển thị ngày hết hạn Pro; yêu cầu này không mang thông tin gì về bạn.

</details>

<details>
<summary>Dữ liệu sử dụng ẩn danh</summary>

“Gửi dữ liệu sử dụng ẩn danh” được bật theo mặc định (Cài đặt › Giới thiệu › Chẩn đoán & dữ liệu; màn hình chào mừng ở lần mở đầu tiên có cùng công tắc này). Tối đa mỗi ngày một lần, tùy chọn này gửi đến máy chủ riêng của tác giả (telemetry.yudaotor.me, một Cloudflare Worker) một ID cài đặt ngẫu nhiên được tạo trên máy Mac, Lyrimuse là bản cài mới hay được nâng cấp từ phiên bản cũ, phiên bản Lyrimuse và macOS, chip, mã định danh kiểu máy Mac (như `Mac17,3`) và, nếu màn hình tích hợp có tai thỏ, kích thước tai thỏ, màn hình có hỗ trợ cảm ứng không, cùng lớp, vị trí và kích thước của các cửa sổ hệ thống gần tai thỏ nằm trên cửa sổ thường (chỉ nêu tên tiến trình của chính Apple), ngôn ngữ giao diện và ngôn ngữ hệ thống, khu vực đặt trong cài đặt macOS, những tính năng đang bật (cách hiển thị lời, trình phát đã chọn, những nguồn lời tích hợp nào đang tắt, đang chọn thuật toán khớp nào, công tắc bản dịch và phát âm, Lyrimuse có hiển thị trong Dock, mở khi đăng nhập và nhận bản cập nhật beta hay không, các tài khoản như Last.fm đã kết nối hay chưa, những trình phát và trình duyệt bên thứ ba bạn tin cậy (chỉ bundle ID), những trình phát web bạn đã ghép đôi, Lyrimuse được cài bằng Homebrew hay tải trực tiếp, thời gian theo từng chữ được lưu ở những định dạng nào (TTML, YRC…), tên các cài đặt bạn đã đổi khỏi mặc định (không gửi giá trị), tùy chọn đang chọn ở các cài đặt chọn một trong nhiều tùy chọn như kiểu biểu tượng thanh menu, chiều rộng, độ rộng khi mở rộng và cỡ chữ của Lời trên Notch nằm trong khoảng nào, những quyền mà trình phát đã chọn còn thiếu), tình trạng cập nhật phần mềm (có bật tự động kiểm tra và tự động tải về và cài đặt không, bản cập nhật đã tải về chờ bao lâu rồi, kết quả lần kiểm tra cập nhật gần nhất, lần kiểm tra và lần tải về gần nhất đã dùng nguồn cập nhật nào và đang chọn nguồn nào, Lyrimuse chạy từ thư mục Ứng dụng, ảnh đĩa, bản sao bị macOS chuyển sang vị trí tạm hay chỗ khác (không gửi đường dẫn), và đã chạy được bao lâu), những trình phát đã phát nhạc trong các ngày trước, số lần ứng dụng bị treo (với vài lần đầu mỗi ngày, kèm thời gian treo, bao lâu sau khi mở ứng dụng hoặc đánh thức máy, trình phát dùng gần nhất, những cửa sổ Lyrimuse đang mở, trang Cài đặt đang hiển thị và số lần trang đó được dàn bố cục trong lúc treo nếu Cài đặt đang mở, trạng thái nhiệt và áp lực bộ nhớ của hệ thống, số trang bộ nhớ Lyrimuse phải đọc lại từ ổ đĩa trong lúc đó, lượng bộ nhớ Lyrimuse đang dùng lúc đó (theo khoảng), thời gian CPU luồng chính đã dùng trong lúc treo, luồng đó đang chờ điều gì hay chờ đến lượt dùng bộ xử lý và ở mức ưu tiên nào, phép kiểm tra treo của chính Lyrimuse chạy trễ bao lâu, đó có phải lần treo thử được cố ý gây ra từ liên kết gỡ lỗi không, màn hình có đang khóa hoặc tắt không, máy đã mở khóa được bao lâu, macOS có hạ mức ưu tiên của Lyrimuse không và ngăn xếp lệnh gọi của luồng chính: tên hàm hệ thống và độ lệch mã trong Lyrimuse, kèm mã bản dựng của chương trình đang chạy; với lần treo không tự hết, thêm ngăn xếp lời gọi của tối đa bốn luồng khác theo cùng dạng, kèm tên luồng hoặc hàng đợi), trong đó bao nhiêu lần xảy ra khi màn hình khóa hoặc bị hạ mức ưu tiên, số lần macOS cắt ngang vòng tính bố cục không dứt của một cửa sổ Lyrimuse (cửa sổ nào, tên lớp và bước bố cục) và số lần bạn mở cửa sổ lời, tự chọn lời, chỉnh thời gian, chia sẻ thẻ lời, ghi lời vào tệp bài hát hoặc mở rộng Lời trên Notch (và bao nhiêu lần trong đó bằng ngón tay), cùng số bài đã phát có lời đồng bộ theo từng chữ, theo dòng hay chỉ có văn bản, là nhạc không lời hay không tìm thấy lời (và trong số không tìm thấy, bao nhiêu bài vì không nguồn lời nào phản hồi, vì có nguồn có bài hát nhưng không có lời, hay vì không nguồn nào có bài hát), lời theo từng chữ, theo dòng hay chỉ có văn bản đến từ nguồn lời nào, lời theo từng chữ và theo dòng được đọc từ máy Mac hay lấy từ mạng, và trong số bài có lời thì mỗi ngôn ngữ có bao nhiêu bài (xét theo lời); khi Lyrimuse hoặc công cụ lời bài hát gặp sự cố, tùy chọn này cũng gửi bản tóm tắt sự cố (loại ngoại lệ và tín hiệu, lý do macOS đưa ra khi kết thúc tiến trình (đã bỏ đường dẫn; có thể chứa vị trí và kích thước cửa sổ), ngày xảy ra, tên hàm trên ngăn xếp đã bỏ đường dẫn, mã bản dựng của chương trình gặp sự cố, những loại cửa sổ Lyrimuse đang mở, trang Cài đặt đang hiển thị nếu Cài đặt đang mở, và đó có phải sự cố thử được cố ý gây ra từ liên kết gỡ lỗi không). Cùng với hoạt động của những ngày trước, tùy chọn này còn gửi lượng bộ nhớ cao nhất mà Lyrimuse và công cụ lời bài hát dùng mỗi ngày, lượng bộ nhớ thường dùng trong ngày, thời gian CPU mỗi bên dùng cho mỗi giờ chạy, và thời gian cửa sổ lời cùng cửa sổ Cài đặt hiển thị trên màn hình mỗi ngày, chỉ theo khoảng (chẳng hạn 200–400 MB), không bao giờ là con số chính xác. Tùy chọn này cũng gửi, theo từng trình phát và chỉ theo khoảng, độ lệch thời gian của lời bài hát: bao nhiêu bài đã hiện lời có mốc thời gian trong trình phát đó, và với độ lệch cuối cùng của mỗi bài thì đó là chỉnh tay trong ngày, giữ từ lần hiệu chỉnh trước hay dành cho một đài radio, nó làm lời hiện sớm hơn hay muộn hơn và lớn cỡ nào (dưới 0,3 giây, 0,3–1 giây, 1–3 giây, từ 3 giây trở lên), cùng khoảng của độ lệch thời gian mà Cài đặt áp dụng cho trình phát đó. Tùy chọn này cũng đếm theo ngày kết quả của việc ghi lời vào tệp bài hát, tách riêng “Tự động ghi vào tệp bài hát” và “Ghi vào tệp bài hát…”: bao nhiêu lần ghi thành công, bao nhiêu lần thay lời do ứng dụng khác ghi, và bao nhiêu lần bị bỏ qua hoặc thất bại; lý do chỉ gửi theo loại (ví dụ tệp nằm trên bộ nhớ đám mây hoặc định dạng không được hỗ trợ), kèm phần mở rộng của tệp (ví dụ M4P) khi không ghi được vào định dạng hoặc thẻ của tệp, và không bao giờ gửi tên tệp hay đường dẫn. Vào ngày Lyrimuse vừa được cài mới (không phải sau khi cập nhật), tùy chọn này còn gửi một bản tóm tắt ngày hôm đó, chỉ một lần: hướng dẫn thiết lập đi đến bước nào và đã hoàn tất chưa, có phát hiện trình phát không, có phát bài nào không, có hiện lời không, có mở cửa sổ lời không, đã phát bao nhiêu bài và bao nhiêu bài trong đó không tìm thấy lời (chỉ theo khoảng), và từng quyền mà hướng dẫn yêu cầu đã được cấp, bị từ chối, đã hỏi nhưng chưa có câu trả lời hay bị bỏ qua. Tùy chọn này không bao giờ gửi tên bài hát, nghệ sĩ, album, đường dẫn cục bộ, tên tài khoản hay thông tin đăng nhập; máy chủ không lưu địa chỉ IP, chỉ lưu quốc gia hoặc khu vực mà Cloudflare suy ra từ địa chỉ đó. Tắt đi thì không có gì được gửi.

</details>

<details>
<summary>Tài khoản bạn kết nối: Last.fm, ListenBrainz, Discord</summary>

Ngoài ra, chỉ có các dịch vụ do bạn tự kết nối: Last.fm, ListenBrainz, các nền tảng thông báo đẩy, trạm chuyển tiếp web tùy chọn (trang 10 nghệ sĩ hàng đầu của trạm này tra ảnh đại diện nghệ sĩ trên Deezer). Khi bật “Hiện trên Discord” trong cài đặt Discord, tên bài, nghệ sĩ, album, tên trình phát, tiến trình phát, URL ảnh bìa và liên kết đến bài hát và nghệ sĩ (cùng dòng lời đang hát và liên kết của các nút, nếu bạn bật) được chuyển cho ứng dụng Discord trên máy Mac, ứng dụng này hiển thị chúng trên hồ sơ của bạn; ảnh bìa là ảnh do chính trình phát cung cấp, ảnh đã có trên trạm chuyển tiếp web của bạn, hoặc cùng ảnh đó trên NetEase Cloud Music, QQ Music hay Apple Music (khi công cụ lời bài hát chuyển sang ảnh bìa riêng của trình phát, nó tải ảnh thu nhỏ của ảnh đó một lần để kiểm tra xem có khớp không) khi có thể; nếu không, ảnh bìa được tra trên iTunes theo ID bài hát hoặc ID album Apple Music (hoặc theo nghệ sĩ + tên bài), và với video không có ảnh nào khác, URL ảnh thu nhỏ YouTube của video được dùng. Với Apple Music, việc tra theo ID bài hát vẫn chạy cả khi trạm chuyển tiếp đã có ảnh bìa, để lấy trang của nghệ sĩ. Sau khi kết nối, ảnh đại diện Discord hiện trong Cài đặt (và trang trí ảnh đại diện của bạn, nếu có, cho phần xem trước) được tải từ máy chủ hình ảnh của Discord (cdn.discordapp.com), và trong lúc trang Discord trong Cài đặt đang mở, phần xem trước tải ảnh bìa từ URL trong trạng thái của bạn để vẽ.

</details>

<details>
<summary>Thay ảnh bìa nét hơn khi ảnh của trình phát quá nhỏ</summary>

Khi ảnh bìa của chính trình phát nhỏ, công cụ lời bài hát tải ảnh thu nhỏ của ảnh bìa tương ứng trên NetEase Cloud Music, QQ Music hoặc Apple Music, của ảnh bìa mà chính trình phát lưu (gồm máy chủ hình ảnh của KKBOX và Amazon Music, cùng máy chủ hình ảnh của Kuwo và Migu đứng sau ảnh bìa của LX Music và Bodian Music), và của các ảnh bìa đi kèm kết quả từ nguồn lời (như máy chủ hình ảnh của Kugou, Soda Music và Deezer), để kiểm tra xem có phải cùng một ảnh không; khi URL ảnh bìa không ghi kích thước, công cụ còn tải phần đầu của ảnh để đọc kích thước. Chỉ URL ảnh được gửi đi.

</details>

<details>
<summary>Lời trên web và Đầu ra OBS</summary>

Khi bật “Lời trên web” hoặc “Đầu ra OBS” (cả hai mặc định tắt), Lyrimuse phục vụ một trang trên máy Mac này (cổng 3939 và 3940 trừ khi bạn đổi); chỉ máy Mac này mở được trang cho đến khi bạn bật “Cho phép truy cập mạng cục bộ”, sau đó các thiết bị trong mạng của bạn có liên kết (liên kết chứa một khóa ngẫu nhiên) có thể xem lời hiện tại, ảnh bìa và tiến trình, và khi bật “Cho phép điều khiển từ xa”, có thể điều khiển phát. Lyrimuse không tự gửi gì đi đâu cả.

</details>

<details>
<summary>Nguồn lời bài hát tùy chỉnh</summary>

Khi bạn đã thêm và bật nguồn lời bài hát tùy chỉnh (trong Thử nghiệm; mặc định không có nguồn nào), mỗi tập lệnh bạn đã thêm sẽ nhận được tên bài, nghệ sĩ, album và thời lượng của bài hát đang được tìm lời, mã ISRC của bài nếu đã biết, cùng với ngôn ngữ giao diện, ngôn ngữ dịch bạn chọn và ngôn ngữ của bài hát nếu đã biết; tập lệnh chỉ gửi được yêu cầu đến các máy chủ mà nó khai báo, và gửi những gì là do tập lệnh quyết định. Tập lệnh cũng có thể khai báo rằng nó muốn nhận ID bài hát: dòng “ID bài hát” hiển thị trước khi thêm cho biết nó cần những loại nào, và sau khi bạn xác nhận, Lyrimuse cũng chuyển cho tập lệnh các ID tương ứng do trình phát cung cấp khi tìm lời cho bài đang phát hoặc các bài xếp sau nó. Có mười loại: ID của bài trong danh mục Apple Music, ID bài hát Spotify, ID video YouTube, mã ASIN của Amazon Music và ID bài hát trên NetEase, QQ Music, Soda Music, Kugou, Kuwo và KKBOX. Tập lệnh chỉ nhận những loại nó đã khai báo và Lyrimuse biết tại thời điểm đó; các ID này đến từ trình phát và dữ liệu trình phát lưu trên máy Mac của bạn, và Lyrimuse không gửi yêu cầu nào để tìm chúng. Qua loại ID nhận được, tập lệnh cũng biết bài hát đang được phát trên dịch vụ nào. Mã ISRC cũng có thể cho biết điều đó, vì Lyrimuse chỉ lấy được mã này từ trình phát khi dùng Spotify hoặc Amazon Music. Tập lệnh cũng có thể khai báo rằng nó muốn nhận ID do các nguồn lời bài hát khác tìm được, nêu ở dòng “ID từ nguồn khác”: sau khi bạn xác nhận, trong chính những lượt tìm đó tập lệnh còn nhận được ID bài hát NetEase và QQ Music mà các nguồn tích hợp NetEase và QQ Music tìm được cho bài hát trong lượt tìm ấy. Khi nguồn tương ứng đang tắt hoặc không tìm thấy bài hát thì không có ID nào, và Lyrimuse không gửi thêm yêu cầu nào để lấy chúng. Các lượt tìm khác (tìm lại bằng cách viết khác của tên nghệ sĩ hoặc tên bài, tìm trong nền, tìm kiếm thủ công và nút “Kiểm tra”) vẫn chỉ gửi thông tin bài hát nêu ở trên; nếu không muốn chia sẻ các ID này, bạn đừng thêm tập lệnh có khai báo chúng, hoặc tắt hay xóa nguồn đó. Tập lệnh có thể yêu cầu lấy lại lời cho những bài đang dùng lời của nó, chẳng hạn khi nó bắt đầu cung cấp thêm nội dung: lần tới khi phát một bài như vậy, Lyrimuse hỏi lại tập lệnh lời của bài đó, gửi thông tin bài hát nêu ở trên cùng kết quả tìm kiếm mà tập lệnh đã trả về cho bài đó trước đây. Lời do tập lệnh trả về có thể kèm địa chỉ ảnh bìa trên một trong các máy chủ mà nó khai báo. Lyrimuse tải ảnh từ địa chỉ đó khi chưa tìm được ảnh bìa ở nơi khác và dùng ảnh này, và khi ảnh bìa do trình phát cung cấp có kích thước nhỏ, để kiểm tra xem ảnh của tập lệnh có phải là bản rõ nét hơn của cùng một ảnh không; nếu đúng, Lyrimuse dùng bản đó. Quản lý lời cũng tải ảnh này để hiển thị ảnh bìa bên cạnh kết quả của tập lệnh, ví dụ khi tìm lời bài hát. Mọi lần tải này chỉ kết nối đến các máy chủ mà tập lệnh khai báo, và không lần nào diễn ra khi nguồn đang tắt. Bản thân địa chỉ này không bao giờ được gửi tới ListenBrainz hay Discord, còn chuyển tiếp web hiển thị bản sao mà công cụ đã tải về và tải lên máy chuyển tiếp của bạn. Tập lệnh có thể khai báo các mục cài đặt để bạn điền trong bảng chi tiết của nguồn: Lyrimuse lưu các giá trị dạng văn bản trên máy Mac này mà không mã hóa, và tập lệnh đọc được chúng; thông tin đăng nhập nằm trong chuỗi khóa đăng nhập, mỗi nguồn một mục và mục này bị xóa khi bạn xóa nguồn; Lyrimuse không giao giá trị của chúng cho tập lệnh mà chỉ điền vào tiêu đề của các yêu cầu gửi đến những máy chủ tập lệnh đã khai báo, tại chỗ tập lệnh yêu cầu. Tập lệnh cũng có thể khai báo rằng nó đọc một thư mục: sau khi bạn chọn thư mục, tập lệnh có thể đọc tên (kể cả tên thư mục con), kích thước, thời gian sửa đổi và nội dung của các tệp .lrc, .ttml và .txt trong thư mục đó và trong các thư mục con sâu tối đa hai cấp, và có thể gửi chúng đến các máy chủ nó khai báo; Lyrimuse không cho tập lệnh biết vị trí của thư mục và không giao các tệp khác trong đó. Khi bạn thêm nguồn bằng “Dán URL…”, Lyrimuse tải tập lệnh từ URL https bạn đã nhập; để kiểm tra bản cập nhật, Lyrimuse tải lại một lần nữa từ URL cập nhật mà tập lệnh chỉ định (hoặc từ URL đã dùng khi thêm, nếu tập lệnh không chỉ định): khi bạn bấm “Kiểm tra bản cập nhật” hoặc “Cập nhật…”, và khi “Tự động kiểm tra bản cập nhật” đang bật (mặc định là bật) thì nhiều nhất mỗi ngày một lần cho mỗi nguồn đang bật hoặc bị tự động tắt. Các yêu cầu này chỉ mang số phiên bản của Lyrimuse: không có cookie, tài khoản, thông tin về bài hát hay thiết bị, cũng không có phiên bản của tập lệnh đã cài. Dữ liệu sử dụng ẩn danh không chứa tên, địa chỉ hay máy chủ của các tập lệnh này, và lời bài hát lấy từ chúng chỉ được tính chung dưới một nhãn.

</details>

## Cấu trúc dự án

Kho này là ứng dụng:

- [`lyrimuse/`](lyrimuse) — bản thân ứng dụng (Swift, SwiftUI + AppKit)
- [`lyrimuse-engine/`](lyrimuse-engine) — công cụ chạy nền tìm lời bài hát/ảnh bìa và cung cấp cho ứng dụng (Go); được tự động dựng và đóng gói vào ứng dụng

<details>
<summary>Trang web tùy chọn: hai kho anh em</summary>

Trải nghiệm web tùy chọn nằm ở hai kho anh em, nên bạn có thể fork bất kỳ kho nào mà không động đến ứng dụng:

| Kho | Vai trò |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | Chính trang web “đang phát” để chia sẻ, kèm một mẫu sẵn sàng để fork |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | Trạm chuyển tiếp Cloudflare Worker + huy hiệu README trực tiếp đứng sau trang đó, kèm hướng dẫn thiết lập đầy đủ từ đầu |

```
this repo (app + engine)  ──push──▶  nowplaying-workers (relay)  ◀──read──  nowplaying (web page)
```

</details>

## Lời cảm ơn

Cảm ơn [LyricsX](https://github.com/ddddxxx/LyricsX), dự án đã cho thấy lời bài hát trên màn hình nền máy Mac có thể như thế nào.

<details>
<summary>Các dự án mã nguồn mở và dữ liệu cộng đồng mà Lyrimuse dựa vào</summary>

- [media-control](https://github.com/ungive/media-control) và [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter): đọc nội dung đang phát trên macOS
- [Sparkle](https://github.com/sparkle-project/Sparkle): cập nhật trong ứng dụng
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts): phím tắt toàn cục
- [OpenCC](https://github.com/BYVoid/OpenCC): chuyển đổi tiếng Trung Giản thể / Phồn thể
- [rime-cantonese](https://github.com/rime/rime-cantonese): Jyutping tiếng Quảng Đông
- [taibun](https://github.com/andreihar/taibun) và [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase): Tâi-lô tiếng Mân Nam
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db): lời theo từng chữ do cộng đồng tạo
- [LRCLIB](https://lrclib.net): cơ sở dữ liệu lời đồng bộ mở
- [Better Lyrics](https://better-lyrics.boidu.dev/): bộ nhớ đệm lời bài hát công khai của một tiện ích trình duyệt mã nguồn mở
- [Unison](https://unison.betterlyrics.org/): kho lời mở do cộng đồng xây dựng; dữ liệu được dùng theo Unison Community License 1.0
- [SponsorBlock](https://sponsor.ajay.app): các đoạn không phải nhạc trong video âm nhạc

</details>

Văn bản giấy phép nằm trong [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).
