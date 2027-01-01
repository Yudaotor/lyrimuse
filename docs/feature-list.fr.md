<!-- Généré par scripts/gen-feature-list.py à partir de shared/feature-list.json et shared/settings-catalog.json ; pour modifier la liste, modifiez ces fichiers. -->

# Liste des fonctionnalités de Lyrimuse

[English](feature-list.md) · [简体中文](feature-list.zh-CN.md) · [繁體中文](feature-list.zh-Hant.md) · [日本語](feature-list.ja.md) · [한국어](feature-list.ko.md) · [Español](feature-list.es.md) · Français · [Deutsch](feature-list.de.md) · [Italiano](feature-list.it.md) · [Português (Brasil)](feature-list.pt-BR.md) · [Tiếng Việt](feature-list.vi.md) · [Русский](feature-list.ru.md) · [Українська](feature-list.uk.md) · [ไทย](feature-list.th.md) · [Türkçe](feature-list.tr.md) · [हिन्दी](feature-list.hi.md)

Lyrimuse est une app Mac open source (GPL-3.0) de paroles synchronisées mot à mot, pour macOS 14 ou ultérieur sur Apple Silicon et Intel. Elle affiche les paroles d’Apple Music, Spotify, QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, LX Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana, Serato DJ, IINA, Any Listen, VLC, ainsi que de YouTube Music ou Spotify Web dans un navigateur : en flottant sur le bureau, près de l’encoche, dans la barre des menus, sur la Touch Bar ou dans une fenêtre des paroles complète, avec traductions et romanisation (pinyin, jyutping cantonais, Tâi-lô du minnan, romaji japonais, romanisation du coréen). Elle scrobble vers Last.fm et ListenBrainz et peut afficher sur Discord ce que vous écoutez. L’interface est disponible en anglais, chinois simplifié, chinois traditionnel, japonais, coréen, espagnol, français, allemand, italien, portugais du Brésil, vietnamien, russe, ukrainien, thaï, turc et hindi.

Cette liste recense chaque fonctionnalité de Lyrimuse : ce qu’elle fait, où la trouver dans les Réglages et si elle est activée ou non après l’installation ; tous les réglages de la fenêtre Réglages figurent à la fin. Elle est tenue à jour avec le code à chaque changement de fonctionnalité.

## Sommaire

