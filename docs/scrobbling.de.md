# Wie Lyrimuse zu Last.fm und ListenBrainz scrobbelt

*[English](scrobbling.md) · [简体中文](scrobbling.zh-CN.md) · [日本語](scrobbling.ja.md) · [한국어](scrobbling.ko.md) · [Español](scrobbling.es.md) · [Français](scrobbling.fr.md) · **Deutsch** · [Italiano](scrobbling.it.md) · [Português (Brasil)](scrobbling.pt-BR.md) · [Tiếng Việt](scrobbling.vi.md) · [Русский](scrobbling.ru.md) · [Українська](scrobbling.uk.md) · [ไทย](scrobbling.th.md) · [Türkçe](scrobbling.tr.md) · [हिन्दी](scrobbling.hi.md)*

Lyrimuse kann deine Wiedergaben an Last.fm, an ListenBrainz oder an beide übermitteln. Ob eine Wiedergabe zählt, entscheiden für beide Dienste die Regeln in §1, und beide bekommen sie aus derselben Abfrage deines Players. Jeder Dienst hat seinen eigenen Sendezeitpunkt, seinen eigenen Schalter für kurze Titel, seine eigene Player-Liste und seinen eigenen Abgleichmodus. §2, §4 und §5 betreffen nur Last.fm; §7 beschreibt ListenBrainz.

## 1. Wann eine Wiedergabe zählt

Eine Wiedergabe wird übermittelt, sobald **alle** diese Bedingungen erfüllt sind:

| Regel | Wert |
|---|---|
| Lange genug gehört | die Hälfte des Titels, höchstens 240 s – oder 240 s, wenn die Länge unbekannt ist. Jeder Dienst kann später senden – siehe §1b |
| Titel ist lang genug | `≥ 30s` (Titel unbekannter Länge werden durchgelassen). Abschaltbar – siehe §1a |
| Keine Werbung | Werbepausen bei Spotify werden erkannt und übersprungen |

Die Wiedergabe wird alle 5 Sekunden abgefragt, und die verstrichene Zeit wird nach der realen Uhrzeit gezählt: Pausieren hält die Zählung an, und Vorspulen bläht sie nicht auf. Liegen zwei Abfragen mehr als 60 Sekunden auseinander – der Mac war im Ruhezustand oder die Engine wurde neu gestartet –, wird diese Lücke verworfen statt angerechnet.

