<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Icona di Lyrimuse">

# Lyrimuse

**Il testo sulla scrivania, reinventato per il Mac.**

[![Scarica](https://img.shields.io/badge/Scarica-Ultima%20versione-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-Installa%20con%20un%20comando-555?style=for-the-badge&logo=homebrew&logoColor=white)](#per-iniziare) [![Sito web](https://img.shields.io/badge/Sito%20web-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/it/)

**Lingua / Language:** [English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Español](README.es.md) | [Français](README.fr.md) | [Deutsch](README.de.md) | **Italiano** | [Português (Brasil)](README.pt-BR.md) | [Tiếng Việt](README.vi.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | [Türkçe](README.tr.md) | [हिन्दी](README.hi.md) | [Bahasa Indonesia](README.id.md)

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

<p align="center">Se Lyrimuse ti piace, lascia una <a href="https://github.com/Yudaotor/lyrimuse">stella</a> ⭐ per farla scoprire a più persone</p>

<p align="center"><a href="#funzionalità">Funzionalità</a> · <a href="#per-iniziare">Installazione</a> · <a href="#domande-frequenti">Domande frequenti</a> · <a href="#risoluzione-dei-problemi">Risoluzione dei problemi</a> · <a href="#disinstallazione">Disinstallazione</a> · <a href="#licenza-e-diritti-dautore">Privacy e diritti d’autore</a></p>

Lyrimuse è un’app open source per macOS che mostra il testo dei brani sulla scrivania. Vive nella barra dei menu ed evidenzia il testo parola per parola mentre il brano suona: fluttuante sopra tutte le finestre, nella barra dei menu, in una capsula in stile Dynamic Island sotto il notch, sulla Touch Bar o in una finestra dedicata. Funziona con 31 player, tra cui Apple Music, Spotify, Amazon Music e Kaset, l’app per YouTube Music, oltre ai player web nel browser, e sceglie il testo più adatto tra 18 fonti dei testi, con traduzione e romanizzazione quando le vuoi. Tiene anche un profilo d’ascolto su Last.fm e fa lo scrobble dei tuoi ascolti.

**Arrivi da LyricsX?** LyricsX non ha più nuove versioni da aprile 2022. Lyrimuse fa quello che faceva LyricsX, continua a ricevere aggiornamenti e aggiunge il supporto ai player in lingua cinese, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead e ai player web. Per i dettagli, vedi il [confronto verificato con LyricsX e Lyric Fever](docs/lyrics-apps-comparison.md).

**Installa** con Homebrew, su Apple Silicon o Intel. Ti evita anche l’avviso di Gatekeeper al primo avvio. Preferisci scaricarla da te? Prendi l’[ultima versione](https://github.com/Yudaotor/lyrimuse/releases/latest) e leggi [Per iniziare](#per-iniziare).

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.it.jpg">
  <img src="docs/images/hero-surfaces.it.jpg" alt="Dove Lyrimuse mostra il testo — finestra testo in stile Apple Music, capsula in stile Dynamic Island, testo fluttuante evidenziato parola per parola, testo nella barra dei menu, testo nella Touch Bar">
</picture>

<p align="center"><sub>Cinque modi per mostrare il testo: la Finestra testo, la capsula in stile Dynamic Island, il testo fluttuante evidenziato parola per parola, la barra dei menu e la Touch Bar</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Il motore dei testi di Lyrimuse — Gestione testi, pannello che spiega la scelta del testo per ogni brano con il punteggio di ogni risultato">
<p align="center"><sub>Gestione testi e il pannello che spiega perché un brano ha ricevuto proprio quel testo, con il punteggio di ogni candidato</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Il profilo d’ascolto di Lyrimuse — statistiche Last.fm, classifiche, panoramica degli ascolti quando non suona niente, mappa di calore annuale degli ascolti">
<p align="center"><sub>I tuoi numeri e le tue classifiche di Last.fm, la panoramica che vedi quando non suona niente e una mappa di calore del tuo anno in stile GitHub</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Le impostazioni di Lyrimuse — editor con anteprima dal vivo, scelta di più player compresi i player web, testo nella Touch Bar">
<p align="center"><sub>Il testo fluttuante e la Dynamic Island si regolano con un’anteprima dal vivo, puoi scegliere più di un player e il testo compare anche sulla Touch Bar</sub></p>

## Funzionalità

> Dove si trova ogni funzionalità nelle Impostazioni e se è attiva o no dopo l’installazione: vedi l’**[elenco delle funzionalità](docs/feature-list.it.md)**.

### Testo sincronizzato parola per parola, trovato in automatico
- **Evidenziazione parola per parola** che va a tempo con il brano mentre suona.
- **18 fonti dei testi, interrogate al posto tuo**: NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB, LyricFind (tramite YouTube Music), Deezer, AMLL (un database di testi parola per parola curato a mano), Soda Music (con i suoi tempi parola per parola), VIBE e Genie (entrambe forti sui brani coreani), PetitLyrics (forte sui brani giapponesi), Zing MP3 (forte sui brani vietnamiti), Megalobiz (testi sincronizzati dai suoi utenti, cercati solo per i brani che ascolti), Better Lyrics (cache pubblica dei testi di un’estensione open source per browser), Unison (il database di testi aperto creato dalla sua community) e i testi di Apple Music, se colleghi il tuo account nelle Impostazioni. I testi di Apple Music richiedono un abbonamento, e molti dei suoi brani hanno i tempi parola per parola. Non devi mai cercare da te.
- **Traduzione e romanizzazione** sotto il testo originale. Se la fonte ha una traduzione della community, ricevi quella. Altrimenti attiva “Traduci se manca” nelle Impostazioni (è disattivata per impostazione predefinita) e il Mac traduce il testo con il framework Translation di Apple, quindi il testo non lascia mai il tuo computer; quando non ci riesce, interviene un traduttore online. In “Fonti di traduzione” scegli quali traduttori usare e in che ordine; nell’elenco ci sono anche Bergamot, che traduce sul tuo Mac, Microsoft, DeepL, Niutrans e Google con la tua chiave API, e il modello IA che colleghi. Le lingue di destinazione sono 20. La romanizzazione si decide riga per riga: un brano cinese con una riga in giapponese riceve la pronuncia solo su quella riga, non il pinyin su tutto il resto. I brani in cantonese hanno il Jyutping, che riconosce le parole intere. I brani in min nan hanno la pronuncia fornita dalla fonte o, se manca, il Tâi-lô. Per il giapponese puoi scegliere invece il furigana: hiragana solo sopra i kanji, comodo se impari il giapponese con le canzoni. Hanno la pronuncia anche altre 18 lingue, tra cui russo, thailandese, greco e hindi, secondo la romanizzazione ufficiale di ciascuna lingua o uno standard ISO. Le pronunce parola per parola, come furigana, pinyin e Jyutping, stanno sotto il testo, o sopra se imposti “Posizione della pronuncia” su “Sopra”.
- **Duetti divisi per cantante.** Quando la fonte (o una voce di AMLL) indica chi canta quale riga, ogni parte viene mostrata a sé invece di due voci fuse in un unico blocco.
- **I tocchi di Apple Music nella Finestra testo**: i cori su una riga a parte sotto quella principale, le righe dei duetti che si sovrappongono illuminate insieme finché non finiscono entrambe, e le parole inglesi tenute a lungo che si gonfiano e brillano come fa Apple Music.
- **Cinese semplificato o tradizionale** per il testo, impostato a parte rispetto alla lingua dell’app.
- **Gestione testi**, per quando vuoi mettere ordine. Sfoglia, modifica, elimina o cerca di nuovo il testo di qualsiasi brano, eliminane molti in una volta e fai pulizia delle voci vuote lasciate da pubblicità e podcast. Se i tempi di un brano sono sfasati, sposta solo quel brano. Un pulsante riprova tutti i brani ancora senza testo, e una nuova scansione completa riassegna il testo a tutta la libreria con le regole di abbinamento attuali. Quello che hai corretto a mano non viene toccato. Il filtro “Poco affidabili” elenca i testi abbinati in automatico con il punteggio più basso, così puoi controllarli uno per uno. Puoi anche importare file .lrc o un’intera cartella, anche per brani che non hai ancora ascoltato, oppure lasciare che tenga d’occhio una cartella. Durante la riproduzione di un file locale MP3, M4A, FLAC o di un altro formato audio, può anche scrivere il testo nel file, così lo mostrano anche altri player.
- **Un brano, un solo testo.** Lo stesso brano ascoltato in player diversi o da edizioni diverse viene riconosciuto come uno solo: le sue voci condividono il testo e le tue modifiche manuali, e i loro ascolti si sommano. “Voci di questo brano” in Gestione testi le confronta riga per riga e separa quella abbinata per errore.
- **Correggi il testo direttamente dalla Finestra testo.** Cerca altri testi, riassocia il brano o modifica il testo nel tuo editor di testo. Quando modifichi un testo parola per parola cambiano solo le parole, quindi ogni parola mantiene i suoi tempi.
- **Funziona offline** per ogni brano il cui testo è già nella cache.

### Profilo d’ascolto e scrobble: Last.fm e ListenBrainz
- **Un profilo d’ascolto completo.** Collega Last.fm con un clic dalla riga Last.fm in cima alla barra laterale delle impostazioni (nessuna API Key da richiedere, nessun token da copiare e incollare), oppure ListenBrainz incollando il suo token, e hai i totali di oggi, degli ultimi 7 giorni e di sempre, quello che sta suonando adesso e i tuoi ascolti recenti con le copertine, ognuno con un cuore per mettere “Mi piace” (o toglierlo) su quel servizio. La Finestra testo, la capsula e il Testo web possono mostrare quante volte hai ascoltato il brano. Per impostazione predefinita ogni ascolto viene inviato a Last.fm come il brano corrispondente nel suo catalogo, così i crediti dei duetti, le grafie in cinese semplificato / tradizionale e suffissi come “ - Single” o “(Remastered)” finiscono sulla pagina giusta del brano; passa a “Originale” nelle Impostazioni per inviare esattamente quello che ha riportato il player. ListenBrainz ha la stessa modalità di associazione: artista e titolo vengono inviati con la stessa grafia usata per Last.fm, insieme agli ID di MusicBrainz ([come funziona lo scrobble](docs/scrobbling.it.md)).
- **Top artisti, album e brani** degli ultimi 7 giorni, degli ultimi 30 giorni, dell’anno o di sempre, sia su Last.fm sia su ListenBrainz, ognuno con quanto è salito o sceso rispetto al periodo precedente. Le classifiche di ListenBrainz sono calcolate sul tuo Mac dalla tua cronologia d’ascolto, con lo stesso criterio di Last.fm. Fai clic su un artista per vedere i suoi brani che ascolti di più.
- **Impronta**, una scheda tutta sua nelle pagine di entrambi i servizi. Si apre con i tuoi totali: quanti giorni sono passati dal primo scrobble, in quanti di questi hai ascoltato qualcosa e la media giornaliera, il tuo giorno record, la serie attuale e quella più lunga, quest’anno fino a oggi confrontato con lo stesso periodo di un anno precedente, e quanto manca al prossimo traguardo tondo. Sotto trovi una mappa di calore dell’anno in stile GitHub (fai clic su un giorno per vedere cosa hai ascoltato di più), quando ascolti per ora e giorno della settimana, da dove vengono i tuoi artisti più ascoltati e “Accadde oggi”, con quello che hai ascoltato in questa data negli anni passati.
- **Ogni ascolto viene salvato prima sul tuo Mac**, anche prima di collegare Last.fm. Collegalo più tardi e invia con un clic le ultime due settimane circa (Last.fm non accetta ascolti più vecchi). Anche gli ascolti che il Mac ha tenuto mentre l’invio a ListenBrainz era in pausa o non collegato si possono recuperare dalla pagina di ListenBrainz.
- **Decidi tu quando un ascolto conta**: al 50% come l’impostazione predefinita di Last.fm, al 75% o al 90%, oppure solo quando il brano finisce davvero, e se i brani sotto i 30 secondi contano. Last.fm e ListenBrainz hanno ciascuno la propria impostazione per entrambe le cose. Puoi anche escludere un player dall’uno o dall’altro servizio, così i suoi ascolti non compaiono mai in quella cronologia.
- **La stessa cronologia compare nella Finestra testo** quando non suona niente, così vedi una panoramica invece di uno schermo vuoto (ne parliamo più sotto). Con entrambi i servizi collegati, la Fonte delle statistiche sceglie da quale arriva.

### Testo fluttuante, nella barra dei menu, Dynamic Island, Touch Bar o in una finestra dedicata
- **Usa più player o lascia scegliere a Lyrimuse.** Apple Music, Spotify e Kaset vengono letti con il permesso di Automazione. QQ Music, NetEase Cloud Music, Kugou Music (anche la sua app per iPad e Kugou Concept sui Mac con Apple Silicon), Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music e LX Music vengono letti tramite MediaRemote di macOS e non richiedono alcun permesso. Attiva la combinazione che vuoi nelle Impostazioni, oppure lascia il rilevamento automatico e Lyrimuse segue quello che macOS mostra in “In riproduzione”.
- **Funziona anche la radio di Apple Music.** Il testo segue ogni brano di una stazione. Mentre parla il conduttore vedi il nome e il logo della stazione, non il brano precedente. La radio ha un offset dei tempi tutto suo, così sistemi una stazione una volta e non ci pensi più.
- **E anche i player nel browser.** Abbina il browser una volta e YouTube Music o Spotify Web funziona come qualsiasi altro player, con il testo sincronizzato sulla barra di avanzamento della pagina stessa. Valgono anche YouTube Music e Spotify installati come app da Chrome, Edge o Brave. Una prova con un clic ti dice subito se il browser si può controllare. Anche Firefox, Zen e gli altri browser basati su Firefox funzionano, una volta installata l’[estensione Lyrimuse](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/). Durante una pubblicità la capsula diventa nera e mostra quanto manca e quale pubblicità è su quante. Le pubblicità di YouTube Music hanno un pulsante per saltarle, oppure si possono saltare in automatico.
- **Scegli come vederlo**, in qualsiasi combinazione o per niente:
  - un testo fluttuante sulla scrivania che puoi trascinare ovunque, oppure fissare in alto al centro o appena sopra il Dock, e che resta sopra i giochi a schermo intero senza bordi;
  - una capsula in stile Dynamic Island in cima allo schermo. Parti da uno stile predefinito (Default, Minimale, A filo o Completo) o salva il tuo, e con “Testo in” metti il testo sotto il notch, nelle orecchie ai due lati, al centro della riga della barra dei menu, o da nessuna parte. Può mostrare l’illustrazione dell’album e sfocarla dietro la capsula, attenuare la riga del testo così che i clic ci passino attraverso, e comparire sulla schermata di blocco se lo attivi. Espansa, ha una fila di pulsanti di azione rapida che disponi tu, oppure aggiungi, rimuovi e sposti lì dove sono tenendo premuto o con il clic destro; uno di questi, “Apri pannello della barra dei menu”, apre il pannello proprio sotto la capsula. Fai clic sulla sua onda audio per cambiare dispositivo di uscita e regolare il volume;
  - la Touch Bar di un MacBook Pro che ce l’ha, con la riga che scorre mentre viene cantata, più l’illustrazione dell’album e i controlli di riproduzione se li vuoi, e si fa da parte mentre scrivi per lasciar vedere i suggerimenti;
  - una Finestra testo ridimensionabile, ispirata alla pagina del testo di Apple Music, con due colonne, una copertina sfocata sullo sfondo, l’intero brano che scorre fino alla riga corrente, l’illustrazione animata quando Apple Music ha una copertina animata per quel disco, e il video Spotify Canvas in loop del brano come sfondo quando c’è. Le parole si riempiono mentre vengono cantate, con lo spessore, il colore cantato e l’allineamento che scegli tu, ed “Evidenziazione HDR” può illuminare la parte cantata oltre il bianco su uno schermo HDR. I cursori “Scala del testo”, “Spaziatura”, “Attenua non cantato” e “Sfocatura” decidono quanto sono grandi le righe, quanto distano e quanto si attenuano e si sfocano quelle non cantate, e romanizzazione e traduzione possono avere ciascuna il proprio font, spessore e colore.
- **Testo nella barra dei menu (modalità testo).** La riga corrente sta direttamente nella barra dei menu. Le righe lunghe scorrono invece di essere troncate a metà (puoi tornare al troncamento). Una seconda riga può mostrare la riga successiva, la traduzione o la romanizzazione, e la capsula può fare lo stesso.
- **Un pannello nella barra dei menu da organizzare come Centro di Controllo.** Fai clic sull’icona nella barra dei menu per vedere il brano, i controlli di riproduzione e una griglia di moduli. Trascina, ridimensiona, aggiungi o rimuovi i moduli, tieni premuto su uno per le sue impostazioni e riordina la barra in basso. Puoi disporre i moduli anche dalle Impostazioni. Una scorciatoia apre il pannello, che si usa anche da tastiera.
- **Trascina la barra di avanzamento per spostarti nel brano**, nella Finestra testo e nella capsula.
- **Casuale, ripetizione, Preferito e volume** direttamente nella Finestra testo, dove il player lo consente: Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Bodian Music, Amazon Music e YouTube Music nel browser supportano ciascuno alcuni o tutti questi controlli, e NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music e LX Music hanno Preferito. Preferito c’è anche nella capsula espansa, e gli si può assegnare una scorciatoia.
- **Apri il brano là dove si trova** dal menu “⋯” o dal pannello delle informazioni. Apple Music lo apre nell’app, Spotify salta al brano in riproduzione e KKBOX apre il brano, l’album o l’artista nella sua app. QQ Music, Soda Music, Spotify, Amazon Music e YouTube Music (quando lo ascolti in Kaset) aprono la pagina web del brano, dell’album o dell’artista, e NetEase Cloud Music apre la pagina del brano. Lyrimuse ha trovato il link mentre cercava il testo, oppure l’ha letto dai dati del player sul tuo Mac, quindi non c’è niente da cercare.
- **Quando non suona niente**, la Finestra testo mostra i totali di oggi e di questa settimana, una scheda “Accadde oggi” e i tuoi ascolti recenti con le copertine, ognuno con il link alla pagina dell’album o dell’artista in Apple Music.
- **Una Finestra testo in formato mini**: una piccola scheda che mostra una riga, due righe o l’intero testo che scorre, con sfondo, colore del testo, font, spessore e colore cantato tutti suoi; il karaoke parola per parola si può disattivare solo per lei.
- **Testo web su telefono, tablet o in diretta.** Apri la Finestra testo in un browser su un altro dispositivo e usala come secondo schermo, con i controlli di riproduzione e il tocco per saltare a una riga, se li consenti. “Uscita OBS” porta il testo fluttuante nella tua diretta come fonte browser trasparente. Entrambi restano su questo Mac finché non consenti l’accesso dalla rete locale, e gli altri dispositivi si collegano scansionando un codice QR.
- **Note sul brano, note sull’album e biografie degli artisti.** Fai clic sul titolo, sull’artista o sul nome dell’album nella Finestra testo o nella capsula espansa per saperne di più. Le note sull’album e le biografie degli artisti vengono da Apple Music oppure, quando non ha niente, da Soda Music (brani ascoltati in Soda Music, solo con l’interfaccia in cinese), Kugou Music (brani ascoltati in Kugou Music, solo con l’interfaccia in cinese), NetEase Cloud Music (solo con l’interfaccia in cinese), dagli articoli di Wikipedia mostrati da YouTube Music (nella lingua dell’interfaccia) o da Last.fm; le note sul brano vengono da QQ Music (solo con l’interfaccia in cinese) o da Last.fm.
- **Personalizza l’aspetto come preferisci**: il font (quello di sistema o i tuoi file .ttf / .otf), la dimensione, i colori di testo / sfondo / ombra, temi salvati o un colore preso dall’illustrazione dell’album in riproduzione, la larghezza del testo fluttuante e in più un colore arcobaleno che scorre sul testo.
- **Nascosto in screenshot, registrazioni e condivisioni dello schermo.** Tu lo vedi, gli altri no.
- **Si nasconde quando metti in pausa**, così non resta sulla scrivania a far niente. Può anche farsi da parte durante i brani strumentali, i brani senza testo e le app a schermo intero, e il testo fluttuante può seguirti sullo schermo della finestra che stai usando.

### Dettagli di tutti i giorni
- **Inglese, cinese semplificato, cinese tradizionale, giapponese, coreano, spagnolo, francese, tedesco, italiano, portoghese brasiliano, vietnamita, russo, ucraino, thailandese, turco e hindi**, e il cambio di lingua ha effetto subito, senza riavviare. Hai notato una traduzione goffa? Le pull request sono benvenute; ogni lingua ha una guida di stile in `lyrimuse/Localization/`.
- **Liquid Glass su macOS 26.** Le Impostazioni, il pannello della barra dei menu, la Finestra testo, Gestione testi e la guida di configurazione lo usano, e quasi tutti possono restare chiari o scuri invece di seguire il sistema.
- **Scorciatoie da tastiera** per ogni azione, da nascondere tutti i testi ad aggiungere il brano ai preferiti. Di serie non ne è impostata nessuna, quindi i tasti li scegli tu. Ogni azione ha anche un link `lyrimuse://` che puoi richiamare da Comandi Rapidi, Raycast o Alfred, e da Comandi Rapidi un link può restituire il brano in riproduzione ([Schema URL](docs/url-scheme.it.md)).
- **Cerca nelle Impostazioni.** Scrivi nella barra laterale e la pagina scorre fino alla riga corrispondente e la evidenzia, aprendo un gruppo chiuso se serve.
- **Si aggiorna da sé.** Controlla per conto suo, o quando lo chiedi dalla barra dei menu. Gli aggiornamenti si installano dalla pagina “Aggiornamento software” nelle Impostazioni, con le note di rilascio e l’avanzamento proprio lì, e puoi scegliere di ricevere le versioni beta. Un aggiornamento scaricato si installa da solo quando non sei al Mac e non c’è niente in riproduzione, e se dopo un giorno non è ancora installato, o esce una nuova versione mentre il download automatico è disattivato, compare un pallino sull’icona nella barra dei menu e una notifica ti avvisa.
- **Si avvia insieme ai player**, con un’impostazione per ogni player e in entrambe le direzioni: aprili quando si apre Lyrimuse, apri Lyrimuse quando si aprono loro e, se vuoi, chiudi Lyrimuse quando tutti i player che segue sono stati chiusi.
- **Avvio silenzioso**, se preferisci che parta senza nessuna finestra, solo con l’icona nella barra dei menu.
- **Passi a un nuovo Mac?** Esporta tutta la configurazione e importala lì. Se qualcosa va storto, c’è anche l’esportazione della diagnosi con un clic.

### Extra facoltativi

<details>
<summary>ListenBrainz, stato su Discord, una pagina “in riproduzione” da condividere e riepiloghi giornalieri / settimanali / mensili / annuali</summary>

Sono tutti disattivati finché non li attivi nelle Impostazioni:

- **Scrobble anche su [ListenBrainz](https://listenbrainz.org).** Ogni ascolto va a entrambi i servizi dalla stessa lettura del player, così le due cronologie restano allineate. Con Last.fm Pro, anche gli ascolti dal tuo iPhone (registrati tramite Last.fm) vengono copiati in ListenBrainz, così hai un’unica cronologia per entrambi i dispositivi invece di due. Puoi anche importare la cronologia di Last.fm da un file esportato. La sua pagina ha le stesse statistiche, classifiche e impronta della pagina di Last.fm, e lì puoi eliminare un ascolto; ListenBrainz lo rimuove allo scoccare dell’ora successiva. Puoi mettere in pausa l’invio, e gli ascolti restano sul tuo Mac finché non li recuperi. Un ascolto che non è stato inviato aspetta in coda e viene reinviato più tardi. ListenBrainz ha un suo elenco di player da inviare (separato da quello di Last.fm) e ti avvisa quando ListenBrainz è collegato anche a Spotify o sta importando da Last.fm, il che registrerebbe ogni brano due volte.
- **Una pagina pubblica “in riproduzione” da condividere**: riproduzione in tempo reale, cronologia, un libro degli ospiti, reazioni, un contatore delle visite, una classifica dei 10 artisti più ascoltati, un look da disco in vinile, temi chiaro e scuro e anteprime dei link come si deve nelle app di chat. La **[guida alle funzioni web](https://github.com/Yudaotor/nowplaying-workers#readme)** la illustra passo per passo con gli screenshot.
- **Riepiloghi degli ascolti giornalieri, settimanali, mensili e annuali**, inviati a tutti i canali che vuoi: Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack o un webhook generico. Ogni canale può inviare una prova, e una cronologia delle consegne mostra cosa è arrivato.
- **Mostra su Discord cosa stai ascoltando.** Il tuo profilo e l’elenco degli amici mostrano il player che usi, il brano, l’artista, l’illustrazione dell’album e una barra di avanzamento, e il titolo del brano e l’artista rimandano alle loro pagine sul sito di quel player. La riga dell’album può mostrare la riga cantata, e puoi aggiungere fino a due pulsanti. Nell’angolo della copertina c’è un piccolo badge di Lyrimuse o del player (o nessuno), e un brano in pausa può restare visibile con un’icona di pausa. Scegli tu quali player contano, puoi mostrare solo il player senza nominare il brano e puoi nasconderlo per un po’.

ListenBrainz e Discord sono in **Servizi collegati**, in cima alla barra laterale delle Impostazioni, sotto Last.fm, “Push web” è sotto **Lab** e “Avvisi push” sta con le altre sezioni. Ogni scheda spiega i suoi passaggi di configurazione: dove ottenere una chiave API o un token, come collegare un account, come ottenere l’URL webhook del tuo servizio push. La pagina web è l’unica con una guida a parte, e non ti serve tutta. Con il solo ListenBrainz configurato, la pagina mostra già la riproduzione in tempo reale e la cronologia, senza bisogno di un Cloudflare Worker. Pubblicane uno se vuoi anche il libro degli ospiti, le reazioni, il contatore delle visite, la classifica dei 10 artisti e aggiornamenti più rapidi; la guida spiega come.

</details>

**Fonti dei testi personalizzate (funzione sperimentale).** In **Impostazioni › Lab › Fonti dei testi personalizzate** puoi aggiungere una fonte dei testi scegliendo un file JavaScript presente sul tuo Mac o incollando l’URL https di uno script; da quel momento Lyrimuse la interroga insieme alle fonti integrate. Prima dell’aggiunta vengono elencati gli host dichiarati dallo script e gli ID dei brani che chiede di ricevere; lo script viene aggiunto solo dopo la tua conferma. Ogni fonte viene eseguita in un proprio processo con restrizioni e può accedere solo a quegli host; dal suo pannello dei dettagli puoi provarla con il titolo di un brano. Uno script può prevedere impostazioni, come l’indirizzo e il token di accesso di un server gestito da te, che compili dal pannello dei dettagli della fonte; le credenziali vengono salvate in Portachiavi e Lyrimuse le inserisce nelle richieste che lo script invia agli host che dichiara, senza consegnarle allo script. Uno script può anche chiederti di scegliere una cartella e leggere i file dei testi .lrc, .ttml e .txt che contiene. Anche questi elementi vengono elencati prima dell’aggiunta. Oltre ai testi, uno script può fornire un link alla pagina del brano, una copertina e la grafia abituale del nome dell’artista; la copertina e il nome vengono usati se Lyrimuse non li ha trovati altrove. Con “Algoritmo di associazione” impostato su “Ordine di priorità”, le fonti attive possono essere collocate in qualsiasi punto dell’ordine. Una fonte che fornisce testi propri invece di inoltrare quelli di un’altra può essere contrassegnata come “Fonte indipendente” nel suo pannello dei dettagli (disattivata per impostazione predefinita), così che lei e le altre fonti dei testi possano confermarsi a vicenda. Per una fonte aggiunta da un URL, o il cui script indica un URL di aggiornamento, gli aggiornamenti vengono verificati automaticamente al massimo una volta al giorno finché è attiva o dopo che è stata disattivata automaticamente (puoi disattivare “Verifica aggiornamenti automaticamente”), e puoi fare clic su “Verifica aggiornamenti” in qualsiasi momento; una nuova versione viene solo segnalata, decidi tu se aggiornare, e un aggiornamento che chiede più permessi va confermato di nuovo. Se uno script è firmato, Lyrimuse ne memorizza la chiave pubblica e da quel momento accetta solo aggiornamenti firmati con la stessa chiave. Una fonte che dà errori ripetuti o usa troppa memoria viene disattivata automaticamente e l’elenco ne indica il motivo; i testi già ottenuti restano, basta selezionarla di nuovo in Testo › Fonte per ripristinarla, e gli errori avvenuti offline o durante un guasto del suo server non vengono contati. Quando un server segnala che per la giornata restano 100 richieste o meno, queste vengono riservate al brano in riproduzione e alla ricerca manuale, e le ricerche in background attendono il ripristino della quota. Puoi aggiungerne quante vuoi e tenerne attive al massimo 10 contemporaneamente. Il repository include due script di esempio: uno per LRCLIB e un modello per un server gestito da te. Puoi usarli così come sono o come punto di partenza per scriverne uno tuo; la [guida agli script](docs/plugins/README.md) (in inglese) spiega come fare. Gli altri script li scegli e li aggiungi tu, e Lyrimuse non li verifica; per i problemi che riguardano lo script stesso, rivolgiti al suo autore. La funzione è ancora sperimentale e l’API degli script può cambiare nelle versioni future.

## Per iniziare

Le versioni sono firmate con il certificato del progetto, non con un Apple Developer ID, quindi nessuna delle opzioni qui sotto richiede un account Apple Developer. Il rovescio della medaglia è che la prima volta che apri l’app, Gatekeeper dice che “proviene da un’azienda di sviluppo non identificata”. Homebrew (opzione A) risolve la cosa per te. Con le altre opzioni è previsto, non è un bug, e l’opzione B spiega come superarlo una volta per tutte.

### Opzione A: installa con Homebrew (consigliata)

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

L’installazione toglie in automatico la quarantena di Gatekeeper (serve una volta sola), quindi non c’è altro da fare dopo. Apri Lyrimuse da `/Applications` (o da Spotlight) appena `brew install` ha finito. `brew upgrade --cask lyrimuse` installa le nuove versioni allo stesso modo.

### Opzione B: scarica a mano una versione già compilata

1. Scaricala dalla [pagina Releases](https://github.com/Yudaotor/lyrimuse/releases). **Prima controlla quale Mac hai** ( → Informazioni su questo Mac → “Chip”: `Apple M…` è Apple Silicon, `Intel Core…` è Intel):

   | Il tuo Mac | Download |
   | --- | --- |
   | Apple Silicon (M1 e successivi) | `Lyrimuse-*-macos-apple-silicon.dmg` o `.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg` o `.zip` |
   | Entrambi, con un solo download (più Mac) | `Lyrimuse-*-macos-universal.dmg` |

   Con il dmg, fai doppio clic per montarlo e trascina `Lyrimuse.app` sull’alias `Applications` lì accanto; con lo zip, decomprimilo e trascina `Lyrimuse.app` in `/Applications`. I due formati installano esattamente la stessa app, e lo zip è accompagnato da un `.sha256` se vuoi verificare il download (`shasum -c Lyrimuse-*.zip.sha256` dalla stessa cartella).

   I primi due contengono solo il codice per quel chip: prendi quello adatto al tuo Mac. `-universal` li contiene entrambi. Alla maggior parte delle persone non serve: è pensato per installare la stessa copia su più Mac con chip diversi. Pesa circa il doppio e, su Apple Silicon, macOS 27 e successivi possono avvisare che l’app “deve essere aggiornata” perché contiene codice Intel (Apple rimuoverà Rosetta in macOS 28; l’app in realtà non ha nessun problema).

   **Entrambe le architetture ricevono gli aggiornamenti automatici dall’app.** Il feed elenca due voci per la stessa versione, una per architettura: ai Mac Apple Silicon arriva la build `-apple-silicon`, ai Mac Intel quella `-intel`, e Sparkle sceglie da solo per ogni computer. Se hai installato `-universal`, con l’aggiornamento successivo quel Mac passa alla build per il suo chip. (Fino alla v1.4.0 compresa veniva servito solo Apple Silicon; chi aveva un Mac Intel doveva tornare qui a mano.)
2. Al primo avvio macOS si rifiuterà di aprirla, con “Apple non è in grado di verificare che Lyrimuse non contenga malware che potrebbero danneggiare il Mac o compromettere la tua privacy” o “proviene da un’azienda di sviluppo non identificata”. Sbloccala una volta, nel modo che ti è più comodo tra questi:

   - **Terminale (consigliato, funziona sempre):**
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     Poi apri l’app come al solito. Basta farlo una volta per ogni download.
   - **Impostazioni di Sistema → Privacy e sicurezza:** prova ad aprire l’app una volta (verrà bloccata), poi apri **Impostazioni di Sistema → Privacy e sicurezza**, scorri fino in fondo e fai clic su **Apri comunque** accanto all’avviso su Lyrimuse. Se ti viene chiesto, conferma ancora una volta.
   - **Clic destro → Apri (solo macOS 14):** nel Finder, fai clic con il tasto destro su `Lyrimuse.app` e scegli **Apri**, poi conferma ancora una volta nella finestra di dialogo. Da macOS 15 Apple ha tolto questa possibilità.

   Fallo solo per una build di cui ti fidi davvero: quella della pagina Releases di questo repository o una che hai compilato tu.

### Dopo qualsiasi opzione

Apri Lyrimuse da `/Applications`. La configurazione guidata del primo avvio ti accompagna nella scelta di un player (Apple Music, QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Spotify, Kaset, Pear Desktop, Aeri, Spotube, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana, Serato DJ, IINA, Any Listen, VLC, LX Music, WeRead, Apple Podcasts o rilevamento automatico), nella concessione del permesso di Automazione se hai scelto Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana o VLC (gli altri non richiedono alcun permesso per leggere le informazioni di base del brano) e nell’attivazione del motore dei testi (così testi e illustrazioni continuano a essere trovati anche a finestra chiusa). Completa la procedura e il testo comparirà subito (vedi [lyrimuse/README.md](lyrimuse/README.md) per altre opzioni di compilazione).

Per il testo non serve altro. Gli extra facoltativi si possono configurare più tardi dalle Impostazioni, quando vuoi.

<details>
<summary><b>Affida l’installazione a un’IA</b></summary>

Usi un agente IA che può usare il terminale del tuo Mac (Claude Code, Codex CLI, Gemini CLI, …)? Incollagli il blocco qui sotto così com’è e farà per te tutto quello che c’è nelle opzioni A/B. Le istruzioni gli permettono di installare solo questa app. Non userà `sudo` e non toccherà le impostazioni di sicurezza dell’intero sistema:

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
<summary><b>Compila dal codice sorgente</b></summary>

**Prerequisiti, da installare una volta sola** (salta quelli che hai già):

```bash
xcode-select --install
brew install go
```

Il primo comando installa i Command Line Tools di Xcode; se `swift --version` funziona già, li hai. Il secondo installa Go: va bene qualsiasi versione dalla 1.21 in poi, e `build.sh` passa da solo alla 1.27.4.

Poi `build.sh` compila in un colpo solo sia l’app sia il suo motore dei testi (il processo in background chiamato `lyrimuse-engine`):

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

Di base compila solo per l’architettura di questo Mac. `./build.sh --universal` compila un’app con arm64 e x86_64.

`build.sh` termina elencando le architetture di ogni binario nel bundle e segnala tutto quello che non corrisponde alla destinazione, che manchi una slice o ce ne sia una in più. Non assemblare a mano gli asset di una release: `./package.sh` compila ogni architettura una volta e produce zip + sha256 + dmg per ciascuna, più un dmg con entrambe, e si rifiuta di creare i pacchetti se le architetture sono sbagliate.

Tutti i player tranne Apple Music, Audirvana e Serato DJ, e anche il rilevamento automatico, richiedono inoltre [ungive/media-control](https://github.com/ungive/media-control). Se manca, `build.sh` lo installa da solo tramite Homebrew, quindi neanche questo è un passaggio che devi fare tu.

</details>

## Domande frequenti

### Come faccio ad avere il testo di Apple Music fluttuante sulla scrivania del Mac, sempre in primo piano?
Attiva il testo fluttuante nelle Impostazioni. Resta sopra tutte le finestre, in ogni Spazio. Trascinalo dove vuoi, oppure fissalo in alto al centro o appena sopra il Dock. Se il testo ha i tempi parola per parola, ogni parola si riempie mentre viene cantata. Puoi nasconderlo da screenshot, registrazioni e condivisioni dello schermo, e farlo sparire mentre la musica è in pausa. Funziona allo stesso modo con gli altri player supportati e con i player web; l’elenco è nella [domanda più sotto](#funziona-con-spotify-qq-music-o-netease-cloud-music-o-solo-con-apple-music).

### Posso mostrare il testo di Spotify nella barra dei menu del Mac?
Sì. Attiva la modalità testo della barra dei menu e la riga corrente compare nella barra dei menu, per Spotify o per qualsiasi altro player supportato. Le righe lunghe scorrono invece di essere troncate, e una seconda riga può mostrare la riga successiva, la traduzione o la romanizzazione. Non serve collegare un account Spotify. Lyrimuse chiede una volta il permesso di Automazione per Spotify, che fornisce la posizione di riproduzione esatta e fa funzionare i pulsanti di riproduzione. Se rifiuti, il testo compare lo stesso, ma i tempi arrivano da MediaRemote di macOS e possono essere sfasati di circa un secondo.

### Mostra il testo parola per parola per QQ Music, NetEase Cloud Music, Kugou o Soda Music?
Sì, purché il testo abbia i tempi parola per parola. NetEase Cloud Music, QQ Music, Kugou, Soda Music, AMLL e Apple Music spesso li hanno, e quelle righe si riempiono parola per parola. Un testo con i soli tempi per riga illumina un’intera riga alla volta. E il player non limita da dove arriva il testo: un brano in riproduzione in Soda Music può ritrovarsi con il testo parola per parola di QQ Music, se è quello con il punteggio migliore.

### Serve un account Apple Developer per installarla?
No. Le versioni sono firmate con il certificato del progetto invece che con un Apple Developer ID, quindi l’account non serve né a te né al progetto. È anche il motivo del passaggio di Gatekeeper da fare una volta, descritto in “Per iniziare” qui sopra.

### Lyrimuse è sul Mac App Store?
No. Installala con Homebrew (opzione A qui sopra) o scaricala dalla [pagina Releases](https://github.com/Yudaotor/lyrimuse/releases) (opzione B). In entrambi i casi, da lì in poi gli aggiornamenti arrivano dall’app.

### Lyrimuse è gratuita?
Sì. È open source con licenza GPL-3.0. Non ci sono versioni a pagamento, acquisti in-app o account da creare. Last.fm e gli altri servizi sono a tua scelta. Se ti è utile e vuoi sostenerla, puoi [sponsorizzarla su GitHub](https://github.com/sponsors/Yudaotor) o [offrire un caffè all’autore](https://yudaotor.github.io/donate/) con Alipay o WeChat Pay.

### Posso controllare QQ Music, NetEase Cloud Music o Soda Music quando un’altra app ha il controllo dei media di sistema?
Sì. Quando qualcosa, per esempio un video nel browser, occupa “In riproduzione” di macOS, i tasti multimediali del sistema vanno a quell’app; allora Lyrimuse preme riproduci/pausa, precedente e successivo nella barra dei menu di QQ Music, di NetEase Cloud Music, di Kuwo Music, di MyGo Music o di Cog, nella barra di riproduzione di Soda Music o di Bodian Music, nella finestra della modalità musica di IINA o nella barra di riproduzione di Any Listen, lasciando il player in background. Serve il permesso Accessibilità (Impostazioni → Player); senza, quei pulsanti aprono quella pagina. In questa situazione non puoi spostarti nel brano. Su macOS 27 il permesso si trova in **Impostazioni di Sistema → Privacy e sicurezza → Controllo del dispositivo e accesso ai dati**; le versioni precedenti lo chiamano **Accessibilità**. A VLC gli stessi comandi arrivano tramite il suo AppleScript, che richiede il permesso di Automazione.

### Funziona con Spotify, QQ Music o NetEase Cloud Music, o solo con Apple Music?
Con tutti questi, più Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset (un’app per YouTube Music), Pear Desktop (un’app desktop open source per YouTube Music), Aeri (in precedenza ytm-rs, un client nativo di YouTube Music scritto in Rust), Spotube (un client musicale open source con il catalogo fornito dai plugin), Reamp, il player in stile Winamp, VOX, il player locale lossless e hi-res, Pine Player, il player locale gratuito che riproduce quasi ogni formato, foobar2000, il classico player locale arrivato da Windows, Cog, player locale open source che riproduce anche i formati chiptune e tracker, Swinsian, player locale pensato per librerie di grandi dimensioni, Plexamp, il lettore musicale di Plex per il proprio server, MyGo Music, open source, che riproduce file locali e aggiunge altre fonti tramite plugin, Audirvana, player hi-res per audiofili, Serato DJ, software per DJ molto usato dai DJ professionisti, IINA, lettore multimediale open source basato su mpv, LX Music, open source, Any Listen, lettore musicale personale open source, VLC, lettore multimediale open source di VideoLAN, WeRead per gli audiolibri, e Apple Podcasts, integrata in macOS (gli episodi non sono trattati come brani, ma se Podcasts ha in cache la trascrizione di un episodio, la mostra parola per parola; serve l’accesso completo al disco): 31 player in tutto. Oppure lascia che rilevi in automatico quello che macOS mostra in “In riproduzione”. Gli episodi dei podcast di Spotify mostrano titolo, nome del programma e copertina, e se Spotify ha una trascrizione sincronizzata, appare parola per parola. Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana e VLC chiedono il permesso di Automazione (Spotify, Kaset, VOX e Swinsian lo usano per i tempi esatti e i pulsanti di riproduzione; Audirvana non comunica nulla a “In riproduzione”, quindi brano, posizione e pulsanti di riproduzione passano tutti da lì; VLC lo usa solo per il volume e per i pulsanti di riproduzione quando un’altra app occupa “In riproduzione”). Gli altri 24 non richiedono alcun permesso per leggere le informazioni di base del brano tramite MediaRemote di macOS; i pulsanti casuale, ripeti e Preferito di QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music e Amazon Music, e casuale, ripeti e volume di Reamp, foobar2000 e Cog, richiedono il permesso Accessibilità; Pine Player lo usa per leggere la sua barra di avanzamento, perché riporta la posizione solo al secondo. Anche IINA lo usa per leggere la sua barra di avanzamento, perché la posizione che riporta all’inizio di un brano è in ritardo di qualche decimo di secondo. Con la finestra della modalità musica aperta, Lyrimuse lo usa anche per premere il pulsante di ripetizione di quella finestra e, quando un’altra app occupa “In riproduzione”, i suoi pulsanti riproduci/pausa, precedente e successivo. Any Listen lo usa per premere i pulsanti dell’ordine di riproduzione e dei preferiti nella sua barra di riproduzione e, quando un’altra app occupa “In riproduzione”, i suoi pulsanti riproduci/pausa, precedente e successivo. Anche i pulsanti Casuale e Ripeti di VLC e la lettura della sua playlist per preparare in anticipo il testo dei brani successivi lo usano, ma solo se Lyrimuse ha già questo permesso; per VLC non viene mai richiesto. Con KKBOX, StreetVoice, Amazon Music, LX Music o Any Listen viene considerato anche il testo che l’app ha già salvato per il brano, e nessuna delle tre viene mai contattata.

### Posso mostrare il testo di KKBOX o Amazon Music sul Mac?
Sì. Entrambi vengono letti tramite MediaRemote di macOS, quindi non c’è niente da autorizzare, e il loro testo compare fluttuante sulla scrivania, nella barra dei menu, nella capsula e nella Finestra testo come per qualsiasi altro player. Se KKBOX o Amazon Music hanno già salvato un testo per il brano, viene considerato anche quello, con un peso maggiore. Lyrimuse non accede mai a nessuno dei due servizi e non invia loro niente. Le altre fonti vengono interrogate comunque, quindi se una di loro ha qualcosa di meglio, come i tempi parola per parola, vince quella.


### Funziona con LX Music (洛雪音乐)?
Sì. LX Music viene letto tramite MediaRemote di macOS, quindi non c’è niente da autorizzare. Quando ascolti un brano in LX Music, viene considerato anche il testo che ha salvato per quel brano (parola per parola quando la piattaforma ce l’ha), con un peso maggiore, e i brani successivi della lista che stai ascoltando hanno il testo pronto in anticipo. Lyrimuse legge solo i dati di LX Music sul tuo Mac e non gli invia mai niente.

### Funziona con un’app desktop per YouTube Music?
Sì, con [Kaset](https://github.com/sozercan/kaset), un’app nativa e open source per YouTube Music su Mac. Kaset viene letto con il permesso di Automazione, che dà tempi esatti e pulsanti di riproduzione funzionanti, e il testo di YouTube Music stesso è tra i risultati. Funziona anche [Pear Desktop](https://github.com/pear-devs/pear-desktop), un client desktop open source, tramite “In riproduzione” di macOS e senza permessi aggiuntivi. Allo stesso modo funziona [Aeri](https://github.com/grapedjuice/ytm-rs) (in precedenza ytm-rs), un client nativo di YouTube Music scritto in Rust. Funziona anche YouTube Music nel browser, vedi più sotto.

### Che aspetto ha il testo sulla scrivania?
Come un karaoke sulla scrivania. La riga corrente fluttua sopra le finestre, ogni parola si riempie mentre viene cantata quando il testo ha i tempi parola per parola, e la traduzione o la romanizzazione possono stare accanto. Puoi cambiare font, dimensione, colori di testo, sfondo e ombra e la larghezza, e far sì che il colore del testo segua l’illustrazione dell’album. Lo stesso testo può anche stare nella barra dei menu, in una capsula in stile Dynamic Island sotto il notch o in una finestra completa in stile Apple Music, in qualsiasi combinazione.

### La capsula Dynamic Island funziona su un Mac senza notch?
Sì. Su uno schermo senza notch, come un MacBook meno recente o un monitor esterno, la capsula sta in alto al centro, alta quanto la barra dei menu. Nelle Impostazioni scegli su quale schermo metterla.

### Il testo funziona senza connessione a Internet?
Sì, per ogni brano di cui ha già trovato il testo, perché è nella cache sul tuo Mac. La prima ricerca di un brano richiede una connessione, e lo stesso vale per la traduzione online.

### Qualcuno dei miei dati lascia il Mac?
Per trovare il testo deve interrogare le fonti dei testi sul brano in riproduzione: NetEase, QQ, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz, Better Lyrics, Unison e Apple Music, se l’hai collegato. Se hai aggiunto fonti dei testi personalizzate e sono attive, durante la ricerca del testo le informazioni sul brano vengono passate anche agli script che hai aggiunto, insieme agli ID dei brani forniti dal player e a quelli che altre fonti dei testi trovano per il brano, se uno script li dichiara e tu l’hai confermato, e ogni script può accedere solo agli host che dichiara. Anche le impostazioni che compili per uno script e i file dei testi della cartella che scegli per lui possono essere inviati a questi host. Le copertine, i link di Apple Music e gli artisti accreditati di un brano arrivano dall’iTunes Search API, e le altre grafie del nome di un artista da MusicBrainz. Per qualche brano il cui titolo è scritto in modo diverso da un servizio all’altro e che non si riesce a identificare altrimenti, fino a due righe del testo già trovato vengono inviate a NetEase come termini di ricerca; se disattivi NetEase in “Fonti dei testi”, non vengono inviate. La traduzione automatica è disattivata per impostazione predefinita; con “Traduci se manca” attiva, il testo viene tradotto prima sul tuo Mac, e solo le righe che non riesce a tradurre vanno a un traduttore online (per impostazione predefinita la traduzione web di Google, poi MyMemory). Microsoft, DeepL, Niutrans, Google con la tua chiave API o un modello IA ricevono il testo solo se li configuri in “Fonti di traduzione”. La cronologia degli ascolti, i testi in cache e le impostazioni restano in file sul tuo Mac, a meno che tu non colleghi Last.fm, ListenBrainz o il relay web facoltativo. I dati di utilizzo anonimi (versioni, quali funzioni sono attive, riepiloghi dei crash; mai titoli di brani o account) vengono inviati una volta al giorno per impostazione predefinita, e puoi disattivarli in Impostazioni › Info. L’elenco completo è più sotto, in [Licenza e diritti d’autore](#licenza-e-diritti-dautore).

### Posso avere la romanizzazione del giapponese o del coreano, o la traduzione in cinese del testo?
Sì. La romanizzazione si decide riga per riga, quindi un brano che mescola più lingue ha la pronuncia solo dove serve. Per il giapponese si può mostrare il romaji o il furigana (hiragana sopra i kanji). La traduzione è quella della community della fonte del testo, quando c’è; altrimenti, una volta attivata “Traduci se manca” (disattivata per impostazione predefinita), arriva dalla traduzione automatica sul dispositivo o online, in una qualsiasi delle 20 lingue.

### Quali versioni di macOS supporta?
macOS 14 Sonoma o successivi (Sequoia, Tahoe e più recenti), su Apple Silicon o Intel. La traduzione di Apple sul dispositivo richiede macOS 15 Sequoia o successivi; su macOS 14 attiva Bergamot in “Fonti di traduzione” per tradurre sul Mac.

### Supporta i Mac Intel?
Sì, con un pacchetto dedicato (vedi l’opzione B qui sopra). Dalla v1.5.0 gli aggiornamenti automatici funzionano anche su Intel, quindi le nuove versioni arrivano proprio come su Apple Silicon.

### Può mostrare il testo di YouTube Music o Spotify in riproduzione nel browser?
Sì. Abbina il browser una volta nelle Impostazioni e YouTube Music o Spotify Web funziona come qualsiasi altro player. Il testo segue la barra di avanzamento della pagina invece di andare a intuito, e una prova con un clic ti dice, prima di impegnarti, se il browser si può controllare. In Firefox, Zen e negli altri browser basati su Firefox, installa prima l’[estensione Lyrimuse](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/).

### Può fare lo scrobble di Apple Music su Last.fm da Mac?
Sì, è l’altra metà dell’app. Collega Last.fm con un clic dalle Impostazioni e ogni ascolto da Apple Music (o da qualsiasi altro player supportato) viene scrobblato, con lo stato “in riproduzione” in tempo reale. Gli ascolti vengono salvati prima sul tuo Mac, quindi quelli di prima del collegamento non vanno persi: una volta collegato, fai clic su “Recupera” per inviare quelli delle ultime due settimane circa. Scegli tu quando un ascolto conta (50%, 75%, 90% o l’intero brano), puoi escludere alcuni player e puoi inviare allo stesso tempo anche a ListenBrainz.

### Come fa Lyrimuse a non scegliere il testo sbagliato?
Non prende semplicemente la prima fonte che risponde. Ogni risultato di ogni fonte riceve un punteggio con lo stesso metodo: quanto corrispondono titolo, artista, album e durata, più aspetti come la presenza dei tempi parola per parola. Vince il punteggio più alto. Puoi vedere questa decisione per qualsiasi brano, con il punteggio di ogni risultato e il motivo per cui ha vinto il vincitore. Se più tardi salta fuori una corrispondenza migliore, Lyrimuse può passarci in automatico, ma il testo che hai scelto a mano è bloccato e non viene mai sostituito. La ricerca manuale mostra gli stessi punteggi e le stesse etichette, così una versione sbagliata si riconosce facilmente prima di sceglierla.

### E se il testo è fuori sincrono o sbagliato?
Se i tempi sono sfasati, spostali per quel brano; l’offset viene ricordato. Se è il testo sbagliato o la versione sbagliata, apri la ricerca manuale. Vedrai ogni risultato di ogni fonte con il suo punteggio, e quello che scegli viene bloccato, così l’abbinamento automatico non lo sostituisce. Puoi anche modificare a mano il testo di qualsiasi brano in Gestione testi.

### Posso salvare il testo come file .lrc?
Succede già. Ogni brano con un testo ha un file `.lrc` con i tempi per riga, più `.tr.lrc` per la traduzione e `.roma.lrc` per la romanizzazione, quando ci sono. I tempi parola per parola vengono salvati a parte, in TTML per impostazione predefinita. Nelle Impostazioni puoi passare a `.yrc` (il formato YRC di NetEase), Enhanced LRC, QRC o KRC perché altri player possano leggerli, e tenerne più di uno. I file sono in `~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/`, e puoi spostare la cartella nelle Impostazioni.

### LyricsX è ancora mantenuto, e in cosa Lyrimuse è diversa da LyricsX o Lyric Fever?
L’ultima versione di LyricsX è la v1.6.3, di aprile 2022. Funziona su macOS 10.11 e successivi e supporta Apple Music, Spotify e alcuni player più vecchi. Lyric Fever si concentra su Spotify e Apple Music e richiede macOS 15. Lyrimuse richiede macOS 14 e aggiunge QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead e LX Music, i player nel browser, il pinyin / il Jyutping cantonese / il Tâi-lô del min nan / la romanizzazione di giapponese e coreano riga per riga, più la pronuncia per altre 18 lingue come russo e thailandese, e lo scrobble su Last.fm / ListenBrainz con le tue statistiche d’ascolto. Il confronto fianco a fianco è nella [pagina di confronto](docs/lyrics-apps-comparison.md).

## Risoluzione dei problemi

Se il testo non compare, apri **Fonti dei testi** nelle Impostazioni e fai clic su **Prova** per vedere quale fonte non è raggiungibile. Se non basta, usa **Esporta diagnosi** e allega il file a una [issue](https://github.com/Yudaotor/lyrimuse/issues); contiene già l’autodiagnosi completa del servizio in background.

<details>
<summary>Autodiagnosi da riga di comando</summary>

Lo stesso controllo, eseguito dal Terminale:

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

Aggiungi `-local-only` per non usare la rete, o `-json` per avere l’output in JSON.

</details>

## Feedback

- **Problemi e idee**: nell’app, apri Impostazioni › Info › **Segnala un problema**, oppure fai clic con il tasto destro sull’icona nella barra dei menu e scegli **Aiuto › Segnala un problema…**. Si apre una nuova issue su GitHub con la tua versione, macOS e il player attuale già compilati; scegli il tipo di segnalazione: bug, testo mancante o sbagliato, richiesta di un player o richiesta di funzionalità.
- **Testo sbagliato per un brano**: apri **Cerca testi** per quel brano in **Gestione testi** e fai clic su **Non trovi il testo giusto? Segnalalo su GitHub** in basso a sinistra. I dettagli del brano, la fonte del testo in uso e le fonti che hanno restituito risultati vengono allegati.
- **Domande**: chiedi nella [categoria Q&A](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a) delle Discussions.
- **Parla con altri utenti**: entra nel [server Discord](https://discord.gg/N7gVy66Gp3), nel [gruppo Telegram](https://t.me/lyrimuse) o nel [gruppo QQ](https://qm.qq.com/q/Nb4TlwfnQy) (791558369, in cinese). Anche lì puoi fare domande, segnalare problemi o proporre funzionalità; su Discord il cinese ha un suo canale di chat e un suo forum di feedback.
- **Senza account GitHub**: scrivi a yudaotor@qq.com. Il pulsante con la busta sulla riga **Segnala un problema** in Impostazioni › Info inserisce la tua versione e macOS; fai clic con il tasto destro per copiare l’indirizzo.
- **Problemi di sicurezza**: segnalali in privato come descritto in [SECURITY.md](SECURITY.md), non in una issue pubblica.

## Disinstallazione

Se l’hai installata con Homebrew basta un comando, che ferma anche il motore dei testi in background:

```bash
brew uninstall --cask lyrimuse
```

Per eliminare anche impostazioni, cache dei testi, log e credenziali nel Portachiavi, usa invece `brew uninstall --zap --cask lyrimuse`.

Se l’hai installata a mano, **trascinare `Lyrimuse.app` nel Cestino non basta**: il motore dei testi in background resta registrato nel sistema. Scarica prima lo script di disinstallazione e guarda cosa è installato:

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`: ferma i servizi in background e conserva i tuoi dati
- `zsh uninstall.sh --purge`: elimina anche impostazioni, cache e log; prima elenca tutto e ti chiede di digitare `yes`

Infine trascina `Lyrimuse.app` nel Cestino.

## Licenza e diritti d’autore

- **Lyrimuse in sé è [GPL-3.0](LICENSE).** I componenti open source e i dati dei dizionari inclusi nell’app (media-control, Sparkle, KeyboardShortcuts e i dizionari di OpenCC, rime-cantonese e taibun) mantengono le loro licenze; i testi completi sono in [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES), incluso anche nell’app e consultabile da **Impostazioni → Info → Licenze di terze parti**.
- **Testi, illustrazioni e metadati dei brani appartengono ai rispettivi titolari dei diritti.** Lyrimuse si limita a cercarli, metterli in cache e mostrarli: quello che restituiscono le API pubbliche dei testi viene salvato sul tuo Mac (`~/Library/Application Support/me.yudaotor.lyrimuse/`) solo perché tu lo veda. La cache si può eliminare in qualsiasi momento da Gestione testi o rimuovendo quella cartella. I testi lasciano il tuo Mac solo tramite funzioni che attivi tu: gli ascolti inviati a ListenBrainz includono il testo, il relay web invia il testo in corso alla tua pagina di riproduzione lo stato di Discord può mostrare la riga cantata e la traduzione online di riserva invia le righe al traduttore. L’unica eccezione fa parte della ricerca del testo stessa: con la fonte NetEase attiva, quando il titolo di un brano non si riesce a identificare altrimenti, fino a due righe del testo già trovato vengono inviate a NetEase come termini di ricerca. I testi di Megalobiz arrivano dalla sua API pubblica, riservata all’uso personale e non commerciale: Lyrimuse la interroga solo per i brani che ascolti o cerchi tu, non scarica mai il catalogo in blocco e rimanda alla pagina del testo su megalobiz.com dalle info del brano nella finestra dei testi, dal testo sul web, da Gestione testi e dalla ricerca dei testi. I testi di Better Lyrics vengono letti dalla cache pubblica di quell’estensione open source per browser, senza chiave API; gran parte di ciò che contiene proviene in origine da Apple Music. I testi di [Unison](https://unison.betterlyrics.org/) arrivano dalla sua API pubblica, senza chiave API; ovunque compaiano, Lyrimuse mostra “Lyrics from Unison” e chi li ha inviati, ed elimina la copia locale quando Unison rimuove un testo. Non vengono inviati a ListenBrainz, al relay web né a Discord.
- **Lyrimuse è un progetto open source indipendente.** Non è affiliato, approvato né collegato in alcun modo ad Apple, Tencent (QQ Music), NetEase (NetEase Cloud Music), Kugou, Kuwo, Douyin (Soda Music), KKBOX, Amazon (Amazon Music), China Mobile (Migu Music), Spotify, Kaset, LX Music, Google (YouTube Music, Google Traduttore), Microsoft, DeepL, Niutrans, Last.fm, ListenBrainz, MusicBrainz, LRCLIB, LyricFind, Deezer, Naver (VIBE), KT (Genie), SyncPower (PetitLyrics), VNG (Zing MP3), Megalobiz, Better Lyrics, Unison, AMLL o SponsorBlock. I loro nomi e marchi appartengono ai rispettivi proprietari e compaiono qui solo per indicare quali player, fonti dei testi e servizi sono coinvolti.
- **Questo è tutto ciò che lascia il tuo Mac.** Ogni richiesta in uscita viene scritta in un registro di controllo locale (solo host e operazione, mai parametri o credenziali), incluso in “Esporta diagnosi”. Apri una voce per i dettagli:

<details>
<summary>Ricerca del testo</summary>

La ricerca del testo invia artista, titolo e album del brano (più la durata, alle fonti che la accettano) alle 18 fonti dei testi elencate sopra; una fonte che disattivi in “Fonti dei testi” non viene più interrogata per i testi, e i testi già in cache continuano a essere usati. Tre delle fonti, finché sono attive, servono anche ad altro oltre ai testi, e anche questo si interrompe quando le disattivi. A NetEase viene chiesto l’elenco delle tracce dell’album del brano; quando troppo poche fonti restituiscono un testo, artista, album e titolo vengono usati anche per cercare il titolo con cui NetEase registra il brano, e se ancora non si trova nulla e c’è già del testo disponibile, fino a due righe vengono inviate a NetEase come termini di ricerca. A QQ Music vengono chiesti la grafia abituale del nome di un artista (viene inviato solo il nome dell’artista), il link alla pagina QQ Music del brano e una copertina di riserva (artista e titolo, poi i dettagli del brano tramite il suo ID QQ Music); quando il player non riporta l’artista, viene inviato solo il titolo. Al catalogo di Apple Music vengono chiesti il titolo originale del brano, i suoi artisti accreditati e la lingua in cui è cantato, tramite l’ISRC del brano o il suo ID traccia Apple Music; queste richieste sono anonime e non richiedono alcun account collegato. MusicBrainz e l’iTunes Search API non sono fonti dei testi e non hanno un interruttore. MusicBrainz viene interrogato per nome dell’artista: una volta, per un nome cinese, per ogni nuovo artista il cui nome non contiene caratteri cinesi, e per le altre grafie registrate dell’artista quando la ricerca del testo trova troppo poco (l’“Associazione intelligente” di Last.fm fa lo stesso quando non trova una voce ufficiale del brano nel catalogo di Last.fm, e in quel caso invia anche artista e titolo all’iTunes Search API e, se il nome dell’artista è in cinese, giapponese o coreano, alla ricerca di YouTube Music, per trovare il nome con cui l’artista è accreditato in inglese); con Last.fm collegato, le classifiche cercano lì anche i loro artisti tramite l’ID MusicBrainz per ottenere paese/regione e link, e i loro album tramite l’ID MusicBrainz dell’artista più il nome dell’album per ottenere il link Spotify dell’album. Una volta trovato l’album, la sua pagina di incorporamento pubblica di Spotify (open.spotify.com) viene richiesta tramite quell’ID album Spotify per ottenere i link Spotify dei brani nelle classifiche, senza effettuare l’accesso; anche questo avviene solo con Last.fm collegato.

</details>

<details>
<summary>Copertine, biografie degli artisti e dati dei brani</summary>

In background, Lyrimuse confronta anche i brani nella cache per riconoscere versioni e grafie diverse dello stesso brano: tramite ISRC con MusicBrainz, tramite ID traccia Apple Music con il catalogo di Apple Music e tramite ID brano NetEase con NetEase. Vengono inviati solo questi ID, e l’operazione prosegue anche con le fonti dei testi disattivate. L’iTunes Search API riceve artista, titolo e album (oppure un ID traccia o album di Apple Music, quando è noto): una volta per ogni nuovo brano per la copertina e il link di Apple Music, per completare l’album quando il player non lo riporta e, quando la ricerca del testo trova troppo poco, per verificare gli artisti accreditati e il titolo originale del brano in alcuni store regionali; anche le copertine dell’app e la pagina a riposo le inviano artista + titolo. Con Kaset o Pear Desktop, la copertina che riportano viene scaricata dal server di immagini di YouTube Music (googleusercontent.com), e ogni nuovo ID video che riproduce viene inviato una volta a YouTube Music per verificare se è un episodio di podcast (gli episodi non vengono trattati come brani). Con Aeri, un ID video che Lyrimuse riesce a riconoscere viene verificato allo stesso modo, e con la sua connessione Stream Deck attiva, Lyrimuse comunica solo con la porta di Aeri su questo Mac. Con l’Open API di LX Music attiva, Lyrimuse comunica solo con la porta di LX Music su questo Mac, e quando il sistema non ha una copertina per il brano scarica, una volta, quella indicata da LX Music. Le note sull’album e le biografie degli artisti richiedono le pagine pubbliche di Apple Music dell’album e dell’artista tramite i loro ID Apple Music, senza alcun account Apple; quando l’interfaccia è in cinese e Apple Music non ha biografia dell’artista né note sull’album, l’ID NetEase Cloud Music del brano viene usato per trovare gli artisti accreditati e l’album, poi la presentazione di quell’artista o di quell’album su NetEase viene scaricata tramite il suo ID, anche qui senza effettuare l’accesso. Con l’interfaccia in cinese, le note sul brano richiedono anche i dettagli del brano a QQ Music tramite il suo ID brano QQ Music, sempre senza effettuare l’accesso. Mentre QQ Music è in riproduzione, gli stessi dettagli vengono richiesti una volta per brano con qualsiasi lingua dell’interfaccia, per distinguere audiolibri e altri programmi parlati dai brani (i loro sottotitoli compaiono comunque, ma non vengono scrobblati né mostrati come brani). La data di nascita o di formazione e i generi di un artista vengono richiesti al catalogo di Apple Music tramite l’ID dell’artista, in forma anonima. Le presentazioni di artista e album di NetEase, le note sul brano di QQ Music e questa richiesta al catalogo di Apple Music non vengono effettuate finché la fonte dei testi corrispondente è disattivata; ciò che è già stato recuperato continua a essere mostrato. Quando Apple Music non ha un’illustrazione animata per l’album, l’ID album QQ Music viene inviato a QQ Music per cercare una copertina animata; se c’è, l’indirizzo del video viene richiesto tramite il suo ID video QQ Music mentre la Finestra testo è aperta, e il video viene scaricato dal server video di QQ Music (tencentmusic.com), senza effettuare l’accesso. Se non ce l’ha neanche QQ Music, l’ID NetEase Cloud Music del brano viene inviato a NetEase per cercarla lì, con l’identità ospite anonima che NetEase assegna ai visitatori senza account; il video arriva dal server video di NetEase (126.net). Mentre Kugou è in riproduzione, artista e titolo vanno una volta alla ricerca web di Kugou per trovare la pagina web del brano, senza effettuare l’accesso. Mentre Kuwo Music riproduce qualcosa che segnala senza album, artista e titolo vanno alla ricerca di Kuwo, e l’ID dell’album trovato lì viene inviato una volta a Kuwo per chiedere i dettagli di quell’album, così da riconoscere i contenuti parlati come fiabe e audiolibri (non vengono scrobblati né trattati come brani), senza effettuare l’accesso. Mentre Bodian Music è in riproduzione, l’ID Kuwo dell’album del brano viene inviato a Kuwo una volta per album per lo stesso scopo, sempre senza effettuare l’accesso. Lo sfondo Spotify Canvas della Finestra testo legge solo la cache che Spotify tiene sul tuo Mac e non chiede niente a Spotify; un video trovato lì viene scaricato una volta dalla CDN di Spotify (canvaz.scdn.co), inviando solo l’indirizzo del video. Le note sull’album e le biografie degli artisti possono anche cercare l’album su YouTube Music per artista e nome dell’album (i brani ascoltati in Kaset o in YouTube Music sul web usano gli ID di album e artista riportati dal player) e scaricare la descrizione di Wikipedia dalle pagine dell’album e dell’artista su YouTube Music; per i brani ascoltati in Soda Music, le pagine di condivisione pubbliche dell’album e dell’artista vengono richieste tramite gli ID riportati da Soda Music. Nessuno dei due richiede un account. Con l’interfaccia in cinese, per i brani riprodotti in Bodian Music e per quelli che LX Music riproduce da Kuwo, l’ID Kuwo del brano viene inviato a Kuwo per trovare gli ID dell’album e dell’artista, e le presentazioni dell’album e dell’artista vengono poi richieste tramite quegli ID, anche qui senza effettuare l’accesso. Per i brani ascoltati in Kugou Music, il motore chiede una volta a Kugou a quale album appartiene il file in riproduzione; con l’interfaccia in cinese, la presentazione dell’album su Kugou viene poi richiesta tramite quell’ID album e quella dell’artista tramite l’ID dell’artista dell’album, sempre senza effettuare l’accesso.

</details>

<details>
<summary>Traduzione</summary>

La traduzione automatica di riserva (disattivata per impostazione predefinita, e usata solo quando la traduzione Apple sul dispositivo non è disponibile) invia il **testo stesso del brano**, a blocchi, prima all’endpoint della traduzione web di Google e quello che resta non tradotto a MyMemory; la richiesta a MyMemory contiene un parametro e-mail generato a caso, mai il tuo. Il download di un modello di traduzione Bergamot (la funzione è disattivata per impostazione predefinita) avviene dai server di Mozilla, che vedono il tuo indirizzo IP e le lingue scelte. Questo è l’ordine predefinito: in “Fonti di traduzione” puoi cambiarlo e attivare o disattivare ogni fonte; con tutte le fonti online disattivate, nessun testo viene inviato per la traduzione. Microsoft Translator, DeepL e Niutrans sono nello stesso elenco, disattivati per impostazione predefinita; se ne attivi uno, il testo va anche a quel servizio quando arriva il suo turno, insieme alla chiave API che hai inserito, conservata nel portachiavi di macOS. Anche Google Traduttore, nello stesso elenco, accetta una tua chiave API di Google Cloud Translation: se la inserisci, quando tocca a Google il testo e la chiave vanno prima all’API Cloud Translation (translation.googleapis.com), e all’endpoint della traduzione web solo se la chiave viene rifiutata o non è raggiungibile; anche questa chiave è conservata nel portachiavi. La riga Modello IA (anch’essa disattivata di default) invia il testo e, se l’hai inserita, la chiave API all’indirizzo compatibile con OpenAI che indichi, come OpenAI, Gemini, Claude, DeepSeek, OpenRouter o Groq; se indichi un modello in esecuzione su questo Mac (Ollama, LM Studio), il testo non lascia il tuo Mac. Anche questa chiave è conservata nel portachiavi.

</details>

<details>
<summary>Segmenti dei video musicali, richieste DNS e aggiornamenti</summary>

Mentre in YouTube Music è in riproduzione un video musicale, i primi quattro caratteri dell’hash SHA-256 dell’ID video vanno a SponsorBlock per trovare i segmenti non musicali del video, così che il testo resti allineato alle immagini; da questo SponsorBlock non può capire di quale video si tratti. Quando il DNS di sistema non riesce a risolvere il dominio di una fonte dei testi, questo viene risolto con DNS-over-HTTPS tramite Cloudflare (1.1.1.1) e Google (8.8.8.8). La pagina Info chiede all’API di GitHub il numero di stelle al massimo una volta ogni sei ore e, se scegli di ricevere gli aggiornamenti beta, l’elenco delle versioni al massimo una volta all’ora; i controlli degli aggiornamenti scaricano l’appcast e l’aggiornamento da GitHub Releases o dal mirror dell’autore su dl.yudaotor.me (Aggiornamento software › Origine aggiornamenti; in Automatico, nella Cina continentale si prova prima il mirror) e non inviano alcun profilo di sistema. Finché Last.fm è collegato con l’API Key integrata e quella chiave ha Pro, la pagina Last.fm legge un piccolo file dallo stesso mirror al massimo una volta ogni sei ore per mostrare quando scade Pro; la richiesta non contiene nulla su di te.

</details>

<details>
<summary>Dati di utilizzo anonimi</summary>

“Condividi dati di utilizzo anonimi” è attivo per impostazione predefinita (Impostazioni › Info › Diagnosi e dati; la schermata di benvenuto al primo avvio ha lo stesso interruttore). Al massimo una volta al giorno invia al server dell’autore (telemetry.yudaotor.me, un Cloudflare Worker) un ID di installazione casuale generato sul tuo Mac, se Lyrimuse è stato installato da zero o aggiornato da una versione precedente, le versioni di Lyrimuse e di macOS, il chip, l’identificativo del modello di Mac (come `Mac17,3`) e, se lo schermo integrato ha il notch, le sue dimensioni, se lo schermo supporta il tocco e il livello, la posizione e le dimensioni delle finestre di sistema vicine al notch che stanno sopra le finestre normali (vengono nominati solo i processi di Apple), la lingua dell’interfaccia e quelle di sistema, la regione impostata in macOS, quali funzioni sono attive (superfici di visualizzazione, player selezionati, quali fonti dei testi integrate sono disattivate, quale algoritmo di associazione è scelto, gli interruttori di traduzione e pronuncia, se Lyrimuse compare nel Dock, si apre al login e riceve gli aggiornamenti beta, se sono collegati account come Last.fm, di quali player e browser di terze parti ti fidi (solo i bundle ID), quali player web hai abbinato, se Lyrimuse è stato installato con Homebrew o scaricato direttamente, in quali formati vengono salvati i tempi parola per parola (TTML, YRC e così via), i nomi delle impostazioni che hai cambiato rispetto ai valori predefiniti (non i valori), quale opzione è scelta nelle impostazioni a scelta singola come lo stile dell’icona nella barra dei menu, in quale fascia rientrano la larghezza, la larghezza espansa e la dimensione del carattere del testo nel notch e quali permessi mancano ai player selezionati), lo stato degli aggiornamenti (se il controllo automatico e il download e l’installazione automatici sono attivi, da quanto un aggiornamento già scaricato è in attesa, l’esito dell’ultimo controllo degli aggiornamenti, quali origini hanno usato l’ultimo controllo e l’ultimo download e quale è impostata, se Lyrimuse viene eseguito da una cartella Applicazioni, da un’immagine disco, da una copia che macOS ha spostato in una posizione temporanea o da altrove (mai il percorso) e da quanto tempo è in esecuzione), quali player hanno riprodotto musica nei giorni precedenti, quante volte l’app si è bloccata (per i primi blocchi di ogni giorno anche quanto sono durati, quanto dopo l’avvio o il risveglio, l’ultimo player usato, quali finestre di Lyrimuse erano aperte, quale pagina delle Impostazioni era visibile e quante volte ne è stato ricalcolato il layout durante il blocco, se erano aperte, lo stato termico e la pressione della memoria del sistema, quante pagine di memoria Lyrimuse ha dovuto rileggere dal disco nel frattempo, quanta memoria occupava Lyrimuse in quel momento (come fascia), quanto tempo di CPU ha usato il thread principale durante il blocco, se era in attesa di qualcosa o del suo turno sul processore e con quale priorità, con quanto ritardo è partito il controllo dei blocchi di Lyrimuse stesso, se era un blocco di prova provocato apposta da un link di debug, se lo schermo era bloccato o spento, da quanto il Mac era stato sbloccato, se macOS aveva abbassato la priorità di Lyrimuse e lo stack delle chiamate del thread principale: nomi delle funzioni di sistema e offset del codice in Lyrimuse, insieme all’ID di build del programma in esecuzione; per un blocco che non si è risolto, anche gli stack di chiamate di altri quattro thread al massimo, nella stessa forma, con i nomi dei thread o delle code), quanti di quei blocchi sono avvenuti a schermo bloccato o con priorità abbassata, quante volte macOS ha interrotto un ciclo di layout infinito in una finestra di Lyrimuse (quale finestra, il nome della classe e la fase di layout) e quante volte hai aperto la Finestra testo, scelto un testo a mano, regolato la sincronizzazione, condiviso una scheda del testo, scritto un testo nel file del brano o espanso il testo nel notch (e quante di queste volte con un dito), e quanti dei brani ascoltati hanno avuto un testo sincronizzato per parola, per riga o solo testo, erano strumentali o sono rimasti senza testo (e quanti di questi perché nessuna fonte ha risposto, perché una fonte ha il brano ma non il testo o perché nessuna fonte lo ha), da quale fonte dei testi venivano i testi per parola, per riga o solo testo, se quelli per parola e per riga sono stati letti dal tuo Mac o presi online, e quanti di quelli con il testo erano in ciascuna lingua (in base al testo); quando Lyrimuse o il motore dei testi va in crash, invia anche un riepilogo del crash (il tipo di eccezione e il segnale, il motivo indicato da macOS per la chiusura del processo (senza percorsi; può contenere la posizione e le dimensioni di una finestra), il giorno in cui è avvenuto, i nomi delle funzioni nello stack senza percorsi, l’ID di build del programma andato in crash, quali tipi di finestre di Lyrimuse erano aperte, quale pagina delle Impostazioni era visibile, se erano aperte, e se era un crash di prova provocato apposta da un link di debug). Insieme all’attività dei giorni precedenti invia anche, solo come fasce (per esempio 200–400 MB) e mai come valori esatti, la memoria massima usata ogni giorno da Lyrimuse e dal motore dei testi, quella usata di solito durante la giornata, quanto tempo di CPU ha usato ciascuno per ora di funzionamento e per quanto tempo la finestra testo e quella delle Impostazioni sono state visibili sullo schermo ogni giorno. Invia anche, per lettore e solo come fasce, l’offset dei tempi dei testi: quanti brani hanno mostrato testi sincronizzati in quel lettore e, per l’offset finale di ogni brano, se è stato regolato a mano quel giorno, ripreso da una calibrazione precedente o impostato per una stazione radio, se anticipa o ritarda il testo e quanto è ampio (meno di 0,3 s, 0,3–1 s, 1–3 s, 3 s o più), oltre alla fascia dell’offset che le Impostazioni applicano a quel lettore. Conta anche, per giorno, cosa è successo scrivendo i testi nei file dei brani, separatamente per “Scrivi automaticamente nei file dei brani” e “Scrivi nel file del brano…”: quante scritture sono riuscite, quante hanno sostituito un testo scritto da un’altra app e quante sono state saltate o non sono riuscite, con il motivo solo come tipo (per esempio il file è in un archivio cloud o il suo formato non è supportato), più l’estensione del file (per esempio M4P) quando non è possibile scrivere in quel formato o nei suoi tag, e mai il nome o il percorso del file. Il giorno in cui Lyrimuse viene installato da zero (non dopo un aggiornamento) invia inoltre, una sola volta, un riepilogo di quella giornata: fin dove è arrivata la guida iniziale e se è stata completata, se è stato rilevato un player, se è stato riprodotto un brano, se è stato mostrato un testo e se è stata aperta la Finestra testo, quanti brani sono stati riprodotti e quanti di questi sono rimasti senza testo (solo come fasce), e se ogni permesso chiesto dalla guida è stato concesso, negato, chiesto ma ancora senza risposta o saltato. Non invia mai titoli di brani, artisti, album, percorsi locali, nomi di account o credenziali; il server non conserva gli indirizzi IP, solo il paese o la regione che Cloudflare ne ricava. Se lo disattivi, non viene inviato niente.

</details>

<details>
<summary>Account che colleghi: Last.fm, ListenBrainz, Discord</summary>

Oltre a questo, solo i servizi che colleghi tu: Last.fm, ListenBrainz, le piattaforme di notifiche push, il relay web facoltativo (la cui pagina dei 10 artisti più ascoltati cerca gli avatar degli artisti su Deezer). Con “Mostra su Discord” attivo nelle impostazioni di Discord, titolo, artista, album, nome del player, avanzamento della riproduzione, URL della copertina e link al brano e all’artista (più la riga cantata e i link dei tuoi pulsanti, se li attivi) vengono passati all’app Discord sul tuo Mac, che li mostra sul tuo profilo; quando possibile, la copertina è quella fornita dal tuo player, quella già presente sul tuo relay web o la stessa immagine su NetEase Cloud Music, QQ Music o Apple Music (quando il motore passa alla copertina del tuo player, ne scarica una volta una miniatura per verificare che corrispondano); altrimenti viene cercata su iTunes tramite l’ID brano o album di Apple Music (o per artista + titolo), e per un video senza nient’altro si usa l’URL della miniatura YouTube del video. Con Apple Music, la ricerca per ID brano avviene anche quando il relay ha già la copertina, per ottenere la pagina dell’artista. Una volta collegato, l’avatar Discord mostrato nelle Impostazioni (e, se ne usi una, la decorazione dell’avatar per l’anteprima) viene scaricato dal server di immagini di Discord (cdn.discordapp.com), e mentre la pagina Discord delle Impostazioni è aperta, la sua anteprima scarica la copertina dall’URL presente nel tuo stato per disegnarla.

</details>

<details>
<summary>Copertine più nitide quando quella del player è piccola</summary>

Quando la copertina del player è piccola, il motore scarica le miniature della copertina corrispondente su NetEase Cloud Music, QQ Music o Apple Music, della copertina che conserva il player stesso (compresi i server di immagini di KKBOX e Amazon Music, e quelli di Kuwo e Migu dietro le copertine di LX Music e Bodian Music) e delle copertine che arrivano con i risultati delle fonti dei testi (come i server di immagini di Kugou, Soda Music e Deezer), per verificare se si tratta della stessa immagine; quando l’URL di una copertina non ne indica le dimensioni, scarica anche l’inizio dell’immagine per leggerle. Viene inviato solo l’URL dell’immagine.

</details>

<details>
<summary>Testo web e Uscita OBS</summary>

Con “Testo web” o “Uscita OBS” attivi (entrambi disattivati per impostazione predefinita), Lyrimuse serve una pagina su questo Mac (porte 3939 e 3940, se non le cambi); solo questo Mac può aprirla finché non attivi “Consenti accesso dalla rete locale”, dopodiché i dispositivi della tua rete che hanno il link (contiene una chiave casuale) possono vedere il testo corrente, la copertina e l’avanzamento e, con “Consenti controllo remoto” attivo, controllare la riproduzione. Di sua iniziativa non invia niente a nessuno.

</details>

<details>
<summary>Fonti dei testi personalizzate</summary>

Se hai aggiunto fonti dei testi personalizzate e sono attive (in Lab; non ce ne sono finché non ne aggiungi una), durante la ricerca del testo ogni script che hai aggiunto riceve titolo, artista, album e durata del brano e, se noto, il suo ISRC, oltre alla lingua dell’interfaccia, alla lingua di traduzione scelta e, se nota, alla lingua del brano; uno script può inviare richieste solo agli host che dichiara, e che cosa invia dipende dallo script. Uno script può anche dichiarare di voler ricevere gli ID dei brani: la riga “ID dei brani” mostrata prima dell’aggiunta indica quali chiede e, dopo la tua conferma, Lyrimuse gli passa anche gli ID corrispondenti forniti dal player quando cerca il testo del brano in riproduzione o di quelli che lo seguono. I tipi sono dieci: l’ID del brano nel catalogo di Apple Music, l’ID traccia Spotify, l’ID video YouTube, l’ASIN di Amazon Music e l’ID brano di NetEase, QQ Music, Soda Music, Kugou, Kuwo e KKBOX. Lo script riceve solo quelli che ha dichiarato e che Lyrimuse conosce in quel momento; provengono dal player e dai dati che questo conserva sul tuo Mac, e Lyrimuse non invia alcuna richiesta per ottenerli. Dal tipo di ID ricevuto lo script capisce anche su quale servizio il brano è in riproduzione. Anche un ISRC può indicarglielo, perché Lyrimuse lo ottiene dal player solo con Spotify e Amazon Music. Uno script può anche dichiarare di voler ricevere gli ID trovati da altre fonti dei testi, indicati nella riga “ID di altre fonti”: dopo la tua conferma, in quelle stesse ricerche riceve anche gli ID brano di NetEase e QQ Music che le fonti integrate NetEase e QQ Music hanno trovato per il brano durante quella ricerca. Non ce ne sono quando quella fonte è disattivata o non ha trovato il brano, e Lyrimuse non invia alcuna richiesta aggiuntiva per ottenerli. Le altre ricerche (nuovi tentativi con un’altra grafia dell’artista o del titolo, ricerche in background, ricerca manuale e pulsante “Prova”) continuano a inviare solo le informazioni sul brano indicate sopra; se preferisci non condividere questi ID, non aggiungere uno script che li dichiara, oppure disattiva o rimuovi la fonte. Uno script può chiedere che il testo dei brani che usano già i suoi testi venga recuperato di nuovo, per esempio quando inizia a fornire più contenuti: la prossima volta che uno di quei brani viene riprodotto, Lyrimuse gli chiede di nuovo il testo, inviando le informazioni sul brano indicate sopra e il risultato di ricerca che lo script aveva restituito per quel brano. I testi restituiti da uno script possono essere accompagnati dall’indirizzo di una copertina su uno degli host che dichiara. Lyrimuse scarica l’immagine da quell’indirizzo quando non ha trovato nessuna copertina altrove e usa questa, e quando la copertina fornita dal player è piccola, per verificare se quella dello script è una copia più nitida della stessa immagine; in tal caso viene usata quella copia. Anche Gestione testi la scarica per mostrare la copertina accanto ai risultati dello script, ad esempio quando cerchi i testi. Tutti questi download vanno solo agli host che lo script dichiara e nessuno avviene mentre la fonte è disattivata. L’indirizzo in sé non viene mai inviato a ListenBrainz né a Discord, e il relay web mostra una copia che il motore ha scaricato e caricato sul tuo relay. Uno script può dichiarare impostazioni, che compili dal pannello dei dettagli della fonte: i valori di testo vengono salvati non cifrati su questo Mac e lo script può leggerli; le credenziali vengono salvate nel tuo portachiavi di login, un elemento per fonte che viene eliminato quando rimuovi la fonte, e Lyrimuse non ne consegna i valori allo script: li inserisce soltanto, dove lo script lo richiede, nelle intestazioni delle richieste dirette agli host che ha dichiarato. Uno script può anche dichiarare di leggere una cartella: dopo che ne hai scelta una, lo script può leggere nomi (compresi quelli delle sottocartelle), dimensioni, date di modifica e contenuto dei file .lrc, .ttml e .txt di quella cartella e delle sue sottocartelle fino a due livelli, e può inviarli agli host che dichiara; la posizione della cartella e gli altri file che contiene non gli vengono forniti. Quando aggiungi una fonte con “Incolla URL…”, Lyrimuse scarica lo script dall’URL https che hai inserito; per verificare gli aggiornamenti, lo scarica un’altra volta dall’URL di aggiornamento indicato dallo script (o, se non ne indica uno, dall’URL da cui è stato aggiunto): quando fai clic su “Verifica aggiornamenti” o “Aggiorna…” e, finché “Verifica aggiornamenti automaticamente” è attiva (lo è per impostazione predefinita), al massimo una volta al giorno per ogni fonte attiva o disattivata automaticamente. Queste richieste contengono soltanto il numero di versione di Lyrimuse: niente cookie, account, informazioni sul brano o sul dispositivo, né la versione dello script installato. I dati di utilizzo anonimi non includono nomi, indirizzi né host dei tuoi script, e i testi che ne provengono vengono conteggiati sotto un’unica etichetta.

</details>

## Struttura del progetto

Questo repository contiene l’app:

- [`lyrimuse/`](lyrimuse) — l’app vera e propria (Swift, SwiftUI + AppKit)
- [`lyrimuse-engine/`](lyrimuse-engine) — il motore in background che trova testi e illustrazioni e li passa all’app (Go); viene compilato e incluso nell’app in automatico

<details>
<summary>La pagina web facoltativa: due repository affiancati</summary>

L’esperienza web facoltativa vive in due repository affiancati, così puoi fare il fork di uno dei due senza toccare l’app:

| Repository | Ruolo |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | La pagina web “in riproduzione” da condividere, più un modello pronto per il fork |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | Il relay su Cloudflare Worker e il badge live per il README che ci stanno dietro, con una guida completa per configurare tutto da zero |

```
this repo (app + engine)  ──push──▶  nowplaying-workers (relay)  ◀──read──  nowplaying (web page)
```

</details>

## Ringraziamenti

Grazie a [LyricsX](https://github.com/ddddxxx/LyricsX), che ha mostrato cosa poteva essere il testo sulla scrivania del Mac.

<details>
<summary>I progetti open source e i dati della community su cui si basa Lyrimuse</summary>

- [media-control](https://github.com/ungive/media-control) e [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter): leggere cosa è in riproduzione su macOS
- [Sparkle](https://github.com/sparkle-project/Sparkle): aggiornamenti dall’app
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts): scorciatoie globali
- [OpenCC](https://github.com/BYVoid/OpenCC): conversione tra cinese semplificato e tradizionale
- [rime-cantonese](https://github.com/rime/rime-cantonese): Jyutping cantonese
- [taibun](https://github.com/andreihar/taibun) e [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase): Tâi-lô del min nan
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db): testi parola per parola creati dalla community
- [LRCLIB](https://lrclib.net): database aperto di testi sincronizzati
- [Better Lyrics](https://better-lyrics.boidu.dev/): cache pubblica dei testi di un’estensione open source per browser
- [Unison](https://unison.betterlyrics.org/): database di testi aperto creato dalla sua community; i dati sono usati secondo la Unison Community License 1.0
- [SponsorBlock](https://sponsor.ajay.app): segmenti non musicali nei video musicali

</details>

I testi delle licenze sono in [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).
