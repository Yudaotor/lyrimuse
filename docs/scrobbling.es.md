# Cómo hace Lyrimuse scrobble en Last.fm y ListenBrainz

*[English](scrobbling.md) · [简体中文](scrobbling.zh-CN.md) · [日本語](scrobbling.ja.md) · [한국어](scrobbling.ko.md) · **Español** · [Français](scrobbling.fr.md) · [Deutsch](scrobbling.de.md) · [Italiano](scrobbling.it.md) · [Português (Brasil)](scrobbling.pt-BR.md) · [Tiếng Việt](scrobbling.vi.md) · [Русский](scrobbling.ru.md) · [Українська](scrobbling.uk.md) · [ไทย](scrobbling.th.md) · [Türkçe](scrobbling.tr.md) · [हिन्दी](scrobbling.hi.md)*

Lyrimuse puede enviar tus reproducciones a Last.fm, a ListenBrainz o a los dos. Las reglas de §1 deciden si una reproducción cuenta en cualquiera de ellos, y ambos la reciben a partir de la misma lectura del reproductor. Cada servicio tiene su propio momento de envío, su interruptor de canciones cortas, su lista de reproductores y su modo de coincidencia. §2, §4 y §5 tratan solo de Last.fm; §7 trata de ListenBrainz.

## 1. Cuándo cuenta una reproducción

Una reproducción se envía cuando se cumplen **todas** estas condiciones:

| Regla | Valor |
|---|---|
| Se ha reproducido lo suficiente | la mitad de la canción, con un máximo de 240 s, o 240 s si no se conoce la duración. Cada servicio puede esperar más: consulta §1b |
| La canción dura lo suficiente | `≥ 30s` (se aceptan las canciones de duración desconocida). Se puede desactivar: consulta §1a |
| No es un anuncio | Las pausas publicitarias de Spotify se detectan y se omiten |

La reproducción se muestrea cada 5 segundos y el tiempo transcurrido se cuenta con el reloj real, así que al pausar se detiene el recuento y saltar hacia delante no lo infla. Si entre dos muestras pasan más de 60 segundos (el Mac entró en reposo o el motor se reinició), ese intervalo se descarta en lugar de contarse.

