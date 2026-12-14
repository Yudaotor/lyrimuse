# Come Lyrimuse fa lo scrobble su Last.fm e ListenBrainz

*[English](scrobbling.md) · [简体中文](scrobbling.zh-CN.md) · [日本語](scrobbling.ja.md) · [한국어](scrobbling.ko.md) · [Español](scrobbling.es.md) · [Français](scrobbling.fr.md) · [Deutsch](scrobbling.de.md) · **Italiano** · [Português (Brasil)](scrobbling.pt-BR.md) · [Tiếng Việt](scrobbling.vi.md) · [Русский](scrobbling.ru.md) · [Українська](scrobbling.uk.md) · [ไทย](scrobbling.th.md) · [Türkçe](scrobbling.tr.md) · [हिन्दी](scrobbling.hi.md)*

Lyrimuse può inviare i tuoi ascolti a Last.fm, a ListenBrainz o a entrambi. Le regole del §1 decidono se un ascolto conta per l’uno o per l’altro, ed entrambi lo ricevono dalla stessa lettura del player. Ogni servizio ha il suo momento dell’invio, il suo interruttore per i brani brevi, il suo elenco di player e la sua modalità di associazione. I §2, §4 e §5 riguardano solo Last.fm; il §7 riguarda ListenBrainz.

## 1. Quando un ascolto conta

Un ascolto viene inviato quando valgono **tutte** queste condizioni:

| Regola | Valore |
|---|---|
| Riprodotto abbastanza a lungo | metà del brano, con un massimo di 240 s, oppure 240 s se la durata non è nota. Ogni servizio può aspettare di più: vedi §1b |
| Brano abbastanza lungo | `≥ 30s` (i brani di durata sconosciuta passano). Si può disattivare: vedi §1a |
| Non è una pubblicità | Le pause pubblicitarie di Spotify vengono rilevate e saltate |

La riproduzione viene campionata ogni 5 secondi e il tempo trascorso si conta sull’orologio reale, quindi mettere in pausa ferma il conteggio e spostarsi avanti nel brano non lo gonfia. Se tra due campioni passano più di 60 secondi (il Mac è andato in stop o il motore è stato riavviato), quell’intervallo viene scartato invece che conteggiato.