- [Désactivées tant que vous ne les activez pas](#section-off-by-default)
- [Recherche des paroles](#section-lyrics)
- [Traduction, romanisation et découpage des lignes](#section-text)
- [Où s’affichent les paroles, et leur apparence](#section-display)
- [Lecteurs et lecture](#section-players)
- [Scrobbles, Last.fm et partage](#section-listening)
- [Au quotidien](#section-general)
- [Tous les réglages](#section-all-settings)

<a id="section-off-by-default"></a>

## Désactivées tant que vous ne les activez pas

Ces fonctionnalités restent désactivées après l’installation. Activez-les d’abord dans les Réglages (certaines demandent aussi un compte ou une autorisation) :

| Fonctionnalité | Où l’activer |
|---|---|
| [Les paroles d’Apple Music](#feature-apple-music-lyrics) | Réglages › Paroles › Source › Sources de paroles |
| [Utiliser les paroles déjà enregistrées par le lecteur](#feature-player-local-lyrics) | Réglages › Lecteur › Autorisations et services › Accès complet au disque |
| [Privilégier les paroles du fichier](#feature-prefer-local-file-lyrics) | Réglages › Paroles › Source › Privilégier les paroles du fichier |
| [Écrire les paroles dans les fichiers des morceaux](#feature-lyrics-writeback) | Réglages › Labo › Écrire automatiquement dans les fichiers des morceaux |
| [Verrouiller les paroles choisies](#feature-lock-hand-picked) | Réglages › Paroles › Source › Verrouiller les paroles choisies |
| [Traduire si aucune traduction](#feature-machine-translation) | Réglages › Paroles › Langue › Traduire si non fournie |
| [Couper les lignes longues, joindre les courtes](#feature-split-join-lines) | Réglages › Paroles › Minutage et coupures › Couper les lignes longues |
| [Transcriptions calées sur le son quand un épisode Spotify contient des pubs](#feature-transcript-follows-audio) | Réglages › Paroles › Minutage et coupures › Transcriptions de podcasts |
| [Caler les paroles à l’écoute](#feature-lyrics-align-by-listening) | Réglages › Paroles › Minutage et coupures › Paroles des morceaux |
| [Paroles de l’encoche](#feature-notch-lyrics) | Réglages › Affichage des paroles › Encoche › Paroles de l’encoche |
| [Activités en direct](#feature-live-activities) | Réglages › Affichage des paroles › Activités en direct › Activités en direct |
| [Paroles de la barre des menus](#feature-menu-bar-lyrics) | Réglages › Affichage des paroles › Barre des menus › Paroles de la barre des menus |
| [Paroles Touch Bar](#feature-touch-bar-lyrics) | Réglages › Affichage des paroles › Touch Bar › Paroles Touch Bar |
| [La Touch Bar s’efface pendant la saisie](#feature-touch-bar-collapse-while-typing) | Réglages › Affichage des paroles › Touch Bar › Comportement › Réduire pendant la saisie |
| [La Touch Bar s’efface dans certaines apps](#feature-touch-bar-collapse-in-apps) | Réglages › Affichage des paroles › Touch Bar › Comportement › Réduire dans certaines apps |
| [Surbrillance HDR de la fenêtre des paroles](#feature-lyrics-window-hdr) | Réglages › Affichage des paroles › Fenêtre des paroles › Couleur › Surbrillance HDR |
| [Fenêtre mini masquée en pause ou en plein écran](#feature-mini-window-auto-hide) | Réglages › Affichage des paroles › Fenêtre des paroles › Comportement › Masquer en pause |
| [Fond Spotify Canvas](#feature-spotify-canvas) | Réglages › Affichage des paroles › Fenêtre des paroles › Fond › Spotify Canvas |
| [Transition des lignes](#feature-line-transition) | Réglages › Affichage des paroles › Paroles flottantes › Disposition › Transition des lignes |
| [Deux lignes en alternance](#feature-alternate-next-line) | Réglages › Affichage des paroles › Paroles flottantes › Contenu › Disposition de la ligne suivante |
| [Estomper au survol](#feature-fade-on-hover) | Réglages › Affichage des paroles › Paroles flottantes › Comportement › Estomper au survol |
| [Verrouiller la position, maintenir pour déplacer](#feature-lock-position) | Réglages › Affichage des paroles › Paroles flottantes › Comportement › Verrouiller la position |
| [Masquées dans les captures et le partage d’écran](#feature-hide-in-screenshots) | Réglages › Affichage des paroles › Paroles flottantes › Comportement › Masquer dans les captures |
| [Masquer ou réduire en pause](#feature-hide-when-paused) | Réglages › Affichage des paroles › Paroles flottantes › Comportement › Masquer en pause |
| [Masquer si instrumental ou sans paroles](#feature-hide-when-no-lyrics) | Réglages › Affichage des paroles › Paroles flottantes › Comportement › Masquer sans paroles |
| [Titre du morceau quand il n’y a pas de paroles](#feature-title-when-no-lyrics) | Réglages › Affichage des paroles › Paroles flottantes › Comportement › Afficher le titre sans paroles |
| [S’effacer pendant les pubs](#feature-hide-during-ads) | Réglages › Affichage des paroles › Paroles flottantes › Comportement › Masquer pendant les pubs |
| [Encoche masquée en plein écran](#feature-hide-in-full-screen) | Réglages › Affichage des paroles › Encoche › Comportement › Masquer en plein écran |
| [Encoche sur l’écran verrouillé](#feature-notch-show-on-lock-screen) | Réglages › Affichage des paroles › Encoche › Comportement › Afficher sur l’écran verrouillé |
| [Paroles flottantes masquées en plein écran](#feature-overlay-hide-in-full-screen) | Réglages › Affichage des paroles › Paroles flottantes › Comportement › Masquer en plein écran |
| [Estomper la ligne de paroles de l’encoche au survol](#feature-notch-lyric-row-fade) | Réglages › Affichage des paroles › Encoche › Ligne de paroles › Estomper au survol |
| [Onde audio qui suit la musique](#feature-notch-wave-follows-music) | Réglages › Affichage des paroles › Encoche › Gauche › Suivre la musique |
| [Paroles web : un téléphone ou une tablette en second écran, ou une source navigateur OBS](#feature-web-lyrics) | Réglages › Affichage des paroles › Fenêtre des paroles › Paroles web |
| [YouTube Music et Spotify Web dans votre navigateur](#feature-web-players) | Réglages › Lecteur › Web |
| [Passer les pubs YouTube Music automatiquement](#feature-skip-youtube-ads) | Réglages › Lecteur › Web › Passer les pubs |
| [Ouvrir et quitter avec votre lecteur](#feature-player-linkage) | Réglages › Lecteur › Lancer et quitter › Ouvrir les lecteurs au lancement |
| [Scrobbles Last.fm et profil d’écoute](#feature-lastfm) | Réglages › Last.fm › Infos du compte |
| [Scrobbler aussi vers ListenBrainz](#feature-listenbrainz) | Réglages › ListenBrainz › Infos du compte |
| [Afficher sur Discord ce que vous écoutez](#feature-discord) | Réglages › Discord › Afficher sur Discord |
| [Une page web « À l’écoute » à partager](#feature-now-playing-page) | Réglages › Labo › Push web › Infos de connexion |
| [Bilans d’écoute quotidiens, hebdomadaires, mensuels et annuels](#feature-digests) | Réglages › Alertes push › Canaux |
| [Progression de lecture sur l’icône du Dock](#feature-dock-progress) | Réglages › Général › Dock › Afficher la progression sur l’icône |
| [Lancement silencieux](#feature-silent-launch) | Réglages › Général › Démarrage et notifications › Lancement silencieux |
| [Notifier au changement de morceau](#feature-song-notifications) | Réglages › Général › Démarrage et notifications › Notifier au changement de morceau |
| [Mises à jour bêta](#feature-beta-updates) | Réglages › Mise à jour du logiciel › Réglages de mise à jour › Mises à jour bêta |

<a id="section-lyrics"></a>

## Recherche des paroles

<a id="feature-lyric-sources"></a>

### 18 sources de paroles, interrogées automatiquement

NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz, Better Lyrics, Unison et Apple Music. Chaque source peut être désactivée, déplacée dans l’ordre ou testée pour savoir si elle est joignable en ce moment.

- Activée par défaut
- Réglages : Paroles › Source › Sources de paroles

<a id="feature-network-proxy"></a>

### Passer par un proxy pour les sources étrangères

Quand une source de paroles étrangère n’est pas joignable directement, Lyrimuse réessaie via le proxy du système ou un proxy local comme Clash. Vous pouvez aussi saisir vous-même un serveur proxy, ou désactiver cette option. Les sources de paroles de Chine continentale se connectent toujours directement.

- Activée par défaut
- Réglages : Général › Réseau › Proxy

<a id="feature-apple-music-lyrics"></a>

### Les paroles d’Apple Music

Connectez votre compte Apple Music dans Sources de paroles pour utiliser les paroles d’Apple Music, dont beaucoup sont synchronisées mot à mot. Nécessite un abonnement Apple Music.

- Désactivée par défaut
- Réglages : Paroles › Source › Sources de paroles

<a id="feature-matching"></a>

### Association intelligente

Par défaut, chaque résultat est noté sur le titre, l’artiste, la durée et la version (live, instrumentale, etc.), et celui qui correspond le mieux au morceau en cours l’emporte. Vous pouvez plutôt suivre l’ordre des sources : pas de notation, la première source de votre liste qui a des paroles est utilisée.

- Réglages : Paroles › Source › Algorithme de correspondance

<a id="feature-auto-upgrade"></a>

### Rechoisir les paroles quand l’association s’améliore

Quand une nouvelle version améliore l’association ou la notation, les paroles que vous avez déjà sont revérifiées en arrière-plan et remplacées si une meilleure version apparaît. Désactivez l’option pour garder les paroles une fois choisies.

- Activée par défaut
- Réglages : Paroles › Source › Rechoisir après mise à jour de l’algorithme

<a id="feature-prefetch"></a>

### Paroles prêtes avant le morceau suivant

Lit la file d’attente de votre lecteur et cherche à l’avance les paroles des prochains morceaux ; sans file d’attente à lire, il parcourt la suite de l’album. QQ Music, NetEase Cloud Music, Kugou, Kuwo, Soda Music et VOX ont besoin pour cela de l’accès complet au disque.

- Activée par défaut
- Réglages : Paroles › Source › Préparer les morceaux suivants
- Réglages : Lecteur › Autorisations et services › Accès complet au disque

<a id="feature-player-local-lyrics"></a>

### Utiliser les paroles déjà enregistrées par le lecteur

Les paroles qu’Apple Music, Spotify, Kugou, Kuwo, Bodian Music, KKBOX, Amazon Music, LX Music et Any Listen ont déjà enregistrées sur ce Mac peuvent être utilisées directement : la même version que celle du lecteur, et plus vite (pour Apple Music et Spotify, seulement les morceaux dont le lecteur a affiché les paroles). QQ Music lit les paroles mot à mot dans le cache local du client QQ. Pour NetEase Cloud Music, le morceau est reconnu dans la bibliothèque locale du lecteur, si bien que cette version exacte est récupérée sans recherche. Pour Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, MyGo Music, Audirvana, Serato DJ, IINA et VLC, ainsi qu’avec Apple Music, LX Music, Any Listen ou Spotube quand ils lisent un fichier local de votre bibliothèque ou de votre liste locale, ce sont les paroles du fichier lu ou d’un fichier .lrc du même nom qui sont utilisées. QQ Music, Kuwo, NetEase Cloud Music et Kugou demandent l’accès complet au disque pour Lyrimuse dans Réglages Système ; sans lui, les paroles sont quand même trouvées en ligne.

- Désactivée par défaut
- Réglages : Lecteur › Autorisations et services › Accès complet au disque

<a id="feature-prefer-local-file-lyrics"></a>

### Privilégier les paroles du fichier

Quand le morceau lu est un fichier sur ce Mac, son .lrc du même nom ou ses paroles intégrées sont utilisés en priorité au lieu d’être comparés aux paroles trouvées en ligne. Cela fonctionne avec tout lecteur qui lit des fichiers locaux. Si ces paroles ne conviennent pas à cette version (par exemple si la durée ne correspond pas), les paroles sont cherchées en ligne comme d’habitude.

- Désactivée par défaut
- Réglages : Paroles › Source › Privilégier les paroles du fichier

<a id="feature-lyrics-writeback"></a>

### Écrire les paroles dans les fichiers des morceaux

Pendant la lecture d’un fichier local MP3, M4A, FLAC, OGG, Opus, WAV ou AIFF, le menu ⋯ du Gestionnaire de paroles peut écrire les paroles du morceau dans le fichier, pour que d’autres lecteurs les affichent aussi. Le fichier n’est remplacé qu’une fois une copie écrite et vérifiée, sans gêner le lecteur qui le lit. Pour les morceaux Apple Music, seul le texte est écrit, sans horodatage. Avec l’option du Labo activée, les paroles sont écrites automatiquement dès qu’elles sont fixées. Celles écrites par d’autres apps ne sont pas touchées, sauf si vous activez aussi l’écrasement, qui les sauvegarde d’abord.

- Désactivée par défaut
- Réglages : Labo › Écrire automatiquement dans les fichiers des morceaux
- Réglages : Labo › Écraser les paroles écrites par d’autres apps

<a id="feature-custom-lyric-sources"></a>

### Sources de paroles personnalisées

Dans « Sources de paroles personnalisées », dans le Labo, vous pouvez ajouter des scripts JavaScript comme sources de paroles, depuis un fichier local ou en collant une URL https ; elles sont interrogées avec les sources intégrées. Chaque script s’exécute dans son propre processus restreint et ne peut se connecter qu’aux hôtes qu’il déclare ; ces hôtes et les ID de morceau qu’il demande à recevoir sont affichés avant l’ajout, et le script n’est utilisé qu’après votre confirmation. En plus des paroles, un script peut fournir un lien vers la page du morceau, une illustration et la graphie habituelle du nom de l’artiste. Les sources activées peuvent être placées n’importe où dans « Ordre de priorité », et une source qui fournit ses propres paroles peut être marquée comme « Source indépendante » dans son panneau de détails (désactivé par défaut) afin qu’elle et les autres sources puissent se confirmer mutuellement. Un script peut comporter des réglages, dont les identifiants sont enregistrés dans Trousseau sans être transmis au script, et peut lire les fichiers de paroles .lrc, .ttml et .txt d’un dossier que vous choisissez. Pour les sources qui ont une URL de mise à jour, les mises à jour sont recherchées automatiquement au plus une fois par jour (désactivable) ; une nouvelle version est seulement signalée et vous décidez de l’installer ou non, et un script signé n’accepte que les mises à jour signées avec la même clé. Une source qui échoue à répétition ou utilise trop de mémoire est désactivée automatiquement, avec la raison indiquée. Vous pouvez en ajouter autant que vous voulez et en activer jusqu’à 10 à la fois ; chacun peut être désactivé ou supprimé à tout moment.

- Réglages : Labo › Sources de paroles personnalisées
- Réglages : Labo › Sources de paroles personnalisées › Rechercher automatiquement les mises à jour

<a id="feature-lock-hand-picked"></a>

### Verrouiller les paroles choisies

Si l’option est activée, les paroles que vous choisissez à la main dans les résultats de recherche sont verrouillées : l’association automatique et les réassociations ultérieures ne les remplacent jamais.

- Désactivée par défaut
- Réglages : Paroles › Source › Verrouiller les paroles choisies

<a id="feature-lyrics-manager"></a>

### Gestionnaire de paroles

Parcourez, modifiez, supprimez ou recherchez à nouveau les paroles de n’importe quel morceau, supprimez par lots et faites le ménage dans les entrées vides laissées par les pubs et les podcasts. Donnez à un morceau son propre décalage. Relancez d’un coup tous les morceaux encore sans paroles, ou réassociez toute la bibliothèque selon les règles actuelles, avec une pause réglable entre les morceaux ; tout ce que vous avez modifié à la main est laissé tel quel. Consultez la décision de sélection de chaque morceau, avec les candidats et le score de chaque source. Enregistrer les modifications, réassocier automatiquement, adopter un résultat de recherche et les changements similaires peuvent être annulés. « Peu fiables » dans la barre latérale regroupe les associations automatiques au score le plus bas, pour les vérifier une à une.

- Réglages : Paroles › Bibliothèque de paroles › Bibliothèque de paroles
- Réglages : Paroles › Bibliothèque de paroles › Associer les paroles manquantes
- Réglages : Paroles › Bibliothèque de paroles › Réassocier toute la bibliothèque
- Réglages : Raccourcis clavier › Ouvrir le gestionnaire de paroles
- Réglages : Paroles › Bibliothèque de paroles › Intervalle d’analyse

<a id="feature-song-entries"></a>

### Entrées d’un même morceau

Le même morceau lu dans différents lecteurs ou issu de différentes éditions est reconnu comme un seul morceau : ses entrées partagent les mêmes paroles, les modifications manuelles et les corrections de minutage sont reprises, et les écoutes s’additionnent. Dans le Gestionnaire de paroles, « Entrées de ce morceau » compare ligne par ligne les paroles de chaque entrée, et une entrée associée par erreur peut être séparée puis refusionnée plus tard. Désactivez le partage pour que chaque entrée soit associée séparément.

- Activée par défaut
- Réglages : Paroles › Source › Partager les paroles entre entrées d’un morceau

<a id="feature-fix-lyrics"></a>

### Changer ou corriger les paroles sur-le-champ

Depuis le menu ⋯ de la fenêtre des paroles, cherchez d’autres paroles, relancez l’association ou modifiez-les dans votre propre éditeur de texte. Modifier des paroles mot à mot ne change que les mots, jamais leur minutage.

- Réglages : Raccourcis clavier › Chercher les paroles

<a id="feature-import-lyrics"></a>

### Importez vos propres fichiers de paroles

Importez des paroles LRC, LRC enrichi, TTML, QRC, KRC, YRC ou texte brut pour un morceau, ou tout un dossier d’un coup : les fichiers sont associés aux morceaux de votre bibliothèque et présentés dans un aperçu avant toute écriture. Choisissez si les paroles importées remplacent les actuelles, les remplacent en les verrouillant, ou ne complètent que les morceaux sans paroles. Les fichiers de morceaux pas encore écoutés sont conservés et utilisés à leur première lecture. Un dossier surveillé importe automatiquement les nouveaux fichiers.

- Réglages : Paroles › Bibliothèque de paroles › Importer un dossier de paroles
- Réglages : Paroles › Bibliothèque de paroles › Importation de dossiers
- Réglages : Paroles › Bibliothèque de paroles › Dossier surveillé
- Réglages : Paroles › Bibliothèque de paroles › Bibliothèque d’importation

<a id="feature-offline"></a>

### Hors ligne, en simples fichiers .lrc

Toutes les paroles trouvées sont mises en cache sur votre Mac et s’affichent sans connexion. Chaque morceau a un fichier .lrc, plus .tr.lrc et .roma.lrc pour la traduction et la romanisation. Le minutage mot à mot est enregistré en TTML par défaut, ou en .yrc, Enhanced LRC, QRC ou KRC. Les fichiers se trouvent par défaut dans ~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/, et le dossier peut être déplacé.

- Réglages : Paroles › Bibliothèque de paroles › Dossier des paroles
- Réglages : Paroles › Bibliothèque de paroles › Format des paroles mot à mot

<a id="section-text"></a>

## Traduction, romanisation et découpage des lignes

<a id="feature-translation"></a>

### Traduction

Les traductions fournies avec les paroles apparaissent sous chaque ligne. NetEase Cloud Music, QQ Music et Kugou traduisent en chinois ; la traduction automatique suit la langue de traduction que vous choisissez parmi 20. Les paroles flottantes, la fenêtre des paroles, l’encoche, la barre des menus et la Touch Bar décident chacune de les afficher ou non. Affichées par défaut quand la langue de l’app est le chinois ou, si elle suit le système, quand les langues de votre Mac incluent le chinois.

- Réglages : Paroles › Langue › Langue de traduction
- Réglages : Affichage des paroles › Paroles flottantes › Contenu › Traduction
- Réglages : Raccourcis clavier › Afficher/masquer la traduction

<a id="feature-machine-translation"></a>

### Traduire si aucune traduction

Quand aucune source n’a de traduction, les paroles sont traduites automatiquement. Sur macOS 15 ou ultérieur, avec la langue téléchargée, la traduction intégrée d’Apple s’en charge sur votre Mac et les paroles y restent ; sinon, les lignes à traduire sont envoyées à Google Traduction, puis à MyMemory. Les langues de traduction se téléchargent depuis la même carte. Dans « Sources de traduction », vous activez ou désactivez chaque source et les faites glisser dans l’ordre voulu. On y trouve aussi Microsoft Translator, DeepL et Niutrans, qui demandent votre propre clé API, ainsi que Bergamot, qui traduit sur votre Mac avec les modèles de traduction de Firefox. Google Traduction peut aussi utiliser votre propre clé API Google Cloud. Modèle d’IA envoie les paroles à un service compatible OpenAI que vous indiquez (OpenAI, Gemini, Claude, DeepSeek, OpenRouter, Groq, Qwen, Kimi, Zhipu GLM / Z.ai, SiliconFlow, Doubao / BytePlus), ou à un modèle qui tourne sur votre Mac avec Ollama ou LM Studio, auquel cas elles y restent. Si seuls la traduction Apple et Bergamot sont activés, les paroles ne sont jamais envoyées à un traducteur en ligne.

- Désactivée par défaut
- Réglages : Paroles › Langue › Traduire si non fournie
- Réglages : Paroles › Langue › Sources de traduction
- Réglages : Paroles › Langue › Langues de traduction
- Réglages : Paroles › Langue › Modèles Bergamot

<a id="feature-romanization"></a>

### Romanisation

Romaji japonais, romanisation du coréen, pinyin du mandarin, jyutping cantonais et Tâi-lô du minnan, mot à mot au-dessous ou au-dessus des paroles, plus 18 autres langues comme le russe, le thaï, le grec et le hindi, selon le système officiel de chaque langue ou une norme ISO. La langue est déterminée ligne par ligne : une ligne en japonais dans une chanson chinoise est la seule annotée. Choisissez ici les langues à annoter ; avec une interface en chinois, le pinyin est désactivé au départ. Chaque affichage décide s’il la montre.

- Activée par défaut
- Réglages : Paroles › Langue › Langues de romanisation
- Réglages : Paroles › Langue › Romanisation du japonais
- Réglages : Paroles › Langue › Position de la prononciation
- Réglages : Affichage des paroles › Paroles flottantes › Contenu › Romanisation
- Réglages : Raccourcis clavier › Afficher/masquer la romanisation

<a id="feature-chinese-script"></a>

### Chinois simplifié ou traditionnel

Affiche toutes les paroles chinoises en caractères simplifiés ou traditionnels, quelle que soit la langue de l’app.

- Réglages : Paroles › Langue › Convertir les caractères chinois

<a id="feature-split-join-lines"></a>

### Couper les lignes longues, joindre les courtes

Les paroles flottantes, l’encoche, la barre des menus et la Touch Bar coupent les lignes trop longues pour leur largeur et joignent celles qui défilent trop vite, chacune selon sa propre largeur. La fenêtre des paroles garde une ligne par ligne. Deux options distinctes.

- Désactivée par défaut
- Réglages : Paroles › Minutage et coupures › Couper les lignes longues
- Réglages : Paroles › Minutage et coupures › Fusionner les lignes courtes

<a id="feature-timing-offset"></a>

### Décalage du minutage

Avancez ou retardez toutes les paroles, éventuellement pour un seul lecteur. Chaque morceau peut avoir son propre décalage dans le Gestionnaire de paroles, et des raccourcis permettent de l’avancer, le retarder ou le réinitialiser à la volée.

- Réglages : Paroles › Minutage et coupures › Décalage du minutage
- Réglages : Raccourcis clavier › Avancer les paroles
- Réglages : Raccourcis clavier › Retarder les paroles
- Réglages : Raccourcis clavier › Réinitialiser le décalage

<a id="feature-transcript-follows-audio"></a>

### Transcriptions calées sur le son quand un épisode Spotify contient des pubs

Spotify insère des pubs dans certains épisodes de podcast, ce qui décale la transcription. Une fois l’option activée, Lyrimuse écoute quelques secondes du son du lecteur, reconnaît la parole sur ce Mac et retrouve l’endroit correspondant dans la transcription ; pendant les pubs, elle est masquée. Ni le son ni le texte reconnu ne sont enregistrés ou envoyés. Nécessite macOS 26 ou une version ultérieure, et certaines langues demandent d’abord un téléchargement du système.

- Désactivée par défaut
- Réglages : Paroles › Minutage et coupures › Transcriptions de podcasts

<a id="feature-lyrics-align-by-listening"></a>

### Caler les paroles à l’écoute

Si les paroles sont en avance ou en retard, choisissez « Caler à l’écoute » dans le menu « ⋯ » de la fenêtre des paroles. Lyrimuse écoute de quelques secondes à une minute, calcule l’écart et déplace les paroles ; vous pouvez annuler. Si l’écoute n’est pas concluante, rien ne change. Une fois le réglage activé, cela se fait automatiquement quand les paroles ne correspondent pas à la durée du morceau, ou pendant un clip ou la radio ; les morceaux réglés à la main ne sont pas touchés. La reconnaissance se fait sur ce Mac, et ni le son ni le texte reconnu ne sont enregistrés ou envoyés. Fonctionne en mandarin, cantonais, anglais et japonais. Nécessite macOS 26 ou une version ultérieure, et certaines langues demandent d’abord un téléchargement du système.

- Désactivée par défaut
- Réglages : Paroles › Minutage et coupures › Paroles des morceaux

<a id="section-display"></a>

## Où s’affichent les paroles, et leur apparence

<a id="feature-floating-lyrics"></a>

### Paroles flottantes

Des paroles qui flottent au-dessus de toutes les fenêtres, toujours au premier plan, et s’allument mot à mot. Laissez-les où vous les déposez, ou fixez-les en haut au centre de l’écran ou juste au-dessus du Dock. Avec plusieurs écrans, elles peuvent rester sur un seul écran ou suivre celui de la fenêtre que vous utilisez. La romanisation, la traduction et la ligne suivante peuvent s’afficher en même temps.

- Activée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Paroles flottantes
- Réglages : Affichage des paroles › Paroles flottantes › Position
- Réglages : Affichage des paroles › Paroles flottantes › Contenu › Ligne suivante
- Réglages : Raccourcis clavier › Afficher/masquer les paroles flottantes
- Réglages : Affichage des paroles › Paroles flottantes › Position › Afficher sur

<a id="feature-notch-lyrics"></a>

### Paroles de l’encoche

Une capsule façon Dynamic Island près de l’encoche, en haut de l’écran ; les Mac sans encoche et les écrans externes y ont droit aussi. Chaque côté peut afficher le titre, l’artiste, l’album, l’illustration, les commandes de lecture, ou le temps écoulé ou restant, à côté d’une onde audio animée. La ligne en cours peut aussi s’afficher entre les deux côtés, la capsule gardant la hauteur de la barre des menus ; sur les écrans avec encoche, la ligne passe de la gauche de l’encoche à sa droite. Chaque côté peut aussi afficher la ligne en cours ou la suivante, y compris sur les écrans à encoche. Avec les paroles des deux côtés, les lignes alternent entre gauche et droite et celle qui est chantée s’éclaire. Survolez-la pour la développer et accéder aux commandes, à une barre de progression cliquable, au minutage des paroles et à des actions rapides choisies parmi plus de 30 boutons. Un clic prolongé ou un clic droit sur cette rangée permet d’ajouter, de retirer et de réorganiser les boutons directement sur l’encoche. Cliquez sur l’onde sonore de la carte développée pour changer de sortie audio et régler le volume du système et du lecteur. Le panneau affiche aussi la fréquence d’échantillonnage de l’appareil et le badge de qualité d’Apple Music ou le format du fichier local. Pendant les pubs, elle affiche un compte à rebours du temps restant. Quatre préréglages intégrés (Par défaut, Épuré, Au ras et Complet) changent tout l’aspect en un clic, et vous pouvez enregistrer vos propres réglages comme préréglage.

- Désactivée par défaut
- Réglages : Affichage des paroles › Encoche › Paroles de l’encoche
- Réglages : Affichage des paroles › Encoche › Préréglages
- Réglages : Affichage des paroles › Encoche › Préréglages › Mes préréglages
- Réglages : Affichage des paroles › Encoche › Style
- Réglages : Affichage des paroles › Encoche › Comportement › Écran
- Réglages : Affichage des paroles › Encoche › Gauche
- Réglages : Affichage des paroles › Encoche › Ligne de paroles › Paroles dans
- Réglages : Raccourcis clavier › Afficher/masquer les paroles de l’encoche
- Réglages : Raccourcis clavier › Développer l’encoche un instant
- Réglages : Affichage des paroles › Encoche › Développé › Actions rapides
- Réglages : Affichage des paroles › Encoche › Ligne de paroles › Masquer les paroles
- Réglages : Affichage des paroles › Encoche › Développé › Regrouper en haut
- Réglages : Affichage des paroles › Encoche › Développé › Bouton Masquer les paroles
- Réglages : Affichage des paroles › Encoche › Développé › Bouton Fermer l’îlot

<a id="feature-live-activities"></a>

### Activités en direct

L’illustration et la ligne en cours s’affichent comme une activité en direct de macOS : dans la Dynamic Island des MacBook Pro qui en ont une, ou dans une capsule de la barre des menus sur les autres Mac. Les mots s’illuminent au fil du chant. Cliquez dessus pour ouvrir une carte avec le titre, l’artiste, la ligne en cours et la progression. La carte existe en trois styles, et vous choisissez ce qu’elle affiche. Chaque côté de la capsule peut afficher l’illustration, une onde audio animée, les paroles, le titre et l’artiste ou le temps. Elle disparaît après 30 secondes de pause. Nécessite macOS 27.3 ou une version ultérieure et un Mac avec Apple Silicon.

- Désactivée par défaut
- Réglages : Affichage des paroles › Activités en direct › Activités en direct
- Réglages : Affichage des paroles › Activités en direct › Style
- Réglages : Affichage des paroles › Activités en direct › Contenu de la carte
- Réglages : Affichage des paroles › Activités en direct › Contenu de la carte › Lignes
- Réglages : Affichage des paroles › Activités en direct › Contenu de la carte › Seconde ligne
- Réglages : Affichage des paroles › Activités en direct › Contenu de la carte › Illustration
- Réglages : Affichage des paroles › Activités en direct › Contenu de la carte › Titre et artiste
- Réglages : Affichage des paroles › Activités en direct › Contenu de la carte › Paroles
- Réglages : Affichage des paroles › Activités en direct › Contenu de la carte › Couleurs de l’illustration
- Réglages : Affichage des paroles › Activités en direct › Contenu de la carte › Barre de progression
- Réglages : Affichage des paroles › Activités en direct › Contenu de la carte › Temps
- Réglages : Affichage des paroles › Activités en direct › Capsule de la barre des menus
- Réglages : Affichage des paroles › Activités en direct › Capsule de la barre des menus › Gauche
- Réglages : Affichage des paroles › Activités en direct › Capsule de la barre des menus › Droite

<a id="feature-menu-bar-lyrics"></a>

### Paroles de la barre des menus

La ligne en cours directement dans la barre des menus, qui défile quand elle est trop longue au lieu d’être coupée. Ajoutez une deuxième ligne pour la ligne suivante, la traduction ou la romanisation. Elle peut aussi se placer au milieu de la barre des menus, juste à côté de l’encoche sur les écrans qui en ont une, ou n’afficher que le titre, avec ou sans l’artiste.

- Désactivée par défaut
- Réglages : Affichage des paroles › Barre des menus › Paroles de la barre des menus
- Réglages : Affichage des paroles › Barre des menus › Disposition › Position
- Réglages : Affichage des paroles › Barre des menus › Contenu › Affichage
- Réglages : Affichage des paroles › Barre des menus › Contenu › Seconde ligne
- Réglages : Raccourcis clavier › Afficher/masquer les paroles de la barre des menus

<a id="feature-touch-bar-lyrics"></a>

### Paroles Touch Bar

Sur un MacBook Pro avec Touch Bar, la ligne en cours défile au fil du chant, avec l’illustration et les commandes de lecture en option. Les paroles peuvent être blanches, suivre l’illustration, prendre votre propre couleur ou défiler en arc-en-ciel, avec une luminosité réglable pour la partie pas encore chantée. Elles peuvent se déployer au début de la lecture et se replier en pause, et un bouton Plus donne accès au minutage, à Favori, à Aléatoire et Répéter, au volume et à un curseur de progression.

- Désactivée par défaut
- Réglages : Affichage des paroles › Touch Bar › Paroles Touch Bar
- Réglages : Raccourcis clavier › Développer/réduire les paroles de la Touch Bar
- Réglages : Affichage des paroles › Touch Bar › Couleur › Couleur du texte
- Réglages : Affichage des paroles › Touch Bar › Comportement › Développer au début de la lecture
- Réglages : Affichage des paroles › Touch Bar › Disposition › Afficher le bouton « Plus »

<a id="feature-touch-bar-collapse-while-typing"></a>

### La Touch Bar s’efface pendant la saisie

Tant que le curseur est dans un champ de texte, les paroles de la Touch Bar peuvent se réduire pour laisser voir les candidats de la méthode de saisie et les suggestions, puis se redévelopper quand vous en sortez. Nécessite l’autorisation « Accessibilité ».

- Désactivée par défaut
- Réglages : Affichage des paroles › Touch Bar › Comportement › Réduire pendant la saisie

<a id="feature-touch-bar-collapse-in-apps"></a>

### La Touch Bar s’efface dans certaines apps

Choisissez des apps, un lecteur vidéo par exemple : les paroles de la Touch Bar se réduisent quand vous passez à l’une d’elles pour laisser voir sa propre Touch Bar, puis se redéveloppent quand vous la quittez.

- Désactivée par défaut
- Réglages : Affichage des paroles › Touch Bar › Comportement › Réduire dans certaines apps

<a id="feature-lyrics-window"></a>

### Fenêtre des paroles

Des paroles en pleine page inspirées de la vue paroles d’Apple Music : illustration floutée en fond, toute la chanson qui défile jusqu’à la ligne en cours, duos séparés par chanteur, chœurs sur leur propre ligne, notes tenues qui gonflent et brillent. Le fond peut suivre l’illustration ou être uni, en dégradé ou en verre dépoli, et la graisse et la taille du texte, la couleur chantée, l’alignement, l’interligne ainsi que l’atténuation et le flou des autres lignes sont réglables. La romanisation et la traduction peuvent avoir chacune leur propre police, graisse et couleur. Ouvrez-la depuis l’icône de la barre des menus ou avec un raccourci. La colonne de droite peut passer à l’Historique de lecture : vos écoutes récentes sur Last.fm ou ListenBrainz une fois connecté, sinon les scrobbles en attente. La fenêtre peut rester au premier plan ou passer en plein écran, et les lecteurs compatibles ont un réglage du volume en haut à droite. Avec Apple Music, le menu ⋯ propose aussi Ajouter à la bibliothèque et Suggérer moins souvent.

- Réglages : Affichage des paroles › Fenêtre des paroles › Fenêtre des paroles
- Réglages : Affichage des paroles › Fenêtre des paroles › Fond › Fond
- Réglages : Raccourcis clavier › Ouvrir la fenêtre des paroles
- Réglages : Affichage des paroles › Fenêtre des paroles › Disposition › Alignement
- Réglages : Affichage des paroles › Fenêtre des paroles › Disposition › Taille des commandes
- Réglages : Affichage des paroles › Fenêtre des paroles › Disposition › Taille du titre
- Réglages : Affichage des paroles › Fenêtre des paroles › Police › Échelle du texte
- Réglages : Affichage des paroles › Fenêtre des paroles › Disposition › Interligne
- Réglages : Affichage des paroles › Fenêtre des paroles › Profondeur › Atténuer non chanté
- Réglages : Affichage des paroles › Fenêtre des paroles › Profondeur › Atténuer chanté
- Réglages : Affichage des paroles › Fenêtre des paroles › Profondeur › Flou

<a id="feature-lyric-share"></a>

### Cartes de partage des paroles

Ouvrez-la depuis ⋯ › Partager les paroles… dans la fenêtre des paroles ou depuis une action rapide de l’encoche, cochez les lignes voulues et obtenez une image de 1080 pixels de large, avec la traduction, la romanisation et le logo Lyrimuse si vous le souhaitez. Copiez l’image, enregistrez-la en PNG ou envoyez-la avec le menu de partage du système.

<a id="feature-lyrics-window-hdr"></a>

### Surbrillance HDR de la fenêtre des paroles

Sur un écran HDR, la partie chantée de la ligne en cours dans la fenêtre des paroles est éclaircie au-delà du blanc normal. Désactivée par défaut, elle consomme plus d’énergie une fois activée. En taille complète uniquement.

- Désactivée par défaut
- Réglages : Affichage des paroles › Fenêtre des paroles › Couleur › Surbrillance HDR

<a id="feature-mini-lyrics-window"></a>

### Fenêtre des paroles mini

La fenêtre des paroles réduite à une petite carte : seulement la ligne en cours, la ligne en cours et la suivante, ou une page complète qui défile. Le fond, la couleur du texte, la police, la graisse, la couleur chantée ainsi que le titre, l’illustration et le temps affichés en haut se règlent séparément.

- Réglages : Affichage des paroles › Fenêtre des paroles › Disposition › Disposition des paroles
- Réglages : Raccourcis clavier › Alterner taille Mini/complète

<a id="feature-mini-window-auto-hide"></a>

### Fenêtre mini masquée en pause ou en plein écran

La fenêtre mini peut disparaître en pause ou à l’arrêt et revenir au début de la lecture, et s’effacer quand une app est en plein écran sur son écran (une vidéo, un jeu). Deux options distinctes.

- Désactivée par défaut
- Réglages : Affichage des paroles › Fenêtre des paroles › Comportement › Masquer en pause
- Réglages : Affichage des paroles › Fenêtre des paroles › Comportement › Masquer en plein écran

<a id="feature-animated-artwork"></a>

### Illustration animée

Les albums avec une illustration animée sur Apple Music, QQ Music ou NetEase Cloud Music s’animent aussi dans la fenêtre des paroles en taille complète, tout comme les albums dont Kugou Music a enregistré l’illustration animée quand vous les y avez écoutés. L’animation se met en pause en mode Économie d’énergie ou avec « Réduire les animations ». Vous pouvez voir la place prise par les animations téléchargées et les effacer. Vous pouvez choisir plusieurs sources : Apple Music et autres plateformes. Vous pouvez aussi l’activer ou la désactiver depuis le menu qui s’ouvre avec la flèche en bas à droite de la fenêtre des paroles.

- Activée par défaut
- Réglages : Affichage des paroles › Fenêtre des paroles › Illustration › Illustration animée
- Réglages : Affichage des paroles › Fenêtre des paroles › Illustration › Source
- Réglages : Affichage des paroles › Fenêtre des paroles › Illustration › Cache des illustrations animées

<a id="feature-spotify-canvas"></a>

### Fond Spotify Canvas

Quand un morceau a une vidéo Canvas en boucle sur Spotify, la fenêtre des paroles en taille complète la lit en fond à la place de l’illustration floutée. Seules les vidéos déjà enregistrées par Spotify sur ce Mac sont utilisées : les morceaux que vous avez écoutés dans Spotify en ont une, même quand vous les écoutez dans un autre lecteur. La vidéo se met en pause en mode Économie d’énergie ou avec « Réduire les animations ».

- Désactivée par défaut
- Réglages : Affichage des paroles › Fenêtre des paroles › Fond › Spotify Canvas

<a id="feature-idle-overview"></a>

### Aperçu de vos écoutes entre deux morceaux

Quand rien n’est en lecture, la fenêtre des paroles affiche le dernier morceau avec une ligne de ses paroles et un bouton Reprendre. Avec Last.fm ou ListenBrainz connecté, elle affiche aussi votre temps d’écoute du jour, des 7 derniers jours et au total, une tendance sur 30 jours, « Ce jour-là » et vos écoutes récentes avec leur illustration.

<a id="feature-look"></a>

### Apparence

Police (celle du système, ou votre propre .ttf / .otf), taille, graisse, couleurs du texte et du fond, opacité du texte, contour et verre dépoli. Les paroles flottantes ont des thèmes de couleurs et peuvent enregistrer les vôtres ; la couleur du texte peut suivre l’illustration de l’album, et les paroles flottantes, l’encoche, la barre des menus et la Touch Bar peuvent aussi défiler en arc-en-ciel. Des raccourcis, ou le défilement sur les paroles en maintenant ⌘ (molette ou balayage à deux doigts), agrandissent ou réduisent aussi les paroles flottantes à la volée.

- Réglages : Affichage des paroles › Paroles flottantes › Thème
- Réglages : Affichage des paroles › Paroles flottantes › Thème › Mes thèmes
- Réglages : Affichage des paroles › Encoche › Ligne de paroles › Couleur des paroles
- Réglages : Affichage des paroles › Barre des menus › Couleur › Arc-en-ciel
- Réglages : Affichage des paroles › Paroles flottantes › Police › Police
- Réglages : Affichage des paroles › Paroles flottantes › Couleur › Fond
- Réglages : Affichage des paroles › Paroles flottantes › Couleur › Opacité du texte
- Réglages : Affichage des paroles › Paroles flottantes › Couleur › Épaisseur du contour
- Réglages : Raccourcis clavier › Agrandir les paroles flottantes
- Réglages : Raccourcis clavier › Réduire les paroles flottantes

<a id="feature-karaoke"></a>

### Remplissage karaoké mot à mot

Chaque mot s’allume au moment où il est chanté. Les paroles flottantes, l’encoche, la barre des menus, la Touch Bar et les deux tailles de la fenêtre des paroles ont chacune leur option ; désactivée, toute la ligne s’allume d’un coup.

- Activée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Couleur › Effet karaoké
- Réglages : Affichage des paroles › Encoche › Ligne de paroles › Effet karaoké
- Réglages : Affichage des paroles › Barre des menus › Couleur › Effet karaoké
- Réglages : Affichage des paroles › Touch Bar › Couleur › Effet karaoké
- Réglages : Affichage des paroles › Fenêtre des paroles › Couleur › Effet karaoké

<a id="feature-line-transition"></a>

### Transition des lignes

Quand les paroles flottantes passent à la ligne suivante, l’ancienne glisse vers le haut et la nouvelle suit, au lieu d’être remplacée sur place.

- Désactivée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Disposition › Transition des lignes

<a id="feature-alternate-next-line"></a>

### Deux lignes en alternance

Les paroles flottantes peuvent afficher la ligne suivante à la même taille, l’une à gauche, l’autre à droite, à tour de rôle comme le karaoké de bureau classique : la ligne chantée laisse place à celle d’après, et la ligne en cours ne bouge pas.

- Désactivée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Contenu › Disposition de la ligne suivante

<a id="feature-fade-on-hover"></a>

### Estomper au survol

Les paroles flottantes deviennent transparentes quand le pointeur passe dessus, pour ne jamais masquer ce qui se trouve dessous. Avec un arrière-plan, il suffit de survoler n’importe quelle partie de celui-ci. « Opacité au survol » règle l’intensité, jusqu’à les rendre invisibles. La fenêtre des paroles mini a sa propre option et peut aussi laisser passer les clics vers la fenêtre en dessous pendant qu’elle est estompée ; maintenez ⌥ pour utiliser la fenêtre mini.

- Désactivée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Estomper au survol
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Opacité au survol
- Réglages : Affichage des paroles › Fenêtre des paroles › Comportement › Estomper au survol
- Réglages : Affichage des paroles › Fenêtre des paroles › Comportement › Clics traversants si estompé

<a id="feature-lock-position"></a>

### Verrouiller la position, maintenir pour déplacer

Verrouillez les paroles flottantes en place, ou exigez un appui long avant de les déplacer pour qu’elles ne bougent jamais par accident.

- Désactivée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Verrouiller la position
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Maintenir pour déplacer
- Réglages : Raccourcis clavier › Verrouiller/déverrouiller la position

<a id="feature-hover-controls"></a>

### Commandes au survol

Pointer les paroles flottantes fait apparaître une rangée de boutons rapides. Les paroles de la barre des menus peuvent aussi afficher les commandes de lecture au survol. Les commandes des paroles flottantes peuvent reprendre les couleurs du thème. Sur les paroles flottantes, elles peuvent aussi n’apparaître que si vous pointez les boutons.

- Activée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Commandes au survol
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Zone de survol des commandes
- Réglages : Affichage des paroles › Paroles flottantes › Couleur › Commandes assorties au thème
- Réglages : Affichage des paroles › Fenêtre des paroles › Comportement › Commandes au survol
- Réglages : Affichage des paroles › Barre des menus › Comportement › Commandes au survol

<a id="feature-hide-in-screenshots"></a>

### Masquées dans les captures et le partage d’écran

Les captures d’écran, les enregistrements et les écrans partagés n’incluent pas les paroles, que vous continuez de voir. Les paroles flottantes, l’encoche et la fenêtre des paroles mini ont chacune leur option.

- Désactivée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Masquer dans les captures
- Réglages : Affichage des paroles › Encoche › Comportement › Masquer dans les captures
- Réglages : Affichage des paroles › Fenêtre des paroles › Comportement › Masquer dans les captures

<a id="feature-hide-when-paused"></a>

### Masquer ou réduire en pause

Les paroles flottantes et l’encoche disparaissent en pause ou à l’arrêt ; l’encoche peut plutôt se réduire à la taille de l’encoche.

- Désactivée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Masquer en pause
- Réglages : Affichage des paroles › Encoche › Comportement › Masquer en pause
- Réglages : Affichage des paroles › Encoche › Comportement › Réduire en pause

<a id="feature-hide-when-no-lyrics"></a>

### Masquer si instrumental ou sans paroles

Quand un morceau est instrumental, ou que la recherche est terminée sans trouver de paroles, les paroles flottantes et la fenêtre des paroles mini peuvent se masquer, et l’encoche et la Touch Bar peuvent replier leur ligne de paroles. Rien ne se masque tant que la recherche est en cours. Chacune a sa propre option.

- Désactivée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Masquer sans paroles
- Réglages : Affichage des paroles › Fenêtre des paroles › Comportement › Masquer sans paroles
- Réglages : Affichage des paroles › Encoche › Comportement › Réduire si instrumental ou sans paroles
- Réglages : Affichage des paroles › Touch Bar › Comportement › Réduire si instrumental ou sans paroles

<a id="feature-title-when-no-lyrics"></a>

### Titre du morceau quand il n’y a pas de paroles

Quand un morceau est instrumental ou que la recherche ne trouve pas de paroles, les paroles flottantes affichent le titre et l’artiste à la place d’un message d’état. La barre des menus affiche le titre quand il n’y a pas de paroles ou que la recherche est en cours. Chacune a sa propre option ; celle de la barre des menus est activée par défaut.

- Désactivée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Afficher le titre sans paroles
- Réglages : Affichage des paroles › Barre des menus › Comportement › Afficher le titre sans paroles

<a id="feature-hide-during-ads"></a>

### S’effacer pendant les pubs

Pendant que le lecteur diffuse une pub, les paroles flottantes et la fenêtre des paroles mini peuvent se masquer et l’encoche se réduire à sa bande du haut ; le survol de l’encoche la développe toujours. Chacune a sa propre option.

- Désactivée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Masquer pendant les pubs
- Réglages : Affichage des paroles › Encoche › Comportement › Réduire pendant les pubs
- Réglages : Affichage des paroles › Fenêtre des paroles › Comportement › Masquer pendant les pubs

<a id="feature-hide-in-full-screen"></a>

### Encoche masquée en plein écran

Les paroles de l’encoche s’effacent quand une vidéo, un jeu ou n’importe quelle app est en plein écran.

- Désactivée par défaut
- Réglages : Affichage des paroles › Encoche › Comportement › Masquer en plein écran

<a id="feature-notch-show-on-lock-screen"></a>

### Encoche sur l’écran verrouillé

L’encoche continue d’afficher le morceau en cours et ses paroles sur l’écran verrouillé.

- Désactivée par défaut
- Réglages : Affichage des paroles › Encoche › Comportement › Afficher sur l’écran verrouillé

<a id="feature-overlay-hide-in-full-screen"></a>

### Paroles flottantes masquées en plein écran

Les paroles flottantes restent normalement au-dessus des apps en plein écran. Activez cette option pour qu’elles se masquent pendant qu’une vidéo, un jeu ou n’importe quelle app est en plein écran, puis reviennent quand vous en sortez.

- Désactivée par défaut
- Réglages : Affichage des paroles › Paroles flottantes › Comportement › Masquer en plein écran

<a id="feature-title-on-change"></a>

### Afficher le titre au changement

Le titre et l’artiste de chaque nouveau morceau sortent de l’encoche un instant, puis s’y replient.

- Activée par défaut
- Réglages : Affichage des paroles › Encoche › Comportement › Afficher le titre au changement

<a id="feature-listening-milestones"></a>

### Paliers d’écoute

Quand un morceau atteint sa 100ᵉ, 1 000ᵉ ou 10 000ᵉ écoute, ou que votre total d’écoutes franchit un palier, l’encoche s’ouvre pour le fêter. Nécessite Last.fm ou ListenBrainz connecté.

- Activée par défaut
- Réglages : Affichage des paroles › Encoche › Comportement › Paliers d’écoute

<a id="feature-notch-gestures"></a>

### Gestes du trackpad sur l’encoche

Le pointeur sur l’encoche, balayez à deux doigts vers la gauche ou la droite pour changer de morceau, ou vers le haut et le bas pour régler le volume du système. Les touches de volume affichent aussi un bandeau de volume sur l’encoche, désactivable séparément.

- Activée par défaut
- Réglages : Affichage des paroles › Encoche › Comportement › Gestes du trackpad
- Réglages : Affichage des paroles › Encoche › Comportement › Afficher avec les touches de volume

<a id="feature-notch-lyric-row-fade"></a>

### Estomper la ligne de paroles de l’encoche au survol

Le pointeur sur la ligne de paroles de l’encoche, la ligne s’estompe au lieu de se développer et les clics passent à la fenêtre en dessous ; l’encoche ne se développe qu’à partir de l’encoche elle-même ou de ses côtés.

- Désactivée par défaut
- Réglages : Affichage des paroles › Encoche › Ligne de paroles › Estomper au survol

<a id="feature-notch-multiline-lyrics"></a>

### Paroles multilignes dans l’encoche développée

Quand l’encoche se développe sous le pointeur, la zone des paroles devient une liste de 3, 5 ou 7 lignes : la ligne en cours s’allume mot à mot et la liste remonte à chaque nouvelle ligne ; cliquez sur une ligne pour y aller. Si la ligne de paroles est désactivée, l’encoche reste une fine bande d’état et n’affiche les paroles qu’une fois développée.

- Activée par défaut
- Réglages : Affichage des paroles › Encoche › Développé › Paroles multilignes
- Réglages : Affichage des paroles › Encoche › Développé › Lignes

<a id="feature-notch-wave-follows-music"></a>

### Onde audio qui suit la musique

L’onde audio de l’encoche suit le son réellement joué par le lecteur, répartie en cinq bandes des graves aux aigus (macOS 14.2 ou ultérieur). Lyrimuse lit uniquement le volume et n’enregistre aucun son ; macOS demande une fois l’autorisation d’enregistrer l’audio du système. Ce qui ne joue pas sur ce Mac, comme la lecture sur un iPhone, garde une onde calée sur les paroles.

- Désactivée par défaut
- Réglages : Affichage des paroles › Encoche › Gauche › Suivre la musique

<a id="feature-web-lyrics"></a>

### Paroles web : un téléphone ou une tablette en second écran, ou une source navigateur OBS

Les paroles dans un navigateur web. « Paroles web » affiche exactement ce qu’affiche la fenêtre des paroles ; « Sortie OBS » a un fond transparent et les mêmes polices et couleurs que les paroles flottantes, plus une carte de titre (titre, artiste et pochette) dans le coin supérieur gauche, affichée en permanence, aux changements de morceau ou jamais. Chacune a son propre port et son propre réglage de réseau local. Les deux ne sont disponibles que sur ce Mac tant que vous n’activez pas « Autoriser l’accès du réseau local » ; les appareils du même réseau peuvent alors scanner un code QR pour se connecter, via un lien avec une clé d’accès. Avec « Autoriser le contrôle à distance », la page peut aussi contrôler la lecture et sauter à une ligne.

- Désactivée par défaut
- Réglages : Affichage des paroles › Fenêtre des paroles › Paroles web
- Réglages : Affichage des paroles › Fenêtre des paroles › Paroles web › Autoriser l’accès du réseau local
- Réglages : Affichage des paroles › Paroles flottantes › OBS › Sortie OBS
- Réglages : Affichage des paroles › Paroles flottantes › OBS › Carte titre
- Réglages : Affichage des paroles › Fenêtre des paroles › Paroles web › Autoriser le contrôle à distance

<a id="section-players"></a>

## Lecteurs et lecture

<a id="feature-players"></a>

### 31 lecteurs, au choix ou détectés automatiquement

Apple Music, Spotify, QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, LX Music, Any Listen, KKBOX, StreetVoice, Amazon Music, Reamp dans l’esprit de Winamp, VOX, lecteur local sans perte et haute résolution, Pine Player, lecteur local gratuit qui lit presque tous les formats, foobar2000, lecteur local classique venu de Windows, Cog, lecteur local open source qui lit aussi les formats chiptune et tracker, Swinsian, lecteur local conçu pour les grandes bibliothèques, Plexamp, le lecteur de musique de Plex pour votre propre serveur, MyGo Music, lecteur open source qui lit les fichiers locaux et ajoute d’autres sources par des plugins, Audirvana, lecteur haute résolution pour audiophiles, Serato DJ, logiciel de DJ très utilisé par les DJ professionnels, IINA, lecteur multimédia open source basé sur mpv, VLC, lecteur multimédia open source de VideoLAN, Kaset, l’app YouTube Music, Pear Desktop, une app de bureau open source pour YouTube Music, Aeri (anciennement ytm-rs), un client YouTube Music natif écrit en Rust, Spotube, un client musical open source dont le catalogue vient de plugins, WeRead pour les livres audio, et Apple Podcasts, intégrée à macOS (ses épisodes ne sont pas traités comme des morceaux, mais lorsque Podcasts a mis en cache la transcription d’un épisode, elle s’affiche mot à mot). Choisissez-en plusieurs à la fois, ou laissez le mode automatique suivre ce que macOS affiche comme « À l’écoute ». La radio d’Apple Music fonctionne aussi : le nom et le logo de la station s’affichent pendant que l’animateur parle. Les épisodes de podcast de Spotify affichent leur titre, le nom de l’émission et la pochette, et si Spotify dispose d’une transcription synchronisée, elle s’affiche mot à mot.

- Réglages : Lecteur › Apps de musique
- Réglages : Lecteur › Apps de musique › Choisissez les versions à détecter

<a id="feature-web-players"></a>

### YouTube Music et Spotify Web dans votre navigateur

Associez une fois votre navigateur, et la musique qu’il joue a aussi ses paroles, en suivant la progression de la page elle-même. Une vérification en un clic vous indique d’abord si ce navigateur peut être contrôlé. Pendant les pubs, l’encoche affiche le temps restant et de quelle pub il s’agit. YouTube Music et Spotify installés comme apps depuis Chrome, Edge ou Brave sont reconnus sans jumelage. Dans Firefox et les navigateurs basés sur Firefox (Zen, LibreWolf, Floorp, Waterfox), installez l’extension Lyrimuse au lieu d’associer le navigateur : https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/

- Désactivée par défaut
- Réglages : Lecteur › Web

<a id="feature-skip-youtube-ads"></a>

### Passer les pubs YouTube Music automatiquement

Les pubs de YouTube Music dans votre navigateur ou dans Pear Desktop sont passées dès que le bouton pour les passer apparaît. Option désactivée, vous pouvez toujours les passer vous-même depuis l’encoche. Nécessite l’autorisation Accessibilité.

- Désactivée par défaut
- Réglages : Lecteur › Web › Passer les pubs
- Réglages : Lecteur › Autorisations et services › Accessibilité

<a id="feature-other-players"></a>

### Ajouter d’autres lecteurs

Les lecteurs absents de la liste peuvent être ajoutés depuis Applications, et Lyrimuse vous demande quand il remarque un lecteur inconnu en train de jouer de la musique.

- Réglages : Lecteur › Autres apps
- Réglages : Lecteur › Ajouter…
- Réglages : Lecteur › Alertes de nouveaux lecteurs

<a id="feature-permissions"></a>

### Des autorisations, seulement si nécessaire

Apple Music, Spotify, Kaset, VOX, Swinsian et Audirvana ont besoin de l’autorisation d’automatisation pour lire ce qui est en cours. QQ Music, Kuwo, NetEase Cloud Music et Kugou ont besoin de l’accès complet au disque pour leurs paroles enregistrées et leurs files d’attente, et Soda Music, VOX et Cog pour leurs files d’attente ; Kuwo s’en sert aussi pour ses favoris et ses illustrations locales. Apple Podcasts en a besoin pour afficher mot à mot les transcriptions des épisodes. StreetVoice s’en sert pour la durée, les paroles et la page de chaque morceau. Le calibrage de la progression pour Amazon Music, Pine Player, Cog et IINA, la liste de lecture de Pine Player, les boutons Aléatoire, Répéter et Favori de QQ Music, Kuwo Music, Bodian Music, NetEase Cloud Music, Kugou Music, Soda Music, Amazon Music, Reamp, Pine Player, foobar2000, Cog, Any Listen et IINA, le volume de foobar2000 et de Cog, et les boutons de lecture de QQ Music, Kuwo Music, Bodian Music, NetEase Cloud Music, Soda Music, Pine Player, foobar2000, Cog, MyGo Music, Any Listen et IINA quand une autre app détient « À l’écoute » demandent l’autorisation Accessibilité. Les lecteurs web ont besoin de l’automatisation pour le navigateur et de son option « Autoriser JavaScript venant des événements Apple ». Firefox et les navigateurs basés sur Firefox n’ont besoin ni de l’une ni de l’autre, seulement de l’extension Lyrimuse. Serato DJ a besoin de l’accès au « Réseau local » la première fois. Une fois le serveur API de Pear Desktop activé et « Autoriser » cliqué dans Pear Desktop, Lyrimuse reconnaît les clips et les podcasts et prépare les paroles des prochains morceaux. Une fois Stream Deck activé dans « Connexions », dans les paramètres d’Aeri, Lyrimuse lit et règle Aléatoire, Répéter, Favori et le volume, et la synchro gagne en précision. Les autres lecteurs n’ont besoin de rien. Les Réglages indiquent l’état actuel de chacune. VLC n’utilise l’autorisation d’automatisation que pour le volume et pour les boutons de lecture quand une autre app occupe « À l’écoute ». Les boutons Aléatoire et Répéter de VLC et la lecture de sa liste de lecture pour préparer les paroles suivantes ne fonctionnent que si Lyrimuse a déjà l’autorisation Accessibilité.

- Réglages : Lecteur › Autorisations et services › Autorisation d’automatisation
- Réglages : Lecteur › Autorisations et services › Accès complet au disque
- Réglages : Lecteur › Autorisations et services › Accessibilité
- Réglages : Lecteur › Autorisations et services › API de Pear Desktop
- Réglages : Lecteur › Autorisations et services › API d’Aeri

<a id="feature-controls"></a>

### Commandes de lecture et navigation dans le morceau

Lancez la lecture, mettez en pause, changez de morceau et faites glisser la barre de progression depuis la fenêtre des paroles ou l’encoche développée. Aléatoire, Répéter, Favori et le volume dépendent du lecteur : Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Bodian Music, Amazon Music, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, Pear Desktop, Aeri, IINA, Any Listen, VLC et YouTube Music dans un navigateur en prennent en charge une partie ou la totalité, et NetEase Cloud Music, Kugou Music, Soda Music, LX Music et MyGo Music ont Favori, LX Music ayant aussi le volume une fois Open API activé dans ses réglages. Lecture, pause, morceau suivant ou précédent et Favori peuvent avoir des raccourcis globaux. Quand quelque chose comme une vidéo dans le navigateur détient « À l’écoute », la lecture, la pause et le changement de morceau pour QQ Music, Kuwo Music, Bodian Music, NetEase Cloud Music, Soda Music, Pine Player, foobar2000, Cog, MyGo Music, Any Listen et IINA passent par leurs propres menus ou barre de lecture, et la navigation dans le morceau n’est pas disponible. Pour VLC, elles passent par son AppleScript.

- Réglages : Affichage des paroles › Encoche › Développé › Commandes de lecture
- Réglages : Raccourcis clavier › Lecture/Pause
- Réglages : Raccourcis clavier › Morceau suivant
- Réglages : Raccourcis clavier › Morceau précédent
- Réglages : Raccourcis clavier › Ajouter/retirer des favoris
- Réglages : Lecteur › Autorisations et services › Open API de LX Music

<a id="feature-song-pages"></a>

### Ouvrir la page du morceau en un clic

Un clic dans le menu ⋯ ouvre le morceau, son album ou son artiste sur la plateforme d’où vous écoutez. Apple Music et KKBOX s’ouvrent dans leur propre app, et Spotify va au morceau dans son app ; le reste s’ouvre sur le web : albums et artistes Spotify, QQ Music, Soda Music, Amazon Music et YouTube Music. Kuwo, Bodian Music, NetEase Cloud Music et Kugou n’ont que la page du morceau.

<a id="feature-about-panels"></a>

### Notes sur le morceau, l’album et l’artiste

Cliquez sur le titre, l’artiste ou l’album dans la fenêtre des paroles ou l’encoche développée pour en savoir plus. Les notes d’album et la bio de l’artiste viennent d’abord d’Apple Music ; à défaut, de Soda Music, Kugou Music et NetEase Cloud Music (interface en chinois uniquement), puis de Wikipédia via YouTube Music, puis de Last.fm. Les notes du morceau viennent de QQ Music (interface en chinois uniquement) ou de Last.fm. Last.fm nécessite votre compte connecté.

<a id="feature-player-linkage"></a>

### Ouvrir et quitter avec votre lecteur

Pour chaque lecteur : ouvrir le lecteur à l’ouverture de Lyrimuse, ouvrir Lyrimuse à l’ouverture du lecteur, ou quitter Lyrimuse une fois que tous les lecteurs qu’il suit ont été quittés.

- Désactivée par défaut
- Réglages : Lecteur › Lancer et quitter › Ouvrir les lecteurs au lancement
- Réglages : Lecteur › Lancer et quitter › Ouvrir avec le lecteur
- Réglages : Lecteur › Lancer et quitter › Quitter avec le lecteur

<a id="section-listening"></a>

## Scrobbles, Last.fm et partage

<a id="feature-lastfm"></a>

### Scrobbles Last.fm et profil d’écoute

Connectez Last.fm en un clic, sans jeton à copier. Consultez vos écoutes du jour, des 7 derniers jours et de tous les temps, des classements d’artistes, d’albums et de morceaux avec leur évolution, et l’Empreinte : une carte thermique de l’année où cliquer sur un jour liste ses morceaux les plus écoutés, vos heures d’écoute, l’origine de vos artistes, et « Ce jour-là ». Adorez n’importe quel morceau récent d’un clic. Quand les statistiques sont indisponibles, les scrobbles récents listent ce qui a été envoyé depuis ce Mac, et Aujourd’hui et 7 derniers jours comptent les scrobbles de ce Mac.

- Désactivée par défaut
- Réglages : Last.fm › Infos du compte
- Réglages : Last.fm › Scrobbler sur Last.fm
- Réglages : Last.fm › Statistiques › Scrobbles récents
- Réglages : Last.fm › Classements › Les plus écoutés
- Réglages : Last.fm › Empreinte › Empreinte d’écoute
- Réglages : Last.fm › Empreinte › Heures d’écoute
- Réglages : Last.fm › Empreinte › Régions des artistes
- Réglages : Last.fm › Empreinte › Ce jour-là
- Réglages : Last.fm › Règles › Règles de scrobble

<a id="feature-scrobble-rules"></a>

### Règles de scrobble personnalisées

Comptez une écoute à 50 %, 75 %, 90 % ou seulement à la fin ; décidez du sort des morceaux de moins de 30 secondes ; par défaut, les artistes invités, les variantes d’écriture chinoise et les suffixes comme « - Single » sont associés à l’entrée du catalogue de Last.fm, ou envoyez tout tel quel ; excluez entièrement n’importe quel lecteur de Last.fm.

- Réglages : Last.fm › Règles › Moment du scrobble
- Réglages : Last.fm › Règles › Scrobbler les morceaux de moins de 30 s
- Réglages : Last.fm › Règles › Mode de correspondance
- Réglages : Last.fm › Règles › Lecteurs à scrobbler

<a id="feature-local-log"></a>

### Chaque écoute d’abord enregistrée en local

Les écoutes faites quand Last.fm n’est pas connecté sont enregistrées sur votre Mac ; une fois connecté, cliquez sur Rattraper sous « Scrobbles en attente » dans la page Last.fm. Une écoute qui n’a peut-être pas atteint Last.fm alors que le compte était connecté est vérifiée auprès de Last.fm et renvoyée automatiquement. Si l’API de lecture de Last.fm est indisponible, elles ne peuvent pas être vérifiées : elles apparaissent dans la page Last.fm et ne sont envoyées qu’en cliquant sur « Envoyer quand même », ce qui peut créer des doublons. Last.fm n’accepte que les écoutes des deux dernières semaines environ. Il en va de même pour ListenBrainz : tant que l’envoi est suspendu ou qu’aucun jeton n’est saisi, les écoutes restent sur votre Mac et peuvent être envoyées plus tard depuis « Scrobbles en attente » sur la page ListenBrainz.

- Réglages : Last.fm › Écoutes à rattraper
- Réglages : ListenBrainz › Écoutes à rattraper

<a id="feature-listenbrainz"></a>

### Scrobbler aussi vers ListenBrainz

Chaque écoute part vers Last.fm et ListenBrainz à partir de la même lecture, pour que les deux concordent. Avec Last.fm Pro, les écoutes que votre iPhone envoie à Last.fm peuvent aussi être copiées dans ListenBrainz. Sa page affiche aussi vos écoutes du jour, des 7 derniers jours et au total, ainsi que les écoutes récentes avec pochette. Comme sur la page Last.fm, une ligne ouvre la page de son enregistrement, les écoutes successives d’un même morceau sont regroupées en une ligne et un clic droit l’ouvre ou le lit dans votre app de musique. Vous pouvez aussi mettre un coup de cœur sur ListenBrainz, voir combien de fois vous avez écouté le morceau en cours et parcourir une carte thermique d’écoute tirée de tout votre historique. Elle affiche aussi les classements de vos artistes, albums et morceaux les plus écoutés sur les 7 derniers jours, les 30 derniers jours, les 12 derniers mois ou depuis toujours, ainsi que vos heures d’écoute, l’origine de vos artistes et Ce jour-là, avec les mêmes vues que la page Last.fm ; classements, heures d’écoute et origine des artistes sont calculés sur ce Mac à partir de votre historique, de la même façon que sur Last.fm. Vous pouvez choisir les lecteurs envoyés à ListenBrainz (séparément de Last.fm), rattraper les écoutes conservées sur ce Mac et être averti lorsque ListenBrainz est connecté à Spotify ou importe depuis Last.fm, ce qui enregistrerait les morceaux deux fois. Le moment d’envoi et les morceaux de moins de 30 secondes se règlent à part de Last.fm ; le mode de correspondance offre les mêmes choix que Last.fm (Intelligent, Personnalisé, Brut) et envoie l’artiste et le titre avec la même graphie, ainsi que les identifiants MusicBrainz de l’enregistrement et des artistes. Vous pouvez suspendre l’envoi ; les écoutes restent sur ce Mac et pourront être envoyées plus tard. Cliquez sur le nombre d’écoutes pour voir la date de chacune, et faites un clic droit pour supprimer une écoute. Vous êtes aussi prévenu quand ListenBrainz n’importe plus depuis Spotify alors que Spotify est exclu ici. Avant la connexion, la page présente ce qu’elle apporte. Avant de rattraper les écoutes, « Scrobbles en attente » liste celles qui seront envoyées. Avec les deux comptes connectés, vous pouvez synchroniser manuellement les écoutes présentes d’un seul côté ; la synchronisation depuis Last.fm nécessite Last.fm Pro, et une confirmation est demandée avant d’envoyer vers Last.fm. Chaque sens peut aussi se synchroniser automatiquement toutes les heures, uniquement pour les écoutes faites après l’activation ; s’il s’arrête, la raison s’affiche sur cette ligne et dans la barre latérale. Vous pouvez aussi importer un historique Last.fm exporté avec lastfm.ghan.nl ou lastfmstats.com (JSON ou CSV). Après un aperçu, seules les écoutes absentes de ListenBrainz sont envoyées, et le fichier n’est lu que sur ce Mac. Tant que Last.fm est connecté et que rien n’a été importé, la page suggère cette étape. Si ListenBrainz compte peu d’écoutes, l’importateur Last.fm de ListenBrainz est aussi proposé, avec cinq étapes guidées (suspendre l’envoi, connecter, attendre « Synced », déconnecter, rattraper) et la progression de l’import, pour que rien ne soit enregistré deux fois. Dans Plateformes liées.

- Désactivée par défaut
- Réglages : ListenBrainz › Infos du compte
- Réglages : ListenBrainz › Envoyer les écoutes à ListenBrainz
- Réglages : ListenBrainz › Statistiques › Écoutes récentes
- Réglages : ListenBrainz › Statistiques › Historique d’écoute
- Réglages : ListenBrainz › Classements › Les plus écoutés
- Réglages : ListenBrainz › Empreinte › Empreinte d’écoute
- Réglages : ListenBrainz › Empreinte › Heures d’écoute
- Réglages : ListenBrainz › Empreinte › Régions des artistes
- Réglages : ListenBrainz › Empreinte › Ce jour-là
- Réglages : Affichage des paroles › Fenêtre des paroles › Contenu › Source des statistiques
- Réglages : ListenBrainz › Règles › Règles d’envoi
- Réglages : ListenBrainz › Règles › Mode de correspondance
- Réglages : ListenBrainz › Règles › Moment de l’envoi
- Réglages : ListenBrainz › Règles › Envoyer les morceaux de moins de 30 s
- Réglages : ListenBrainz › Règles › Lecteurs à envoyer
- Réglages : ListenBrainz › Règles › Synchroniser depuis Last.fm
- Réglages : Last.fm › Règles › Synchroniser depuis ListenBrainz
- Réglages : ListenBrainz › Règles › Synchroniser automatiquement
- Réglages : Last.fm › Règles › Synchroniser automatiquement
- Réglages : ListenBrainz › Règles › Importer depuis un fichier

<a id="feature-discord"></a>

### Afficher sur Discord ce que vous écoutez

Votre profil et votre liste d’amis affichent le lecteur, le titre, l’artiste, l’illustration et une barre de progression ; cliquer sur le titre ou l’artiste ouvre la page web du lecteur. La ligne de l’album peut afficher la ligne en train d’être chantée, et jusqu’à deux boutons peuvent être ajoutés. Choisissez la disposition du texte, les lecteurs pris en compte, si l’affichage reste en pause et quel badge figure sur l’illustration, n’affichez que le lecteur sans nommer le morceau, ou masquez-le un moment.

- Désactivée par défaut
- Réglages : Discord › Afficher sur Discord
- Réglages : Discord › Lecteurs affichés
- Réglages : Discord › À la pause
- Réglages : Discord › Masquer temporairement
- Réglages : Discord › Affichage
- Réglages : Discord › Boutons
- Réglages : Discord › Masquer les détails du morceau

<a id="feature-now-playing-page"></a>

### Une page web « À l’écoute » à partager

Une page publique avec ce que vous écoutez et votre historique, avec en option un livre d’or, des réactions, un compteur de visites, vos 10 artistes les plus écoutés et un style vinyle. ListenBrainz seul fournit la lecture en direct et l’historique ; déployez un Cloudflare Worker en suivant le guide pour le reste. Dans Labo.

- Désactivée par défaut
- Réglages : Labo › Push web › Infos de connexion

<a id="feature-digests"></a>

### Bilans d’écoute quotidiens, hebdomadaires, mensuels et annuels

Envoyés sur les canaux que vous configurez, autant que vous voulez : Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack ou un webhook générique. Chaque canal peut prévisualiser un envoi et envoyer un test, et l’historique d’envoi indique si chaque envoi est arrivé, avec un renvoi pour ceux qui ont échoué. Les bilans se comparent à la période précédente, nomment les artistes écoutés pour la première fois et estiment votre temps d’écoute, mis en forme pour chaque plateforme avec la pochette de l’album et un lien vers le classement complet. Chacun des quatre a sa propre option et, avec plusieurs canaux, son propre choix de canaux ; vous choisissez l’heure d’envoi (dans le fuseau horaire actuel du Mac) et le nombre d’éléments de chaque classement, et chaque canal peut utiliser le bilan complet, court ou résumé, ou votre propre titre et texte avec des variables.

- Désactivée par défaut
- Réglages : Alertes push › Canaux
- Réglages : Alertes push › Heure d’envoi
- Réglages : Alertes push › Bilans d’écoute
- Réglages : Alertes push › Source des données
- Réglages : Alertes push › Éléments
- Réglages : Alertes push › Bilan d’écoute quotidien
- Réglages : Alertes push › Récap d’écoute hebdomadaire
- Réglages : Alertes push › Récap d’écoute mensuel
- Réglages : Alertes push › Récap d’écoute annuel
- Réglages : Alertes push › Historique d’envoi

<a id="section-general"></a>

## Au quotidien

<a id="feature-onboarding"></a>

### Configuration au premier lancement

À la première ouverture, Lyrimuse vous guide pour choisir vos lecteurs, associer un navigateur, choisir où s’affichent les paroles et choisir un style d’encoche, et vérifie chaque autorisation nécessaire pour que vous puissiez régler sur-le-champ ce qui manque.

<a id="feature-language"></a>

### Anglais, chinois simplifié et traditionnel, japonais, coréen, espagnol, français, allemand, italien, portugais du Brésil, vietnamien, russe, ukrainien, thaï, turc et hindi

Suit votre système par défaut, et passe en anglais quand la langue du système n’en fait pas partie ; le changement s’applique aussitôt, sans redémarrage.

- Réglages : Général › Apparence et langue › Langue

<a id="feature-appearance"></a>

### Clair, sombre ou automatique

Les Réglages, la fenêtre des paroles, le Gestionnaire de paroles et le panneau de la barre des menus peuvent rester en clair ou en sombre ; par défaut, ils suivent votre système. Les paroles flottantes suivent toujours le système, et l’encoche est toujours sombre.

- Réglages : Général › Apparence et langue › Apparence

<a id="feature-shortcuts"></a>

### Raccourcis clavier globaux

Afficher ou masquer chaque type de paroles (ou toutes à la fois, pour les réunions et le partage d’écran), ouvrir la fenêtre des paroles et le Gestionnaire de paroles, rechercher, le minutage, la lecture, le saut de 10 secondes ou de ligne en ligne, la copie de la ligne en cours, Favori et le passage au lecteur peuvent tous avoir un raccourci. Aucun n’est attribué par défaut.

- Réglages : Raccourcis clavier › Ouvrir les réglages
- Réglages : Raccourcis clavier › Masquer/rétablir toutes les paroles
- Réglages : Raccourcis clavier › Basculer vers le lecteur
- Réglages : Raccourcis clavier › Ouvrir/fermer le panneau de la barre des menus
- Réglages : Raccourcis clavier › Reculer de 10 secondes
- Réglages : Raccourcis clavier › Avancer de 10 secondes
- Réglages : Raccourcis clavier › Ligne précédente
- Réglages : Raccourcis clavier › Ligne suivante
- Réglages : Raccourcis clavier › Réécouter la ligne
- Réglages : Raccourcis clavier › Copier la ligne actuelle

<a id="feature-deep-links"></a>

### Liens profonds (lyrimuse://)

Les liens lyrimuse:// ouvrent n’importe quelle page des Réglages, la fenêtre des paroles ou le Gestionnaire de paroles, et lancent toutes les actions qui peuvent avoir un raccourci, comme la lecture, Favori ou masquer toutes les paroles, depuis Raccourcis, Raycast, Alfred et des outils similaires. Ils ouvrent aussi la carte de partage des paroles ou les nouveautés de cette version, ou copient la ligne en cours, avec sa traduction si vous le souhaitez. Ouvert avec x-callback-url depuis Raccourcis, un lien peut aussi renvoyer le titre, l’artiste, l’album et la ligne en cours. La carte « Liens profonds » de la page Raccourcis clavier liste tous les liens, prêts à copier.

- Réglages : Raccourcis clavier › Liens profonds

<a id="feature-settings-search"></a>

### Recherche dans les réglages

Tapez en haut de la barre latérale des réglages pour aller directement à un réglage, mis en évidence, même dans les sections repliées. Recherche en anglais ou en chinois.

<a id="feature-menu-bar-panel"></a>

### Panneau de la barre des menus

Cliquez sur l’icône de la barre des menus pour ouvrir un panneau inspiré du centre de contrôle de macOS : une carte de lecture avec pochette, paroles, progression et commandes, et des tuiles qui activent ou désactivent chaque type de paroles et de fenêtre. Maintenez une tuile enfoncée ou faites un clic droit pour la retourner et accéder à ses réglages courants. Organisez-le à votre façon : faites glisser les tuiles pour les déplacer, un coin pour les redimensionner, et ajoutez ou retirez des tuiles et des boutons de la barre du bas. La barre d’espace et les flèches contrôlent la lecture et décalent les paroles, et un raccourci peut ouvrir le panneau.

- Activée par défaut
- Réglages : Raccourcis clavier › Ouvrir/fermer le panneau de la barre des menus
- Réglages : Affichage des paroles › Barre des menus › Panneau
- Réglages : Affichage des paroles › Barre des menus › Panneau › Barre inférieure

<a id="feature-menu-bar-icon"></a>

### Icône de la barre des menus

Douze icônes en trois tailles, qui bougent avec la musique pendant la lecture, ou l’icône de l’app en couleur, ou la pochette de ce qui est en cours. Les actions courantes se trouvent dans son menu.

- Activée par défaut
- Réglages : Général › Icône de la barre des menus › Icône de la barre des menus
- Réglages : Général › Icône de la barre des menus › Icône de l’app
- Réglages : Général › Icône de la barre des menus › Illustration d’album
- Réglages : Général › Icône de la barre des menus › Taille de l’icône
- Réglages : Général › Icône de la barre des menus › Animer l’icône

<a id="feature-dock-icon"></a>

### Afficher dans le Dock

Désactivez l’option pour ne garder que l’icône de la barre des menus.

- Activée par défaut
- Réglages : Général › Dock › Afficher dans le Dock

<a id="feature-dock-progress"></a>

### Progression de lecture sur l’icône du Dock

Affiche une fine barre de progression au bas de l’icône du Dock pendant la lecture.

- Désactivée par défaut
- Réglages : Général › Dock › Afficher la progression sur l’icône

<a id="feature-launch-at-login"></a>

### Ouvrir à la connexion

Ouvre Lyrimuse quand vous vous connectez à votre Mac.

- Activée par défaut
- Réglages : Général › Démarrage et notifications › Ouvrir à la connexion

<a id="feature-silent-launch"></a>

### Lancement silencieux

Démarre sans ouvrir de fenêtre, avec seulement l’icône de la barre des menus.

- Désactivée par défaut
- Réglages : Général › Démarrage et notifications › Lancement silencieux

<a id="feature-song-notifications"></a>

### Notifier au changement de morceau

Une notification système à chaque nouveau morceau.

- Désactivée par défaut
- Réglages : Général › Démarrage et notifications › Notifier au changement de morceau

<a id="feature-backup"></a>

### Sauvegarder les réglages, passer à un nouveau Mac

Exportez tous vos réglages dans un seul fichier, enregistré par défaut sur iCloud Drive ou dans un dossier de votre choix ; quand un nouveau Mac ouvre Lyrimuse pour la première fois et le trouve dans iCloud, il propose de l’importer.

- Réglages : Général › Sauvegarde et migration › Sauvegarde iCloud
- Réglages : Général › Sauvegarde et migration › Fichier de réglages

<a id="feature-updates"></a>

### Mises à jour automatiques

Recherche les nouvelles versions chaque jour, les télécharge en arrière-plan, puis les installe et redémarre une fois la lecture arrêtée depuis un moment et l’écran verrouillé, l’économiseur d’écran actif, le Mac tout juste sorti de veille ou inutilisé. Depuis la page Mise à jour du logiciel, lisez les notes et installez tout de suite. Si le téléchargement automatique est désactivé, une pastille sur l’icône de la barre des menus et une notification vous signalent chaque nouvelle version. Après une mise à jour majeure ou mineure, le panneau de la barre des menus affiche un avis à sa première ouverture ; cliquez dessus pour voir les nouveautés.

- Activée par défaut
- Réglages : Mise à jour du logiciel › Réglages de mise à jour › Vérifier automatiquement
- Réglages : Mise à jour du logiciel › Réglages de mise à jour › Télécharger et installer automatiquement

<a id="feature-beta-updates"></a>

### Mises à jour bêta

Recevez les préversions en avance pour essayer les nouveautés avant tout le monde.

- Désactivée par défaut
- Réglages : Mise à jour du logiciel › Réglages de mise à jour › Mises à jour bêta

<a id="feature-update-source"></a>

### Source des mises à jour

Récupérez les mises à jour sur GitHub ou sur un miroir hébergé chez Cloudflare. En mode Automatique, Cloudflare est essayé en premier en Chine continentale et GitHub ailleurs ; si l’un est injoignable, l’autre est consulté.

- Réglages : Mise à jour du logiciel › Réglages de mise à jour › Source des mises à jour

<a id="feature-diagnostics"></a>

### Diagnostic et signalement de bugs en un clic

Regroupe journaux, rapports de plantage et état de l’app dans un seul fichier, sans identifiants ni nom d’utilisateur. « Signaler un problème » ouvre une issue GitHub avec votre version, macOS et votre lecteur déjà renseignés.

- Réglages : À propos › Diagnostic et données › Exporter le diagnostic
- Réglages : À propos › Mises à jour et aide › Signaler un problème

<a id="feature-telemetry"></a>

### Données d’utilisation anonymes, désactivables

Au plus une fois par jour, envoie la version, macOS, les fonctions activées et des résumés de plantage au propre serveur de l’auteur, pour savoir quoi corriger en priorité. Jamais de titres, d’artistes, de chemins locaux ni de comptes. Activé par défaut ; désactivez-le dans les Réglages ou sur l’écran d’accueil.

- Réglages : À propos › Diagnostic et données › Partager des données d’utilisation anonymes

<a id="section-all-settings"></a>

## Tous les réglages

Tous les réglages de la fenêtre Réglages, classés par emplacement : 440 au total. Tapez un nom dans le champ de recherche en haut de la barre latérale des Réglages pour y aller directement.

### Paroles › Source

- **Sources de paroles**
- **Algorithme de correspondance**
- **Privilégier les paroles du fichier** : Pour un fichier local, utiliser d’abord le .lrc du même nom ou les paroles intégrées
- **Rechoisir après mise à jour de l’algorithme** : Réévaluées en arrière-plan ; peuvent passer à une meilleure version
- **Partager les paroles entre entrées d’un morceau** : Une seule copie par enregistrement, quels que soient le lecteur et l’édition de l’album ; les modifications suivent
- **Verrouiller les paroles choisies** : Les paroles choisies manuellement ne sont jamais remplacées par l’association automatique
- **Préparer les morceaux suivants** : Récupère à l’avance les paroles des morceaux à venir

### Paroles › Langue

- **Langue de traduction**
- **Traduire si non fournie** : Traduit dans l’ordre défini
- **Sources de traduction** : Essayées dans l’ordre, de haut en bas
- **Langues de traduction** : Langues système pour la traduction sur l’appareil
- **Modèles Bergamot** : Utilise les modèles de traduction de Firefox, à télécharger par langue
- **Convertir les caractères chinois**
- **Langues de romanisation**
- **Romanisation du japonais** : Romaji, ou hiragana sur les kanji seulement
- **Position de la prononciation** : Affiche la prononciation au-dessus ou au-dessous du texte

### Paroles › Minutage et coupures

- **Couper les lignes longues** : Les lignes trop longues sont coupées et affichées en plusieurs parties
- **Fusionner les lignes courtes** : Les lignes courtes voisines sont fusionnées si elles tiennent sur une ligne
- **Décalage du minutage** : Une valeur positive avance les paroles, une valeur négative les retarde
- **Transcriptions de podcasts** : Quand un épisode Spotify contient des pubs insérées, écoute le son pour caler la transcription
- **Paroles des morceaux** : Quand les paroles ne correspondent pas à la durée du morceau, ou pendant un clip ou la radio, écoute le son pour caler les paroles

### Paroles › Bibliothèque de paroles

- **Bibliothèque de paroles**
- **Associer les paroles manquantes** : Seulement les morceaux sans paroles ou en texte brut
- **Réassocier toute la bibliothèque** : Inclut les morceaux qui ont déjà des paroles, sauf ceux modifiés, calibrés ou instrumentaux
- **Intervalle d’analyse** : Secondes entre deux morceaux ; au moins 2 secondes recommandées pour éviter les limitations de débit
- **Dossier des paroles** : Les fichiers existants restent en place si vous changez l’emplacement
- **Format des paroles mot à mot**
- **Importer un dossier de paroles** : Associe les fichiers de paroles d’un dossier aux morceaux de votre bibliothèque, avec un aperçu avant l’importation
- **Importation de dossiers**
- **Dossier surveillé** : Importe les fichiers de paroles ajoutés ou modifiés ; les morceaux avec paroles restent inchangés
- **Bibliothèque d’importation** : Afficher et supprimer les paroles importées

### Lecteur

- **Apps de musique**
- **Web** : Les paroles fonctionnent aussi pour la musique lue dans un navigateur. Cliquez sur + pour jumeler votre navigateur ; la position est lue directement sur la page, les paroles se synchronisent donc dès le changement de morceau
- **Autres apps** : Les apps non listées ci-dessus peuvent aussi servir de lecteur : une fois ajoutées, leurs morceaux affichent les paroles et comptent dans votre historique d’écoute
- **Ajouter…** : Choisissez-en une dans Applications, sans attendre qu’elle joue
- **Alertes de nouveaux lecteurs**

### Lecteur › Apps de musique

- **Choisissez les versions à détecter**

### Lecteur › Web

- **Passer les pubs** : Les pubs pouvant être passées le sont dès leur apparition

### Lecteur › Autorisations et services

- **Autorisation d’automatisation**
- **Accès complet au disque**
- **Accessibilité**
- **Open API de LX Music** : Lyrimuse lit la position de lecture de LX Music et règle son volume via cette API
- **API de Pear Desktop** : Lyrimuse lit dans Pear Desktop l’identifiant et le type du morceau en cours et la file d’attente via cette API
- **API d’Aeri**
- **Moteur de paroles** : Lit l’état de lecture et récupère paroles et illustrations

### Lecteur › Lancer et quitter

- **Lancer et quitter** : Seuls les lecteurs cochés sont listés. Avec « Détection auto » activée, les lecteurs installés sur ce Mac le sont aussi
- **Ouvrir les lecteurs au lancement**
- **Ouvrir avec le lecteur**
- **Quitter avec le lecteur**

### Affichage des paroles › Paroles flottantes

- **Paroles flottantes**
- **OBS**
- **Thème**
- **Largeur**
- **Position**
- **Par défaut** : Réinitialise uniquement le thème, la police, les couleurs et l’opacité au survol

### Affichage des paroles › Paroles flottantes › OBS

- **Sortie OBS** : Superposez les paroles à votre diffusion comme source navigateur. Réglez sa largeur et sa hauteur sur la taille du canevas OBS
- **URL de la source navigateur**
- **Carte titre** : Affiche le titre, l’artiste et l’illustration en haut à gauche
- **Autoriser l’accès du réseau local** : Les appareils du même réseau peuvent se connecter avec un lien incluant une clé d’accès
- **Lien d’accès**
- **Lien de secours (adresse IP)**
- **Réinitialiser la clé d’accès** : Les liens déjà partagés cesseront de fonctionner
- **Port** : Après modification, mettez à jour l’URL dans OBS

### Affichage des paroles › Paroles flottantes › Thème

- **Mes thèmes**

### Affichage des paroles › Paroles flottantes › Police

- **Police**
- **Graisse**
- **Taille**
- **Taille romanisation**
- **Taille traduction**
- **Taille ligne suivante**

### Affichage des paroles › Paroles flottantes › Couleur

- **Effet karaoké**
- **Couleur du texte**
- **Contour du texte**
- **Couleur du contour**
- **Épaisseur du contour**
- **Opacité du texte**
- **Couleur non chantée**
- **Couleur traduction**
- **Couleur de fond**
- **Fond**
- **Style du verre**
- **Actualisation en direct**
- **Transparence du verre**
- **Flou**
- **Assombrissement**
- **Densité du verre**
- **Commandes assorties au thème** : La barre et les icônes utilisent les couleurs de fond et de texte des paroles

### Affichage des paroles › Paroles flottantes › Contenu

- **Romanisation**
- **Traduction**
- **Ligne suivante**
- **Disposition de la ligne suivante** : Décalé : deux lignes de même taille, l’une à gauche, l’autre à droite ; la ligne chantée laisse place à celle d’après

### Affichage des paroles › Paroles flottantes › Disposition

- **Alignement**
- **Lignes longues**
- **Transition des lignes** : Au changement de ligne, la suivante monte en place. Désactivé : les lignes changent instantanément
- **Romanisation**
- **Traduction**
- **Ligne suivante**

### Affichage des paroles › Paroles flottantes › Comportement

- **Verrouiller la position**
- **Maintenir pour déplacer**
- **Estomper au survol**
- **Opacité au survol**
- **Commandes au survol**
- **Zone de survol des commandes**
- **Masquer dans les captures**
- **Masquer en pause**
- **Masquer sans paroles**
- **Masquer pendant les pubs**
- **Masquer en plein écran**
- **Afficher le titre sans paroles**

### Affichage des paroles › Paroles flottantes › Position

- **Afficher sur**

### Affichage des paroles › Encoche

- **Paroles de l’encoche**
- **Préréglages**
- **Style**
- **Gauche**
- **Droite**
- **Largeur**
- **Largeur déployée**
- **Par défaut** : La largeur et l’option « Paroles de l’encoche » ne changent pas

### Affichage des paroles › Encoche › Préréglages

- **Mes préréglages**

### Affichage des paroles › Encoche › Style

- **Hauteur de l’îlot**
- **Retrait de la pochette**
- **Retrait de l’onde**
- **Fond développé**
- **Style du verre**
- **Actualisation en direct**
- **Transparence du verre**
- **Flou**
- **Assombrissement**
- **Coins**
- **Coins déployés**
- **Ligne de progression** : Affiche la progression de lecture quand l’encoche est réduite

### Affichage des paroles › Encoche › Gauche

- **Onde audio** : Un seul côté à la fois
- **Suivre la musique** : Suit le son du lecteur et nécessite l’autorisation d’enregistrer l’audio du système ; seul le volume est lu, aucun son n’est enregistré

### Affichage des paroles › Encoche › Ligne de paroles

- **Masquer les paroles**
- **Paroles dans**
- **Alignement sur les côtés**
- **Alignement**
- **Couleur des paroles**
- **Seconde ligne**
- **Sans traduction**
- **Sans romanisation**
- **Aperçu de la ligne suivante (développé)**
- **Hauteur**
- **Effet karaoké**
- **Afficher l’illustration**
- **Position de l’illustration**
- **Estomper au survol**

### Affichage des paroles › Encoche › Police

- **Police**
- **Graisse**
- **Taille**

### Affichage des paroles › Encoche › Développé

- **Regrouper en haut**
- **Bouton Masquer les paroles**
- **Bouton Fermer l’îlot**
- **Paroles multilignes** : Affiche plusieurs lignes une fois développé, la ligne en cours s’éclairant mot à mot
- **Lignes**
- **Commandes de lecture**
- **Décalage des paroles**
- **Actions rapides**
- **Infos du morceau**

### Affichage des paroles › Encoche › Comportement

- **Écran**
- **Réduire en pause**
- **Masquer dans les captures**
- **Masquer en pause**
- **Réduire si instrumental ou sans paroles**
- **Réduire pendant les pubs**
- **Masquer en plein écran**
- **Afficher sur l’écran verrouillé**
- **Paliers d’écoute**
- **Afficher le titre au changement**
- **Afficher avec les touches de volume**
- **Gestes du trackpad**

### Affichage des paroles › Barre des menus

- **Paroles de la barre des menus**
- **Panneau**
- **Par défaut** : La largeur et l’option « Paroles de la barre des menus » restent inchangées

### Affichage des paroles › Barre des menus › Contenu

- **Affichage**
- **Seconde ligne**
- **Sans traduction**
- **Sans romanisation**
- **Icône à côté des paroles** : L’icône se remplit de bas en haut pour indiquer la progression, avec les couleurs du groupe « Couleur »

### Affichage des paroles › Barre des menus › Disposition

- **Position** : Au centre : les paroles s’affichent au milieu de la barre des menus, à l’écart des menus des apps, des icônes de droite et de l’encoche
- **Afficher sur**
- **Mode de largeur** : Fixe : tous les morceaux utilisent la largeur définie Adaptative : chaque morceau prend une largeur selon ses paroles, sans dépasser la largeur définie
- **Alignement**

### Affichage des paroles › Barre des menus › Couleur

- **Effet karaoké**
- **Arc-en-ciel** : Les paroles défilent de gauche à droite aux couleurs de l’arc-en-ciel, assombries sur une barre des menus claire ; les couleurs du système reviennent quand le menu est ouvert
- **Couleur du texte**
- **Couleur chantée**

### Affichage des paroles › Barre des menus › Police

- **Police**
- **Graisse**
- **Taille**

### Affichage des paroles › Barre des menus › Largeur

- **Largeur limite**

### Affichage des paroles › Barre des menus › Comportement

- **Commandes au survol**
- **Afficher le titre sans paroles**
- **Garder les paroles en pause** : En pause, reste sur la ligne en cours au lieu de se réduire en icône

### Affichage des paroles › Barre des menus › Panneau

- **Barre inférieure**

### Affichage des paroles › Activités en direct

- **Activités en direct** : Les paroles s’affichent dans la Dynamic Island, ou dans la barre des menus sur les Mac qui n’en ont pas
- **Style**
- **Contenu de la carte**
- **Capsule de la barre des menus**

### Affichage des paroles › Activités en direct › Contenu de la carte

- **Lignes**
- **Seconde ligne**
- **Illustration**
- **Titre et artiste**
- **Paroles**
- **Couleurs de l’illustration**
- **Barre de progression**
- **Temps**

### Affichage des paroles › Activités en direct › Capsule de la barre des menus

- **Gauche**
- **Droite**
- **Largeur**

### Affichage des paroles › Touch Bar

- **Paroles Touch Bar**
- **Par défaut** : L’interrupteur « Paroles Touch Bar » reste inchangé

### Affichage des paroles › Touch Bar › Contenu

- **Seconde ligne**
- **Sans traduction**
- **Sans romanisation**
- **Taille**

### Affichage des paroles › Touch Bar › Disposition

- **Alignement**
- **Control Strip** : Ajoutez, supprimez ou réorganisez les boutons de luminosité, de volume et autres à droite de la Touch Bar dans Réglages Système › Clavier › Réglages de la Touch Bar…
- **Afficher l’illustration**
- **Position de l’illustration**
- **Commandes de lecture** : Précédent, Lecture/Pause et Suivant, plus un bouton de réglages
- **Position des commandes**
- **Afficher le bouton « Plus »** : Touchez-le pour passer à la position de lecture, au calibrage des paroles, Favori, Aléatoire/Répéter et Volume. Les éléments non pris en charge par le lecteur actuel sont masqués
- **Masquer la Control Strip une fois déployé** : Les paroles occupent toute la Touch Bar. Pour accéder à la luminosité, au volume et aux autres boutons système, repliez d’abord les paroles
- **Masquer le bouton Réduire** : Le bouton Réduire n’apparaît plus à gauche des paroles. Réduisez depuis l’extrémité gauche de la page « Plus » ou avec le raccourci

### Affichage des paroles › Touch Bar › Couleur

- **Effet karaoké**
- **Couleur du texte** : Blanc, couleur de l’illustration, couleur personnalisée ou arc-en-ciel
- **Luminosité du texte estompé** : Luminosité des mots non chantés et de la seconde ligne

### Affichage des paroles › Touch Bar › Comportement

- **Développer au début de la lecture** : Affiche les paroles à la reprise après une pause. Changer de morceau pendant la lecture ne les développe pas, et les paroles réduites manuellement le restent
- **Réduire en pause** : Se réduit au bouton de la Control Strip après la durée de pause choisie, et se développe à la reprise
- **Délai avant réduction**
- **Réduire si instrumental ou sans paroles** : Se réduit seulement une fois l’absence de paroles confirmée, et se développe dès que des paroles sont trouvées. Reste affiché pendant la recherche
- **Réduire pendant la saisie** : Se réduit tant que le curseur est dans un champ de texte pour laisser voir les candidats de la méthode de saisie et les suggestions, puis se développe quand vous en sortez. Nécessite l’autorisation « Accessibilité »
- **Réduire dans certaines apps** : Se réduit quand vous passez à l’une de ces apps pour laisser voir sa propre Touch Bar, puis se développe quand vous la quittez

### Affichage des paroles › Fenêtre des paroles

- **Fenêtre des paroles**
- **Paroles web** : Afficher la fenêtre des paroles dans un navigateur web
- **Par défaut**

### Affichage des paroles › Fenêtre des paroles › Contenu

- **Source des statistiques**
- **Romanisation**
- **Traduction**
- **Barre de progression** (taille mini uniquement) : Si désactivée, n’apparaît qu’avec les commandes de lecture au survol

### Affichage des paroles › Fenêtre des paroles › Paroles web

- **Adresse locale**
- **Autoriser l’accès du réseau local** : Les appareils du même réseau peuvent se connecter avec un lien incluant une clé d’accès
- **Autoriser le contrôle à distance** : Contrôlez la lecture et passez à une ligne des paroles depuis d’autres appareils
- **Lien d’accès**
- **Lien de secours (adresse IP)**
- **Réinitialiser la clé d’accès** : Les liens déjà partagés cesseront de fonctionner
- **Port** : Après modification, scannez à nouveau le code QR pour vous reconnecter

### Affichage des paroles › Fenêtre des paroles › Fond

- **Fond** : Fond de la fenêtre des paroles : illustration, uni, dégradé ou dépoli
- **Direction**
- **Spotify Canvas** (taille complète uniquement) : Utilise la vidéo en boucle du morceau sur Spotify comme fond ; uniquement pour les morceaux lus dans Spotify
- **Densité du verre** : Densité du verre dépoli (cinq niveaux)
- **Couleur du bas**

### Affichage des paroles › Fenêtre des paroles › Police

- **Taille** (taille mini uniquement) : Taille maximale des paroles en taille mini
- **Police** : Police des paroles de la fenêtre des paroles (texte, traduction, romanisation)
- **Graisse**
- **Échelle du texte** (taille complète uniquement) : Agrandit ou réduit la taille du texte ajustée à la fenêtre, y compris dans les paroles web
- **Taille romanisation** (taille complète uniquement)
- **Taille traduction** (taille complète uniquement)
- **Police romanisation** (taille complète uniquement)
- **Police traduction** (taille complète uniquement)
- **Graisse romanisation** (taille complète uniquement) : « Comme les paroles » est deux graisses plus fin que les paroles
- **Graisse traduction** (taille complète uniquement) : « Comme les paroles » est une graisse plus fin que les paroles

### Affichage des paroles › Fenêtre des paroles › Disposition

- **Lignes longues** (taille mini uniquement) : Retour à la ligne ou défilement des lignes longues en taille Mini
- **Disposition des paroles** (taille mini uniquement) : Une ligne : ligne actuelle uniquement Deux lignes : ligne actuelle et suivante Multiligne : page de paroles défilante, comme en taille complète
- **Interligne** (taille complète uniquement)
- **Romanisation** (taille complète uniquement)
- **Traduction** (taille complète uniquement)
- **Alignement** (taille complète uniquement) : Alignement des paroles en taille complète ; « Auto » suit les voix du duo
- **Taille des commandes** (taille complète uniquement) : Agrandit les commandes de lecture et les autres boutons, y compris dans les paroles web
- **Taille du titre** (taille complète uniquement) : Agrandit le titre et l’artiste, y compris dans les paroles web

### Affichage des paroles › Fenêtre des paroles › Comportement

- **Commandes au survol** (taille mini uniquement)
- **Estomper au survol** (taille mini uniquement)
- **Clics traversants si estompé** (taille mini uniquement) : Une fois estompé, les clics passent à la fenêtre du dessous. Maintenez ⌥ pour le rendre opaque et interagir
- **Masquer dans les captures** (taille mini uniquement)
- **Masquer en pause** (taille mini uniquement)
- **Masquer sans paroles** (taille mini uniquement)
- **Masquer pendant les pubs** (taille mini uniquement)
- **Masquer en plein écran** (taille mini uniquement)

### Affichage des paroles › Fenêtre des paroles › Couleur

- **Effet karaoké**
- **Couleur du texte** : Couleur du texte de la fenêtre des paroles. « Auto » alterne entre clair et sombre selon la luminosité du fond
- **Personnalisée**
- **Couleur chantée**
- **Surbrillance HDR** (taille complète uniquement) : Éclaircit la partie chantée sur les écrans HDR. Consomme plus d’énergie
- **Couleur romanisation** (taille complète uniquement)
- **Couleur traduction** (taille complète uniquement)

### Affichage des paroles › Fenêtre des paroles › Profondeur

- **Atténuer non chanté** (taille complète uniquement) : À quel point les lignes à venir sont plus sombres que la ligne en cours
- **Atténuer chanté** (taille complète uniquement) : À quel point les lignes déjà chantées sont plus sombres que la ligne en cours
- **Flou** (taille complète uniquement)

### Affichage des paroles › Fenêtre des paroles › En-tête

- **Titre** (taille mini uniquement) : Affiche le titre, l’artiste et l’album en haut, en taille Mini
- **Artiste** (taille mini uniquement)
- **Album** (taille mini uniquement)
- **Illustration** (taille mini uniquement) : Miniature de l’illustration à côté des infos du haut, en taille Mini
- **Temps** (taille mini uniquement) : Affiche le temps écoulé et la durée en haut, en taille Mini
- **Largeur** (taille mini uniquement) : Part de la largeur de la fenêtre occupée par l’en-tête en taille Mini
- **Hauteur** (taille mini uniquement) : Part de la hauteur de la fenêtre occupée par l’en-tête en taille Mini ; le texte et l’illustration suivent

### Affichage des paroles › Fenêtre des paroles › Illustration

- **Illustration animée** (taille complète uniquement) : Sur certains albums seulement ; en pause en mode Économie d’énergie ou avec « Réduire les animations »
- **Source** (taille complète uniquement)
- **Cache des illustrations animées** (taille complète uniquement) : Espace disque des illustrations animées téléchargées ; ce qui est effacé sera retéléchargé au prochain affichage

### Raccourcis clavier

- **Liens profonds** : Ouvrez-les depuis Raccourcis, Raycast, Alfred et d’autres outils similaires. Survolez un raccourci ci-dessus pour copier le lien de cette action
- **Afficher/masquer les paroles flottantes**
- **Afficher/masquer les paroles de l’encoche**
- **Développer l’encoche un instant**
- **Afficher/masquer les paroles de la barre des menus**
- **Développer/réduire les paroles de la Touch Bar**
- **Masquer/rétablir toutes les paroles**
- **Verrouiller/déverrouiller la position**
- **Afficher/masquer la traduction**
- **Afficher/masquer la romanisation**
- **Agrandir les paroles flottantes**
- **Réduire les paroles flottantes**
- **Ouvrir le gestionnaire de paroles**
- **Ouvrir la fenêtre des paroles**
- **Alterner taille Mini/complète**
- **Chercher les paroles**
- **Ouvrir les réglages**
- **Basculer vers le lecteur**
- **Ouvrir/fermer le panneau de la barre des menus**
- **Avancer les paroles**
- **Retarder les paroles**
- **Réinitialiser le décalage**
- **Pas** : Écart par appui
- **Lecture/Pause**
- **Ajouter/retirer des favoris**
- **Morceau précédent**
- **Morceau suivant**
- **Reculer de 10 secondes**
- **Avancer de 10 secondes**
- **Ligne précédente**
- **Ligne suivante**
- **Réécouter la ligne**
- **Copier la ligne actuelle**

### Général › Icône de la barre des menus

- **Icône de la barre des menus**
- **Icône de l’app**
- **Illustration d’album**
- **Taille de l’icône**
- **Animer l’icône**

### Général › Dock

- **Afficher dans le Dock**
- **Afficher la progression sur l’icône**

### Général › Apparence et langue

- **Apparence** : Couleurs des Réglages, de la fenêtre des paroles, du gestionnaire de paroles et du panneau de la barre des menus
- **Langue**

### Général › Démarrage et notifications

- **Ouvrir à la connexion**
- **Lancement silencieux**
- **Notifier au changement de morceau**

### Général › Réseau

- **Proxy**

### Général › Sauvegarde et migration

- **Sauvegarde iCloud**
- **Fichier de réglages** : Contient des identifiants en clair. Exporte les réglages et la bibliothèque de paroles en deux fichiers ; l’importation remplace tous les réglages
- **Effacer tous les réglages** : Efface seulement les réglages de ce Mac ; sauvegardes et fichiers exportés conservés. Action irréversible

### Labo

- **Écrire automatiquement dans les fichiers des morceaux** : Pendant la lecture d’un morceau local, écrit les paroles retenues dans le fichier
- **Écraser les paroles écrites par d’autres apps** : Les paroles existantes sont sauvegardées avant d’être remplacées
- **Sources de paroles personnalisées** : Recherche des paroles avec les scripts que vous ajoutez

### Labo › Sources de paroles personnalisées

- **Rechercher automatiquement les mises à jour** : Vérifie une fois par jour ; si une nouvelle version existe, vous décidez de l’installer ou non

### Mise à jour du logiciel

- **Mise à jour du logiciel**

### Mise à jour du logiciel › Réglages de mise à jour

- **Vérifier automatiquement** : Recherche une nouvelle version une fois par jour
- **Télécharger et installer automatiquement** : Téléchargement en arrière-plan, installation quand vous êtes absent
- **Mises à jour bêta** : Préversions, parfois instables
- **Source des mises à jour**

### À propos › Mises à jour et aide

- **Signaler un problème** : Ouvre un ticket GitHub avec votre version, macOS et lecteur déjà renseignés
- **Obtenir de l’aide** : Posez votre question dans la catégorie Q&A de GitHub Discussions
- **Liste des fonctionnalités** : Toutes les fonctionnalités, où les trouver dans Réglages et leur état par défaut

### À propos

- **Site web**
- **Communauté Discord** : Discutez avec d’autres utilisateurs, posez vos questions ou proposez des idées
- **Groupe Telegram** : Discutez avec d’autres utilisateurs, posez vos questions ou proposez des idées
- **Groupe QQ** : Discutez avec d’autres utilisateurs, posez vos questions ou proposez des idées
- **Avis de copyright**
- **Licences de tiers** : Composants et dictionnaires open source
- **Licence open source** : GPL-3.0

### À propos › Diagnostic et données

- **Exporter le diagnostic** : Journaux, rapports de plantage et état de l’app en un fichier, sans identifiants de compte. Les noms de morceaux et chemins locaux restent : relisez-le avant de le publier
- **Journal d’activité** : Le journal brut du moteur de paroles, pour vos propres diagnostics
- **Dossier de données** : Texte brut. Sans identifiants de compte, apparence ni raccourcis ; pour tout migrer, utilisez « Sauvegarde et migration »
- **Partager des données d’utilisation anonymes** : Aide à améliorer Lyrimuse : version, système, fonctions utilisées, performances et rapports de plantage. Jamais de titres ni de comptes
- **Cache** : Illustrations et recherches récupérables à nouveau

### ListenBrainz

- **Infos du compte**
- **Envoyer les écoutes à ListenBrainz**
- **Écoutes à rattraper**

### ListenBrainz › Statistiques

- **Écoutes récentes**
- **Historique d’écoute** : La progression de la synchronisation s’affiche en haut de la page ; faites un clic droit sur la carte des statistiques pour la recharger

### ListenBrainz › Classements

- **Les plus écoutés**

### ListenBrainz › Empreinte

- **Empreinte d’écoute**
- **Heures d’écoute**
- **Régions des artistes**
- **Ce jour-là**

### ListenBrainz › Règles

- **Règles d’envoi**
- **Mode de correspondance**
- **Titre**
- **Artiste**
- **Moment de l’envoi**
- **Envoyer les morceaux de moins de 30 s**
- **Lecteurs à envoyer**
- **Synchroniser depuis Last.fm**
- **Synchroniser automatiquement**
- **Importer depuis un fichier** : Ajoute les écoutes absentes de ListenBrainz depuis un JSON ou CSV exporté avec un site d’export ; le fichier n’est lu que sur ce Mac

### Last.fm

- **Infos du compte**
- **Scrobbler sur Last.fm**
- **Écoutes à rattraper**

### Last.fm › Statistiques

- **Scrobbles récents**

### Last.fm › Classements

- **Les plus écoutés**

### Last.fm › Empreinte

- **Empreinte d’écoute**
- **Heures d’écoute**
- **Régions des artistes**
- **Ce jour-là**

### Last.fm › Règles

- **Règles de scrobble**
- **Mode de correspondance**
- **Titre**
- **Artiste**
- **Moment du scrobble**
- **Scrobbler les morceaux de moins de 30 s**
- **Lecteurs à scrobbler**
- **Synchroniser depuis ListenBrainz**
- **Synchroniser automatiquement**

### Labo › Push web

- **Infos de connexion**

### Alertes push

- **Canaux** : Les bilans d’écoute partent vers tous les canaux activés. Avec plusieurs canaux, choisissez-les pour chaque bilan sous « Bilans d’écoute » ci-dessous. Cliquez sur une ligne pour la modifier ou envoyer un test ; clic droit pour supprimer
- **Heure d’envoi**
- **Bilans d’écoute**
- **Source des données**
- **Éléments** : Nombre d’artistes, d’albums et de morceaux à afficher dans chaque classement
- **Récap d’écoute hebdomadaire**
- **Bilan d’écoute quotidien**
- **Récap d’écoute mensuel**
- **Récap d’écoute annuel**
- **Historique d’envoi**

### Discord

- **Afficher sur Discord** : Une fois activé, le morceau que vous écoutez apparaît sur votre profil Discord et dans la liste d’amis. Si vos amis ne le voient pas, activez le partage d’activité dans Discord, sous Paramètres utilisateur › Confidentialité des activités
- **Affichage**
- **Après « Écoute »** : Le « ×× » de « Écoute ×× » sur votre profil. Discord sur iOS et le web l’ignore et affiche toujours le lecteur Avec « Titre » ou « Artiste » ici, « Sous votre nom » ne peut pas afficher le lecteur
- **Sous votre nom** : Discord ne peut afficher sous votre nom que la première ligne, la deuxième, ou ce qui suit « Écoute ». Si ni le titre ni l’artiste n’y figurent, cette option est indisponible
- **Badge d’illustration**
- **À la pause**
- **Infos du morceau**
- **Texte d’état**
- **Illustration et progression**
- **Préfixer artiste et album** : Ajoute « par » avant l’artiste et « sur » avant l’album. Pas ajouté quand le titre et l’artiste partagent une ligne
- **Boutons**
- **Bouton personnalisé**
- **« Écouter sur le lecteur »** : Ouvre la page de ce morceau sur le site du lecteur actuel, comme un clic sur le titre. Masqué si aucune page n’existe
- **« Obtenir Lyrimuse »**
- **Confidentialité**
- **Masquer temporairement**
- **Masquer les détails du morceau** : Affiche seulement le lecteur utilisé et la progression. Le titre, l’artiste, l’album, les paroles, les liens et le bouton « Écouter sur le lecteur » ne sont pas envoyés
- **Afficher la barre de progression** : Désactivé, pas de barre de progression ; Discord affiche alors le temps écoulé, qui ne peut pas être désactivé
- **Lecteurs affichés**
