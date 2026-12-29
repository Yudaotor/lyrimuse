<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Icono de Lyrimuse">

# Lyrimuse

**La letra en el escritorio, reinventada para Mac.**

[![Descargar](https://img.shields.io/badge/Descargar-%C3%9Altima%20versi%C3%B3n-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-Instala%20con%20un%20comando-555?style=for-the-badge&logo=homebrew&logoColor=white)](#cómo-empezar) [![Sitio web](https://img.shields.io/badge/Sitio%20web-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/es/)

**Idioma / Language:** [English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | **Español** | [Français](README.fr.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português (Brasil)](README.pt-BR.md) | [Tiếng Việt](README.vi.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | [Türkçe](README.tr.md) | [हिन्दी](README.hi.md) | [Bahasa Indonesia](README.id.md)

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

<p align="center">Si te gusta Lyrimuse, dale una <a href="https://github.com/Yudaotor/lyrimuse">estrella</a> ⭐ para que más gente lo descubra</p>

<p align="center"><a href="#funciones">Funciones</a> · <a href="#cómo-empezar">Instalación</a> · <a href="#preguntas-frecuentes">Preguntas frecuentes</a> · <a href="#solución-de-problemas">Solución de problemas</a> · <a href="#desinstalación">Desinstalación</a> · <a href="#licencia-y-derechos-de-autor">Privacidad y derechos de autor</a></p>

Lyrimuse es una app de código abierto que muestra la letra de las canciones en el escritorio de macOS. Vive en la barra de menús y resalta la letra palabra por palabra mientras suena la canción: flotando siempre por encima de tus ventanas, en la barra de menús, en una cápsula al estilo Dynamic Island bajo el notch, en la Touch Bar o en una ventana de letra completa. Funciona con 31 reproductores, entre ellos Apple Music, Spotify, Amazon Music y Kaset, la app de YouTube Music, además de reproductores web en tu navegador, y elige la mejor coincidencia entre dieciocho fuentes de letras, con traducción y romanización cuando las quieras. También mantiene un perfil de escucha de Last.fm y hace scrobble de lo que escuchas.

**¿Vienes de LyricsX?** No ha tenido ninguna versión nueva desde abril de 2022. Lyrimuse cubre lo que hacía, sigue recibiendo actualizaciones y añade compatibilidad con reproductores chinos, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead y reproductores web. Para más detalles, consulta la [comparación con LyricsX y Lyric Fever](docs/lyrics-apps-comparison.md), con los datos verificados.

**Instálalo** con Homebrew, en Apple Silicon o Intel. Además, se encarga por ti del aviso de Gatekeeper del primer inicio. ¿Prefieres descargarlo tú mismo? Descarga la [última versión](https://github.com/Yudaotor/lyrimuse/releases/latest) y consulta [Cómo empezar](#cómo-empezar).

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.es.jpg">
  <img src="docs/images/hero-surfaces.es.jpg" alt="Formas de mostrar la letra en Lyrimuse: ventana de letra al estilo Apple Music, cápsula al estilo Dynamic Island, letra flotante con resaltado palabra por palabra, letra en la barra de menús y letra en la Touch Bar">
</picture>

<p align="center"><sub>Cinco formas de mostrar la letra: la ventana de letra, la cápsula al estilo Dynamic Island, la letra flotante con resaltado palabra por palabra, la barra de menús y la Touch Bar</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Motor de letras de Lyrimuse: gestor de letras y panel de decisión de cada canción con la puntuación de cada candidata">
<p align="center"><sub>El gestor de letras y el panel que explica por qué una canción tiene la letra que tiene, con la puntuación de cada candidata</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Perfil de escucha de Lyrimuse: estadísticas de Last.fm, rankings, resumen de escucha en reposo y mapa de calor anual de escucha">
<p align="center"><sub>Tus cifras y rankings de Last.fm, el resumen que ves cuando no suena nada y un mapa de calor de tu año al estilo de GitHub</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Ajustes de Lyrimuse: editores con vista previa en directo, selector de varios reproductores con reproductores web y letra en la Touch Bar">
<p align="center"><sub>La letra flotante y la Dynamic Island muestran una vista previa en directo mientras las ajustas, puedes elegir más de un reproductor y la Touch Bar también muestra la letra</sub></p>

## Funciones

> Dónde está cada función en Ajustes y si está activada o desactivada tras instalar: consulta la **[lista de funciones](docs/feature-list.es.md)**.

### Letra palabra por palabra sincronizada y encontrada automáticamente
- **Resaltado palabra por palabra** que sigue el ritmo de la canción mientras suena.
- **Dieciocho fuentes de letras, en las que busca por ti**: NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB, LyricFind (a través de YouTube Music), Deezer, AMLL (una base de datos de letras palabra por palabra revisadas a mano), Soda Music (con su propia sincronización palabra por palabra), VIBE y Genie (ambas fuertes en canciones coreanas), PetitLyrics (fuerte en canciones japonesas), Zing MP3 (fuerte en canciones vietnamitas), Megalobiz (letras sincronizadas por sus usuarios, solo para las canciones que escuchas), Better Lyrics (caché pública de letras de una extensión de navegador de código abierto), Unison (la base de datos de letras abierta creada por su comunidad) y las letras de Apple Music si conectas tu cuenta en Ajustes. Las letras de Apple Music requieren suscripción, y muchas de sus canciones tienen sincronización por palabra. Nunca tienes que buscar tú.
- **Traducción y romanización** bajo la letra original. Si la fuente tiene una traducción de la comunidad, recibes esa. Si no, activa «Traducir si no hay traducción» en Ajustes (está desactivada por defecto) y tu Mac traduce la letra con el framework Translation de Apple, así que nunca sale de tu equipo; cuando eso no es posible, entra un traductor online. En «Fuentes de traducción» eliges qué traductores se usan y en qué orden; la lista también incluye Bergamot, que traduce en tu Mac, Microsoft, DeepL, Niutrans y Google con tu propia clave de API, y el modelo de IA que conectes. Hay 20 idiomas de destino. La romanización se decide línea a línea: una canción china con una línea en japonés recibe la lectura solo en esa línea, no pinyin en todo lo demás. Las canciones en cantonés reciben Jyutping que entiende palabras completas. Las canciones en min nan reciben la lectura que da la fuente o, si no la hay, Tâi-lô. Para el japonés puedes elegir furigana: hiragana solo sobre los kanji, útil si aprendes japonés con canciones. Otros dieciocho idiomas, entre ellos ruso, tailandés, griego e hindi, también reciben lectura, según la romanización oficial de cada idioma o una norma ISO. Las lecturas por palabra, como el furigana, el pinyin o el Jyutping, van debajo del texto, o encima si pones «Posición de la romanización» en «Encima».
- **Dúos separados por cantante.** Cuando la fuente (o una entrada de AMLL) indica quién canta cada línea, cada parte se muestra por separado en lugar de juntar dos voces en un solo bloque.
- **Los detalles de Apple Music en la ventana de letra**: los coros en su propia línea bajo la principal, las líneas de dúo que se solapan iluminadas a la vez hasta que terminan ambas, y las palabras inglesas largas y sostenidas que crecen y brillan como en Apple Music.
- **Chino simplificado o tradicional** para la letra, independiente del idioma de la propia app.
- **Gestor de letras**, para cuando quieras poner orden. Explora, edita, elimina o vuelve a buscar la letra de cualquier canción, elimina muchas a la vez y limpia las entradas vacías que dejan los anuncios y los pódcasts. Si la sincronización de una canción no cuadra, desplaza solo esa canción. Un botón vuelve a intentarlo con todas las canciones que aún no tienen letra, y un reescaneo completo vuelve a elegir la letra de toda tu biblioteca con las reglas de coincidencia actuales. Lo que hayas corregido a mano no se toca. El filtro «Poco fiable» reúne las letras emparejadas automáticamente con la puntuación más baja, para que las revises una a una. También puedes importar archivos .lrc o una carpeta entera, incluso de canciones que aún no has escuchado, o dejar que vigile una carpeta. Mientras suena un archivo local MP3, M4A, FLAC u otro formato de audio, también puede escribir la letra en el archivo para que otros reproductores la muestren.
- **Una canción, una letra.** La misma canción reproducida en distintos reproductores o de distintas ediciones se reconoce como una sola: sus entradas comparten la letra y tus ediciones a mano, y sus reproducciones se suman. «Entradas de esta canción», en el gestor de letras, las compara línea a línea y separa la que se asignó por error.
- **Corrige la letra desde la ventana de letra.** Busca otras letras, vuelve a buscar la coincidencia de la canción o edítala en tu propio editor de texto. Al editar una letra palabra por palabra solo cambian las palabras, así que cada palabra conserva su sincronización.
- **Funciona sin conexión** con cualquier canción cuya letra ya esté en caché.

### Perfil de escucha y scrobble: Last.fm y ListenBrainz
- **Un perfil de escucha completo.** Conecta Last.fm con un clic desde la fila de Last.fm en la parte superior de la barra lateral de Ajustes (sin solicitar ninguna API Key ni copiar y pegar ningún token), o ListenBrainz pegando su token, y tendrás los totales de hoy, de los últimos 7 días y de siempre, lo que suena ahora mismo y tus reproducciones recientes con portada, cada una con un corazón para marcarla como «Me encanta» en ese servicio (o quitarlo). La ventana de letra, la cápsula y la Letra web pueden mostrar qué escucha de la canción es esta. Por defecto, cada reproducción se envía a Last.fm como la canción que le corresponde en su catálogo, de modo que los créditos de dúo, las grafías en chino simplificado o tradicional y coletillas como « - Single» o «(Remastered)» acaban en la página real de la canción; cambia a «Sin procesar» en Ajustes para enviar exactamente lo que informó el reproductor. ListenBrainz tiene el mismo modo de coincidencia: envía el artista y el título con la misma grafía que a Last.fm y añade los ID de MusicBrainz ([cómo funciona el scrobble](docs/scrobbling.es.md)).
- **Artistas, álbumes y canciones más escuchados** de los últimos 7 días, 30 días, del año o de siempre, tanto en Last.fm como en ListenBrainz, cada uno con cuánto ha subido o bajado respecto al periodo anterior. Las listas de ListenBrainz se calculan en tu Mac a partir de tu historial de escucha, igual que las cuenta Last.fm. Haz clic en un artista para ver las canciones suyas que más escuchas.
- **Huella**, una pestaña propia en las páginas de los dos servicios. Empieza con tus totales acumulados: cuántos días han pasado desde tu primer scrobble, en cuántos hubo reproducciones y la media diaria, tu mejor día, tu racha actual y la más larga, lo que llevas de año frente al mismo tramo de un año anterior y cuánto te falta para el siguiente hito redondo. Debajo vienen un mapa de calor del año al estilo de GitHub (haz clic en un día para ver qué escuchaste más), cuándo escuchas por hora y día de la semana, de dónde son tus artistas favoritos y «Un día como hoy», con lo que escuchaste en esta fecha en años anteriores.
- **Cada reproducción se guarda primero en tu Mac**, incluso antes de conectar Last.fm. Conéctalo más tarde y envía con un clic las de más o menos las dos últimas semanas (Last.fm no acepta reproducciones más antiguas). Las reproducciones que tu Mac guardó mientras el envío a ListenBrainz estaba en pausa o sin conectar también se pueden enviar desde la página de ListenBrainz.
- **Tú decides cuándo cuenta una reproducción**: al 50 %, como hace Last.fm por defecto, al 75 % o al 90 %, o solo cuando la canción termina de verdad, y si cuentan las canciones de menos de 30 segundos. Last.fm y ListenBrainz tienen cada uno su propio ajuste para ambas cosas. También puedes dejar un reproductor fuera de cualquiera de los dos servicios, para que sus reproducciones nunca aparezcan en ese historial.
- **El mismo historial aparece en la ventana de letra** cuando no suena nada, así que ves un resumen en lugar de una pantalla vacía (más sobre eso abajo). Con los dos servicios conectados, «Origen de las estadísticas» elige de cuál sale.

### Letra flotante, letra en la barra de menús, Dynamic Island, Touch Bar o una ventana de letra completa
- **Usa varios reproductores o deja que elija.** Apple Music, Spotify y Kaset se leen con acceso de automatización. QQ Music, NetEase Cloud Music, Kugou Music (también su app para iPad y Kugou Concept en los Mac con Apple Silicon), Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music y LX Music se leen a través de MediaRemote de macOS y no necesitan ningún permiso. Activa la combinación que quieras en Ajustes, o déjalo en detección automática y seguirá lo que macOS muestre como «En reproducción».
- **La radio de Apple Music también funciona.** La letra sigue cada canción de una emisora. Mientras habla el locutor, ves el nombre y el logotipo de la emisora, no la canción anterior. La radio tiene su propio desfase de sincronización, así que puedes ajustar una emisora una vez y olvidarte.
- **Y los reproductores de tu navegador.** Vincula tu navegador una vez y YouTube Music o Spotify Web funcionan como cualquier otro reproductor, con la letra sincronizada con la propia barra de progreso de la página. También cuentan YouTube Music y Spotify instalados como apps desde Chrome, Edge o Brave. Una prueba de un clic te dice de antemano si el navegador se puede controlar. Firefox, Zen y otros navegadores basados en Firefox también funcionan si instalas la [extensión de Lyrimuse](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/). Durante un anuncio, la cápsula se vuelve negra y muestra cuánto falta y qué anuncio es de cuántos. Los anuncios de YouTube Music tienen un botón para saltarlos, o pueden saltarse automáticamente.
- **Elige cómo quieres verla**, en cualquier combinación o en ninguna:
  - una letra flotante en el escritorio que puedes arrastrar a cualquier sitio, o fijar arriba en el centro o justo encima del Dock, y que se mantiene por encima de los juegos a pantalla completa sin bordes;
  - una cápsula al estilo Dynamic Island en la parte superior de la pantalla. Empieza con un estilo predefinido (Predeterminado, Minimalista, Al ras o Completo) o guarda el tuyo, y con «Mostrar letra en» pon la letra bajo el notch, en las orejas a cada lado, en el centro de la fila de la barra de menús o en ningún sitio. Puede mostrar la portada del álbum y difuminarla detrás de la cápsula, atenuar la fila de la letra para que los clics pasen a través y mostrarse en la pantalla bloqueada si lo activas. Desplegada, tiene una fila de botones de acción rápida que colocas a tu gusto, o que añades, quitas y mueves ahí mismo manteniendo pulsado o con clic derecho; uno de ellos, «Abrir panel de la barra de menús», abre el panel justo debajo de la cápsula. Haz clic en su onda de audio para cambiar el dispositivo de salida y ajustar el volumen;
  - la Touch Bar de un MacBook Pro que la tenga, con la línea desplazándose a medida que se canta, y además la portada del álbum y los controles de reproducción si los quieres, y se aparta mientras escribes para que se vean las sugerencias de escritura;
  - una ventana de letra redimensionable inspirada en la página de letras de Apple Music, con dos columnas, una portada difuminada de fondo, toda la canción desplazándose hasta la línea actual, la portada animada cuando Apple Music tiene una para el disco, y el vídeo en bucle de Spotify Canvas de la canción como fondo cuando lo tiene. Las palabras se rellenan a medida que se cantan, con el grosor, el color de lo cantado y la alineación que elijas, y el «Resaltado HDR» puede iluminar la parte cantada por encima del blanco en una pantalla HDR. Los reguladores «Escala del texto», «Espaciado», «Atenuar sin cantar» y «Desenfoque» deciden el tamaño de las líneas, su separación y cuánto se apagan y difuminan las que no se están cantando, y la romanización y la traducción pueden tener cada una su propia fuente, grosor y color.
- **Letra en la barra de menús (modo texto).** La línea actual aparece directamente en la barra de menús. Las líneas largas se desplazan en lugar de cortarse a la mitad (puedes volver a cortarlas). Una segunda fila puede mostrar la línea siguiente, la traducción o la romanización, y la cápsula puede hacer lo mismo.
- **Un panel en la barra de menús que organizas como el Centro de control.** Haz clic en el icono de la barra de menús para ver la canción, los controles de reproducción y una cuadrícula de módulos. Arrastra, cambia de tamaño, añade o quita módulos, mantén pulsado uno para ver sus ajustes y reordena la barra inferior. También puedes colocar los módulos desde Ajustes. Un atajo abre el panel, y también se maneja con el teclado.
- **Arrastra la barra de progreso para saltar** a otro punto, en la ventana de letra y en la cápsula.
- **Aleatorio, repetir, «Favorito» y volumen** directamente en la ventana de letra, siempre que el reproductor lo permita: Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Bodian Music, Amazon Music y YouTube Music en el navegador admiten algunos o todos, y NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music y LX Music tienen «Favorito». «Favorito» también está en la cápsula expandida y puede tener un atajo.
- **Abre la canción donde está**, desde el menú «⋯» o el panel de información. Apple Music la abre en la app, Spotify salta a la canción que está sonando y KKBOX abre la canción, el álbum o el artista en su propia app. QQ Music, Soda Music, Spotify, Amazon Music y YouTube Music (cuando lo escuchas en Kaset) abren la página web de la canción, el álbum o el artista, y NetEase Cloud Music abre la página de la canción. Lyrimuse encontró el enlace al buscar la letra o lo leyó de los propios datos del reproductor en tu Mac, así que no hay nada que buscar.
- **Cuando no suena nada**, la ventana de letra muestra los totales de hoy y de esta semana, una tarjeta de «Un día como hoy» y tus reproducciones recientes con portada, cada una con un enlace a la página de su álbum o artista en Apple Music.
- **Una ventana de letra mini**: una tarjeta pequeña que muestra una línea, dos líneas o toda la letra desplazándose, con su propio fondo, color de texto, fuente, grosor y color de lo cantado; el karaoke palabra por palabra se puede desactivar solo para ella.
- **Letra web en tu teléfono, tableta o directo.** Abre la ventana de letra en un navegador de otro dispositivo y úsala como segunda pantalla, con controles de reproducción y toque para saltar si lo permites. «Salida a OBS» pone la letra flotante en tu directo como fuente de navegador transparente. Ambas se quedan en este Mac hasta que permitas el acceso desde la red local, y los demás dispositivos se conectan escaneando un código QR.
- **Notas de la canción, notas del álbum y biografías de artistas.** Haz clic en el título, el artista o el nombre del álbum en la ventana de letra o en la cápsula expandida para leer sobre ellos. Las notas del álbum y las biografías de artistas vienen de Apple Music o, cuando no tiene nada, de Soda Music (canciones reproducidas en Soda Music, solo con la interfaz en chino), Kugou Music (canciones reproducidas en Kugou Music, solo con la interfaz en chino), NetEase Cloud Music (solo con la interfaz en chino), los artículos de Wikipedia que muestra YouTube Music (en el idioma de la interfaz) o Last.fm; las notas de la canción vienen de QQ Music (solo con la interfaz en chino) o de Last.fm.
- **Dale el aspecto que te guste**: la fuente (la del sistema o tus propios archivos .ttf / .otf), el tamaño, los colores de texto, fondo y sombra, temas guardados o un color tomado de la portada del álbum actual, y el ancho de la letra flotante, además de un arcoíris que fluye por la letra.
- **Oculta en capturas, grabaciones y pantallas compartidas.** Tú la sigues viendo. Nadie más.
- **Se oculta cuando pausas**, para no quedarse en el escritorio sin hacer nada. También puede apartarse en los instrumentales, las canciones sin letra y las apps a pantalla completa, y la letra flotante puede seguirte a la pantalla de la ventana que estés usando.

### Detalles del día a día
- **Inglés, chino simplificado, chino tradicional, japonés, coreano, español, francés, alemán, italiano, portugués de Brasil, vietnamita, ruso, ucraniano, tailandés, turco y hindi**, y el cambio se aplica al instante, sin reiniciar. ¿Has visto una traducción torpe? Los pull requests son bienvenidos; cada idioma tiene una guía de estilo en `lyrimuse/Localization/`.
- **Liquid Glass en macOS 26.** Ajustes, el panel de la barra de menús, la ventana de letra, el gestor de letras y el asistente de configuración usan este diseño, y la mayoría pueden quedarse en modo claro u oscuro en lugar de seguir al sistema.
- **Atajos de teclado** para cada acción, desde ocultar toda la letra hasta marcar la canción como favorita. No viene ninguno configurado, así que tú eliges las teclas. Cada acción tiene además un enlace `lyrimuse://` que puedes llamar desde Atajos, Raycast o Alfred, y desde Atajos un enlace puede devolver la canción que está sonando ([URL Scheme](docs/url-scheme.es.md)).
- **Búsqueda en Ajustes.** Escribe en la barra lateral y se desplaza hasta la fila que coincide y la resalta, abriendo un grupo plegado si hace falta.
- **Se actualiza solo.** Busca actualizaciones por su cuenta o cuando se lo pides desde la barra de menús. Las actualizaciones se instalan desde la página «Actualización de software» de Ajustes, con las notas de la versión y el progreso ahí mismo, y puedes apuntarte a las versiones beta. Una actualización descargada se instala sola cuando no estás delante del Mac y no suena nada, y si pasa un día sin instalarse, o sale una versión nueva con la descarga automática desactivada, aparece un punto en el icono de la barra de menús y una notificación te avisa.
- **Se abre junto con tus reproductores**, por reproductor y en cualquier sentido: ábrelos cuando se abra Lyrimuse, abre Lyrimuse cuando se abran ellos y, si quieres, cierra Lyrimuse cuando se hayan cerrado todos los reproductores que sigue.
- **«Inicio silencioso»**, si prefieres que arranque sin ninguna ventana, solo con el icono de la barra de menús.
- **¿Te cambias de Mac?** Exporta toda tu configuración e impórtala allí. Si algo va mal, también puedes exportar un diagnóstico con un clic.

### Extras opcionales

<details>
<summary>ListenBrainz, estado en Discord, una página «en reproducción» para compartir y resúmenes diarios, semanales, mensuales y anuales</summary>

Todo esto está desactivado hasta que lo actives en Ajustes:

- **Haz scrobble también en [ListenBrainz](https://listenbrainz.org).** Cada reproducción va a los dos servicios a partir de la misma lectura de tu reproductor, así que los dos historiales coinciden. Con Last.fm Pro, las reproducciones de tu iPhone (registradas a través de Last.fm) también se copian a ListenBrainz, de modo que acabas con un solo historial para ambos dispositivos en lugar de dos. También puedes importar tu historial de Last.fm desde un archivo exportado. Su página tiene las mismas estadísticas, listas y huella que la de Last.fm, y desde ella puedes eliminar una escucha; ListenBrainz la borra a la siguiente hora en punto. Puedes pausar el envío, y las reproducciones se quedan en tu Mac hasta que las envías. Una escucha que no se pudo enviar espera en una cola y se reenvía más tarde. ListenBrainz tiene su propia lista de reproductores que envían (aparte de la de Last.fm) y te avisa cuando ListenBrainz también está conectado a Spotify o importando desde Last.fm, lo que registraría cada canción dos veces.
- **Una página pública «en reproducción» que puedes compartir**: reproducción en directo, historial, libro de visitas, reacciones, contador de visitas, un ranking de los 10 artistas más escuchados, un aspecto de disco de vinilo, temas claro y oscuro, y vistas previas de enlace correctas en las apps de chat. La **[guía de funciones web](https://github.com/Yudaotor/nowplaying-workers#readme)** la explica con capturas.
- **Resúmenes de escucha diarios, semanales, mensuales y anuales**, enviados a tantos canales como quieras: Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack o un webhook genérico. Cada canal puede enviar una prueba, y un historial de envíos muestra lo que ha llegado.
- **Muestra en Discord lo que estás escuchando.** Tu perfil y tu lista de amigos muestran el reproductor que usas, la canción, el artista, la portada del álbum y una barra de progreso, y el título de la canción y el artista enlazan a sus páginas en la web de ese reproductor. La línea del álbum puede mostrar la línea que se está cantando, y puedes añadir hasta dos botones. Una pequeña insignia de Lyrimuse o del reproductor va en la esquina de la portada (o ninguna), y una canción en pausa puede seguir visible con un icono de pausa. Tú eliges qué reproductores cuentan, puedes mostrar solo el reproductor sin decir la canción y puedes ocultarlo durante un rato.

ListenBrainz y Discord están en **Plataformas vinculadas**, arriba en la barra lateral de Ajustes, debajo de Last.fm, y «Push web» está en **Laboratorio**; «Avisos push» está con las demás secciones. Cada tarjeta trae sus propios pasos de configuración: dónde conseguir una clave de API o un token, cómo conectar una cuenta, cómo obtener la URL del webhook de tu servicio de avisos. La página web es la única con una guía aparte, y no la necesitas entera. Con solo ListenBrainz configurado, la página ya muestra la reproducción en directo y el historial, sin necesidad de un Cloudflare Worker. Despliega uno si también quieres el libro de visitas, las reacciones, el contador de visitas, el ranking de los 10 más escuchados y actualizaciones más rápidas; la guía lo explica.

</details>

**Fuentes de letras personalizadas (función experimental).** En **Ajustes › Laboratorio › Fuentes de letras personalizadas** puedes añadir una fuente de letras eligiendo un archivo JavaScript de tu Mac o pegando la URL https de un script; a partir de entonces, Lyrimuse la consulta junto con las fuentes integradas. Antes de añadirlo se muestran los hosts que el script declara y los ID de canciones que pide recibir, y solo se añade cuando lo confirmas. Cada fuente se ejecuta en su propio proceso restringido y solo puede acceder a esos hosts; desde su panel de detalles puedes probarla con el título de una canción. Un script puede incluir ajustes, como la dirección y el token de acceso de un servidor propio, que rellenas desde el panel de detalles de la fuente; las credenciales se guardan en Llavero y Lyrimuse las pone en las peticiones que el script envía a los hosts que declara, sin entregárselas al script. Un script también puede pedirte que elijas una carpeta y leer los archivos de letras .lrc, .ttml y .txt que contiene. Todo ello se muestra igualmente antes de añadirlo. Además de las letras, un script puede proporcionar un enlace a la página de la canción, una portada y la grafía habitual del nombre del artista; la portada y el nombre se usan cuando Lyrimuse no los ha encontrado por otra vía. Con «Algoritmo de coincidencia» en «Orden de prioridad», las fuentes activadas se pueden colocar en cualquier posición del orden. Una fuente que ofrece sus propias letras en lugar de reenviar las de otra puede marcarse como «Fuente independiente» en su panel de detalles (desactivada por defecto), para que ella y las demás fuentes de letras puedan confirmarse entre sí. En una fuente añadida desde una URL, o cuyo script indica una URL de actualización, las actualizaciones se buscan automáticamente como máximo una vez al día mientras está activada o después de que se haya desactivado automáticamente (puedes desactivar «Buscar actualizaciones automáticamente»), y puedes hacer clic en «Buscar actualizaciones» cuando quieras; una versión nueva solo se anuncia, tú decides si actualizar, y una actualización que pide más permisos hay que confirmarla de nuevo. Si un script está firmado, Lyrimuse recuerda su clave pública y a partir de entonces solo acepta actualizaciones firmadas con la misma clave. Una fuente que falla repetidamente o usa demasiada memoria se desactiva automáticamente y la lista indica el motivo; las letras que ya obtuvo se conservan, basta con volver a marcarla en Letra › Fuente para recuperarla, y los errores ocurridos sin conexión o por una caída de su servidor no cuentan. Cuando un servidor informa de que quedan 100 peticiones o menos para ese día, se reservan para la canción que está sonando y para la búsqueda manual, y las búsquedas en segundo plano esperan hasta que se restablezca la cuota. Puedes añadir todas las que quieras y tener activadas hasta 10 a la vez. El repositorio incluye dos scripts de ejemplo: uno para LRCLIB y una plantilla para un servidor propio. Puedes usarlos tal cual o como punto de partida para escribir el tuyo; la [guía de scripts](docs/plugins/README.md) (en inglés) explica cómo hacerlo. Los demás scripts los eliges y añades tú, y Lyrimuse no los revisa; si el problema está en el propio script, ponte en contacto con su autor. Esta función sigue en fase experimental, y la API de scripts puede cambiar en versiones futuras.

## Cómo empezar

Las versiones se firman con el certificado propio del proyecto, no con un Apple Developer ID, así que ninguna de las opciones de abajo requiere una cuenta de Apple Developer. La contrapartida es que la primera vez que abres la app, Gatekeeper dice que es «de un desarrollador no identificado». Homebrew (opción A) lo resuelve por ti. Con las demás opciones es lo esperado, no un error, y la opción B explica cómo saltarlo una sola vez.

### Opción A: Instalar con Homebrew (recomendado)

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

Esto elimina automáticamente la cuarentena de Gatekeeper durante la instalación, así que no hay ningún paso posterior. Abre Lyrimuse desde `/Applications` (o con Spotlight) en cuanto termine `brew install`. `brew upgrade --cask lyrimuse` instala las nuevas versiones de la misma forma.

### Opción B: Descargar manualmente una versión compilada

1. Descárgala de la [página de versiones](https://github.com/Yudaotor/lyrimuse/releases). **Comprueba primero qué Mac tienes** ( → Acerca de este Mac → «Chip»: `Apple M…` es Apple Silicon, `Intel Core…` es Intel):

   | Tu Mac | Descarga |
   | --- | --- |
   | Apple Silicon (M1 y posteriores) | `Lyrimuse-*-macos-apple-silicon.dmg` o `.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg` o `.zip` |
   | Los dos, con una sola descarga (varios Mac) | `Lyrimuse-*-macos-universal.dmg` |

   Con el dmg, haz doble clic para montarlo y arrastra `Lyrimuse.app` al acceso directo `Applications` que hay al lado; con el zip, descomprímelo y arrastra `Lyrimuse.app` a `/Applications`. Los dos formatos instalan exactamente la misma app, y el zip trae un `.sha256` si quieres verificar la descarga (`shasum -c Lyrimuse-*.zip.sha256` desde la misma carpeta).

   Las dos primeras llevan solo el código de ese chip, así que elige la que corresponda a tu Mac. `-universal` lleva los dos. La mayoría no la necesita: sirve para instalar la misma copia en varios Mac con chips distintos. Ocupa más o menos el doble y, en Apple Silicon, macOS 27 y posteriores pueden avisar de que la app «necesita actualizarse» porque contiene código para Intel (Apple retirará Rosetta en macOS 28; a la app no le pasa nada).

   **Las dos arquitecturas reciben actualizaciones automáticas desde la app.** El feed tiene dos entradas para la misma versión, una por arquitectura: a Apple Silicon se le sirve la compilación `-apple-silicon`, a Intel la `-intel`, y Sparkle elige la de cada equipo por su cuenta. Si instalaste `-universal`, la siguiente actualización pasa ese Mac a la compilación de su chip. (Hasta la v1.4.0 solo se servía la de Apple Silicon; los usuarios de Intel tenían que volver aquí a mano).
2. En el primer inicio, macOS se negará a abrirla con «No se puede abrir Lyrimuse porque Apple no puede comprobar si contiene software malicioso» o «es de un desarrollador no identificado». Resuélvelo una vez con la opción con la que te sientas más cómodo:

   - **Terminal (recomendado, siempre funciona):**
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     Después abre la app con normalidad. Solo tienes que hacerlo una vez por descarga.
   - **Ajustes del Sistema → Privacidad y seguridad:** Intenta abrir la app una vez (se bloqueará), abre **Ajustes del Sistema → Privacidad y seguridad**, desplázate hasta abajo y haz clic en **Abrir igualmente** junto al aviso de Lyrimuse. Confirma una vez más si te lo pide.
   - **Clic derecho → Abrir (solo macOS 14):** En el Finder, haz clic derecho en `Lyrimuse.app` y elige **Abrir**; después confirma otra vez en el cuadro de diálogo. Apple eliminó este método en macOS 15.

   Haz esto solo con una compilación de la que te fíes de verdad: la de la página de versiones de este repositorio o una que hayas compilado tú.

### Después de cualquier opción

Abre Lyrimuse desde `/Applications`. El asistente del primer inicio te guía para elegir un reproductor (Apple Music, QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Spotify, Kaset, Pear Desktop, Aeri, Spotube, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana, Serato DJ, IINA, Any Listen, VLC, LX Music, WeRead, Apple Podcasts o detección automática), conceder acceso de automatización si elegiste Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana o VLC (los demás no necesitan permisos para leer la información básica de la canción) y activar su motor de letras (para que la letra y la portada se sigan obteniendo aunque la ventana esté cerrada). Completa el asistente y la letra aparecerá enseguida (consulta [lyrimuse/README.md](lyrimuse/README.md) para más opciones de compilación).

Eso es todo lo que necesitas para la letra. Los extras opcionales se pueden configurar más adelante desde Ajustes, cuando los quieras.

<details>
<summary><b>Deja la instalación en manos de una IA</b></summary>

¿Usas un agente de IA que puede usar el Terminal de tu Mac (Claude Code, Codex CLI, Gemini CLI…)? Pega en él el bloque de abajo tal cual y hará por ti todo lo de las opciones A/B. Las instrucciones solo le permiten instalar esta app. No usará `sudo` ni tocará los ajustes de seguridad de todo el sistema:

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
<summary><b>Compilar desde el código fuente</b></summary>

**Requisitos previos, una sola vez** (sáltate lo que ya tengas):

```bash
xcode-select --install
brew install go
```

El primer comando instala las Command Line Tools de Xcode; si `swift --version` ya funciona, las tienes. El segundo instala Go: vale cualquier versión a partir de la 1.21, y `build.sh` cambia solo a la 1.27.4.

Después, `build.sh` compila de una vez la app y su motor de letras (el proceso en segundo plano llamado `lyrimuse-engine`):

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

Por defecto compila solo para la arquitectura de este Mac. `./build.sh --universal` compila una app con arm64 y x86_64.

Al terminar, `build.sh` lista las arquitecturas de cada binario del paquete y señala todo lo que no coincida con el objetivo, tanto si falta una parte como si sobra alguna. No montes a mano los archivos de una versión: `./package.sh` compila cada arquitectura una vez y genera un zip, un sha256 y un dmg para cada una, además de un dmg con las dos, y se niega a empaquetar si las arquitecturas no son las correctas.

Todos los reproductores menos Apple Music, Audirvana y Serato DJ, y también la detección automática, necesitan además [ungive/media-control](https://github.com/ungive/media-control). `build.sh` lo instala automáticamente con Homebrew si falta, así que tampoco es un paso que tengas que hacer tú.

</details>

## Preguntas frecuentes

### ¿Cómo tengo en el escritorio de mi Mac la letra flotante de Apple Music, siempre encima?
Activa la letra flotante en el escritorio en Ajustes. Se queda por encima de todas las ventanas, en todos los espacios. Arrástrala donde quieras o fíjala arriba en el centro o justo encima del Dock. Si la letra tiene sincronización por palabra, cada palabra se rellena a medida que se canta. Puedes ocultarla en capturas, grabaciones y pantallas compartidas, y hacer que desaparezca mientras la música está en pausa. Funciona igual con los demás reproductores compatibles y con los reproductores web; los tienes todos en [la pregunta de más abajo](#funciona-con-spotify-qq-music-o-netease-cloud-music-o-solo-con-apple-music).

### ¿Puedo mostrar la letra de Spotify en la barra de menús del Mac?
Sí. Activa el modo texto de la barra de menús y la línea actual aparecerá en ella, con Spotify o con cualquier otro reproductor compatible. Las líneas largas se desplazan en lugar de cortarse, y una segunda fila puede mostrar la línea siguiente, la traducción o la romanización. No hace falta conectar una cuenta de Spotify. Lyrimuse pide una vez acceso de automatización a Spotify, lo que le da la posición exacta de reproducción y hace que funcionen los botones de reproducción. Si dices que no, la letra se sigue mostrando, pero la sincronización viene de MediaRemote de macOS y puede desviarse alrededor de un segundo.

### ¿Muestra letra palabra por palabra con QQ Music, NetEase Cloud Music, Kugou o Soda Music?
Sí, siempre que la letra tenga sincronización por palabra. NetEase Cloud Music, QQ Music, Kugou, Soda Music, AMLL y Apple Music la tienen a menudo, y esas líneas se rellenan palabra por palabra. La letra que solo tiene sincronización por línea ilumina la línea entera de una vez. Además, el reproductor no limita de dónde viene la letra: una canción que suena en Soda Music puede acabar con la letra palabra por palabra de QQ Music si es la que mejor puntúa.

### ¿Necesito una cuenta de Apple Developer para instalarla?
No. Las versiones se firman con el certificado propio del proyecto en lugar de con un Apple Developer ID, así que no la necesitas tú ni la necesita el proyecto. Por eso también hay un paso de Gatekeeper que se hace una sola vez, descrito arriba en Cómo empezar.

### ¿Está Lyrimuse en la Mac App Store?
No. Instálala con Homebrew (opción A, arriba) o descárgala de la [página de versiones](https://github.com/Yudaotor/lyrimuse/releases) (opción B). En ambos casos, a partir de ahí las actualizaciones llegan desde la app.

### ¿Lyrimuse es gratis?
Sí. Es de código abierto con licencia GPL-3.0. No hay versión de pago, ni compras dentro de la app, ni ninguna cuenta que crear. Last.fm y los demás servicios son opcionales. Si te resulta útil y quieres apoyarla, puedes [patrocinarla en GitHub](https://github.com/sponsors/Yudaotor) o [invitar a un café al autor](https://yudaotor.github.io/donate/) con Alipay o WeChat Pay.

### ¿Puedo controlar QQ Music, NetEase Cloud Music o Soda Music cuando otra app tiene el control multimedia del sistema?
Sí. Cuando algo como un vídeo del navegador ocupa «En reproducción» de macOS, las teclas multimedia del sistema van a él; entonces Lyrimuse pulsa reproducir/pausa, anterior y siguiente en la propia barra de menús de QQ Music, NetEase Cloud Music, Kuwo Music, MyGo Music o Cog, en la barra de reproducción de Soda Music o Bodian Music, en la ventana del modo música de IINA o en la barra de reproducción de Any Listen, y deja el reproductor en segundo plano. Esto necesita acceso de accesibilidad (Ajustes → Reproductor); sin él, esos botones abren esa página. En este estado no se puede saltar a otro punto de la canción. En macOS 27 el permiso está en **Ajustes del Sistema → Privacidad y seguridad → Control del dispositivo y acceso a datos**; las versiones anteriores lo llaman **Accesibilidad**. A VLC se le envían las mismas órdenes por su propio AppleScript, que necesita acceso de automatización.

### ¿Funciona con Spotify, QQ Music o NetEase Cloud Music, o solo con Apple Music?
Con todos ellos, además de Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset (una app de YouTube Music), Pear Desktop (una app de escritorio de código abierto para YouTube Music), Aeri (antes ytm-rs, un cliente nativo de YouTube Music escrito en Rust), Spotube (un cliente de música de código abierto cuyo catálogo viene de plugins), Reamp (un reproductor al estilo de Winamp), VOX (un reproductor local sin pérdida y de alta resolución), Pine Player (un reproductor local gratuito que reproduce casi cualquier formato), foobar2000 (el clásico reproductor local, adaptado desde Windows), Cog (reproductor local de código abierto que también reproduce formatos chiptune y tracker), Swinsian (reproductor local pensado para bibliotecas grandes), Plexamp (el reproductor de música de Plex para tu propio servidor), MyGo Music (reproductor de código abierto para archivos locales que añade otras fuentes mediante plugins), Audirvana (reproductor de alta resolución para audiófilos), Serato DJ (software de DJ muy usado por DJs profesionales), IINA (reproductor multimedia de código abierto basado en mpv), LX Music, de código abierto, Any Listen (reproductor de música personal de código abierto), VLC (reproductor multimedia de código abierto de VideoLAN), WeRead para audiolibros y Apple Podcasts, integrada en macOS (sus episodios no se tratan como canciones, pero si Podcasts tiene en caché la transcripción de un episodio, la muestra palabra por palabra; requiere acceso total al disco): 31 reproductores en total. O deja que detecte automáticamente lo que macOS muestre como «En reproducción». Los episodios de podcast de Spotify muestran el título, el nombre del programa y la portada, y si Spotify tiene la transcripción sincronizada, aparece palabra por palabra. Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana y VLC piden acceso de automatización (Spotify, Kaset, VOX y Swinsian lo usan para la sincronización exacta y los botones de reproducción; Audirvana no informa nada a «En reproducción», así que la canción, la posición y los botones de reproducción pasan todos por ese acceso; VLC solo lo usa para el volumen y para los botones de reproducción mientras otra app ocupa «En reproducción»). Los otros veinticuatro no necesitan permisos para leer la información básica de la canción a través de MediaRemote de macOS; los botones de aleatorio, repetir y «me gusta» de QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music y Amazon Music, y el aleatorio, la repetición y el volumen de Reamp, foobar2000 y Cog, necesitan acceso de accesibilidad; Pine Player lo usa para leer su barra de progreso, ya que solo informa de la posición al segundo. IINA también lo usa para leer su barra de progreso, porque la posición que informa al empezar una canción va unas décimas de segundo retrasada. Con su ventana del modo música abierta, Lyrimuse también lo usa para pulsar el botón de repetición de esa ventana y, cuando otra app ocupa «En reproducción», sus botones de reproducir/pausa, anterior y siguiente. Any Listen lo usa para pulsar los botones de orden de reproducción y de favorito de su barra de reproducción y, cuando otra app ocupa «En reproducción», sus botones de reproducir/pausa, anterior y siguiente. Los botones de aleatorio y repetición de VLC, y la lectura de su lista de reproducción para preparar con antelación la letra de las siguientes canciones, también lo usan, pero solo si Lyrimuse ya tiene este permiso; nunca se solicita por VLC. Con KKBOX, StreetVoice, Amazon Music, LX Music o Any Listen, también se tiene en cuenta la letra que esa app ya guardó para la canción, y nunca se contacta con ninguno de ellos.

### ¿Puedo mostrar la letra de KKBOX o Amazon Music en mi Mac?
Sí. Los dos se leen a través de MediaRemote de macOS, así que no hay nada que conceder, y su letra se muestra en la letra flotante, la barra de menús, la cápsula y la ventana de letra como la de cualquier otro reproductor. Si KKBOX o Amazon Music ya guardaron la letra de la canción, también se tiene en cuenta y recibe un peso extra. Lyrimuse nunca inicia sesión en ninguno de los dos servicios ni les envía nada. Las demás fuentes se siguen consultando, así que si una de ellas tiene algo mejor, como sincronización palabra por palabra, gana esa.


### ¿Funciona con LX Music (洛雪音乐)?
Sí. LX Music se lee a través de MediaRemote de macOS, así que no hay nada que conceder. Cuando reproduces una canción en LX Music, la letra que guardó para ella (palabra por palabra cuando la plataforma la tiene) también se tiene en cuenta y recibe un peso extra, y las siguientes canciones de la lista que estás escuchando tienen su letra preparada de antemano. Lyrimuse solo lee los datos de LX Music en tu Mac y nunca le envía nada.

### ¿Funciona con una app de escritorio de YouTube Music?
Sí, con [Kaset](https://github.com/sozercan/kaset), una app nativa y de código abierto de YouTube Music para Mac. Kaset se lee con acceso de automatización, lo que da una sincronización exacta y botones de reproducción que funcionan, y la propia letra de YouTube Music está entre las candidatas. [Pear Desktop](https://github.com/pear-devs/pear-desktop), un cliente de escritorio de código abierto, también funciona, a través de «En reproducción» de macOS y sin permisos adicionales. [Aeri](https://github.com/grapedjuice/ytm-rs) (antes ytm-rs), un cliente nativo de YouTube Music escrito en Rust, funciona igual. YouTube Music en el navegador también funciona, consulta más abajo.

### ¿Qué aspecto tiene la letra en el escritorio?
Como un karaoke en tu escritorio. La línea actual flota sobre tus ventanas, cada palabra se rellena a medida que se canta cuando la letra tiene sincronización por palabra, y la traducción o la romanización pueden ir al lado. Puedes cambiar la fuente, el tamaño, los colores de texto, fondo y sombra, y el ancho, y hacer que el color del texto siga a la portada del álbum. La misma letra también puede ir en la barra de menús, en una cápsula al estilo Dynamic Island bajo el notch o en una ventana de letra completa al estilo Apple Music, en cualquier combinación.

### ¿Funciona la cápsula Dynamic Island en un Mac sin notch?
Sí. En una pantalla sin notch, como un MacBook más antiguo o una pantalla externa, la cápsula se coloca arriba en el centro, con la misma altura que la barra de menús. En Ajustes eliges en qué pantalla va.

### ¿Funciona la letra sin conexión a internet?
Sí, con cualquier canción para la que ya haya encontrado letra, porque se guarda en caché en tu Mac. La primera búsqueda de una canción necesita conexión, y la traducción online también.

### ¿Sale alguno de mis datos de mi Mac?
Para encontrar la letra, tiene que preguntar a las fuentes de letras por la canción que está sonando: NetEase, QQ, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz, Better Lyrics, Unison y Apple Music si la conectaste. Si has añadido fuentes de letras personalizadas y están activadas, al buscar letras los datos de la canción también se entregan a los scripts que hayas añadido, junto con los ID de canción que proporcione el reproductor y los que otras fuentes de letras encuentren para la canción, si un script los declara y tú lo confirmaste, y cada script solo puede acceder a los hosts que declara. Los ajustes que rellenas para un script y los archivos de letras de la carpeta que elijas para él también pueden enviarse a esos hosts. Las portadas, los enlaces de Apple Music y los artistas acreditados de una canción vienen de la iTunes Search API, y las otras grafías del nombre de un artista, de MusicBrainz. En alguna canción cuyo título se escribe distinto según el servicio y que no se puede identificar de otro modo, se envían a NetEase hasta dos versos de la letra ya encontrada como términos de búsqueda; si desactivas NetEase en «Fuentes de letras», no se envían. La traducción automática está desactivada por defecto; con «Traducir si no hay traducción» activada, la letra se traduce primero en tu Mac, y solo los versos que no puede traducir van a un traductor online (por defecto, la traducción web de Google y, después, MyMemory). Microsoft, DeepL, Niutrans, Google con tu propia clave de API o un modelo de IA solo reciben la letra si los configuras en «Fuentes de traducción». Tu historial de escucha, las letras en caché y los ajustes se quedan en archivos en tu Mac, salvo que conectes Last.fm, ListenBrainz o el relé web opcional. Los datos de uso anónimos (versiones, funciones activadas, resúmenes de fallos; nunca títulos de canciones ni cuentas) se envían una vez al día por defecto, y puedes desactivarlos en Ajustes › Acerca de. La lista completa está más abajo, en [Licencia y derechos de autor](#licencia-y-derechos-de-autor).

### ¿Puedo tener la romanización del japonés o del coreano, o la traducción al chino de la letra?
Sí. La romanización se decide línea a línea, así que una canción que mezcla idiomas solo recibe lectura donde corresponde. El japonés puede mostrar romaji o furigana (hiragana sobre los kanji). La traducción viene de la traducción de la comunidad de la fuente de letras cuando la hay; si no, de la traducción automática en el propio equipo u online una vez que actives «Traducir si no hay traducción» (desactivada por defecto), a cualquiera de 20 idiomas.

### ¿Qué versiones de macOS admite?
macOS 14 Sonoma o posterior (Sequoia, Tahoe y siguientes), en Apple Silicon o Intel. La traducción de Apple en el dispositivo requiere macOS 15 Sequoia o posterior; en macOS 14, activa Bergamot en «Fuentes de traducción» para traducir en tu Mac.

### ¿Es compatible con Mac con Intel?
Sí, con su propio paquete (consulta la opción B, arriba). Las actualizaciones automáticas también funcionan en Intel desde la v1.5.0, así que las nuevas versiones aparecen igual que en Apple Silicon.

### ¿Puede mostrar la letra de YouTube Music o Spotify cuando suenan en un navegador?
Sí. Vincula tu navegador una vez en Ajustes y YouTube Music o Spotify Web funcionan como cualquier otro reproductor. La letra sigue la propia barra de progreso de la página en lugar de hacer suposiciones, y una prueba de un clic te dice, antes de comprometerte, si tu navegador se puede controlar. En Firefox, Zen y otros navegadores basados en Firefox, instala antes la [extensión de Lyrimuse](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/).

### ¿Puede hacer scrobble de Apple Music en Last.fm en un Mac?
Sí, esa es la otra mitad de la app. Conecta Last.fm con un clic desde Ajustes y cada reproducción de Apple Music (o de cualquier otro reproductor compatible) recibe su scrobble, con un estado de «en reproducción» en directo. Las reproducciones se guardan primero en tu Mac, así que las de antes de conectar no se pierden: una vez conectado, haz clic en «Enviar pendientes» para enviar las de más o menos las dos últimas semanas. Tú eliges cuándo cuenta una reproducción (50 %, 75 %, 90 % o la canción entera), puedes dejar fuera algunos reproductores y puedes enviar a ListenBrainz al mismo tiempo.

### ¿Cómo evita Lyrimuse elegir la letra equivocada?
No se queda sin más con la primera fuente que responde. Todos los resultados de todas las fuentes se puntúan de la misma forma: cuánto coinciden el título, el artista, el álbum y la duración, además de cosas como si tiene sincronización por palabra. Gana la puntuación más alta. Puedes ver esa decisión para cualquier canción, con la puntuación de cada candidata y el motivo por el que ganó la ganadora. Si más adelante aparece una coincidencia mejor, Lyrimuse puede cambiarse a ella por su cuenta, pero la letra que elegiste a mano queda bloqueada y nunca se sustituye. La búsqueda manual muestra las mismas puntuaciones y etiquetas, así que es fácil detectar una versión equivocada antes de elegirla.

### ¿Y si la letra está desincronizada o es incorrecta?
Si la sincronización no cuadra, desplázala para esa canción; el desfase se recuerda. Si es la letra equivocada o la versión equivocada, abre la búsqueda manual. Verás todos los resultados de todas las fuentes con su puntuación, y lo que elijas queda bloqueado, así que la búsqueda automática no lo cambiará. También puedes editar a mano la letra de cualquier canción en el gestor de letras.

### ¿Puedo guardar la letra como archivos .lrc?
Ya se guarda así. Cada canción con letra tiene un archivo `.lrc` con sincronización por línea, además de `.tr.lrc` para la traducción y `.roma.lrc` para la romanización cuando existen. La sincronización palabra por palabra se guarda aparte, en TTML por defecto. En Ajustes puedes cambiarla a `.yrc` (el formato YRC de NetEase), Enhanced LRC, QRC o KRC para que otros reproductores puedan leerla, y conservar más de uno. Los archivos están en `~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/`, y puedes mover la carpeta en Ajustes.

### ¿Sigue manteniéndose LyricsX y en qué se diferencia Lyrimuse de LyricsX o de Lyric Fever?
La última versión de LyricsX fue la v1.6.3, en abril de 2022. Funciona en macOS 10.11 y posteriores, con Apple Music, Spotify y algunos reproductores más antiguos. Lyric Fever se centra en Spotify y Apple Music y necesita macOS 15. Lyrimuse necesita macOS 14 y añade QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead y LX Music, reproductores en tu navegador, pinyin / Jyutping cantonés / Tâi-lô del min nan / romanización del japonés y del coreano línea a línea, además de lecturas para otros dieciocho idiomas como el ruso y el tailandés, y scrobble en Last.fm / ListenBrainz con tus propias estadísticas de escucha. La tabla comparativa está en [la página de comparación](docs/lyrics-apps-comparison.md).

## Solución de problemas

Si la letra no aparece, abre **Fuentes de letras** en Ajustes y haz clic en **Probar** para ver qué fuente no se puede alcanzar. Si eso no lo resuelve, usa **Exportar diagnóstico** y adjunta el archivo a un [issue](https://github.com/Yudaotor/lyrimuse/issues); ya incluye la comprobación completa del servicio en segundo plano.

<details>
<summary>Comprobación desde la línea de comandos</summary>

La misma comprobación, desde el Terminal:

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

Añade `-local-only` para no usar la red, o `-json` para obtener la salida en JSON.

</details>

## Comentarios

- **Problemas e ideas**: en la app, abre Ajustes › Acerca de › **Informar de un problema**, o haz clic derecho en el icono de la barra de menús y elige **Ayuda › Informar de un problema…**. Abre un nuevo issue de GitHub con tu versión, tu macOS y el reproductor actual ya rellenados; elige el tipo de informe: error, letra que falta o es incorrecta, petición de reproductor o petición de función.
- **Letra incorrecta en una canción**: abre **Buscar letra** para esa canción en el **Gestor de letras** y haz clic en **¿No encuentras la letra correcta? Infórmalo en GitHub**, abajo a la izquierda. Se adjuntan los datos de la canción, la fuente de letras en uso y las fuentes que devolvieron resultados.
- **Preguntas**: pregunta en la [categoría Q&A](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a) de Discussions.
- **Charla con otros usuarios**: únete al [servidor de Discord](https://discord.gg/N7gVy66Gp3), al [grupo de Telegram](https://t.me/lyrimuse) o al [grupo de QQ](https://qm.qq.com/q/Nb4TlwfnQy) (791558369, en chino). Ahí también puedes hacer preguntas, informar de problemas o proponer funciones; el chino tiene su propio canal de chat y foro de comentarios en Discord.
- **Sin cuenta de GitHub**: escribe a yudaotor@qq.com. El botón del sobre en la fila **Informar de un problema** de Ajustes › Acerca de rellena tu versión y tu macOS; haz clic derecho en él para copiar la dirección.
- **Problemas de seguridad**: infórmalos en privado como se explica en [SECURITY.md](SECURITY.md), no en un issue público.

## Desinstalación

Si la instalaste con Homebrew, basta un comando. También detiene el motor de letras en segundo plano:

```bash
brew uninstall --cask lyrimuse
```

Para borrar además los ajustes, la caché de letras, los registros y las credenciales del Llavero, usa en su lugar `brew uninstall --zap --cask lyrimuse`.

Si la instalaste a mano, **no basta con arrastrar `Lyrimuse.app` a la Papelera**: el motor de letras en segundo plano sigue registrado en el sistema. Descarga primero el script de desinstalación y mira qué hay instalado:

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`: detiene los servicios en segundo plano y conserva tus datos
- `zsh uninstall.sh --purge`: borra también los ajustes, las cachés y los registros; antes lo lista todo y te pide que escribas `yes`

Por último, arrastra `Lyrimuse.app` a la Papelera.

## Licencia y derechos de autor

- **Lyrimuse en sí es [GPL-3.0](LICENSE).** Los componentes de código abierto y los datos de diccionario incluidos en la app (media-control, Sparkle, KeyboardShortcuts y los diccionarios de OpenCC, rime-cantonese y taibun) conservan sus propias licencias; los textos completos están en [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES), que también viene dentro de la app y se puede abrir desde **Ajustes → Acerca de → Licencias de terceros**.
- **Las letras, las portadas y los metadatos de las canciones pertenecen a sus respectivos titulares de derechos.** Lyrimuse solo los busca, los guarda en caché y los muestra: lo que devuelven las API públicas de letras se guarda en tu propio Mac (`~/Library/Application Support/me.yudaotor.lyrimuse/`) para que lo veas tú. La caché se puede eliminar en cualquier momento desde el gestor de letras o borrando esa carpeta. Las letras solo salen de tu Mac por funciones que tú activas: las escuchas enviadas a ListenBrainz incluyen la letra, el relé web envía la letra actual a tu propia página de reproducción, tu estado de Discord puede mostrar el verso que se está cantando, y la traducción en línea de respaldo envía los versos al traductor. La única excepción forma parte de la propia búsqueda de letras: con la fuente NetEase activada, cuando el título de una canción no se puede identificar de otro modo, se envían a NetEase hasta dos versos de la letra ya encontrada como términos de búsqueda. Las letras de Megalobiz llegan por su API pública, que es para uso personal y no comercial: Lyrimuse solo le pregunta por las canciones que escuchas o buscas tú, nunca descarga su catálogo en bloque y enlaza a la página de la letra en megalobiz.com desde la información de la canción en la ventana de letras, la letra en la web, el gestor de letras y la búsqueda de letras. Las letras de Better Lyrics se leen de la caché pública de esa extensión de navegador de código abierto, sin clave de API; la mayor parte de lo que tiene en caché procede originalmente de Apple Music. Las letras de [Unison](https://unison.betterlyrics.org/) proceden de su API pública, sin clave de API; allí donde aparecen, Lyrimuse muestra «Lyrics from Unison» y quién las envió, y borra su copia local cuando Unison retira una letra. No se envían a ListenBrainz, al relé web ni a Discord.
- **Lyrimuse es un proyecto independiente de código abierto.** No está afiliado a, respaldado por ni relacionado con Apple, Tencent (QQ Music), NetEase (NetEase Cloud Music), Kugou, Kuwo, Douyin (Soda Music), KKBOX, Amazon (Amazon Music), China Mobile (Migu Music), Spotify, Kaset, LX Music, Google (YouTube Music, Google Translate), Microsoft, DeepL, Niutrans, Last.fm, ListenBrainz, MusicBrainz, LRCLIB, LyricFind, Deezer, Naver (VIBE), KT (Genie), SyncPower (PetitLyrics), VNG (Zing MP3), Megalobiz, Better Lyrics, Unison, AMLL ni SponsorBlock. Sus nombres y marcas comerciales pertenecen a sus propietarios y aparecen aquí solo para indicar qué reproductores, fuentes de letras y servicios intervienen.
- **Esto es todo lo que sale de tu Mac.** Cada petición saliente se escribe en un registro de auditoría local (solo el host y la operación, nunca parámetros ni credenciales), que se incluye en «Exportar diagnóstico». Abre cada apartado para ver los detalles:

<details>
<summary>Búsqueda de letras</summary>

La búsqueda de letras envía el artista, el título y el álbum de la canción (y la duración, a las fuentes que la aceptan) a las dieciocho fuentes de letras de arriba; una fuente que desactivas en «Fuentes de letras» deja de consultarse para buscar letras, y las letras ya guardadas en caché se siguen usando. Tres de las fuentes hacen algo más que dar letras mientras están activadas, y eso también cesa al desactivarlas. A NetEase se le pide la lista de pistas del álbum de la canción; cuando muy pocas fuentes devuelven letra, también se usan el artista, el álbum y el título para buscar el título con el que NetEase tiene registrada la canción, y si aun así no aparece y ya hay texto de la letra, se envían a NetEase hasta dos versos como términos de búsqueda. A QQ Music se le piden la grafía habitual del nombre de un artista (solo se envía el nombre del artista), el enlace a la página de la canción en QQ Music y una portada de respaldo (artista y título, y después los detalles de la canción por su ID de QQ Music); cuando el reproductor no informa del artista, solo se envía el título. Al catálogo de Apple Music se le piden el título original de la canción, sus artistas acreditados y el idioma en que se canta, por el ISRC de la canción o su ID de pista de Apple Music; estas peticiones son anónimas y no necesitan ninguna cuenta conectada. MusicBrainz y la iTunes Search API no son fuentes de letras y no tienen interruptor. A MusicBrainz se le consulta por nombre de artista: una vez, para buscar un nombre en chino, por cada artista nuevo cuyo nombre no tiene caracteres chinos, y para buscar las otras grafías registradas del artista cuando la búsqueda de letras se queda corta (la coincidencia «Inteligente» de Last.fm hace lo mismo cuando no encuentra una entrada propia de la canción en el catálogo de Last.fm, y entonces envía además el artista y el título a la iTunes Search API y, si el nombre del artista está en chino, japonés o coreano, a la búsqueda de YouTube Music, para encontrar cómo se acredita al artista en inglés); con Last.fm conectado, los rankings también consultan allí a sus artistas por su ID de MusicBrainz para obtener el país o la región y los enlaces, y sus álbumes por el ID de MusicBrainz del artista más el nombre del álbum para obtener el enlace del álbum en Spotify. Una vez encontrado el álbum, se solicita por ese ID de álbum de Spotify su página pública de inserción de Spotify (open.spotify.com) para obtener los enlaces de Spotify de las canciones de los rankings, sin iniciar sesión; esto también ocurre solo con Last.fm conectado.

</details>

<details>
<summary>Portadas, biografías de artistas y datos de las canciones</summary>

En segundo plano, Lyrimuse también coteja las canciones de su caché para reconocer distintas versiones y grafías de una misma canción: por ISRC con MusicBrainz, por ID de pista de Apple Music con el catálogo de Apple Music y por ID de canción de NetEase con NetEase. Solo se envían esos identificadores, y esto sigue en marcha aunque las fuentes de letras estén desactivadas. La iTunes Search API recibe el artista, el título y el álbum (o un ID de pista o de álbum de Apple Music cuando se conoce): una vez por canción nueva para la portada y el enlace de Apple Music, para completar el álbum cuando el reproductor no lo informa y, cuando la búsqueda de letras se queda corta, para comprobar los artistas acreditados y el título original de la canción en algunas tiendas regionales; las portadas de la app y la página en reposo también le envían artista + título. Con Kaset o Pear Desktop, la portada que informan se descarga del servidor de imágenes de YouTube Music (googleusercontent.com), y cada ID de vídeo nuevo que reproduce se envía una vez a YouTube Music para comprobar si es un episodio de pódcast (esos no se tratan como canciones). Con Aeri, un ID de vídeo que Lyrimuse logra identificar se comprueba del mismo modo, y con su conexión de Stream Deck activada, Lyrimuse solo se comunica con el puerto propio de Aeri en este Mac. Con la Open API de LX Music activada, Lyrimuse solo se comunica con el puerto propio de LX Music en este Mac, y cuando el sistema no tiene portada para la canción, descarga una vez la que indica LX Music. Las notas del álbum y las biografías de artistas solicitan las páginas públicas de Apple Music del álbum y del artista por sus ID de Apple Music, sin ninguna cuenta de Apple de por medio; cuando la interfaz está en chino y Apple Music no tiene biografía del artista ni notas del álbum, se usa el ID de NetEase Cloud Music de la canción para buscar sus artistas acreditados y su álbum, y después se obtiene por su ID la presentación de ese artista o álbum en NetEase, de nuevo sin iniciar sesión. Con la interfaz en chino, las notas de la canción también solicitan a QQ Music los detalles de la canción por su ID de canción de QQ Music, igualmente sin iniciar sesión. Mientras suena QQ Music, esos mismos detalles se solicitan una vez por canción en cualquier idioma de la interfaz, para distinguir los audiolibros y otros programas hablados de las canciones (sus subtítulos se siguen mostrando, pero no se hace scrobble de ellos ni se muestran como canción). La fecha de nacimiento o de formación y los géneros de un artista se piden al catálogo de Apple Music por el ID del artista, de forma anónima. Las presentaciones de artista y de álbum de NetEase, las notas de la canción de QQ Music y esa petición al catálogo de Apple Music no se hacen mientras la fuente de letras correspondiente está desactivada; lo que ya se había obtenido se sigue mostrando. Cuando Apple Music no tiene portada animada para el álbum, su ID de álbum de QQ Music se envía a QQ Music para comprobar si hay una portada animada; si la hay, la dirección del vídeo se solicita por su ID de vídeo de QQ Music mientras la ventana de letra está abierta, y el vídeo se descarga del servidor de vídeo de QQ Music (tencentmusic.com), sin iniciar sesión. Si QQ Music tampoco tiene ninguna, el ID de NetEase Cloud Music de la canción se envía a NetEase para buscar una, con la identidad anónima de invitado que NetEase da a los visitantes sin cuenta; el vídeo viene del servidor de vídeo de NetEase (126.net). Mientras suena Kugou, el artista y el título van una vez a la búsqueda web de Kugou para encontrar la página web de la canción, sin iniciar sesión. Mientras Kuwo Music reproduce algo que informa sin álbum, el artista y el título van a la búsqueda de Kuwo, y el ID del álbum encontrado ahí se envía una vez a Kuwo para pedir los detalles de ese álbum, para distinguir el contenido hablado como cuentos y audiolibros (no se hace scrobble de ellos ni se tratan como canciones), sin iniciar sesión. Mientras suena Bodian Music, el ID de Kuwo del álbum de la canción se envía a Kuwo una vez por álbum con el mismo fin, también sin iniciar sesión. El fondo de Spotify Canvas de la ventana de letra solo lee la caché que Spotify guarda en tu Mac y no pide nada a Spotify; un vídeo encontrado ahí se descarga una vez de la CDN de Spotify (canvaz.scdn.co), enviando solo la dirección del vídeo. Las notas del álbum y las biografías de artistas también pueden buscar el álbum en YouTube Music por nombre de artista y de álbum (las canciones reproducidas en Kaset o en YouTube Music en la web usan los ID de álbum y de artista que informa el reproductor) y obtener la descripción de Wikipedia de sus páginas de álbum y de artista; para las canciones reproducidas en Soda Music, se solicitan las páginas públicas para compartir del álbum y del artista por los ID que informa Soda Music. Ninguna de las dos necesita cuenta. Con la interfaz en chino, para las canciones que suenan en Bodian Music y las que LX Music reproduce desde Kuwo, el ID de Kuwo de la canción se envía a Kuwo para buscar los ID de su álbum y su artista, y después se solicitan por esos ID las presentaciones del álbum y del artista, de nuevo sin iniciar sesión. Para las canciones reproducidas en Kugou Music, el motor pregunta una vez a Kugou a qué álbum pertenece el archivo que suena; con la interfaz en chino, después se solicita la presentación del álbum en Kugou por ese ID de álbum y la del artista por el ID del artista del álbum, de nuevo sin iniciar sesión.

</details>

<details>
<summary>Traducción</summary>

La traducción automática de respaldo (desactivada por defecto, y usada solo cuando la traducción de Apple en el propio equipo no está disponible) envía **el propio texto de la letra**, por fragmentos, primero al endpoint de traducción web de Google y lo que siga sin traducir a MyMemory; la petición a MyMemory lleva un parámetro de correo electrónico generado al azar, nunca el tuyo. Al descargar un modelo de traducción de Bergamot (la función viene desactivada), los archivos se obtienen de los servidores de Mozilla, que ven tu dirección IP y los idiomas que eliges. Ese es el orden por defecto: en «Fuentes de traducción» puedes cambiarlo y activar o desactivar cada fuente, y con todas las fuentes en línea desactivadas la letra no se envía a ningún sitio para traducirla. Microsoft Translator, DeepL y Niutrans están en la misma lista, desactivados por defecto; si activas uno, el texto también va a ese servicio cuando le toca, junto con la clave de API que introdujiste, que se guarda en el llavero de macOS. Google Traductor, en la misma lista, también admite tu propia clave de API de Google Cloud Translation: si la introduces, cuando le toca a Google el texto y la clave van primero a la API de Cloud Translation (translation.googleapis.com), y al endpoint de traducción web solo si la clave se rechaza o no hay conexión; esa clave también se guarda en el llavero. La fila Modelo de IA (también desactivada por defecto) envía el texto de la letra, y la clave de API si la introdujiste, a la dirección compatible con OpenAI que indiques, como OpenAI, Gemini, Claude, DeepSeek, OpenRouter o Groq; si apuntas a un modelo que se ejecuta en este Mac (Ollama, LM Studio), la letra no sale de tu Mac. Esa clave también se guarda en el llavero.

</details>

<details>
<summary>Segmentos de videoclips, consultas DNS y actualizaciones</summary>

Mientras suena un videoclip en YouTube Music, los cuatro primeros caracteres del hash SHA-256 del ID del vídeo van a SponsorBlock para encontrar los segmentos del vídeo que no son música, de modo que la letra cuadre con la imagen; con eso, SponsorBlock no puede saber de qué vídeo se trata. Cuando el DNS del sistema no logra resolver el dominio de una fuente de letras, este se resuelve mediante DNS sobre HTTPS a través de Cloudflare (1.1.1.1) y Google (8.8.8.8). La página «Acerca de» pide a la API de GitHub el número de estrellas como máximo una vez cada seis horas y, si te apuntas a las actualizaciones beta, la lista de versiones como máximo una vez por hora; las comprobaciones de actualizaciones descargan el appcast y la actualización de GitHub Releases o de la réplica del autor en dl.yudaotor.me (Actualización de software › Origen de actualizaciones; en Automático, en China continental se prueba primero la réplica) y no envían ningún perfil del sistema. Mientras Last.fm está conectado con la API Key integrada y esa clave tiene Pro, la página de Last.fm lee un archivo pequeño de la misma réplica como máximo una vez cada seis horas para mostrar cuándo vence Pro; la petición no lleva nada sobre ti.

</details>

<details>
<summary>Datos de uso anónimos</summary>

«Compartir datos de uso anónimos» está activado por defecto (Ajustes › Acerca de › Diagnóstico y datos; la pantalla de bienvenida del primer inicio tiene el mismo interruptor). Como máximo una vez al día envía al propio servidor del autor (telemetry.yudaotor.me, un Cloudflare Worker) un ID de instalación aleatorio generado en tu Mac, si Lyrimuse se instaló desde cero o se actualizó desde una versión anterior, las versiones de Lyrimuse y de macOS, el chip, el identificador de modelo del Mac (como `Mac17,3`) y, si la pantalla integrada tiene notch, su tamaño, si la pantalla admite tacto y el nivel, la posición y el tamaño de las ventanas del sistema cerca del notch que quedan por encima de las ventanas normales (solo se nombran los procesos propios de Apple), los idiomas de la interfaz y del sistema, la región configurada en macOS, qué funciones están activadas (formas de mostrar la letra, reproductores seleccionados, qué fuentes de letras integradas están desactivadas, qué algoritmo de coincidencia está elegido, los interruptores de traducción y pronunciación, si Lyrimuse se muestra en el Dock, se abre al iniciar sesión y recibe actualizaciones beta, si hay cuentas como Last.fm conectadas, en qué reproductores y navegadores de terceros confías (solo su ID de paquete), qué plataformas web emparejaste, si Lyrimuse se instaló con Homebrew o con una descarga directa, en qué formatos se guarda la sincronización palabra por palabra (TTML, YRC, etc.), los nombres de los ajustes que cambiaste respecto a su valor predeterminado (no sus valores), qué opción está elegida en los ajustes de opción única, como el estilo del icono de la barra de menús, en qué rango están el ancho, el ancho expandido y el tamaño de fuente de la letra en el notch, y qué permisos les faltan a los reproductores seleccionados), el estado de las actualizaciones (si están activadas la búsqueda automática y la descarga e instalación automáticas, cuánto lleva esperando una actualización ya descargada, el resultado de la última búsqueda de actualizaciones, qué orígenes usaron la última búsqueda y la última descarga y cuál está elegido, si Lyrimuse se ejecuta desde una carpeta Aplicaciones, una imagen de disco, una copia que macOS trasladó a una ubicación temporal u otro sitio (nunca la ruta) y cuánto tiempo lleva abierta), en qué reproductores se reprodujo música en días anteriores, cuántas veces se bloqueó la app (de los primeros bloqueos de cada día, también cuánto duró, cuánto después del arranque o de salir del reposo, el último reproductor usado, qué ventanas de Lyrimuse estaban abiertas, qué página de Ajustes se mostraba y cuántas veces se recalculó su diseño durante el bloqueo, si Ajustes estaba abierto, el estado térmico y la presión de memoria del sistema, cuántas páginas de memoria tuvo que volver a leer Lyrimuse del disco mientras tanto, cuánta memoria usaba Lyrimuse en ese momento (como rango), cuánto tiempo de CPU consumió el hilo principal durante el bloqueo, si estaba esperando algo o a que le tocara el procesador y con qué prioridad, con cuánto retraso se ejecutó la propia comprobación de bloqueos de Lyrimuse, si era un bloqueo de prueba provocado a propósito desde un enlace de depuración, si la pantalla estaba bloqueada o apagada, cuánto hacía que se había desbloqueado el Mac, si macOS había bajado la prioridad de Lyrimuse y la pila de llamadas del hilo principal: nombres de funciones del sistema y desplazamientos de código dentro de Lyrimuse, junto con el ID de compilación del programa en ejecución; si el bloqueo no se recuperó, también las pilas de llamadas de hasta otros cuatro hilos en la misma forma, con sus nombres de hilo o de cola), cuántos de esos bloqueos ocurrieron con la pantalla bloqueada o la prioridad rebajada, cuántas veces macOS cortó un bucle de diseño sin fin en una ventana de Lyrimuse (qué ventana, su nombre de clase y la fase de diseño) y cuántas veces abriste la ventana de letra, elegiste una letra a mano, ajustaste la sincronización, compartiste una tarjeta de letra, escribiste una letra en el archivo de la canción o expandiste la letra en el notch (y cuántas de esas veces con el dedo), y cuántas de las canciones que pusiste tenían letra sincronizada por palabra, por línea o solo texto, eran instrumentales o se quedaron sin letra (y cuántas de estas porque no respondió ninguna fuente, porque una fuente tiene la canción pero no la letra o porque ninguna la tiene), de qué fuente de letras salió la letra por palabra, por línea o solo texto, si la letra por palabra y por línea se leyó de tu Mac o se obtuvo de internet, y cuántas de las que tenían letra estaban en cada idioma (según la letra); cuando Lyrimuse o el motor de letras fallan, también envía un resumen del fallo (el tipo de excepción y la señal, el motivo que dio macOS para terminar el proceso (sin rutas; puede incluir la posición y el tamaño de una ventana), el día en que ocurrió, los nombres de las funciones de la pila sin rutas, el ID de compilación del programa que falló, qué tipos de ventanas de Lyrimuse estaban abiertas, qué página de Ajustes se mostraba, si Ajustes estaba abierto, y si fue un fallo de prueba provocado a propósito desde un enlace de depuración). Junto con la actividad de los días anteriores también envía, solo como rangos (por ejemplo, 200–400 MB) y nunca como cifras exactas, la memoria máxima que usaron Lyrimuse y el motor de letras cada día, la que usaron habitualmente a lo largo del día, cuánto tiempo de CPU usó cada uno por hora de funcionamiento y cuánto tiempo estuvieron visibles en pantalla cada día la ventana de letra y la de Ajustes. También envía, por reproductor y solo como rangos, el desfase de sincronización de las letras: cuántas canciones mostraron letra sincronizada en ese reproductor y, para el desfase final de cada canción, si se ajustó a mano ese día, se conservó de una calibración anterior o era el de una emisora de radio, si adelanta o retrasa la letra y de qué tamaño es (menos de 0,3 s, 0,3–1 s, 1–3 s, 3 s o más), además del rango del desfase que Ajustes aplica a ese reproductor. También cuenta, por día, qué pasó al escribir letras en archivos de canciones, por separado para «Escribir automáticamente en los archivos de canciones» y «Escribir en el archivo de la canción…»: cuántas escrituras salieron bien, cuántas reemplazaron una letra escrita por otra app y cuántas se omitieron o fallaron, con el motivo solo como tipo (por ejemplo, que el archivo está en la nube o que su formato no es compatible), más la extensión del archivo (como M4P) cuando no se puede escribir en ese formato o en sus etiquetas, y nunca el nombre ni la ruta del archivo. El día en que Lyrimuse se instala desde cero (no tras una actualización), envía además un único resumen de ese día: hasta dónde llegó la guía de configuración y si se completó, si se detectó un reproductor, se reprodujo una canción, se mostró una letra y se abrió la ventana de letra, cuántas canciones se reprodujeron y cuántas de ellas se quedaron sin letra (solo como rangos), y si cada permiso que pidió la guía se concedió, se denegó, se pidió y sigue sin respuesta o se omitió. Nunca envía títulos de canciones, artistas, álbumes, rutas locales, nombres de cuenta ni credenciales; el servidor no guarda direcciones IP, solo el país o la región que Cloudflare deduce de ellas. Si lo desactivas, no se envía nada.

</details>

<details>
<summary>Cuentas que conectas: Last.fm, ListenBrainz, Discord</summary>

Aparte de eso, solo los servicios que conectes tú: Last.fm, ListenBrainz, las plataformas de notificaciones push y el relé web opcional (cuya página de los 10 artistas más escuchados busca los avatares de los artistas en Deezer). Con «Mostrar en Discord» activado en los ajustes de Discord, el título, el artista, el álbum, el nombre del reproductor, el progreso de reproducción, la URL de la portada y los enlaces a la canción y al artista (además de la línea que se está cantando y los enlaces de tus botones, si los activas) se pasan a la app de Discord de tu Mac, que los muestra en tu perfil; la portada es la que proporciona el propio reproductor, la que ya está en tu propio relé web o, cuando es posible, la misma imagen en NetEase Cloud Music, QQ Music o Apple Music (cuando el motor cambia a la portada propia de tu reproductor, descarga una vez una miniatura de esa imagen para comprobar que coinciden); si no, se busca en iTunes por el ID de canción o de álbum de Apple Music (o por artista + título), y para un vídeo sin nada más se usa la URL de la miniatura de YouTube del vídeo. Con Apple Music, la búsqueda por ID de canción también se hace cuando el relé ya tiene la portada, para obtener la página del artista. Una vez conectado, el avatar de Discord que se muestra en Ajustes (y, si llevas una, la decoración de tu avatar para la vista previa) se descarga del servidor de imágenes de Discord (cdn.discordapp.com), y mientras la página de Discord de Ajustes está abierta, su vista previa descarga la portada desde la URL de tu estado para dibujarla.

</details>

<details>
<summary>Portadas más nítidas cuando la del reproductor es pequeña</summary>

Cuando la portada propia del reproductor es pequeña, el motor descarga miniaturas de la portada que coincide en NetEase Cloud Music, QQ Music o Apple Music, de la portada que guarda el propio reproductor (incluidos los servidores de imágenes de KKBOX y Amazon Music, y los de Kuwo y Migu que hay detrás de las portadas de LX Music y Bodian Music) y de las portadas que vienen con los resultados de las fuentes de letras (como los servidores de imágenes de Kugou, Soda Music y Deezer), para comprobar si son la misma imagen; cuando la URL de una portada no indica su tamaño, también descarga el principio de la imagen para leer sus dimensiones. Solo se envía la URL de la imagen.

</details>

<details>
<summary>Letra web y Salida a OBS</summary>

Con «Letra web» o «Salida a OBS» activados (ambos desactivados por defecto), Lyrimuse sirve una página en este Mac (puertos 3939 y 3940, salvo que los cambies); solo este Mac puede abrirla hasta que actives «Permitir acceso desde la red local», y a partir de ahí los dispositivos de tu red que tengan el enlace (lleva una clave aleatoria) pueden ver la letra actual, la portada y el progreso y, con «Permitir control remoto» activado, controlar la reproducción. No envía nada a ningún sitio por su cuenta.

</details>

<details>
<summary>Fuentes de letras personalizadas</summary>

Si has añadido fuentes de letras personalizadas y están activadas (en Laboratorio; no hay ninguna hasta que añades una), al buscar letras cada script que hayas añadido recibe el título, el artista, el álbum y la duración de la canción y, si se conoce, su ISRC, además del idioma de la interfaz, el idioma de traducción que hayas elegido y, si se conoce, el idioma de la canción; un script solo puede enviar peticiones a los hosts que declara, y lo que les envía depende del script. Un script también puede declarar que quiere recibir ID de canciones: la fila «ID de canciones» que se muestra antes de añadirlo indica cuáles pide y, una vez que lo confirmas, Lyrimuse le entrega también los ID correspondientes que proporcione el reproductor cuando busca la letra de la canción que está sonando o de las que van después. Son diez tipos: el ID de la pista en el catálogo de Apple Music, el ID de pista de Spotify, el ID de vídeo de YouTube, el ASIN de Amazon Music y el ID de canción de NetEase, QQ Music, Soda Music, Kugou, Kuwo y KKBOX. El script recibe solo los que declaró y que Lyrimuse conoce en ese momento; proceden del reproductor y de los datos que este guarda en tu Mac, y Lyrimuse no hace ninguna petición para averiguarlos. Por el tipo de ID que recibe, el script también sabe en qué servicio se está reproduciendo la canción. Un ISRC puede indicarle lo mismo, porque Lyrimuse solo lo obtiene del reproductor con Spotify y Amazon Music. Un script también puede declarar que quiere recibir los ID que encuentren otras fuentes de letras, indicados en la fila «ID de otras fuentes»: una vez que lo confirmas, en esas mismas búsquedas recibe además los ID de canción de NetEase y QQ Music que las fuentes integradas de NetEase y QQ Music hayan encontrado para la canción en esa búsqueda. No hay ninguno cuando esa fuente está desactivada o no encontró la canción, y Lyrimuse no hace ninguna petición adicional para obtenerlos. Las demás búsquedas (reintentos con otra grafía del artista o del título, búsquedas en segundo plano, búsqueda manual y el botón «Probar») siguen enviando solo los datos de la canción indicados arriba; si prefieres no compartir estos ID, no añadas un script que los declare, o desactiva o elimina esa fuente. Un script puede pedir que se vuelva a obtener la letra de las canciones que ya usan las suyas, por ejemplo cuando empieza a ofrecer más contenido: la próxima vez que suene una de esas canciones, Lyrimuse le pide la letra de nuevo y le envía los datos de la canción indicados arriba y el resultado de búsqueda que el script devolvió entonces para ella. Las letras que devuelve un script pueden ir acompañadas de la dirección de una portada en uno de los hosts que declara. Lyrimuse descarga la imagen desde esa dirección cuando no ha encontrado ninguna portada por otra vía y usa esta, y cuando la portada que proporciona el reproductor es pequeña, para comprobar si la del script es una copia más nítida de la misma imagen; si lo es, se usa esa copia. El Gestor de letras también la descarga para mostrar la portada junto a los resultados del script, por ejemplo al buscar letras. Todas estas descargas van solo a los hosts que declara el script, y no se hace ninguna mientras la fuente está desactivada. La dirección en sí nunca se envía a ListenBrainz ni a Discord, y el relé web muestra una copia que el motor descargó y subió a tu relé. Un script puede declarar ajustes, que rellenas desde el panel de detalles de la fuente: los valores de texto se guardan sin cifrar en este Mac y el script puede leerlos; las credenciales se guardan en tu llavero de inicio de sesión, un ítem por fuente que se elimina al quitar la fuente, y Lyrimuse no entrega sus valores al script: solo los pone, donde el script lo pide, en las cabeceras de las peticiones dirigidas a los hosts que declaró. Un script también puede declarar que lee una carpeta: cuando eliges una, el script puede leer los nombres (incluidos los de las subcarpetas), tamaños, fechas de modificación y contenido de los archivos .lrc, .ttml y .txt de esa carpeta y de sus subcarpetas hasta dos niveles, y puede enviarlos a los hosts que declara; no recibe la ubicación de la carpeta ni los demás archivos que contiene. Cuando añades una fuente con «Pegar URL…», Lyrimuse descarga el script desde la URL https que introdujiste; para buscar actualizaciones, lo descarga una vez más desde la URL de actualización que indica el script (o, si no indica ninguna, desde la URL con la que se añadió): cuando haces clic en «Buscar actualizaciones» o «Actualizar…» y, mientras «Buscar actualizaciones automáticamente» está activada (lo está por defecto), como máximo una vez al día por cada fuente activada o desactivada automáticamente. Estas peticiones llevan únicamente el número de versión de Lyrimuse: ni cookies, ni cuenta, ni datos de la canción o del dispositivo, ni la versión del script que tienes instalado. Los datos de uso anónimos no incluyen los nombres, las direcciones ni los hosts de tus scripts, y las letras que provienen de ellos se cuentan bajo una sola etiqueta.

</details>

## Estructura del proyecto

Este repositorio es la app:

- [`lyrimuse/`](lyrimuse): la app en sí (Swift, SwiftUI + AppKit)
- [`lyrimuse-engine/`](lyrimuse-engine): el motor en segundo plano que obtiene la letra y la portada y se las pasa a la app (Go); se compila e incluye en la app automáticamente

<details>
<summary>La página web opcional: dos repositorios hermanos</summary>

La experiencia web opcional vive en dos repositorios hermanos, así que puedes hacer fork de cualquiera de ellos sin tocar la app:

| Repositorio | Función |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | La propia página web «en reproducción» para compartir, más una plantilla lista para hacer fork |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | El relé de Cloudflare Worker + la insignia de README en directo que hay detrás, con una guía completa de configuración desde cero |

```
this repo (app + engine)  ──push──▶  nowplaying-workers (relay)  ◀──read──  nowplaying (web page)
```

</details>

## Créditos

Gracias a [LyricsX](https://github.com/ddddxxx/LyricsX), que mostró lo que podía ser la letra en el escritorio del Mac.

<details>
<summary>Proyectos de código abierto y datos de la comunidad sobre los que se construye Lyrimuse</summary>

- [media-control](https://github.com/ungive/media-control) y [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter): leer lo que suena en macOS
- [Sparkle](https://github.com/sparkle-project/Sparkle): actualizaciones desde la app
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts): atajos globales
- [OpenCC](https://github.com/BYVoid/OpenCC): conversión entre chino simplificado y tradicional
- [rime-cantonese](https://github.com/rime/rime-cantonese): Jyutping cantonés
- [taibun](https://github.com/andreihar/taibun) y [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase): Tâi-lô del min nan
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db): letras palabra por palabra hechas por la comunidad
- [LRCLIB](https://lrclib.net): base de datos abierta de letras sincronizadas
- [Better Lyrics](https://better-lyrics.boidu.dev/): caché pública de letras de una extensión de navegador de código abierto
- [Unison](https://unison.betterlyrics.org/): base de datos de letras abierta creada por su comunidad; sus datos se usan bajo la Unison Community License 1.0
- [SponsorBlock](https://sponsor.ajay.app): segmentos no musicales en los videoclips

</details>

Los textos de las licencias están en [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).