Diese Schwellen entsprechen den [Scrobbling-Richtlinien von Last.fm](https://www.last.fm/api/scrobbling).

### 1a. Titel unter 30 Sekunden

Einstellungen → Last.fm → *Regeln* → **Titel unter 30 Sekunden scrobbeln** (`scrobble_short_tracks`, standardmäßig **aus**). Die Last.fm-Regel *„The track must be longer than 30 seconds“* (der Titel muss länger als 30 Sekunden sein) ist eine clientseitige Regel – der Server lehnt kurze Titel nicht ab und hat keinen Ignorier-Code für „zu kurz“ –, und alle gängigen Scrobbler halten sich daran, also standardmäßig auch Lyrimuse. Schaltest du die Option ein, zählen kurze Titel, sobald sie die Hälfte-Regel erfüllen (ein 20-Sekunden-Titel braucht 10 Sekunden). Dieser Schalter gilt nur für Last.fm. ListenBrainz hat einen eigenen, **Titel unter 30 Sekunden senden** (§7b), ebenfalls standardmäßig aus.

### 1b. Scrobble-Zeitpunkt

Einstellungen → Last.fm → *Regeln* → **Scrobbeln bei** (`lastfm_scrobble_point`, standardmäßig **50 %**). Wie weit ein Titel gespielt sein muss, bevor er zu Last.fm gescrobbelt wird:

| Einstellung | Wert | Gescrobbelt, wenn |
|---|---|---|
| **50 %** (Standard) | `50` | die Last.fm-Regel oben erfüllt ist: die Hälfte des Titels, höchstens 4 Minuten |
| 75 % / 90 % | `75` / `90` | 75 % / 90 % der Titellänge gespielt wurden – nur die tatsächlich gespielte Zeit, ohne 4-Minuten-Grenze |
| Titelende | `end` | der Titel bis zum Ende durchläuft; Vorspulen zählt nicht |

Die Last.fm-Regel ist eine Untergrenze, deshalb gibt es keine Einstellung unter 50 %. Diese Einstellung gilt nur für Last.fm: ListenBrainz hat ein eigenes **Senden bei** mit denselben vier Optionen (§7b), und das Web-Relay übermittelt immer bei 50 %. Ein Titel, der vor dem Zeitpunkt übersprungen wird, sendet nichts an diesen Dienst – das ist die Einstellung, die ihre Arbeit tut, kein verlorener Scrobble. Titel unbekannter Länge folgen der Standardregel.

*Titelende* wird beim Titelwechsel anhand der zuletzt beobachteten Wiedergabeposition beurteilt: Innerhalb von 12 Sekunden vor dem Ende (bei kurzen Titeln 10 % der Länge) gilt der Titel als durchgespielt, sodass Überblenden im Player oder ein lückenloser Übergang den Scrobble nicht zurückhält.

## 2. Was an Last.fm gesendet wird

`track.scrobble` schreibt den dauerhaften Eintrag in deinen Verlauf; `track.updateNowPlaying` setzt die Anzeige „hört gerade“ und speichert nichts.

| Feld | `track.scrobble` | `track.updateNowPlaying` |
|---|---|---|
| `artist` | ✅ | ✅ |
| `track` | ✅ | ✅ |
| `timestamp` | ✅ | — |
| `album` | wenn nicht leer | wenn nicht leer |
| `duration` | wenn bekannt | wenn bekannt |

Sonst erreicht nichts Last.fm. Die API akzeptiert bei einem Scrobble auch `mbid`, `albumArtist`, `trackNumber`, `chosenByUser`, `streamId` und `context`; Lyrimuse sendet nichts davon.

## 3. Was nicht umgeschrieben wird

Im Modus *Original* werden bei beiden Diensten Künstler-, Titel- und Albumnamen genau so übermittelt, wie der Player sie gemeldet hat. (*Smart* und *Eigene* können bei beiden Diensten die Namen ändern – siehe §4 und §7c.)
Die einzige Verarbeitung ist das Bereinigen unsichtbarer Zeichen: Geschützte und vollbreite Leerzeichen werden zu normalen Leerzeichen, Nullbreitenzeichen und BOMs werden entfernt, mehrere Leerzeichen hintereinander werden zu einem zusammengefasst, und Leerzeichen am Anfang und Ende werden abgeschnitten. Ohne diesen Schritt legt ein unsichtbares geschütztes Leerzeichen auf Last.fm einen eigenen Künstlereintrag an.

Nichts Sichtbares wird verändert – weder Groß- und Kleinschreibung noch traditionelles oder vereinfachtes Chinesisch, weder Untertitel in Klammern noch Angaben mehrerer Künstler. `PRINCE` bleibt `PRINCE`, `無所謂` bleibt `無所謂`, und `一口 (The Day You Left Me)` behält seinen Untertitel.

Warum bestehende Installationen bei *Original* bleiben und *Smart* nur einen Eintrag nimmt, den der Katalog schon führt (§4):

- Genau das hat Lyrimuse früher getan. Eine Prüfung einer echten Bibliothek mit rund 2.500 Titeln fand etwa 200 umgeschriebene Künstlernamen, darunter `USA for Africa` → `Xtc Planet` und `LBI利比` → `Safehse`. Scrobbles, die bereits auf einer öffentlichen Last.fm-Künstlerseite stehen, lassen sich nachträglich nicht mehr korrigieren – die Korrekturdatenbank ist eingefroren.
- Der Scrobbling-Leitfaden von Last.fm sagt gleich zweimal: *„Do not use the corrections returned by the now playing service as input for the scrobble request, unless they have been explicitly approved by the user.“* (Verwende die vom Now-Playing-Dienst zurückgegebenen Korrekturen nicht als Eingabe für die Scrobble-Anfrage, sofern der Nutzer sie nicht ausdrücklich bestätigt hat.) Das Flag `autocorrect` ist [als veraltet dokumentiert](https://support.last.fm/t/scrobbles-of-japanese-artists-getting-separated-by-romanization-of-their-name/119906).
- Von neun untersuchten Open-Source-Scrobblern (Web Scrobbler, Pano Scrobbler, Navidrome, Maloja, rescrobbled, mpdscribble, mpdas, Koito, multi-scrobbler) schreibt keiner standardmäßig Künstlernamen anhand einer externen Abfrage um.

## 4. Abgleichmodus

Dieser Abschnitt betrifft Last.fm. ListenBrainz nutzt dieselben Modi, denselben Katalogabgleich und dieselbe Schreibweise (§7c).
Einstellungen → Last.fm → *Regeln* → **Abgleichmodus** (`lastfm_match_mode` in `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-features.json`):

| Modus | Wert | Wirkung |
|---|---|---|
| **Smart** (Standard bei Neuinstallationen) | `smart` | Sucht den Eintrag dieses Titels im Last.fm-Katalog und sendet Künstler und Titel dieses Eintrags (siehe unten) |
| Eigene | `custom` | Du wählst, welche Teile sich ändern dürfen – siehe unten |
| **Original** (Standard bei bestehenden Installationen) | `raw` | Genau das, was der Player meldet, ohne Netzwerkzugriff |

*Eigene* fügt zwei Zeilen hinzu, eine pro Feld:

| Zeile | Option | Wirkung |
|---|---|---|
| **Titel** | Abgleich | Der Titel darf durch die Schreibweise des Katalogeintrags ersetzt werden, und ` - Single` / ` - EP` fällt beim Album weg (`lastfm_match_track`) |
| | Original | Der Titel wird wie gemeldet gesendet |
| **Künstler** | Abgleich | Der Künstler darf durch die Schreibweise des Katalogeintrags ersetzt werden (`lastfm_match_artist`) |
| | Nur erster | Kürzt eine gemeinsame Künstlerangabe auf den ersten Künstler (`Khalil Fong & Fiona Sit` → `Khalil Fong`) – reine Zeichenkettenverarbeitung, ohne Netzwerkzugriff (`lastfm_match_first_artist_only`) |
| | Original | Der Künstler wird wie gemeldet gesendet |

Ist *Abgleich* nur in einer der beiden Zeilen gewählt, **wird ein Treffer nur übernommen, wenn das andere Feld bereits übereinstimmt** – sonst entstünde eine Kombination, die es im Katalog nicht gibt, und die Wiedergabe landete wieder auf einem Geistereintrag mit einem einzigen Hörer: dir.

*Nur erster* unterscheidet sich von *Abgleich*: Es greift **nur, wenn nichts abgeglichen wurde**. Eine abgeglichene Schreibweise ist bereits der Eintrag, den Last.fm kennt, und sie zu kürzen würde daraus einen Eintrag machen, den es nicht gibt – `Hall & Oates / Maneater` (800.000 Hörer) würde zu `Hall`. Titel *Original* mit Künstler *Nur erster* entspricht deshalb Byte für Byte dem früheren Modus *Nur erster*, weiterhin ohne Netzwerkzugriff.

*Original* bleibt überall dort Standard, wo bereits eine `lyrimuse-features.json` existiert, denn das Kürzen einer Künstlerangabe lässt sich nicht rückgängig machen – es entfernt Fiona Sit aus deinem Verlauf. Die gleichnamige Option von Navidrome (`Lastfm.ScrobbleFirstArtistOnly`) ist ebenfalls standardmäßig aus.

Das Aufteilen ist zurückhaltend: `/` wird getrennt von `,` und `&` behandelt, sodass `K/DA` und `AC/DC` nicht in `K` und `AC` zerlegt werden.

### Smart-Modus

Was der Player meldet und wie der Last.fm-Katalog dieselbe Aufnahme nennt, sind oft nicht dieselben Zeichen, und unverändert übermittelt landet die Wiedergabe auf einem „Geistereintrag“ – keine MBID, kein Album, Dauer null, ein einziger Hörer: du. Gemessen an David Taos 《那个女孩》: Der Player meldet `陶喆, 卢广仲 / 那个女孩`, was Last.fm gar nicht kennt; die vereinfachte Form `陶喆 / 那个女孩` hat 126 Hörer; und der eigentliche Eintrag des Titels ist die traditionelle Form **`陶喆 / 那個女孩` – 889 Hörer, 4.580 Wiedergaben, mit Katalogdauer**. Das Last.fm-eigene `autocorrect` hilft nicht: Es ordnet traditionelles und vereinfachtes Chinesisch einander nicht zu.

Deshalb schlägt *Smart* den Titel vor dem Übermitteln nach:

1. `track.getInfo` wie gemeldet. **Hat der Eintrag eine MBID**, wird nichts angefasst, für immer. Eine MBID ist das stärkste Zeichen für eine echte Katalogidentität, und sie verhindert, dass eine korrekt angegebene Zusammenarbeit (Hall & Oates) wegen „mehr Hörern“ auf eine Solo-Seite verschoben wird.
2. Andernfalls werden Treffer aus **genau drei Quellen** gesammelt: wie gemeldet, der erste angegebene Künstler und Einträge dieses Künstlers, deren Titel sich auf denselben Schlüssel zurückführen lässt (`artist.getTopTracks`, bereits nach Hörern sortiert).
3. Unter den Treffern, die Last.fm tatsächlich im Katalog hat (eine MBID, ≥ 500 Hörer oder eine Katalogdauer – ein Geistereintrag hat nichts davon), gewinnt der meistgehörte, seine Dauer wird geprüft, und sein Künstler und Titel werden übermittelt – einmal entschieden, für immer behalten. Erfüllt kein Treffer die Bedingungen, wird wie gemeldet gesendet und nach 90 Tagen erneut geprüft.

`track.search` wird bewusst **nicht** verwendet: Es sucht nach der wörtlichen Zeichenkette, findet also weder den traditionellen Eintrag noch schließt es gleichnamige andere Lieder wie `张泽熙 / 那个女孩` aus. Das Zurückführen des Titels gleicht nur Schreibunterschiede einer einzigen Aufnahme an – traditionell vs. vereinfacht, Zeichenvarianten, diakritische Zeichen, Gastangaben (`(feat. X)`) und Neuauflage-Vermerke (`(Remastered 2014)`, `(Bonus Track)`). **Live-, Remix-, Akustik- und Instrumental-Vermerke bleiben immer erhalten**: Das sind andere Aufnahmen. Der siegreiche Treffer muss außerdem eine Dauerprüfung bestehen (abgelehnt, wenn beide Seiten eine Dauer kennen und diese um mehr als 8 Sekunden voneinander abweichen).

Gemessen an 240 echten Titeln: 33 umgeschrieben, 162 unverändert gesendet, 45 nicht entscheidbar. Beispiele:

| Gemeldet | Gesendet | Hörer |
|---|---|---|
| `周杰倫 / 手写的从前` | `周杰倫 / 手寫的從前` | 100 → 4.515 |
| `Wang Leehom / 奇遇的起点` | `王力宏 / 奇遇的起點` | 1 → 144 |
| `SZA & Phoebe Bridgers / Ghost in the Machine` | `SZA / Ghost in the Machine (feat. Phoebe Bridgers)` | 175 → 856.376 |
| `PRINCE / Walk Don't Walk (2023 Remaster)` | `Prince / Walk Don't Walk` | 231 → 16.178 |

Jeder Fehler bei der Abfrage (Netzwerk, Ratenlimit, fehlerhafte Antwort, nicht erreichbare Titelliste) sendet die Angaben wie gemeldet und speichert nichts im Cache, sodass ein Aussetzer nie zu einer dauerhaften Entscheidung wird. Die Entscheidungen liegen in `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-lastfm-catalog.json`, zusammen mit den Belegen, die zu ihnen geführt haben; lösche die Datei, um alles neu zu entscheiden.

Die alten Schlüssel werden weiterhin gelesen, aber nicht mehr geschrieben, und ohne Verhaltensänderung übernommen: `lastfm_scrobble_artist_mode` ordnet `smart` → Smart, `all` → Original und `first` → Eigene zu, mit Titel auf Original und Künstler auf Nur erster; der ältere Boolesche Wert `lastfm_scrobble_first_artist_only=true` entspricht `first`.

## 5. Wenn ein Scrobble an Last.fm fehlschlägt

Fehler werden eingeordnet, weil die richtige Reaktion jeweils eine andere ist. „Vermerken“ heißt unten, dass die Wiedergabe in ein lokales Protokoll geschrieben wird, aus dem ein **Nachreichen** – manuell gestartet mit **Nachtragen** neben der Zahl „zu übermittelnder Wiedergaben“ unter deinen letzten Wiedergaben – sie später übermitteln kann.

| Was passiert ist | Was wir tun |
|---|---|
| Die Anfrage hat deinen Mac nachweislich nie verlassen (DNS, Verbindungsaufbau gescheitert) | Vermerken; Nachreichen kann sie übermitteln |
| Der Server hat sie aus einem Grund abgelehnt, der sicher bedeutet, dass sie nicht gespeichert wurde (ungültige Zugangsdaten, Ratenlimit) | Vermerken; Nachreichen kann sie übermitteln |
| Gesendet, aber mit unbekanntem Ausgang (Zeitüberschreitung, abgebrochene Verbindung, uneindeutiger Serverfehler) | Vermerken, aber Nachreichen versucht sie **nie** automatisch erneut |
| Der Server hat den Titel erhalten und den Inhalt selbst abgelehnt | Nicht vermerken; den tatsächlichen Grund des Servers anzeigen |

Die dritte Zeile gibt es, weil eine Zeitüberschreitung bedeuten kann, dass Last.fm die Wiedergabe gespeichert hat und nur die Bestätigung verloren ging. Ein erneuter Versuch würde ein Duplikat erzeugen, das von Hand gelöscht werden muss, deshalb wird ein uneindeutiger Fehler nie automatisch wiederholt.

Nachreichen reicht nur **13 Tage** zurück. Wurde eine Wiedergabe einmal versucht, sendet der Echtzeitweg sie nie wieder: Die Wiedergabe wird als versucht markiert, *bevor* die Anfrage hinausgeht, nicht erst nach ihrem Erfolg, sodass ein Absturz mitten in der Anfrage keine zweite Übermittlung erzeugen kann.

## 6. Wo zusammengeführt wird

Last.fm erhält, was der Player gemeldet hat. Eine Bibliothek, die dieselbe Person sowohl als `Khalil Fong` als auch als `方大同` meldet, zeigt dort also zwei Künstler.

Innerhalb von Lyrimuse werden sie bei Wiedergabezahlen, Charts und „Wiedergabe #N“-Angaben zusammengeführt – über das Angleichen von traditionellem und vereinfachtem Chinesisch, Aliasse für romanisierte Namen, das Entfernen von Katalogzusätzen (`(Remastered 2014)`, `(feat. …)`, `(Explicit)`) und eine Alias-Tabelle pro Künstler. Zusammengeführt wird lokal statt vor dem Übermitteln, weil eine falsche lokale Zusammenführung mit einer Aktualisierung behoben ist, ein falscher Scrobble dagegen eine dauerhafte Änderung an einer öffentlichen Seite ist.

## 7. ListenBrainz

Einstellungen → Verknüpfte Dienste → ListenBrainz. Du verbindest dich, indem du dein Benutzer-Token einfügst; Lyrimuse prüft es bei ListenBrainz, bevor es gespeichert wird. Ob eine Wiedergabe zählt, regelt §1. Die Einstellungen unten gehören nur zu ListenBrainz, Last.fm bleibt davon unberührt.

### 7a. Was gesendet wird

Eine beendete Wiedergabe geht als `single`-Listen mit ihrer `listened_at`-Zeit hinaus. `playing_now` setzt die „Läuft gerade“-Zeile in deinem Profil und speichert nichts.

| Feld | Wann |
|---|---|
| `artist_name`, `track_name` | immer |
| `release_name` | wenn der Player ein Album gemeldet hat oder eines im Apple-Music-Katalog gefunden wurde |
| `duration_ms` | wenn bekannt |
| `media_player`, `submission_client`, `submission_client_version`, `source` | immer; `source` ist `mac`, oder `iphone` für Wiedergaben, die von deinem iPhone übernommen wurden |
| `isrc` | wenn der Player die ISRC gemeldet hat oder sie geprüft wurde |
| `recording_mbid` | wenn diese ISRC genau eine MusicBrainz-Aufnahme trifft, oder wenn *Smart* / *Eigene* die Aufnahme findet (§7c) |
| `artist_mbids`, `release_mbid` | wenn *Smart* / *Eigene* sie findet (§7c) |
| `spotify_id`, `origin_url`, `music_service` | nur wenn diese Wiedergabe auf Spotify lief, in der App oder im Web-Player |
| `lyrics`, `lyrics_tr`, `lyrics_roma`, `lyrics_yrc` | wenn im Cache: Liedtext, Übersetzung, Umschrift und Wort-Timing. Eine Listen darf höchstens 10 KB groß sein, deshalb fallen sie vom Ende dieser Liste her weg, bis sie passt |
| `cover_url`, `accent_color`, Links zum Song (`apple_music_url`, `spotify_url` usw.), `cover_source`, `lyrics_source` | wenn bekannt. Das Cover einer eigenen Liedtextquelle wird nie gesendet, und der Name einer eigenen Quelle nur als `plugin` |
| `progress_ms`, `progress_ts`, `playback_rate` | die Wiedergabeposition, für Live-Fortschrittsbalken |

### 7b. Regeln

Alles steht auf der ListenBrainz-Seite: der erste Schalter oben unter dem Konto, der Rest unter *Regeln*. Die Schlüssel stehen in `lyrimuse-features.json`.

| Einstellung | Schlüssel | Standard | Wirkung |
|---|---|---|---|
| **Wiedergaben an ListenBrainz senden** | `listenbrainz_submit` | an | Aus: Es wird nichts gesendet, auch kein „Läuft gerade“, und die Warteschlange zum erneuten Senden ruht. Jede Wiedergabe, die den Sendezeitpunkt erreicht, landet stattdessen im lokalen Protokoll; mit **Lokale Wiedergaben nachtragen** (§7e) lassen sie sich jederzeit senden, auch wenn der Schalter aus ist |
| **Senden bei** | `listenbrainz_scrobble_point` | 50 % | 50 % / 75 % / 90 % / Titelende, beurteilt wie in §1b |
| **Titel unter 30 Sekunden senden** | `listenbrainz_short_tracks` | aus | wie in §1a |
| **Player zum Senden** | `listenbrainz_excluded_bundles` | alle Player | Ein hier ausgeschalteter Player sendet nichts an ListenBrainz. Getrennt von *Player zum Scrobbeln* bei Last.fm |
| **Abgleichmodus** | `listenbrainz_write_mode` | Smart | siehe §7c |

Ohne Token landen Wiedergaben genauso im lokalen Protokoll wie bei pausiertem Senden.

### 7c. Abgleichmodus

| Modus | Wert | Wirkung |
|---|---|---|
| **Smart** (Standard) | `smart` | Künstler, Titel und Album in derselben Schreibweise wie bei Last.fm-*Smart* (§4): Künstler und Titel des Last.fm-Katalogeintrags, ` - Single` / ` - EP` aus dem Album entfernt; abgefragt wird auch ohne verbundenes Last.fm. Die Aufnahme, die ListenBrainz zu den gemeldeten Tags findet, ergänzt `recording_mbid` und `artist_mbids`, dazu `release_mbid`, wenn der Albumname passt; wurden Künstler oder Titel geändert, nur wenn die Aufnahme auch zur neuen Schreibweise passt || Eigene | `custom` | *Titel* und *Künstler* getrennt festlegen, mit denselben Optionen und Ergebnissen wie Last.fm-*Eigene* (§4); MusicBrainz-IDs wie bei Smart || Original | `raw` | Genau das, was der Player meldet, ohne Abfrage |

Abgefragt wird ListenBrainz’ eigenes `GET /1/metadata/lookup/`, mit deinem Token und höchstens 3 Sekunden Wartezeit. Ergebnisse werden 7 Tage zwischengespeichert, 1 Tag, wenn nichts gefunden wurde. Bei Zeitüberschreitung, Fehler, keinem Ergebnis oder einem Ergebnis, bei dem Künstler und Titel beide von den Tags abweichen, geht die Listen unverändert hinaus. Zeigt die ISRC bereits auf eine andere Aufnahme, gilt die ISRC. Der Modus wird erst beim tatsächlichen Senden angewandt, Listens in der Warteschlange und beim Nachtragen nutzen also den Modus, der in diesem Moment gewählt ist. Bereits übermittelte Listens werden nie geändert. Smart ist auch bei bestehenden Installationen der Standard.

### 7d. Wenn eine Übermittlung fehlschlägt

| Was passiert ist | Was wir tun |
|---|---|
| Der Titel läuft noch | Neuer Versuch nach 15 s, 30 s und 1 min, danach alle 2 min |
| Der Titel ist vorbei | Die Listen kommt in eine Warteschlange (`lyrimuse-lb-retry.json`), die alle 5 Minuten der Reihe nach erneut gesendet wird |
| Die Warteschlange hat mehr als 1.000 Listens | Die ältesten wandern in ein Archiv (`lyrimuse-lb-unsent.jsonl`) und kommen, 200 auf einmal, zurück, sobald die Warteschlange leer ist |
| ListenBrainz hat den Inhalt abgelehnt (400 / 413) | Kein neuer Versuch; die ursprünglichen Daten bleiben im Archiv |
| Token abgelehnt (401 / 403) | Listens warten in der Warteschlange, eine Mitteilung erscheint und die ListenBrainz-Zeile in der Seitenleiste wird rot. Ein neues Token setzt das Senden fort |
| Zu viele Anfragen (429) | Alle Übermittlungen warten eine gemeinsame Pause ab: 30 s, dann 1, 2, 4 und 8 Minuten |

Erneutes Senden ist sicher, weil ListenBrainz pro Nutzer, Zeitstempel und Titelname nur eine Listen speichert: Ist eine Listen angekommen und nur die Antwort verloren gegangen, entsteht beim erneuten Senden keine zweite. Die Zeile in der Seitenleiste wird orange, sobald die älteste Listen in der Warteschlange 30 Minuten gewartet hat.

### 7e. Lokale Wiedergaben nachtragen

**Lokale Wiedergaben nachtragen** (oben auf der Seite unter dem Konto) sendet die Wiedergaben aus dem lokalen Protokoll, die ListenBrainz noch nicht hat: die aus der Zeit, in der das Senden pausiert oder kein Token gesetzt war, und die, die protokolliert wurden, weil Last.fm nicht verbunden war oder ein Scrobble fehlschlug. Ausgelassen werden Testtitel, Titel unter 30 Sekunden (außer *Titel unter 30 Sekunden senden* ist an), Wiedergaben von Playern, die in *Player zum Senden* ausgeschaltet sind, und Listens, die noch in der Warteschlange oder im Archiv liegen. Vor dem Senden liest es deine öffentlichen Listens aus demselben Zeitraum; eine Listen in derselben Sekunde, oder innerhalb von 10 Sekunden mit gleichem Titel oder Künstler, gilt als schon vorhanden. Der Rest geht als `import`-Listens hinaus, bis zu 1.000 pro Anfrage. Die Kapsel unter dem Konto zeigt, wie viele Listens warten; ein Klick listet sie samt Zeitraum auf (Zeit, Künstler, Titel, Player), und was nicht gesendet werden soll, lässt sich entfernen (es wird dann nur für ListenBrainz übersprungen). Gesendet wird erst, wenn du daneben auf **Nachtragen** klickst.

**Aus Datei importieren** (in der Karte *Regeln*) macht dasselbe mit einem Last.fm-Verlauf, den du selbst exportiert hast: Wähle eine JSON- oder CSV-Datei, die mit lastfm.ghan.nl oder lastfmstats.com exportiert wurde (der Datenexport von Last.fm selbst wird nicht unterstützt). Die Datei wird nur auf deinem Mac gelesen. Lyrimuse liest deine öffentlichen Listens aus dem Zeitraum der Datei und erkennt schon vorhandene nach derselben Regel wie oben; danach zeigt die Zeile, wie viele Listens noch nicht auf ListenBrainz sind und aus welchem Zeitraum, und du kannst sie auflisten. Gesendet wird erst, wenn du auf **Nachtragen** klickst: als `import`-Listens, bis zu 1.000 pro Anfrage; du kannst anhalten und später fortfahren, und eine einmal gesendete Listen wird nicht noch einmal gesendet. Solange auf der ListenBrainz-Website der Last.fm-Import für dein Konto an ist, bleibt die Zeile deaktiviert, weil diese Listens sonst doppelt erfasst würden.

### 7f. Eine Wiedergabe löschen

Klicke auf der ListenBrainz-Seite unter den letzten Wiedergaben mit der rechten Maustaste auf eine Wiedergabe und wähle **Diese Wiedergabe löschen …**. Lyrimuse sendet mit deinem Token `POST /1/delete-listen` mit der Zeit der Wiedergabe und ihrer `recording_msid`. ListenBrainz entfernt sie zur nächsten vollen Stunde; aus Lyrimuses eigenen Zählungen verschwindet sie sofort. Last.fm hat keine öffentliche API zum Löschen von Scrobbles, deshalb gibt es diesen Eintrag auf der Last.fm-Seite nicht.

### 7g. Von Last.fm kommen

ListenBrainz ist anfangs leer: Es hat nur, was nach dem Verbinden gesendet wird. Wenn du bisher nur Last.fm benutzt hast:

1. Verbinde ListenBrainz. Ab dann geht jede Wiedergabe an beide Dienste.
2. Exportiere deinen Last.fm-Verlauf mit lastfm.ghan.nl oder lastfmstats.com als JSON oder CSV. **Exportseite öffnen…** in der Zeile *Aus Datei importieren* listet beide auf; es sind Drittanbieter-Tools von Einzelpersonen. Warte auf lastfmstats.com, bis die Seite fertig geladen ist, bevor du herunterlädst, sonst ist die Datei unvollständig.
3. Wähle die Datei unter **Aus Datei importieren** und klicke auf **Nachtragen** (§7e). Wiedergaben, die schon auf ListenBrainz sind, werden übersprungen.

Solange Last.fm verbunden ist und noch nichts importiert wurde, weist *Vorschläge* auf der ListenBrainz-Seite auf diese Schritte hin; dort lässt sich der Hinweis ausblenden.

Hat ListenBrainz höchstens 200 Wiedergaben, bietet dasselbe Menü außerdem **Import über die ListenBrainz-Website…**: den eigenen Last.fm-Importer von ListenBrainz, ganz ohne Datei. Der Importer holt laufend jedes neue Last.fm-Scrobble, sodass jede Wiedergabe doppelt erfasst würde; *Vorschläge* führt Sie deshalb durch fünf Schritte: Senden an ListenBrainz pausieren (Wiedergaben bleiben auf diesem Mac), Last.fm auf der Website verbinden und „Start import from“ leer lassen, warten, bis „Synced“ angezeigt wird (die Zeile zeigt den Fortschritt), Last.fm auf der Website trennen, dann das Senden fortsetzen und nachtragen (§7e). Importiert die Website von Last.fm, während Lyrimuse noch sendet, bietet der Hinweis auf Duplikate **Senden an ListenBrainz pausieren** an.

Mit beiden Konten verbunden fügt **Von Last.fm synchronisieren** in der Karte *Regeln* Wiedergaben der letzten 30 Tage hinzu, die nur auf Last.fm sind, nach derselben Regel wie in §7e; ältere über Aus Datei importieren. Es liest deine Last.fm-Scrobbles und braucht deshalb Last.fm Pro; ohne Pro verweist die Zeile auf Aus Datei importieren. **Automatisch synchronisieren** führt es stündlich aus, nur für Wiedergaben nach dem Einschalten.

Lyrimuse liest deinen vollständigen Verlauf über einen ListenBrainz-Export: beim ersten Mal und erneut (höchstens einmal am Tag), wenn ListenBrainz viele Wiedergaben hat, die Lyrimuse nicht kennt, etwa nach einem Import. ListenBrainz schickt dir bei jedem fertigen Export eine E-Mail; du musst nichts tun. Währenddessen zeigt der Seitenkopf „Hörverlauf wird exportiert“.

## 8. Häufige Fragen

**Kann ich Lyrimuse ohne Scrobbeln nutzen?**
Ja, das ist der Standard – es wird nichts gescrobbelt, bis du in den Einstellungen Last.fm oder ListenBrainz verbindest. Das Abrufen von Liedtexten und Covern ist davon getrennt: Es sendet Künstler- und Titelnamen an die öffentlichen Liedtextanbieter (Netease, QQ, Kugou, LRCLIB, AMLL), unabhängig davon, ob ein Account verbunden ist. Diese Quellen kannst du in den Einstellungen einschränken oder deaktivieren.

**Warum erscheint derselbe Künstler zweimal in meinem Last.fm-Profil?**
Dein Player hat zwei verschiedene Namen gemeldet, und beide wurden wie gemeldet übermittelt. Lyrimuse führt sie in seiner eigenen Statistik zusammen; um sie auf Last.fm zusammenzuführen, musst du die Scrobbles dort bearbeiten.

**Können Namen vor dem Senden bereinigt werden?**
Ja – anhand eines Katalogs, nicht mit eigenen Regeln. Bei Last.fm sendet *Smart* (Standard bei Neuinstallationen) Künstler und Titel so, wie der Last.fm-Katalog diesen Titel schreibt; mit *Eigene* wählst du, ob der Titel, der Künstler oder nur der erste genannte Künstler angepasst wird (§4). Bestehende Installationen bleiben bei *Original*; ändern lässt sich das unter Einstellungen → Last.fm → *Regeln* → **Abgleichmodus**. ListenBrainz hat dieselben Modi und sendet dieselbe Schreibweise (§7c). Eine Tabelle mit eigenen Ersetzungsregeln gibt es nicht.

**Was ist mit Wiedergaben auf meinem iPhone?**
Lyrimuse übermittelt sie nie an Last.fm; sie gelangen über Apples eigenes Scrobbling dorthin. Lyrimuse liest sie zurück, damit sie in seiner Statistik neben den Wiedergaben auf dem Mac erscheinen. Ist ListenBrainz verbunden, kopiert Lyrimuse sie auch dorthin, mit `source` = `iphone`. Beides braucht Last.fm Pro, weil dafür deine Scrobbles von Last.fm gelesen werden; ohne Pro bleiben iPhone-Wiedergaben nur auf Last.fm.

**Lassen sich Künstler auf Last.fm zusammenführen, ohne Namen umzuschreiben?**
Nicht über die API. Der Last.fm-Parameter `mbid` bezeichnet einen *Titel*, keinen Künstler, es gibt also kein Feld, mit dem man „diese zwei Namen sind dieselbe Person“ sagen und dabei beide Namen unverändert lassen könnte.

**Doppelt das lokale Wiedergabeprotokoll meine Scrobbles?**
Nein. Es vermerkt eine Wiedergabe nur, wenn Last.fm nicht verbunden ist oder ein Scrobble fehlgeschlagen ist, oder wenn ListenBrainz pausiert oder nicht verbunden ist, sobald die Wiedergabe ihren Sendezeitpunkt erreicht. Diese Einträge bleiben auf deinem Mac, bis du auf Nachtragen klickst. Sind beide Dienste verbunden und funktionieren, bleibt es leer.

---

*Implementierung: [`lyrimuse-engine/lastfm.go`](../lyrimuse-engine/lastfm.go)
(`resolveScrobbleArtist`, `scrobble`, `updateNowPlaying`),
[`lyrimuse-engine/poller.go`](../lyrimuse-engine/poller.go)
(`listenThreshold`, `recordFailedMirror`),
[`lyrimuse-engine/lb.go`](../lyrimuse-engine/lb.go) (`lbMetaWith`, `submit`),
[`lyrimuse-engine/lbwritemode.go`](../lyrimuse-engine/lbwritemode.go) (`applyLBWriteMode`),
[`lyrimuse-engine/lbpending.go`](../lyrimuse-engine/lbpending.go) (`settleLBPending`),
[`lyrimuse-engine/lbretry.go`](../lyrimuse-engine/lbretry.go),
[`lyrimuse-engine/lbbackfill.go`](../lyrimuse-engine/lbbackfill.go).*
