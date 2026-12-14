# Cách Lyrimuse scrobble lên Last.fm và ListenBrainz

*[English](scrobbling.md) · [简体中文](scrobbling.zh-CN.md) · [日本語](scrobbling.ja.md) · [한국어](scrobbling.ko.md) · [Español](scrobbling.es.md) · [Français](scrobbling.fr.md) · [Deutsch](scrobbling.de.md) · [Italiano](scrobbling.it.md) · [Português (Brasil)](scrobbling.pt-BR.md) · **Tiếng Việt** · [Русский](scrobbling.ru.md) · [Українська](scrobbling.uk.md) · [ไทย](scrobbling.th.md) · [Türkçe](scrobbling.tr.md) · [हिन्दी](scrobbling.hi.md)*

Lyrimuse có thể gửi lượt phát của bạn lên Last.fm, ListenBrainz hoặc cả hai. Một lượt phát có được tính hay không đều theo quy tắc ở §1, và cả hai dịch vụ nhận nó từ cùng một lần đọc trình phát. Mỗi dịch vụ có thời điểm gửi, công tắc cho bài ngắn, danh sách trình phát và chế độ khớp riêng. §2, §4 và §5 chỉ nói về Last.fm; §7 nói về ListenBrainz.

## 1. Khi nào một lượt phát được tính

Một lượt phát được gửi đi khi thỏa **tất cả** các điều kiện sau:

| Quy tắc | Giá trị |
|---|---|
| Phát đủ lâu | một nửa bài hát, tối đa 240 giây; hoặc 240 giây nếu không biết độ dài. Mỗi dịch vụ có thể chờ lâu hơn: xem §1b |
| Bài hát đủ dài | `≥ 30s` (bài hát không rõ độ dài vẫn được tính). Có thể tắt: xem §1a |
| Không phải quảng cáo | Đoạn quảng cáo của Spotify được nhận diện và bỏ qua |

Trạng thái phát được lấy mẫu 5 giây một lần và thời gian đã phát được tính theo đồng hồ thực, nên tạm dừng sẽ ngừng đếm và tua không làm thời gian tăng lên. Nếu hai lần lấy mẫu cách nhau hơn 60 giây (máy chuyển sang chế độ ngủ, hoặc công cụ lời bài hát được khởi động lại), khoảng đó bị bỏ đi chứ không được tính.

