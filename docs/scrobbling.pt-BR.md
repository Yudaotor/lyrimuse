# Como o Lyrimuse faz scrobble no Last.fm e no ListenBrainz

*[English](scrobbling.md) · [简体中文](scrobbling.zh-CN.md) · [日本語](scrobbling.ja.md) · [한국어](scrobbling.ko.md) · [Español](scrobbling.es.md) · [Français](scrobbling.fr.md) · [Deutsch](scrobbling.de.md) · [Italiano](scrobbling.it.md) · **Português (Brasil)** · [Tiếng Việt](scrobbling.vi.md) · [Русский](scrobbling.ru.md) · [Українська](scrobbling.uk.md) · [ไทย](scrobbling.th.md) · [Türkçe](scrobbling.tr.md) · [हिन्दी](scrobbling.hi.md)*

O Lyrimuse pode enviar suas reproduções ao Last.fm, ao ListenBrainz ou aos dois. As regras do §1 decidem se uma reprodução conta para qualquer um deles, e os dois a recebem a partir da mesma leitura do player. Cada serviço tem o seu próprio momento do envio, a sua chave para músicas curtas, a sua lista de players e o seu modo de correspondência. Os §2, §4 e §5 tratam só do Last.fm; o §7 trata do ListenBrainz.

## 1. Quando uma reprodução conta

Uma reprodução é enviada quando **todas** estas condições são atendidas:

| Regra | Valor |
|---|---|
| Tocou o suficiente | metade da música, até no máximo 240 s, ou 240 s se a duração for desconhecida. Cada serviço pode esperar mais: veja §1b |
| A música é longa o bastante | `≥ 30s` (músicas de duração desconhecida passam). Pode ser desativado: veja §1a |
| Não é anúncio | Os intervalos comerciais do Spotify são detectados e ignorados |

A reprodução é verificada a cada 5 segundos e o tempo decorrido é contado pelo relógio real, então pausar
interrompe a contagem e avançar na música não a aumenta. Se duas verificações ficarem a mais de 60 segundos uma da outra
(o Mac entrou em repouso ou o motor foi reiniciado), esse intervalo é descartado em vez de contado.

