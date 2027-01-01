<!-- Generado por scripts/gen-feature-list.py a partir de shared/feature-list.json y shared/settings-catalog.json; para cambiar la lista, edita esos archivos. -->

# Lista de funciones de Lyrimuse

[English](feature-list.md) · [简体中文](feature-list.zh-CN.md) · [繁體中文](feature-list.zh-Hant.md) · [日本語](feature-list.ja.md) · [한국어](feature-list.ko.md) · Español · [Français](feature-list.fr.md) · [Deutsch](feature-list.de.md) · [Italiano](feature-list.it.md) · [Português (Brasil)](feature-list.pt-BR.md) · [Tiếng Việt](feature-list.vi.md) · [Русский](feature-list.ru.md) · [Українська](feature-list.uk.md) · [ไทย](feature-list.th.md) · [Türkçe](feature-list.tr.md) · [हिन्दी](feature-list.hi.md)

Lyrimuse es una app de código abierto (GPL-3.0) para Mac con letra sincronizada palabra por palabra, para macOS 14 o posterior en Apple Silicon e Intel. Muestra la letra de Apple Music, Spotify, QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, LX Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana, Serato DJ, IINA, Any Listen, VLC, y de YouTube Music o Spotify Web en el navegador: como letra flotante en el escritorio, en el notch, en la barra de menús, en la Touch Bar o en la ventana de letra, con traducción y romanización (pinyin, jyutping cantonés, Tâi-lô del min nan, romaji japonés, romanización coreana). Hace scrobble en Last.fm y ListenBrainz, y puede mostrar en Discord lo que escuchas. La interfaz está en chino simplificado, chino tradicional, inglés, japonés, coreano, español, francés, alemán, italiano, portugués de Brasil, vietnamita, ruso, ucraniano, tailandés, turco e hindi.

Esta lista recoge cada función de Lyrimuse: qué hace, dónde está en Ajustes y si viene activada o desactivada al instalarla; al final aparecen todos los ajustes de la ventana Ajustes. Se mantiene junto con el código y se actualiza cada vez que cambian las funciones.

## Contenido

