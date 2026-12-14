# Comment Lyrimuse scrobble vers Last.fm et ListenBrainz

*[English](scrobbling.md) · [简体中文](scrobbling.zh-CN.md) · [日本語](scrobbling.ja.md) · [한국어](scrobbling.ko.md) · [Español](scrobbling.es.md) · **Français** · [Deutsch](scrobbling.de.md) · [Italiano](scrobbling.it.md) · [Português (Brasil)](scrobbling.pt-BR.md) · [Tiếng Việt](scrobbling.vi.md) · [Русский](scrobbling.ru.md) · [Українська](scrobbling.uk.md) · [ไทย](scrobbling.th.md) · [Türkçe](scrobbling.tr.md) · [हिन्दी](scrobbling.hi.md)*

Lyrimuse peut envoyer vos écoutes à Last.fm, à ListenBrainz ou aux deux. Les règles du §1 décident si une écoute compte pour l’un ou l’autre, et les deux la reçoivent à partir de la même lecture du lecteur. Chaque service a son propre moment d’envoi, son interrupteur pour les morceaux courts, sa liste de lecteurs et son mode de correspondance. Les §2, §4 et §5 ne concernent que Last.fm ; le §7 concerne ListenBrainz.

## 1. Quand une écoute compte

Une écoute est envoyée dès que **toutes** ces conditions sont réunies :

| Règle | Valeur |
|---|---|
| Écoutée assez longtemps | la moitié du morceau, plafonnée à 240 s, ou 240 s si la durée est inconnue. Chaque service peut attendre plus longtemps : voir §1b |
| Morceau assez long | `≥ 30s` (les morceaux de durée inconnue sont acceptés). Désactivable : voir §1a |
| Pas une publicité | Les coupures publicitaires de Spotify sont détectées et ignorées |

La lecture est échantillonnée toutes les 5 secondes et le temps écoulé est mesuré sur l’horloge réelle : mettre en pause arrête le décompte, et avancer dans le morceau ne le gonfle pas. Si deux échantillons sont espacés de plus de 60 secondes (le Mac s’est mis en veille ou le moteur a redémarré), cet intervalle est écarté au lieu d’être compté.