Queste soglie corrispondono alle [linee guida di Last.fm sullo scrobbling](https://www.last.fm/api/scrobbling).

### 1a. Brani sotto i 30 secondi

Impostazioni → Last.fm → *Regole* → **Scrobble dei brani sotto i 30 secondi** (`scrobble_short_tracks`, **disattivato** per impostazione predefinita). La regola di Last.fm *“The track must be longer than 30 seconds”* (il brano deve durare più di 30 secondi) è una regola lato client: il server non rifiuta i brani brevi e non ha un codice di scarto per “troppo breve”. Tutti i principali client di scrobbling la rispettano, quindi anche Lyrimuse lo fa per impostazione predefinita. Attivando l’opzione, i brani brevi contano non appena superano la regola della metà (un brano di 20 secondi ne richiede 10). Questo interruttore vale solo per Last.fm. ListenBrainz ha il suo, **Invia brani sotto i 30 secondi** (§7b), anch’esso disattivato per impostazione predefinita.

### 1b. Momento dello scrobble

Impostazioni → Last.fm → *Regole* → **Momento scrobble** (`lastfm_scrobble_point`, predefinito **50%**). Quanto di un brano deve essere riprodotto prima che venga scrobblato su Last.fm:

| Impostazione | Valore | Scrobble quando |
|---|---|---|
| **50%** (predefinito) | `50` | vale la regola di Last.fm vista sopra: metà del brano, con un massimo di 4 minuti |
| 75% / 90% | `75` / `90` | è stato riprodotto il 75% / 90% della durata del brano: conta solo il tempo riprodotto, senza il limite di 4 minuti |
| Fine brano | `end` | il brano viene riprodotto fino alla fine; saltare in avanti non conta |

La regola di Last.fm è una soglia minima, quindi non esiste un’impostazione sotto il 50%. Questa impostazione vale solo per Last.fm: ListenBrainz ha il suo **Momento dell’invio** con le stesse quattro scelte (§7b), e il relay web invia sempre al 50%. Un brano saltato prima di quel punto non invia nulla a quel servizio: è l’impostazione che fa il suo lavoro, non uno scrobble perso. I brani di durata sconosciuta seguono la regola predefinita.

*Fine brano* si valuta in base all’ultima posizione di riproduzione osservata quando cambia il brano: trovarsi entro 12 secondi dalla fine (il 10% della durata per i brani brevi) conta come riprodotto fino in fondo, così la dissolvenza incrociata di un player o una transizione senza pause non blocca lo scrobble.

## 2. Cosa viene inviato a Last.fm

`track.scrobble` scrive la voce permanente nella tua cronologia; `track.updateNowPlaying` imposta l’indicatore “in ascolto ora” e non salva nulla.

| Campo | `track.scrobble` | `track.updateNowPlaying` |
|---|---|---|
| `artist` | ✅ | ✅ |
| `track` | ✅ | ✅ |
| `timestamp` | ✅ | — |
| `album` | se non è vuoto | se non è vuoto |
| `duration` | se è nota | se è nota |

Nient’altro arriva a Last.fm. La sua API accetta in uno scrobble anche `mbid`, `albumArtist`, `trackNumber`, `chosenByUser`, `streamId` e `context`; Lyrimuse non ne invia nessuno.

## 3. Cosa non viene riscritto

In modalità *Originale*, su entrambi i servizi, i nomi di artista, brano e album vengono inviati esattamente come li ha riportati il player. (*Smart* e *Personalizzato* possono cambiare i nomi su entrambi i servizi: vedi §4 e §7c.)
L’unica elaborazione applicata è la pulizia dei caratteri invisibili: gli spazi unificatori e quelli a larghezza piena diventano spazi normali, i caratteri a larghezza zero e i BOM vengono rimossi, le sequenze di spazi si riducono a uno solo e gli spazi iniziali e finali vengono tolti. Senza questa pulizia, uno spazio unificatore invisibile crea un artista separato su Last.fm.

Non cambia niente di visibile: né le maiuscole, né il cinese tradizionale rispetto al semplificato, né i sottotitoli tra parentesi, né i crediti con più artisti. `PRINCE` resta `PRINCE`, `無所謂` resta `無所謂`, e `一口 (The Day You Left Me)` mantiene il suo sottotitolo.

Perché le installazioni esistenti restano su *Originale* e perché *Smart* accetta solo una voce che il catalogo ha già (§4):

- Lyrimuse faceva proprio questo. Un controllo su una libreria reale di circa 2.500 brani ha trovato circa 200 nomi di artista riscritti, tra cui `USA for Africa` → `Xtc Planet` e `LBI利比` → `Safehse`. Gli scrobble già scritti su una pagina artista pubblica di Last.fm non si possono correggere a posteriori: il database delle correzioni è congelato.
- La guida allo scrobbling di Last.fm lo dice due volte: *“Do not use the corrections returned by the now playing service as input for the scrobble request, unless they have been explicitly approved by the user.”* (non usare le correzioni restituite dal servizio “in ascolto ora” come input della richiesta di scrobble, a meno che l’utente non le abbia approvate esplicitamente). Il suo flag `autocorrect` è [documentato come legacy](https://support.last.fm/t/scrobbles-of-japanese-artists-getting-separated-by-romanization-of-their-name/119906).
- Tra nove client di scrobbling open source esaminati (Web Scrobbler, Pano Scrobbler, Navidrome, Maloja, rescrobbled, mpdscribble, mpdas, Koito, multi-scrobbler), nessuno riscrive per impostazione predefinita i nomi degli artisti in base a una ricerca esterna.

## 4. Modalità di associazione

Questa sezione riguarda Last.fm. ListenBrainz usa le stesse modalità, la stessa consultazione del catalogo e la stessa grafia (§7c).
Impostazioni → Last.fm → *Regole* → **Modalità di associazione** (`lastfm_match_mode` in `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-features.json`):

| Modalità | Valore | Effetto |
|---|---|---|
| **Smart** (predefinita nelle nuove installazioni) | `smart` | Trova la voce di questo brano nel catalogo di Last.fm e invia artista e titolo di quella voce (vedi sotto) |
| Personalizzato | `custom` | Scegli quali parti possono cambiare: vedi sotto |
| **Originale** (predefinita nelle installazioni esistenti) | `raw` | Esattamente ciò che riporta il player, senza chiamate di rete |

*Personalizzato* aggiunge due righe, una per campo:

| Riga | Opzione | Effetto |
|---|---|---|
| **Titolo** | Corrispondenza | Il titolo può essere sostituito con la grafia della voce del catalogo, e ` - Single` / ` - EP` viene tolto dall’album (`lastfm_match_track`) |
| | Originale | Il titolo viene inviato come riportato |
| **Artista** | Corrispondenza | L’artista può essere sostituito con la grafia della voce del catalogo (`lastfm_match_artist`) |
| | Solo il primo | Riduce un credito congiunto al primo artista (`Khalil Fong & Fiona Sit` → `Khalil Fong`): pura elaborazione del testo, senza chiamate di rete (`lastfm_match_first_artist_only`) |
| | Originale | L’artista viene inviato come riportato |

Se *Corrispondenza* è scelta in una sola delle due righe, **un candidato viene accettato solo se l’altro campo corrisponde già**: altrimenti il risultato sarebbe una combinazione che non esiste nel catalogo, e si finirebbe di nuovo su una voce fantasma con un solo ascoltatore: tu.

*Solo il primo* è diverso da *Corrispondenza*: si applica **solo quando non è stata trovata nessuna corrispondenza**. Una grafia trovata è già la voce che Last.fm riconosce, e troncarla la trasformerebbe in una voce che non esiste: `Hall & Oates / Maneater` (800.000 ascoltatori) diventerebbe `Hall`. Quindi Titolo *Originale* con Artista *Solo il primo* equivale byte per byte alla vecchia modalità *Solo il primo*, sempre senza chiamate di rete.

*Originale* resta la modalità predefinita dove esiste già un `lyrimuse-features.json`, perché troncare un credito è irreversibile: toglie Fiona Sit dalla tua cronologia. Anche l’opzione omonima di Navidrome (`Lastfm.ScrobbleFirstArtistOnly`) è disattivata per impostazione predefinita.

La separazione è prudente: `/` viene gestita separatamente da `,` e `&`, quindi `K/DA` e `AC/DC` non vengono divisi in `K` e `AC`.

### Modalità Smart

Ciò che riporta il player e il nome con cui il catalogo di Last.fm indica la stessa registrazione spesso non hanno gli stessi caratteri, e inviarlo così com’è fa finire l’ascolto su una voce “fantasma”: senza MBID, senza album, con durata zero e un solo ascoltatore: tu. Misurato su 《那个女孩》 di David Tao: il player riporta `陶喆, 卢广仲 / 那个女孩`, che Last.fm non ha affatto; la versione in cinese semplificato `陶喆 / 那个女孩` ha 126 ascoltatori; e la vera voce del brano è quella in cinese tradizionale **`陶喆 / 那個女孩`: 889 ascoltatori, 4.580 ascolti, con una durata in catalogo**. L’`autocorrect` di Last.fm non aiuta: non collega il cinese tradizionale e quello semplificato.

Per questo *Smart* cerca il brano prima di inviarlo:

1. `track.getInfo` così come riportato. **Se ha un MBID**, non si tocca nulla, per sempre. Un MBID è il segnale più forte di un’identità reale nel catalogo, ed è ciò che impedisce a una collaborazione accreditata correttamente (Hall & Oates) di essere spostata su una pagina solista perché ha “più ascoltatori”.
2. Altrimenti i candidati vengono raccolti da **esattamente tre fonti**: come riportato, il primo artista accreditato e le voci di quell’artista il cui titolo normalizzato dà la stessa chiave (`artist.getTopTracks`, già ordinato per ascoltatori).
3. Tra i candidati che Last.fm ha davvero in catalogo (un MBID, oppure ≥ 500 ascoltatori, oppure una durata in catalogo; una voce fantasma non ha nessuna delle tre cose), vince quello più ascoltato, se ne verifica la durata, e vengono inviati il suo artista e il suo brano: si decide una volta e si mantiene per sempre. Se nessun candidato è idoneo, il brano viene inviato come riportato e ricontrollato dopo 90 giorni.

Di proposito **non** usa `track.search`: cerca la stringa letterale, quindi non trova la voce in cinese tradizionale né esclude i risultati con lo stesso titolo ma di un altro brano, come `张泽熙 / 那个女孩`. La normalizzazione del titolo unifica solo le differenze di grafia di una stessa registrazione: cinese tradizionale e semplificato, varianti dei caratteri, segni diacritici, crediti degli ospiti (`(feat. X)`) e indicazioni di riedizione (`(Remastered 2014)`, `(Bonus Track)`). **Le indicazioni Live, Remix, acustico e strumentale vengono sempre mantenute**: sono registrazioni diverse. Il candidato vincente deve anche superare un controllo della durata (viene scartato se entrambe le parti conoscono una durata e le due durate differiscono di più di 8 secondi).

Misurato su 240 brani reali: 33 riscritti, 162 inviati così com’erano, 45 indecidibili. Esempi:

| Riportato | Inviato | Ascoltatori |
|---|---|---|
| `周杰倫 / 手写的从前` | `周杰倫 / 手寫的從前` | 100 → 4.515 |
| `Wang Leehom / 奇遇的起点` | `王力宏 / 奇遇的起點` | 1 → 144 |
| `SZA & Phoebe Bridgers / Ghost in the Machine` | `SZA / Ghost in the Machine (feat. Phoebe Bridgers)` | 175 → 856.376 |
| `PRINCE / Walk Don't Walk (2023 Remaster)` | `Prince / Walk Don't Walk` | 231 → 16.178 |

Qualsiasi errore nella ricerca (rete, limite di richieste, risposta malformata, elenco dei brani irraggiungibile) invia i tag come riportati e non salva nulla in cache, così un intoppo non diventa mai una decisione permanente. Le decisioni vengono salvate in `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-lastfm-catalog.json` insieme ai dati che le hanno prodotte; elimina il file per far ridecidere tutto.

Le chiavi legacy vengono ancora lette ma non più scritte, e migrano senza cambiare comportamento: `lastfm_scrobble_artist_mode` mappa `smart` → Smart, `all` → Originale e `first` → Personalizzato con Titolo su Originale e Artista su Solo il primo; il booleano più vecchio `lastfm_scrobble_first_artist_only=true` equivale a `first`.

## 5. Se uno scrobble su Last.fm non riesce

Gli errori vengono classificati, perché la risposta corretta cambia da caso a caso. Qui sotto “annotarlo” significa che l’ascolto viene scritto in un registro locale, che un **recupero** (avviato a mano con **Recupera** accanto al conteggio “ascolti da inviare” sotto i tuoi ascolti recenti) può inviare in seguito.

| Cosa è successo | Cosa facciamo |
|---|---|
| La richiesta di sicuro non è mai uscita dal tuo Mac (DNS, connessione non riuscita) | Lo annotiamo; il recupero può inviarlo |
| Il server l’ha rifiutata per un motivo che garantisce che non sia stata salvata (credenziali non valide, limite di richieste) | Lo annotiamo; il recupero può inviarlo |
| Inviata, ma l’esito è ignoto (timeout, connessione interrotta, errore del server ambiguo) | Lo annotiamo, ma il recupero **non** lo riproverà **mai** in automatico |
| Il server ha ricevuto il brano e ne ha rifiutato il contenuto | Non lo annotiamo; mostriamo il motivo effettivo indicato dal server |

La terza riga esiste perché un timeout può significare che Last.fm ha salvato l’ascolto e si è persa solo la ricevuta. Riprovare creerebbe un duplicato da eliminare a mano, quindi un errore ambiguo non viene mai riprovato in automatico.

Il recupero risale solo a **13 giorni** fa. Una volta tentato l’invio di un ascolto, il percorso in tempo reale non lo invia mai più: l’ascolto viene segnato come tentato *prima* che parta la richiesta, non dopo che è riuscita, così un crash a metà richiesta non può produrre un secondo invio.

## 6. Dove avviene l’unione

Last.fm riceve ciò che ha riportato il player, quindi una libreria che riporta la stessa persona sia come `Khalil Fong` sia come `方大同` mostrerà lì due artisti.

All’interno di Lyrimuse, i conteggi degli ascolti, le classifiche e i numeri “N° ascolto” li uniscono, tramite la normalizzazione tra cinese tradizionale e semplificato, gli alias dei nomi romanizzati, la rimozione del rumore del catalogo (`(Remastered 2014)`, `(feat. …)`, `(Explicit)`) e una tabella di alias per artista. L’unione avviene in locale anziché prima dell’invio perché un’unione locale sbagliata si annulla con un aggiornamento, mentre uno scrobble sbagliato è una modifica permanente a una pagina pubblica.

## 7. ListenBrainz

Impostazioni → Servizi collegati → ListenBrainz. Ti colleghi incollando il tuo token utente; Lyrimuse lo verifica con ListenBrainz prima di salvarlo. Se un ascolto conta lo decide il §1. Le impostazioni qui sotto riguardano solo ListenBrainz, quindi cambiarle non tocca Last.fm.

### 7a. Cosa viene inviato

Un ascolto concluso viene inviato come ascolto `single` con il suo orario `listened_at`. `playing_now` mostra la riga “in ascolto ora” sul tuo profilo e non salva nulla.

| Campo | Quando |
|---|---|
| `artist_name`, `track_name` | sempre |
| `release_name` | quando il player ha indicato un album, o ne è stato trovato uno nel catalogo di Apple Music |
| `duration_ms` | quando è nota |
| `media_player`, `submission_client`, `submission_client_version`, `source` | sempre; `source` è `mac`, oppure `iphone` per gli ascolti copiati dal tuo iPhone |
| `isrc` | quando il player ha indicato l’ISRC o è stato verificato |
| `recording_mbid` | quando quell’ISRC corrisponde a una sola registrazione MusicBrainz, o quando *Smart* / *Personalizzato* trova la registrazione (§7c) |
| `artist_mbids`, `release_mbid` | quando *Smart* / *Personalizzato* li trova (§7c) |
| `spotify_id`, `origin_url`, `music_service` | solo quando questo ascolto è avvenuto su Spotify, nell’app o nel player web |
| `lyrics`, `lyrics_tr`, `lyrics_roma`, `lyrics_yrc` | se in cache: testo, traduzione, traslitterazione e tempi parola per parola. Un ascolto può pesare al massimo 10 KB, quindi vengono tolti partendo dalla fine di questo elenco finché non ci sta |
| `cover_url`, `accent_color`, link al brano (`apple_music_url`, `spotify_url` ecc.), `cover_source`, `lyrics_source` | quando sono noti. La copertina di una fonte di testi personalizzata non viene mai inviata, e il nome di una fonte personalizzata viene inviato solo come `plugin` |
| `progress_ms`, `progress_ts`, `playback_rate` | la posizione di riproduzione, per le barre di avanzamento in tempo reale |

### 7b. Regole

Tutto è nella pagina di ListenBrainz: il primo interruttore in alto, sotto l’account, il resto sotto *Regole*. Le chiavi sono in `lyrimuse-features.json`.

| Impostazione | Chiave | Predefinito | Effetto |
|---|---|---|---|
| **Invia ascolti a ListenBrainz** | `listenbrainz_submit` | attivo | Disattivato: non viene inviato nulla, nemmeno “in ascolto ora”, e la coda di reinvio resta ferma. Ogni ascolto che raggiunge il momento dell’invio viene annotato nel registro locale; inviali quando vuoi con **Recupera ascolti locali** (§7e), anche con l’interruttore spento |
| **Momento dell’invio** | `listenbrainz_scrobble_point` | 50% | 50% / 75% / 90% / Fine brano, valutato come nel §1b |
| **Invia brani sotto i 30 secondi** | `listenbrainz_short_tracks` | disattivato | come nel §1a |
| **Player da inviare** | `listenbrainz_excluded_bundles` | tutti i player | Un player disattivato qui non invia nulla a ListenBrainz. Separato da *Player da scrobblare* di Last.fm |
| **Modalità di associazione** | `listenbrainz_write_mode` | Smart | vedi §7c |

Senza token, gli ascolti finiscono nel registro locale come quando l’invio è in pausa.

### 7c. Modalità di associazione

| Modalità | Valore | Effetto |
|---|---|---|
| **Smart** (predefinita) | `smart` | Artista, titolo e album con la stessa grafia della *Smart* di Last.fm (§4): artista e titolo della voce del catalogo di Last.fm, ` - Single` / ` - EP` tolto dall’album; la consultazione avviene anche senza Last.fm collegato. La registrazione che ListenBrainz trova per i tag originali aggiunge `recording_mbid` e `artist_mbids`, più `release_mbid` se il nome dell’album corrisponde; se artista o titolo sono cambiati, solo quando la registrazione corrisponde anche alla nuova grafia || Personalizzato | `custom` | *Titolo* e *Artista* impostati separatamente, con le stesse opzioni e gli stessi risultati del *Personalizzato* di Last.fm (§4); ID MusicBrainz aggiunti come in Smart || Originale | `raw` | Esattamente ciò che riporta il player, senza ricerca |

La ricerca usa il `GET /1/metadata/lookup/` di ListenBrainz, con il tuo token e al massimo 3 secondi di attesa. I risultati restano in cache 7 giorni, o 1 giorno se non è stato trovato nulla. Con un timeout, un errore, nessun risultato o un risultato in cui artista e titolo differiscono entrambi dai tag, l’ascolto parte così com’è. Se l’ISRC indica già un’altra registrazione, vale l’ISRC. La modalità si applica nel momento in cui l’ascolto viene davvero inviato, quindi gli ascolti in coda e quelli recuperati usano la modalità scelta in quel momento. Gli ascolti già inviati non vengono mai modificati. Smart è la modalità predefinita anche sulle installazioni esistenti.

### 7d. Se un invio non riesce

| Cosa è successo | Cosa facciamo |
|---|---|
| Il brano è ancora in riproduzione | Nuovo tentativo dopo 15 s, 30 s e 1 min, poi ogni 2 min |
| Il brano è finito | L’ascolto entra in una coda di reinvio (`lyrimuse-lb-retry.json`), reinviata in ordine ogni 5 minuti |
| La coda supera i 1000 ascolti | I più vecchi passano in un archivio (`lyrimuse-lb-unsent.jsonl`) e tornano, 200 alla volta, quando la coda è vuota |
| ListenBrainz ha rifiutato il contenuto (400 / 413) | Nessun nuovo tentativo; il contenuto originale resta nell’archivio |
| Token rifiutato (401 / 403) | Gli ascolti aspettano in coda, compare una notifica e la riga di ListenBrainz nella barra laterale diventa rossa. Un nuovo token fa ripartire l’invio |
| Troppe richieste (429) | Tutti gli invii aspettano una pausa comune: 30 s, poi 1, 2, 4 e 8 minuti |

Reinviare è sicuro perché ListenBrainz tiene un solo ascolto per utente, orario e titolo: se un ascolto è arrivato e si è persa solo la risposta, il reinvio non ne crea un secondo. La riga della barra laterale diventa arancione quando l’ascolto più vecchio in coda aspetta da 30 minuti.

### 7e. Recupera ascolti locali

**Recupera ascolti locali** (in cima alla pagina, sotto l’account) invia gli ascolti del registro locale che ListenBrainz non ha ancora: quelli di quando l’invio era in pausa o mancava il token, e quelli annotati perché Last.fm non era collegato o uno scrobble non è riuscito. Salta i brani di prova, i brani sotto i 30 secondi (a meno che *Invia brani sotto i 30 secondi* sia attivo), gli ascolti dei player disattivati in *Player da inviare* e quelli ancora nella coda di reinvio o nell’archivio. Prima di inviare legge i tuoi ascolti pubblici dello stesso periodo; un ascolto allo stesso secondo, o entro 10 secondi con lo stesso titolo o artista, conta come già presente. Il resto parte come ascolti `import`, fino a 1000 per richiesta. La capsula sotto l’account mostra quanti ascolti sono in attesa; facendo clic li elenca con le date (ora, artista, titolo, player) e puoi togliere quelli da non inviare (vengono solo saltati per ListenBrainz). Non viene inviato nulla finché non fai clic su **Recupera**, accanto.

**Importa da file** (nella scheda *Regole*) fa lo stesso con una cronologia Last.fm che hai esportato tu: scegli un file JSON o CSV esportato con lastfm.ghan.nl o lastfmstats.com (l’esportazione dei dati di Last.fm stessa non è supportata). Il file viene letto solo sul tuo Mac. Lyrimuse legge i tuoi ascolti pubblici nel periodo coperto dal file e considera già presenti quelli che soddisfano la stessa regola vista sopra; poi la riga mostra quanti ascolti non sono su ListenBrainz e il loro intervallo di date, e puoi elencarli. Non viene inviato nulla finché non fai clic su **Recupera**: partono come ascolti `import`, fino a 1.000 per richiesta; puoi interrompere e continuare più tardi, e un ascolto già inviato non viene inviato di nuovo. Finché sul sito di ListenBrainz l’importazione da Last.fm è attiva per il tuo account, la riga resta disattivata, perché quegli ascolti verrebbero registrati due volte.

### 7f. Eliminare un ascolto

Nella pagina di ListenBrainz, fai clic destro su un ascolto tra quelli recenti e scegli **Elimina questo ascolto…**. Lyrimuse invia `POST /1/delete-listen` con l’orario dell’ascolto e il suo `recording_msid`, usando il tuo token. ListenBrainz lo elimina allo scoccare dell’ora successiva; Lyrimuse lo toglie subito dai propri conteggi. Last.fm non ha un’API pubblica per eliminare uno scrobble, quindi la sua pagina non ha questa voce.

### 7g. Se arrivi da Last.fm

ListenBrainz parte vuoto: ha solo ciò che gli viene inviato dopo il collegamento. Se finora usavi solo Last.fm:

1. Collega ListenBrainz. Da lì in poi ogni ascolto va a entrambi i servizi.
2. Esporta la cronologia Last.fm con lastfm.ghan.nl o lastfmstats.com in JSON o CSV. **Apri pagina di esportazione…**, nella riga *Importa da file*, li elenca entrambi; sono strumenti di terze parti creati da privati. Su lastfmstats.com attendi che la pagina finisca di caricare prima di scaricare, altrimenti il file risulta incompleto.
3. Scegli il file in **Importa da file** e fai clic su **Recupera** (§7e). Gli ascolti già presenti su ListenBrainz vengono saltati.

Finché Last.fm è collegato e non hai importato nulla, *Suggerimenti* nella pagina di ListenBrainz ricorda questi passaggi; nascondi il suggerimento lì quando non ti serve più.

Se ListenBrainz ha 200 ascolti o meno, lo stesso menu offre anche **Importa dal sito di ListenBrainz…**: l’importatore Last.fm di ListenBrainz stesso, senza file. L’importatore continua ad aggiungere ogni nuovo scrobble di Last.fm, quindi ogni ascolto verrebbe registrato due volte; *Suggerimenti* ti guida perciò in cinque passaggi: sospendi l’invio a ListenBrainz (gli ascolti restano su questo Mac), collega Last.fm sul sito lasciando vuoto “Start import from”, attendi che mostri “Synced” (la riga mostra l’avanzamento), scollega Last.fm sul sito, infine riprendi l’invio e recupera (§7e). Se il sito importa da Last.fm mentre Lyrimuse sta ancora inviando, l’avviso di duplicati offre **Sospendi invio a ListenBrainz**.

Con entrambi gli account collegati, **Sincronizza da Last.fm**, nella scheda *Regole*, aggiunge gli ascolti degli ultimi 30 giorni presenti solo su Last.fm, con la stessa regola del §7e; per quelli precedenti usa Importa da file. Legge i tuoi scrobble su Last.fm, quindi richiede Last.fm Pro; senza Pro la riga rimanda a Importa da file. **Sincronizza automaticamente** la esegue una volta l’ora, solo per gli ascolti successivi all’attivazione.

Lyrimuse legge la cronologia completa tramite un’esportazione di ListenBrainz: la prima volta e di nuovo (al massimo una volta al giorno) quando su ListenBrainz ci sono molti ascolti che Lyrimuse non ha visto, ad esempio dopo un’importazione. ListenBrainz ti invia un’email a ogni esportazione completata; non serve fare nulla. Nel frattempo l’intestazione mostra “Esporto la cronologia degli ascolti”.

## 8. Domande frequenti

**Posso usare Lyrimuse senza fare scrobble?**
Sì, è l’impostazione predefinita: non viene scrobblato nulla finché non colleghi Last.fm o ListenBrainz nelle Impostazioni. La ricerca di testi e illustrazioni è una cosa separata: invia il nome dell’artista e del brano ai fornitori pubblici di testi (Netease, QQ, Kugou, LRCLIB, AMLL) che un account sia collegato o no. Queste fonti si possono limitare o disattivare in Impostazioni.

**Perché lo stesso artista compare due volte nel mio profilo Last.fm?**
Il tuo player ha riportato due nomi diversi, ed entrambi sono stati inviati come riportati. Lyrimuse li unisce nelle sue statistiche; per unirli su Last.fm bisogna modificare lì gli scrobble.

**Si possono ripulire i nomi prima dell’invio?**
Sì, in base a un catalogo, non con regole tue. Su Last.fm, *Smart* (predefinita nelle nuove installazioni) invia artista e titolo come li scrive il catalogo di Last.fm per quel brano, e *Personalizzato* ti fa scegliere il titolo, l’artista o solo il primo artista accreditato (§4). Le installazioni esistenti restano su *Originale*; si cambia in Impostazioni → Last.fm → *Regole* → **Modalità di associazione**. ListenBrainz ha le stesse modalità e invia la stessa grafia (§7c). Non c’è una tabella di regole di sostituzione personali.

**E gli ascolti dal mio iPhone?**
Lyrimuse non li invia mai a Last.fm; ci arrivano tramite lo scrobbling di Apple. Lyrimuse li rilegge perché compaiano nelle sue statistiche insieme agli ascolti sul Mac. Con ListenBrainz collegato, li copia anche su ListenBrainz, con `source` impostato a `iphone`. Entrambe le cose richiedono Last.fm Pro, perché rileggono i tuoi scrobble da Last.fm; senza Pro gli ascolti dell’iPhone restano solo su Last.fm.

**Si possono unire artisti su Last.fm senza riscrivere i nomi?**
Non tramite l’API. Il parametro `mbid` di Last.fm identifica un *brano*, non un artista, quindi non esiste un campo per dire “questi due nomi sono la stessa persona” lasciando intatti entrambi i nomi.

**Il registro locale degli ascolti duplica i miei scrobble?**
No. Registra un ascolto solo quando Last.fm non è collegato o uno scrobble non è riuscito, oppure quando ListenBrainz è in pausa o non collegato nel momento in cui l’ascolto raggiunge il suo momento dell’invio. Queste righe restano sul tuo Mac finché non fai clic su Recupera. Con entrambi i servizi collegati e funzionanti resta vuoto.

---

*Implementazione: [`lyrimuse-engine/lastfm.go`](../lyrimuse-engine/lastfm.go)
(`resolveScrobbleArtist`, `scrobble`, `updateNowPlaying`),
[`lyrimuse-engine/poller.go`](../lyrimuse-engine/poller.go)
(`listenThreshold`, `recordFailedMirror`),
[`lyrimuse-engine/lb.go`](../lyrimuse-engine/lb.go) (`lbMetaWith`, `submit`),
[`lyrimuse-engine/lbwritemode.go`](../lyrimuse-engine/lbwritemode.go) (`applyLBWriteMode`),
[`lyrimuse-engine/lbpending.go`](../lyrimuse-engine/lbpending.go) (`settleLBPending`),
[`lyrimuse-engine/lbretry.go`](../lyrimuse-engine/lbretry.go),
[`lyrimuse-engine/lbbackfill.go`](../lyrimuse-engine/lbbackfill.go).*