Các ngưỡng này khớp với [hướng dẫn scrobble của Last.fm](https://www.last.fm/api/scrobbling).

### 1a. Bài hát dưới 30 giây

Cài đặt → Last.fm → *Quy tắc* → **Scrobble bài ngắn hơn 30 giây** (`scrobble_short_tracks`, mặc định **tắt**). Quy tắc của Last.fm *“The track must be longer than 30 seconds”* (bài hát phải dài hơn 30 giây) là quy tắc phía máy khách: máy chủ không từ chối bài ngắn và không có mã bỏ qua kiểu “quá ngắn”. Mọi trình scrobble phổ biến đều tuân theo quy tắc này, nên theo mặc định Lyrimuse cũng vậy. Khi bật tùy chọn này, bài ngắn được tính sau khi qua quy tắc phát một nửa (bài 20 giây cần 10 giây). Công tắc này chỉ dành cho Last.fm. ListenBrainz có công tắc riêng, **Gửi bài ngắn hơn 30 giây** (§7b), mặc định cũng tắt.

### 1b. Thời điểm Scrobble

Cài đặt → Last.fm → *Quy tắc* → **Thời điểm Scrobble** (`lastfm_scrobble_point`, mặc định **50%**). Một bài hát phải phát đến đâu thì mới được scrobble lên Last.fm:

| Cài đặt | Giá trị | Scrobble khi |
|---|---|---|
| **50%** (mặc định) | `50` | đạt quy tắc của Last.fm ở trên: một nửa bài hát, tối đa 4 phút |
| 75% / 90% | `75` / `90` | đã phát 75% / 90% độ dài bài hát; chỉ tính thời gian thực sự phát, không giới hạn 4 phút |
| Hết bài | `end` | bài hát phát đến hết; tua tới không được tính |

Quy tắc của Last.fm là mức sàn, nên không có cài đặt nào dưới 50%. Cài đặt này chỉ dành cho Last.fm: ListenBrainz có **Thời điểm gửi** riêng với cùng bốn lựa chọn (§7b), còn trạm chuyển tiếp web luôn gửi ở mốc 50%. Bài hát bị bỏ qua trước mốc đã chọn sẽ không gửi gì lên dịch vụ đó: đó là cài đặt đang làm đúng việc của nó, không phải lượt scrobble bị mất. Bài hát không rõ độ dài theo quy tắc mặc định.

*Hết bài* được xét theo vị trí phát cuối cùng ghi nhận được khi chuyển bài: còn dưới 12 giây là hết bài (với bài ngắn là 10% độ dài) thì được tính là đã phát hết, nên hiệu ứng đan xen của trình phát hay chuyển bài liên tục không làm mất lượt scrobble.

## 2. Nội dung được gửi lên Last.fm

`track.scrobble` ghi một mục vĩnh viễn vào lịch sử của bạn; `track.updateNowPlaying` bật chỉ báo “đang nghe” và không lưu gì.

| Trường | `track.scrobble` | `track.updateNowPlaying` |
|---|---|---|
| `artist` | ✅ | ✅ |
| `track` | ✅ | ✅ |
| `timestamp` | ✅ | — |
| `album` | khi không trống | khi không trống |
| `duration` | khi biết | khi biết |

Không có gì khác được gửi tới Last.fm. API của Last.fm cũng nhận `mbid`, `albumArtist`, `trackNumber`, `chosenByUser`, `streamId` và `context` khi scrobble; Lyrimuse không gửi trường nào trong số đó.

## 3. Những gì không bị viết lại

Ở chế độ *Nguyên bản* của cả hai dịch vụ, tên nghệ sĩ, bài hát và album được gửi đúng như trình phát báo. (Chế độ *Thông minh* và *Tùy chỉnh* của cả hai dịch vụ có thể đổi tên: xem §4 và §7c.)
Xử lý duy nhất là dọn ký tự vô hình: khoảng trắng không ngắt và khoảng trắng toàn độ rộng được đổi thành khoảng trắng thường, ký tự độ rộng bằng 0 và BOM bị xóa, nhiều khoảng trắng liên tiếp được gộp thành một, khoảng trắng ở đầu và cuối bị cắt bỏ. Nếu không làm vậy, một khoảng trắng không ngắt vô hình sẽ tạo ra một nghệ sĩ riêng trên Last.fm.

Không có gì nhìn thấy được bị thay đổi: không đổi chữ hoa chữ thường, không đổi giữa chữ Hán phồn thể và giản thể, không bỏ tiêu đề phụ trong ngoặc, không tách tên nhiều nghệ sĩ. `PRINCE` vẫn là `PRINCE`, `無所謂` vẫn là `無所謂`, và `一口 (The Day You Left Me)` giữ nguyên tiêu đề phụ.

Vì sao bản đã cài từ trước vẫn ở *Nguyên bản* và *Thông minh* chỉ nhận mục đã có trong danh mục (§4):

- Lyrimuse từng làm đúng như vậy. Khi kiểm tra một thư viện thật có khoảng 2.500 bài, có khoảng 200 tên nghệ sĩ bị viết lại, trong đó có `USA for Africa` → `Xtc Planet` và `LBI利比` → `Safehse`. Các lượt scrobble đã ghi vào trang nghệ sĩ công khai trên Last.fm thì không thể sửa lại về sau: cơ sở dữ liệu chỉnh sửa đã bị đóng băng.
- Hướng dẫn scrobble của Last.fm nói hai lần: *“Do not use the corrections returned by the now playing service as input for the scrobble request, unless they have been explicitly approved by the user.”* (không dùng các chỉnh sửa do dịch vụ now playing trả về làm đầu vào cho yêu cầu scrobble, trừ khi người dùng đã chấp thuận rõ ràng). Cờ `autocorrect` của Last.fm
  [được ghi là tính năng cũ](https://support.last.fm/t/scrobbles-of-japanese-artists-getting-separated-by-romanization-of-their-name/119906).
- Trong chín trình scrobble mã nguồn mở được khảo sát (Web Scrobbler, Pano Scrobbler, Navidrome, Maloja, rescrobbled, mpdscribble, mpdas, Koito, multi-scrobbler), không trình nào mặc định viết lại tên nghệ sĩ dựa trên tra cứu bên ngoài.

## 4. Chế độ khớp

Phần này nói về Last.fm. ListenBrainz dùng cùng các chế độ, cùng cách tra danh mục và cùng cách viết (§7c).
Cài đặt → Last.fm → *Quy tắc* → **Chế độ khớp**
(`lastfm_match_mode` trong `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-features.json`):

| Chế độ | Giá trị | Tác dụng |
|---|---|---|
| **Thông minh** (mặc định khi cài mới) | `smart` | Tìm mục của bài hát này trong danh mục của Last.fm và gửi nghệ sĩ và tên bài của mục đó (xem bên dưới) |
| Tùy chỉnh | `custom` | Chọn phần nào được phép thay đổi: xem bên dưới |
| **Nguyên bản** (mặc định khi đã cài từ trước) | `raw` | Gửi đúng những gì trình phát báo, không truy cập mạng |

*Tùy chỉnh* thêm hai hàng, mỗi hàng cho một trường:

| Hàng | Tùy chọn | Tác dụng |
|---|---|---|
| **Tên bài** | Khớp | Tên bài có thể được thay bằng cách viết của mục trong danh mục, và ` - Single` / ` - EP` bị bỏ khỏi tên album (`lastfm_match_track`) |
| | Nguyên bản | Tên bài được gửi đúng như được báo |
| **Nghệ sĩ** | Khớp | Nghệ sĩ có thể được thay bằng cách viết của mục trong danh mục (`lastfm_match_artist`) |
| | Chỉ người đầu tiên | Rút phần ghi tên chung về nghệ sĩ đầu tiên (`Khalil Fong & Fiona Sit` → `Khalil Fong`); chỉ xử lý chuỗi, không truy cập mạng (`lastfm_match_first_artist_only`) |
| | Nguyên bản | Nghệ sĩ được gửi đúng như được báo |

Khi chỉ một trong hai hàng chọn *Khớp*, **ứng viên chỉ được chấp nhận nếu trường còn lại đã khớp sẵn**; nếu không, kết quả sẽ là một tổ hợp không có trong danh mục và lại rơi vào một mục ma chỉ có một người nghe: chính bạn.

*Chỉ người đầu tiên* khác với *Khớp*: nó **chỉ áp dụng khi không khớp được gì**. Cách viết đã khớp vốn là mục mà Last.fm nhận ra, cắt bớt sẽ biến nó thành một mục không tồn tại: `Hall & Oates / Maneater` (800 nghìn người nghe) sẽ thành `Hall`. Vì vậy Tên bài hát *Nguyên bản* cùng Nghệ sĩ *Chỉ người đầu tiên* giống hệt từng byte chế độ *Chỉ người đầu tiên* cũ, vẫn không truy cập mạng.

*Nguyên bản* vẫn là mặc định ở mọi nơi đã có sẵn `lyrimuse-features.json`, vì cắt phần ghi tên chung là không thể hoàn tác: Fiona Sit sẽ bị xóa khỏi lịch sử của bạn. Tùy chọn cùng tên của Navidrome (`Lastfm.ScrobbleFirstArtistOnly`) cũng mặc định tắt.

Việc tách tên rất thận trọng: `/` được xử lý riêng với `,` và `&`, nên `K/DA` và `AC/DC` không bị tách thành `K` và `AC`.

### Chế độ Thông minh

Thứ trình phát báo và tên mà danh mục của Last.fm đặt cho cùng một bản thu thường không giống nhau từng ký tự, và gửi nguyên như vậy sẽ khiến lượt phát rơi vào một mục “ma”: không MBID, không album, thời lượng bằng 0, một người nghe: chính bạn. Đo thực tế với 《那个女孩》 của David Tao: trình phát báo `陶喆, 卢广仲 / 那个女孩`, mục mà Last.fm hoàn toàn không có; bản giản thể `陶喆 / 那个女孩` có 126 người nghe; còn mục thật của bài hát là bản phồn thể **`陶喆 / 那個女孩`: 889 người nghe, 4.580 lượt phát, có thời lượng trong danh mục**. Chính `autocorrect` của Last.fm cũng không giúp được: nó không chuyển đổi giữa chữ Hán phồn thể và giản thể.

Vì vậy *Thông minh* tra cứu bài hát trước khi gửi:

1. `track.getInfo` với nội dung như được báo. **Nếu có MBID**, không động vào gì nữa, vĩnh viễn. MBID là tín hiệu mạnh nhất cho thấy bài hát có danh tính thật trong danh mục, và chính nó giữ cho một bản hợp tác được ghi tên đúng (Hall & Oates) không bị chuyển sang trang solo chỉ vì “nhiều người nghe hơn”.
2. Nếu không, ứng viên được thu thập từ **đúng ba nguồn**: nội dung như được báo, nghệ sĩ được ghi tên đầu tiên, và các mục của nghệ sĩ đó có tên bài quy về cùng một khóa
   (`artist.getTopTracks`, vốn đã được sắp xếp theo số người nghe).
3. Trong các ứng viên mà Last.fm thực sự có trong danh mục (có MBID, hoặc ≥ 500 người nghe, hoặc có thời lượng trong danh mục; mục ma không có điều nào trong ba điều này), ứng viên được nghe nhiều nhất sẽ thắng, thời lượng của nó được kiểm tra, và nghệ sĩ cùng tên bài của nó là thứ được gửi đi: quyết định một lần, giữ mãi mãi. Nếu không ứng viên nào đạt, bài hát được gửi như được báo và kiểm tra lại sau 90 ngày.

Chế độ này cố ý **không** dùng `track.search`: phương thức đó tìm theo chuỗi nguyên văn, vừa không tìm ra mục phồn thể, vừa không loại được những bài cùng tên nhưng khác bài như
`张泽熙 / 那个女孩`. Việc quy đổi tên bài chỉ xóa khác biệt về cách viết của cùng một bản thu: phồn thể và giản thể, chữ dị thể, dấu phụ, phần ghi nghệ sĩ góp giọng (`(feat. X)`) và nhãn phát hành lại (`(Remastered 2014)`, `(Bonus Track)`). **Nhãn Live, Remix, acoustic và instrumental luôn được giữ lại**: đó là những bản thu khác. Ứng viên thắng còn phải qua bước kiểm tra thời lượng (bị loại nếu cả hai bên đều biết thời lượng và chênh nhau hơn 8 giây).

Đo trên 240 bài hát thật: 33 bài được viết lại, 162 bài gửi nguyên như cũ, 45 bài không quyết định được. Ví dụ:

| Được báo | Được gửi | Người nghe |
|---|---|---|
| `周杰倫 / 手写的从前` | `周杰倫 / 手寫的從前` | 100 → 4.515 |
| `Wang Leehom / 奇遇的起点` | `王力宏 / 奇遇的起點` | 1 → 144 |
| `SZA & Phoebe Bridgers / Ghost in the Machine` | `SZA / Ghost in the Machine (feat. Phoebe Bridgers)` | 175 → 856.376 |
| `PRINCE / Walk Don't Walk (2023 Remaster)` | `Prince / Walk Don't Walk` | 231 → 16.178 |

Mọi lỗi tra cứu (mạng, giới hạn tần suất, phản hồi sai định dạng, không lấy được danh sách bài hát) đều khiến thẻ được gửi như được báo và không lưu gì vào bộ nhớ đệm, nên một trục trặc nhất thời không bao giờ trở thành quyết định vĩnh viễn. Các quyết định nằm trong
`~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-lastfm-catalog.json` cùng với bằng chứng dẫn đến chúng; xóa tệp này để quyết định lại toàn bộ.

Các khóa cài đặt cũ vẫn được đọc nhưng không còn được ghi, và được chuyển sang khóa mới mà không đổi hành vi:
`lastfm_scrobble_artist_mode` ánh xạ `smart` → Thông minh, `all` → Nguyên bản, và `first` → Tùy chỉnh với Tên bài hát là Nguyên bản và Nghệ sĩ là Chỉ người đầu tiên; giá trị boolean cũ hơn `lastfm_scrobble_first_artist_only=true` tương đương với `first`.

## 5. Khi scrobble lên Last.fm thất bại

Lỗi được phân loại, vì mỗi loại cần cách xử lý khác nhau. “Ghi lại” ở bảng dưới nghĩa là lượt phát được ghi vào nhật ký cục bộ, để về sau **gửi bù** có thể gửi đi; gửi bù được bắt đầu thủ công bằng nút **Gửi bù** bên cạnh số “lượt phát chờ gửi bù” dưới danh sách các lượt phát gần đây.

| Chuyện gì đã xảy ra | Lyrimuse làm gì |
|---|---|
| Yêu cầu chắc chắn chưa từng rời khỏi máy Mac của bạn (DNS, không kết nối được) | Ghi lại; gửi bù có thể gửi nó |
| Máy chủ từ chối vì một lý do cho thấy chắc chắn chưa được lưu (thông tin xác thực sai, giới hạn tần suất) | Ghi lại; gửi bù có thể gửi nó |
| Đã gửi nhưng không rõ kết quả (hết thời gian chờ, mất kết nối, lỗi máy chủ không rõ ràng) | Ghi lại, nhưng gửi bù sẽ **không bao giờ** tự động thử lại |
| Máy chủ đã nhận bài hát và từ chối chính nội dung đó | Không ghi lại; hiển thị lý do thực sự từ máy chủ |

Hàng thứ ba có mặt vì hết thời gian chờ có thể nghĩa là Last.fm đã lưu lượt phát và chỉ có phản hồi xác nhận bị mất. Thử lại sẽ tạo ra một bản trùng phải xóa bằng tay, nên lỗi không rõ ràng không bao giờ được tự động thử lại.

Gửi bù chỉ lùi lại tối đa **13 ngày**. Khi một lượt phát đã được thử gửi, đường gửi theo thời gian thực sẽ không bao giờ gửi lại nó: lượt phát được đánh dấu là đã thử *trước* khi yêu cầu được gửi đi, chứ không phải sau khi thành công, nên dù bị sập giữa chừng cũng không thể gửi trùng lần thứ hai.

## 6. Gộp diễn ra ở đâu

Last.fm nhận đúng những gì trình phát báo, nên một thư viện ghi cùng một người vừa là
`Khalil Fong` vừa là `方大同` sẽ hiện thành hai nghệ sĩ ở đó.

Trong Lyrimuse, số lượt phát, bảng xếp hạng và số “Lượt phát thứ N” gộp chúng lại: nhờ quy đổi phồn thể/giản thể, bí danh theo tên phiên âm Latin, loại bỏ nhãn thừa của danh mục
(`(Remastered 2014)`, `(feat. …)`, `(Explicit)`) và bảng bí danh riêng cho từng nghệ sĩ. Việc gộp được làm cục bộ chứ không làm trước khi gửi, vì gộp sai ở máy chỉ cần làm mới là hoàn tác được, còn scrobble sai là một chỉnh sửa vĩnh viễn trên trang công khai.

## 7. ListenBrainz

Cài đặt → Dịch vụ liên kết → ListenBrainz. Bạn kết nối bằng cách dán token người dùng; Lyrimuse kiểm tra token với ListenBrainz trước khi lưu. Một lượt phát có được tính hay không theo §1. Các cài đặt dưới đây chỉ dành cho ListenBrainz, đổi chúng không ảnh hưởng đến Last.fm.

### 7a. Nội dung được gửi

Một lượt phát đã xong được gửi dưới dạng lượt nghe `single` kèm thời điểm `listened_at`. `playing_now` chỉ hiện dòng “đang phát” trên hồ sơ của bạn và không lưu gì.

| Trường | Khi nào |
|---|---|
| `artist_name`, `track_name` | luôn luôn |
| `release_name` | khi trình phát báo album, hoặc tìm thấy album trong danh mục Apple Music |
| `duration_ms` | khi biết |
| `media_player`, `submission_client`, `submission_client_version`, `source` | luôn luôn; `source` là `mac`, hoặc `iphone` với lượt phát chép từ iPhone |
| `isrc` | khi trình phát báo ISRC hoặc ISRC đã được kiểm tra |
| `recording_mbid` | khi ISRC đó khớp đúng một bản thu trên MusicBrainz, hoặc khi *Thông minh* / *Tùy chỉnh* tìm thấy bản thu (§7c) |
| `artist_mbids`, `release_mbid` | khi *Thông minh* / *Tùy chỉnh* tìm thấy (§7c) |
| `spotify_id`, `origin_url`, `music_service` | chỉ khi lượt phát này diễn ra trên Spotify, trong ứng dụng hoặc trình phát web |
| `lyrics`, `lyrics_tr`, `lyrics_roma`, `lyrics_yrc` | khi có trong bộ nhớ đệm: lời bài hát, bản dịch, phiên âm và thời gian từng từ. Mỗi lượt nghe tối đa 10 KB, nên chúng bị bỏ từ cuối danh sách này cho đến khi vừa |
| `cover_url`, `accent_color`, liên kết tới bài hát (`apple_music_url`, `spotify_url`, v.v.), `cover_source`, `lyrics_source` | khi biết. Ảnh bìa từ nguồn lời tùy chỉnh không bao giờ được gửi, và tên nguồn tùy chỉnh chỉ được gửi là `plugin` |
| `progress_ms`, `progress_ts`, `playback_rate` | vị trí phát, cho thanh tiến trình trực tiếp |

### 7b. Quy tắc

Tất cả nằm trên trang ListenBrainz: công tắc đầu tiên ở trên cùng, dưới tài khoản, phần còn lại ở *Quy tắc*. Các khóa nằm trong `lyrimuse-features.json`.

| Cài đặt | Khóa | Mặc định | Tác dụng |
|---|---|---|---|
| **Gửi lượt nghe lên ListenBrainz** | `listenbrainz_submit` | bật | Tắt: không gửi gì, kể cả “đang phát”, và hàng đợi gửi lại tạm dừng. Mỗi lượt phát đạt thời điểm gửi được ghi vào nhật ký cục bộ thay vào đó; gửi bất cứ lúc nào bằng **Gửi bù lượt nghe trên máy** (§7e), kể cả khi công tắc đang tắt |
| **Thời điểm gửi** | `listenbrainz_scrobble_point` | 50% | 50% / 75% / 90% / Hết bài, xét như §1b |
| **Gửi bài ngắn hơn 30 giây** | `listenbrainz_short_tracks` | tắt | như §1a |
| **Trình phát được gửi** | `listenbrainz_excluded_bundles` | mọi trình phát | Trình phát bị tắt ở đây không gửi gì lên ListenBrainz. Tách riêng với *Trình phát được Scrobble* của Last.fm |
| **Chế độ khớp** | `listenbrainz_write_mode` | Thông minh | xem §7c |

Khi không có token, lượt phát cũng được ghi vào nhật ký cục bộ như lúc tạm dừng gửi.

### 7c. Chế độ khớp

| Chế độ | Giá trị | Tác dụng |
|---|---|---|
| **Thông minh** (mặc định) | `smart` | Nghệ sĩ, tên bài và album theo cùng cách viết với *Thông minh* của Last.fm (§4): nghệ sĩ và tên bài của mục trong danh mục Last.fm, bỏ ` - Single` / ` - EP` khỏi album; vẫn tra cứu khi chưa kết nối Last.fm. Bản thu mà ListenBrainz tìm được cho thẻ gốc thêm `recording_mbid` và `artist_mbids`, thêm `release_mbid` khi tên album khớp; nếu nghệ sĩ hoặc tên bài đã đổi, chỉ thêm khi bản thu cũng khớp với cách viết mới || Tùy chỉnh | `custom` | Đặt riêng *Tên bài* và *Nghệ sĩ*, cùng lựa chọn và kết quả như *Tùy chỉnh* của Last.fm (§4); ID MusicBrainz được thêm như ở Thông minh || Nguyên bản | `raw` | Đúng như trình phát báo, không tra cứu |

Việc tra cứu dùng chính `GET /1/metadata/lookup/` của ListenBrainz, kèm token của bạn và chờ tối đa 3 giây. Kết quả được lưu đệm 7 ngày, hoặc 1 ngày nếu không tìm thấy gì. Hết thời gian, lỗi, không có kết quả, hoặc kết quả có cả nghệ sĩ lẫn tên bài đều khác thẻ: lượt nghe được gửi như trình phát báo. Nếu ISRC đã trỏ tới một bản thu khác, ISRC được ưu tiên. Chế độ được áp dụng lúc thực sự gửi, nên lượt nghe trong hàng đợi và lượt gửi bù dùng chế độ đang chọn vào lúc đó. Lượt nghe đã gửi không bao giờ bị sửa. Bản cài đặt sẵn có cũng mặc định Thông minh.

### 7d. Khi gửi thất bại

| Chuyện gì xảy ra | Chúng tôi làm gì |
|---|---|
| Bài hát vẫn đang phát | Thử lại sau 15 giây, 30 giây, 1 phút, sau đó mỗi 2 phút |
| Bài hát đã hết | Lượt nghe vào hàng đợi gửi lại (`lyrimuse-lb-retry.json`), gửi lại theo thứ tự mỗi 5 phút |
| Hàng đợi quá 1.000 lượt | Lượt cũ nhất chuyển vào kho lưu (`lyrimuse-lb-unsent.jsonl`) và quay lại, mỗi lần 200 lượt, khi hàng đợi trống |
| ListenBrainz từ chối nội dung (400 / 413) | Không thử lại; dữ liệu gốc được giữ trong kho lưu |
| Token bị từ chối (401 / 403) | Lượt nghe chờ trong hàng đợi, có thông báo, và dòng ListenBrainz ở thanh bên chuyển đỏ. Token mới sẽ tiếp tục gửi |
| Bị giới hạn tần suất (429) | Mọi lần gửi chờ một khoảng nghỉ chung: 30 giây, rồi 1, 2, 4 và 8 phút |

Gửi lại là an toàn vì ListenBrainz chỉ giữ một lượt nghe cho mỗi người dùng, thời điểm và tên bài: nếu lượt nghe đã đến nơi và chỉ mất phản hồi, gửi lại cũng không tạo thêm lượt thứ hai. Dòng ở thanh bên chuyển cam khi lượt cũ nhất trong hàng đợi đã chờ 30 phút.

### 7e. Gửi bù lượt nghe trên máy

**Gửi bù lượt nghe trên máy** (ở đầu trang, dưới tài khoản) gửi những lượt phát trong nhật ký cục bộ mà ListenBrainz chưa có: lượt ghi lúc tạm dừng gửi hoặc chưa có token, và lượt ghi vì Last.fm chưa kết nối hoặc scrobble thất bại. Bỏ qua bài thử nghiệm, bài ngắn hơn 30 giây (trừ khi bật *Gửi bài ngắn hơn 30 giây*), lượt phát từ trình phát đã tắt trong *Trình phát được gửi*, và lượt còn trong hàng đợi gửi lại hoặc kho lưu. Trước khi gửi, nó đọc các lượt nghe công khai của bạn trong cùng khoảng thời gian; lượt nghe cùng giây, hoặc cách nhau dưới 10 giây với cùng tên bài hoặc nghệ sĩ, được coi là đã có. Phần còn lại được gửi dưới dạng `import`, tối đa 1.000 lượt mỗi yêu cầu. Viên nhộng dưới tài khoản cho biết có bao nhiêu lượt đang chờ; bấm vào sẽ liệt kê các lượt nghe này kèm khoảng ngày (thời điểm, nghệ sĩ, tên bài, trình phát), và có thể xóa lượt không muốn gửi (chỉ là không gửi lên ListenBrainz nữa). Không gửi gì cho đến khi bạn bấm **Gửi bù** bên cạnh.

**Nhập từ tệp** (trong thẻ *Quy tắc*) làm điều tương tự với lịch sử Last.fm bạn tự xuất ra: chọn tệp JSON hoặc CSV xuất bằng lastfm.ghan.nl hoặc lastfmstats.com (chưa hỗ trợ bản xuất dữ liệu của chính Last.fm). Tệp chỉ được đọc trên máy Mac của bạn. Lyrimuse đọc các lượt nghe công khai của bạn trong khoảng thời gian tệp bao phủ và coi là đã có những lượt khớp theo cùng quy tắc như trên; sau đó dòng này cho biết có bao nhiêu lượt nghe chưa có trên ListenBrainz cùng khoảng ngày, và bạn có thể xem danh sách. Không có gì được gửi cho đến khi bạn bấm **Gửi bù**: chúng được gửi dưới dạng lượt nghe `import`, tối đa 1.000 lượt mỗi yêu cầu; bạn có thể dừng và tiếp tục sau, và lượt nghe đã gửi sẽ không bị gửi lại. Khi tài khoản của bạn đang bật nhập từ Last.fm trên trang web ListenBrainz, dòng này bị vô hiệu hóa, vì các lượt nghe đó sẽ bị ghi hai lần.

### 7f. Xóa một lượt nghe

Trên trang ListenBrainz, nhấp chuột phải vào một lượt nghe gần đây và chọn **Xóa lượt nghe này…**. Lyrimuse gửi `POST /1/delete-listen` kèm thời điểm của lượt nghe và `recording_msid`, dùng token của bạn. ListenBrainz xóa nó vào đầu giờ tiếp theo; Lyrimuse bỏ nó khỏi số đếm của chính mình ngay lập tức. Last.fm không có API công khai để xóa scrobble, nên trang Last.fm không có mục này.

### 7g. Chuyển từ Last.fm sang

ListenBrainz lúc mới kết nối là trống: chỉ có những gì được gửi sau khi kết nối. Nếu trước giờ bạn chỉ dùng Last.fm:

1. Kết nối ListenBrainz. Từ đó mỗi lượt phát được gửi tới cả hai dịch vụ.
2. Xuất lịch sử Last.fm bằng lastfm.ghan.nl hoặc lastfmstats.com dưới dạng JSON hoặc CSV. **Mở trang xuất…** ở dòng *Nhập từ tệp* liệt kê cả hai; đều là công cụ bên thứ ba do cá nhân phát triển. Trên lastfmstats.com, hãy đợi trang tải xong rồi mới tải xuống, nếu không tệp sẽ thiếu.
3. Chọn tệp ở **Nhập từ tệp** rồi bấm **Gửi bù** (§7e). Các lượt nghe đã có trên ListenBrainz sẽ được bỏ qua.

Khi Last.fm đang kết nối và chưa nhập lần nào, mục *Gợi ý* trên trang ListenBrainz sẽ nhắc các bước này; không cần nữa thì ẩn ở đó.

Nếu ListenBrainz có không quá 200 lượt nghe, cùng menu đó còn có **Nhập trên trang ListenBrainz…**: dùng trình nhập Last.fm của chính ListenBrainz, không cần tệp. Trình nhập sẽ tiếp tục lấy mọi scrobble mới trên Last.fm nên mỗi lượt nghe sẽ bị ghi hai lần; vì vậy *Gợi ý* hướng dẫn bạn qua năm bước: tạm dừng gửi lên ListenBrainz (lượt nghe vẫn được ghi trên máy), liên kết Last.fm trên trang và để trống “Start import from”, chờ đến khi hiện “Synced” (dòng đó hiện tiến độ nhập), ngắt kết nối Last.fm trên trang, rồi tiếp tục gửi và gửi bù (§7e). Nếu trang đang nhập từ Last.fm trong khi Lyrimuse vẫn gửi, thông báo trùng lặp có nút **Tạm dừng gửi lên ListenBrainz**.

Khi cả hai tài khoản đều kết nối, **Đồng bộ từ Last.fm** trong thẻ *Quy tắc* thêm các lượt nghe trong 30 ngày gần nhất chỉ có trên Last.fm, theo cùng quy tắc ở §7e; lượt nghe cũ hơn hãy dùng Nhập từ tệp. Tính năng này đọc scrobble trên Last.fm nên cần Last.fm Pro; không có Pro thì dòng này chỉ sang Nhập từ tệp. **Tự động đồng bộ** chạy mỗi giờ một lần, chỉ với các lượt nghe sau khi bật.

Lyrimuse đọc toàn bộ lịch sử nghe qua một bản xuất của ListenBrainz: lần đầu, và xuất lại (tối đa mỗi ngày một lần) khi ListenBrainz có nhiều lượt nghe Lyrimuse chưa thấy, chẳng hạn ngay sau khi nhập. Mỗi lần xuất xong ListenBrainz sẽ gửi email; bạn không cần làm gì. Trong lúc đó, đầu trang hiện “Đang xuất lịch sử nghe”.

## 8. Câu hỏi thường gặp

**Có dùng được Lyrimuse mà không scrobble không?**
Có, đó là mặc định: không có gì được scrobble cho đến khi bạn kết nối Last.fm hoặc ListenBrainz trong Cài đặt. Việc tìm lời bài hát và ảnh bìa là chuyện riêng: việc này gửi tên nghệ sĩ và tên bài tới các nguồn lời bài hát công khai (Netease, QQ, Kugou, LRCLIB, AMLL) dù có kết nối tài khoản hay không. Có thể thu hẹp hoặc tắt các nguồn này trong Cài đặt.

**Vì sao cùng một nghệ sĩ xuất hiện hai lần trên hồ sơ Last.fm của tôi?**
Trình phát của bạn báo hai tên khác nhau, và cả hai đều được gửi đúng như được báo. Lyrimuse gộp chúng trong thống kê của chính nó; muốn gộp trên Last.fm thì phải sửa các lượt scrobble ở đó.

**Có thể làm sạch tên trước khi gửi không?**
Có, nhưng theo danh mục chứ không theo quy tắc bạn tự viết. Trên Last.fm, *Thông minh* (mặc định khi cài mới) gửi nghệ sĩ và tên bài theo cách viết của bài này trong danh mục Last.fm, còn *Tùy chỉnh* cho bạn chọn đổi tên bài, đổi nghệ sĩ hay chỉ gửi nghệ sĩ đầu tiên (§4). Bản đã cài từ trước vẫn ở *Nguyên bản*; đổi trong Cài đặt → Last.fm → *Quy tắc* → **Chế độ khớp**. ListenBrainz có cùng các chế độ và gửi cùng cách viết (§7c). Không có bảng quy tắc thay thế do bạn tự viết.

**Còn lượt phát từ iPhone thì sao?**
Lyrimuse không bao giờ gửi chúng lên Last.fm; chúng đến đó qua tính năng scrobble riêng của Apple. Lyrimuse đọc lại chúng để chúng hiện trong thống kê cùng với lượt phát trên máy Mac. Khi đã kết nối ListenBrainz, Lyrimuse còn chép chúng sang ListenBrainz, với `source` là `iphone`. Cả hai việc này đều cần Last.fm Pro vì phải đọc lại scrobble từ Last.fm; không có Pro thì lượt phát trên iPhone chỉ nằm trên Last.fm.

**Có thể gộp nghệ sĩ trên Last.fm mà không viết lại tên không?**
Không thể qua API. Tham số `mbid` của Last.fm xác định một *bài hát*, không phải một nghệ sĩ, nên không có trường nào để nói “hai tên này là cùng một người” mà vẫn giữ nguyên cả hai tên.

**Nhật ký nghe cục bộ có trùng với các lượt scrobble của tôi không?**
Không. Nhật ký này chỉ ghi một lượt phát khi Last.fm chưa kết nối hoặc scrobble lên Last.fm thất bại, hoặc khi ListenBrainz đang tạm dừng hay chưa kết nối vào lúc lượt phát đạt thời điểm gửi. Những dòng này ở lại trên máy Mac cho đến khi bạn bấm Gửi bù. Khi cả hai dịch vụ đã kết nối và hoạt động bình thường, nhật ký này luôn trống.

---

*Triển khai: [`lyrimuse-engine/lastfm.go`](../lyrimuse-engine/lastfm.go)
(`resolveScrobbleArtist`, `scrobble`, `updateNowPlaying`),
[`lyrimuse-engine/poller.go`](../lyrimuse-engine/poller.go)
(`listenThreshold`, `recordFailedMirror`),
[`lyrimuse-engine/lb.go`](../lyrimuse-engine/lb.go) (`lbMetaWith`, `submit`),
[`lyrimuse-engine/lbwritemode.go`](../lyrimuse-engine/lbwritemode.go) (`applyLBWriteMode`),
[`lyrimuse-engine/lbpending.go`](../lyrimuse-engine/lbpending.go) (`settleLBPending`),
[`lyrimuse-engine/lbretry.go`](../lyrimuse-engine/lbretry.go),
[`lyrimuse-engine/lbbackfill.go`](../lyrimuse-engine/lbbackfill.go).*