- [Desactivadas hasta que las actives](#section-off-by-default)
- [Búsqueda de letras](#section-lyrics)
- [Traducción, romanización y procesado de la letra](#section-text)
- [Dónde aparece la letra y su aspecto](#section-display)
- [Reproductores y controles](#section-players)
- [Historial de escucha, Last.fm y compartir](#section-listening)
- [Uso diario](#section-general)
- [Todos los ajustes](#section-all-settings)

<a id="section-off-by-default"></a>

## Desactivadas hasta que las actives

Estas funciones siguen desactivadas después de instalar. Actívalas primero en Ajustes (algunas también necesitan una cuenta o un permiso):

| Función | Dónde activarla |
|---|---|
| [Letra oficial de Apple Music](#feature-apple-music-lyrics) | Ajustes › Letra › Fuente › Fuentes de letras |
| [Usar la letra que tu reproductor ya guardó](#feature-player-local-lyrics) | Ajustes › Reproductor › Permisos y servicios › Acceso total al disco |
| [Preferir la letra del archivo de la canción](#feature-prefer-local-file-lyrics) | Ajustes › Letra › Fuente › Preferir la letra del archivo de la canción |
| [Escribir la letra en los archivos de canciones](#feature-lyrics-writeback) | Ajustes › Laboratorio › Escribir automáticamente en los archivos de canciones |
| [Bloquear letra elegida a mano](#feature-lock-hand-picked) | Ajustes › Letra › Fuente › Bloquear letra elegida a mano |
| [Traducir si no hay traducción](#feature-machine-translation) | Ajustes › Letra › Idioma › Traducir si no hay traducción |
| [Dividir líneas largas, unir líneas cortas](#feature-split-join-lines) | Ajustes › Letra › Tiempos y cortes › Dividir líneas largas |
| [Transcripciones que siguen el audio cuando un episodio de Spotify lleva anuncios](#feature-transcript-follows-audio) | Ajustes › Letra › Tiempos y cortes › Transcripciones de podcasts |
| [Ajustar la letra escuchando](#feature-lyrics-align-by-listening) | Ajustes › Letra › Tiempos y cortes › Letras de canciones |
| [Letra del notch](#feature-notch-lyrics) | Ajustes › Mostrar letra › Notch › Letra en el notch |
| [Actividades en directo](#feature-live-activities) | Ajustes › Mostrar letra › Actividades en directo › Actividades en directo |
| [Letra en la barra de menús](#feature-menu-bar-lyrics) | Ajustes › Mostrar letra › Barra de menús › Letra en la barra de menús |
| [Letra en la Touch Bar](#feature-touch-bar-lyrics) | Ajustes › Mostrar letra › Touch Bar › Letra en la Touch Bar |
| [La Touch Bar se aparta al escribir](#feature-touch-bar-collapse-while-typing) | Ajustes › Mostrar letra › Touch Bar › Comportamiento › Contraer al escribir |
| [La Touch Bar se aparta en las apps elegidas](#feature-touch-bar-collapse-in-apps) | Ajustes › Mostrar letra › Touch Bar › Comportamiento › Contraer en las apps elegidas |
| [Resaltado HDR en la ventana de letra](#feature-lyrics-window-hdr) | Ajustes › Mostrar letra › Ventana de letra › Color › Resaltado HDR |
| [Ocultar la ventana mini en pausa o pantalla completa](#feature-mini-window-auto-hide) | Ajustes › Mostrar letra › Ventana de letra › Comportamiento › Ocultar en pausa |
| [Fondo de Spotify Canvas](#feature-spotify-canvas) | Ajustes › Mostrar letra › Ventana de letra › Fondo › Spotify Canvas |
| [Transición de líneas](#feature-line-transition) | Ajustes › Mostrar letra › Letra flotante › Diseño › Transición de líneas |
| [Dos líneas alternas](#feature-alternate-next-line) | Ajustes › Mostrar letra › Letra flotante › Contenido › Disposición de la línea siguiente |
| [Atenuar al pasar el puntero](#feature-fade-on-hover) | Ajustes › Mostrar letra › Letra flotante › Comportamiento › Atenuar al pasar el puntero |
| [Bloquear posición, mantener pulsado para arrastrar](#feature-lock-position) | Ajustes › Mostrar letra › Letra flotante › Comportamiento › Bloquear posición |
| [Ocultar en capturas, grabaciones y pantalla compartida](#feature-hide-in-screenshots) | Ajustes › Mostrar letra › Letra flotante › Comportamiento › Ocultar en capturas |
| [Ocultar o contraer en pausa](#feature-hide-when-paused) | Ajustes › Mostrar letra › Letra flotante › Comportamiento › Ocultar en pausa |
| [Ocultar o contraer en instrumentales y sin letra](#feature-hide-when-no-lyrics) | Ajustes › Mostrar letra › Letra flotante › Comportamiento › Ocultar si no hay letra |
| [Título de la canción cuando no hay letra](#feature-title-when-no-lyrics) | Ajustes › Mostrar letra › Letra flotante › Comportamiento › Mostrar título si no hay letra |
| [Ocultar o contraer durante anuncios](#feature-hide-during-ads) | Ajustes › Mostrar letra › Letra flotante › Comportamiento › Ocultar durante anuncios |
| [Ocultar el notch en pantalla completa](#feature-hide-in-full-screen) | Ajustes › Mostrar letra › Notch › Comportamiento › Ocultar en pantalla completa |
| [Notch en la pantalla bloqueada](#feature-notch-show-on-lock-screen) | Ajustes › Mostrar letra › Notch › Comportamiento › Mostrar en pantalla bloqueada |
| [Ocultar la letra flotante en pantalla completa](#feature-overlay-hide-in-full-screen) | Ajustes › Mostrar letra › Letra flotante › Comportamiento › Ocultar en pantalla completa |
| [Atenuar la fila de letra del notch al pasar el puntero](#feature-notch-lyric-row-fade) | Ajustes › Mostrar letra › Notch › Fila de letra › Atenuar al pasar el puntero |
| [Onda de audio que sigue la música](#feature-notch-wave-follows-music) | Ajustes › Mostrar letra › Notch › Izquierda › Seguir la música |
| [Letra web: teléfono o tableta como segunda pantalla, o fuente de navegador de OBS](#feature-web-lyrics) | Ajustes › Mostrar letra › Ventana de letra › Letra web |
| [YouTube Music y Spotify Web en el navegador](#feature-web-players) | Ajustes › Reproductor › Web |
| [Omitir anuncios de YouTube Music automáticamente](#feature-skip-youtube-ads) | Ajustes › Reproductor › Web › Omitir anuncios de YouTube Music |
| [Abrir y salir junto con el reproductor](#feature-player-linkage) | Ajustes › Reproductor › Abrir y salir › Abrir reproductores al iniciar |
| [Scrobble y perfil de escucha en Last.fm](#feature-lastfm) | Ajustes › Last.fm › Información de la cuenta |
| [Sincronizar con ListenBrainz](#feature-listenbrainz) | Ajustes › ListenBrainz › Información de la cuenta |
| [Mostrar en Discord lo que escuchas](#feature-discord) | Ajustes › Discord › Mostrar en Discord |
| [Página web «Escuchando» para compartir](#feature-now-playing-page) | Ajustes › Laboratorio › Push web › Datos de conexión |
| [Resúmenes de escucha diarios, semanales, mensuales y anuales](#feature-digests) | Ajustes › Avisos push › Canales |
| [Progreso de reproducción en el icono del Dock](#feature-dock-progress) | Ajustes › General › Dock › Mostrar progreso en el icono |
| [Inicio silencioso](#feature-silent-launch) | Ajustes › General › Inicio y notificaciones › Inicio silencioso |
| [Notificar al cambiar de canción](#feature-song-notifications) | Ajustes › General › Inicio y notificaciones › Notificar al cambiar de canción |
| [Actualizaciones beta](#feature-beta-updates) | Ajustes › Actualización de software › Ajustes de actualización › Actualizaciones beta |

<a id="section-lyrics"></a>

## Búsqueda de letras

<a id="feature-lyric-sources"></a>

### Dieciocho fuentes de letras con búsqueda automática

NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz, Better Lyrics, Unison y Apple Music. Cada fuente se puede desactivar, reordenar o probar para ver si está accesible ahora mismo.

- Activada por omisión
- Ajustes: Letra › Fuente › Fuentes de letras

<a id="feature-network-proxy"></a>

### Reintentar fuentes extranjeras a través de un proxy

Si una fuente de letras extranjera falla por conexión directa, Lyrimuse reintenta a través del proxy del sistema o de un proxy local como Clash. También puedes indicar un servidor proxy o no usar proxy. Las fuentes de letras de China continental siempre se conectan directamente.

- Activada por omisión
- Ajustes: General › Red › Proxy

<a id="feature-apple-music-lyrics"></a>

### Letra oficial de Apple Music

Conecta tu cuenta de Apple Music en «Fuentes de letras» para usar la letra oficial de Apple Music, en la mayoría de las canciones sincronizada palabra por palabra. Requiere una suscripción a Apple Music.

- Desactivada por omisión
- Ajustes: Letra › Fuente › Fuentes de letras

<a id="feature-matching"></a>

### Coincidencia inteligente

Por defecto, los resultados de cada fuente se puntúan por título, artista, duración y versión (en directo, instrumental, etc.) y se elige el que mejor encaja con la canción que suena. También puedes cambiar a «Orden de prioridad»: sin puntuar, se usa la primera fuente de tu orden que tenga letra.

- Ajustes: Letra › Fuente › Algoritmo de coincidencia

<a id="feature-auto-upgrade"></a>

### Volver a elegir la letra si mejora la coincidencia

Cuando una nueva versión mejora el algoritmo de coincidencia o las reglas de puntuación, la letra que ya tienes se vuelve a evaluar en segundo plano y se reemplaza si hay una versión más adecuada. Si lo desactivas, la letra elegida ya no cambia automáticamente.

- Activada por omisión
- Ajustes: Letra › Fuente › Volver a elegir tras actualizar el algoritmo

<a id="feature-prefetch"></a>

### Letra de las siguientes canciones por adelantado

Lee la cola de reproducción del reproductor y obtiene por adelantado la letra de las próximas canciones; si no puede leer la cola, prioriza el resto del álbum. QQ Music, NetEase Cloud Music, Kugou, Kuwo, Soda Music y VOX necesitan «Acceso total al disco» para leer la cola.

- Activada por omisión
- Ajustes: Letra › Fuente › Preparar próximas canciones
- Ajustes: Reproductor › Permisos y servicios › Acceso total al disco

<a id="feature-player-local-lyrics"></a>

### Usar la letra que tu reproductor ya guardó

La letra que Apple Music, Spotify, Kugou, Kuwo, Bodian Music, KKBOX, Amazon Music, LX Music y Any Listen ya guardaron en este Mac se usa directamente: es la misma versión que muestra el reproductor, y llega antes (en Apple Music y Spotify, solo en canciones cuya letra ya mostró el reproductor). QQ Music lee la letra palabra por palabra de la caché local del cliente de QQ. En NetEase Cloud Music, la canción se reconoce por la biblioteca local del reproductor, así que se toma esa misma versión sin buscar. Con Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, MyGo Music, Audirvana, Serato DJ, IINA y VLC, y cuando Apple Music reproduce un archivo local de su biblioteca o LX Music, Any Listen o Spotube una canción de su lista local, se usa la letra incrustada en el archivo o un .lrc del mismo nombre. QQ Music, Kuwo, NetEase Cloud Music y Kugou necesitan que actives «Acceso total al disco» para Lyrimuse en Ajustes del Sistema; sin él, la letra se sigue buscando en internet.

- Desactivada por omisión
- Ajustes: Reproductor › Permisos y servicios › Acceso total al disco

<a id="feature-prefer-local-file-lyrics"></a>

### Preferir la letra del archivo de la canción

Al reproducir un archivo de música de este Mac, se usa primero su .lrc del mismo nombre o la letra incrustada, sin compararla con la de internet. Funciona con cualquier reproductor, siempre que lo que suena sea un archivo local. Si esa letra no encaja con esta versión (por ejemplo, la duración no coincide), se busca en internet como siempre.

- Desactivada por omisión
- Ajustes: Letra › Fuente › Preferir la letra del archivo de la canción

<a id="feature-lyrics-writeback"></a>

### Escribir la letra en los archivos de canciones

Mientras suena un archivo local MP3, M4A, FLAC, OGG, Opus, WAV o AIFF, el menú ⋯ del Gestor de letras puede escribir la letra de la canción en el archivo para que otros reproductores también la muestren. El archivo solo se reemplaza después de escribir y comprobar una copia, así que no molesta al reproductor que lo está leyendo. En las pistas de Apple Music se escribe solo el texto, sin marcas de tiempo. Con la opción de Laboratorio activada, la letra se escribe sola en cuanto queda fijada. La que hayan escrito otras apps no se toca, salvo que actives también sobrescribirla, y entonces se guarda una copia antes.

- Desactivada por omisión
- Ajustes: Laboratorio › Escribir automáticamente en los archivos de canciones
- Ajustes: Laboratorio › Sobrescribir la letra escrita por otras apps

<a id="feature-custom-lyric-sources"></a>

### Fuentes de letras personalizadas

En «Fuentes de letras personalizadas», dentro de Laboratorio, puedes añadir scripts JavaScript como fuentes de letras, desde un archivo local o pegando una URL https, que se consultan junto a las integradas. Cada script se ejecuta en su propio proceso restringido y solo puede conectarse a los hosts que declara; esos hosts y los ID de canciones que pide recibir se muestran antes de añadirlo, y solo se usa cuando lo confirmas. Además de las letras, un script puede proporcionar un enlace a la página de la canción, una portada y la grafía habitual del nombre del artista. Las fuentes activadas se pueden colocar en cualquier posición de «Orden de prioridad», y una fuente que ofrece sus propias letras puede marcarse como «Fuente independiente» en su panel de detalles (desactivada por defecto) para que ella y las demás fuentes puedan confirmarse entre sí. Un script puede incluir ajustes, cuyas credenciales se guardan en Llavero y no se entregan al script, y puede leer los archivos de letras .lrc, .ttml y .txt de una carpeta que elijas. En las fuentes con URL de actualización, las actualizaciones se buscan automáticamente como máximo una vez al día (se puede desactivar); una versión nueva solo se anuncia y tú decides si actualizar, y un script firmado solo acepta actualizaciones firmadas con la misma clave. Una fuente que falla repetidamente o usa demasiada memoria se desactiva automáticamente y se indica el motivo. Puedes añadir todos los que quieras y tener activados hasta 10 a la vez; cada uno se puede desactivar o eliminar en cualquier momento.

- Ajustes: Laboratorio › Fuentes de letras personalizadas
- Ajustes: Laboratorio › Fuentes de letras personalizadas › Buscar actualizaciones automáticamente

<a id="feature-lock-hand-picked"></a>

### Bloquear letra elegida a mano

Si está activado, la letra que eliges a mano en los resultados de búsqueda queda bloqueada: ni la coincidencia automática ni una nueva búsqueda de coincidencias la reemplazan.

- Desactivada por omisión
- Ajustes: Letra › Fuente › Bloquear letra elegida a mano

<a id="feature-lyrics-manager"></a>

### Gestor de letras

Explora, edita, elimina o vuelve a buscar la letra de cualquier canción, elimina varias a la vez y borra de una vez las entradas vacías que dejan los anuncios y pódcasts. Ajusta el desfase de una sola canción si sus tiempos no cuadran. Reintenta de una vez todas las canciones sin letra o vuelve a buscar coincidencias para toda la biblioteca de letras con las reglas actuales (con pausa ajustable entre canciones); la letra editada a mano no se toca. Consulta la decisión de selección de cada canción, con los candidatos y la puntuación de cada fuente. Guardar cambios, volver a buscar automáticamente, adoptar un resultado de búsqueda y cambios similares se pueden deshacer. «Poco fiable» en la barra lateral reúne las coincidencias automáticas con la puntuación más baja para revisarlas una a una.

- Ajustes: Letra › Biblioteca de letras › Biblioteca de letras
- Ajustes: Letra › Biblioteca de letras › Buscar letras que faltan
- Ajustes: Letra › Biblioteca de letras › Volver a buscar en toda la biblioteca
- Ajustes: Atajos de teclado › Abrir gestor de letras
- Ajustes: Letra › Biblioteca de letras › Intervalo de escaneo

<a id="feature-song-entries"></a>

### Entradas de esta canción: una letra compartida

La misma canción en distintos reproductores o versiones de álbum se reconoce como una sola: sus entradas comparten una letra, las ediciones manuales y las calibraciones de tiempo se aplican a todas, y las reproducciones se suman. En el Gestor de letras, «Entradas de esta canción» compara línea por línea la letra de cada entrada; una entrada identificada por error se puede separar y volver a unir más tarde. Si desactivas la opción de compartir, cada entrada busca su letra por separado.

- Activada por omisión
- Ajustes: Letra › Fuente › Compartir letra entre entradas de una canción

<a id="feature-fix-lyrics"></a>

### Cambiar o corregir la letra al momento

Desde el menú «⋯» de la ventana de letra, busca otra letra, vuelve a buscar coincidencias automáticamente o edítala en un editor de texto externo. Al editar letra palabra por palabra solo cambia el texto; el tiempo de cada palabra se mantiene.

- Ajustes: Atajos de teclado › Buscar letra

<a id="feature-import-lyrics"></a>

### Importa tus propios archivos de letras

Importa letras en LRC, LRC mejorado, TTML, QRC, KRC, YRC o texto plano para una canción, o una carpeta entera de una vez: los archivos se asocian a las canciones de tu biblioteca y se muestran en una vista previa antes de escribir nada. Elige si las letras importadas sustituyen a las actuales, las sustituyen y las bloquean, o solo completan las canciones sin letra. Los archivos de canciones que aún no has reproducido se guardan y se usan la primera vez que suenen. Una carpeta vigilada importa los archivos nuevos automáticamente.

- Ajustes: Letra › Biblioteca de letras › Importar carpeta de letras
- Ajustes: Letra › Biblioteca de letras › Importación de carpetas
- Ajustes: Letra › Biblioteca de letras › Carpeta vigilada
- Ajustes: Letra › Biblioteca de letras › Biblioteca de importación

<a id="feature-offline"></a>

### Funciona sin conexión; la letra se guarda en .lrc

Toda la letra encontrada se guarda en caché en este Mac y se muestra sin conexión. Cada canción tiene un .lrc, más .tr.lrc y .roma.lrc si hay traducción o romanización. Los tiempos palabra por palabra se guardan en TTML por defecto, o en .yrc, LRC mejorado, QRC o KRC. Se guardan en ~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/, y la ubicación se puede cambiar.

- Ajustes: Letra › Biblioteca de letras › Carpeta de letras
- Ajustes: Letra › Biblioteca de letras › Formato de letra palabra por palabra

<a id="section-text"></a>

## Traducción, romanización y procesado de la letra

<a id="feature-translation"></a>

### Traducción

La traducción que incluye la fuente aparece bajo la línea original. NetEase Cloud Music, QQ Music y Kugou traducen al chino; la traducción automática sigue el idioma de traducción que elijas, entre 20. La letra flotante, la ventana de letra, el notch, la barra de menús y la Touch Bar deciden por separado si mostrarla. Se muestra por defecto si el idioma de la app es el chino o, cuando sigue al sistema, si los idiomas del sistema incluyen el chino.

- Ajustes: Letra › Idioma › Idioma de traducción
- Ajustes: Mostrar letra › Letra flotante › Contenido › Traducción
- Ajustes: Atajos de teclado › Mostrar/ocultar traducción

<a id="feature-machine-translation"></a>

### Traducir si no hay traducción

Si la fuente no ofrece traducción, se usa traducción automática. En macOS 15 o posterior, con el idioma descargado, la traducción de Apple integrada en macOS se hace en este Mac y la letra no sale de él; si no se puede traducir en el Mac, las líneas se envían a Google Translate y, si tampoco está disponible, a MyMemory. Los idiomas de traducción se descargan desde la misma tarjeta. En «Fuentes de traducción» activas o desactivas cada fuente y las arrastras para ordenarlas. También están Microsoft Translator, DeepL y Niutrans, que necesitan tu propia clave de API, y Bergamot, que traduce en el Mac con los modelos de traducción de Firefox. Google Traductor también puede usar tu propia clave de API de Google Cloud. Modelo de IA envía la letra a un servicio compatible con OpenAI que indiques (OpenAI, Gemini, Claude, DeepSeek, OpenRouter, Groq, Qwen, Kimi, Zhipu GLM / Z.ai, SiliconFlow, Doubao / BytePlus) o a un modelo que se ejecuta en tu Mac con Ollama o LM Studio, y en ese caso no sale de él. Si solo están activados la traducción de Apple y Bergamot, la letra nunca se envía a un traductor online.

- Desactivada por omisión
- Ajustes: Letra › Idioma › Traducir si no hay traducción
- Ajustes: Letra › Idioma › Fuentes de traducción
- Ajustes: Letra › Idioma › Idiomas de traducción
- Ajustes: Letra › Idioma › Modelos de Bergamot

<a id="feature-romanization"></a>

### Romanización

Romaji japonés, romanización coreana, pinyin del mandarín, jyutping cantonés y Tâi-lô del min nan, palabra por palabra debajo o encima de la letra; otros dieciocho idiomas, como ruso, tailandés, griego o hindi, según el sistema oficial de cada idioma o una norma ISO. El idioma se detecta línea por línea: si una canción china tiene una línea en japonés, solo esa se marca. Elige aquí qué idiomas marcar; con la interfaz en chino, el pinyin está desactivado por defecto. Cada ubicación decide por separado si mostrarla.

- Activada por omisión
- Ajustes: Letra › Idioma › Idiomas de romanización
- Ajustes: Letra › Idioma › Romanización del japonés
- Ajustes: Letra › Idioma › Posición de la romanización
- Ajustes: Mostrar letra › Letra flotante › Contenido › Romanización
- Ajustes: Atajos de teclado › Mostrar/ocultar romanización

<a id="feature-chinese-script"></a>

### Chino simplificado o tradicional

Muestra toda la letra china en caracteres simplificados o tradicionales, sea cual sea el idioma de la app.

- Ajustes: Letra › Idioma › Convertir caracteres chinos

<a id="feature-split-join-lines"></a>

### Dividir líneas largas, unir líneas cortas

La letra flotante, el notch, la barra de menús y la Touch Bar, según el ancho disponible de cada uno, dividen las líneas que no caben y unen las que pasan demasiado rápido. La ventana de letra sigue mostrando una línea por renglón. Cada opción tiene su propio interruptor.

- Desactivada por omisión
- Ajustes: Letra › Tiempos y cortes › Dividir líneas largas
- Ajustes: Letra › Tiempos y cortes › Unir líneas cortas

<a id="feature-timing-offset"></a>

### Desfase de tiempo

Adelanta o retrasa toda la letra, opcionalmente solo para un reproductor. Cada canción se puede ajustar por separado en el Gestor de letras, y los atajos de teclado la adelantan, retrasan o restablecen en cualquier momento.

- Ajustes: Letra › Tiempos y cortes › Desfase de tiempo
- Ajustes: Atajos de teclado › Adelantar letra
- Ajustes: Atajos de teclado › Retrasar letra
- Ajustes: Atajos de teclado › Restablecer desfase de la letra

<a id="feature-transcript-follows-audio"></a>

### Transcripciones que siguen el audio cuando un episodio de Spotify lleva anuncios

Spotify inserta anuncios en algunos episodios de podcast y la transcripción deja de coincidir. Con esta opción, Lyrimuse escucha unos segundos del audio del reproductor, reconoce la voz en este Mac y encuentra el punto correspondiente de la transcripción; durante los anuncios la oculta. Ni el audio ni el texto reconocido se guardan ni se suben. Requiere macOS 26 o posterior, y algunos idiomas necesitan antes una descarga del sistema.

- Desactivada por omisión
- Ajustes: Letra › Tiempos y cortes › Transcripciones de podcasts

<a id="feature-lyrics-align-by-listening"></a>

### Ajustar la letra escuchando

Si la letra va adelantada o atrasada, elige «Ajustar escuchando» en el menú «⋯» de la ventana de letra. Lyrimuse escucha entre unos segundos y un minuto, calcula la diferencia y mueve la letra; se puede deshacer. Si no lo reconoce, no cambia nada. Con el ajuste activado, lo hace solo cuando la letra no coincide con la duración de la canción o suena un videoclip o la radio; las canciones que ajustaste a mano no se tocan. El reconocimiento se hace en este Mac, y ni el audio ni el texto reconocido se guardan ni se suben. Funciona con mandarín, cantonés, inglés y japonés. Requiere macOS 26 o posterior, y algunos idiomas necesitan antes una descarga del sistema.

- Desactivada por omisión
- Ajustes: Letra › Tiempos y cortes › Letras de canciones

<a id="section-display"></a>

## Dónde aparece la letra y su aspecto

<a id="feature-floating-lyrics"></a>

### Letra flotante en el escritorio

Letra sobre todas las ventanas, siempre visible, iluminada palabra por palabra. Arrástrala a cualquier sitio o fíjala centrada arriba en la pantalla o sobre el Dock. Con varias pantallas, puede quedarse en una o pasar a la pantalla de la ventana que estás usando. Puede mostrar a la vez romanización, traducción y la línea siguiente.

- Activada por omisión
- Ajustes: Mostrar letra › Letra flotante › Letra flotante
- Ajustes: Mostrar letra › Letra flotante › Posición
- Ajustes: Mostrar letra › Letra flotante › Contenido › Línea siguiente
- Ajustes: Atajos de teclado › Mostrar/ocultar letra flotante
- Ajustes: Mostrar letra › Letra flotante › Posición › Mostrar en

<a id="feature-notch-lyrics"></a>

### Letra del notch

Una cápsula pegada al notch, arriba en la pantalla; también funciona en Mac sin notch y en pantallas externas. Cada lado puede mostrar título, artista, álbum, ilustración, controles de reproducción, o tiempo transcurrido o restante, junto a una onda de audio que se mueve con la música. La línea actual también puede ir entre los dos lados, con la cápsula a la altura de la barra de menús; en pantallas con notch, la línea sigue de la izquierda del notch a su derecha. Cada lado también puede mostrar la línea actual o la siguiente, también en pantallas con notch. Con la letra en ambos lados, las líneas se alternan entre izquierda y derecha y la que se canta se ilumina. Al pasar el puntero se expande con controles, barra de progreso, calibración de la letra y acciones rápidas que eliges entre más de 30 botones. Mantén pulsada esa fila o haz clic derecho en ella para añadir, quitar y reordenar botones en el propio notch. Haz clic en la onda de audio de la tarjeta expandida para cambiar el dispositivo de salida y ajustar el volumen del sistema y del reproductor. El panel también muestra la frecuencia de muestreo del dispositivo y la insignia de calidad de Apple Music o el formato del archivo local. Durante los anuncios muestra el tiempo restante. Cuatro preajustes incluidos (Predeterminado, Minimalista, Al ras y Completo) cambian todo el aspecto con un clic, y puedes guardar tu propia configuración como preajuste.

- Desactivada por omisión
- Ajustes: Mostrar letra › Notch › Letra en el notch
- Ajustes: Mostrar letra › Notch › Preajustes
- Ajustes: Mostrar letra › Notch › Preajustes › Mis preajustes
- Ajustes: Mostrar letra › Notch › Estilo
- Ajustes: Mostrar letra › Notch › Comportamiento › Pantalla
- Ajustes: Mostrar letra › Notch › Izquierda
- Ajustes: Mostrar letra › Notch › Fila de letra › Mostrar letra en
- Ajustes: Atajos de teclado › Mostrar/ocultar letra en el notch
- Ajustes: Atajos de teclado › Echar un vistazo al notch
- Ajustes: Mostrar letra › Notch › Expandido › Acciones rápidas
- Ajustes: Mostrar letra › Notch › Fila de letra › Ocultar letra
- Ajustes: Mostrar letra › Notch › Expandido › Unir en la fila superior
- Ajustes: Mostrar letra › Notch › Expandido › Botón Ocultar letra
- Ajustes: Mostrar letra › Notch › Expandido › Botón Cerrar isla

<a id="feature-live-activities"></a>

### Actividades en directo

La ilustración y la línea actual aparecen como una actividad en directo de macOS: en la Dynamic Island de los MacBook Pro que la tienen o, en los demás Mac, como una cápsula en la barra de menús. Las palabras se iluminan a medida que se cantan. Haz clic para abrir una tarjeta con el título, el artista, la línea actual y el progreso. La tarjeta tiene tres estilos y puedes elegir qué muestra. Cada lado de la cápsula puede mostrar la ilustración, una onda de audio animada, la letra, el título y el artista o el tiempo. Desaparece tras 30 segundos en pausa. Requiere macOS 27.3 o posterior y un Mac con Apple Silicon.

- Desactivada por omisión
- Ajustes: Mostrar letra › Actividades en directo › Actividades en directo
- Ajustes: Mostrar letra › Actividades en directo › Estilo
- Ajustes: Mostrar letra › Actividades en directo › Contenido de la tarjeta
- Ajustes: Mostrar letra › Actividades en directo › Contenido de la tarjeta › Líneas
- Ajustes: Mostrar letra › Actividades en directo › Contenido de la tarjeta › Segunda línea
- Ajustes: Mostrar letra › Actividades en directo › Contenido de la tarjeta › Ilustración
- Ajustes: Mostrar letra › Actividades en directo › Contenido de la tarjeta › Título y artista
- Ajustes: Mostrar letra › Actividades en directo › Contenido de la tarjeta › Letra
- Ajustes: Mostrar letra › Actividades en directo › Contenido de la tarjeta › Colores de la ilustración
- Ajustes: Mostrar letra › Actividades en directo › Contenido de la tarjeta › Barra de progreso
- Ajustes: Mostrar letra › Actividades en directo › Contenido de la tarjeta › Tiempo
- Ajustes: Mostrar letra › Actividades en directo › Cápsula de la barra de menús
- Ajustes: Mostrar letra › Actividades en directo › Cápsula de la barra de menús › Izquierda
- Ajustes: Mostrar letra › Actividades en directo › Cápsula de la barra de menús › Derecha

<a id="feature-menu-bar-lyrics"></a>

### Letra en la barra de menús

La línea actual aparece en la barra de menús y se desplaza si es demasiado larga, sin cortarse. Puedes añadir una segunda línea con la siguiente, la traducción o la romanización. También puede ir en el centro de la barra de menús, junto al notch si la pantalla lo tiene, o mostrar solo el título, con o sin el artista.

- Desactivada por omisión
- Ajustes: Mostrar letra › Barra de menús › Letra en la barra de menús
- Ajustes: Mostrar letra › Barra de menús › Diseño › Posición
- Ajustes: Mostrar letra › Barra de menús › Contenido › Mostrar
- Ajustes: Mostrar letra › Barra de menús › Contenido › Segunda línea
- Ajustes: Atajos de teclado › Alternar letra en la barra de menús

<a id="feature-touch-bar-lyrics"></a>

### Letra en la Touch Bar

En un MacBook Pro con Touch Bar, la línea actual se desplaza a medida que se canta, con ilustración y controles de reproducción opcionales. La letra puede ser blanca, seguir la ilustración, usar un color personalizado o fluir como un arcoíris, con brillo ajustable para la parte sin cantar. Puede expandirse al empezar a reproducir y contraerse en pausa; el botón «Más» ofrece calibración de la letra, favorito, aleatorio y repetición, volumen y progreso.

- Desactivada por omisión
- Ajustes: Mostrar letra › Touch Bar › Letra en la Touch Bar
- Ajustes: Atajos de teclado › Expandir/contraer letra de la Touch Bar
- Ajustes: Mostrar letra › Touch Bar › Color › Color del texto
- Ajustes: Mostrar letra › Touch Bar › Comportamiento › Expandir al empezar a reproducir
- Ajustes: Mostrar letra › Touch Bar › Diseño › Mostrar botón «Más»

<a id="feature-touch-bar-collapse-while-typing"></a>

### La Touch Bar se aparta al escribir

Mientras el cursor está en un campo de texto, la letra de la Touch Bar puede contraerse para mostrar los candidatos del método de entrada y las sugerencias de escritura, y volver a expandirse al salir. Requiere el permiso de «Accesibilidad».

- Desactivada por omisión
- Ajustes: Mostrar letra › Touch Bar › Comportamiento › Contraer al escribir

<a id="feature-touch-bar-collapse-in-apps"></a>

### La Touch Bar se aparta en las apps elegidas

Elige apps, como un reproductor de vídeo, y la letra de la Touch Bar se contrae al cambiar a una de ellas para mostrar su propia Touch Bar, y vuelve a expandirse al cambiar a otra.

- Desactivada por omisión
- Ajustes: Mostrar letra › Touch Bar › Comportamiento › Contraer en las apps elegidas

<a id="feature-lyrics-window"></a>

### Ventana de letra

Letra a página completa inspirada en la vista de letras de Apple Music: la ilustración difuminada de fondo y toda la canción desplazándose hasta la línea actual; los duetos se separan por cantante, los coros van en su propia línea y las notas sostenidas se agrandan y brillan. El fondo puede seguir la ilustración o ser un color sólido, un degradado o vidrio esmerilado, y se pueden ajustar el grosor y el tamaño del texto, el color de lo cantado, la alineación, el interlineado y la atenuación y el desenfoque de las demás líneas. La romanización y la traducción pueden tener cada una su propia fuente, grosor y color. Ábrela desde el icono de la barra de menús o con un atajo. La columna derecha puede pasar a Historial de reproducción: tus reproducciones recientes de Last.fm o ListenBrainz si está conectado, o los scrobbles pendientes si no. La ventana puede quedarse siempre delante o ir a pantalla completa, y los reproductores compatibles tienen un control de volumen arriba a la derecha. Con Apple Music, el menú ⋯ también ofrece Añadir a la biblioteca y Sugerir menos.

- Ajustes: Mostrar letra › Ventana de letra › Ventana de letra
- Ajustes: Mostrar letra › Ventana de letra › Fondo › Fondo
- Ajustes: Atajos de teclado › Abrir ventana de letra
- Ajustes: Mostrar letra › Ventana de letra › Diseño › Alineación
- Ajustes: Mostrar letra › Ventana de letra › Diseño › Tamaño de los controles
- Ajustes: Mostrar letra › Ventana de letra › Diseño › Tamaño del título
- Ajustes: Mostrar letra › Ventana de letra › Fuente › Escala del texto
- Ajustes: Mostrar letra › Ventana de letra › Diseño › Interlineado
- Ajustes: Mostrar letra › Ventana de letra › Profundidad › Atenuar sin cantar
- Ajustes: Mostrar letra › Ventana de letra › Profundidad › Atenuar cantado
- Ajustes: Mostrar letra › Ventana de letra › Profundidad › Desenfoque

<a id="feature-lyric-share"></a>

### Tarjetas para compartir letra

Ábrela desde ⋯ › Compartir letra… en la ventana de letra o desde una acción rápida del notch, marca las líneas que quieras y obtén una imagen de 1080 píxeles de ancho, con la traducción, la romanización y el logotipo de Lyrimuse si quieres. Cópiala, guárdala como PNG o envíala con el menú Compartir del sistema.

<a id="feature-lyrics-window-hdr"></a>

### Resaltado HDR en la ventana de letra

En pantallas HDR, la parte cantada de la línea actual en la ventana de letra brilla por encima del blanco normal. Desactivado por defecto; consume más energía al activarlo. Solo en tamaño completo.

- Desactivada por omisión
- Ajustes: Mostrar letra › Ventana de letra › Color › Resaltado HDR

<a id="feature-mini-lyrics-window"></a>

### Ventana de letra mini

La ventana de letra reducida a una pequeña tarjeta: solo la línea actual, la actual y la siguiente, o una página completa con desplazamiento. El fondo, el color del texto, la fuente, el grosor, el color de lo cantado, y el título, la ilustración y el tiempo de la parte superior se ajustan por separado.

- Ajustes: Mostrar letra › Ventana de letra › Diseño › Diseño de la letra
- Ajustes: Atajos de teclado › Cambiar a tamaño mini/completo

<a id="feature-mini-window-auto-hide"></a>

### Ocultar la ventana mini en pausa o pantalla completa

La ventana mini se oculta en pausa o sin reproducción y vuelve al empezar a reproducir; también puede ocultarse cuando una app está a pantalla completa en su pantalla (un vídeo, un juego). Cada opción tiene su propio interruptor.

- Desactivada por omisión
- Ajustes: Mostrar letra › Ventana de letra › Comportamiento › Ocultar en pausa
- Ajustes: Mostrar letra › Ventana de letra › Comportamiento › Ocultar en pantalla completa

<a id="feature-animated-artwork"></a>

### Ilustración animada

Los álbumes con ilustración animada en Apple Music, QQ Music o NetEase Cloud Music también se mueven en la ventana de letra a tamaño completo, igual que los álbumes cuya ilustración animada guardó Kugou Music al reproducirlos allí. Se detiene en modo de bajo consumo o con «Reducir movimiento» activado. Puedes ver cuánto espacio ocupan las ilustraciones animadas descargadas y borrarlas. Puedes elegir varias fuentes: Apple Music y otras plataformas. También puedes activarla o desactivarla desde el menú que abre la flecha de la esquina inferior derecha de la ventana de letra.

- Activada por omisión
- Ajustes: Mostrar letra › Ventana de letra › Ilustración › Ilustración animada
- Ajustes: Mostrar letra › Ventana de letra › Ilustración › Fuente
- Ajustes: Mostrar letra › Ventana de letra › Ilustración › Caché de ilustraciones animadas

<a id="feature-spotify-canvas"></a>

### Fondo de Spotify Canvas

Si una canción tiene un vídeo en bucle (Canvas) en Spotify, el fondo de la ventana de letra a tamaño completo pasa a ser ese vídeo. Solo se usan los vídeos que Spotify ya guardó en este Mac, así que solo lo tienen las canciones que hayas reproducido en Spotify, también al reproducirlas en otro reproductor. No se reproduce en modo de bajo consumo ni con «Reducir movimiento» activado.

- Desactivada por omisión
- Ajustes: Mostrar letra › Ventana de letra › Fondo › Spotify Canvas

<a id="feature-idle-overview"></a>

### Resumen de escucha sin reproducción

Cuando no suena nada, la ventana de letra muestra la última canción, una línea de su letra y un botón «Reanudar». Con Last.fm o ListenBrainz conectado, también muestra tus reproducciones de hoy, de los últimos 7 días y en total, la tendencia de 30 días, «Un día como hoy» y lo último que escuchaste, con ilustración.

<a id="feature-look"></a>

### Aspecto personalizable

Fuente (la del sistema, o una .ttf / .otf importada), tamaño, grosor, color del texto y del fondo, opacidad del texto, contorno y fondo esmerilado. La letra flotante incluye varios temas de color y puede guardar tus colores como tema; el color del texto puede seguir la ilustración del álbum, y la letra flotante, el notch, la barra de menús y la Touch Bar también pueden fluir como un arcoíris. El tamaño de la letra flotante también se cambia al momento con atajos, o manteniendo ⌘ y girando la rueda del ratón o deslizando dos dedos sobre la letra.

- Ajustes: Mostrar letra › Letra flotante › Tema
- Ajustes: Mostrar letra › Letra flotante › Tema › Mis temas
- Ajustes: Mostrar letra › Notch › Fila de letra › Color de la letra
- Ajustes: Mostrar letra › Barra de menús › Color › Arcoíris
- Ajustes: Mostrar letra › Letra flotante › Fuente › Fuente
- Ajustes: Mostrar letra › Letra flotante › Color › Fondo
- Ajustes: Mostrar letra › Letra flotante › Color › Opacidad del texto
- Ajustes: Mostrar letra › Letra flotante › Color › Grosor del contorno
- Ajustes: Atajos de teclado › Aumentar tamaño de la letra flotante
- Ajustes: Atajos de teclado › Reducir tamaño de la letra flotante

<a id="feature-karaoke"></a>

### Efecto karaoke palabra por palabra

Cada palabra se ilumina a medida que se canta. La letra flotante, el notch, la barra de menús, la Touch Bar y los tamaños completo y mini de la ventana de letra tienen su propio interruptor; desactivado, toda la línea se ilumina a la vez.

- Activada por omisión
- Ajustes: Mostrar letra › Letra flotante › Color › Efecto karaoke
- Ajustes: Mostrar letra › Notch › Fila de letra › Efecto karaoke
- Ajustes: Mostrar letra › Barra de menús › Color › Efecto karaoke
- Ajustes: Mostrar letra › Touch Bar › Color › Efecto karaoke
- Ajustes: Mostrar letra › Ventana de letra › Color › Efecto karaoke

<a id="feature-line-transition"></a>

### Transición de líneas

Cuando la letra flotante pasa a la siguiente línea, la anterior sale hacia arriba y la nueva entra tras ella, en lugar de sustituirse sin más.

- Desactivada por omisión
- Ajustes: Mostrar letra › Letra flotante › Diseño › Transición de líneas

<a id="feature-alternate-next-line"></a>

### Dos líneas alternas

La letra flotante puede mostrar también la línea siguiente al mismo tamaño, una a la izquierda y otra a la derecha, por turnos como el karaoke de escritorio clásico: la línea ya cantada se sustituye por la que va después de la siguiente y la que se está cantando no se mueve.

- Desactivada por omisión
- Ajustes: Mostrar letra › Letra flotante › Contenido › Disposición de la línea siguiente

<a id="feature-fade-on-hover"></a>

### Atenuar al pasar el puntero

Con el puntero encima, la letra flotante se vuelve semitransparente y no tapa lo que hay debajo. Si tiene fondo, basta con pasar por cualquier parte de él. «Opacidad al pasar el puntero» define cuánto se atenúa, hasta desaparecer por completo. La ventana de letra mini tiene su propio interruptor y, mientras está atenuada, puede dejar pasar los clics a la ventana de abajo; mantén pulsada ⌥ para usar la ventana mini.

- Desactivada por omisión
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Atenuar al pasar el puntero
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Opacidad al pasar el puntero
- Ajustes: Mostrar letra › Ventana de letra › Comportamiento › Atenuar al pasar el puntero
- Ajustes: Mostrar letra › Ventana de letra › Comportamiento › Dejar pasar clics al atenuarse

<a id="feature-lock-position"></a>

### Bloquear posición, mantener pulsado para arrastrar

Bloqueada, la letra flotante no se puede arrastrar; o bien exige mantener pulsado antes de arrastrar, para evitar movimientos accidentales.

- Desactivada por omisión
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Bloquear posición
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Mantener pulsado para arrastrar
- Ajustes: Atajos de teclado › (Des)bloquear posición

<a id="feature-hover-controls"></a>

### Mostrar controles al pasar el puntero

Con el puntero sobre la letra flotante aparece una fila de botones rápidos. La letra de la barra de menús también puede mostrar controles de reproducción al pasar el puntero. Los controles de la letra flotante pueden usar los colores del tema. En la letra flotante también pueden aparecer solo al señalar los botones.

- Activada por omisión
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Mostrar controles al pasar el puntero
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Zona para mostrar controles
- Ajustes: Mostrar letra › Letra flotante › Color › Controles a juego con el tema
- Ajustes: Mostrar letra › Ventana de letra › Comportamiento › Mostrar controles al pasar el puntero
- Ajustes: Mostrar letra › Barra de menús › Comportamiento › Mostrar controles al pasar el puntero

<a id="feature-hide-in-screenshots"></a>

### Ocultar en capturas, grabaciones y pantalla compartida

Al hacer capturas, grabar la pantalla o compartirla en una reunión, los demás no ven la letra, pero tú sí. La letra flotante, el notch y la ventana de letra mini tienen cada uno su interruptor.

- Desactivada por omisión
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Ocultar en capturas
- Ajustes: Mostrar letra › Notch › Comportamiento › Ocultar en capturas
- Ajustes: Mostrar letra › Ventana de letra › Comportamiento › Ocultar en capturas

<a id="feature-hide-when-paused"></a>

### Ocultar o contraer en pausa

En pausa o sin reproducción, la letra flotante y el notch se ocultan; el notch también puede solo reducirse al tamaño del notch de la pantalla.

- Desactivada por omisión
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Ocultar en pausa
- Ajustes: Mostrar letra › Notch › Comportamiento › Ocultar en pausa
- Ajustes: Mostrar letra › Notch › Comportamiento › Contraer en pausa

<a id="feature-hide-when-no-lyrics"></a>

### Ocultar o contraer en instrumentales y sin letra

Si la canción es instrumental, o la búsqueda confirma que no hay letra, la letra flotante y la ventana de letra mini pueden ocultarse y el notch y la Touch Bar pueden contraer su fila de letra; mientras se busca, se muestra como siempre. Cada uno tiene su propio interruptor.

- Desactivada por omisión
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Ocultar si no hay letra
- Ajustes: Mostrar letra › Ventana de letra › Comportamiento › Ocultar si no hay letra
- Ajustes: Mostrar letra › Notch › Comportamiento › Contraer fila de letra en instrumentales y sin letra
- Ajustes: Mostrar letra › Touch Bar › Comportamiento › Contraer en instrumentales y sin letra

<a id="feature-title-when-no-lyrics"></a>

### Título de la canción cuando no hay letra

Si la canción es instrumental o la búsqueda confirma que no hay letra, la letra flotante muestra el título y el artista en lugar de un mensaje de estado. La barra de menús muestra el título cuando no hay letra o la búsqueda sigue en curso. Cada uno tiene su propio interruptor; el de la barra de menús está activado de forma predeterminada.

- Desactivada por omisión
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Mostrar título si no hay letra
- Ajustes: Mostrar letra › Barra de menús › Comportamiento › Mostrar título si no hay letra

<a id="feature-hide-during-ads"></a>

### Ocultar o contraer durante anuncios

Mientras el reproductor reproduce un anuncio, la letra flotante y la ventana de letra mini pueden ocultarse y el notch puede contraerse a una franja superior, que se sigue expandiendo al pasar el puntero. Cada uno tiene su propio interruptor.

- Desactivada por omisión
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Ocultar durante anuncios
- Ajustes: Mostrar letra › Notch › Comportamiento › Contraer durante anuncios
- Ajustes: Mostrar letra › Ventana de letra › Comportamiento › Ocultar durante anuncios

<a id="feature-hide-in-full-screen"></a>

### Ocultar el notch en pantalla completa

La letra del notch se contrae automáticamente en pantalla completa, como al ver un vídeo o jugar.

- Desactivada por omisión
- Ajustes: Mostrar letra › Notch › Comportamiento › Ocultar en pantalla completa

<a id="feature-notch-show-on-lock-screen"></a>

### Notch en la pantalla bloqueada

Con la pantalla bloqueada, el notch sigue mostrando la canción en reproducción y su letra.

- Desactivada por omisión
- Ajustes: Mostrar letra › Notch › Comportamiento › Mostrar en pantalla bloqueada

<a id="feature-overlay-hide-in-full-screen"></a>

### Ocultar la letra flotante en pantalla completa

Por defecto, la letra flotante queda siempre por encima de las apps a pantalla completa. Si lo activas, se oculta en pantalla completa, como al ver un vídeo o jugar, y vuelve al salir.

- Desactivada por omisión
- Ajustes: Mostrar letra › Letra flotante › Comportamiento › Ocultar en pantalla completa

<a id="feature-title-on-change"></a>

### Mostrar título al cambiar de canción

Con cada cambio de canción, el título y el artista de la nueva salen del notch, se quedan un momento y vuelven a recogerse.

- Activada por omisión
- Ajustes: Mostrar letra › Notch › Comportamiento › Mostrar título al cambiar de canción

<a id="feature-listening-milestones"></a>

### Hitos de escucha

Cuando una canción llega a su reproducción número 100, 1000 o 10 000, o tu total de reproducciones pasa una cifra redonda, el notch se expande una vez para avisarte. Requiere Last.fm o ListenBrainz conectado.

- Activada por omisión
- Ajustes: Mostrar letra › Notch › Comportamiento › Hitos de escucha

<a id="feature-notch-gestures"></a>

### Gestos del trackpad en el notch

Con el puntero sobre el notch, desliza dos dedos a izquierda o derecha para cambiar de canción, o arriba y abajo para ajustar el volumen del sistema. Al pulsar las teclas de volumen, el notch también muestra un aviso de volumen, que se puede desactivar por separado.

- Activada por omisión
- Ajustes: Mostrar letra › Notch › Comportamiento › Gestos del trackpad
- Ajustes: Mostrar letra › Notch › Comportamiento › Mostrar con teclas de volumen

<a id="feature-notch-lyric-row-fade"></a>

### Atenuar la fila de letra del notch al pasar el puntero

Con el puntero sobre la fila de letra del notch, este no se expande: la fila se atenúa y los clics pasan a la ventana de abajo; solo se expande desde el propio notch o sus lados.

- Desactivada por omisión
- Ajustes: Mostrar letra › Notch › Fila de letra › Atenuar al pasar el puntero

<a id="feature-notch-multiline-lyrics"></a>

### Varias líneas de letra en el notch expandido

Al expandirse el notch bajo el puntero, la zona de la letra pasa a ser una lista de 3, 5 o 7 líneas: la línea actual se ilumina palabra por palabra, la lista sube con cada línea nueva y al hacer clic en una línea saltas a ella. Si la fila de letra está desactivada, el notch sigue siendo una franja de estado y solo muestra la letra al expandirse.

- Activada por omisión
- Ajustes: Mostrar letra › Notch › Expandido › Letra en varias líneas
- Ajustes: Mostrar letra › Notch › Expandido › Líneas

<a id="feature-notch-wave-follows-music"></a>

### Onda de audio que sigue la música

La onda de audio del notch se mueve con el sonido que está reproduciendo el reproductor, dividido en cinco bandas de graves a agudos (macOS 14.2 o posterior). Lyrimuse solo lee el volumen y no guarda audio; macOS pide una vez permiso para grabar el audio del sistema. Lo que no suena en este Mac, como la reproducción en un iPhone, mantiene la onda al ritmo de la letra.

- Desactivada por omisión
- Ajustes: Mostrar letra › Notch › Izquierda › Seguir la música

<a id="feature-web-lyrics"></a>

### Letra web: teléfono o tableta como segunda pantalla, o fuente de navegador de OBS

Muestra la letra en un navegador. «Letra web» muestra lo mismo que la ventana de letra; «Salida a OBS» tiene fondo transparente, las mismas fuentes y colores que la letra flotante y, arriba a la izquierda, una tarjeta de título (título, artista e ilustración) que puede mostrarse siempre, al cambiar de canción o nunca. Cada una tiene su propio puerto y acceso desde la red local; por defecto solo están disponibles en este Mac, y con «Permitir acceso desde la red local» activado, los dispositivos de la misma red pueden abrirlas escaneando un código QR, con un enlace que lleva una clave de acceso. Con «Permitir control remoto» activado, la página también puede controlar la reproducción y saltar a una línea.

- Desactivada por omisión
- Ajustes: Mostrar letra › Ventana de letra › Letra web
- Ajustes: Mostrar letra › Ventana de letra › Letra web › Permitir acceso desde la red local
- Ajustes: Mostrar letra › Letra flotante › OBS › Salida a OBS
- Ajustes: Mostrar letra › Letra flotante › OBS › Tarjeta de título
- Ajustes: Mostrar letra › Ventana de letra › Letra web › Permitir control remoto

<a id="section-players"></a>

## Reproductores y controles

<a id="feature-players"></a>

### 31 reproductores, varios a la vez o detección automática

Apple Music, Spotify, QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, LX Music, Any Listen, KKBOX, StreetVoice, Amazon Music, Reamp (al estilo de Winamp), VOX (reproductor local centrado en audio sin pérdida y de alta resolución), Pine Player (reproductor local gratuito compatible con casi cualquier formato), foobar2000 (veterano reproductor local llegado de Windows), Cog (reproductor local de código abierto que también reproduce formatos chiptune y tracker), Swinsian (reproductor local pensado para bibliotecas grandes), Plexamp (el reproductor de música de Plex para tu propio servidor), MyGo Music (reproductor de código abierto para archivos locales que añade otras fuentes mediante plugins), Audirvana (reproductor de alta resolución para audiófilos), Serato DJ (software de DJ muy usado por DJs profesionales), IINA (reproductor multimedia de código abierto basado en mpv), VLC (reproductor multimedia de código abierto de VideoLAN), Kaset, una app de YouTube Music, Pear Desktop, una app de escritorio de código abierto para YouTube Music, Aeri (antes ytm-rs), un cliente nativo de YouTube Music escrito en Rust, Spotube, un cliente de música de código abierto cuyo catálogo viene de plugins, WeRead para audiolibros, y Apple Podcasts, integrada en macOS (sus episodios no se tratan como canciones, pero si Podcasts tiene en caché la transcripción de un episodio, la muestra palabra por palabra). Puedes elegir varios a la vez o dejar la detección automática, que sigue al reproductor que aparece en «Reproduciendo» de macOS. Admite la radio de Apple Music: cuando habla el locutor, muestra el nombre y el logotipo de la emisora. Los episodios de podcast de Spotify muestran el título, el nombre del programa y la portada, y si Spotify tiene la transcripción sincronizada, aparece palabra por palabra.

- Ajustes: Reproductor › Apps de música
- Ajustes: Reproductor › Apps de música › Elige qué versiones detectar

<a id="feature-web-players"></a>

### YouTube Music y Spotify Web en el navegador

Tras vincular tu navegador, la música que suena en una página web también tiene letra, y el progreso se toma directamente de la página. Una comprobación de un clic confirma antes si ese navegador se puede controlar. Durante los anuncios, el notch muestra el tiempo restante y qué número de anuncio es. YouTube Music y Spotify instalados como apps desde Chrome, Edge o Brave se reconocen sin vincular. En Firefox y los navegadores basados en él (Zen, LibreWolf, Floorp, Waterfox), instala la extensión de Lyrimuse en lugar de vincular el navegador: https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/

- Desactivada por omisión
- Ajustes: Reproductor › Web

<a id="feature-skip-youtube-ads"></a>

### Omitir anuncios de YouTube Music automáticamente

Cuando aparece el botón «Omitir» en YouTube Music en el navegador o en Pear Desktop, se pulsa automáticamente. Si está desactivado, puedes omitirlos tú desde el notch. Requiere el permiso de «Accesibilidad».

- Desactivada por omisión
- Ajustes: Reproductor › Web › Omitir anuncios de YouTube Music
- Ajustes: Reproductor › Permisos y servicios › Accesibilidad

<a id="feature-other-players"></a>

### Añadir otros reproductores

Los reproductores que no están en la lista se pueden elegir en «Aplicaciones» y añadir; si detecta un reproductor desconocido sonando, Lyrimuse también pregunta si quieres añadirlo.

- Ajustes: Reproductor › Otras apps
- Ajustes: Reproductor › Añadir app…
- Ajustes: Reproductor › Avisos de nuevos reproductores

<a id="feature-permissions"></a>

### Permisos solo cuando hacen falta

Apple Music, Spotify, Kaset, VOX, Swinsian y Audirvana necesitan el permiso de «Automatización» para leer el estado de reproducción; QQ Music, Kuwo, NetEase Cloud Music y Kugou necesitan «Acceso total al disco» para usar su letra local y su cola, y Soda Music, VOX y Cog lo necesitan para leer su cola; Kuwo también lo usa para sus favoritos y sus ilustraciones locales. Apple Podcasts lo necesita para mostrar palabra por palabra las transcripciones de los episodios. StreetVoice lo usa para la duración, la letra y la página de cada canción. La calibración del progreso de Amazon Music, Pine Player, Cog y IINA, la lista de Pine Player, los botones de aleatorio, repetición y favorito de QQ Music, Kuwo Music, Bodian Music, NetEase Cloud Music, Kugou Music, Soda Music, Amazon Music, Reamp, Pine Player, foobar2000, Cog, Any Listen y IINA, el volumen de foobar2000 y de Cog y, cuando otra app ocupa «Reproduciendo», los botones de reproducción de QQ Music, Kuwo Music, Bodian Music, NetEase Cloud Music, Soda Music, Pine Player, foobar2000, Cog, MyGo Music, Any Listen y IINA requieren el permiso de «Accesibilidad». Los reproductores web necesitan el permiso de «Automatización» para el navegador y activar en él «Permitir JavaScript de Apple Events». Firefox y los navegadores basados en él no necesitan ninguna de las dos cosas, solo la extensión de Lyrimuse. Serato DJ necesita acceso a la «Red local» la primera vez. Si activas el servidor API de Pear Desktop y haces clic en «Permitir» en Pear Desktop, Lyrimuse distingue videoclips y pódcasts y prepara la letra de las siguientes canciones. Si activas Stream Deck en «Conexiones», en los ajustes de Aeri, Lyrimuse lee y cambia su aleatorio, repetición, favorito y volumen, y sincroniza con más precisión. Los demás reproductores no necesitan permisos. Ajustes indica el estado actual de cada uno. VLC solo usa el permiso de «Automatización» para el volumen y para los botones de reproducción mientras otra app ocupa «En reproducción». Los botones de aleatorio y repetición de VLC y la lectura de su lista de reproducción para preparar la letra siguiente solo funcionan si Lyrimuse ya tiene el permiso de «Accesibilidad».

- Ajustes: Reproductor › Permisos y servicios › Permiso de automatización
- Ajustes: Reproductor › Permisos y servicios › Acceso total al disco
- Ajustes: Reproductor › Permisos y servicios › Accesibilidad
- Ajustes: Reproductor › Permisos y servicios › API de Pear Desktop
- Ajustes: Reproductor › Permisos y servicios › API de Aeri

<a id="feature-controls"></a>

### Controles de reproducción y saltar a otro punto

Reproduce, pausa, cambia de canción y arrastra la barra de progreso desde la ventana de letra o el notch expandido. Aleatorio, repetición, favorito y volumen dependen del reproductor: Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Bodian Music, Amazon Music, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, Pear Desktop, Aeri, IINA, Any Listen, VLC y YouTube Music en el navegador admiten algunos o todos; NetEase Cloud Music, Kugou Music, Soda Music, LX Music y MyGo Music admiten favorito, y LX Music también el volumen si activas Open API en sus ajustes. Reproducir, pausar, cambiar de canción y favorito también admiten atajos globales. Cuando otra app, como un vídeo del navegador, ocupa «Reproduciendo» en el sistema, reproducir, pausar y cambiar de canción en QQ Music, Kuwo Music, Bodian Music, NetEase Cloud Music, Soda Music, Pine Player, foobar2000, Cog, MyGo Music, Any Listen y IINA pasan por sus propios menús o barra de reproducción, y no se puede saltar a otro punto arrastrando el progreso. En VLC van por su AppleScript.

- Ajustes: Mostrar letra › Notch › Expandido › Mostrar controles de reproducción
- Ajustes: Atajos de teclado › Reproducir/Pausa
- Ajustes: Atajos de teclado › Canción siguiente
- Ajustes: Atajos de teclado › Canción anterior
- Ajustes: Atajos de teclado › Añadir/quitar de favoritos
- Ajustes: Reproductor › Permisos y servicios › Open API de LX Music

<a id="feature-song-pages"></a>

### Abrir la página de la canción con un clic

Haz clic en el menú «⋯» para abrir la página de la canción, su álbum o su artista en esa plataforma. Apple Music y KKBOX se abren en sus apps, y las canciones de Spotify en su app; el resto se abre en la web: álbumes y artistas de Spotify, QQ Music, Soda Music, Amazon Music y YouTube Music. Kuwo, Bodian Music, NetEase Cloud Music y Kugou solo ofrecen la página de la canción.

<a id="feature-about-panels"></a>

### Información de canción, álbum y artista

Haz clic en el título, el artista o el álbum en la ventana de letra o en el notch expandido para leer su descripción. Las de álbum y artista vienen primero de Apple Music; si no hay, con la interfaz en chino se buscan en Soda Music, Kugou Music y NetEase Cloud Music, luego en Wikipedia a través de YouTube Music y, por último, en Last.fm. Las de canción vienen, con la interfaz en chino, primero de QQ Music y después de Last.fm. Para usar Last.fm hay que conectar tu cuenta.

<a id="feature-player-linkage"></a>

### Abrir y salir junto con el reproductor

Se ajusta por reproductor: abrir el reproductor al abrir Lyrimuse, abrir Lyrimuse al abrir el reproductor, o salir automáticamente cuando se cierren todos los reproductores que sigue.

- Desactivada por omisión
- Ajustes: Reproductor › Abrir y salir › Abrir reproductores al iniciar
- Ajustes: Reproductor › Abrir y salir › Abrir con el reproductor
- Ajustes: Reproductor › Abrir y salir › Salir con el reproductor

<a id="section-listening"></a>

## Historial de escucha, Last.fm y compartir

<a id="feature-lastfm"></a>

### Scrobble y perfil de escucha en Last.fm

Conecta Last.fm con un clic, sin copiar ningún token. Consulta tus reproducciones de hoy, de los últimos 7 días y en total, y las listas de artistas, álbumes y canciones con sus cambios de puesto; «Huella» ofrece un mapa de calor del año (haz clic en un día para ver lo que más escuchaste), las horas de escucha, los países y regiones de tus artistas habituales y «Un día como hoy». Cualquier canción reciente se puede marcar como favorita con el corazón. Cuando las estadísticas no están disponibles, los scrobbles recientes muestran lo que se ha enviado desde este Mac, y Hoy y Últimos 7 días cuentan los scrobbles de este Mac.

- Desactivada por omisión
- Ajustes: Last.fm › Información de la cuenta
- Ajustes: Last.fm › Hacer scrobble en Last.fm
- Ajustes: Last.fm › Estadísticas › Scrobbles recientes
- Ajustes: Last.fm › Listas › Ranking
- Ajustes: Last.fm › Huella › Huella de escucha
- Ajustes: Last.fm › Huella › Horas de escucha
- Ajustes: Last.fm › Huella › Regiones de artistas
- Ajustes: Last.fm › Huella › Un día como hoy
- Ajustes: Last.fm › Reglas › Reglas de scrobble

<a id="feature-scrobble-rules"></a>

### Reglas de scrobble personalizadas

Cuenta una reproducción al llegar al 50 %, 75 % o 90 %, o solo al terminar; decide si cuentan las canciones de menos de 30 segundos; por defecto, los créditos compartidos, las variantes de escritura china y sufijos como “- Single” se ajustan a la entrada oficial de Last.fm, o puedes enviarlo todo tal cual; y puedes excluir por completo un reproductor de Last.fm.

- Ajustes: Last.fm › Reglas › Momento del scrobble
- Ajustes: Last.fm › Reglas › Hacer scrobble de canciones de menos de 30 s
- Ajustes: Last.fm › Reglas › Modo de coincidencia
- Ajustes: Last.fm › Reglas › Reproductores para scrobble

<a id="feature-local-log"></a>

### Cada reproducción se registra primero en el Mac

Sin Last.fm conectado, el historial de escucha se guarda primero en este Mac; tras conectarlo, haz clic en «Enviar pendientes» en «Scrobbles pendientes» de la página de Last.fm para subirlo. Los registros que quizá no llegaron mientras estaba conectado se comprueban con Last.fm y se reenvían automáticamente. Si la API de lectura de Last.fm no está disponible, no se pueden comprobar: aparecen en la página de Last.fm y solo se envían al hacer clic en «Enviar de todos modos», lo que puede crear duplicados. Last.fm solo acepta reproducciones de las dos últimas semanas aproximadamente. Con ListenBrainz pasa lo mismo: mientras el envío está en pausa o no hay token, las escuchas se guardan en el Mac y se pueden enviar después desde «Scrobbles pendientes» en la página de ListenBrainz.

- Ajustes: Last.fm › Escuchas pendientes
- Ajustes: ListenBrainz › Escuchas pendientes

<a id="feature-listenbrainz"></a>

### Sincronizar con ListenBrainz

Cada reproducción se envía a Last.fm y a ListenBrainz a partir del mismo estado de reproducción, así que ambos registros coinciden. Con Last.fm Pro, también puedes importar a ListenBrainz las reproducciones que tu iPhone registró en Last.fm. Su página también muestra tus escuchas de hoy, de los últimos 7 días y en total, y las escuchas recientes con portada. Como en la página de Last.fm, cada fila abre la página de su grabación, las escuchas seguidas de la misma canción se agrupan en una fila y con clic derecho puedes abrirla o reproducirla en tu app de música. También puedes marcar canciones con «Me encanta» en ListenBrainz, ver cuántas veces has escuchado la canción actual y consultar un mapa de calor de escucha creado con todo tu historial. También muestra las listas de tus artistas, álbumes y canciones más escuchados de los últimos 7 días, 30 días, el último año o de siempre, además de tus horas de escucha, las regiones de tus artistas y Un día como hoy, con las mismas vistas que la página de Last.fm; las listas, las horas de escucha y las regiones de tus artistas se calculan en este Mac a partir de tu historial, igual que en Last.fm. Puedes elegir qué reproductores se envían a ListenBrainz (aparte de Last.fm), enviar las escuchas guardadas en este Mac y recibir un aviso cuando ListenBrainz esté conectado a Spotify o importando desde Last.fm y las canciones se registren dos veces. El momento de envío y las canciones de menos de 30 segundos se ajustan aparte de Last.fm; el modo de coincidencia tiene las mismas opciones que Last.fm (Inteligente, Personalizado y Sin procesar) y envía el artista y el título con la misma grafía, además de los ID de grabación y artista de MusicBrainz. Puedes pausar el envío; las escuchas se guardan en este Mac y se pueden enviar después. Haz clic en el número de escucha para ver la fecha de cada una y haz clic derecho para eliminar una escucha. También avisa cuando ListenBrainz ya no importa de Spotify pero Spotify está excluido aquí. Antes de conectar, la página muestra lo que obtienes al hacerlo. Antes de enviar las escuchas pendientes, «Scrobbles pendientes» muestra cuáles se enviarán. Con las dos cuentas conectadas, puedes sincronizar a mano las escuchas que solo están en un lado; sincronizar desde Last.fm requiere Last.fm Pro y antes de sincronizar con Last.fm se pide confirmación. Cada sentido también puede sincronizarse automáticamente una vez por hora, solo con las escuchas posteriores a activarlo; si se detiene, el motivo aparece en esa fila y en la barra lateral. También puedes importar un historial de Last.fm exportado con lastfm.ghan.nl o lastfmstats.com (JSON o CSV): tras una vista previa, solo se envían las escuchas que faltan en ListenBrainz, y el archivo solo se lee en este Mac. Mientras Last.fm esté conectado y no hayas importado nada, la página te sugiere este paso. Si ListenBrainz tiene pocas escuchas, también se ofrece el importador de Last.fm del propio ListenBrainz, con cinco pasos guiados (pausar el envío, conectar, esperar a «Synced», desconectar, enviar las pendientes) y el progreso de la importación, para que nada se registre dos veces. Está en «Plataformas vinculadas».

- Desactivada por omisión
- Ajustes: ListenBrainz › Información de la cuenta
- Ajustes: ListenBrainz › Enviar escuchas a ListenBrainz
- Ajustes: ListenBrainz › Estadísticas › Escuchas recientes
- Ajustes: ListenBrainz › Estadísticas › Historial de escucha
- Ajustes: ListenBrainz › Listas › Ranking
- Ajustes: ListenBrainz › Huella › Huella de escucha
- Ajustes: ListenBrainz › Huella › Horas de escucha
- Ajustes: ListenBrainz › Huella › Regiones de artistas
- Ajustes: ListenBrainz › Huella › Un día como hoy
- Ajustes: Mostrar letra › Ventana de letra › Contenido › Origen de las estadísticas
- Ajustes: ListenBrainz › Reglas › Reglas de envío
- Ajustes: ListenBrainz › Reglas › Modo de coincidencia
- Ajustes: ListenBrainz › Reglas › Momento del envío
- Ajustes: ListenBrainz › Reglas › Enviar canciones de menos de 30 s
- Ajustes: ListenBrainz › Reglas › Reproductores que envían
- Ajustes: ListenBrainz › Reglas › Sincronizar desde Last.fm
- Ajustes: Last.fm › Reglas › Sincronizar desde ListenBrainz
- Ajustes: ListenBrainz › Reglas › Sincronizar automáticamente
- Ajustes: Last.fm › Reglas › Sincronizar automáticamente
- Ajustes: ListenBrainz › Reglas › Importar desde archivo

<a id="feature-discord"></a>

### Mostrar en Discord lo que escuchas

Tu perfil y tu lista de amigos muestran el reproductor, el título, el artista, la ilustración y una barra de progreso; al hacer clic en el título o el artista se abre su página en la web del reproductor. La línea del álbum puede mostrar la letra que se está cantando y bajo el perfil puedes añadir hasta dos botones. Puedes elegir cómo se distribuye el texto, qué reproductores cuentan, si se mantiene en pausa y qué icono lleva la ilustración; también mostrar solo el reproductor sin datos de la canción, u ocultarlo durante un tiempo.

- Desactivada por omisión
- Ajustes: Discord › Mostrar en Discord
- Ajustes: Discord › Reproductores mostrados
- Ajustes: Discord › Al pausar
- Ajustes: Discord › Ocultar temporalmente
- Ajustes: Discord › Mostrar
- Ajustes: Discord › Botones
- Ajustes: Discord › Ocultar detalles de la canción

<a id="feature-now-playing-page"></a>

### Página web «Escuchando» para compartir

Una página pública con lo que estás escuchando y tu historial, a la que puedes añadir muro de mensajes, reacciones, contador de visitas, top 10 de artistas y efecto vinilo. Basta con configurar ListenBrainz para mostrar la reproducción en directo y el historial; para lo demás, despliega un Cloudflare Worker siguiendo la guía. Está en «Laboratorio».

- Desactivada por omisión
- Ajustes: Laboratorio › Push web › Datos de conexión

<a id="feature-digests"></a>

### Resúmenes de escucha diarios, semanales, mensuales y anuales

Se envían a los canales que configures, varios a la vez si quieres: Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack o un webhook genérico. Cada canal permite previsualizar el envío y mandar una prueba; el historial de envíos muestra si cada uno llegó, y los que no llegaron se pueden reenviar. Los informes se comparan con el periodo anterior, indican qué artistas escuchaste por primera vez y cuánto tiempo escuchaste, y se adaptan al formato de cada plataforma, con la ilustración del álbum y un enlace a la lista completa. Los cuatro resúmenes tienen su propio interruptor y, con varios canales, cada uno elige a cuáles enviarse; puedes fijar la hora de envío (según la zona horaria actual de este Mac) y cuántos puestos muestra cada lista; cada canal puede usar el contenido completo, breve o de resumen, o tu propio título y cuerpo con marcadores.

- Desactivada por omisión
- Ajustes: Avisos push › Canales
- Ajustes: Avisos push › Hora de envío
- Ajustes: Avisos push › Informes de escucha
- Ajustes: Avisos push › Origen de datos
- Ajustes: Avisos push › Elementos por lista
- Ajustes: Avisos push › Informe diario de escucha
- Ajustes: Avisos push › Resumen semanal de escucha
- Ajustes: Avisos push › Resumen de escucha mensual
- Ajustes: Avisos push › Resumen de escucha anual
- Ajustes: Avisos push › Historial de envíos

<a id="section-general"></a>

## Uso diario

<a id="feature-onboarding"></a>

### Asistente del primer inicio

La primera vez que abres Lyrimuse, te guía paso a paso para elegir reproductores, vincular un navegador, decidir dónde aparece la letra y elegir un estilo para el notch, y revisa uno a uno los permisos necesarios para que concedas al momento los que falten.

<a id="feature-language"></a>

### Interfaz en chino simplificado, chino tradicional, inglés, japonés, coreano, español, francés, alemán, italiano, portugués de Brasil, vietnamita, ruso, ucraniano, tailandés, turco e hindi

Por defecto sigue al sistema, y usa el inglés si el idioma del sistema no está entre ellos; el cambio se aplica al instante, sin reiniciar.

- Ajustes: General › Aspecto e idioma › Idioma

<a id="feature-appearance"></a>

### Claro, oscuro o según el sistema

Ajustes, la ventana de letra, el Gestor de letras y el panel de la barra de menús pueden usar siempre el aspecto claro u oscuro; por defecto siguen al sistema. La letra flotante sigue siempre al sistema y el notch es siempre oscuro.

- Ajustes: General › Aspecto e idioma › Aspecto

<a id="feature-shortcuts"></a>

### Atajos de teclado globales

Puedes asignar atajos para mostrar u ocultar cada tipo de letra (o toda a la vez, útil en reuniones y al compartir pantalla), abrir la ventana de letra y el Gestor de letras, buscar letra, ajustar los tiempos, controlar la reproducción, saltar 10 segundos o de línea en línea, copiar la línea actual, marcar como favorito, cambiar al reproductor, etc. Por defecto no se usa ninguna tecla.

- Ajustes: Atajos de teclado › Abrir ajustes
- Ajustes: Atajos de teclado › Ocultar/restaurar todas las letras
- Ajustes: Atajos de teclado › Cambiar al reproductor
- Ajustes: Atajos de teclado › Abrir/cerrar panel de la barra de menús
- Ajustes: Atajos de teclado › Retroceder 10 segundos
- Ajustes: Atajos de teclado › Avanzar 10 segundos
- Ajustes: Atajos de teclado › Línea anterior
- Ajustes: Atajos de teclado › Línea siguiente
- Ajustes: Atajos de teclado › Repetir línea
- Ajustes: Atajos de teclado › Copiar línea actual

<a id="feature-deep-links"></a>

### Enlaces profundos (lyrimuse://)

Los enlaces lyrimuse:// abren cualquier página de Ajustes, la ventana de letra y el Gestor de letras, y ejecutan todas las acciones que admiten atajos (controles de reproducción, favorito, ocultar toda la letra, etc.) desde Atajos, Raycast, Alfred y herramientas similares. También abren la tarjeta para compartir letra o las novedades de esta versión, o copian la línea actual, con su traducción si quieres. Si se abren con x-callback-url desde Atajos, también pueden devolver como parámetros el título, el artista, el álbum y la línea actual. La tarjeta «Enlaces profundos» de la página «Atajos de teclado» lista todos los enlaces, listos para copiar.

- Ajustes: Atajos de teclado › Enlaces profundos

<a id="feature-settings-search"></a>

### Buscar en Ajustes

Escribe en la parte superior de la barra lateral de Ajustes para saltar al ajuste correspondiente, resaltado, incluso dentro de secciones contraídas. Admite búsquedas en chino e inglés.

<a id="feature-menu-bar-panel"></a>

### Panel de la barra de menús

Al hacer clic en el icono de la barra de menús se abre un panel inspirado en el Centro de control de macOS: una tarjeta de reproducción con ilustración, letra, progreso y controles, y mosaicos que activan o desactivan cada tipo de letra y ventana. Mantén pulsado o haz clic derecho en un mosaico para darle la vuelta y ver sus ajustes habituales. Ordénalo a tu gusto: arrastra los mosaicos para moverlos, arrastra una esquina para cambiar su tamaño y añade o quita mosaicos y botones de la barra inferior. La barra espaciadora y las flechas controlan la reproducción y ajustan el tiempo de la letra, y un atajo puede abrir el panel.

- Activada por omisión
- Ajustes: Atajos de teclado › Abrir/cerrar panel de la barra de menús
- Ajustes: Mostrar letra › Barra de menús › Panel
- Ajustes: Mostrar letra › Barra de menús › Panel › Barra inferior

<a id="feature-menu-bar-icon"></a>

### Icono de la barra de menús

12 iconos que se mueven con la música mientras suena y quedan quietos en pausa; también puede ser el icono de la app en color o la ilustración del álbum que suena, con tamaño ajustable. Las acciones habituales están en su menú.

- Activada por omisión
- Ajustes: General › Icono de la barra de menús › Icono de la barra de menús
- Ajustes: General › Icono de la barra de menús › Icono de la app
- Ajustes: General › Icono de la barra de menús › Ilustración del álbum
- Ajustes: General › Icono de la barra de menús › Tamaño del icono
- Ajustes: General › Icono de la barra de menús › Animar icono

<a id="feature-dock-icon"></a>

### Mostrar en el Dock

Si lo desactivas, solo queda el icono de la barra de menús.

- Activada por omisión
- Ajustes: General › Dock › Mostrar en el Dock

<a id="feature-dock-progress"></a>

### Progreso de reproducción en el icono del Dock

Muestra una fina barra de progreso en la parte inferior del icono del Dock mientras suena una canción.

- Desactivada por omisión
- Ajustes: General › Dock › Mostrar progreso en el icono

<a id="feature-launch-at-login"></a>

### Abrir al iniciar sesión

Abre Lyrimuse automáticamente al iniciar sesión en el Mac.

- Activada por omisión
- Ajustes: General › Inicio y notificaciones › Abrir al iniciar sesión

<a id="feature-silent-launch"></a>

### Inicio silencioso

Al abrirse no muestra ninguna ventana, solo el icono de la barra de menús.

- Desactivada por omisión
- Ajustes: General › Inicio y notificaciones › Inicio silencioso

<a id="feature-song-notifications"></a>

### Notificar al cambiar de canción

Envía una notificación del sistema con cada cambio de canción.

- Desactivada por omisión
- Ajustes: General › Inicio y notificaciones › Notificar al cambiar de canción

<a id="feature-backup"></a>

### Copia de seguridad de ajustes y paso a un Mac nuevo

Exporta todos los ajustes a un solo archivo, guardado por defecto en iCloud Drive o en la carpeta que elijas; la primera vez que abres Lyrimuse en un Mac nuevo, si encuentra una copia en iCloud, te pregunta si quieres importarla.

- Ajustes: General › Copia de seguridad y migración › Copia de seguridad de iCloud
- Ajustes: General › Copia de seguridad y migración › Archivo de ajustes

<a id="feature-updates"></a>

### Actualizaciones automáticas

Busca versiones nuevas a diario, las descarga en segundo plano y las instala y reinicia cuando la reproducción lleva un rato detenida y la pantalla está bloqueada, el salvapantallas está activo, el Mac acaba de reactivarse o no lo estás usando. En la página «Actualización de software» puedes leer las notas e instalar al momento. Con la descarga automática desactivada, un punto en el icono de la barra de menús y una notificación te avisan cuando hay una versión nueva. Tras una actualización mayor o menor, el panel de la barra de menús muestra un aviso la primera vez que lo abres; haz clic para ver las novedades.

- Activada por omisión
- Ajustes: Actualización de software › Ajustes de actualización › Comprobar automáticamente
- Ajustes: Actualización de software › Ajustes de actualización › Descargar e instalar automáticamente

<a id="feature-beta-updates"></a>

### Actualizaciones beta

Recibe antes las versiones preliminares para probar las novedades primero.

- Desactivada por omisión
- Ajustes: Actualización de software › Ajustes de actualización › Actualizaciones beta

<a id="feature-update-source"></a>

### Origen de actualizaciones

Obtén las actualizaciones de GitHub o de una réplica en Cloudflare. En Automático, en China continental se prueba primero Cloudflare y en otras regiones GitHub; si uno no responde, se consulta el otro.

- Ajustes: Actualización de software › Ajustes de actualización › Origen de actualizaciones

<a id="feature-diagnostics"></a>

### Exportar diagnóstico e informar de problemas con un clic

Empaqueta registros, informes de fallos y el estado de la app en un solo archivo, sin credenciales de cuentas ni tu nombre de usuario. «Informar de un problema» abre un issue en GitHub con la versión, el sistema y el reproductor ya incluidos.

- Ajustes: Acerca de › Diagnóstico y datos › Exportar diagnóstico
- Ajustes: Acerca de › Actualizaciones y ayuda › Informar de un problema

<a id="feature-telemetry"></a>

### Datos de uso anónimos, desactivables cuando quieras

Como máximo una vez al día, envía al servidor del propio autor la versión, el sistema, qué funciones están activadas y resúmenes de fallos, para decidir qué arreglar primero. No incluye títulos, artistas, rutas locales ni cuentas. Activado por defecto; se puede desactivar en Ajustes y en la pantalla de bienvenida del primer inicio.

- Ajustes: Acerca de › Diagnóstico y datos › Compartir datos de uso anónimos

<a id="section-all-settings"></a>

## Todos los ajustes

Todos los ajustes de la ventana Ajustes, según dónde están: 440 en total. Escribe un nombre en el campo de búsqueda de la parte superior de la barra lateral de Ajustes para ir directamente a él.

### Letra › Fuente

- **Fuentes de letras**
- **Algoritmo de coincidencia**
- **Preferir la letra del archivo de la canción**: Al reproducir un archivo local, usar primero su .lrc del mismo nombre o la letra incrustada
- **Volver a elegir tras actualizar el algoritmo**: Se reevalúa en segundo plano; puede cambiar a una versión mejor
- **Compartir letra entre entradas de una canción**: Una copia por grabación en todos los reproductores y versiones de álbum; las ediciones también se sincronizan
- **Bloquear letra elegida a mano**: La letra que eliges a mano nunca se sustituye automáticamente
- **Preparar próximas canciones**: Obtiene por adelantado la letra de las próximas canciones

### Letra › Idioma

- **Idioma de traducción**
- **Traducir si no hay traducción**: Traduce en el orden que establezcas
- **Fuentes de traducción**: Se prueban en orden, de arriba abajo
- **Idiomas de traducción**: Idiomas del sistema usados para la traducción en el dispositivo
- **Modelos de Bergamot**: Usa los modelos de traducción de Firefox, que se descargan por idioma
- **Convertir caracteres chinos**
- **Idiomas de romanización**
- **Romanización del japonés**: Romaji, o hiragana solo en los kanji
- **Posición de la romanización**: Muestra la romanización encima o debajo del texto

### Letra › Tiempos y cortes

- **Dividir líneas largas**: Las líneas demasiado largas se dividen y se muestran por partes
- **Unir líneas cortas**: Las líneas cortas contiguas se unen si caben en una línea
- **Desfase de tiempo**: Los valores positivos adelantan la letra y los negativos la retrasan
- **Transcripciones de podcasts**: Cuando un episodio de Spotify lleva anuncios insertados, escucha el audio para ajustar la transcripción
- **Letras de canciones**: Cuando la letra no coincide con la duración de la canción, o suena un videoclip o la radio, escucha el audio para ajustar la letra

### Letra › Biblioteca de letras

- **Biblioteca de letras**
- **Buscar letras que faltan**: Solo canciones sin letra o con letra en texto sin formato
- **Volver a buscar en toda la biblioteca**: Incluye canciones que ya tienen letra, salvo las editadas, calibradas e instrumentales
- **Intervalo de escaneo**: Segundos entre canciones; se recomiendan al menos 2 segundos para evitar límites de solicitudes
- **Carpeta de letras**: Los archivos existentes no se mueven al cambiar la ubicación
- **Formato de letra palabra por palabra**
- **Importar carpeta de letras**: Empareja los archivos de letra de una carpeta con las canciones de tu biblioteca, con vista previa antes de importar
- **Importación de carpetas**
- **Carpeta vigilada**: Importa los archivos de letra nuevos o modificados; las canciones con letra no cambian
- **Biblioteca de importación**: Ver y eliminar las letras importadas

### Reproductor

- **Apps de música**
- **Web**: La letra también funciona con música en un navegador. Haz clic en + para vincular el navegador que usas; la posición se lee directamente de la página, así que la letra se sincroniza al instante tras cambiar de canción
- **Otras apps**: Las apps que no aparecen arriba también pueden usarse como reproductores: una vez añadidas, sus canciones muestran letra y cuentan en tu historial de escucha
- **Añadir app…**: Elige una en Aplicaciones, sin esperar a que empiece a reproducir
- **Avisos de nuevos reproductores**

### Reproductor › Apps de música

- **Elige qué versiones detectar**

### Reproductor › Web

- **Omitir anuncios de YouTube Music**: Los anuncios que se pueden omitir se omiten en cuanto aparecen

### Reproductor › Permisos y servicios

- **Permiso de automatización**
- **Acceso total al disco**
- **Accesibilidad**
- **Open API de LX Music**: Lyrimuse lee la posición de reproducción de LX Music y ajusta su volumen mediante esta API
- **API de Pear Desktop**: Lyrimuse lee de Pear Desktop el ID y el tipo de la canción actual y la cola de reproducción a través de esta API
- **API de Aeri**
- **Motor de letras**: Lee el estado de reproducción y obtiene la letra y la ilustración

### Reproductor › Abrir y salir

- **Abrir y salir**: Solo aparecen los reproductores que seleccionaste. Con «Detección automática» activada, también aparecen los instalados en este Mac
- **Abrir reproductores al iniciar**
- **Abrir con el reproductor**
- **Salir con el reproductor**

### Mostrar letra › Letra flotante

- **Letra flotante**
- **OBS**
- **Tema**
- **Ancho**
- **Posición**
- **Restaurar valores predeterminados**: Solo restablece el tema, la fuente, los colores y la opacidad al pasar el puntero

### Mostrar letra › Letra flotante › OBS

- **Salida a OBS**: Superpón la letra en tu emisión como fuente de navegador. Ajusta su ancho y alto al tamaño del lienzo de OBS
- **URL de la fuente de navegador**
- **Tarjeta de título**: Muestra el título, el artista y la ilustración en la esquina superior izquierda
- **Permitir acceso desde la red local**: Los dispositivos de la misma red pueden conectarse con un enlace que incluye una clave de acceso
- **Enlace de acceso**
- **Enlace alternativo (dirección IP)**
- **Restablecer clave de acceso**: Los enlaces que ya compartiste dejarán de funcionar
- **Puerto**: Tras cambiarlo, actualiza la URL en OBS

### Mostrar letra › Letra flotante › Tema

- **Mis temas**

### Mostrar letra › Letra flotante › Fuente

- **Fuente**
- **Grosor**
- **Tamaño**
- **Tamaño romanización**
- **Tamaño traducción**
- **Tamaño sig. línea**

### Mostrar letra › Letra flotante › Color

- **Efecto karaoke**
- **Color del texto**
- **Contorno del texto**
- **Color del contorno**
- **Grosor del contorno**
- **Opacidad del texto**
- **Color sin cantar**
- **Color de traducción**
- **Color de fondo**
- **Fondo**
- **Estilo de vidrio**
- **Actualizar en vivo**
- **Transparencia del vidrio**
- **Desenfoque**
- **Atenuación**
- **Densidad del cristal**
- **Controles a juego con el tema**: La barra y los iconos usan los colores de fondo y de texto de la letra

### Mostrar letra › Letra flotante › Contenido

- **Romanización**
- **Traducción**
- **Línea siguiente**
- **Disposición de la línea siguiente**: Escalonado: las dos líneas al mismo tamaño, una a la izquierda y otra a la derecha; la que se acaba de cantar se sustituye por la que viene dos más adelante

### Mostrar letra › Letra flotante › Diseño

- **Alineación**
- **Líneas largas**
- **Transición de líneas**: Al cambiar de línea, la siguiente sube a su sitio. Si está desactivado, las líneas cambian al instante
- **Espaciado de romanización**
- **Espaciado de traducción**
- **Espaciado de línea siguiente**

### Mostrar letra › Letra flotante › Comportamiento

- **Bloquear posición**
- **Mantener pulsado para arrastrar**
- **Atenuar al pasar el puntero**
- **Opacidad al pasar el puntero**
- **Mostrar controles al pasar el puntero**
- **Zona para mostrar controles**
- **Ocultar en capturas**
- **Ocultar en pausa**
- **Ocultar si no hay letra**
- **Ocultar durante anuncios**
- **Ocultar en pantalla completa**
- **Mostrar título si no hay letra**

### Mostrar letra › Letra flotante › Posición

- **Mostrar en**

### Mostrar letra › Notch

- **Letra en el notch**
- **Preajustes**
- **Estilo**
- **Izquierda**
- **Derecha**
- **Ancho**
- **Ancho expandido**
- **Restaurar valores predeterminados**: No cambia el ancho ni el interruptor «Letra en el notch»

### Mostrar letra › Notch › Preajustes

- **Mis preajustes**

### Mostrar letra › Notch › Estilo

- **Altura de la isla**
- **Margen de portada**
- **Margen de onda**
- **Fondo expandido**
- **Estilo de vidrio**
- **Actualizar en vivo**
- **Transparencia del vidrio**
- **Desenfoque**
- **Atenuación**
- **Esquinas**
- **Esquinas expandidas**
- **Línea de progreso**: Muestra el progreso de reproducción cuando no está expandido

### Mostrar letra › Notch › Izquierda

- **Onda de audio**: Se muestra en un solo lado a la vez
- **Seguir la música**: Sigue el sonido del reproductor y requiere permiso para grabar el audio del sistema; solo se lee el volumen y no se guarda ningún audio

### Mostrar letra › Notch › Fila de letra

- **Ocultar letra**
- **Mostrar letra en**
- **Alineación a los lados**
- **Alineación**
- **Color de la letra**
- **Segunda línea**
- **Sin traducción**
- **Sin romanización**
- **Ver línea siguiente al expandir**
- **Altura**
- **Efecto karaoke**
- **Mostrar ilustración**
- **Posición de la ilustración**
- **Atenuar al pasar el puntero**

### Mostrar letra › Notch › Fuente

- **Fuente**
- **Grosor**
- **Tamaño**

### Mostrar letra › Notch › Expandido

- **Unir en la fila superior**
- **Botón Ocultar letra**
- **Botón Cerrar isla**
- **Letra en varias líneas**: Muestra varias líneas de letra al expandirse, con la línea actual iluminándose palabra por palabra
- **Líneas**
- **Mostrar controles de reproducción**
- **Mostrar desfase de letra**
- **Acciones rápidas**
- **Información de la canción**

### Mostrar letra › Notch › Comportamiento

- **Pantalla**
- **Contraer en pausa**
- **Ocultar en capturas**
- **Ocultar en pausa**
- **Contraer fila de letra en instrumentales y sin letra**
- **Contraer durante anuncios**
- **Ocultar en pantalla completa**
- **Mostrar en pantalla bloqueada**
- **Hitos de escucha**
- **Mostrar título al cambiar de canción**
- **Mostrar con teclas de volumen**
- **Gestos del trackpad**

### Mostrar letra › Barra de menús

- **Letra en la barra de menús**
- **Panel**
- **Restaurar valores predeterminados**: El ancho y el interruptor «Letra en la barra de menús» no cambian

### Mostrar letra › Barra de menús › Contenido

- **Mostrar**
- **Segunda línea**
- **Sin traducción**
- **Sin romanización**
- **Icono junto a la letra**: El icono se llena de abajo arriba para mostrar el progreso de reproducción, con los colores de «Color»

### Mostrar letra › Barra de menús › Diseño

- **Posición**: Centro: la letra aparece en medio de la barra de menús, sin tapar los menús de las apps, los iconos de la derecha ni el notch
- **Mostrar en**
- **Modo de ancho**: Fijo: todas las canciones usan el ancho definido Adaptable: cada canción toma su ancho de su letra, hasta el ancho definido
- **Alineación**

### Mostrar letra › Barra de menús › Color

- **Efecto karaoke**
- **Arcoíris**: La letra fluye de izquierda a derecha con los colores del arcoíris, más oscura en una barra de menús clara; los colores del sistema vuelven mientras el menú está abierto
- **Color del texto**
- **Color cantado**

### Mostrar letra › Barra de menús › Fuente

- **Fuente**
- **Grosor**
- **Tamaño**

### Mostrar letra › Barra de menús › Ancho

- **Ancho máximo**

### Mostrar letra › Barra de menús › Comportamiento

- **Mostrar controles al pasar el puntero**
- **Mostrar título si no hay letra**
- **Mantener letra en pausa**: En pausa se queda en la línea actual en lugar de contraerse al icono

### Mostrar letra › Barra de menús › Panel

- **Barra inferior**

### Mostrar letra › Actividades en directo

- **Actividades en directo**: La letra aparece en la Dynamic Island o, en los Mac que no la tienen, en la barra de menús
- **Estilo**
- **Contenido de la tarjeta**
- **Cápsula de la barra de menús**

### Mostrar letra › Actividades en directo › Contenido de la tarjeta

- **Líneas**
- **Segunda línea**
- **Ilustración**
- **Título y artista**
- **Letra**
- **Colores de la ilustración**
- **Barra de progreso**
- **Tiempo**

### Mostrar letra › Actividades en directo › Cápsula de la barra de menús

- **Izquierda**
- **Derecha**
- **Ancho**

### Mostrar letra › Touch Bar

- **Letra en la Touch Bar**
- **Restaurar valores predeterminados**: El interruptor «Letra en la Touch Bar» no cambia

### Mostrar letra › Touch Bar › Contenido

- **Segunda línea**
- **Sin traducción**
- **Sin romanización**
- **Tamaño**

### Mostrar letra › Touch Bar › Diseño

- **Alineación**
- **Control Strip**: Añade, quita o reordena los botones de brillo, volumen y otros del sistema a la derecha de la Touch Bar en Ajustes del Sistema › Teclado › Ajustes de la Touch Bar…
- **Mostrar ilustración**
- **Posición de la ilustración**
- **Mostrar controles de reproducción**: Anterior, Reproducir/Pausa y Siguiente, más un botón de ajustes
- **Posición de los controles**
- **Mostrar botón «Más»**: Tócalo para cambiar a posición de reproducción, calibración de letra, favorito, aleatorio/repetir y volumen. Se ocultan los elementos que el reproductor actual no admite
- **Ocultar Control Strip al expandir**: La letra ocupa toda la Touch Bar. Para acceder al brillo, el volumen y otros botones del sistema, contrae primero la letra
- **Ocultar botón Contraer**: El botón Contraer deja de aparecer a la izquierda de la letra. Contrae desde el extremo izquierdo de la página «Más» o con el atajo

### Mostrar letra › Touch Bar › Color

- **Efecto karaoke**
- **Color del texto**: Blanco, color de la ilustración, color personalizado o arcoíris
- **Brillo del texto atenuado**: Brillo de las palabras sin cantar y de la segunda línea

### Mostrar letra › Touch Bar › Comportamiento

- **Expandir al empezar a reproducir**: Muestra la letra al reanudar tras una pausa. Cambiar de canción durante la reproducción no la expande, y la letra que contraigas sigue contraída
- **Contraer en pausa**: Se contrae al botón de la Control Strip tras el tiempo elegido en pausa y se expande de nuevo al reanudar
- **Tiempo antes de contraer**
- **Contraer en instrumentales y sin letra**: Solo se contrae tras confirmar que no hay letra y se expande de nuevo al encontrarla. Se sigue mostrando durante la búsqueda
- **Contraer al escribir**: Se contrae mientras el cursor está en un campo de texto para mostrar los candidatos del método de entrada y las sugerencias de escritura, y se expande al salir. Requiere el permiso de «Accesibilidad»
- **Contraer en las apps elegidas**: Se contrae al cambiar a una de estas apps para mostrar su propia Touch Bar, y se expande al cambiar a otra

### Mostrar letra › Ventana de letra

- **Ventana de letra**
- **Letra web**: Mostrar la ventana de letra en un navegador web
- **Restaurar valores predeterminados**

### Mostrar letra › Ventana de letra › Contenido

- **Origen de las estadísticas**
- **Romanización**
- **Traducción**
- **Barra de progreso** (solo tamaño mini): Si se desactiva, solo aparece cuando se muestran los controles al pasar el puntero

### Mostrar letra › Ventana de letra › Letra web

- **Dirección local**
- **Permitir acceso desde la red local**: Los dispositivos de la misma red pueden conectarse con un enlace que incluye una clave de acceso
- **Permitir control remoto**: Controla la reproducción y salta a la letra desde otros dispositivos
- **Enlace de acceso**
- **Enlace alternativo (dirección IP)**
- **Restablecer clave de acceso**: Los enlaces que ya compartiste dejarán de funcionar
- **Puerto**: Tras cambiarlo, vuelve a escanear el código QR para reconectar

### Mostrar letra › Ventana de letra › Fondo

- **Fondo**: Fondo de la ventana de letra: según la ilustración, color sólido, degradado o vidrio esmerilado
- **Dirección**
- **Spotify Canvas** (solo tamaño completo): Usa el vídeo en bucle de la canción en Spotify como fondo; solo para canciones que hayas reproducido en Spotify
- **Densidad del cristal**: Densidad del material de cristal esmerilado (cinco niveles)
- **Color inferior**

### Mostrar letra › Ventana de letra › Fuente

- **Tamaño** (solo tamaño mini): Tamaño máximo del texto de la letra en tamaño mini
- **Fuente**: Fuente de la ventana de letra (texto, traducción y romanización)
- **Grosor**
- **Escala del texto** (solo tamaño completo): Amplía o reduce el tamaño de letra que se ajusta a la ventana, también en la letra web
- **Tamaño romanización** (solo tamaño completo)
- **Tamaño traducción** (solo tamaño completo)
- **Fuente de romanización** (solo tamaño completo)
- **Fuente de traducción** (solo tamaño completo)
- **Grosor de romanización** (solo tamaño completo): «Como la letra» usa dos grosores menos que la letra
- **Grosor de traducción** (solo tamaño completo): «Como la letra» usa un grosor menos que la letra

### Mostrar letra › Ventana de letra › Diseño

- **Líneas largas** (solo tamaño mini): Si las líneas largas se ajustan o se desplazan en el tamaño mini
- **Diseño de la letra** (solo tamaño mini): Una línea: solo la línea actual Dos líneas: la actual y la siguiente Varias líneas: una página de letra con desplazamiento, como en el tamaño completo
- **Interlineado** (solo tamaño completo)
- **Espaciado de romanización** (solo tamaño completo)
- **Espaciado de traducción** (solo tamaño completo)
- **Alineación** (solo tamaño completo): Alineación de la letra en tamaño completo; «Auto» sigue las voces del dueto
- **Tamaño de los controles** (solo tamaño completo): Agranda los controles de reproducción y otros botones, también en la letra web
- **Tamaño del título** (solo tamaño completo): Agranda el título y el artista, también en la letra web

### Mostrar letra › Ventana de letra › Comportamiento

- **Mostrar controles al pasar el puntero** (solo tamaño mini)
- **Atenuar al pasar el puntero** (solo tamaño mini)
- **Dejar pasar clics al atenuarse** (solo tamaño mini): Al atenuarse, los clics pasan a la ventana de abajo. Mantén pulsada ⌥ para volverla opaca e interactuar
- **Ocultar en capturas** (solo tamaño mini)
- **Ocultar en pausa** (solo tamaño mini)
- **Ocultar si no hay letra** (solo tamaño mini)
- **Ocultar durante anuncios** (solo tamaño mini)
- **Ocultar en pantalla completa** (solo tamaño mini)

### Mostrar letra › Ventana de letra › Color

- **Efecto karaoke**
- **Color del texto**: Color del texto de la ventana de letra. «Auto» alterna entre claro y oscuro según el brillo del fondo
- **Color personalizado**
- **Color cantado**
- **Resaltado HDR** (solo tamaño completo): Ilumina la parte cantada en pantallas HDR. Consume más energía al activarlo
- **Color de romanización** (solo tamaño completo)
- **Color de traducción** (solo tamaño completo)

### Mostrar letra › Ventana de letra › Profundidad

- **Atenuar sin cantar** (solo tamaño completo): Cuánto más tenues se ven las líneas aún sin cantar que la actual
- **Atenuar cantado** (solo tamaño completo): Cuánto más tenues se ven las líneas ya cantadas que la actual
- **Desenfoque** (solo tamaño completo)

### Mostrar letra › Ventana de letra › Encabezado

- **Título** (solo tamaño mini): Muestra el título, el artista y el álbum arriba en el tamaño mini
- **Artista** (solo tamaño mini)
- **Álbum** (solo tamaño mini)
- **Ilustración** (solo tamaño mini): La miniatura de la ilustración junto a la información superior del tamaño mini
- **Tiempo** (solo tamaño mini): Muestra el tiempo transcurrido y la duración arriba en el tamaño mini
- **Ancho** (solo tamaño mini): Cuánto ancho de la ventana ocupa el encabezado del tamaño mini
- **Altura** (solo tamaño mini): Cuánta altura de la ventana ocupa el encabezado del tamaño mini; el texto y la ilustración se escalan con él

### Mostrar letra › Ventana de letra › Ilustración

- **Ilustración animada** (solo tamaño completo): Solo en algunos álbumes; se pausa en modo de bajo consumo o con «Reducir movimiento» activado
- **Fuente** (solo tamaño completo)
- **Caché de ilustraciones animadas** (solo tamaño completo): Espacio en disco que ocupan las ilustraciones animadas descargadas; lo que borres se volverá a descargar la próxima vez que se muestre

### Atajos de teclado

- **Enlaces profundos**: Ábrelos desde Atajos, Raycast, Alfred y herramientas similares. Pasa el puntero sobre un atajo de arriba para copiar el enlace de esa acción
- **Mostrar/ocultar letra flotante**
- **Mostrar/ocultar letra en el notch**
- **Echar un vistazo al notch**
- **Alternar letra en la barra de menús**
- **Expandir/contraer letra de la Touch Bar**
- **Ocultar/restaurar todas las letras**
- **(Des)bloquear posición**
- **Mostrar/ocultar traducción**
- **Mostrar/ocultar romanización**
- **Aumentar tamaño de la letra flotante**
- **Reducir tamaño de la letra flotante**
- **Abrir gestor de letras**
- **Abrir ventana de letra**
- **Cambiar a tamaño mini/completo**
- **Buscar letra**
- **Abrir ajustes**
- **Cambiar al reproductor**
- **Abrir/cerrar panel de la barra de menús**
- **Adelantar letra**
- **Retrasar letra**
- **Restablecer desfase de la letra**
- **Incremento**: Cantidad por pulsación
- **Reproducir/Pausa**
- **Añadir/quitar de favoritos**
- **Canción anterior**
- **Canción siguiente**
- **Retroceder 10 segundos**
- **Avanzar 10 segundos**
- **Línea anterior**
- **Línea siguiente**
- **Repetir línea**
- **Copiar línea actual**

### General › Icono de la barra de menús

- **Icono de la barra de menús**
- **Icono de la app**
- **Ilustración del álbum**
- **Tamaño del icono**
- **Animar icono**

### General › Dock

- **Mostrar en el Dock**
- **Mostrar progreso en el icono**

### General › Aspecto e idioma

- **Aspecto**: Colores de Ajustes, la ventana de letra, el gestor de letras y el panel de la barra de menús
- **Idioma**

### General › Inicio y notificaciones

- **Abrir al iniciar sesión**
- **Inicio silencioso**
- **Notificar al cambiar de canción**

### General › Red

- **Proxy**

### General › Copia de seguridad y migración

- **Copia de seguridad de iCloud**
- **Archivo de ajustes**: Incluye credenciales en texto sin cifrar. Exporta los ajustes y la biblioteca de letras como dos archivos; al importar se sustituyen todos los ajustes
- **Borrar todos los ajustes**: Solo borra los ajustes de este Mac; las copias de seguridad y los archivos exportados se conservan. No se puede deshacer

### Laboratorio

- **Escribir automáticamente en los archivos de canciones**: Al reproducir una canción local, escribe la letra elegida en el archivo
- **Sobrescribir la letra escrita por otras apps**: Antes de reemplazarla, se guarda una copia de la letra existente
- **Fuentes de letras personalizadas**: Busca letras con scripts que añades tú

### Laboratorio › Fuentes de letras personalizadas

- **Buscar actualizaciones automáticamente**: Busca una vez al día; si hay una versión nueva, tú decides si actualizar

### Actualización de software

- **Actualización de software**

### Actualización de software › Ajustes de actualización

- **Comprobar automáticamente**: Busca una nueva versión una vez al día
- **Descargar e instalar automáticamente**: Se descarga en segundo plano y se instala cuando no estás usando el Mac
- **Actualizaciones beta**: Versiones preliminares; pueden ser inestables
- **Origen de actualizaciones**

### Acerca de › Actualizaciones y ayuda

- **Informar de un problema**: Abre una incidencia en GitHub con tu versión, macOS y reproductor ya incluidos
- **Obtener ayuda**: Pregunta en la categoría Q&A de GitHub Discussions
- **Lista de funciones**: Todas las funciones, dónde encontrarlas en Ajustes y su estado predeterminado

### Acerca de

- **Sitio web**
- **Comunidad de Discord**: Charla con otros usuarios, haz preguntas o sugiere funciones
- **Grupo de Telegram**: Charla con otros usuarios, haz preguntas o sugiere funciones
- **Grupo de QQ**: Charla con otros usuarios, haz preguntas o sugiere funciones
- **Aviso de copyright**
- **Licencias de terceros**: Componentes y diccionarios de código abierto
- **Licencia de código abierto**: GPL-3.0

### Acerca de › Diagnóstico y datos

- **Exportar diagnóstico**: Registros, informes de fallos y estado de la app en un solo archivo, sin credenciales de cuentas. Incluye nombres de pistas y rutas locales, así que revísalo antes de publicarlo
- **Registro de actividad**: El registro sin procesar del motor de letras, para resolver problemas por tu cuenta
- **Carpeta de datos**: Texto sin formato. No incluye credenciales de cuentas, aspecto ni atajos; para migrarlo todo, usa «Copia de seguridad y migración»
- **Compartir datos de uso anónimos**: Ayuda a mejorar Lyrimuse: versión, sistema, funciones usadas, rendimiento e informes de fallos. Nunca títulos de canciones ni cuentas
- **Caché**: Ilustraciones y consultas que se pueden volver a obtener

### ListenBrainz

- **Información de la cuenta**
- **Enviar escuchas a ListenBrainz**
- **Escuchas pendientes**

### ListenBrainz › Estadísticas

- **Escuchas recientes**
- **Historial de escucha**: El progreso de la sincronización aparece en la cabecera de la página; haz clic secundario en la tarjeta de estadísticas para volver a cargarlas

### ListenBrainz › Listas

- **Ranking**

### ListenBrainz › Huella

- **Huella de escucha**
- **Horas de escucha**
- **Regiones de artistas**
- **Un día como hoy**

### ListenBrainz › Reglas

- **Reglas de envío**
- **Modo de coincidencia**
- **Título**
- **Artista**
- **Momento del envío**
- **Enviar canciones de menos de 30 s**
- **Reproductores que envían**
- **Sincronizar desde Last.fm**
- **Sincronizar automáticamente**
- **Importar desde archivo**: Añade las escuchas que no están en ListenBrainz desde un JSON o CSV exportado con un sitio de exportación; el archivo solo se lee en este Mac

### Last.fm

- **Información de la cuenta**
- **Hacer scrobble en Last.fm**
- **Escuchas pendientes**

### Last.fm › Estadísticas

- **Scrobbles recientes**

### Last.fm › Listas

- **Ranking**

### Last.fm › Huella

- **Huella de escucha**
- **Horas de escucha**
- **Regiones de artistas**
- **Un día como hoy**

### Last.fm › Reglas

- **Reglas de scrobble**
- **Modo de coincidencia**
- **Título**
- **Artista**
- **Momento del scrobble**
- **Hacer scrobble de canciones de menos de 30 s**
- **Reproductores para scrobble**
- **Sincronizar desde ListenBrainz**
- **Sincronizar automáticamente**

### Laboratorio › Push web

- **Datos de conexión**

### Avisos push

- **Canales**: Los informes de escucha van a todos los canales activados. Si tienes varios, elige los canales de cada informe en «Informes de escucha», más abajo. Haz clic en una fila para editarla o enviar una prueba; clic secundario para eliminarla
- **Hora de envío**
- **Informes de escucha**
- **Origen de datos**
- **Elementos por lista**: Cuántos artistas, álbumes y canciones principales mostrar
- **Resumen semanal de escucha**
- **Informe diario de escucha**
- **Resumen de escucha mensual**
- **Resumen de escucha anual**
- **Historial de envíos**

### Discord

- **Mostrar en Discord**: Si está activado, la canción que escuchas se muestra en tu perfil de Discord y en la lista de amigos. Si tus amigos no la ven, ve a Ajustes de usuario › Privacidad de actividad en Discord y activa compartir la actividad
- **Mostrar**
- **Tras “Escuchando”**: El “××” de “Escuchando ××” en tu perfil. Discord en iOS y en la web lo ignora y sigue mostrando el reproductor Con «Título» o «Artista» aquí, «Debajo de tu nombre» no puede mostrar el reproductor
- **Debajo de tu nombre**: Discord solo puede mostrar bajo tu nombre la primera línea, la segunda o lo que sigue a “Escuchando”. Si ni el título ni el artista están en uno de esos sitios, esa opción no está disponible
- **Insignia en la ilustración**
- **Al pausar**
- **Datos de la canción**
- **Texto de estado**
- **Ilustración y progreso**
- **Etiquetar artista y álbum**: Añade “de” antes del artista y “en” antes del álbum. No se añade si el título y el artista comparten línea
- **Botones**
- **Botón personalizado**
- **«Escuchar en el reproductor»**: Abre la página de esta canción en la web del reproductor actual, igual que hacer clic en el título. Se oculta si no hay página
- **«Obtener Lyrimuse»**
- **Privacidad**
- **Ocultar temporalmente**
- **Ocultar detalles de la canción**: Solo muestra el reproductor que usas y el progreso. No se envían el título, el artista, el álbum, la letra, los enlaces ni el botón «Escuchar en el reproductor»
- **Mostrar barra de progreso**: Si se desactiva, no hay barra de progreso; Discord muestra el tiempo transcurrido, que no se puede desactivar
- **Reproductores mostrados**
