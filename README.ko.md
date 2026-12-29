<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Lyrimuse 아이콘">

# Lyrimuse

**Mac을 위해 새롭게 다시 만든 데스크탑 가사**

[![다운로드](https://img.shields.io/badge/%EB%8B%A4%EC%9A%B4%EB%A1%9C%EB%93%9C-%EC%B5%9C%EC%8B%A0%20%EB%B2%84%EC%A0%84-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-%EB%AA%85%EB%A0%B9%20%ED%95%9C%20%EC%A4%84%EB%A1%9C%20%EC%84%A4%EC%B9%98-555?style=for-the-badge&logo=homebrew&logoColor=white)](#시작하기) [![웹사이트](https://img.shields.io/badge/%EC%9B%B9%EC%82%AC%EC%9D%B4%ED%8A%B8-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/ko/)

**언어 / Language:** [English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md) | **한국어** | [Español](README.es.md) | [Français](README.fr.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português (Brasil)](README.pt-BR.md) | [Tiếng Việt](README.vi.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | [Türkçe](README.tr.md) | [हिन्दी](README.hi.md) | [Bahasa Indonesia](README.id.md)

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

<p align="center">Lyrimuse가 마음에 드셨다면 더 많은 분이 알 수 있도록 <a href="https://github.com/Yudaotor/lyrimuse">스타</a>⭐를 눌러 주십시오</p>

<p align="center"><a href="#기능">기능</a> · <a href="#시작하기">설치</a> · <a href="#faq">FAQ</a> · <a href="#문제-해결">문제 해결</a> · <a href="#제거">제거</a> · <a href="#라이선스-및-저작권">개인정보 및 저작권</a></p>

Lyrimuse는 macOS용 오픈 소스 데스크탑 가사 앱입니다. 메뉴 막대에 상주하며, 노래가 재생되는 동안 가사를 단어 단위로 하이라이트합니다. 다른 윈도우 위에 항상 떠 있는 플로팅 가사, 메뉴 막대, 노치 아래의 다이내믹 아일랜드 스타일 캡슐, Touch Bar, 전체 가사 윈도우 중 원하는 곳에 표시할 수 있습니다. Apple Music, Spotify, Amazon Music, YouTube Music 앱 Kaset을 포함한 31개 플레이어와 브라우저의 웹 플레이어를 지원하고, 18개 가사 소스 중에서 가장 잘 맞는 가사를 골라 주며, 원하면 번역과 로마자 표기도 함께 표시합니다. Last.fm 청취 프로필을 보여 주고 재생 기록을 스크로블하는 기능도 갖추고 있습니다.

**LyricsX를 사용하셨습니까?** LyricsX는 2022년 4월 이후 새 버전이 나오지 않았습니다. Lyrimuse는 LyricsX가 하던 일을 모두 해내면서 꾸준히 업데이트되고 있으며, 중국어권 플레이어, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead, 웹 플레이어 지원도 더했습니다. 자세한 내용은 사실 확인을 거친 [LyricsX 및 Lyric Fever와의 비교](docs/lyrics-apps-comparison.md)를 참고하십시오.

Apple Silicon과 Intel 모두 Homebrew로 **설치**할 수 있습니다. 첫 실행 시 나타나는 Gatekeeper 경고도 함께 해결해 줍니다. 직접 다운로드하려면 [최신 릴리스](https://github.com/Yudaotor/lyrimuse/releases/latest)를 받은 다음 [시작하기](#시작하기)를 참고하십시오.

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.ko.jpg">
  <img src="docs/images/hero-surfaces.ko.jpg" alt="Lyrimuse의 가사 표시 방식: Apple Music 스타일 가사 윈도우, 다이내믹 아일랜드 스타일 캡슐, 단어별 하이라이트가 적용된 플로팅 가사, 메뉴 막대 가사, Touch Bar 가사">
</picture>

<p align="center"><sub>가사를 보여 주는 다섯 가지 방식: 가사 윈도우, 다이내믹 아일랜드 스타일 캡슐, 단어별 하이라이트가 적용된 플로팅 가사, 메뉴 막대, Touch Bar</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Lyrimuse 가사 엔진: 가사 관리자, 모든 후보의 점수를 보여 주는 곡별 매칭 결정 패널">
<p align="center"><sub>가사 관리자, 그리고 노래마다 왜 그 가사가 선택되었는지 모든 후보의 점수와 함께 보여 주는 패널</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Lyrimuse 청취 프로필: Last.fm 통계, 인기 차트, 재생 중이 아닐 때의 청취 개요, 연간 청취 히트맵">
<p align="center"><sub>Last.fm 통계와 차트, 아무것도 재생하지 않을 때 보이는 개요, 그리고 GitHub 스타일의 연간 히트맵</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Lyrimuse 설정: 실시간 미리보기 편집기, 웹 플레이어를 포함한 다중 선택 플레이어 목록, Touch Bar 가사">
<p align="center"><sub>플로팅 가사와 다이내믹 아일랜드는 미리보기를 보면서 조정할 수 있고, 플레이어는 여러 개 고를 수 있으며, Touch Bar에도 가사가 표시됩니다</sub></p>

## 기능

> 각 기능이 설정의 어디에 있는지, 설치 직후 켜져 있는지 꺼져 있는지는 [**기능 목록**](docs/feature-list.ko.md)에서 확인할 수 있습니다.

### 자동으로 찾아 주는 단어별 싱크 가사
- **단어별 하이라이트**가 재생 중인 노래를 그대로 따라갑니다.
- **18개 가사 소스를 대신 검색합니다**: NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB, LyricFind(YouTube Music 경유), Deezer, AMLL(직접 다듬은 단어별 가사 데이터베이스), Soda Music(자체 단어별 타이밍), VIBE와 Genie(둘 다 한국 노래에 강함), PetitLyrics(일본 노래에 강함), Zing MP3(베트남 노래에 강함), Megalobiz(사용자가 맞춘 싱크 가사, 듣는 곡만 검색), Better Lyrics(오픈 소스 브라우저 확장 프로그램의 공개 가사 캐시), Unison(사용자가 함께 만드는 공개 가사 데이터베이스), 그리고 설정에서 계정을 연결하면 Apple Music 가사까지 검색합니다. Apple Music 가사는 구독이 필요하며, 많은 곡에 단어별 타이밍이 있습니다. 직접 검색할 필요가 전혀 없습니다.
- 원문 가사 아래에 **번역과 로마자 표기**를 표시합니다. 소스에 커뮤니티 번역이 있으면 그것을 사용합니다. 없을 때는 설정에서 ‘번역이 없을 때 자동 번역’을 켜면(기본값은 꺼짐) Mac이 Apple의 Translation 프레임워크로 가사를 번역하므로 가사가 컴퓨터 밖으로 나가지 않으며, 그것이 불가능할 때만 온라인 번역기가 대신합니다. 어떤 번역기를 어떤 순서로 쓸지는 ‘번역 소스’에서 정하며, Mac에서 번역하는 Bergamot, 직접 발급받은 API 키로 쓰는 Microsoft, DeepL, Niutrans, Google, 직접 연결한 AI 모델도 추가할 수 있습니다. 번역 대상 언어는 20개입니다. 로마자 표기는 줄 단위로 판단합니다. 일본어 한 줄이 섞인 중국어 노래라면 그 줄에만 읽는 법이 붙고, 나머지 줄 전체에 병음이 붙지는 않습니다. 광둥어 노래에는 단어 단위로 이해하는 Jyutping이 붙습니다. 민난어 노래에는 가사 소스가 주는 민난어 읽는 법이, 없으면 Tâi-lô가 붙습니다. 일본어 노래는 로마자 대신 한자에만 히라가나 후리가나를 달 수도 있어, 노래로 일본어를 공부할 때 편합니다. 러시아어, 태국어, 그리스어, 힌디어 등 18개 언어도 각 언어의 공식 로마자 표기법이나 ISO 표준에 따라 읽는 법을 표시합니다. 후리가나, 병음, Jyutping처럼 글자마다 붙는 읽는 법은 기본적으로 글자 아래에 표시되며, ‘로마자 표기 위치’를 ‘위’로 바꾸면 글자 위에 표시됩니다.
- **듀엣은 가수별로 나눠 표시합니다.** 소스(또는 AMLL 항목)에 어느 줄을 누가 부르는지 표시되어 있으면, 두 목소리를 한 덩어리로 섞지 않고 파트마다 따로 보여 줍니다.
- **가사 윈도우의 Apple Music다운 디테일**: 배경 보컬은 메인 줄 아래에 따로 표시되고, 겹치는 듀엣 줄은 둘 다 끝날 때까지 함께 빛나며, 길게 끄는 영어 단어는 Apple Music처럼 부풀어 오르며 빛납니다.
- 가사를 **간체 또는 번체 중국어**로 표시할 수 있으며, 앱 자체의 언어와는 따로 설정합니다.
- 정리하고 싶을 때는 **가사 관리자**를 사용합니다. 어떤 노래든 둘러보고, 편집하고, 삭제하거나 다시 검색할 수 있고, 여러 곡을 한꺼번에 삭제하거나 광고와 팟캐스트가 남긴 빈 항목을 정리할 수도 있습니다. 한 곡만 타이밍이 어긋났다면 그 곡만 조정하면 됩니다. 버튼 하나로 아직 가사가 없는 모든 노래를 다시 시도하고, 전체 재검사를 하면 현재 매칭 규칙으로 보관함 전체의 가사를 다시 고릅니다. 직접 수정한 가사는 건드리지 않습니다. ‘낮은 신뢰도’ 필터에는 자동으로 매칭된 가사 중 점수가 가장 낮은 가사가 모여 있어 하나씩 확인할 수 있습니다. .lrc 파일이나 폴더 전체를 가져올 수도 있고(아직 재생하지 않은 노래도 미리 저장해 둘 수 있습니다), 폴더를 지켜보게 할 수도 있습니다. 로컬 MP3, M4A, FLAC 등의 파일을 재생하는 동안에는 가사를 파일에 써서 다른 플레이어에서도 보이게 할 수도 있습니다.
- **한 노래에는 한 가지 가사.** 같은 노래를 다른 플레이어나 다른 음반으로 재생해도 같은 노래로 인식합니다. 이런 항목들은 가사와 직접 수정한 내용을 공유하고, 재생 횟수도 합산됩니다. 가사 관리자의 ‘같은 노래의 항목’에서는 이 항목들을 줄 단위로 비교하고, 잘못 매칭된 항목을 분리할 수 있습니다.
- **가사 윈도우에서 바로 가사를 고칩니다.** 다른 가사를 검색하거나, 노래를 다시 매칭하거나, 자주 쓰는 텍스트 편집기에서 편집할 수 있습니다. 단어별 가사를 편집하면 단어만 바뀌므로 모든 단어의 타이밍이 그대로 유지됩니다.
- 이미 가사가 캐시된 노래는 **오프라인에서도 작동합니다**.

### 청취 프로필과 스크로블: Last.fm과 ListenBrainz
- **완전한 청취 프로필.** 설정 사이드바 맨 위의 Last.fm 항목에서 클릭 한 번으로 Last.fm을 연결하거나(API Key를 신청하거나 토큰을 복사해 붙여 넣을 필요 없음) 토큰을 붙여 넣어 ListenBrainz를 연결하면 오늘, 최근 7일, 전체 기간의 합계, 지금 재생 중인 곡, 아트워크가 붙은 최근 재생 목록을 볼 수 있으며, 각 항목의 하트로 해당 서비스에서 좋아요를 표시하거나 취소할 수 있습니다. 가사 윈도우, 캡슐, 웹 가사에는 이 곡을 몇 번째 듣는지 표시할 수 있습니다. 기본적으로 각 재생은 Last.fm 카탈로그에서 일치하는 트랙으로 전송되므로, 듀엣 크레딧, 간체 / 번체 표기, ‘ - Single’이나 ‘(Remastered)’ 같은 꼬리말이 붙어 있어도 실제 트랙 페이지에 기록됩니다. 플레이어가 알려 준 그대로 보내고 싶다면 설정에서 ‘원본’으로 바꾸십시오. ListenBrainz의 매칭 모드도 같으며, 아티스트와 제목을 Last.fm과 같은 표기로 보내고 MusicBrainz ID도 붙입니다([스크로블 작동 방식](docs/scrobbling.ko.md)).
- Last.fm과 ListenBrainz 모두 최근 7일, 30일, 1년, 전체 기간의 **인기 아티스트, 앨범, 트랙**과 함께 이전 기간보다 순위가 얼마나 변했는지 보여 줍니다. ListenBrainz 차트는 Last.fm과 같은 방식으로 이 Mac이 청취 기록에서 집계합니다. 아티스트를 클릭하면 그 아티스트의 노래 중 가장 많이 들은 곡을 볼 수 있습니다.
- **발자취**는 두 서비스 페이지 모두에 있는 별도의 탭입니다. 맨 위에는 누적 기록이 있습니다. 첫 스크로블 이후 며칠이 지났는지, 그중 재생 기록이 있는 날은 며칠이고 하루 평균은 얼마인지, 가장 많이 들은 날, 현재 연속 기록과 최장 연속 기록, 올해 지금까지의 기록과 예전 연도 같은 기간의 비교, 다음 기념 숫자까지 남은 수를 보여 줍니다. 그 아래에는 GitHub 스타일의 연간 히트맵(날짜를 클릭하면 그날 가장 많이 들은 곡을 볼 수 있음), 시간대별·요일별 청취 패턴, 인기 아티스트의 출신 지역, 그리고 지난 여러 해의 같은 날짜에 들은 곡을 보여 주는 ‘오늘의 추억’이 있습니다.
- Last.fm을 연결하기 전이라도 **모든 재생은 먼저 Mac에 저장됩니다**. 나중에 연결하면 최근 2주가량의 기록을 클릭 한 번으로 전송할 수 있습니다(Last.fm은 그보다 오래된 재생을 받지 않습니다). ListenBrainz 전송을 일시 중지했거나 연결하지 않은 동안 Mac에 남은 재생도 ListenBrainz 페이지에서 추가 전송할 수 있습니다.
- **재생이 언제 기록될지 직접 정합니다**: Last.fm 기본값과 같은 50%, 75%나 90%, 또는 노래가 실제로 끝났을 때만. 30초 미만 트랙을 셀지도 고를 수 있습니다. 둘 다 Last.fm과 ListenBrainz에서 따로 설정합니다. 특정 플레이어를 어느 한쪽 서비스에서 제외해 그 플레이어의 재생이 그쪽 기록에 나타나지 않게 할 수도 있습니다.
- 아무것도 재생하지 않을 때는 **같은 기록이 가사 윈도우에도 표시되므로** 빈 화면 대신 개요를 볼 수 있습니다(아래에서 자세히 설명합니다). 두 서비스가 모두 연결되어 있으면 ‘통계 출처’에서 어느 쪽을 보여 줄지 고릅니다.

### 플로팅 가사, 메뉴 막대 가사, 다이내믹 아일랜드, Touch Bar, 전체 가사 윈도우
- **여러 플레이어를 함께 쓰거나 자동으로 고르게 할 수 있습니다.** Apple Music, Spotify, Kaset은 자동화 권한으로 읽습니다. QQ Music, NetEase Cloud Music, Kugou Music(Apple Silicon Mac에서는 iPad 앱과 Kugou Concept도), Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, LX Music은 macOS의 MediaRemote로 읽으며 권한이 필요 없습니다. 설정에서 원하는 조합을 켜거나, ‘자동 감지’로 두면 macOS가 ‘지금 재생 중’으로 표시하는 플레이어를 따라갑니다.
- **Apple Music 라디오도 지원합니다.** 방송국에서 나오는 노래마다 가사가 따라가며, 진행자가 말하는 동안에는 이전 노래가 아니라 방송국 이름과 로고를 보여 줍니다. 라디오에는 별도의 타이밍 오프셋이 있어서 방송국마다 한 번만 맞춰 두면 됩니다.
- **브라우저의 플레이어도 지원합니다.** 브라우저를 한 번 페어링하면 YouTube Music이나 Spotify 웹 플레이어도 다른 플레이어처럼 쓸 수 있고, 가사는 페이지 자체의 진행 막대에 맞춰 동기화됩니다. Chrome, Edge, Brave에서 앱으로 설치한 YouTube Music과 Spotify도 마찬가지입니다. 클릭 한 번으로 하는 테스트로 브라우저를 제어할 수 있는지 미리 확인할 수 있습니다. Firefox, Zen 등 Firefox 기반 브라우저에서도 [Lyrimuse 확장 프로그램](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/)을 설치하면 쓸 수 있습니다. 광고가 나오는 동안에는 캡슐이 검게 바뀌고 남은 시간과 전체 광고 중 몇 번째인지 보여 줍니다. YouTube Music 광고에는 건너뛰기 버튼이 나타나며, 자동으로 건너뛰게 할 수도 있습니다.
- **원하는 방식으로 표시합니다.** 어떤 조합이든, 아예 표시하지 않아도 됩니다:
  - 원하는 곳으로 드래그하거나, 화면 위쪽 가운데나 Dock 바로 위에 고정할 수 있고, 테두리 없는 전체 화면으로 실행 중인 게임 위에도 표시되는 데스크탑 플로팅 가사
  - 화면 위쪽의 다이내믹 아일랜드 스타일 캡슐. 스타일 프리셋(기본, 미니멀, 상단 밀착, 전체)에서 시작하거나 직접 만든 스타일을 저장할 수 있고, ‘가사 위치’로 가사를 노치 아래, 노치 양쪽의 귀, 메뉴 막대 줄 가운데에 두거나 표시하지 않을 수 있습니다. 앨범 아트를 표시하고 캡슐 뒤에 흐리게 깔 수도 있습니다. 포인터를 가사 줄에 올리면 흐려지면서 클릭이 아래로 통과하게 하거나, 잠금 화면에 표시할 수도 있습니다. 펼친 카드 위쪽의 빠른 동작 버튼도 직접 배치할 수 있고, 길게 누르거나 오른쪽 클릭하면 그 자리에서 추가, 제거, 이동할 수 있습니다. 그중 ‘메뉴 막대 패널 열기’는 캡슐 바로 아래에 패널을 엽니다. 음파를 클릭하면 출력 기기를 바꾸고 음량을 조절할 수 있습니다
  - Touch Bar가 있는 MacBook Pro의 Touch Bar. 부르는 대로 줄이 흘러가며, 원하면 앨범 아트와 재생 컨트롤도 표시합니다. 입력란에 입력하는 동안에는 접혀서 입력 추천이 보이게 할 수도 있습니다
  - Apple Music의 가사 페이지를 본뜬 크기 조절 가능한 가사 윈도우. 2단 레이아웃, 흐린 아트워크 배경, 현재 줄에 맞춰 스크롤되는 노래 전체 가사를 보여 주며, Apple Music에 움직이는 아트워크가 있는 음반이면 움직이는 앨범 아트를, Spotify Canvas 반복 영상이 있는 노래면 그 영상을 배경으로 씁니다. 단어는 부르는 대로 채워지며 굵기, 부른 부분의 색상, 정렬을 직접 정할 수 있고, HDR 디스플레이에서는 ‘HDR 하이라이트’로 부른 부분을 흰색보다 더 밝게 빛나게 할 수 있습니다. ‘글자 크기 배율’, ‘간격’, ‘부르지 않은 줄 어둡게’, ‘흐림’ 슬라이더로 줄의 크기와 간격, 아직 부르지 않은 줄이 얼마나 어둡고 흐려질지를 정할 수 있고, 로마자 표기와 번역에는 각각 다른 서체, 굵기, 색상을 지정할 수 있습니다.
- **메뉴 막대 가사(텍스트 모드).** 현재 줄이 메뉴 막대에 바로 표시됩니다. 긴 줄은 중간에 잘리지 않고 스크롤됩니다(자르도록 되돌릴 수도 있습니다). 두 번째 줄에 다음 줄, 번역 또는 로마자 표기를 표시할 수 있으며, 캡슐도 마찬가지입니다.
- **제어 센터처럼 배치하는 메뉴 막대 패널.** 메뉴 막대 아이콘을 클릭하면 재생 중인 곡, 재생 컨트롤, 타일 격자가 열립니다. 타일을 드래그하고, 크기를 바꾸고, 추가하거나 제거할 수 있으며, 길게 누르면 해당 설정을 바꿀 수 있고, 아래쪽 막대도 직접 배치할 수 있습니다. 타일은 설정에서도 배치할 수 있습니다. 단축키로 패널을 열고 키보드로 조작할 수도 있습니다.
- 가사 윈도우와 캡슐에서 **진행 막대를 드래그해 탐색**할 수 있습니다.
- 플레이어가 허용하는 범위에서 **임의 재생, 반복 재생, 즐겨찾기, 음량**을 가사 윈도우에서 바로 조절합니다. Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Bodian Music, Amazon Music, 브라우저의 YouTube Music은 각각 이 중 일부 또는 전부를 지원하며, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, LX Music은 즐겨찾기를 지원합니다. 즐겨찾기는 펼친 캡슐에도 있고 단축키를 지정할 수도 있습니다.
- ‘⋯’ 메뉴나 정보 패널에서 **노래를 원래 서비스에서 엽니다**. Apple Music은 앱에서 열리고, Spotify는 재생 중인 트랙으로 이동하며, KKBOX는 자체 앱에서 노래, 앨범, 아티스트를 엽니다. QQ Music, Soda Music, Spotify, Amazon Music, YouTube Music(Kaset에서 재생할 때)은 웹에서 노래, 앨범, 아티스트 페이지를 열고, NetEase Cloud Music은 노래 페이지를 엽니다. 링크는 Lyrimuse가 가사를 가져오면서 찾았거나 Mac에 있는 플레이어 자체 데이터에서 읽은 것이므로 따로 검색하지 않습니다.
- **아무것도 재생하지 않을 때** 가사 윈도우에는 오늘과 이번 주의 합계, ‘오늘의 추억’ 카드, 아트워크가 붙은 최근 재생 목록이 표시되며, 각 항목은 Apple Music의 앨범 또는 아티스트 페이지로 연결됩니다.
- **미니 가사 윈도우**: 한 줄, 두 줄 또는 스크롤되는 전체 가사를 보여 주는 작은 카드로, 배경, 글자 색상, 서체, 굵기, 부른 부분의 색상을 따로 설정할 수 있습니다. 단어별 노래방 효과를 미니 윈도우에서만 끌 수도 있습니다.
- **휴대폰, 태블릿, 방송에서 보는 웹 가사.** 다른 기기의 브라우저에서 가사 윈도우를 열어 보조 화면으로 쓸 수 있으며, 허용하면 재생 컨트롤과 탭해서 이동하기도 사용할 수 있습니다. ‘OBS 출력’은 플로팅 가사를 투명한 브라우저 소스로 방송 화면에 올립니다. 둘 다 로컬 네트워크 접근을 허용하기 전까지는 이 Mac 안에서만 열리며, 다른 기기는 QR 코드를 스캔해 연결합니다.
- **노래 소개, 앨범 소개, 아티스트 소개.** 가사 윈도우나 펼친 캡슐에서 제목, 아티스트, 앨범 이름을 클릭하면 관련 소개를 읽을 수 있습니다. 앨범 소개와 아티스트 소개는 Apple Music에서 가져오며, Apple Music에 없을 때는 Soda Music(Soda Music에서 재생한 노래, 중국어 인터페이스 한정), Kugou Music(Kugou Music에서 재생한 노래, 중국어 인터페이스 한정), NetEase Cloud Music(중국어 인터페이스 한정), YouTube Music에 표시되는 Wikipedia 문서(인터페이스 언어 기준) 또는 Last.fm에서 가져옵니다. 노래 소개는 QQ Music(중국어 인터페이스 한정)이나 Last.fm에서 가져옵니다.
- **원하는 모습으로 꾸밀 수 있습니다**: 서체(시스템 서체 또는 직접 가진 .ttf / .otf 파일), 크기, 글자 / 배경 / 그림자 색상, 저장한 테마나 현재 앨범 아트에서 뽑은 색상, 플로팅 가사의 너비, 그리고 흐르는 무지개색 가사.
- **스크린샷, 화면 녹화, 화면 공유에는 나타나지 않습니다.** 나에게는 보이지만 다른 사람에게는 보이지 않습니다.
- **일시 정지하면 저절로 숨겨지므로** 할 일 없이 데스크탑에 남아 있지 않습니다. 연주곡, 가사가 없는 노래, 전체 화면 앱에서도 비켜 줄 수 있고, 플로팅 가사가 사용 중인 윈도우가 있는 화면으로 따라오게 할 수도 있습니다.

### 일상의 세심한 부분
- **영어, 간체 중국어, 번체 중국어, 일본어, 한국어, 스페인어, 프랑스어, 독일어, 이탈리아어, 브라질 포르투갈어, 베트남어, 러시아어, 우크라이나어, 태국어, 튀르키예어, 힌디어**를 지원하며, 언어를 바꾸면 재시작 없이 바로 적용됩니다. 어색한 번역을 발견했다면 Pull Request를 환영합니다. 각 언어의 스타일 가이드는 `lyrimuse/Localization/`에 있습니다.
- **macOS 26의 Liquid Glass.** 설정, 메뉴 막대 패널, 가사 윈도우, 가사 관리자, 설정 가이드가 Liquid Glass로 만들어졌으며, 대부분은 시스템을 따르지 않고 라이트 또는 다크 모드로 고정할 수 있습니다.
- 모든 가사를 숨기는 것부터 노래에 좋아요를 표시하는 것까지 모든 동작에 **키보드 단축키**를 지정할 수 있습니다. 기본으로 설정된 단축키는 없으므로 원하는 키를 직접 고르면 됩니다. 모든 동작에는 단축어, Raycast, Alfred에서 호출할 수 있는 `lyrimuse://` 링크도 있으며, 단축어에서는 링크로 재생 중인 노래 정보를 받아 올 수도 있습니다([URL Scheme](docs/url-scheme.ko.md)).
- **설정 검색.** 사이드바에 입력하면 일치하는 행으로 스크롤해 강조 표시하며, 필요하면 접혀 있는 그룹도 펼칩니다.
- **스스로 업데이트합니다.** 자동으로 확인하거나 메뉴 막대에서 요청할 때 확인합니다. 업데이트는 설정의 ‘소프트웨어 업데이트’ 페이지에서 설치하며 릴리스 노트와 진행 상황도 그곳에서 볼 수 있고, 베타 빌드를 받도록 선택할 수도 있습니다. 다운로드한 업데이트는 자리를 비웠고 아무것도 재생하지 않을 때 자동으로 설치되며, 다운로드한 지 하루가 지나도 설치되지 않았거나 자동 다운로드를 끈 상태에서 새 버전이 나오면 메뉴 막대 아이콘에 점이 표시되고 알림으로도 알려 줍니다.
- **플레이어와 함께 시작합니다.** 플레이어별로, 양방향으로 설정할 수 있습니다. Lyrimuse가 열릴 때 플레이어를 열거나, 플레이어가 열릴 때 Lyrimuse를 열 수 있고, 원하면 따라가는 플레이어가 모두 종료되었을 때 Lyrimuse도 종료할 수 있습니다.
- 윈도우 없이 메뉴 막대 아이콘만으로 시작하고 싶다면 **조용히 실행**을 켜십시오.
- **새 Mac으로 옮기십니까?** 전체 설정을 내보내 새 Mac에서 가져오면 됩니다. 문제가 생겼을 때를 위한 원클릭 진단 내보내기도 있습니다.

### 선택 기능

<details>
<summary>ListenBrainz, Discord 상태, 공유할 수 있는 지금 재생 중 페이지, 일간 / 주간 / 월간 / 연간 청취 요약</summary>

다음 기능은 모두 설정에서 켜기 전까지는 꺼져 있습니다:

- **[ListenBrainz](https://listenbrainz.org)에도 스크로블합니다.** 플레이어를 한 번 읽은 결과로 두 서비스에 모든 재생을 보내므로 두 기록이 어긋나지 않습니다. Last.fm Pro가 있으면 iPhone에서 들은 곡(Last.fm으로 기록된 것)도 ListenBrainz로 복사되므로, 기기마다 따로 쌓이지 않고 하나의 기록으로 모입니다. 내보낸 파일에서 Last.fm 기록을 가져올 수도 있습니다. ListenBrainz 페이지에도 Last.fm 페이지와 같은 통계, 차트, 발자취가 있고, 재생 기록을 삭제할 수도 있습니다(ListenBrainz에서는 다음 정시에 반영됩니다). 전송을 일시 중지할 수 있으며, 그동안의 재생은 Mac에 남아 나중에 추가 전송할 수 있습니다. 전송에 실패한 기록은 대기열에서 기다렸다가 다시 전송됩니다. ListenBrainz로 전송할 플레이어를 Last.fm과 따로 고를 수 있고, ListenBrainz가 Spotify에 연결되어 있거나 Last.fm에서 가져오고 있어 모든 곡이 두 번 기록될 때 알려 줍니다.
- **공유할 수 있는 공개 ‘지금 재생 중’ 페이지**: 실시간 재생, 기록, 방명록, 반응, 방문자 수, 인기 아티스트 Top 10 보드, LP 레코드 스타일, 라이트·다크 테마를 갖추고 있으며, 채팅 앱에서 링크 미리보기도 제대로 표시됩니다. [**웹 기능 가이드**](https://github.com/Yudaotor/nowplaying-workers#readme)에서 스크린샷과 함께 설명합니다.
- **일간, 주간, 월간, 연간 청취 요약**을 원하는 만큼 여러 채널로 보낼 수 있습니다: Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack 또는 일반 Webhook. 채널마다 테스트를 보낼 수 있고, 전송 기록에서 무엇이 도착했는지 확인할 수 있습니다.
- **듣고 있는 곡을 Discord에 표시합니다.** 프로필과 친구 목록에 사용 중인 플레이어, 노래, 아티스트, 앨범 아트, 진행 막대가 표시되며, 노래 제목과 아티스트는 해당 플레이어 사이트의 페이지로 연결됩니다. 앨범 줄에 지금 부르는 가사 줄을 표시할 수 있고, 버튼을 최대 두 개까지 추가할 수 있습니다. 아트워크 모서리에는 작은 Lyrimuse 배지나 플레이어 배지를 붙이거나 아무것도 붙이지 않을 수 있고, 일시 정지한 노래를 일시 정지 아이콘과 함께 계속 표시할 수도 있습니다. 어떤 플레이어를 대상으로 할지 고를 수 있고, 노래 이름 없이 플레이어만 표시하거나 잠시 숨길 수도 있습니다.

ListenBrainz와 Discord는 설정 사이드바 위쪽 Last.fm 아래의 **연결된 서비스**에, 웹 푸시는 **실험실**에 있고, 푸시 알림은 다른 섹션들과 함께 있습니다. 각 카드에는 API 키나 토큰을 받는 곳, 계정을 연결하는 방법, 푸시 서비스의 Webhook URL을 얻는 방법 등 설정 절차가 함께 안내되어 있습니다. 별도 가이드가 있는 것은 웹 페이지뿐이며, 그것도 전부 따라 할 필요는 없습니다. ListenBrainz만 설정해도 페이지에 실시간 재생과 기록이 표시되며 Cloudflare Worker는 필요 없습니다. 방명록, 반응, 방문자 수, Top 10 보드, 더 빠른 업데이트까지 원할 때만 Worker를 배포하면 되고, 방법은 가이드에 있습니다.

</details>

**사용자 지정 가사 소스(실험적 기능).** **설정 › 실험실 › 사용자 지정 가사 소스**에서 Mac에 있는 JavaScript 파일을 선택하거나 스크립트의 https URL을 붙여넣어 가사 소스로 추가할 수 있으며, 추가한 소스는 Lyrimuse가 가사를 찾을 때 내장 소스와 함께 조회됩니다. 추가하기 전에 스크립트가 선언한 액세스 대상 호스트와 받으려는 트랙 ID가 표시되며, 확인한 후에만 추가됩니다. 각 소스는 별도의 제한된 프로세스에서 실행되고 해당 호스트에만 액세스할 수 있으며, 세부 정보 패널에서 노래 제목을 입력해 테스트할 수 있습니다. 스크립트에는 설정 항목(예: 직접 운영하는 서버의 주소와 액세스 토큰)을 둘 수 있으며, 소스의 세부 정보 패널에서 입력합니다. 이 가운데 인증 정보는 키체인에 저장되고, 스크립트가 선언한 호스트로 보내는 요청에 Lyrimuse가 넣어 주며 스크립트에는 전달되지 않습니다. 스크립트는 폴더를 선택하도록 요청해 그 안의 .lrc, .ttml, .txt 가사 파일을 읽을 수도 있습니다. 이 항목들도 추가하기 전에 표시됩니다. 스크립트는 가사와 함께 노래 페이지 링크, 아트워크, 아티스트 이름의 일반적인 표기도 제공할 수 있으며, 아트워크와 아티스트 이름은 Lyrimuse가 다른 곳에서 가져오지 못했을 때 사용됩니다. 매칭 알고리즘이 ‘우선순위 순서’일 때는 켜져 있는 소스를 순서의 원하는 위치에 둘 수 있습니다. 다른 소스의 가사를 전달하지 않고 자체 가사를 제공하는 소스는 세부 정보 패널에서 ‘독립 소스’를 켜면(기본값은 꺼짐) 다른 가사 소스와 서로 교차 확인할 수 있습니다. URL로 추가한 소스나 스크립트에 업데이트 URL이 지정된 소스는 켜져 있는 동안과 자동으로 꺼진 후에 하루에 최대 한 번 업데이트를 자동으로 확인하며(‘자동으로 업데이트 확인’을 끌 수 있음), 언제든 ‘업데이트 확인’을 클릭해 확인할 수도 있습니다. 새 버전이 있으면 알려 주기만 하고 업데이트 여부는 직접 결정하며, 새 버전이 더 많은 권한을 요청하면 다시 확인해야 합니다. 서명된 스크립트의 경우 Lyrimuse가 공개 키를 기록해 두고, 이후에는 같은 키로 서명된 업데이트만 받아들입니다. 오류가 반복되거나 메모리를 너무 많이 사용하는 소스는 자동으로 꺼지고, 그 이유가 목록에 표시됩니다. 이미 가져온 가사는 그대로 유지되고 ‘가사 › 출처’에서 다시 체크하면 다시 사용되며, 오프라인 상태이거나 상대 서버에 장애가 있을 때 생긴 오류는 세지 않습니다. 서버가 그날 남은 요청 횟수가 100회 이하라고 알려 오면 남은 횟수는 재생 중인 노래와 수동 검색에 사용하고, 백그라운드 조회는 한도가 재설정될 때까지 멈춥니다. 추가할 수 있는 개수에는 제한이 없고, 동시에 켤 수 있는 것은 최대 10개입니다. 저장소에는 LRCLIB용 스크립트와 직접 운영하는 서버용 템플릿, 두 가지 예제 스크립트가 들어 있습니다. 그대로 사용하거나 직접 작성할 때 출발점으로 삼을 수 있으며, 작성 방법은 [작성 가이드](docs/plugins/README.md)(영어)를 참고하십시오. 그 밖의 스크립트는 사용자가 직접 선택해 추가하는 것으로, Lyrimuse는 이를 검토하지 않습니다. 스크립트 자체의 문제는 해당 작성자에게 문의하십시오. 이 기능은 아직 실험 단계이며, 스크립트 API는 이후 버전에서 변경될 수 있습니다.

## 시작하기

릴리스는 Apple Developer ID가 아니라 프로젝트 자체 인증서로 서명되므로, 아래 어느 방법을 쓰든 Apple Developer 계정은 필요 없습니다. 대신 앱을 처음 열 때 Gatekeeper가 ‘확인되지 않은 개발자가 배포했다’고 경고합니다. Homebrew(방법 A)는 이 경고를 대신 처리해 줍니다. 다른 방법에서는 예상된 동작이며 버그가 아닙니다. 한 번 통과하는 방법은 방법 B에서 설명합니다.

### 방법 A: Homebrew로 설치(권장)

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

설치 과정에서 1회성 Gatekeeper 격리 표시가 자동으로 해제되므로 후속 작업이 필요 없습니다. `brew install`이 끝나면 바로 `/Applications`(또는 Spotlight)에서 Lyrimuse를 여십시오. 새 릴리스도 `brew upgrade --cask lyrimuse`로 같은 방식으로 받을 수 있습니다.

### 방법 B: 미리 빌드된 릴리스를 직접 다운로드

1. [Releases 페이지](https://github.com/Yudaotor/lyrimuse/releases)에서 받습니다. **먼저 사용 중인 Mac을 확인하십시오**( → 이 Mac에 관하여 → ‘칩’: `Apple M…`이면 Apple Silicon, `Intel Core…`이면 Intel):

   | 사용 중인 Mac | 다운로드 |
   | --- | --- |
   | Apple Silicon(M1 이후) | `Lyrimuse-*-macos-apple-silicon.dmg` 또는 `.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg` 또는 `.zip` |
   | 둘 다(파일 하나로 여러 Mac에 설치) | `Lyrimuse-*-macos-universal.dmg` |

   dmg는 더블 클릭해 마운트한 다음 `Lyrimuse.app`을 옆의 `Applications` 바로가기로 드래그하고, zip은 압축을 풀고 `Lyrimuse.app`을 `/Applications`로 드래그합니다. 두 형식 모두 완전히 같은 앱이 설치되며, 다운로드 파일을 검증하고 싶다면 zip과 함께 제공되는 `.sha256`을 사용하십시오(같은 폴더에서 `shasum -c Lyrimuse-*.zip.sha256` 실행).

   위의 두 파일에는 해당 칩용 코드만 들어 있으므로 사용 중인 Mac에 맞는 것을 받으십시오. `-universal`에는 둘 다 들어 있습니다. 대부분은 필요 없으며, 칩이 서로 다른 여러 Mac에 같은 파일로 설치할 때를 위한 것입니다. 크기가 약 두 배이고, Apple Silicon의 macOS 27 이후에서는 Intel 코드가 들어 있다는 이유로 앱을 ‘업데이트해야 한다’고 경고할 수 있습니다(Apple은 macOS 28에서 Rosetta를 제거할 예정이며, 앱 자체에는 아무 문제가 없습니다).

   **두 아키텍처 모두 앱 내 자동 업데이트를 받습니다.** 업데이트 피드에는 같은 버전에 대해 아키텍처별로 두 항목이 있습니다. Apple Silicon에는 `-apple-silicon` 빌드가, Intel에는 `-intel` 빌드가 제공되며, Sparkle이 기기에 맞는 것을 알아서 고릅니다. `-universal`을 설치했다면 다음 업데이트 때 그 Mac의 칩에 맞는 빌드로 바뀝니다. (v1.4.0 이전에는 Apple Silicon에만 제공되어 Intel 사용자는 여기로 직접 와서 받아야 했습니다.)
2. 처음 실행하면 macOS가 ‘Apple은 Lyrimuse에 악성 소프트웨어가 없는지 확인할 수 없기 때문에 열 수 없습니다’ 또는 ‘확인되지 않은 개발자가 배포했습니다’라며 열기를 거부합니다. 아래 중 편한 방법으로 한 번만 해제하십시오:

   - **터미널(권장, 항상 작동):**
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     그런 다음 평소처럼 앱을 엽니다. 다운로드할 때마다 한 번만 하면 됩니다.
   - **시스템 설정 → 개인정보 보호 및 보안:** 앱을 한 번 열어 본 다음(차단됨) **시스템 설정 → 개인정보 보호 및 보안**을 열고 맨 아래로 스크롤해 Lyrimuse 경고 옆의 **그래도 열기**를 클릭합니다. 다시 묻는 경우 한 번 더 확인합니다.
   - **오른쪽 클릭 → 열기(macOS 14에서만):** Finder에서 `Lyrimuse.app`을 오른쪽 클릭하고 **열기**를 선택한 다음, 대화상자에서 한 번 더 확인합니다. macOS 15부터는 Apple이 이 방법을 없앴습니다.

   이 작업은 실제로 신뢰하는 빌드, 즉 이 저장소의 Releases 페이지에서 받은 빌드나 직접 빌드한 것에만 하십시오.

### 어느 방법이든 설치한 다음

`/Applications`에서 Lyrimuse를 엽니다. 첫 실행 마법사가 플레이어 선택(Apple Music, QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Spotify, Kaset, Pear Desktop, Aeri, Spotube, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana, Serato DJ, IINA, Any Listen, VLC, LX Music, WeRead, Apple 팟캐스트 또는 자동 감지), Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana, VLC를 골랐을 때의 자동화 권한 허용(다른 플레이어는 기본 트랙 정보를 읽는 데 권한이 필요 없음), 가사 엔진 활성화(윈도우를 닫아도 가사와 아트워크를 계속 가져오기 위함)를 차례로 안내합니다. 마법사를 마치면 바로 가사가 나타납니다(다른 빌드 옵션은 [lyrimuse/README.md](lyrimuse/README.md)를 참고하십시오).

가사를 보는 데 필요한 것은 이것이 전부입니다. 선택 기능은 나중에 원할 때 설정에서 켜면 됩니다.

<details>
<summary><b>AI에게 설치 맡기기</b></summary>

Mac의 터미널을 사용할 수 있는 AI 에이전트(Claude Code, Codex CLI, Gemini CLI 등)를 쓰고 있다면, 아래 블록을 그대로 붙여 넣으십시오. 방법 A/B의 과정을 모두 대신 처리합니다. 이 지침은 이 앱 하나만 설치하도록 제한하며, `sudo`를 쓰거나 시스템 전체의 보안 설정을 건드리지 않습니다:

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
<summary><b>소스에서 빌드</b></summary>

**최초 1회 준비 사항**(이미 있는 것은 건너뛰십시오):

```bash
xcode-select --install
brew install go
```

첫 번째 명령은 Xcode의 Command Line Tools를 설치합니다. `swift --version`이 실행되면 이미 설치된 것입니다. 두 번째 명령은 Go를 설치합니다. 1.21 이상이면 어떤 버전이든 되고, `build.sh`가 알아서 1.27.4로 전환합니다.

그다음 `build.sh`가 앱과 가사 엔진(`lyrimuse-engine`이라는 이름의 백그라운드 프로세스)을 한 번에 빌드합니다:

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

기본적으로 이 Mac의 아키텍처만 빌드합니다. `./build.sh --universal`은 arm64와 x86_64가 모두 들어 있는 앱을 빌드합니다.

`build.sh`는 마지막에 번들 안의 모든 바이너리의 아키텍처를 나열하고, 슬라이스가 빠졌거나 남는 것이 있는 등 대상과 맞지 않는 것을 표시합니다. 릴리스 파일을 직접 조립하지 마십시오. `./package.sh`가 아키텍처마다 한 번씩 빌드해 각각 zip + sha256 + dmg를, 그리고 둘 다 담은 dmg를 만들며, 아키텍처가 맞지 않으면 패키징을 거부합니다.

Apple Music, Audirvana, Serato DJ를 제외한 플레이어와 자동 감지에는 [ungive/media-control](https://github.com/ungive/media-control)도 필요합니다. 없으면 `build.sh`가 Homebrew로 자동 설치하므로, 이것 역시 직접 할 필요는 없습니다.

</details>

## FAQ

### Mac 데스크탑에서 Apple Music 가사를 항상 위에 떠 있게 하려면 어떻게 합니까?
설정에서 데스크탑 플로팅 가사를 켜십시오. 모든 윈도우 위, 모든 Space에 표시됩니다. 원하는 곳으로 드래그하거나 화면 위쪽 가운데 또는 Dock 바로 위에 고정할 수 있습니다. 가사에 단어별 타이밍이 있으면 부르는 대로 단어가 하나씩 채워집니다. 스크린샷, 화면 녹화, 화면 공유에서 숨기거나 음악을 일시 정지했을 때 사라지게 할 수도 있습니다. 지원하는 다른 플레이어와 웹 플레이어에서도 똑같이 작동합니다. 전체 목록은 [아래 질문](#spotify-qq-music-netease-cloud-music에서도-작동합니까-아니면-apple-music-전용입니까)에 있습니다.

### Spotify 가사를 Mac 메뉴 막대에 표시할 수 있습니까?
예. 메뉴 막대 텍스트 모드를 켜면 Spotify든 다른 지원 플레이어든 현재 줄이 메뉴 막대에 나타납니다. 긴 줄은 잘리지 않고 스크롤되며, 두 번째 줄에 다음 줄, 번역 또는 로마자 표기를 표시할 수 있습니다. Spotify 계정을 연결할 필요는 없습니다. Lyrimuse는 Spotify에 대한 자동화 권한을 한 번 요청하며, 이 권한으로 정확한 재생 위치를 얻고 재생 버튼이 작동합니다. 허용하지 않아도 가사는 표시되지만, 타이밍을 macOS의 MediaRemote에서 가져오므로 1초 정도 어긋날 수 있습니다.

### QQ Music, NetEase Cloud Music, Kugou, Soda Music에서도 단어별 가사가 표시됩니까?
예, 가사에 단어별 타이밍이 있다면 표시됩니다. NetEase Cloud Music, QQ Music, Kugou, Soda Music, AMLL, Apple Music에는 단어별 타이밍이 있는 경우가 많으며, 그런 줄은 단어 단위로 채워집니다. 줄 단위 타이밍만 있는 가사는 한 줄 전체가 한꺼번에 강조됩니다. 플레이어가 가사 출처를 제한하지도 않습니다. Soda Music에서 재생 중인 노래라도 QQ Music의 단어별 가사가 가장 높은 점수를 받으면 그것이 선택됩니다.

### 설치하려면 Apple Developer 계정이 필요합니까?
아니요. 릴리스는 Apple Developer ID 대신 프로젝트 자체 인증서로 서명되므로 사용자도 프로젝트도 계정이 필요 없습니다. 위의 ‘시작하기’에서 설명한 1회성 Gatekeeper 절차가 있는 것도 이 때문입니다.

### Lyrimuse는 Mac App Store에 있습니까?
아니요. Homebrew(위의 방법 A)로 설치하거나 [Releases 페이지](https://github.com/Yudaotor/lyrimuse/releases)에서 다운로드하십시오(방법 B). 어느 쪽이든 그 이후 업데이트는 앱을 통해 받습니다.

### Lyrimuse는 무료입니까?
예. GPL-3.0 라이선스의 오픈 소스입니다. 유료 버전, 앱 내 구입, 가입해야 하는 계정이 없습니다. Last.fm 등 다른 서비스 사용 여부는 자유입니다. 유용하게 쓰고 있고 지원하고 싶다면 [GitHub에서 후원](https://github.com/sponsors/Yudaotor)하거나 Alipay 또는 WeChat Pay로 [개발자에게 커피를 사 줄](https://yudaotor.github.io/donate/) 수 있습니다.

### 다른 앱이 시스템 미디어 포커스를 가지고 있을 때 QQ Music, NetEase Cloud Music, Soda Music을 제어할 수 있습니까?
예. 브라우저 영상 같은 것이 macOS의 ‘지금 재생 중’을 차지하고 있으면 시스템 미디어 키는 그쪽으로 갑니다. 이때 Lyrimuse는 QQ Music, NetEase Cloud Music, Kuwo Music, MyGo Music, Cog의 자체 메뉴 막대, Soda Music이나 Bodian Music의 재생 막대, IINA의 음악 모드 창, 또는 Any Listen의 재생 막대에서 재생/일시 정지, 이전, 다음을 대신 눌러 주며, 플레이어는 백그라운드에 그대로 둡니다. 이 기능에는 손쉬운 사용 권한이 필요합니다(설정 → 플레이어). 권한이 없으면 해당 버튼을 눌렀을 때 그 페이지가 열립니다. 이 상태에서는 탐색을 사용할 수 없습니다. macOS 27에서는 이 권한이 **시스템 설정 → 개인정보 보호 및 보안 → 기기 제어 및 데이터 접근**에 있으며, 이전 버전에서는 **손쉬운 사용**이라고 부릅니다. VLC에는 같은 명령을 VLC 자체의 AppleScript로 보내며, 이때는 자동화 권한이 필요합니다.

### Spotify, QQ Music, NetEase Cloud Music에서도 작동합니까, 아니면 Apple Music 전용입니까?
모두 작동합니다. 여기에 Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset(YouTube Music 앱), 오픈 소스 YouTube Music 데스크톱 앱 Pear Desktop, Rust로 만든 네이티브 YouTube Music 클라이언트 Aeri (이전 이름 ytm-rs), 플러그인으로 음원 카탈로그를 불러오는 오픈 소스 음악 클라이언트 Spotube, Winamp 스타일 플레이어 Reamp, 무손실·하이레조 로컬 플레이어 VOX, 거의 모든 포맷을 재생하는 무료 로컬 플레이어 Pine Player, Windows에서 이식된 고전 로컬 플레이어 foobar2000, 게임 음악과 트래커 포맷까지 재생하는 오픈 소스 로컬 플레이어 Cog, 대용량 라이브러리를 위한 로컬 플레이어 Swinsian, 직접 운영하는 서버의 라이브러리를 재생하는 Plex 음악 플레이어 Plexamp, 로컬 파일을 재생하고 다른 음원은 플러그인으로 추가하는 오픈 소스 MyGo Music, 오디오 애호가를 위한 하이레조 플레이어 Audirvana, 프로 DJ가 즐겨 쓰는 DJ 소프트웨어 Serato DJ, mpv 기반 오픈 소스 미디어 플레이어 IINA, 오픈 소스 LX Music, 오픈 소스 개인 음악 플레이어 Any Listen, VideoLAN의 오픈 소스 미디어 플레이어 VLC, 오디오북을 듣는 WeRead, macOS 기본 앱 Apple 팟캐스트(에피소드는 노래로 취급하지 않지만, Apple 팟캐스트가 대본을 저장해 둔 에피소드는 단어별로 표시하며 전체 디스크 접근 권한이 필요함)까지 더해 모두 31개 플레이어를 지원합니다. 또는 macOS가 ‘지금 재생 중’으로 표시하는 것을 자동 감지하게 할 수도 있습니다. Spotify 팟캐스트는 에피소드 제목, 프로그램 이름, 커버를 표시하고, Spotify에 동기화된 대본이 있는 에피소드는 단어별로 표시합니다. Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana, VLC는 자동화 권한을 요청합니다(Spotify, Kaset, VOX, Swinsian은 정확한 타이밍과 재생 버튼에 사용하고, Audirvana는 ‘지금 재생 중’에 아무것도 보고하지 않아 트랙 정보, 재생 위치, 재생 버튼을 모두 이 권한으로 처리, VLC는 음량과 다른 앱이 ‘지금 재생 중’을 차지하고 있을 때의 재생 버튼에만 사용). 나머지 24개는 macOS의 MediaRemote로 기본 트랙 정보를 읽으므로 권한이 필요 없습니다. QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, Amazon Music의 임의 재생, 반복 재생, 좋아요 버튼과 Reamp, foobar2000, Cog의 임의 재생, 반복 재생, 음량에는 손쉬운 사용 권한이 필요하며, Pine Player는 재생 위치를 초 단위로만 알려 주므로 진행 막대를 읽는 데 이 권한을 사용합니다. IINA도 노래를 시작할 때 알려 주는 위치가 1초 미만으로 늦어서 이 권한으로 진행 막대를 읽습니다. 음악 모드 창이 열려 있으면 이 권한으로 그 창의 반복 버튼을 누르고, 다른 앱이 ‘지금 재생 중’을 차지하고 있을 때는 재생/일시 정지, 이전, 다음 버튼도 누릅니다. Any Listen에서는 이 권한으로 재생 막대의 재생 순서 버튼과 즐겨찾기 버튼을 누르고, 다른 앱이 ‘지금 재생 중’을 차지하고 있을 때는 재생/일시 정지, 이전, 다음 버튼도 누릅니다. VLC의 임의 재생·반복 버튼과, 재생 목록을 읽어 다음 곡들의 가사를 미리 찾아 두는 기능도 이 권한을 쓰지만 Lyrimuse에 이 권한이 이미 있을 때만 켜지며, VLC 때문에 권한을 따로 요청하지는 않습니다. KKBOX, StreetVoice, Amazon Music, LX Music, Any Listen에서는 그 앱이 이미 저장해 둔 노래 가사도 후보로 고려하며, 이 앱들의 서버에는 전혀 접속하지 않습니다.

### Mac에서 KKBOX나 Amazon Music 가사를 표시할 수 있습니까?
예. 둘 다 macOS의 MediaRemote로 읽으므로 허용할 권한이 없으며, 다른 플레이어와 마찬가지로 플로팅 가사, 메뉴 막대, 캡슐, 가사 윈도우에 가사가 표시됩니다. KKBOX나 Amazon Music이 이미 그 노래의 가사를 저장해 두었다면 그 가사도 후보로 고려되며 가중치를 더 받습니다. Lyrimuse는 두 서비스 모두에 로그인하거나 무엇을 보내지 않습니다. 다른 소스도 여전히 검색하므로, 단어별 타이밍처럼 더 나은 가사가 있으면 그것이 선택됩니다.


### LX Music(洛雪音乐)에서도 작동합니까?
예. LX Music은 macOS의 MediaRemote로 읽으므로 허용할 권한이 없습니다. LX Music에서 노래를 재생하면 LX Music이 그 노래에 대해 저장한 가사(플랫폼에 있으면 단어별 가사)도 후보로 고려되어 가중치를 더 받으며, 재생 중인 목록의 다음 노래들은 미리 가사를 준비해 둡니다. Lyrimuse는 Mac에 있는 LX Music의 데이터를 읽기만 하며 LX Music에 아무것도 보내지 않습니다.

### YouTube Music 데스크탑 앱에서도 작동합니까?
예, Mac용 오픈 소스 네이티브 YouTube Music 앱인 [Kaset](https://github.com/sozercan/kaset)에서 작동합니다. Kaset은 자동화 권한으로 읽으므로 타이밍이 정확하고 재생 버튼도 작동하며, YouTube Music 자체 가사도 후보에 포함됩니다. 오픈 소스 데스크톱 클라이언트 [Pear Desktop](https://github.com/pear-devs/pear-desktop)도 지원하며, macOS의 ‘지금 재생 중’으로 읽으므로 추가 권한이 필요 없습니다. Rust로 만든 네이티브 YouTube Music 클라이언트 [Aeri](https://github.com/grapedjuice/ytm-rs) (이전 이름 ytm-rs)도 같은 방식으로 지원합니다. 브라우저의 YouTube Music도 지원합니다. 아래를 참고하십시오.

### 데스크탑 가사는 어떻게 보입니까?
데스크탑 위의 노래방과 같습니다. 현재 줄이 윈도우 위에 떠 있고, 가사에 단어별 타이밍이 있으면 부르는 대로 단어가 채워지며, 번역이나 로마자 표기를 함께 표시할 수 있습니다. 서체, 크기, 글자·배경·그림자 색상, 너비를 바꿀 수 있고, 글자 색상이 앨범 아트를 따르게 할 수도 있습니다. 같은 가사를 메뉴 막대, 노치 아래의 다이내믹 아일랜드 스타일 캡슐, Apple Music 스타일의 전체 가사 윈도우에도 원하는 조합으로 표시할 수 있습니다.

### 노치가 없는 Mac에서도 다이내믹 아일랜드 캡슐이 작동합니까?
예. 이전 MacBook이나 외장 디스플레이처럼 노치가 없는 화면에서는 캡슐이 화면 위쪽 가운데에 메뉴 막대와 같은 높이로 표시됩니다. 어느 화면에 표시할지는 설정에서 고릅니다.

### 인터넷 연결 없이도 가사가 표시됩니까?
예, 이미 가사를 찾은 노래라면 Mac에 캐시되어 있으므로 표시됩니다. 노래의 가사를 처음 찾을 때와 온라인 번역에는 연결이 필요합니다.

### 내 데이터가 Mac 밖으로 나갑니까?
가사를 찾으려면 재생 중인 노래에 대해 가사 소스에 물어봐야 합니다: NetEase, QQ, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz, Better Lyrics, Unison, 그리고 연결했다면 Apple Music. 사용자 지정 가사 소스를 추가하고 켜면 가사를 찾을 때 해당 노래의 정보가 추가한 스크립트에도 전달되며, 스크립트가 선언하고 사용자가 확인한 경우에는 플레이어가 제공하는 트랙 ID와 다른 가사 소스가 그 노래에 대해 찾은 트랙 ID도 함께 전달됩니다. 각 스크립트는 자신이 선언한 호스트에만 액세스할 수 있습니다. 스크립트를 위해 입력한 설정 항목과 선택한 폴더의 가사 파일도 이 호스트로 전송될 수 있습니다. 아트워크, Apple Music 링크, 노래의 크레딧에 오른 아티스트는 iTunes Search API에서, 아티스트 이름의 다른 표기는 MusicBrainz에서 가져옵니다. 서비스마다 제목 표기가 달라 다른 방법으로는 일치시킬 수 없는 일부 노래의 경우, 이미 찾은 가사에서 최대 두 줄을 검색어로 NetEase에 보냅니다. ‘가사 소스’에서 NetEase를 끄면 보내지 않습니다. 기계 번역은 기본적으로 꺼져 있습니다. ‘번역이 없을 때 자동 번역’을 켜면 먼저 Mac에서 번역하고, Mac에서 번역하지 못한 줄만 온라인 번역기(기본적으로 Google 웹 번역, 그다음 MyMemory)로 전송됩니다. Microsoft, DeepL, Niutrans, 본인의 API 키로 쓰는 Google, AI 모델에는 ‘번역 소스’에서 설정한 경우에만 가사가 전송됩니다. 청취 기록, 캐시된 가사, 설정은 Last.fm, ListenBrainz 또는 선택 사항인 웹 릴레이를 연결하지 않는 한 Mac의 파일에만 남습니다. 익명 사용 데이터(버전, 켠 기능, 충돌 요약. 노래 제목이나 계정은 포함하지 않음)는 기본적으로 하루에 한 번 전송되며, 설정 › 정보에서 끌 수 있습니다. 전체 목록은 아래의 [라이선스 및 저작권](#라이선스-및-저작권)에 있습니다.

### 가사의 일본어/한국어 로마자 표기나 중국어 번역을 볼 수 있습니까?
예. 로마자 표기는 줄 단위로 판단하므로, 여러 언어가 섞인 노래에서도 필요한 줄에만 읽는 법이 붙습니다. 일본어는 로마자 대신 한자에만 후리가나를 달 수도 있습니다. 번역은 가사 소스에 커뮤니티 번역이 있으면 그것을 사용하고, 없으면 ‘번역이 없을 때 자동 번역’(기본값은 꺼짐)을 켰을 때 기기 내 번역이나 온라인 기계 번역으로 20개 언어 중 원하는 언어로 번역합니다.

### 지원하는 macOS 버전은 무엇입니까?
Apple Silicon 또는 Intel에서 macOS 14 Sonoma 이상(Sequoia, Tahoe 및 이후 버전)을 지원합니다. Apple의 기기 내 번역에는 macOS 15 Sequoia 이상이 필요하며, macOS 14에서는 ‘번역 소스’에서 Bergamot을 켜면 Mac에서 번역할 수 있습니다.

### Intel Mac을 지원합니까?
예, 전용 패키지로 지원합니다(위의 방법 B 참고). v1.5.0부터 Intel에서도 자동 업데이트가 작동하므로 Apple Silicon과 똑같이 새 버전을 받을 수 있습니다.

### 브라우저에서 재생하는 YouTube Music이나 Spotify의 가사도 표시할 수 있습니까?
예. 설정에서 브라우저를 한 번 페어링하면 YouTube Music이나 Spotify 웹 플레이어도 다른 플레이어처럼 쓸 수 있습니다. 가사는 추측하지 않고 페이지 자체의 진행 막대를 따르며, 클릭 한 번으로 하는 테스트로 브라우저를 제어할 수 있는지 미리 확인할 수 있습니다. Firefox, Zen 등 Firefox 기반 브라우저에서는 먼저 [Lyrimuse 확장 프로그램](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/)을 설치하십시오.

### Mac에서 Apple Music 재생 기록을 Last.fm에 스크로블할 수 있습니까?
예, 그것이 이 앱의 또 다른 절반입니다. 설정에서 클릭 한 번으로 Last.fm을 연결하면 Apple Music(또는 다른 지원 플레이어)의 모든 재생이 실시간 ‘지금 재생 중’ 상태와 함께 스크로블됩니다. 재생 기록은 먼저 Mac에 저장되므로 연결하기 전의 재생도 사라지지 않습니다. 연결한 뒤 ‘추가 전송’을 클릭하면 최근 2주가량의 기록을 보냅니다. 재생이 기록되는 시점(50%, 75%, 90% 또는 노래 전체)을 고를 수 있고, 일부 플레이어를 제외할 수 있으며, ListenBrainz에도 동시에 보낼 수 있습니다.

### Lyrimuse는 어떻게 잘못된 가사를 피합니까?
가장 먼저 응답한 소스를 그대로 쓰지 않습니다. 모든 소스의 모든 결과를 같은 기준으로 채점합니다. 제목, 아티스트, 앨범, 길이가 얼마나 일치하는지에 더해 단어별 타이밍 유무 같은 요소도 반영하며, 가장 높은 점수가 선택됩니다. 어떤 노래든 이 결정 과정을 모든 후보의 점수, 선택된 결과가 이긴 이유와 함께 확인할 수 있습니다. 나중에 더 잘 맞는 결과가 나타나면 Lyrimuse가 스스로 바꿀 수 있지만, 직접 고른 가사는 잠겨서 절대 교체되지 않습니다. 수동 검색에서도 같은 점수와 라벨이 표시되므로 잘못된 버전을 고르기 전에 쉽게 알아챌 수 있습니다.

### 가사가 어긋나거나 틀렸다면 어떻게 합니까?
타이밍이 어긋났다면 그 노래만 조정하십시오. 오프셋은 기억됩니다. 가사가 틀렸거나 버전이 다르다면 수동 검색을 여십시오. 모든 소스의 모든 결과가 점수와 함께 표시되며, 직접 고른 가사는 잠기므로 자동 매칭이 바꾸지 않습니다. 가사 관리자에서 어떤 노래의 가사든 직접 편집할 수도 있습니다.

### 가사를 .lrc 파일로 저장할 수 있습니까?
이미 저장되어 있습니다. 가사가 있는 모든 노래에는 줄 단위 타이밍의 `.lrc` 파일이 만들어지고, 번역과 로마자 표기가 있으면 `.tr.lrc`와 `.roma.lrc`도 만들어집니다. 단어별 타이밍은 별도로 저장되며 기본 형식은 TTML입니다. 설정에서 다른 플레이어가 읽을 수 있도록 `.yrc`(NetEase의 YRC 형식), Enhanced LRC, QRC, KRC로 바꿀 수 있고, 여러 형식을 함께 저장할 수도 있습니다. 파일은 `~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/`에 있으며, 설정에서 폴더를 옮길 수 있습니다.

### LyricsX는 아직 관리되고 있습니까? Lyrimuse는 LyricsX나 Lyric Fever와 무엇이 다릅니까?
LyricsX의 마지막 릴리스는 2022년 4월의 v1.6.3입니다. macOS 10.11 이상에서 실행되며 Apple Music, Spotify, 그리고 몇몇 오래된 플레이어를 지원합니다. Lyric Fever는 Spotify와 Apple Music에 집중하며 macOS 15가 필요합니다. Lyrimuse는 macOS 14가 필요하며, QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead, LX Music, 브라우저의 플레이어, 줄 단위 병음 / 광둥어 Jyutping / 민난어 Tâi-lô / 일본어·한국어 로마자 표기와 러시아어, 태국어 등 18개 언어의 읽는 법, 그리고 자신의 청취 통계를 갖춘 Last.fm / ListenBrainz 스크로블을 더했습니다. 나란히 비교한 표는 [비교 페이지](docs/lyrics-apps-comparison.md)에 있습니다.

## 문제 해결

가사가 표시되지 않으면 설정에서 **가사 소스**를 열고 **테스트**를 클릭해 어느 소스에 연결할 수 없는지 확인하십시오. 그래도 해결되지 않으면 **진단 내보내기**로 만든 파일을 [이슈](https://github.com/Yudaotor/lyrimuse/issues)에 첨부하십시오. 이 파일에는 백그라운드 서비스의 전체 자가 진단 결과가 이미 포함되어 있습니다.

<details>
<summary>명령줄 자가 진단</summary>

같은 진단을 터미널에서 실행하는 방법입니다:

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

`-local-only`를 붙이면 네트워크에 연결하지 않고, `-json`을 붙이면 JSON으로 출력합니다.

</details>

## 피드백

- **문제와 아이디어**: 앱에서 설정 › 정보 › **문제 신고**를 열거나, 메뉴 막대 아이콘을 오른쪽 클릭하고 **도움말 › 문제 신고…** 항목을 선택하십시오. 버전, macOS, 현재 플레이어가 미리 채워진 새 GitHub 이슈가 열립니다. 버그, 가사 없음 또는 틀림, 플레이어 지원 요청, 기능 요청 중에서 신고 종류를 고르십시오.
- **특정 노래의 가사가 틀렸을 때**: **가사 관리자**에서 그 노래의 **가사 후보 검색**을 열고 왼쪽 아래의 **올바른 가사를 찾을 수 없습니까? GitHub에서 신고하십시오**를 클릭하십시오. 노래 정보, 사용 중인 가사 소스, 결과를 반환한 소스가 함께 전달됩니다.
- **질문**: Discussions의 [Q&A 카테고리](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a)에 질문하십시오.
- **다른 사용자와 대화**: [Discord 서버](https://discord.gg/N7gVy66Gp3), [Telegram 그룹](https://t.me/lyrimuse), [QQ 그룹](https://qm.qq.com/q/Nb4TlwfnQy)(그룹 번호 791558369, 중국어)에 참여하십시오. 그곳에서도 질문, 문제 신고, 기능 제안을 할 수 있으며, Discord에는 중국어 전용 채팅 채널과 피드백 포럼이 있습니다.
- **GitHub 계정이 없을 때**: yudaotor@qq.com으로 이메일을 보내십시오. 설정 › 정보의 **문제 신고** 행에 있는 봉투 버튼을 누르면 버전과 macOS가 채워지며, 오른쪽 클릭하면 주소를 복사할 수 있습니다.
- **보안 문제**: 공개 이슈가 아니라 [SECURITY.md](SECURITY.md)에 설명된 방법으로 비공개로 신고하십시오.

## 제거

Homebrew로 설치했다면 명령 하나면 됩니다. 백그라운드의 가사 엔진도 함께 멈춥니다:

```bash
brew uninstall --cask lyrimuse
```

설정, 가사 캐시, 로그, 키체인의 인증 정보까지 삭제하려면 대신 `brew uninstall --zap --cask lyrimuse`를 사용하십시오.

직접 설치했다면 **`Lyrimuse.app`을 휴지통으로 옮기는 것만으로는 충분하지 않습니다**. 백그라운드의 가사 엔진이 시스템에 등록된 채로 남습니다. 먼저 제거 스크립트를 다운로드해 무엇이 설치되어 있는지 확인하십시오:

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`: 백그라운드 서비스를 멈추고 데이터는 남겨 둡니다
- `zsh uninstall.sh --purge`: 설정, 캐시, 로그까지 삭제합니다. 삭제하기 전에 목록을 보여 주고 `yes`를 입력하도록 요구합니다

마지막으로 `Lyrimuse.app`을 휴지통으로 옮기십시오.

## 라이선스 및 저작권

- **Lyrimuse 자체는 [GPL-3.0](LICENSE)입니다.** 앱에 포함된 오픈 소스 구성 요소와 사전 데이터(media-control, Sparkle, KeyboardShortcuts, OpenCC, rime-cantonese 및 taibun 사전)는 각자의 라이선스를 따릅니다. 전문은 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)에 있으며, 이 파일은 앱에도 포함되어 있어 **설정 → 정보 → 타사 라이선스**에서 열 수 있습니다.
- **가사, 아트워크, 트랙 메타데이터의 권리는 각 권리자에게 있습니다.** Lyrimuse는 이를 조회하고 캐시하고 표시할 뿐입니다. 공개 가사 API가 반환한 내용은 사용자 본인이 보기 위해 사용자의 Mac(`~/Library/Application Support/me.yudaotor.lyrimuse/`)에 저장됩니다. 캐시는 가사 관리자에서 또는 해당 폴더를 삭제해 언제든 지울 수 있습니다. 가사는 사용자가 직접 켠 기능을 통해서만 Mac 밖으로 나갑니다. ListenBrainz로 보내는 재생 기록에는 곡의 가사가 포함되고, 웹 릴레이는 현재 가사를 본인의 재생 중 페이지로 보내며, Discord 상태에는 부르고 있는 줄을 표시할 수 있고, 온라인 대체 번역은 번역할 줄을 번역 서비스로 보냅니다. 예외는 하나뿐이며 가사 검색 자체에 포함됩니다. NetEase 소스가 켜져 있고 다른 방법으로는 노래 제목을 일치시킬 수 없을 때, 이미 찾은 가사에서 최대 두 줄을 검색어로 NetEase에 보냅니다. Megalobiz의 가사는 공개 API로 가져오며, 이 API는 개인적·비상업적 용도로만 쓸 수 있습니다. Lyrimuse는 재생하거나 직접 검색한 곡만 묻고 카탈로그를 일괄로 내려받지 않으며, 가사 창의 곡 정보, 웹 가사, 가사 관리자, 가사 검색에서 출처 Megalobiz를 megalobiz.com의 해당 곡 가사 페이지로 연결합니다. Better Lyrics의 가사는 이 오픈 소스 브라우저 확장 프로그램의 공개 캐시에서 API 키 없이 읽어 오며, 캐시된 가사의 대부분은 원래 Apple Music에서 온 것입니다. [Unison](https://unison.betterlyrics.org/)의 가사는 API 키 없이 공개 API에서 가져옵니다. 표시할 때는 항상 ‘Lyrics from Unison’과 제출자를 밝히고, Unison이 가사를 내리면 Mac에 저장된 사본도 삭제합니다. 이 가사는 ListenBrainz, 웹 릴레이, Discord로 보내지 않습니다.
- **Lyrimuse는 독립적인 오픈 소스 프로젝트입니다.** Apple, Tencent(QQ Music), NetEase(NetEase Cloud Music), Kugou, Kuwo, Douyin(Soda Music), KKBOX, Amazon(Amazon Music), China Mobile(Migu Music), Spotify, Kaset, LX Music, Google(YouTube Music, Google 번역), Microsoft, DeepL, Niutrans, Last.fm, ListenBrainz, MusicBrainz, LRCLIB, LyricFind, Deezer, Naver(VIBE), KT(Genie), SyncPower(PetitLyrics), VNG(Zing MP3), Megalobiz, Better Lyrics, Unison, AMLL, SponsorBlock과 제휴하거나 보증을 받거나 관계가 있지 않습니다. 이들의 이름과 상표는 각 소유자에게 속하며, 여기서는 어떤 플레이어, 가사 소스, 서비스가 관련되는지 밝히기 위해서만 언급합니다.
- **Mac 밖으로 나가는 데이터는 이것이 전부입니다.** 모든 외부 요청은 로컬 감사 로그에 기록되며(호스트와 작업만 기록하고 매개변수나 자격 증명은 기록하지 않음), ‘진단 내보내기’에 이 로그가 포함됩니다. 항목을 열면 자세한 내용을 볼 수 있습니다:

<details>
<summary>가사 찾기</summary>

가사를 찾을 때는 트랙의 아티스트, 제목, 앨범(그리고 길이를 받는 소스에는 길이)을 위의 18개 가사 소스로 보냅니다. ‘가사 소스’에서 끈 소스에는 더 이상 가사를 요청하지 않으며, 이미 캐시된 가사는 계속 사용합니다. 그중 세 소스는 켜져 있는 동안 가사 제공 외의 용도로도 쓰이며, 끄면 이 요청도 멈춥니다. NetEase에는 노래가 수록된 앨범의 트랙 목록을 요청합니다. 가사를 찾은 소스가 너무 적으면 아티스트, 앨범, 제목으로 NetEase에 등록된 노래 제목도 조회하고, 그래도 찾지 못했는데 가사 텍스트가 이미 있으면 그중 최대 두 줄을 검색어로 NetEase에 보냅니다. QQ Music에는 아티스트 이름의 일반적인 표기(아티스트 이름만 보냅니다)와 노래의 QQ Music 페이지 링크 및 예비 아트워크(아티스트와 제목을 보내고, 찾은 노래의 상세 정보를 QQ Music ID로 가져옵니다)를 요청합니다. 플레이어가 아티스트를 알려 주지 않으면 제목만 보냅니다. Apple Music 카탈로그에는 노래의 ISRC 또는 Apple Music 트랙 ID로 원어 제목, 크레딧에 오른 아티스트, 가창 언어를 요청합니다. 이 요청은 익명이며 계정을 연결하지 않아도 됩니다. MusicBrainz와 iTunes Search API는 가사 소스가 아니며 켜고 끄는 스위치가 없습니다. MusicBrainz에는 아티스트 이름으로 조회합니다. 이름에 한자가 없는 새 아티스트마다 한 번 중국어 이름을 조회하고, 가사를 충분히 찾지 못했을 때는 그 아티스트의 등록된 다른 표기도 조회합니다(Last.fm의 스마트 매칭도 Last.fm 카탈로그에서 노래의 정식 항목을 찾지 못하면 같은 일을 하며, 이때 아티스트와 제목을 iTunes Search API로도 보내고, 아티스트 이름이 중국어, 일본어, 한국어이면 영어 크레딧 표기를 찾기 위해 YouTube Music 검색으로도 보냅니다). Last.fm을 연결하면 차트는 국가/지역과 링크를 얻기 위해 MusicBrainz ID로 아티스트를 조회하고, 앨범의 Spotify 링크를 얻기 위해 아티스트의 MusicBrainz ID와 앨범 이름으로 앨범을 조회합니다. 앨범을 찾으면 차트에 있는 노래의 Spotify 링크를 얻기 위해 그 Spotify 앨범 ID로 Spotify의 공개 임베드 페이지(open.spotify.com)를 요청합니다. 로그인하지 않으며, 이 역시 Last.fm을 연결했을 때만 이루어집니다.

</details>

<details>
<summary>아트워크, 아티스트 소개, 곡 정보</summary>

또한 Lyrimuse는 같은 노래의 다른 버전과 표기를 알아보기 위해 캐시에 있는 노래를 백그라운드에서 대조합니다. ISRC로 MusicBrainz에, Apple Music 트랙 ID로 Apple Music 카탈로그에, NetEase 노래 ID로 NetEase에 조회합니다. 보내는 것은 이 ID뿐이며, 가사 소스가 꺼져 있어도 진행됩니다. iTunes Search API에는 아티스트, 제목, 앨범(Apple Music 트랙 ID나 앨범 ID를 알고 있으면 그 ID)을 보냅니다. 새 노래마다 한 번 아트워크와 Apple Music 링크를 조회하고, 플레이어가 앨범을 알려 주지 않으면 앨범을 채우며, 가사를 충분히 찾지 못했을 때는 몇몇 지역 스토어에서 노래의 크레딧에 오른 아티스트와 원어 제목을 확인합니다. 앱의 아트워크와 재생 중이 아닐 때의 페이지도 아티스트 + 제목을 iTunes Search API로 보냅니다. Kaset과 Pear Desktop에서는 플레이어가 알려 준 아트워크를 YouTube Music의 이미지 서버(googleusercontent.com)에서 다운로드하고, 처음 재생하는 영상 ID마다 한 번씩 YouTube Music에 보내 팟캐스트 에피소드인지 확인합니다(팟캐스트는 노래로 취급하지 않습니다). Aeri에서는 Lyrimuse가 알아낸 영상 ID를 같은 방식으로 확인하며, Aeri의 Stream Deck 연결을 켜면 Lyrimuse는 이 Mac에 있는 Aeri 자체 포트하고만 통신합니다. LX Music의 Open API를 켜면 Lyrimuse는 이 Mac에 있는 LX Music 자체 포트하고만 통신하며, 시스템에 그 노래의 아트워크가 없을 때는 LX Music이 가리키는 아트워크를 한 번 다운로드합니다. 앨범 소개와 아티스트 소개는 Apple Music ID로 앨범과 아티스트의 공개 Apple Music 페이지를 요청하며, Apple 계정은 사용하지 않습니다. 인터페이스가 중국어이고 Apple Music에 아티스트 소개나 앨범 소개가 없으면, 노래의 NetEase Cloud Music ID로 크레딧에 오른 아티스트와 앨범을 조회한 다음 그 ID로 NetEase의 아티스트 또는 앨범 소개를 가져오며, 이때도 로그인하지 않습니다. 인터페이스가 중국어이면 노래 소개를 위해 QQ Music 노래 ID로 QQ Music에 노래의 상세 정보도 요청하며, 역시 로그인하지 않습니다. QQ Music이 재생 중일 때는 오디오북 등 말로 된 프로그램을 노래와 구분하기 위해 인터페이스 언어와 관계없이 노래마다 한 번 같은 상세 정보를 요청합니다(이런 프로그램의 자막은 계속 표시되지만 스크로블되거나 노래로 표시되지 않습니다). 아티스트의 출생일 또는 결성 시기와 장르는 아티스트 ID로 Apple Music 카탈로그에 익명으로 요청합니다. NetEase의 아티스트 및 앨범 소개, QQ Music의 노래 소개, 그리고 Apple Music 카탈로그에 보내는 이 요청은 해당 가사 소스가 꺼져 있는 동안에는 보내지 않으며, 이미 가져온 내용은 계속 표시됩니다. Apple Music에 그 앨범의 움직이는 아트워크가 없으면 QQ Music 앨범 ID를 QQ Music에 보내 움직이는 아트워크가 있는지 확인합니다. 있으면 가사 윈도우가 열려 있는 동안 QQ Music 영상 ID로 영상 주소를 요청하고, 로그인 없이 QQ Music의 영상 서버(tencentmusic.com)에서 영상을 다운로드합니다. QQ Music에도 없으면 노래의 NetEase Cloud Music ID를 NetEase에 보내 확인하며, 이때 NetEase가 계정 없는 방문자에게 부여하는 익명 게스트 신원을 사용합니다. 영상은 NetEase의 영상 서버(126.net)에서 가져옵니다. Kugou가 재생 중일 때는 노래의 웹 페이지를 찾기 위해 아티스트와 제목을 Kugou 웹 검색에 한 번 보내며, 로그인하지 않습니다. Kuwo Music이 앨범 없이 보고하는 항목을 재생 중일 때는 이야기, 오디오북 등 말로 된 콘텐츠를 알아보기 위해 아티스트와 제목을 Kuwo 검색에 보내고, 거기서 찾은 앨범 ID를 Kuwo에 한 번 보내 그 앨범의 상세 정보를 요청하며(이런 콘텐츠는 스크로블되거나 노래로 취급되지 않습니다), 로그인하지 않습니다. Bodian Music에서 재생 중일 때도 같은 목적으로 노래가 속한 앨범의 Kuwo ID를 앨범마다 한 번 Kuwo에 보내며, 역시 로그인하지 않습니다. 가사 윈도우의 Spotify Canvas 배경은 Spotify가 Mac에 저장한 캐시를 읽기만 하고 Spotify에 아무것도 요청하지 않습니다. 그곳에서 찾은 영상은 Spotify의 CDN(canvaz.scdn.co)에서 한 번 다운로드하며, 이때 영상 주소만 보냅니다. 앨범 소개와 아티스트 소개를 위해 아티스트 이름과 앨범 이름으로 YouTube Music에서 앨범을 검색하고(Kaset이나 웹의 YouTube Music에서 재생한 노래는 플레이어가 알려 준 앨범 ID와 아티스트 ID를 사용) 앨범과 아티스트 페이지의 Wikipedia 설명을 가져올 수도 있습니다. Soda Music에서 재생한 노래는 Soda Music이 알려 준 ID로 앨범과 아티스트의 공개 공유 페이지를 요청합니다. 둘 다 계정이 필요 없습니다. 인터페이스가 중국어이면, Bodian Music에서 재생한 노래와 LX Music이 Kuwo에서 재생하는 노래는 노래의 Kuwo ID를 Kuwo에 보내 앨범 ID와 아티스트 ID를 조회한 다음 그 ID로 앨범과 아티스트 소개를 요청하며, 역시 로그인하지 않습니다. Kugou Music에서 재생한 노래는 엔진이 재생 중인 파일이 어느 앨범에 속하는지 Kugou에 한 번 묻습니다. 인터페이스가 중국어이면 그 앨범 ID로 Kugou의 앨범 소개를, 앨범 아티스트의 ID로 아티스트 소개를 요청하며, 이때도 로그인하지 않습니다.

</details>

<details>
<summary>번역</summary>

기계 번역 대체 기능(기본값은 꺼짐이며, 기기 내 Apple 번역을 사용할 수 없을 때만 사용)은 **가사 텍스트 자체**를 여러 덩어리로 나누어 먼저 Google 웹 번역 엔드포인트로 보내고, 그래도 번역되지 않은 부분은 MyMemory로 보냅니다. MyMemory 요청에는 무작위로 생성한 이메일 매개변수가 포함되며, 사용자의 이메일은 절대 사용하지 않습니다. Bergamot 번역 모델(기능은 기본적으로 꺼짐)은 Mozilla 서버에서 다운로드하며, 이때 IP 주소와 선택한 언어가 전달됩니다. 위 순서는 기본값입니다. ‘번역 소스’에서 순서를 바꾸고 하나씩 켜거나 끌 수 있으며, 온라인 소스를 모두 끄면 번역을 위해 가사를 보내지 않습니다. Microsoft Translator, DeepL, Niutrans도 같은 목록에 있고 기본적으로 꺼져 있습니다. 켜면 차례가 되었을 때 가사 텍스트가 입력한 API 키와 함께 그 서비스로도 전송됩니다. API 키는 macOS 키체인에 저장됩니다. 같은 목록의 Google 번역에는 본인의 Google Cloud Translation API 키도 입력할 수 있습니다. 입력하면 Google 차례가 되었을 때 가사 텍스트와 키가 먼저 Cloud Translation API(translation.googleapis.com)로 전송되고, 키가 거부되거나 연결되지 않을 때만 Google 웹 번역 엔드포인트로 전송됩니다. 이 키도 키체인에 저장됩니다. 「AI 모델」 행도 기본적으로 꺼져 있으며, 켜면 가사 텍스트(API 키를 입력했다면 키도)를 입력한 OpenAI 호환 주소(OpenAI, Gemini, Claude, DeepSeek, OpenRouter, Groq 등)로 보냅니다. 이 Mac에서 실행 중인 모델(Ollama, LM Studio)을 지정하면 가사는 Mac 밖으로 나가지 않습니다. 이 키도 키체인에 저장됩니다.

</details>

<details>
<summary>뮤직비디오 구간, 도메인 조회, 업데이트 확인</summary>

YouTube Music에서 뮤직비디오가 재생되는 동안에는 가사를 화면과 맞추기 위해 영상 ID의 SHA-256 해시 앞 네 글자를 SponsorBlock에 보내 영상의 음악이 아닌 구간을 찾습니다. SponsorBlock은 이것만으로 어떤 영상인지 알 수 없습니다. 시스템 DNS가 가사 소스의 도메인을 확인하지 못하면 Cloudflare(1.1.1.1)와 Google(8.8.8.8)을 통한 DNS-over-HTTPS로 확인합니다. 정보 페이지는 GitHub API에 스타 수를 최대 6시간에 한 번, 베타 업데이트를 받도록 선택한 경우에는 릴리스 목록을 최대 1시간에 한 번 요청합니다. 업데이트 확인은 GitHub Releases 또는 개발자의 미러 dl.yudaotor.me에서 appcast와 업데이트를 가져오며(소프트웨어 업데이트 › 업데이트 소스, 자동이면 중국 본토에서 미러를 먼저 씁니다) 시스템 프로필은 보내지 않습니다. 내장 API Key로 Last.fm에 연결되어 있고 그 키가 Pro이면, Last.fm 페이지가 최대 6시간에 한 번 같은 미러에서 작은 파일을 읽어 Pro 만료일을 표시합니다. 이 요청에는 사용자에 관한 정보가 담기지 않습니다.

</details>

<details>
<summary>익명 사용 데이터</summary>

‘익명 사용 데이터 보내기’는 기본적으로 켜져 있습니다(설정 › 정보 › 진단 및 데이터, 첫 실행 시의 시작 화면에도 같은 스위치가 있습니다). 하루에 최대 한 번, 개발자 자신의 서버(Cloudflare Worker인 telemetry.yudaotor.me)로 Mac에서 생성한 무작위 설치 ID, 새로 설치했는지 이전 버전에서 업데이트했는지, Lyrimuse와 macOS 버전, 칩, Mac 모델 식별자(`Mac17,3` 등)와, 내장 디스플레이에 노치가 있으면 그 크기, 디스플레이의 터치 지원 여부, 노치 근처에서 일반 윈도우보다 위에 있는 시스템 윈도우의 레이어, 위치, 크기(이름은 Apple 자체 프로세스만 보냄), 인터페이스 언어와 시스템 언어, macOS 설정의 지역, 켜져 있는 기능(표시 방식, 선택한 플레이어, 꺼 둔 내장 가사 소스, 선택한 매칭 알고리즘, 번역 및 발음 스위치, ‘Dock에 표시’·‘로그인 시 실행’·‘베타 업데이트’가 켜져 있는지, Last.fm 같은 계정의 연결 여부, 신뢰한 서드파티 플레이어와 브라우저(번들 ID만), 웹 플레이어로 연결한 플랫폼, Homebrew로 설치했는지 직접 내려받았는지, 단어별 타이밍을 어떤 형식(TTML, YRC 등)으로 저장하는지, 기본값에서 바꾼 설정의 이름(바꾼 값은 보내지 않음), 메뉴 막대 아이콘 스타일처럼 여러 항목 중 하나를 고르는 설정에서 고른 항목, 노치 가사의 너비·펼친 너비·글자 크기가 속한 구간, 선택한 플레이어에 없는 권한), 소프트웨어 업데이트 상태(자동 확인과 자동 다운로드 및 설치가 켜져 있는지, 다운로드된 업데이트가 얼마나 기다리고 있는지, 마지막 업데이트 확인 결과, 마지막 확인과 마지막 다운로드에 어느 업데이트 소스를 썼는지와 설정된 업데이트 소스, Lyrimuse가 응용 프로그램 폴더, 디스크 이미지, macOS가 임시 위치로 옮긴 사본, 그 밖의 위치 중 어디에서 실행되는지[경로는 보내지 않음], 이번에 얼마나 오래 실행 중인지), 이전 날짜에 어떤 플레이어로 음악을 재생했는지, 앱이 몇 번 응답 없음 상태가 되었는지(하루 처음 몇 번은 개요도: 멈춘 시간, 실행이나 잠자기 해제 후 경과 시간, 마지막으로 쓴 플레이어, 열려 있던 Lyrimuse 윈도우, 설정이 열려 있었다면 표시 중이던 페이지와 멈춘 동안 그 페이지의 레이아웃이 실행된 횟수, 시스템 온도 상태와 메모리 압력, 그동안 Lyrimuse가 디스크에서 메모리 페이지를 다시 읽어 온 횟수, 그 순간 Lyrimuse가 쓰던 메모리 양(구간으로만), 그동안 메인 스레드가 사용한 CPU 시간, 메인 스레드가 무언가를 기다리고 있었는지 또는 CPU 차례를 기다리고 있었는지와 그 우선순위, Lyrimuse 자체의 멈춤 감지가 얼마나 늦게 실행됐는지, 디버그 링크로 일부러 일으킨 테스트용 멈춤인지, 화면이 잠겨 있거나 꺼져 있었는지, 마지막 잠금 해제 후 경과 시간, macOS가 Lyrimuse의 우선순위를 낮췄는지, 메인 스레드 호출 스택[시스템 함수 이름과 Lyrimuse 안의 코드 오프셋], 실행 중인 프로그램의 빌드 ID, 복구되지 않은 멈춤은 다른 스레드 최대 4개의 호출 스택[같은 형식, 스레드 또는 큐 이름 포함]), 그중 화면이 잠겨 있거나 우선순위가 낮아져 있던 동안의 횟수, Lyrimuse 윈도우의 레이아웃 계산이 끝없이 반복되어 macOS가 끊은 횟수(어느 윈도우인지, 클래스 이름, 레이아웃 단계), 가사 윈도우를 열거나 가사를 직접 고르거나 싱크를 조정하거나 가사 카드를 공유하거나 가사를 노래 파일에 쓰거나 노치 가사를 펼친 횟수(펼친 횟수는 그중 손가락으로 탭한 횟수도), 재생한 곡 가운데 단어 단위·줄 단위·텍스트만 있는 가사를 받은 곡과 연주곡, 가사를 찾지 못한 곡이 각각 몇 곡인지, 찾지 못한 곡 가운데 응답한 가사 소스가 없었던 곡, 소스에 곡은 있지만 가사가 없는 곡, 어느 소스에도 없는 곡이 각각 몇 곡인지, 단어 단위·줄 단위·텍스트만 있는 가사가 어느 가사 소스에서 왔는지, 단어 단위·줄 단위 가사를 이 Mac에서 읽었는지 온라인에서 가져왔는지, 가사가 있는 곡을 가사로 판정한 언어별 곡 수를 보냅니다. Lyrimuse나 가사 엔진이 충돌하면 충돌 요약(예외 유형과 시그널, macOS가 밝힌 종료 이유(경로는 제거되며 윈도우 위치와 크기가 들어 있을 수 있음), 발생한 날짜, 스택의 함수 이름(경로는 제거됨), 충돌한 프로그램의 빌드 ID, 열려 있던 Lyrimuse 윈도우의 종류, 설정이 열려 있었다면 표시 중이던 페이지, 디버그 링크로 일부러 일으킨 테스트 충돌인지 여부)도 보냅니다. 이전 날짜의 활동과 함께, Lyrimuse와 가사 엔진이 날마다 쓴 최대 메모리와 평소 메모리 사용량, 실행 1시간당 쓴 CPU 시간, 가사 윈도우와 설정 윈도우가 날마다 화면에 보인 시간도 구간(예: 200–400 MB)으로만 보내며 정확한 값은 보내지 않습니다. 플레이어별 가사 타이밍 오프셋도 구간으로만 보냅니다: 그 플레이어에서 시간 정보가 있는 가사를 표시한 곡 수, 곡마다 최종 오프셋이 그날 직접 조정한 것인지, 이전에 맞춘 값을 그대로 쓴 것인지, 라디오 방송국용인지, 가사를 앞당기는지 늦추는지와 그 크기(0.3초 미만, 0.3–1초, 1–3초, 3초 이상), 그리고 설정에서 그 플레이어에 적용되는 타이밍 오프셋의 구간이며, 정확한 값은 보내지 않습니다. 노래 파일에 가사를 쓸 때 어떻게 됐는지도 하루 단위로 세어 보냅니다(‘노래 파일에 자동으로 쓰기’와 ‘노래 파일에 쓰기…’는 따로 셉니다): 쓰기에 성공한 횟수, 다른 앱이 쓴 가사를 바꾼 횟수, 건너뛰거나 실패한 횟수이며, 이유는 종류만(예: 파일이 클라우드 저장소에 있음, 지원하지 않는 형식) 보내고, 형식이나 태그에 쓸 수 없을 때는 파일 확장자(예: M4P)도 보내며, 파일 이름이나 경로는 보내지 않습니다. 새로 설치한 날(업데이트 후가 아닌)에는 그날의 요약을 한 번만 보냅니다: 설정 안내가 어디까지 진행됐고 끝까지 마쳤는지, 플레이어를 감지했는지, 곡을 재생했는지, 가사가 표시됐는지, 가사 윈도우를 열었는지, 재생한 곡 수와 그중 가사를 찾지 못한 곡 수(구간으로만), 안내에서 요청한 각 권한을 허용했는지·거부했는지·요청했지만 아직 답이 없는지·건너뛰었는지입니다. 노래 제목, 아티스트, 앨범, 로컬 경로, 계정 이름, 자격 증명은 절대 보내지 않으며, 서버는 IP 주소를 보관하지 않고 Cloudflare가 IP 주소에서 추정한 국가 또는 지역만 보관합니다. 끄면 아무것도 보내지 않습니다.

</details>

<details>
<summary>연결한 계정: Last.fm, ListenBrainz, Discord</summary>

그 밖에는 사용자가 직접 연결한 서비스뿐입니다: Last.fm, ListenBrainz, 푸시 알림 플랫폼, 선택 사항인 웹 릴레이(인기 아티스트 Top 10 페이지는 Deezer에서 아티스트 이미지를 조회합니다). Discord 설정에서 ‘Discord에 표시’를 켜면 제목, 아티스트, 앨범, 플레이어 이름, 재생 진행 상황, 아트워크 URL, 노래와 아티스트 링크(켠 경우 지금 부르는 가사 줄과 버튼 링크도)가 Mac의 Discord 앱에 전달되고, Discord 앱이 이를 프로필에 표시합니다. 아트워크는 가능하면 플레이어 자체가 제공하는 것, 사용자의 웹 릴레이에 이미 있는 것, 또는 NetEase Cloud Music, QQ Music, Apple Music에 있는 같은 이미지를 사용합니다(엔진이 플레이어 자체 아트워크로 바꿀 때는 같은 이미지인지 확인하기 위해 그 이미지의 썸네일을 한 번 다운로드합니다). 그렇지 않으면 Apple Music 트랙 ID나 앨범 ID(또는 아티스트 + 제목)로 iTunes에서 조회하며, 다른 것이 없는 영상은 YouTube 썸네일 URL을 사용합니다. Apple Music에서는 아티스트 페이지를 얻기 위해 릴레이에 이미 아트워크가 있어도 트랙 ID 조회를 실행합니다. 연결하면 설정에 표시되는 Discord 아바타(그리고 아바타 장식을 쓰고 있다면 미리보기용 장식)를 Discord의 이미지 서버(cdn.discordapp.com)에서 다운로드하며, 설정의 Discord 페이지가 열려 있는 동안에는 미리보기를 그리기 위해 상태에 있는 URL에서 아트워크를 다운로드합니다.

</details>

<details>
<summary>아트워크가 작을 때 더 선명한 것으로 바꾸기</summary>

플레이어 자체 아트워크가 작을 때 엔진은 NetEase Cloud Music, QQ Music, Apple Music의 일치하는 아트워크, 플레이어 자체가 보관하는 아트워크(KKBOX와 Amazon Music의 이미지 서버, LX Music과 Bodian Music 아트워크의 출처인 Kuwo와 Migu의 이미지 서버 포함), 가사 소스 결과에 딸린 아트워크(Kugou, Soda Music, Deezer의 이미지 서버 등)의 썸네일을 다운로드해 같은 이미지인지 확인합니다. 아트워크 URL에 크기가 나와 있지 않으면 크기를 읽기 위해 이미지의 앞부분도 가져옵니다. 보내는 것은 이미지 URL뿐입니다.

</details>

<details>
<summary>웹 가사와 OBS 출력</summary>

‘웹 가사’나 ‘OBS 출력’을 켜면(둘 다 기본값은 꺼짐) Lyrimuse가 이 Mac에서 페이지를 제공합니다(변경하지 않았다면 포트 3939와 3940). ‘로컬 네트워크 접근 허용’을 켜기 전까지는 이 Mac에서만 열 수 있으며, 켠 다음에는 링크(무작위 키 포함)를 가진 같은 네트워크의 기기가 현재 가사, 아트워크, 진행 상황을 볼 수 있고, ‘원격 제어 허용’을 켜면 재생도 제어할 수 있습니다. 이 기능이 스스로 외부로 무언가를 보내지는 않습니다.

</details>

<details>
<summary>사용자 지정 가사 소스</summary>

사용자 지정 가사 소스(실험실, 기본으로는 하나도 없음)를 추가하고 켜면, 가사를 찾을 때 노래의 제목, 아티스트, 앨범, 길이, 알려진 경우 ISRC와 함께 인터페이스 언어, 선택한 번역 언어, 알려진 경우 노래의 언어가 추가한 각 스크립트에 전달됩니다. 스크립트는 자신이 선언한 호스트로만 요청을 보낼 수 있으며, 무엇을 보낼지는 스크립트가 결정합니다. 스크립트는 트랙 ID를 받겠다고 선언할 수도 있습니다. 추가하기 전에 표시되는 ‘트랙 ID’ 행에 스크립트가 요청하는 종류가 나오며, 확인하면 재생 중인 노래와 그 뒤에 이어질 노래의 가사를 찾을 때 플레이어가 제공하는 해당 ID도 그 스크립트에 전달됩니다. 종류는 Apple Music 카탈로그의 트랙 ID, Spotify 트랙 ID, YouTube 비디오 ID, Amazon Music ASIN, 그리고 NetEase, QQ Music, Soda Music, Kugou, Kuwo, KKBOX 각각의 노래 ID까지 열 가지입니다. 스크립트가 선언했고 그 시점에 Lyrimuse가 알고 있는 것만 전달됩니다. 이 ID는 플레이어와 플레이어가 이 Mac에 저장해 둔 데이터에서 가져오며, Lyrimuse가 이를 위해 따로 요청을 보내지는 않습니다. 스크립트는 받은 ID의 종류로 그 노래가 어느 서비스에서 재생되고 있는지도 알 수 있습니다. ISRC로도 같은 것을 알 수 있습니다. 플레이어에서 ISRC를 얻을 수 있는 경우는 Spotify와 Amazon Music뿐이기 때문입니다. 스크립트는 다른 가사 소스가 찾은 ID를 받겠다고 선언할 수도 있으며, 이는 ‘다른 소스의 ID’ 행에 표시됩니다. 확인하면 같은 조회에서 내장 NetEase 및 QQ Music 소스가 그 조회 중에 해당 노래에 대해 찾은 노래 ID도 전달됩니다. 해당 소스가 꺼져 있거나 노래를 찾지 못한 경우에는 전달되지 않으며, Lyrimuse가 이를 위해 추가로 요청을 보내지도 않습니다. 그 밖의 조회(아티스트 이름이나 제목의 다른 표기로 다시 찾기, 백그라운드 조회, 수동 검색, ‘테스트’ 버튼)에서는 지금처럼 위의 노래 정보만 전달됩니다. 트랙 ID를 제공하고 싶지 않다면 이를 선언한 스크립트를 추가하지 않거나, 해당 소스를 끄거나 삭제하면 됩니다. 스크립트는 이미 자신의 가사를 사용 중인 노래의 가사를 다시 가져오도록 요청할 수 있습니다(예: 더 많은 내용을 제공하기 시작한 경우). 그런 노래가 다음에 재생되면 Lyrimuse는 위의 노래 정보와 이전에 스크립트가 그 노래에 대해 반환한 검색 결과를 보내 가사를 다시 가져옵니다. 스크립트가 반환하는 가사에는 선언한 호스트에 있는 아트워크 주소를 함께 담을 수 있습니다. Lyrimuse가 이 주소에서 이미지를 다운로드하는 경우는 다른 곳에서 아트워크를 찾지 못해 이를 아트워크로 사용할 때, 그리고 플레이어가 제공한 아트워크가 작아서 같은 이미지의 더 선명한 사본인지 확인할 때이며, 그렇다면 이 사본을 대신 사용합니다. 가사 관리자도 스크립트의 결과 옆에 아트워크를 표시할 때(예: 가사 검색) 이를 다운로드합니다. 이러한 다운로드는 모두 선언한 호스트에만 연결하며, 소스가 꺼져 있을 때는 하지 않습니다. 이 주소 자체는 ListenBrainz와 Discord로 보내지 않으며, 웹 릴레이에는 엔진이 다운로드해 사용자의 릴레이에 올린 사본이 표시됩니다. 스크립트는 설정 항목을 선언할 수 있으며, 소스의 세부 정보 패널에서 입력합니다. 텍스트 값은 암호화되지 않은 채 이 Mac에 저장되고 스크립트가 읽을 수 있습니다. 인증 정보는 로그인 키체인에 저장되며(소스마다 항목 하나, 소스를 제거하면 함께 삭제됨), Lyrimuse는 그 값을 스크립트에 전달하지 않고 스크립트가 지정한 대로 선언된 호스트로 가는 요청의 헤더에만 넣습니다. 스크립트는 폴더를 읽겠다고 선언할 수도 있습니다. 폴더를 선택하면 스크립트는 그 폴더와 두 단계 아래까지의 하위 폴더에 있는 .lrc, .ttml, .txt 파일의 이름(하위 폴더 이름 포함), 크기, 수정 시간, 내용을 읽을 수 있고, 이를 선언한 호스트로 보낼 수도 있습니다. 폴더의 위치와 그 안의 다른 파일은 스크립트에 전달되지 않습니다. ‘URL 붙여넣기…’로 소스를 추가하면 Lyrimuse가 입력한 https URL에서 스크립트를 다운로드합니다. 업데이트를 확인할 때는 스크립트가 지정한 업데이트 URL(지정하지 않았다면 추가할 때의 URL)에서 한 번 더 다운로드합니다. 이는 ‘업데이트 확인’ 또는 ‘업데이트…’를 클릭할 때, 그리고 ‘자동으로 업데이트 확인’이 켜져 있는 동안(기본값은 켜짐) 켜져 있거나 자동으로 꺼진 소스마다 하루에 최대 한 번 이루어집니다. 이 요청들에는 Lyrimuse의 버전 번호만 담기며 쿠키, 계정, 노래 및 기기 정보, 설치된 스크립트의 버전은 포함되지 않습니다. 익명 사용 데이터에는 이러한 스크립트의 이름, 주소, 호스트가 포함되지 않으며, 스크립트에서 가져온 가사는 하나의 항목으로 합산됩니다.

</details>

## 프로젝트 구성

이 저장소는 앱입니다:

- [`lyrimuse/`](lyrimuse) — 앱 본체(Swift, SwiftUI + AppKit)
- [`lyrimuse-engine/`](lyrimuse-engine) — 가사와 아트워크를 찾아 앱에 전달하는 백그라운드 엔진(Go). 자동으로 빌드되어 앱에 포함됩니다

<details>
<summary>선택 사항인 웹 페이지: 두 개의 자매 저장소</summary>

선택 사항인 웹 기능은 두 개의 자매 저장소에 있으므로, 앱을 건드리지 않고 어느 쪽이든 포크할 수 있습니다:

| 저장소 | 역할 |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | 공유할 수 있는 ‘지금 재생 중’ 웹 페이지 자체와 바로 포크할 수 있는 템플릿 |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | 그 뒤에서 동작하는 Cloudflare Worker 릴레이 + 실시간 README 배지, 처음부터 따라 할 수 있는 전체 설정 가이드 포함 |

```
this repo (app + engine)  ──push──▶  nowplaying-workers (relay)  ◀──read──  nowplaying (web page)
```

</details>

## 크레딧

Mac의 데스크탑 가사가 어떤 모습일 수 있는지 보여 준 [LyricsX](https://github.com/ddddxxx/LyricsX)에 감사드립니다.

<details>
<summary>Lyrimuse의 기반이 된 오픈 소스 프로젝트와 커뮤니티 데이터</summary>

- [media-control](https://github.com/ungive/media-control)과 [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter): macOS에서 재생 중인 항목 읽기
- [Sparkle](https://github.com/sparkle-project/Sparkle): 앱 내 업데이트
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts): 전역 단축키
- [OpenCC](https://github.com/BYVoid/OpenCC): 간체 / 번체 중국어 변환
- [rime-cantonese](https://github.com/rime/rime-cantonese): 광둥어 Jyutping
- [taibun](https://github.com/andreihar/taibun), [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase): 민난어 Tâi-lô
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db): 커뮤니티가 만든 단어별 가사
- [LRCLIB](https://lrclib.net): 공개 싱크 가사 데이터베이스
- [Better Lyrics](https://better-lyrics.boidu.dev/): 오픈 소스 브라우저 확장 프로그램의 공개 가사 캐시
- [Unison](https://unison.betterlyrics.org/): 사용자가 함께 만드는 공개 가사 데이터베이스. 데이터는 Unison Community License 1.0에 따라 사용합니다
- [SponsorBlock](https://sponsor.ajay.app): 뮤직비디오의 음악이 아닌 구간

</details>

라이선스 전문은 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)에 있습니다.