Estos umbrales coinciden con las [pautas de scrobbling de Last.fm](https://www.last.fm/api/scrobbling).

### 1a. Canciones de menos de 30 segundos

Ajustes → Last.fm → *Reglas* → **Hacer scrobble de canciones de menos de 30 s** (`scrobble_short_tracks`,
**desactivado** por omisión). La regla de Last.fm *"The track must be longer than 30 seconds"* (la canción debe durar más de 30 segundos) es una regla del lado del cliente:
el servidor no rechaza las canciones cortas ni tiene un código de descarte por «demasiado corta». Aun así, todos los clientes de scrobble
habituales la respetan, así que Lyrimuse también lo hace por omisión. Al activarlo, las canciones cortas cuentan en cuanto
cumplen la regla de la mitad (una canción de 20 segundos necesita 10). Este interruptor es solo para Last.fm.
ListenBrainz tiene el suyo, **Enviar canciones de menos de 30 s** (§7b), también desactivado por omisión.

### 1b. Momento del scrobble

Ajustes → Last.fm → *Reglas* → **Momento del scrobble** (`lastfm_scrobble_point`,
**50%** por omisión). Hasta dónde debe reproducirse una canción para que se haga scrobble en Last.fm:

| Ajuste | Valor | Se hace scrobble cuando |
|---|---|---|
| **50%** (por omisión) | `50` | se cumple la regla de Last.fm de arriba: la mitad de la canción, con un máximo de 4 minutos |
| 75% / 90% | `75` / `90` | se ha reproducido el 75% / 90% de la duración de la canción: solo cuenta el tiempo reproducido, sin el límite de 4 minutos |
| Al final | `end` | la canción se reproduce hasta el final; saltar hacia delante no cuenta |

La regla de Last.fm es un mínimo, así que no hay ningún ajuste por debajo del 50%. Este ajuste es solo para Last.fm:
ListenBrainz tiene su propio **Momento del envío** con las mismas cuatro opciones (§7b), y el relé web siempre envía al
llegar al 50%. Si una canción se salta antes de ese punto, no se envía nada a ese servicio: es el ajuste haciendo su
trabajo, no un scrobble perdido. Las canciones de duración desconocida siguen la regla por omisión.

*Al final* se decide según la última posición de reproducción observada cuando cambia la canción: quedar a 12
segundos o menos del final (el 10% de la duración en canciones cortas) cuenta como reproducida entera, así que el fundido cruzado
de un reproductor o una transición sin pausas no impide el scrobble.

## 2. Qué se envía a Last.fm

`track.scrobble` escribe la entrada permanente en tu historial; `track.updateNowPlaying` activa el indicador
de «escuchando ahora» y no guarda nada.

| Campo | `track.scrobble` | `track.updateNowPlaying` |
|---|---|---|
| `artist` | ✅ | ✅ |
| `track` | ✅ | ✅ |
| `timestamp` | ✅ | — |
| `album` | si no está vacío | si no está vacío |
| `duration` | si se conoce | si se conoce |

No llega nada más a Last.fm. Su API también acepta `mbid`, `albumArtist`, `trackNumber`,
`chosenByUser`, `streamId` y `context` en un scrobble; Lyrimuse no envía ninguno.

## 3. Qué no se reescribe

En el modo *Sin procesar* de cualquiera de los dos servicios, los nombres de artista, canción y álbum se envían
exactamente como los informó el reproductor. (*Inteligente* y *Personalizado* pueden cambiar los nombres en ambos servicios: consulta §4 y §7c.)
El único procesamiento que se aplica es la limpieza de caracteres invisibles: los espacios de no separación y los de ancho completo
pasan a ser espacios normales, se eliminan los caracteres de ancho cero y los BOM, las secuencias de espacios se reducen
a uno y se recortan los espacios del principio y del final. Sin esto, un espacio de no separación invisible
crea una entidad de artista aparte en Last.fm.

No se cambia nada visible: ni las mayúsculas, ni el chino tradicional frente al simplificado, ni los
subtítulos entre paréntesis, ni los créditos de varios artistas. `PRINCE` sigue siendo `PRINCE`, `無所謂` sigue siendo
`無所謂`, y `一口 (The Day You Left Me)` conserva su subtítulo.

Por qué las instalaciones existentes siguen en *Sin procesar* y por qué *Inteligente* solo acepta una entrada que el catálogo ya tiene (§4):

- Lyrimuse hacía justo eso. Una auditoría de una biblioteca real de unas 2500 canciones encontró unos 200
  nombres de artista reescritos, entre ellos `USA for Africa` → `Xtc Planet` y `LBI利比` → `Safehse`.
  Los scrobbles ya escritos en una página pública de artista de Last.fm no se pueden corregir después: la
  base de datos de correcciones está congelada.
- La guía de scrobbling de Last.fm lo dice dos veces: *"Do not use the corrections returned by the now
  playing service as input for the scrobble request, unless they have been explicitly approved by
  the user."* (no uses las correcciones que devuelve el servicio de «escuchando ahora» como entrada de la petición de scrobble, salvo que el usuario las haya aprobado explícitamente). Su indicador `autocorrect` está
  [documentado como heredado](https://support.last.fm/t/scrobbles-of-japanese-artists-getting-separated-by-romanization-of-their-name/119906).
- De nueve clientes de scrobble de código abierto analizados (Web Scrobbler, Pano Scrobbler, Navidrome, Maloja,
  rescrobbled, mpdscribble, mpdas, Koito, multi-scrobbler), ninguno reescribe por omisión los nombres de artista a partir de una
  búsqueda externa.

## 4. Modo de coincidencia

Esta sección trata de Last.fm. ListenBrainz usa los mismos modos, la misma consulta al catálogo y la misma grafía (§7c).
Ajustes → Last.fm → *Reglas* → **Modo de coincidencia**
(`lastfm_match_mode` en `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-features.json`):

| Modo | Valor | Efecto |
|---|---|---|
| **Inteligente** (por omisión en instalaciones nuevas) | `smart` | Busca la entrada de esta canción en el catálogo de Last.fm y envía el artista y el título de esa entrada (ver abajo) |
| Personalizado | `custom` | Elige qué partes pueden cambiar: ver abajo |
| **Sin procesar** (por omisión en instalaciones existentes) | `raw` | Exactamente lo que informa el reproductor, sin conectarse a la red |

*Personalizado* añade dos filas, una para el título y otra para el artista:

| Fila | Opción | Efecto |
|---|---|---|
| **Título** | Coincidencia | El título puede sustituirse por la grafía de la entrada del catálogo, y se quita « - Single» / « - EP» del álbum (`lastfm_match_track`) |
| | Sin procesar | El título se envía tal cual |
| **Artista** | Coincidencia | El artista puede sustituirse por la grafía de la entrada del catálogo (`lastfm_match_artist`) |
| | Solo el primero | Recorta un crédito conjunto a su primer artista (`Khalil Fong & Fiona Sit` → `Khalil Fong`): solo manipula texto, sin conectarse a la red (`lastfm_match_first_artist_only`) |
| | Sin procesar | El artista se envía tal cual |

Si solo una de las dos filas está en «Coincidencia», **un candidato solo se acepta si el otro campo ya
coincide**; si no, el resultado sería una combinación que no existe en el catálogo, que acaba de nuevo
en una entrada fantasma con un solo oyente: tú.

«Solo el primero» es distinto de «Coincidencia»: se aplica **solo cuando no se ha encontrado ninguna coincidencia**. Una
grafía encontrada ya es la entrada que Last.fm reconoce, y recortarla la convertiría en una
entrada que no existe: `Hall & Oates / Maneater` (800 000 oyentes) se quedaría en `Hall`. Así que
título «Sin procesar» con artista «Solo el primero» es, byte a byte, el antiguo modo *Solo el primero*, todavía sin conectarse a la red.

*Sin procesar* sigue siendo el predeterminado allí donde ya existe un `lyrimuse-features.json`, porque recortar un
crédito es irreversible: borra a Fiona Sit de tu historial. La opción homónima de Navidrome
(`Lastfm.ScrobbleFirstArtistOnly`) también está desactivada por omisión.

La separación es conservadora: `/` se trata aparte de `,` y `&`, así que `K/DA` y `AC/DC` no
se dividen en `K` y `AC`.

### Modo inteligente

Lo que informa el reproductor y el nombre que el catálogo de Last.fm da a la misma grabación a menudo no tienen los
mismos caracteres, y enviarlo tal cual hace que la reproducción caiga en una entrada «fantasma»: sin MBID, sin álbum, con
duración cero y un solo oyente: tú. Medido con 《那个女孩》 de David Tao: el reproductor informa
`陶喆, 卢广仲 / 那个女孩`, que Last.fm no tiene en absoluto; la versión simplificada `陶喆 / 那个女孩` tiene
126 oyentes; y la entrada real de la canción es la tradicional **`陶喆 / 那個女孩`: 889 oyentes,
4580 reproducciones y duración en el catálogo**. El propio `autocorrect` de Last.fm no ayuda: no relaciona
el chino tradicional con el simplificado.

Por eso *Inteligente* busca la canción antes de enviarla:

1. `track.getInfo` tal como se informó. **Si tiene MBID**, no se toca nada, nunca. Un MBID es la
   señal más fuerte de una identidad real en el catálogo, y es lo que evita que una colaboración bien acreditada
   (Hall & Oates) se mueva a una página en solitario por tener «más oyentes».
2. Si no, los candidatos se reúnen de **exactamente tres sitios**: tal como se informó, el primer artista
   acreditado y las entradas de ese artista cuyo título normalizado da la misma clave
   (`artist.getTopTracks`, que ya viene ordenado por oyentes).
3. Entre los candidatos que Last.fm tiene realmente en su catálogo (con MBID, o con ≥ 500 oyentes, o con una duración
   en el catálogo; una entrada fantasma no tiene ninguna de las tres), gana el más escuchado, se
   verifica su duración y se envían su artista y su canción: se decide una vez y se mantiene para siempre. Si ningún
   candidato cumple los requisitos, se envía tal como se informó y se vuelve a comprobar a los 90 días.

A propósito, **no** usa `track.search`: busca la cadena literal, así que ni
encuentra la entrada tradicional ni descarta resultados con el mismo título pero de otra canción, como
`张泽熙 / 那个女孩`. La normalización de títulos solo unifica diferencias de grafía de una misma grabación: chino tradicional
frente a simplificado, variantes de caracteres, diacríticos, créditos de artistas invitados (`(feat. X)`) y etiquetas de reedición
(`(Remastered 2014)`, `(Bonus Track)`). **Las marcas de Live, Remix, acústico e instrumental se conservan
siempre**: son grabaciones distintas. El candidato ganador también tiene que superar una comprobación de duración
(se rechaza si ambos lados conocen una duración y difieren en más de 8 segundos).

Medido sobre 240 canciones reales: 33 reescritas, 162 enviadas tal cual y 45 sin decidir. Ejemplos:

| Informado | Enviado | Oyentes |
|---|---|---|
| `周杰倫 / 手写的从前` | `周杰倫 / 手寫的從前` | 100 → 4515 |
| `Wang Leehom / 奇遇的起点` | `王力宏 / 奇遇的起點` | 1 → 144 |
| `SZA & Phoebe Bridgers / Ghost in the Machine` | `SZA / Ghost in the Machine (feat. Phoebe Bridgers)` | 175 → 856 376 |
| `PRINCE / Walk Don't Walk (2023 Remaster)` | `Prince / Walk Don't Walk` | 231 → 16 178 |

Cualquier fallo en la búsqueda (red, límite de peticiones, respuesta mal formada, lista de canciones inaccesible) envía las etiquetas
tal como se informaron y no guarda nada en caché, así que un tropiezo nunca se convierte en una decisión permanente. Las decisiones se guardan en
`~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-lastfm-catalog.json` junto con las pruebas que las motivaron; borra el
archivo para que todo se vuelva a decidir.

Las claves antiguas se siguen leyendo pero ya no se escriben, y se migran sin cambiar el comportamiento:
`lastfm_scrobble_artist_mode` pasa `smart` → Inteligente, `all` → Sin procesar y `first` → Personalizado con título
«Sin procesar» y artista «Solo el primero»; el booleano anterior `lastfm_scrobble_first_artist_only=true` es
equivalente a `first`.

## 5. Si falla un scrobble en Last.fm

Los fallos se clasifican, porque la respuesta correcta es distinta en cada caso. Abajo, «anotarlo» significa que la reproducción se
escribe en un registro local, que un **envío diferido** (que se inicia a mano con «Enviar pendientes», junto al recuento
«N reproducciones por enviar» bajo tus reproducciones recientes) puede enviar más tarde.

| Qué ocurrió | Qué hacemos |
|---|---|
| Consta que la petición nunca salió de tu Mac (DNS, fallo de conexión) | Anotarlo; el envío diferido puede enviarlo |
| El servidor la rechazó por un motivo que garantiza que no se guardó (credenciales incorrectas, límite de peticiones) | Anotarlo; el envío diferido puede enviarlo |
| Se envió, pero no se sabe el resultado (tiempo de espera agotado, conexión cortada, error ambiguo del servidor) | Anotarlo, pero el envío diferido **nunca** lo reintentará automáticamente |
| El servidor recibió la canción y rechazó el contenido en sí | No anotarlo; mostrar el motivo real que da el servidor |

La tercera fila existe porque un tiempo de espera agotado puede significar que Last.fm guardó la reproducción y solo se perdió la confirmación.
Reintentarlo crearía un duplicado que habría que borrar a mano, así que un fallo ambiguo
nunca se reintenta automáticamente.

El envío diferido solo llega a **13 días** atrás. Una vez que se ha intentado enviar una reproducción, la vía en tiempo real nunca
vuelve a enviarla: la reproducción se marca como intentada *antes* de que salga la petición, no después de que
tenga éxito, así que un cierre inesperado a mitad de la petición no puede producir un segundo envío.

## 6. Dónde se fusionan los nombres

Last.fm recibe lo que informó el reproductor, así que una biblioteca que informa de la misma persona como
`Khalil Fong` y como `方大同` mostrará allí dos artistas.

Dentro de Lyrimuse, los recuentos de reproducciones, las listas y los números de «Reproducción n.º N» los fusionan, mediante
la unificación de chino tradicional y simplificado, alias de nombres romanizados, la eliminación del ruido del catálogo
(`(Remastered 2014)`, `(feat. …)`, `(Explicit)`) y una tabla de alias por artista. La fusión se hace
en local y no antes del envío porque una fusión local errónea se deshace al actualizar, mientras que un
scrobble erróneo es una edición permanente de una página pública.

## 7. ListenBrainz

Ajustes → Plataformas vinculadas → ListenBrainz. Para conectarte, pega tu token de usuario; Lyrimuse lo comprueba con ListenBrainz antes de guardarlo. Si una reproducción cuenta lo decide §1. Los ajustes de abajo son solo de ListenBrainz, así que cambiarlos no afecta a Last.fm.

### 7a. Qué se envía

Una reproducción terminada se envía como escucha `single` con su hora en `listened_at`. `playing_now` muestra la línea «escuchando ahora» en tu perfil y no guarda nada.

| Campo | Cuándo |
|---|---|
| `artist_name`, `track_name` | siempre |
| `release_name` | cuando el reproductor indicó un álbum o se encontró uno en el catálogo de Apple Music |
| `duration_ms` | cuando se conoce |
| `media_player`, `submission_client`, `submission_client_version`, `source` | siempre; `source` es `mac`, o `iphone` para las reproducciones copiadas desde tu iPhone |
| `isrc` | cuando el reproductor indicó el ISRC o este se verificó |
| `recording_mbid` | cuando ese ISRC coincide con una sola grabación de MusicBrainz, o cuando *Inteligente* / *Personalizado* encuentra la grabación (§7c) |
| `artist_mbids`, `release_mbid` | cuando *Inteligente* / *Personalizado* los encuentra (§7c) |
| `spotify_id`, `origin_url`, `music_service` | solo cuando esta reproducción fue en Spotify, en la app o en el reproductor web |
| `lyrics`, `lyrics_tr`, `lyrics_roma`, `lyrics_yrc` | si están en caché: la letra, la traducción, la romanización y la sincronización por palabra. Una escucha puede ocupar como mucho 10 KB, así que se quitan desde el final de esta lista hasta que cabe |
| `cover_url`, `accent_color`, enlaces a la canción (`apple_music_url`, `spotify_url`, etc.), `cover_source`, `lyrics_source` | cuando se conocen. La portada de una fuente de letras personalizada nunca se envía, y el nombre de una fuente personalizada se envía solo como `plugin` |
| `progress_ms`, `progress_ts`, `playback_rate` | la posición de reproducción, para las barras de progreso en directo |

### 7b. Reglas

Todo está en la página de ListenBrainz: el primer interruptor arriba, bajo la cuenta, y el resto en *Reglas*. Las claves están en `lyrimuse-features.json`.

| Ajuste | Clave | Por omisión | Efecto |
|---|---|---|---|
| **Enviar escuchas a ListenBrainz** | `listenbrainz_submit` | activado | Desactivado: no se envía nada, ni siquiera «escuchando ahora», y la cola de reenvío espera. Cada reproducción que llega al momento de envío se anota en el registro local; envíalas cuando quieras con **Enviar escuchas locales pendientes** (§7e), aunque el interruptor esté desactivado |
| **Momento del envío** | `listenbrainz_scrobble_point` | 50% | 50% / 75% / 90% / Al final, igual que en §1b |
| **Enviar canciones de menos de 30 s** | `listenbrainz_short_tracks` | desactivado | igual que en §1a |
| **Reproductores que se envían** | `listenbrainz_excluded_bundles` | todos | Un reproductor desactivado aquí no envía nada a ListenBrainz. Es aparte de *Reproductores para scrobble* de Last.fm |
| **Modo de coincidencia** | `listenbrainz_write_mode` | Inteligente | consulta §7c |

Sin token, las reproducciones se anotan en el registro local igual que con el envío en pausa.

### 7c. Modo de coincidencia

| Modo | Valor | Efecto |
|---|---|---|
| **Inteligente** (por omisión) | `smart` | Artista, título y álbum con la misma grafía que *Inteligente* de Last.fm (§4): el artista y el título de la entrada del catálogo de Last.fm, sin ` - Single` / ` - EP` en el álbum; se consulta aunque Last.fm no esté conectado. La grabación que ListenBrainz encuentra para las etiquetas originales añade `recording_mbid` y `artist_mbids`, y `release_mbid` si el nombre del álbum coincide; si cambió el artista o el título, solo cuando la grabación también coincide con la nueva grafía || Personalizado | `custom` | *Título* y *Artista* por separado, con las mismas opciones y resultados que *Personalizado* de Last.fm (§4); los ID de MusicBrainz se añaden como en Inteligente || Sin procesar | `raw` | Exactamente lo que informa el reproductor, sin consulta |

La consulta es el propio `GET /1/metadata/lookup/` de ListenBrainz, con tu token y un máximo de 3 segundos. Los resultados se guardan en caché 7 días, o 1 día si no se encontró nada. Si se agota el tiempo, hay un error, no hay resultado o el resultado no coincide ni en artista ni en título con las etiquetas, la escucha sale tal cual. Si el ISRC ya apunta a otra grabación, manda el ISRC. El modo se aplica en el momento de enviar, así que las escuchas en cola y las del envío pendiente usan el modo elegido en ese momento. Las escuchas ya enviadas no se modifican nunca. Inteligente también es el modo por omisión en instalaciones existentes.

### 7d. Si falla un envío

| Qué pasó | Qué hacemos |
|---|---|
| La canción sigue sonando | Reintento a los 15 s, 30 s y 1 min, y después cada 2 min |
| La canción ya terminó | La escucha entra en una cola de reenvío (`lyrimuse-lb-retry.json`), que se reenvía en orden cada 5 minutos |
| La cola supera las 1000 escuchas | Las más antiguas pasan a un archivo (`lyrimuse-lb-unsent.jsonl`) y vuelven a la cola, de 200 en 200, cuando esta se vacía |
| ListenBrainz rechazó el contenido (400 / 413) | No se reintenta; el contenido original se queda en el archivo |
| Token rechazado (401 / 403) | Las escuchas esperan en la cola, aparece una notificación y la fila de ListenBrainz en la barra lateral se pone roja. Con un token nuevo se reanuda el envío |
| Límite de peticiones (429) | Todos los envíos esperan una pausa común: 30 s, luego 1, 2, 4 y 8 minutos |

Reenviar es seguro porque ListenBrainz guarda una sola escucha por usuario, hora y nombre de canción: si una escucha llegó y solo se perdió la respuesta, el reenvío no crea otra. La fila de la barra lateral se pone naranja cuando la escucha más antigua de la cola lleva 30 minutos esperando.

### 7e. Enviar escuchas locales pendientes

**Enviar escuchas locales pendientes** (arriba en la página, bajo la cuenta) envía las reproducciones del registro local que ListenBrainz aún no tiene: las de cuando el envío estaba en pausa o no había token, y las anotadas porque Last.fm no estaba conectado o falló un scrobble. Omite las canciones de prueba, las de menos de 30 segundos (salvo que *Enviar canciones de menos de 30 s* esté activado), las de reproductores desactivados en *Reproductores que se envían* y las que siguen en la cola de reenvío o en el archivo. Antes de enviar, lee tus escuchas públicas del mismo periodo; una escucha en el mismo segundo, o a menos de 10 segundos con el mismo título o artista, se da por existente. El resto se envía como escuchas `import`, hasta 1000 por petición. La cápsula bajo la cuenta muestra cuántas escuchas esperan; al pulsarla se listan con sus fechas (hora, artista, título, reproductor) y puedes quitar las que no quieras enviar (solo dejan de enviarse a ListenBrainz). No se envía nada hasta que pulsas **Enviar pendientes**, a su lado.

**Importar desde archivo** (en la tarjeta *Reglas*) hace lo mismo con un historial de Last.fm que hayas exportado tú: elige un archivo JSON o CSV exportado con lastfm.ghan.nl o lastfmstats.com (la exportación de datos propia de Last.fm no es compatible). El archivo solo se lee en tu Mac. Lyrimuse lee tus escuchas públicas del periodo que cubre el archivo y da por presentes las que cumplen la misma regla de arriba; luego la fila muestra cuántas escuchas no están en ListenBrainz y su rango de fechas, y puedes verlas en una lista. No se envía nada hasta que pulses **Enviar pendientes**: salen como escuchas `import`, hasta 1.000 por solicitud; puedes detenerlo y continuar más tarde, y una escucha ya enviada no se vuelve a enviar. Mientras la importación de Last.fm esté activada para tu cuenta en el sitio web de ListenBrainz, la fila queda desactivada, porque esas escuchas se registrarían dos veces.

### 7f. Eliminar una escucha

En la página de ListenBrainz, haz clic derecho en una escucha de las recientes y elige **Eliminar esta escucha…**. Lyrimuse envía `POST /1/delete-listen` con la hora de la escucha y su `recording_msid`, usando tu token. ListenBrainz la borra a la siguiente hora en punto; Lyrimuse la quita de sus propios recuentos al momento. Last.fm no tiene una API pública para borrar scrobbles, así que su página no tiene esta opción.

### 7g. Si vienes de Last.fm

ListenBrainz empieza vacío: solo tiene lo que se le envía después de conectarlo. Si hasta ahora solo usabas Last.fm:

1. Conecta ListenBrainz. A partir de ahí, cada reproducción va a los dos servicios.
2. Exporta tu historial de Last.fm con lastfm.ghan.nl o lastfmstats.com en JSON o CSV. **Abrir página de exportación…**, en la fila *Importar desde archivo*, muestra los dos; son herramientas de terceros hechas por particulares. En lastfmstats.com, espera a que la página termine de cargar antes de descargar, o el archivo saldrá incompleto.
3. Elige el archivo en **Importar desde archivo** y haz clic en **Enviar pendientes** (§7e). Las escuchas que ya están en ListenBrainz se omiten.

Mientras Last.fm esté conectado y no hayas importado nada, *Sugerencias* en la página de ListenBrainz muestra estos pasos; ocúltalo ahí cuando ya no lo necesites.

Si ListenBrainz tiene 200 escuchas o menos, el mismo menú ofrece también **Importar en el sitio de ListenBrainz…**: el importador de Last.fm del propio ListenBrainz, sin archivos. El importador sigue añadiendo cada nuevo scrobble de Last.fm, así que cada reproducción se registraría dos veces; por eso *Sugerencias* te guía en cinco pasos: pausa el envío a ListenBrainz (las escuchas se guardan en este Mac), conecta Last.fm en el sitio y deja «Start import from» vacío, espera a que muestre «Synced» (la fila muestra el progreso), desconecta Last.fm en el sitio y, por último, reanuda el envío y envía las pendientes (§7e). Si el sitio importa de Last.fm mientras Lyrimuse sigue enviando, el aviso de duplicados ofrece **Pausar envío a ListenBrainz**.

Con las dos cuentas conectadas, **Sincronizar desde Last.fm**, en la tarjeta *Reglas*, añade las escuchas de los últimos 30 días que solo están en Last.fm, con el mismo criterio que en §7e; para las anteriores usa Importar desde archivo. Lee tus scrobbles de Last.fm, así que necesita Last.fm Pro; sin él, la fila remite a Importar desde archivo. **Sincronizar automáticamente** la ejecuta una vez por hora, solo con las escuchas posteriores a activarla.

Lyrimuse lee tu historial completo mediante una exportación de ListenBrainz: la primera vez, y de nuevo (como mucho una vez al día) cuando ListenBrainz tiene muchas escuchas que Lyrimuse no ha visto, por ejemplo después de importar. ListenBrainz te envía un correo cada vez que una exportación está lista; no tienes que hacer nada. Mientras tanto, la cabecera muestra «Exportando historial de escucha».

## 8. Preguntas frecuentes

**¿Puedo usar Lyrimuse sin hacer scrobble?**
Sí, es lo predeterminado: no se hace scrobble de nada hasta que conectas Last.fm o ListenBrainz en
Ajustes. Obtener letras e ilustraciones es aparte: envía el artista y el nombre
de la canción a los proveedores públicos de letras (Netease, QQ, Kugou, LRCLIB, AMLL) tanto si hay
una cuenta conectada como si no. Esas fuentes se pueden limitar o desactivar en Ajustes.

**¿Por qué aparece el mismo artista dos veces en mi perfil de Last.fm?**
Tu reproductor informó dos nombres distintos y ambos se enviaron tal cual. Lyrimuse los fusiona
en sus propias estadísticas; para fusionarlos en Last.fm hay que editar allí los scrobbles.

**¿Se pueden limpiar los nombres antes de enviarlos?**
Sí, según un catálogo, no con reglas propias. En Last.fm, *Inteligente* (por omisión en
instalaciones nuevas) envía el artista y el título como los escribe el catálogo de Last.fm para esa
canción, y *Personalizado* te deja elegir el título, el artista o solo el primer artista acreditado
(§4). Las instalaciones existentes siguen en *Sin procesar*; se cambia en Ajustes → Last.fm →
*Reglas* → **Modo de coincidencia**. ListenBrainz tiene los mismos modos y envía la misma grafía (§7c). No hay una tabla de reglas de reemplazo propias.

**¿Y las reproducciones de mi iPhone?**
Lyrimuse nunca las envía a Last.fm; llegan allí mediante el propio scrobbling de Apple. Lyrimuse
las lee de vuelta para que aparezcan en sus estadísticas junto a las reproducciones del Mac. Con
ListenBrainz conectado, también las copia en ListenBrainz, con `source` igual a `iphone`. Ambas cosas necesitan Last.fm Pro, porque leen tus scrobbles de vuelta desde Last.fm; sin él, las reproducciones del iPhone se quedan solo en Last.fm.

**¿Se pueden fusionar artistas en Last.fm sin reescribir los nombres?**
No a través de la API. El parámetro `mbid` de Last.fm identifica una *canción*, no un artista, así que no hay
ningún campo para decir «estos dos nombres son la misma persona» manteniendo intactos ambos nombres.

**¿El registro local de escuchas duplica mis scrobbles?**
No. Solo registra una reproducción cuando Last.fm no está conectado o falló un scrobble, o cuando ListenBrainz está en
pausa o sin conectar en el momento en que la reproducción llega a su punto de envío. Esas líneas se quedan en tu Mac
hasta que pulsas Enviar pendientes. Con los dos servicios conectados y funcionando, se queda vacío.

---

*Implementación: [`lyrimuse-engine/lastfm.go`](../lyrimuse-engine/lastfm.go)
(`resolveScrobbleArtist`, `scrobble`, `updateNowPlaying`),
[`lyrimuse-engine/poller.go`](../lyrimuse-engine/poller.go)
(`listenThreshold`, `recordFailedMirror`),
[`lyrimuse-engine/lb.go`](../lyrimuse-engine/lb.go) (`lbMetaWith`, `submit`),
[`lyrimuse-engine/lbwritemode.go`](../lyrimuse-engine/lbwritemode.go) (`applyLBWriteMode`),
[`lyrimuse-engine/lbpending.go`](../lyrimuse-engine/lbpending.go) (`settleLBPending`),
[`lyrimuse-engine/lbretry.go`](../lyrimuse-engine/lbretry.go),
[`lyrimuse-engine/lbbackfill.go`](../lyrimuse-engine/lbbackfill.go).*