Esses limites seguem as [diretrizes de scrobbling do Last.fm](https://www.last.fm/api/scrobbling).

### 1a. Músicas com menos de 30 segundos

Ajustes → Last.fm → *Regras* → **Scrobble de músicas com menos de 30 segundos** (`scrobble_short_tracks`,
**desativado** por padrão). A regra do Last.fm *“The track must be longer than 30 seconds”* (a música precisa ter mais de 30 segundos) é uma regra do lado do cliente:
o servidor não rejeita músicas curtas nem tem um código de descarte por “curta demais”, e todos os clientes de
scrobble mais usados a respeitam, então o Lyrimuse também a respeita por padrão. Com a opção ativada, as músicas curtas contam assim
que cumprem a regra da metade (uma música de 20 segundos precisa de 10 segundos). Esta chave vale só para o Last.fm.
O ListenBrainz tem a sua, **Enviar músicas com menos de 30 segundos** (§7b), também desativada por padrão.

### 1b. Momento do scrobble

Ajustes → Last.fm → *Regras* → **Momento do scrobble** (`lastfm_scrobble_point`, padrão
**50%**). Até que ponto uma música precisa tocar para fazer scrobble no Last.fm:

| Ajuste | Valor | Faz scrobble quando |
|---|---|---|
| **50%** (padrão) | `50` | vale a regra do Last.fm acima: metade da música, até no máximo 4 minutos |
| 75% / 90% | `75` / `90` | 75% / 90% da duração da música já tocou — só conta o tempo tocado, sem o limite de 4 minutos |
| No fim | `end` | a música toca até o fim; pular para a frente não conta |

A regra do Last.fm é um mínimo, então não há ajuste abaixo de 50%. Este ajuste vale só para o Last.fm: o ListenBrainz
tem o seu próprio **Momento do envio** com as mesmas quatro opções (§7b), e o relay web sempre envia no ponto de 50%.
Uma música pulada antes desse ponto não envia nada a esse serviço: é o ajuste cumprindo o seu papel, não um scrobble
perdido. Músicas de duração desconhecida seguem a regra padrão.

*No fim* é avaliado pela última posição de reprodução observada quando a música muda: parar a até 12
segundos do fim (10% da duração em músicas curtas) já conta como ter tocado até o fim, então a fusão de um player
ou uma transição sem intervalos não impede o scrobble.

## 2. O que é enviado ao Last.fm

`track.scrobble` grava a entrada permanente no seu histórico; `track.updateNowPlaying` ativa o indicador
“ouvindo agora” e não guarda nada.

| Campo | `track.scrobble` | `track.updateNowPlaying` |
|---|---|---|
| `artist` | ✅ | ✅ |
| `track` | ✅ | ✅ |
| `timestamp` | ✅ | — |
| `album` | quando não está vazio | quando não está vazio |
| `duration` | quando conhecida | quando conhecida |

Nada mais chega ao Last.fm. A API do Last.fm também aceita `mbid`, `albumArtist`, `trackNumber`,
`chosenByUser`, `streamId` e `context` em um scrobble; o Lyrimuse não envia nenhum deles.

## 3. O que não é reescrito

No modo *Bruto*, em qualquer um dos dois serviços, os nomes de artista, música e álbum são enviados exatamente como
o player os informou. (*Inteligente* e *Personalizado* podem mudar os nomes nos dois serviços: veja §4 e §7c.)
O único processamento aplicado é a limpeza de caracteres invisíveis: espaços não separáveis e de largura total
viram espaços comuns, caracteres de largura zero e BOMs são removidos, sequências de espaços em branco viram
um só, e os espaços no início e no fim são cortados. Sem isso, um espaço não separável invisível
cria uma entidade de artista separada no Last.fm.

Nada visível é alterado — nem maiúsculas e minúsculas, nem chinês tradicional vs. simplificado, nem
subtítulos entre parênteses, nem créditos com vários artistas. `PRINCE` continua `PRINCE`, `無所謂` continua
`無所謂`, e `一口 (The Day You Left Me)` mantém o subtítulo.

Por que instalações existentes ficam em *Bruto* e por que *Inteligente* só aceita uma entrada que o catálogo já tem (§4):

- O Lyrimuse fazia exatamente isso. Uma auditoria de uma biblioteca real de ~2.500 músicas encontrou cerca de 200
  nomes de artista reescritos, entre eles `USA for Africa` → `Xtc Planet` e `LBI利比` → `Safehse`.
  Scrobbles já gravados em uma página pública de artista do Last.fm não podem ser corrigidos depois: o
  banco de dados de correções está congelado.
- O guia de scrobbling do Last.fm diz, duas vezes: *“Do not use the corrections returned by the now
  playing service as input for the scrobble request, unless they have been explicitly approved by
  the user.”* (não use as correções retornadas pelo serviço de “ouvindo agora” como entrada da solicitação de scrobble, a menos que o usuário as tenha aprovado explicitamente). O parâmetro `autocorrect` está
  [documentado como legado](https://support.last.fm/t/scrobbles-of-japanese-artists-getting-separated-by-romanization-of-their-name/119906).
- Dos nove clientes de scrobble de código aberto analisados (Web Scrobbler, Pano Scrobbler, Navidrome, Maloja,
  rescrobbled, mpdscribble, mpdas, Koito, multi-scrobbler), nenhum reescreve por padrão nomes de artista a partir de uma
  busca externa.

## 4. Modo de correspondência

Esta seção trata do Last.fm. O ListenBrainz usa os mesmos modos, a mesma consulta ao catálogo e a mesma grafia (§7c).
Ajustes → Last.fm → *Regras* → **Modo de correspondência**
(`lastfm_match_mode` em `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-features.json`):

| Modo | Valor | Efeito |
|---|---|---|
| **Inteligente** (padrão em instalações novas) | `smart` | Procura a entrada desta música no catálogo do Last.fm e envia o artista e o título dessa entrada (veja abaixo) |
| Personalizado | `custom` | Escolha quais partes podem mudar: veja abaixo |
| **Bruto** (padrão em instalações existentes) | `raw` | Exatamente o que o player informa, sem acesso à rede |

*Personalizado* acrescenta duas linhas, uma para cada campo:

| Linha | Opção | Efeito |
|---|---|---|
| **Título** | Correspondência | O título pode ser trocado pela grafia da entrada do catálogo, e ` - Single` / ` - EP` é removido do álbum (`lastfm_match_track`) |
| | Bruto | O título é enviado como informado |
| **Artista** | Correspondência | O artista pode ser trocado pela grafia da entrada do catálogo (`lastfm_match_artist`) |
| | Só o primeiro | Reduz um crédito conjunto ao primeiro artista (`Khalil Fong & Fiona Sit` → `Khalil Fong`): só tratamento de texto, sem acesso à rede (`lastfm_match_first_artist_only`) |
| | Bruto | O artista é enviado como informado |

Com *Correspondência* escolhida em só uma das duas linhas, **um candidato só é aceito se o outro campo já
corresponder**; caso contrário, o resultado seria uma combinação que não existe no catálogo e acabaria
de novo em uma entrada fantasma com um único ouvinte: você.

*Só o primeiro* é diferente de *Correspondência*: só se aplica **quando não houve correspondência**. Uma
grafia correspondente já é a entrada que o Last.fm reconhece, e cortá-la a transformaria em uma
entrada que não existe: `Hall & Oates / Maneater` (800 mil ouvintes) viraria `Hall`. Então Título
*Bruto* com Artista *Só o primeiro* é, byte a byte, o antigo modo *Só o primeiro*, ainda sem acesso à rede.

*Bruto* continua sendo o padrão onde já existe um `lyrimuse-features.json`, porque cortar um
crédito é irreversível: tira Fiona Sit do seu histórico. A opção de mesmo nome do Navidrome
(`Lastfm.ScrobbleFirstArtistOnly`) também vem desativada por padrão.

A separação é conservadora: `/` é tratado à parte de `,` e `&`, então `K/DA` e `AC/DC` não
são divididos em `K` e `AC`.

### Modo inteligente

O que o player informa e o nome que o catálogo do Last.fm dá à mesma gravação muitas vezes não têm os
mesmos caracteres, e enviar como está faz a reprodução cair em uma entrada “fantasma” — sem MBID, sem álbum,
duração zero, um único ouvinte: você. Medido com 《那个女孩》, de David Tao: o player informa
`陶喆, 卢广仲 / 那个女孩`, que o Last.fm simplesmente não tem; a forma simplificada `陶喆 / 那个女孩` tem
126 ouvintes; e a entrada real da música é a tradicional **`陶喆 / 那個女孩` — 889 ouvintes,
4.580 reproduções, com duração no catálogo**. O próprio `autocorrect` do Last.fm não ajuda: ele não converte
entre chinês tradicional e simplificado.

Por isso, o modo *Inteligente* consulta a música antes de enviar:

1. `track.getInfo` como informado. **Se houver MBID**, nada é alterado, nunca. Um MBID é o
   sinal mais forte de uma identidade real no catálogo, e é o que impede que uma colaboração com crédito
   correto (Hall & Oates) seja levada para uma página solo por ter “mais ouvintes”.
2. Caso contrário, os candidatos vêm de **exatamente três lugares**: como informado, o primeiro artista
   creditado e as entradas desse artista cujo título normalizado dá a mesma chave
   (`artist.getTopTracks`, que já vem ordenado por ouvintes).
3. Entre os candidatos que o Last.fm de fato tem no catálogo (um MBID, ou ≥ 500 ouvintes, ou uma duração
   de catálogo — uma entrada fantasma não tem nenhum dos três), vence o mais ouvido, sua duração é
   verificada, e o artista e a música dele são o que se envia — decidido uma vez, mantido para sempre. Se nenhum
   candidato se qualificar, a música é enviada como informada e verificada de novo após 90 dias.

Ele de propósito **não** usa `track.search`: essa busca procura a string literal, que não encontra a
entrada tradicional nem exclui resultados de mesmo título e outra música, como
`张泽熙 / 那个女孩`. A normalização de títulos só unifica diferenças de grafia de uma mesma gravação — tradicional
vs. simplificado, variantes de caracteres, diacríticos, créditos de participação (`(feat. X)`) e marcas de relançamento
(`(Remastered 2014)`, `(Bonus Track)`). **Marcas de Live, Remix, acústico e instrumental são sempre
mantidas**: são gravações diferentes. O candidato vencedor também precisa passar por uma verificação de duração
(é rejeitado se os dois lados conhecem a duração e elas diferem em mais de 8 segundos).

Medido em 240 músicas reais: 33 reescritas, 162 enviadas como estavam, 45 sem decisão possível. Exemplos:

| Informado | Enviado | Ouvintes |
|---|---|---|
| `周杰倫 / 手写的从前` | `周杰倫 / 手寫的從前` | 100 → 4.515 |
| `Wang Leehom / 奇遇的起点` | `王力宏 / 奇遇的起點` | 1 → 144 |
| `SZA & Phoebe Bridgers / Ghost in the Machine` | `SZA / Ghost in the Machine (feat. Phoebe Bridgers)` | 175 → 856.376 |
| `PRINCE / Walk Don't Walk (2023 Remaster)` | `Prince / Walk Don't Walk` | 231 → 16.178 |

Qualquer falha na consulta (rede, limite de requisições, resposta malformada, lista de músicas inacessível) envia as tags como
informadas e não guarda nada em cache, então uma falha momentânea nunca vira uma decisão permanente. As decisões ficam em
`~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-lastfm-catalog.json` junto com as evidências que as geraram; apague o
arquivo para decidir tudo de novo.

As chaves antigas ainda são lidas, mas não são mais gravadas, e migram sem mudar o comportamento:
`lastfm_scrobble_artist_mode` converte `smart` → Inteligente, `all` → Bruto e `first` → Personalizado com Título
em Bruto e Artista em Só o primeiro; o booleano mais antigo `lastfm_scrobble_first_artist_only=true`
equivale a `first`.

## 5. Se um scrobble no Last.fm falhar

As falhas são classificadas, porque a resposta certa muda de caso para caso. “Registrar” abaixo significa que a reprodução é
gravada em um registro local, que um **envio de pendentes** — iniciado manualmente com **Enviar pendentes**, ao lado da contagem “Reproduções a enviar”
nas suas reproduções recentes — pode enviar depois.

| O que aconteceu | O que fazemos |
|---|---|
| A solicitação comprovadamente nunca saiu do seu Mac (DNS, falha de conexão) | Registrar; o envio de pendentes pode enviá-la |
| O servidor recusou por um motivo que garante que ela não foi armazenada (credenciais inválidas, limite de requisições) | Registrar; o envio de pendentes pode enviá-la |
| Enviada, mas com resultado desconhecido (tempo esgotado, conexão interrompida, erro ambíguo do servidor) | Registrar, mas o envio de pendentes **nunca** tenta de novo automaticamente |
| O servidor recebeu a música e rejeitou o próprio conteúdo | Não registrar; mostrar o motivo real dado pelo servidor |

A terceira linha existe porque um tempo esgotado pode significar que o Last.fm guardou a reprodução e só a confirmação
se perdeu. Tentar de novo criaria uma duplicata que precisa ser apagada à mão, então uma falha ambígua
nunca é repetida automaticamente.

O envio de pendentes só volta **13 dias** no tempo. Depois que houve uma tentativa de enviar uma reprodução, o caminho em tempo real nunca
a envia de novo: a reprodução é marcada como tentada *antes* de a solicitação sair, não depois de ela dar
certo, então um travamento no meio da solicitação não pode gerar um segundo envio.

## 6. Onde a mesclagem acontece

O Last.fm recebe o que o player informou, então uma biblioteca que informa a mesma pessoa tanto como
`Khalil Fong` quanto como `方大同` vai mostrar dois artistas lá.

Dentro do Lyrimuse, as contagens de reprodução, as Paradas e os números de “Reprodução nº N” os mesclam — por meio da
normalização entre tradicional e simplificado, aliases de nomes romanizados, remoção do ruído de catálogo
(`(Remastered 2014)`, `(feat. …)`, `(Explicit)`) e uma tabela de aliases por artista. A mesclagem é feita
localmente, e não antes do envio, porque uma mesclagem errada no local se desfaz com uma atualização, enquanto um
scrobble errado é uma edição permanente em uma página pública.

## 7. ListenBrainz

Ajustes → Serviços conectados → ListenBrainz. Para conectar, cole o seu token de usuário; o Lyrimuse o confere com o ListenBrainz antes de salvar. Se uma reprodução conta, quem decide é o §1. Os ajustes abaixo são só do ListenBrainz, então mudá-los não altera nada no Last.fm.

### 7a. O que é enviado

Uma reprodução concluída é enviada como audição `single`, com o horário em `listened_at`. `playing_now` mostra a linha “ouvindo agora” no seu perfil e não guarda nada.

| Campo | Quando |
|---|---|
| `artist_name`, `track_name` | sempre |
| `release_name` | quando o player informou um álbum ou um foi encontrado no catálogo do Apple Music |
| `duration_ms` | quando é conhecida |
| `media_player`, `submission_client`, `submission_client_version`, `source` | sempre; `source` é `mac`, ou `iphone` para as reproduções copiadas do seu iPhone |
| `isrc` | quando o player informou o ISRC ou ele foi conferido |
| `recording_mbid` | quando esse ISRC corresponde a uma única gravação do MusicBrainz, ou quando *Inteligente* / *Personalizado* encontra a gravação (§7c) |
| `artist_mbids`, `release_mbid` | quando *Inteligente* / *Personalizado* os encontra (§7c) |
| `spotify_id`, `origin_url`, `music_service` | só quando esta reprodução foi no Spotify, no app ou no player web |
| `lyrics`, `lyrics_tr`, `lyrics_roma`, `lyrics_yrc` | quando estão em cache: a letra, a tradução, a romanização e a sincronia palavra por palavra. Uma audição pode ter no máximo 10 KB, então eles saem a partir do fim desta lista até caber |
| `cover_url`, `accent_color`, links para a música (`apple_music_url`, `spotify_url` etc.), `cover_source`, `lyrics_source` | quando são conhecidos. A capa de uma fonte de letras personalizada nunca é enviada, e o nome de uma fonte personalizada vai só como `plugin` |
| `progress_ms`, `progress_ts`, `playback_rate` | a posição da reprodução, para barras de progresso ao vivo |

### 7b. Regras

Tudo fica na página do ListenBrainz: a primeira chave no topo, abaixo da conta, o resto em *Regras*. As chaves de configuração ficam em `lyrimuse-features.json`.

| Ajuste | Chave | Padrão | Efeito |
|---|---|---|---|
| **Enviar audições ao ListenBrainz** | `listenbrainz_submit` | ativado | Desativado: nada é enviado, nem o “ouvindo agora”, e a fila de reenvio fica parada. Cada reprodução que chega ao momento do envio vai para o registro local; envie a qualquer momento com **Enviar audições locais pendentes** (§7e), mesmo com o interruptor desligado |
| **Momento do envio** | `listenbrainz_scrobble_point` | 50% | 50% / 75% / 90% / No fim, avaliado como no §1b |
| **Enviar músicas com menos de 30 segundos** | `listenbrainz_short_tracks` | desativado | como no §1a |
| **Players enviados** | `listenbrainz_excluded_bundles` | todos | Um player desativado aqui não envia nada ao ListenBrainz. Separado de *Players com scrobble* do Last.fm |
| **Modo de correspondência** | `listenbrainz_write_mode` | Inteligente | veja §7c |

Sem token, as reproduções vão para o registro local do mesmo jeito que com o envio pausado.

### 7c. Modo de correspondência

| Modo | Valor | Efeito |
|---|---|---|
| **Inteligente** (padrão) | `smart` | Artista, título e álbum com a mesma grafia do *Inteligente* do Last.fm (§4): artista e título da entrada do catálogo do Last.fm, ` - Single` / ` - EP` tirado do álbum; a consulta acontece mesmo sem o Last.fm conectado. A gravação que o ListenBrainz encontra para as tags originais acrescenta `recording_mbid` e `artist_mbids`, e `release_mbid` quando o nome do álbum confere; se o artista ou o título mudou, só quando a gravação também confere com a nova grafia || Personalizado | `custom` | *Título* e *Artista* definidos separadamente, com as mesmas opções e resultados do *Personalizado* do Last.fm (§4); IDs do MusicBrainz acrescentados como no Inteligente || Bruto | `raw` | Exatamente o que o player informa, sem consulta |

A consulta é o próprio `GET /1/metadata/lookup/` do ListenBrainz, com o seu token e no máximo 3 segundos de espera. Os resultados ficam em cache por 7 dias, ou 1 dia quando nada foi encontrado. Tempo esgotado, erro, nenhum resultado ou um resultado em que artista e título diferem ambos das tags: a audição sai como veio. Se o ISRC já aponta para outra gravação, vale o ISRC. O modo é aplicado no momento em que a audição é enviada de fato, então as audições na fila e as pendentes usam o modo escolhido naquele momento. Audições já enviadas nunca são alteradas. Inteligente também é o padrão em instalações existentes.

### 7d. Se um envio falhar

| O que aconteceu | O que fazemos |
|---|---|
| A música ainda está tocando | Nova tentativa após 15 s, 30 s e 1 min, depois a cada 2 min |
| A música já acabou | A audição entra numa fila de reenvio (`lyrimuse-lb-retry.json`), reenviada em ordem a cada 5 minutos |
| A fila passa de 1.000 audições | As mais antigas vão para um arquivo (`lyrimuse-lb-unsent.jsonl`) e voltam, 200 de cada vez, quando a fila esvazia |
| O ListenBrainz recusou o conteúdo (400 / 413) | Sem nova tentativa; o conteúdo original fica no arquivo |
| Token recusado (401 / 403) | As audições esperam na fila, aparece uma notificação e a linha do ListenBrainz na barra lateral fica vermelha. Um token novo retoma o envio |
| Limite de requisições (429) | Todos os envios esperam uma pausa comum: 30 s, depois 1, 2, 4 e 8 minutos |

Reenviar é seguro porque o ListenBrainz guarda uma só audição por usuário, horário e nome da música: se uma audição chegou e só a resposta se perdeu, o reenvio não cria outra. A linha da barra lateral fica laranja quando a audição mais antiga da fila já espera há 30 minutos.

### 7e. Enviar audições locais pendentes

**Enviar audições locais pendentes** (no topo da página, abaixo da conta) envia as reproduções do registro local que o ListenBrainz ainda não tem: as de quando o envio estava pausado ou sem token, e as registradas porque o Last.fm não estava conectado ou um scrobble falhou. Ficam de fora as músicas de teste, as músicas com menos de 30 segundos (a menos que *Enviar músicas com menos de 30 segundos* esteja ativado), as reproduções de players desativados em *Players enviados* e as que ainda estão na fila de reenvio ou no arquivo. Antes de enviar, lê as suas audições públicas do mesmo período; uma audição no mesmo segundo, ou a até 10 segundos com o mesmo título ou artista, conta como já existente. O resto vai como audições `import`, até 1.000 por requisição. A cápsula abaixo da conta mostra quantas audições estão esperando; clicar nela lista essas audições com as datas (hora, artista, título, player), e você pode remover as que não quer enviar (só deixam de ir para o ListenBrainz). Nada é enviado até você clicar em **Enviar pendentes**, ao lado.

**Importar de arquivo** (no cartão *Regras*) faz o mesmo com um histórico do Last.fm que você mesmo exportou: escolha um arquivo JSON ou CSV exportado com o lastfm.ghan.nl ou o lastfmstats.com (a exportação de dados do próprio Last.fm não é compatível). O arquivo é lido só no seu Mac. O Lyrimuse lê suas audições públicas do período coberto pelo arquivo e considera já presentes as que seguem a mesma regra acima; depois a linha mostra quantas audições não estão no ListenBrainz e o intervalo de datas, e você pode listá-las. Nada é enviado até você clicar em **Enviar pendentes**: elas vão como audições `import`, até 1.000 por requisição; dá para parar e continuar depois, e uma audição já enviada não é enviada de novo. Enquanto a importação do Last.fm estiver ativada para sua conta no site do ListenBrainz, a linha fica desativada, porque essas audições seriam registradas duas vezes.

### 7f. Apagar uma audição

Na página do ListenBrainz, clique com o botão direito numa audição recente e escolha **Apagar esta reprodução…**. O Lyrimuse envia `POST /1/delete-listen` com o horário da audição e o seu `recording_msid`, usando o seu token. O ListenBrainz a remove na próxima hora cheia; o Lyrimuse a tira das próprias contagens na hora. O Last.fm não tem API pública para apagar scrobbles, então a página dele não tem essa opção.

### 7g. Vindo do Last.fm

O ListenBrainz começa vazio: só tem o que é enviado depois que você o conecta. Se até agora você usava só o Last.fm:

1. Conecte o ListenBrainz. A partir daí, cada reprodução vai para os dois serviços.
2. Exporte seu histórico do Last.fm com o lastfm.ghan.nl ou o lastfmstats.com em JSON ou CSV. **Abrir página de exportação…**, na linha *Importar de arquivo*, lista os dois; são ferramentas de terceiros feitas por pessoas. No lastfmstats.com, espere a página terminar de carregar antes de baixar, senão o arquivo sai incompleto.
3. Escolha o arquivo em **Importar de arquivo** e clique em **Enviar pendentes** (§7e). As audições que já estão no ListenBrainz são puladas.

Enquanto o Last.fm estiver conectado e nada tiver sido importado, *Sugestões* na página do ListenBrainz mostra esses passos; oculte a sugestão ali quando não precisar mais.

Se o ListenBrainz tiver 200 audições ou menos, o mesmo menu também oferece **Importar pelo site do ListenBrainz…**: o importador de Last.fm do próprio ListenBrainz, sem arquivo. O importador continua trazendo cada novo scrobble do Last.fm, então cada audição seria registrada duas vezes; por isso *Sugestões* guia você em cinco etapas: pause o envio ao ListenBrainz (as audições ficam neste Mac), conecte o Last.fm no site deixando “Start import from” em branco, aguarde aparecer “Synced” (a linha mostra o progresso), desconecte o Last.fm no site e, por fim, retome o envio e envie as pendentes (§7e). Se o site estiver importando do Last.fm enquanto o Lyrimuse ainda envia, o aviso de duplicadas oferece **Pausar envio ao ListenBrainz**.

Com as duas contas conectadas, **Sincronizar do Last.fm**, no cartão *Regras*, adiciona as audições dos últimos 30 dias que estão só no Last.fm, pela mesma regra do §7e; para as anteriores, use Importar de arquivo. Ele lê seus scrobbles do Last.fm, então precisa do Last.fm Pro; sem Pro, a linha aponta para Importar de arquivo. **Sincronizar automaticamente** roda uma vez por hora, só com as audições depois de ativado.

O Lyrimuse lê seu histórico completo por meio de uma exportação do ListenBrainz: na primeira vez e de novo (no máximo uma vez por dia) quando o ListenBrainz tem muitas audições que o Lyrimuse não viu, por exemplo depois de uma importação. O ListenBrainz manda um e-mail a cada exportação concluída; não é preciso fazer nada. Enquanto isso, o cabeçalho mostra “Exportando histórico de reproduções”.

## 8. Perguntas frequentes

**Posso usar o Lyrimuse sem fazer scrobble?**
Sim, é o padrão — nenhum scrobble é feito até você conectar o Last.fm ou o ListenBrainz nos
Ajustes. Buscar letras e capas é outra coisa: envia o nome do artista e da música
aos provedores públicos de letras (Netease, QQ, Kugou, LRCLIB, AMLL), com ou sem
conta conectada. Essas fontes de letras podem ser limitadas ou desativadas nos Ajustes.

**Por que o mesmo artista aparece duas vezes no meu perfil do Last.fm?**
O seu player informou dois nomes diferentes, e os dois foram enviados como informados. O Lyrimuse os mescla
nas próprias estatísticas; para mesclá-los no Last.fm, é preciso editar os scrobbles lá.

**Os nomes podem ser limpos antes do envio?**
Sim, com base num catálogo, não com regras suas. No Last.fm, *Inteligente* (padrão em instalações
novas) envia artista e título como o catálogo do Last.fm escreve essa música, e *Personalizado*
deixa você escolher o título, o artista ou só o primeiro artista creditado (§4). Instalações
existentes ficam em *Bruto*; mude em Ajustes → Last.fm → *Regras* → **Modo de correspondência**. O ListenBrainz tem os mesmos modos e envia a mesma grafia (§7c). Não há uma tabela de regras de
substituição próprias.

**E as reproduções do meu iPhone?**
O Lyrimuse nunca as envia ao Last.fm; elas chegam lá pelo scrobble da própria Apple. O Lyrimuse
as lê de volta para que apareçam nas estatísticas junto com as reproduções do Mac. Com o
ListenBrainz conectado, ele também as copia para o ListenBrainz, com `source` igual a `iphone`. As duas coisas precisam do Last.fm Pro, porque leem seus scrobbles de volta do Last.fm; sem ele, as reproduções do iPhone ficam só no Last.fm.

**Dá para mesclar artistas no Last.fm sem reescrever os nomes?**
Não pela API. O parâmetro `mbid` do Last.fm identifica uma *música*, não um artista, então não há
campo para dizer “estes dois nomes são a mesma pessoa” mantendo os dois nomes intactos.

**O registro local de reproduções duplica meus scrobbles?**
Não. Ele só registra uma reprodução quando o Last.fm não está conectado ou um scrobble falhou, ou quando o ListenBrainz
está pausado ou desconectado no momento em que a reprodução chega ao seu ponto de envio. Essas linhas ficam no seu Mac
até você clicar em Enviar pendentes. Com os dois serviços conectados e funcionando, ele fica vazio.

---

*Implementação: [`lyrimuse-engine/lastfm.go`](../lyrimuse-engine/lastfm.go)
(`resolveScrobbleArtist`, `scrobble`, `updateNowPlaying`),
[`lyrimuse-engine/poller.go`](../lyrimuse-engine/poller.go)
(`listenThreshold`, `recordFailedMirror`),
[`lyrimuse-engine/lb.go`](../lyrimuse-engine/lb.go) (`lbMetaWith`, `submit`),
[`lyrimuse-engine/lbwritemode.go`](../lyrimuse-engine/lbwritemode.go) (`applyLBWriteMode`),
[`lyrimuse-engine/lbpending.go`](../lyrimuse-engine/lbpending.go) (`settleLBPending`),
[`lyrimuse-engine/lbretry.go`](../lyrimuse-engine/lbretry.go),
[`lyrimuse-engine/lbbackfill.go`](../lyrimuse-engine/lbbackfill.go).*