Ces seuils suivent les [règles de scrobbling de Last.fm](https://www.last.fm/api/scrobbling).

### 1a. Morceaux de moins de 30 secondes

Réglages → Last.fm → *Règles* → **Scrobbler les morceaux de moins de 30 s** (`scrobble_short_tracks`, **désactivé** par défaut). La règle de Last.fm *« The track must be longer than 30 seconds »* (le morceau doit durer plus de 30 secondes) est une règle côté client : le serveur ne rejette pas les morceaux courts et n’a aucun code de refus « trop court ». Tous les scrobblers courants la respectent, et Lyrimuse aussi par défaut. Une fois l’option activée, les morceaux courts comptent dès qu’ils remplissent la règle de la moitié (un morceau de 20 secondes en demande 10). Cet interrupteur ne concerne que Last.fm. ListenBrainz a le sien, **Envoyer les morceaux de moins de 30 s** (§7b), lui aussi désactivé par défaut.

### 1b. Moment du scrobble

Réglages → Last.fm → *Règles* → **Moment du scrobble** (`lastfm_scrobble_point`, **50 %** par défaut). La part d’un morceau qui doit être écoutée avant qu’il soit scrobblé vers Last.fm :

| Réglage | Valeur | Scrobblé quand |
|---|---|---|
| **50 %** (par défaut) | `50` | la règle de Last.fm ci-dessus est remplie : la moitié du morceau, plafonnée à 4 minutes |
| 75 % / 90 % | `75` / `90` | 75 % / 90 % de la durée du morceau ont été écoutés : seul le temps écouté compte, sans plafond de 4 minutes |
| Fin du morceau | `end` | le morceau est lu jusqu’au bout ; avancer dans le morceau ne compte pas |

La règle de Last.fm est un minimum, il n’existe donc aucun réglage sous 50 %. Ce réglage ne concerne que Last.fm : ListenBrainz a son propre **Moment de l’envoi** avec les mêmes quatre choix (§7b), et le relais web envoie toujours au point des 50 %. Un morceau passé avant ce point n’envoie rien à ce service : c’est le réglage qui fait son travail, pas un scrobble perdu. Les morceaux de durée inconnue suivent la règle par défaut.

*Fin du morceau* se juge sur la dernière position de lecture observée au changement de morceau : à moins de 12 secondes de la fin (10 % de la durée pour les morceaux courts), le morceau compte comme lu jusqu’au bout, si bien qu’un fondu enchaîné du lecteur ou une transition sans blanc ne bloque pas le scrobble.

## 2. Ce qui est envoyé à Last.fm

`track.scrobble` écrit l’entrée permanente dans votre historique ; `track.updateNowPlaying` affiche l’indicateur « en cours d’écoute » et n’enregistre rien.

| Champ | `track.scrobble` | `track.updateNowPlaying` |
|---|---|---|
| `artist` | ✅ | ✅ |
| `track` | ✅ | ✅ |
| `timestamp` | ✅ | — |
| `album` | s’il n’est pas vide | s’il n’est pas vide |
| `duration` | si elle est connue | si elle est connue |

Rien d’autre n’arrive à Last.fm. Son API accepte aussi `mbid`, `albumArtist`, `trackNumber`, `chosenByUser`, `streamId` et `context` sur un scrobble ; Lyrimuse n’en envoie aucun.

## 3. Ce qui n’est pas réécrit

En mode *Brut*, sur l’un ou l’autre service, les noms d’artiste, de morceau et d’album sont envoyés exactement comme le lecteur les a indiqués. (*Intelligent* et *Personnalisé* peuvent modifier les noms sur les deux services : voir §4 et §7c.)
Le seul traitement appliqué est le nettoyage des caractères invisibles : les espaces insécables et pleine chasse deviennent des espaces ordinaires, les caractères de largeur nulle et les BOM sont supprimés, les suites d’espaces sont réduites à une seule, et les espaces en début et en fin sont retirés. Sans cela, une espace insécable invisible crée une entité d’artiste distincte sur Last.fm.

Rien de visible n’est modifié : ni la casse, ni le chinois traditionnel ou simplifié, ni les sous-titres entre parenthèses, ni les crédits à plusieurs artistes. `PRINCE` reste `PRINCE`, `無所謂` reste `無所謂`, et `一口 (The Day You Left Me)` garde son sous-titre.

Pourquoi une installation existante reste en *Brut*, et pourquoi *Intelligent* ne retient qu’une entrée déjà présente dans le catalogue (§4) :

- Lyrimuse le faisait autrefois. L’audit d’une vraie bibliothèque d’environ 2 500 morceaux a relevé près de 200 noms d’artiste réécrits, dont `USA for Africa` → `Xtc Planet` et `LBI利比` → `Safehse`. Les scrobbles déjà écrits sur une page d’artiste publique de Last.fm ne peuvent plus être corrigés ensuite : la base de corrections est figée.
- Le guide de scrobbling de Last.fm le dit à deux reprises : *« Do not use the corrections returned by the now playing service as input for the scrobble request, unless they have been explicitly approved by the user. »* (n’utilisez pas les corrections renvoyées par le service « now playing » dans la requête de scrobble, sauf si l’utilisateur les a explicitement approuvées). Son option `autocorrect` est [documentée comme obsolète](https://support.last.fm/t/scrobbles-of-japanese-artists-getting-separated-by-romanization-of-their-name/119906).
- Sur neuf scrobblers open source étudiés (Web Scrobbler, Pano Scrobbler, Navidrome, Maloja, rescrobbled, mpdscribble, mpdas, Koito, multi-scrobbler), aucun ne réécrit par défaut les noms d’artiste à partir d’une recherche externe.

## 4. Mode de correspondance

Cette section concerne Last.fm. ListenBrainz utilise les mêmes modes, la même consultation du catalogue et la même graphie (§7c).
Réglages → Last.fm → *Règles* → **Mode de correspondance** (`lastfm_match_mode` dans `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-features.json`) :

| Mode | Valeur | Effet |
|---|---|---|
| **Intelligent** (par défaut sur une nouvelle installation) | `smart` | Trouve l’entrée de ce morceau dans le catalogue de Last.fm et envoie l’artiste et le titre de cette entrée (voir plus bas) |
| Personnalisé | `custom` | Vous choisissez ce qui peut changer : voir plus bas |
| **Brut** (par défaut sur une installation existante) | `raw` | Exactement ce que le lecteur indique, sans appel réseau |

*Personnalisé* ajoute deux lignes, une par champ :

| Ligne | Option | Effet |
|---|---|---|
| **Titre** | Correspondance | Le titre peut être remplacé par la graphie de l’entrée du catalogue, et ` - Single` / ` - EP` est retiré de l’album (`lastfm_match_track`) |
| | Brut | Le titre est envoyé tel qu’indiqué |
| **Artiste** | Correspondance | L’artiste peut être remplacé par la graphie de l’entrée du catalogue (`lastfm_match_artist`) |
| | Premier seulement | Réduit un crédit commun à son premier artiste (`Khalil Fong & Fiona Sit` → `Khalil Fong`) : simple traitement de chaîne, sans appel réseau (`lastfm_match_first_artist_only`) |
| | Brut | L’artiste est envoyé tel qu’indiqué |

Si *Correspondance* n’est choisi que sur une des deux lignes, **un candidat n’est retenu que si l’autre champ correspond déjà** : sinon on obtiendrait une combinaison qui n’existe pas dans le catalogue, et l’écoute retomberait sur une entrée fantôme avec un seul auditeur : vous.

*Premier seulement* diffère de *Correspondance* : il ne s’applique **que si rien n’a été trouvé**. Une graphie trouvée est déjà l’entrée que Last.fm reconnaît, et la tronquer en ferait une entrée qui n’existe pas : `Hall & Oates / Maneater` (800 000 auditeurs) deviendrait `Hall`. Ainsi, Titre *Brut* avec Artiste *Premier seulement* reproduit octet pour octet l’ancien mode *Premier seulement*, toujours sans appel réseau.

*Brut* reste la valeur par défaut partout où un `lyrimuse-features.json` existe déjà, car tronquer un crédit est irréversible : Fiona Sit disparaît de votre historique. L’option du même nom dans Navidrome (`Lastfm.ScrobbleFirstArtistOnly`) est elle aussi désactivée par défaut.

Le découpage est prudent : `/` est traité à part de `,` et `&`, si bien que `K/DA` et `AC/DC` ne sont pas coupés en `K` et `AC`.

### Mode Intelligent

Ce que le lecteur indique et la façon dont le catalogue de Last.fm nomme le même enregistrement ne sont souvent pas les mêmes caractères, et envoyer tel quel fait atterrir l’écoute sur une entrée « fantôme » : pas de MBID, pas d’album, durée nulle, un seul auditeur : vous. Mesuré sur 《那个女孩》 de David Tao : le lecteur indique `陶喆, 卢广仲 / 那个女孩`, que Last.fm n’a pas du tout ; la version simplifiée `陶喆 / 那个女孩` a 126 auditeurs ; et la vraie entrée du morceau est la version traditionnelle **`陶喆 / 那個女孩`, avec 889 auditeurs, 4 580 écoutes et une durée au catalogue**. L’`autocorrect` de Last.fm n’y change rien : il ne fait pas le lien entre chinois traditionnel et simplifié.

Le mode *Intelligent* recherche donc le morceau avant de l’envoyer :

1. `track.getInfo` tel qu’indiqué. **S’il a un MBID**, rien n’est touché, définitivement. Un MBID est le signe le plus sûr d’une identité réelle au catalogue, et c’est ce qui empêche une collaboration correctement créditée (Hall & Oates) d’être déplacée vers une page solo parce qu’elle a « plus d’auditeurs ».
2. Sinon, les candidats viennent **exactement de trois endroits** : tel qu’indiqué, le premier artiste crédité, et les entrées de cet artiste dont le titre se ramène à la même clé (`artist.getTopTracks`, déjà trié par nombre d’auditeurs).
3. Parmi les candidats que Last.fm a réellement catalogués (un MBID, ou au moins 500 auditeurs, ou une durée au catalogue ; une entrée fantôme n’a aucun des trois), le plus écouté l’emporte, sa durée est vérifiée, et ce sont son artiste et son morceau qui sont envoyés : décidé une fois, gardé pour toujours. Si aucun candidat ne convient, le morceau est envoyé tel qu’indiqué et revérifié au bout de 90 jours.

Il n’utilise volontairement **pas** `track.search` : cette méthode cherche la chaîne littérale, ce qui ne trouve pas l’entrée en chinois traditionnel et n’exclut pas les morceaux homonymes, comme `张泽熙 / 那个女孩`. La normalisation du titre ne gomme que les différences de graphie d’un même enregistrement : traditionnel ou simplifié, variantes de caractères, diacritiques, artistes invités (`(feat. X)`) et mentions de réédition (`(Remastered 2014)`, `(Bonus Track)`). **Les mentions Live, Remix, acoustique et instrumental sont toujours conservées** : ce sont d’autres enregistrements. Le candidat retenu doit aussi passer une vérification de durée (refusé si les deux côtés connaissent une durée et qu’elles diffèrent de plus de 8 secondes).

Mesuré sur 240 morceaux réels : 33 réécrits, 162 envoyés tels quels, 45 indécidables. Exemples :

| Indiqué | Envoyé | Auditeurs |
|---|---|---|
| `周杰倫 / 手写的从前` | `周杰倫 / 手寫的從前` | 100 → 4 515 |
| `Wang Leehom / 奇遇的起点` | `王力宏 / 奇遇的起點` | 1 → 144 |
| `SZA & Phoebe Bridgers / Ghost in the Machine` | `SZA / Ghost in the Machine (feat. Phoebe Bridgers)` | 175 → 856 376 |
| `PRINCE / Walk Don't Walk (2023 Remaster)` | `Prince / Walk Don't Walk` | 231 → 16 178 |

Tout échec de recherche (réseau, limite de débit, réponse mal formée, liste de morceaux injoignable) envoie les tags tels qu’indiqués et ne met rien en cache, pour qu’un simple raté ne devienne jamais une décision définitive. Les décisions sont stockées dans `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-lastfm-catalog.json` avec les éléments qui les ont motivées ; supprimez le fichier pour tout redécider.

Les anciennes clés sont toujours lues mais plus écrites, et migrent sans changer le comportement : `lastfm_scrobble_artist_mode` fait correspondre `smart` → Intelligent, `all` → Brut, et `first` → Personnalisé avec Titre sur Brut et Artiste sur Premier seulement ; l’ancien booléen `lastfm_scrobble_first_artist_only=true` équivaut à `first`.

## 5. Si un scrobble vers Last.fm échoue

Les échecs sont classés, car la bonne réaction diffère. « L’enregistrer », ci-dessous, signifie que l’écoute est écrite dans un journal local, qu’un **rattrapage** (lancé à la main avec **Rattraper**, à côté du nombre d’« écoutes à envoyer » sous vos écoutes récentes) peut envoyer plus tard.

| Ce qui s’est passé | Ce que nous faisons |
|---|---|
| La requête n’a de façon certaine jamais quitté votre Mac (DNS, échec de connexion) | L’enregistrer ; le rattrapage peut l’envoyer |
| Le serveur l’a refusée pour une raison qui garantit qu’elle n’a pas été stockée (identifiants invalides, limite de débit) | L’enregistrer ; le rattrapage peut l’envoyer |
| Envoyée, mais avec un résultat inconnu (délai dépassé, connexion coupée, erreur serveur ambiguë) | L’enregistrer, mais le rattrapage ne la relancera **jamais** automatiquement |
| Le serveur a reçu le morceau et en a rejeté le contenu lui-même | Ne pas l’enregistrer ; afficher la raison réelle donnée par le serveur |

La troisième ligne existe parce qu’un délai dépassé peut vouloir dire que Last.fm a stocké l’écoute et que seul l’accusé de réception s’est perdu. Réessayer créerait un doublon à supprimer à la main, donc un échec ambigu n’est jamais relancé automatiquement.

Le rattrapage ne remonte que sur **13 jours**. Une fois qu’une écoute a été tentée, la voie en temps réel ne l’envoie plus jamais : l’écoute est marquée comme tentée *avant* le départ de la requête, et non après sa réussite, si bien qu’un plantage en pleine requête ne peut pas produire un second envoi.

## 6. Où se fait la fusion

Last.fm reçoit ce que le lecteur a indiqué, donc une bibliothèque qui désigne la même personne à la fois par `Khalil Fong` et `方大同` y affichera deux artistes.

Dans Lyrimuse, le nombre d’écoutes, les classements et les numéros de « Écoute n° N » les fusionnent, grâce au rapprochement traditionnel/simplifié, aux alias de noms romanisés, au retrait du bruit de catalogue (`(Remastered 2014)`, `(feat. …)`, `(Explicit)`) et à une table d’alias par artiste. La fusion se fait en local plutôt qu’avant l’envoi, car une mauvaise fusion locale s’annule par une actualisation, alors qu’un mauvais scrobble est une modification permanente d’une page publique.

## 7. ListenBrainz

Réglages → Plateformes liées → ListenBrainz. Vous vous connectez en collant votre jeton utilisateur ; Lyrimuse le vérifie auprès de ListenBrainz avant de l’enregistrer. Le §1 décide si une écoute compte. Les réglages ci-dessous ne concernent que ListenBrainz : les modifier ne change rien pour Last.fm.

### 7a. Ce qui est envoyé

Une écoute terminée est envoyée comme écoute `single` avec son heure `listened_at`. `playing_now` affiche la ligne « en cours d’écoute » sur votre profil et n’enregistre rien.

| Champ | Quand |
|---|---|
| `artist_name`, `track_name` | toujours |
| `release_name` | quand le lecteur a indiqué un album, ou qu’un album a été trouvé dans le catalogue Apple Music |
| `duration_ms` | quand elle est connue |
| `media_player`, `submission_client`, `submission_client_version`, `source` | toujours ; `source` vaut `mac`, ou `iphone` pour les écoutes copiées depuis votre iPhone |
| `isrc` | quand le lecteur a indiqué l’ISRC ou qu’il a été vérifié |
| `recording_mbid` | quand cet ISRC correspond à un seul enregistrement MusicBrainz, ou quand *Intelligent* / *Personnalisé* trouve l’enregistrement (§7c) |
| `artist_mbids`, `release_mbid` | quand *Intelligent* / *Personnalisé* les trouve (§7c) |
| `spotify_id`, `origin_url`, `music_service` | seulement quand cette écoute a eu lieu sur Spotify, dans l’app ou le lecteur web |
| `lyrics`, `lyrics_tr`, `lyrics_roma`, `lyrics_yrc` | s’ils sont en cache : les paroles, la traduction, la romanisation et le minutage mot à mot. Une écoute ne peut pas dépasser 10 Ko, ils sont donc retirés en partant de la fin de cette liste jusqu’à ce qu’elle tienne |
| `cover_url`, `accent_color`, liens vers le morceau (`apple_music_url`, `spotify_url`, etc.), `cover_source`, `lyrics_source` | quand ils sont connus. La pochette d’une source de paroles personnalisée n’est jamais envoyée, et le nom d’une source personnalisée est envoyé seulement comme `plugin` |
| `progress_ms`, `progress_ts`, `playback_rate` | la position de lecture, pour les barres de progression en direct |

### 7b. Règles

Tout se trouve sur la page ListenBrainz : le premier interrupteur en haut, sous le compte, le reste sous *Règles*. Les clés sont dans `lyrimuse-features.json`.

| Réglage | Clé | Par défaut | Effet |
|---|---|---|---|
| **Envoyer les écoutes à ListenBrainz** | `listenbrainz_submit` | activé | Désactivé : rien n’est envoyé, pas même « en cours d’écoute », et la file de renvoi attend. Chaque écoute qui atteint le moment d’envoi est notée dans le journal local ; envoyez-les à tout moment avec **Rattraper les écoutes locales** (§7e), même interrupteur désactivé |
| **Moment de l’envoi** | `listenbrainz_scrobble_point` | 50 % | 50 % / 75 % / 90 % / Fin du morceau, jugé comme au §1b |
| **Envoyer les morceaux de moins de 30 s** | `listenbrainz_short_tracks` | désactivé | comme au §1a |
| **Lecteurs à envoyer** | `listenbrainz_excluded_bundles` | tous | Un lecteur désactivé ici n’envoie rien à ListenBrainz. Distinct de *Lecteurs à scrobbler* côté Last.fm |
| **Mode de correspondance** | `listenbrainz_write_mode` | Intelligent | voir §7c |

Sans jeton, les écoutes sont notées dans le journal local comme lorsque l’envoi est suspendu.

### 7c. Mode de correspondance

| Mode | Valeur | Effet |
|---|---|---|
| **Intelligent** (par défaut) | `smart` | Artiste, titre et album avec la même graphie que l’*Intelligent* de Last.fm (§4) : l’artiste et le titre de l’entrée du catalogue Last.fm, ` - Single` / ` - EP` retiré de l’album ; la consultation a lieu même sans Last.fm connecté. L’enregistrement que ListenBrainz trouve pour les tags d’origine ajoute `recording_mbid` et `artist_mbids`, plus `release_mbid` si le nom de l’album correspond ; si l’artiste ou le titre a changé, seulement si l’enregistrement correspond aussi à la nouvelle graphie || Personnalisé | `custom` | *Titre* et *Artiste* réglés séparément, avec les mêmes choix et résultats que le *Personnalisé* de Last.fm (§4) ; identifiants MusicBrainz ajoutés comme en Intelligent || Brut | `raw` | Exactement ce que le lecteur indique, sans recherche |

La recherche passe par le `GET /1/metadata/lookup/` de ListenBrainz, avec votre jeton et 3 secondes au plus. Les résultats sont mis en cache 7 jours, ou 1 jour si rien n’a été trouvé. Un délai dépassé, une erreur, aucun résultat ou un résultat dont l’artiste et le titre diffèrent tous deux des tags : l’écoute part telle quelle. Si l’ISRC désigne déjà un autre enregistrement, l’ISRC l’emporte. Le mode s’applique au moment de l’envoi, donc les écoutes en file et le rattrapage utilisent le mode choisi à cet instant. Les écoutes déjà envoyées ne sont jamais modifiées. Intelligent est aussi le mode par défaut sur les installations existantes.

### 7d. Si un envoi échoue

| Ce qui s’est passé | Ce que nous faisons |
|---|---|
| Le morceau est encore en lecture | Nouvel essai après 15 s, 30 s et 1 min, puis toutes les 2 min |
| Le morceau est terminé | L’écoute rejoint une file de renvoi (`lyrimuse-lb-retry.json`), renvoyée dans l’ordre toutes les 5 minutes |
| La file dépasse 1 000 écoutes | Les plus anciennes passent dans une archive (`lyrimuse-lb-unsent.jsonl`) et reviennent, 200 à la fois, quand la file est vide |
| ListenBrainz a refusé le contenu (400 / 413) | Pas de nouvel essai ; le contenu d’origine reste dans l’archive |
| Jeton refusé (401 / 403) | Les écoutes attendent dans la file, une notification s’affiche et la ligne ListenBrainz de la barre latérale passe au rouge. Un nouveau jeton relance l’envoi |
| Trop de requêtes (429) | Tous les envois respectent une pause commune : 30 s, puis 1, 2, 4 et 8 minutes |

Renvoyer est sans risque, car ListenBrainz ne garde qu’une écoute par utilisateur, horodatage et titre : si une écoute est bien arrivée et que seule la réponse s’est perdue, le renvoi n’en crée pas une seconde. La ligne de la barre latérale passe à l’orange quand l’écoute la plus ancienne de la file attend depuis 30 minutes.

### 7e. Rattraper les écoutes locales

**Rattraper les écoutes locales** (en haut de la page, sous le compte) envoie les écoutes du journal local que ListenBrainz n’a pas encore : celles d’une période où l’envoi était suspendu ou sans jeton, et celles notées parce que Last.fm n’était pas connecté ou qu’un scrobble a échoué. Il ignore les morceaux de test, les morceaux de moins de 30 secondes (sauf si *Envoyer les morceaux de moins de 30 s* est activé), les écoutes des lecteurs désactivés dans *Lecteurs à envoyer* et celles qui sont encore dans la file de renvoi ou l’archive. Avant l’envoi, il lit vos écoutes publiques sur la même période ; une écoute à la même seconde, ou à moins de 10 secondes avec le même titre ou le même artiste, est considérée comme déjà présente. Le reste part en écoutes `import`, jusqu’à 1 000 par requête. La pastille sous le compte indique combien d’écoutes attendent ; un clic les liste avec leurs dates (heure, artiste, titre, lecteur), et vous pouvez retirer celles à ne pas envoyer (elles sont seulement ignorées pour ListenBrainz). Rien n’est envoyé avant que vous cliquiez sur **Rattraper**, à côté.

**Importer depuis un fichier** (dans la carte *Règles*) fait de même avec un historique Last.fm que vous avez exporté vous-même : choisissez un fichier JSON ou CSV exporté avec lastfm.ghan.nl ou lastfmstats.com (l’export de données de Last.fm lui-même n’est pas pris en charge). Le fichier n’est lu que sur votre Mac. Lyrimuse lit vos écoutes publiques sur la période couverte par le fichier et considère comme déjà présentes celles qui répondent à la même règle que ci-dessus ; la ligne indique ensuite combien d’écoutes ne sont pas sur ListenBrainz et sur quelle période, et vous pouvez les lister. Rien n’est envoyé avant que vous cliquiez sur **Rattraper** : elles partent comme écoutes `import`, jusqu’à 1 000 par requête ; vous pouvez arrêter et reprendre plus tard, et une écoute déjà envoyée ne l’est pas une seconde fois. Tant que l’import Last.fm est activé pour votre compte sur le site de ListenBrainz, la ligne reste désactivée, car ces écoutes seraient enregistrées deux fois.

### 7f. Supprimer une écoute

Sur la page ListenBrainz, faites un clic droit sur une écoute récente et choisissez **Supprimer cette écoute…**. Lyrimuse envoie `POST /1/delete-listen` avec l’heure de l’écoute et son `recording_msid`, en utilisant votre jeton. ListenBrainz la supprime à l’heure pile suivante ; Lyrimuse la retire tout de suite de ses propres comptes. Last.fm n’a pas d’API publique pour supprimer un scrobble, sa page n’a donc pas cette option.

### 7g. Venir de Last.fm

ListenBrainz démarre vide : il n’a que ce qu’on lui envoie après la connexion. Si vous n’utilisiez que Last.fm jusqu’ici :

1. Connectez ListenBrainz. Ensuite, chaque écoute part vers les deux services.
2. Exportez votre historique Last.fm avec lastfm.ghan.nl ou lastfmstats.com en JSON ou CSV. **Ouvrir la page d’export…**, dans la ligne *Importer depuis un fichier*, propose les deux ; ce sont des outils tiers créés par des particuliers. Sur lastfmstats.com, attendez la fin du chargement de la page avant de télécharger, sinon le fichier sera incomplet.
3. Choisissez le fichier dans **Importer depuis un fichier** et cliquez sur **Rattraper** (§7e). Les écoutes déjà sur ListenBrainz sont ignorées.

Tant que Last.fm est connecté et que rien n’a été importé, *Suggestions* sur la page ListenBrainz rappelle ces étapes ; masquez la suggestion à cet endroit quand vous n’en avez plus besoin.

Si ListenBrainz compte 200 écoutes ou moins, le même menu propose aussi **Importer sur le site ListenBrainz…** : l’importateur Last.fm de ListenBrainz lui-même, sans fichier. L’importateur ajoute en continu chaque nouveau scrobble Last.fm, si bien que chaque écoute serait enregistrée deux fois ; *Suggestions* vous guide donc en cinq étapes : suspendre l’envoi à ListenBrainz (les écoutes restent sur ce Mac), connecter Last.fm sur le site en laissant « Start import from » vide, attendre l’affichage de « Synced » (la ligne montre la progression), déconnecter Last.fm sur le site, puis reprendre l’envoi et rattraper (§7e). Si le site importe depuis Last.fm alors que Lyrimuse envoie encore, l’avertissement de doublons propose **Suspendre l’envoi à ListenBrainz**.

Avec les deux comptes connectés, **Synchroniser depuis Last.fm**, dans la carte *Règles*, ajoute les écoutes des 30 derniers jours présentes uniquement sur Last.fm, selon la même règle qu’au §7e ; pour les plus anciennes, utilisez Importer depuis un fichier. Elle lit vos scrobbles Last.fm et demande donc Last.fm Pro ; sans Pro, la ligne renvoie vers Importer depuis un fichier. **Synchroniser automatiquement** la lance une fois par heure, uniquement pour les écoutes postérieures à l’activation.

Lyrimuse lit votre historique complet via un export ListenBrainz : la première fois, puis de nouveau (au plus une fois par jour) quand ListenBrainz a beaucoup d’écoutes que Lyrimuse n’a pas vues, par exemple après un import. ListenBrainz vous envoie un e-mail à chaque export terminé ; vous n’avez rien à faire. Pendant ce temps, l’en-tête affiche « Exportation de l’historique d’écoute ».

## 8. Questions fréquentes

**Puis-je utiliser Lyrimuse sans scrobbler ?**
Oui, c’est le comportement par défaut : rien n’est scrobblé tant que vous n’avez pas connecté Last.fm ou ListenBrainz dans les Réglages. La recherche des paroles et des illustrations est indépendante : elle envoie le nom de l’artiste et du morceau aux sources de paroles publiques (Netease, QQ, Kugou, LRCLIB, AMLL), qu’un compte soit connecté ou non. Ces sources peuvent être restreintes ou désactivées dans les Réglages.

**Pourquoi le même artiste apparaît-il deux fois sur mon profil Last.fm ?**
Votre lecteur a indiqué deux noms différents, et les deux ont été envoyés tels quels. Lyrimuse les fusionne dans ses propres statistiques ; pour les fusionner sur Last.fm, il faut y modifier les scrobbles.

**Les noms peuvent-ils être nettoyés avant l’envoi ?**
Oui, d’après un catalogue, pas avec vos propres règles. Sur Last.fm, *Intelligent* (par défaut sur une nouvelle installation) envoie l’artiste et le titre tels que le catalogue de Last.fm les écrit pour ce morceau, et *Personnalisé* vous laisse choisir le titre, l’artiste ou seulement le premier artiste crédité (§4). Une installation existante reste en *Brut* ; cela se change dans Réglages → Last.fm → *Règles* → **Mode de correspondance**. ListenBrainz a les mêmes modes et envoie la même graphie (§7c). Il n’y a pas de table de règles de remplacement personnelles.

**Et les écoutes de mon iPhone ?**
Lyrimuse ne les envoie jamais à Last.fm ; elles y arrivent par le scrobbling propre à Apple. Lyrimuse les relit pour qu’elles figurent dans ses statistiques à côté des écoutes sur Mac. Avec ListenBrainz connecté, il les copie aussi dans ListenBrainz, avec `source` à `iphone`. Les deux demandent Last.fm Pro, car elles relisent vos scrobbles sur Last.fm ; sans Pro, les écoutes de l’iPhone restent uniquement sur Last.fm.

**Peut-on fusionner des artistes sur Last.fm sans réécrire les noms ?**
Pas via l’API. Le paramètre `mbid` de Last.fm identifie un *morceau*, pas un artiste : aucun champ ne permet de dire « ces deux noms sont la même personne » en gardant les deux noms intacts.

**Le journal d’écoute local fait-il doublon avec mes scrobbles ?**
Non. Il n’enregistre une écoute que si Last.fm n’est pas connecté ou qu’un scrobble a échoué, ou si ListenBrainz est suspendu ou non connecté au moment où l’écoute atteint son moment d’envoi. Ces lignes restent sur votre Mac jusqu’à ce que vous cliquiez sur Rattraper. Avec les deux services connectés et fonctionnels, il reste vide.

---

*Implémentation : [`lyrimuse-engine/lastfm.go`](../lyrimuse-engine/lastfm.go)
(`resolveScrobbleArtist`, `scrobble`, `updateNowPlaying`),
[`lyrimuse-engine/poller.go`](../lyrimuse-engine/poller.go)
(`listenThreshold`, `recordFailedMirror`),
[`lyrimuse-engine/lb.go`](../lyrimuse-engine/lb.go) (`lbMetaWith`, `submit`),
[`lyrimuse-engine/lbwritemode.go`](../lyrimuse-engine/lbwritemode.go) (`applyLBWriteMode`),
[`lyrimuse-engine/lbpending.go`](../lyrimuse-engine/lbpending.go) (`settleLBPending`),
[`lyrimuse-engine/lbretry.go`](../lyrimuse-engine/lbretry.go),
[`lyrimuse-engine/lbbackfill.go`](../lyrimuse-engine/lbbackfill.go).*
