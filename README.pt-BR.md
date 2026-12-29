<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Ícone do Lyrimuse">

# Lyrimuse

**Letras na área de trabalho, reinventadas para o Mac.**

[![Baixar](https://img.shields.io/badge/Baixar-%C3%9Altima%20vers%C3%A3o-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-Instale%20com%20um%20comando-555?style=for-the-badge&logo=homebrew&logoColor=white)](#primeiros-passos) [![Site](https://img.shields.io/badge/Site-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/pt-BR/)

**Idioma / Language:** [English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Español](README.es.md) | [Français](README.fr.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | **Português (Brasil)** | [Tiếng Việt](README.vi.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | [Türkçe](README.tr.md) | [हिन्दी](README.hi.md) | [Bahasa Indonesia](README.id.md)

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

<p align="center">Se você gosta do Lyrimuse, deixe uma <a href="https://github.com/Yudaotor/lyrimuse">estrela</a> ⭐ para mais gente descobrir o app</p>

<p align="center"><a href="#recursos">Recursos</a> · <a href="#primeiros-passos">Instalação</a> · <a href="#perguntas-frequentes">Perguntas frequentes</a> · <a href="#solução-de-problemas">Solução de problemas</a> · <a href="#desinstalação">Desinstalação</a> · <a href="#licença-e-direitos-autorais">Privacidade e direitos autorais</a></p>

O Lyrimuse é um app de código aberto de letras na área de trabalho para macOS. Ele fica na barra de menus e destaca a letra palavra por palavra enquanto a música toca: flutuando sempre por cima das suas janelas, na barra de menus, numa cápsula no estilo Dynamic Island abaixo do notch, na Touch Bar ou numa janela da letra completa. Funciona com 31 players, entre eles Apple Music, Spotify, Amazon Music e o Kaset, app do YouTube Music, além de players web no navegador, e escolhe a melhor correspondência entre 18 fontes de letras, com tradução e romanização quando você quiser. Ele também mantém um perfil de audição no Last.fm e faz scrobble do que você ouve.

**Vindo do LyricsX?** Ele não tem versão nova desde abril de 2022. O Lyrimuse cobre o que ele fazia, continua recebendo atualizações e adiciona suporte a players chineses, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead e players web. Para os detalhes, veja a [comparação com o LyricsX e o Lyric Fever](docs/lyrics-apps-comparison.md), com os fatos verificados.

**Instale** com o Homebrew, em Apple Silicon ou Intel. Ele também resolve para você o aviso do Gatekeeper na primeira abertura. Prefere baixar por conta própria? Pegue a [versão mais recente](https://github.com/Yudaotor/lyrimuse/releases/latest) e veja [Primeiros passos](#primeiros-passos).

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.pt-BR.jpg">
  <img src="docs/images/hero-surfaces.pt-BR.jpg" alt="Formas de exibir a letra no Lyrimuse: janela da letra no estilo Apple Music, cápsula no estilo Dynamic Island, letra flutuante com destaque palavra por palavra, letra na barra de menus, letra na Touch Bar">
</picture>

<p align="center"><sub>Cinco formas de mostrar a letra: a janela da letra, a cápsula no estilo Dynamic Island, a letra flutuante com destaque palavra por palavra, a barra de menus e a Touch Bar</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Motor de letras do Lyrimuse: gerenciador de letras e painel de decisão de cada música, com a pontuação de cada resultado">
<p align="center"><sub>O gerenciador de letras e o painel que mostra por que uma música ficou com a letra que tem, com a pontuação de cada candidata</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Perfil de audição do Lyrimuse: estatísticas do Last.fm, rankings, visão geral quando nada está tocando, mapa de calor anual de audição">
<p align="center"><sub>Seus números e paradas do Last.fm, a visão geral que aparece quando nada está tocando e um mapa de calor do seu ano no estilo do GitHub</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Ajustes do Lyrimuse: editores com pré-visualização ao vivo, seletor de vários players com players web, letra na Touch Bar">
<p align="center"><sub>A letra flutuante e a Dynamic Island têm pré-visualização ao vivo enquanto você ajusta, dá para escolher mais de um player e a Touch Bar também mostra a letra</sub></p>

## Recursos

> Onde cada recurso fica em Ajustes e se ele vem ativado ou desativado depois da instalação: veja a **[lista de recursos](docs/feature-list.pt-BR.md)**.

### Letra sincronizada palavra por palavra, encontrada automaticamente
- **Destaque palavra por palavra** que acompanha a música enquanto ela toca.
- **18 fontes de letras, consultadas para você**: NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB, LyricFind (pelo YouTube Music), Deezer, AMLL (um banco de dados de letras palavra por palavra revisado à mão), Soda Music (com sincronização palavra por palavra própria), VIBE e Genie (ambas fortes em músicas coreanas), PetitLyrics (forte em músicas japonesas), Zing MP3 (forte em músicas vietnamitas), Megalobiz (letras sincronizadas pelos usuários, consultadas só para as músicas que você ouve), Better Lyrics (cache público de letras de uma extensão de navegador de código aberto), Unison (o banco de letras aberto criado pela comunidade) e as letras do Apple Music, se você conectar sua conta em Ajustes. As letras do Apple Music exigem assinatura, e muitas das músicas dele têm sincronização por palavra. Você nunca precisa buscar nada.
- **Tradução e romanização** abaixo da letra original. Se a fonte tiver uma tradução da comunidade, é ela que você recebe. Se não, ative “Traduzir quando não houver tradução” em Ajustes (vem desativada por padrão) e o seu Mac traduz a letra com o framework Translation da Apple, sem que ela saia do computador; quando isso não é possível, um tradutor online entra em ação. Em “Fontes de tradução” você escolhe quais tradutores usar e em que ordem; a lista também tem o Bergamot, que traduz no seu Mac, Microsoft, DeepL, Niutrans e Google com a sua própria chave de API, e o modelo de IA que você conectar. São 20 idiomas de destino. A romanização é decidida linha por linha: uma música chinesa com uma linha em japonês ganha a leitura só nessa linha, não pinyin em todo o resto. Músicas em cantonês ganham um Jyutping que entende palavras inteiras. Músicas em min nan ganham a leitura da fonte ou, quando ela não tem, Tâi-lô. Para o japonês, você pode escolher furigana: hiragana só sobre os kanji, útil se você aprende japonês com músicas. Outros 18 idiomas, entre eles russo, tailandês, grego e híndi, também ganham leitura, seguindo a romanização oficial de cada idioma ou uma norma ISO. Leituras por palavra, como furigana, pinyin e Jyutping, ficam abaixo do texto, ou acima se você definir “Posição da pronúncia” como “Acima”.
- **Duetos separados por cantor.** Quando a fonte (ou uma entrada do AMLL) indica quem canta cada linha, cada parte aparece separada, em vez de duas vozes misturadas num só bloco.
- **Os toques do Apple Music na janela da letra**: vocais de apoio numa linha própria abaixo da principal, linhas de dueto sobrepostas acesas juntas até as duas terminarem, e palavras longas e sustentadas em inglês que crescem e brilham como no Apple Music.
- **Chinês simplificado ou tradicional** para a letra, definido separadamente do idioma do próprio app.
- **Gerenciador de letras**, para quando você quiser pôr ordem. Navegue, edite, apague ou busque de novo a letra de qualquer música, apague várias de uma vez e limpe as entradas vazias que anúncios e podcasts deixam para trás. Se a sincronização de uma música estiver errada, desloque só essa música. Um botão tenta de novo todas as músicas que ainda estão sem letra, e uma nova varredura completa escolhe outra vez a letra de toda a sua biblioteca com as regras de correspondência atuais. O que você corrigiu à mão não é alterado. O filtro “Pouco confiável” lista as letras escolhidas automaticamente com as pontuações mais baixas, para você conferir uma a uma. Você também pode importar arquivos .lrc ou uma pasta inteira, mesmo de músicas que ainda não tocou, ou fazer o app monitorar uma pasta. Enquanto um arquivo local MP3, M4A, FLAC ou de outro formato de áudio toca, ele também pode gravar a letra no arquivo, para que outros players a mostrem.
- **Uma música, uma letra.** A mesma música tocada em players diferentes ou de lançamentos diferentes é reconhecida como uma só: as entradas compartilham a letra e suas edições manuais, e as reproduções delas são somadas. “Entradas desta música”, no gerenciador de letras, compara as entradas linha por linha e separa uma que foi associada por engano.
- **Corrija a letra direto na janela da letra.** Busque outras letras, refaça a correspondência da música ou edite a letra no seu próprio editor de texto. Editar uma letra palavra por palavra muda só as palavras, então cada palavra mantém sua sincronização.
- **Funciona offline** para qualquer música cuja letra já esteja em cache.

### Perfil de audição e scrobble: Last.fm e ListenBrainz
- **Um perfil de audição completo.** Conecte o Last.fm com um clique na linha do Last.fm no topo da barra lateral de Ajustes (sem API Key para solicitar nem token para copiar e colar), ou o ListenBrainz colando o token dele, e você tem os totais de hoje, dos últimos 7 dias e de sempre, o que está tocando agora e suas reproduções recentes com capas, cada uma com um coração para amar (ou deixar de amar) a música naquele serviço. A janela da letra, a cápsula e a Letra na web podem mostrar quantas vezes você já ouviu a música. Por padrão, cada reprodução é enviada ao Last.fm como a música correspondente no catálogo dele, para que créditos de dueto, grafias simplificada / tradicional e finais como “ - Single” ou “(Remastered)” caiam na página certa da música; mude para “Bruto” em Ajustes para enviar exatamente o que o player informou. O ListenBrainz tem o mesmo modo de correspondência: envia artista e título com a mesma grafia usada no Last.fm e acrescenta os IDs do MusicBrainz ([como funciona o scrobble](docs/scrobbling.pt-BR.md)).
- **Artistas, álbuns e músicas mais ouvidos** dos últimos 7 dias, 30 dias, do ano ou de sempre, tanto no Last.fm quanto no ListenBrainz, cada um mostrando quanto subiu ou desceu desde o período anterior. As paradas do ListenBrainz são calculadas no seu Mac a partir do seu histórico de audição, do mesmo jeito que o Last.fm conta. Clique num artista para ver as músicas dele que você mais ouve.
- **“Pegada”**, numa aba própria nas páginas dos dois serviços. Ela abre com seus totais acumulados: quantos dias se passaram desde o seu primeiro scrobble, em quantos deles houve reproduções e a média diária, o seu maior dia, a sua sequência atual e a mais longa, este ano até agora comparado ao mesmo período de um ano anterior, e quanto falta para o próximo marco redondo. Abaixo vêm um mapa de calor do ano no estilo do GitHub (clique num dia para ver o que você mais ouviu), quando você ouve por hora e dia da semana, de onde são os seus artistas mais ouvidos e “Neste dia”, com o que você ouviu nesta data em anos anteriores.
- **Toda reprodução é salva primeiro no seu Mac**, mesmo antes de você conectar o Last.fm. Conecte depois e envie com um clique as das últimas duas semanas, mais ou menos (o Last.fm não aceita reproduções mais antigas). As reproduções que o Mac guardou enquanto o envio ao ListenBrainz estava pausado ou desconectado também podem ser enviadas pela página do ListenBrainz.
- **Você decide quando uma reprodução conta**: aos 50%, como o padrão do Last.fm, aos 75% ou 90%, ou só quando a música termina de verdade, e se músicas com menos de 30 segundos contam. O Last.fm e o ListenBrainz têm cada um o seu ajuste para as duas coisas. Você também pode deixar um player fora de qualquer um dos dois serviços, para que as reproduções dele nunca apareçam naquele histórico.
- **O mesmo histórico aparece na janela da letra** quando nada está tocando, então você vê uma visão geral em vez de uma tela vazia (mais sobre isso abaixo). Com os dois serviços conectados, a Origem das estatísticas escolhe de qual ele vem.

### Letra flutuante, letra na barra de menus, Dynamic Island, Touch Bar ou uma janela da letra completa
- **Use vários players ou deixe que ele escolha.** Apple Music, Spotify e Kaset são lidos com acesso de Automação. QQ Music, NetEase Cloud Music, Kugou Music (também o app de iPad e o Kugou Concept em Macs com Apple Silicon), Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music e LX Music são lidos pelo MediaRemote do macOS e não precisam de permissão. Ative qualquer combinação em Ajustes, ou deixe na detecção automática para seguir o que o macOS mostra em Reproduzindo.
- **O rádio do Apple Music também funciona.** A letra acompanha cada música de uma estação. Enquanto o apresentador fala, você vê o nome e o logotipo da estação, não a música anterior. O rádio tem um deslocamento de sincronização próprio, então você ajusta uma estação uma vez e esquece.
- **Os players no navegador também.** Pareie o navegador uma vez e o YouTube Music ou o Spotify Web funcionam como qualquer outro player, com a letra sincronizada à própria barra de progresso da página. O YouTube Music e o Spotify instalados como apps pelo Chrome, Edge ou Brave também contam. Um teste de um clique diz de antemão se o navegador pode mesmo ser controlado. O Firefox, o Zen e outros navegadores baseados no Firefox também funcionam: basta instalar a [extensão do Lyrimuse](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/). Durante um anúncio, a cápsula fica preta e mostra quanto falta e qual anúncio é, de quantos. Os anúncios do YouTube Music ganham um botão para pular, ou podem ser pulados automaticamente.
- **Escolha como quer ver a letra**, em qualquer combinação ou em nenhuma:
  - uma letra flutuante na área de trabalho que você arrasta para onde quiser, ou fixa no centro superior ou logo acima do Dock, e que fica por cima de jogos em tela cheia sem bordas;
  - uma cápsula no estilo Dynamic Island no topo da tela. Comece por um estilo predefinido (Padrão, Mínimo, Rente ou Completo) ou salve o seu, e use “Letra em” para pôr a letra abaixo do notch, nas orelhas de cada lado dele, no meio da linha da barra de menus, ou em lugar nenhum. Ela pode mostrar a capa do álbum e desfocá-la atrás da cápsula, esmaecer a linha da letra para que os cliques passem por ela e aparecer na Tela Bloqueada, se você ativar isso. Expandida, tem uma fileira de botões de ação rápida que você organiza do seu jeito, ou adiciona, remove e move ali mesmo mantendo pressionado ou com o clique secundário; um deles, “Abrir painel da barra de menus”, abre o painel logo abaixo da cápsula. Clique na onda sonora dela para trocar o dispositivo de saída e ajustar o volume;
  - a Touch Bar de um MacBook Pro que tenha uma, com a linha rolando conforme é cantada, além da capa do álbum e dos controles de reprodução, se você quiser, e ela sai da frente enquanto você digita para mostrar as sugestões de digitação;
  - uma janela da letra redimensionável inspirada na página de letras do Apple Music, com duas colunas, uma capa desfocada ao fundo, a música inteira rolando até a linha atual, capa animada quando o Apple Music tem uma capa em movimento para o disco, e o vídeo em loop do Spotify Canvas da música como fundo, quando houver. As palavras se preenchem conforme são cantadas, com o peso, a cor da parte cantada e o alinhamento que você escolher, e o “Destaque HDR” pode deixar a parte cantada mais brilhante que o branco numa tela HDR. Os controles “Escala do texto”, “Espaçamento”, “Escurecer não cantado” e “Desfoque” definem o tamanho das linhas, a distância entre elas e quanto as que não estão sendo cantadas escurecem e desfocam, e a romanização e a tradução podem ter cada uma sua própria fonte, peso e cor.
- **Letra na barra de menus (modo texto).** A linha atual fica direto na barra de menus. Linhas longas rolam em vez de serem cortadas no meio (dá para voltar a cortá-las). Uma segunda linha pode mostrar a próxima linha, a tradução ou a romanização, e a cápsula pode fazer o mesmo.
- **Um painel na barra de menus que você organiza como a Central de Controle.** Clique no ícone da barra de menus para ver a música, os controles de reprodução e uma grade de módulos. Arraste, redimensione, adicione ou remova módulos, mantenha um pressionado para ver os ajustes dele e reorganize a barra inferior. Você também pode organizar os módulos em Ajustes. Um atalho abre o painel, que também funciona pelo teclado.
- **Arraste a barra de progresso para avançar ou voltar**, na janela da letra e na cápsula.
- **Aleatório, repetir, Favoritar e volume** direto na janela da letra, onde o player permitir: Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Bodian Music, Amazon Music e YouTube Music no navegador aceitam alguns ou todos, e NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music e LX Music têm Favoritar. Favoritar também está na cápsula expandida e pode ter um atalho.
- **Abra a música onde ela está** pelo menu “⋯” ou pelo painel de informações. O Apple Music abre no app, o Spotify vai para a música que está tocando e o KKBOX abre a música, o álbum ou o artista no próprio app. QQ Music, Soda Music, Spotify, Amazon Music e YouTube Music (quando você toca no Kaset) abrem a página da música, do álbum ou do artista na web, e o NetEase Cloud Music abre a página da música. O Lyrimuse encontrou o link ao buscar a letra ou o leu dos dados do próprio player no seu Mac, então não há nada para buscar.
- **Quando nada está tocando**, a janela da letra mostra os totais de hoje e desta semana, um cartão “Neste dia” e suas reproduções recentes com capas, cada uma com link para a página do álbum ou do artista no Apple Music.
- **Uma minijanela da letra**: um cartão pequeno que mostra uma linha, duas linhas ou a letra inteira rolando, com fundo, cor do texto, fonte, peso e cor da parte cantada próprios; o karaokê palavra por palavra pode ser desativado só nela.
- **Letra na web no seu celular, tablet ou transmissão.** Abra a janela da letra num navegador em outro dispositivo e use-a como segunda tela, com controles de reprodução e toque para pular, se você permitir. A “Saída para OBS” coloca a letra flutuante na sua transmissão como uma fonte de navegador transparente. As duas ficam só neste Mac até você permitir o acesso pela rede local, e outros dispositivos se conectam lendo um código QR.
- **Notas de música, notas de álbum e biografias de artistas.** Clique no título, no artista ou no nome do álbum na janela da letra ou na cápsula expandida para ler sobre eles. As notas de álbum e as biografias de artistas vêm do Apple Music ou, quando ele não tem nada, do Soda Music (músicas tocadas no Soda Music, só com a interface em chinês), do Kugou Music (músicas tocadas no Kugou Music, só com a interface em chinês), do NetEase Cloud Music (só com a interface em chinês), dos artigos da Wikipédia que o YouTube Music mostra (no idioma da interface) ou do Last.fm; as notas de música vêm do QQ Music (só com a interface em chinês) ou do Last.fm.
- **Deixe do jeito que você gosta**: a fonte (a do sistema ou seus próprios arquivos .ttf / .otf), o tamanho, as cores do texto / fundo / sombra, temas salvos ou uma cor tirada da capa do álbum atual, e a largura da letra flutuante, além de uma cor de letra arco-íris em movimento.
- **Oculta em capturas de tela, gravações e compartilhamentos de tela.** Você continua vendo. Ninguém mais vê.
- **Some quando você pausa**, para não ficar na área de trabalho sem fazer nada. Também pode sair do caminho em trechos instrumentais, músicas sem letra e apps em tela cheia, e a letra flutuante pode acompanhar você até a tela da janela que você está usando.

### Detalhes do dia a dia
- **Inglês, chinês simplificado, chinês tradicional, japonês, coreano, espanhol, francês, alemão, italiano, português do Brasil, vietnamita, russo, ucraniano, tailandês, turco e híndi**, e a troca vale na hora, sem reiniciar. Achou uma tradução desajeitada? Pull requests são bem-vindos; cada idioma tem um guia de estilo em `lyrimuse/Localization/`.
- **Liquid Glass no macOS 26.** Os ajustes, o painel da barra de menus, a janela da letra, o gerenciador de letras e o guia de configuração usam esse visual, e a maioria deles pode ficar sempre clara ou escura em vez de seguir o sistema.
- **Atalhos de teclado** para todas as ações, de ocultar todas as letras a curtir a música. Nenhum vem definido de fábrica, então você escolhe as teclas. Cada ação também tem um link `lyrimuse://` que você pode chamar no Atalhos, no Raycast ou no Alfred, e no Atalhos um link pode devolver a música que está tocando ([esquema de URL](docs/url-scheme.pt-BR.md)).
- **Busca nos ajustes.** Digite na barra lateral e ela rola até a linha correspondente e a destaca, abrindo um grupo recolhido se precisar.
- **Atualiza sozinho.** Ele verifica por conta própria ou quando você pede pela barra de menus. As atualizações são instaladas pela página “Atualização de software” em Ajustes, com as notas da versão e o progresso ali mesmo, e você pode optar por receber versões beta. Uma atualização baixada se instala sozinha quando você está longe do Mac e nada está tocando, e se ela passar um dia sem ser instalada, ou sair uma versão nova com o download automático desativado, aparece um ponto no ícone da barra de menus e uma notificação avisa você.
- **Abra junto com seus players**, definido por player e nos dois sentidos: abrir os players quando o Lyrimuse abre, abrir o Lyrimuse quando eles abrem e, se quiser, encerrar o Lyrimuse quando todos os players que ele acompanha forem encerrados.
- **Início silencioso**, se você preferir que ele abra sem nenhuma janela, só com o ícone na barra de menus.
- **Vai trocar de Mac?** Exporte toda a sua configuração e importe-a lá. Se algo der errado, também há uma exportação de diagnóstico com um clique.

### Extras opcionais

<details>
<summary>ListenBrainz, status no Discord, uma página “reproduzindo agora” para compartilhar e resumos diários / semanais / mensais / anuais</summary>

Tudo isso fica desativado até você ativar em Ajustes:

- **Faça scrobble também no [ListenBrainz](https://listenbrainz.org).** Cada reprodução vai para os dois serviços a partir da mesma leitura do seu player, então os dois históricos ficam em sincronia. Com o Last.fm Pro, as reproduções do seu iPhone (registradas pelo Last.fm) também são copiadas para o ListenBrainz, e você fica com um só histórico dos dois dispositivos em vez de dois. Você também pode importar seu histórico do Last.fm de um arquivo exportado. A página dele tem as mesmas estatísticas, paradas e pegada da página do Last.fm, e nela você pode apagar uma audição; o ListenBrainz a remove na próxima hora cheia. Você pode pausar o envio, e as reproduções ficam no seu Mac até você enviá-las. Uma audição que não pôde ser enviada espera numa fila e é reenviada depois. O ListenBrainz tem a sua própria lista de players enviados (separada da do Last.fm) e avisa quando o ListenBrainz também está conectado ao Spotify ou importando do Last.fm, o que registraria cada música duas vezes.
- **Uma página pública “reproduzindo agora” para compartilhar**: reprodução ao vivo, histórico, livro de visitas, reações, contador de visitantes, um quadro com os 10 artistas mais ouvidos, um visual de disco de vinil, temas claro e escuro e prévias de link corretas em apps de mensagem. O **[guia dos recursos web](https://github.com/Yudaotor/nowplaying-workers#readme)** mostra tudo com capturas de tela.
- **Resumos de audição diários, semanais, mensais e anuais**, enviados para quantos canais você quiser: Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack ou um webhook genérico. Cada canal pode enviar um teste, e um histórico de entregas mostra o que chegou.
- **Mostre no Discord o que você está ouvindo.** Seu perfil e sua lista de amigos mostram o player que você está usando, a música, o artista, a capa do álbum e uma barra de progresso, e o título da música e o artista levam às páginas deles no site desse player. A linha do álbum pode mostrar a linha que está sendo cantada, e você pode adicionar até dois botões. Um pequeno selo do Lyrimuse ou do player fica no canto da capa (ou nenhum), e uma música pausada pode continuar visível com um ícone de pausa. Você escolhe quais players contam, pode mostrar só o player sem dizer qual é a música e pode ocultar o status por um tempo.

O ListenBrainz e o Discord ficam em **Serviços conectados**, no topo da barra lateral dos ajustes, abaixo do Last.fm, o “Push web” fica em **Labs** e os “Alertas push” ficam junto com as outras seções. Cada cartão traz seus próprios passos de configuração: onde obter uma chave de API ou um token, como conectar uma conta, como obter uma URL de webhook para o seu serviço de push. A página web é a única com um guia separado, e você não precisa dele inteiro. Só com o ListenBrainz configurado, a página já mostra a reprodução ao vivo e o histórico, sem precisar de um Cloudflare Worker. Implante um se também quiser o livro de visitas, as reações, o contador de visitantes, o quadro dos 10 mais e atualizações mais rápidas; o guia explica como.

</details>

**Fontes de letras personalizadas (recurso experimental).** Em **Ajustes › Labs › Fontes de letras personalizadas**, você pode adicionar uma fonte de letras escolhendo um arquivo JavaScript do seu Mac ou colando a URL https de um script; a partir daí, o Lyrimuse a consulta junto com as fontes integradas. Antes da adição, são listados os hosts que o script declara e os IDs das músicas que ele pede para receber, e ele só é adicionado depois que você confirma. Cada fonte é executada em um processo restrito próprio e só pode acessar esses hosts; no painel de detalhes, você pode testá-la com o título de uma música. Um script pode trazer ajustes, como o endereço e o token de acesso de um servidor seu, que você preenche no painel de detalhes da fonte de letras; as credenciais ficam salvas em Chaves, e o Lyrimuse as coloca nas solicitações que o script envia aos hosts que declara, sem entregá-las ao script. Um script também pode pedir que você escolha uma pasta e ler os arquivos de letras .lrc, .ttml e .txt que ela contém. Esses itens também são listados antes da adição. Além das letras, um script pode fornecer um link para a página da música, uma capa e a grafia usual do nome do artista; a capa e o nome são usados quando o Lyrimuse não os encontrou em outro lugar. Com “Algoritmo de correspondência” em “Ordem de prioridade”, as fontes de letras ativadas podem ser colocadas em qualquer posição da ordem. Uma fonte que fornece as próprias letras em vez de repassar as de outra pode ser marcada como “Fonte independente” no painel de detalhes (desativada por padrão), para que ela e as outras fontes de letras possam confirmar umas às outras. Em uma fonte adicionada a partir de uma URL, ou cujo script indica uma URL de atualização, as atualizações são buscadas automaticamente no máximo uma vez por dia enquanto ela está ativada ou depois de ter sido desativada automaticamente (você pode desativar “Buscar atualizações automaticamente”), e você pode clicar em “Buscar atualizações” quando quiser; uma nova versão é apenas avisada, você decide se atualiza, e uma atualização que pede mais permissões precisa ser confirmada de novo. Quando um script é assinado, o Lyrimuse guarda a chave pública dele e, a partir daí, só aceita atualizações assinadas com a mesma chave. Uma fonte que falha repetidamente ou usa memória demais é desativada automaticamente, e a lista mostra o motivo; as letras já obtidas são mantidas, basta marcá-la de novo em Letra › Origem para ela voltar, e os erros ocorridos sem conexão ou durante uma falha do servidor dela não contam. Quando um servidor informa que restam 100 solicitações ou menos para o dia, elas ficam reservadas para a música que está tocando e para a busca manual, e as buscas em segundo plano aguardam a cota ser redefinida. Você pode adicionar quantas quiser e manter até 10 ativadas ao mesmo tempo. O repositório inclui dois scripts de exemplo: um para o LRCLIB e um modelo para um servidor mantido por você. Você pode usá-los como estão ou como ponto de partida para escrever o seu; o [guia de scripts](docs/plugins/README.md) (em inglês) explica como fazer isso. Os demais scripts são escolhidos e adicionados por você, e o Lyrimuse não os revisa; para problemas no próprio script, entre em contato com o autor. Este recurso ainda é experimental, e a API de scripts pode mudar em versões futuras.

## Primeiros passos

As versões são assinadas com o certificado do próprio projeto, não com um Apple Developer ID, então nenhuma das opções abaixo envolve uma conta Apple Developer. O porém é que, na primeira vez que você abrir o app, o Gatekeeper avisa que ele “procede de um desenvolvedor não identificado”. O Homebrew (opção A) resolve isso para você. Nas outras opções isso é esperado, não é um bug, e a opção B mostra como passar por esse aviso uma única vez.

### Opção A: Instalar com o Homebrew (recomendado)

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

A instalação já remove automaticamente a quarentena do Gatekeeper, que só existe na primeira vez, então não há passo seguinte. Abra o Lyrimuse em `/Applications` (ou pelo Spotlight) assim que o `brew install` terminar. `brew upgrade --cask lyrimuse` instala as novas versões do mesmo jeito.

### Opção B: Baixar manualmente uma versão pronta

1. Baixe na [página de Releases](https://github.com/Yudaotor/lyrimuse/releases). **Confira primeiro qual Mac você tem** ( → Sobre Este Mac → “Chip”: `Apple M…` é Apple Silicon, `Intel Core…` é Intel):

   | Seu Mac | Download |
   | --- | --- |
   | Apple Silicon (M1 ou posterior) | `Lyrimuse-*-macos-apple-silicon.dmg` ou `.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg` ou `.zip` |
   | Os dois, com um só download (vários Macs) | `Lyrimuse-*-macos-universal.dmg` |

   Com o dmg, clique duas vezes para montar e arraste `Lyrimuse.app` para o atalho `Applications` ao lado; com o zip, descompacte e arraste `Lyrimuse.app` para `/Applications`. Os dois formatos instalam exatamente o mesmo app, e o zip vem com um `.sha256`, se você quiser verificar o download (`shasum -c Lyrimuse-*.zip.sha256` na mesma pasta).

   Os dois primeiros trazem só o código daquele chip, então baixe o que corresponde ao seu Mac. O `-universal` traz os dois. A maioria das pessoas não precisa dele: serve para instalar a mesma cópia em vários Macs com chips diferentes. Ele tem cerca do dobro do tamanho e, em Apple Silicon, o macOS 27 e posteriores podem avisar que o app “precisa ser atualizado” porque contém código Intel (a Apple vai remover o Rosetta no macOS 28; não há nada de errado com o app).

   **As duas arquiteturas recebem atualizações automáticas no app.** O feed lista duas entradas para a mesma versão, uma por arquitetura: o Apple Silicon recebe a versão `-apple-silicon`, o Intel recebe a `-intel`, e o Sparkle escolhe sozinho em cada máquina. Se você instalou o `-universal`, a próxima atualização troca o app pela versão do chip daquele Mac. (A v1.4.0 e anteriores atendiam só Apple Silicon; quem usava Intel tinha que voltar aqui manualmente.)
2. Na primeira abertura, o macOS vai se recusar a abrir o app, com “A Apple não pôde verificar se o Lyrimuse está livre de malware” ou “procede de um desenvolvedor não identificado”. Libere uma vez, do jeito que preferir:

   - **Terminal (recomendado, sempre funciona):**
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     Depois abra o app normalmente. Você só precisa fazer isso uma vez por download.
   - **Ajustes do Sistema → Privacidade e Segurança:** Tente abrir o app uma vez (ele vai ser bloqueado), depois abra **Ajustes do Sistema → Privacidade e Segurança**, role até o fim e clique em **Abrir Mesmo Assim** ao lado do aviso do Lyrimuse. Confirme mais uma vez, se for pedido.
   - **Clique com o botão direito → Abrir (só no macOS 14):** No Finder, clique com o botão direito em `Lyrimuse.app` e escolha **Abrir**, depois confirme mais uma vez na caixa de diálogo. A Apple removeu esse caminho no macOS 15.

   Faça isso só com uma versão em que você realmente confia: a da página de Releases deste repositório ou uma que você mesmo compilou.

### Depois de qualquer opção

Abra o Lyrimuse em `/Applications`. O assistente da primeira execução guia você para escolher um player (Apple Music, QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Spotify, Kaset, Pear Desktop, Aeri, Spotube, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana, Serato DJ, IINA, Any Listen, VLC, LX Music, WeRead, Apple Podcasts ou detecção automática), conceder acesso de Automação se você escolheu Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana ou VLC (os outros não precisam de permissão para ler as informações básicas da música) e ativar o motor de letras (para que letras e capas continuem sendo resolvidas mesmo com a janela fechada). Conclua o assistente e a letra aparece na hora (veja [lyrimuse/README.md](lyrimuse/README.md) para mais opções de compilação).

Isso é tudo de que você precisa para ter a letra. Os extras opcionais podem ser configurados depois em Ajustes, quando você quiser.

<details>
<summary><b>Deixe uma IA fazer a instalação</b></summary>

Usa um agente de IA que consegue usar o Terminal no seu Mac (Claude Code, Codex CLI, Gemini CLI, …)? Cole nele o bloco abaixo do jeito que está, e ele faz tudo o que está nas opções A/B por você. As instruções só o deixam instalar este app. Ele não vai usar `sudo` nem mexer nos ajustes de segurança do sistema inteiro:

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
<summary><b>Compilar a partir do código-fonte</b></summary>

**Pré-requisitos, só uma vez** (pule o que você já tiver):

```bash
xcode-select --install
brew install go
```

O primeiro comando instala as Command Line Tools do Xcode; se `swift --version` já funciona, você já tem. O segundo instala o Go: qualquer versão a partir da 1.21 serve, e o `build.sh` muda sozinho para a 1.27.4.

Depois, o `build.sh` compila o app e o motor de letras dele (o processo em segundo plano chamado `lyrimuse-engine`) de uma vez só:

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

Por padrão, ele compila só para a arquitetura deste Mac. `./build.sh --universal` compila um app com arm64 e x86_64.

O `build.sh` termina listando as arquiteturas de cada binário do pacote e aponta tudo o que não bate com o alvo, seja uma fatia faltando ou uma a mais. Não monte os arquivos da versão à mão: `./package.sh` compila cada arquitetura uma vez e gera zip + sha256 + dmg para cada uma, mais um dmg com as duas, recusando-se a empacotar se as arquiteturas estiverem erradas.

Todos os players, menos Apple Music, Audirvana e Serato DJ, e também a detecção automática, precisam ainda do [ungive/media-control](https://github.com/ungive/media-control). O `build.sh` o instala via Homebrew automaticamente se estiver faltando, então esse também não é um passo que você precise fazer.

</details>

## Perguntas frequentes

### Como ter a letra do Apple Music flutuando na área de trabalho do Mac, sempre por cima?
Ative a letra flutuante em Ajustes. Ela fica acima de todas as janelas, em todos os Spaces. Arraste-a para onde quiser, ou fixe-a no centro superior ou logo acima do Dock. Se a letra tiver sincronização por palavra, cada palavra se preenche conforme é cantada. Você pode ocultá-la de capturas de tela, gravações e compartilhamentos de tela, e fazê-la sumir enquanto a música está pausada. Funciona do mesmo jeito com os demais players compatíveis e com players web; a lista está na [pergunta mais abaixo](#funciona-com-spotify-qq-music-ou-netease-cloud-music-ou-só-com-apple-music).

### Dá para mostrar a letra do Spotify na barra de menus do Mac?
Sim. Ative o modo texto da barra de menus e a linha atual aparece na barra de menus, com o Spotify ou qualquer outro player compatível. Linhas longas rolam em vez de serem cortadas, e uma segunda linha pode mostrar a próxima linha, a tradução ou a romanização. Você não precisa conectar uma conta do Spotify. O Lyrimuse pede uma vez acesso de Automação ao Spotify, o que lhe dá a posição exata da reprodução e faz os botões de reprodução funcionarem. Se você recusar, a letra continua aparecendo, mas a sincronização vem do MediaRemote do macOS e pode ficar cerca de um segundo defasada.

### Mostra letra palavra por palavra com QQ Music, NetEase Cloud Music, Kugou ou Soda Music?
Sim, desde que a letra tenha sincronização por palavra. NetEase Cloud Music, QQ Music, Kugou, Soda Music, AMLL e Apple Music muitas vezes têm, e essas linhas se preenchem palavra por palavra. Letras só com sincronização por linha acendem a linha inteira de uma vez. O player também não limita de onde vem a letra: uma música tocando no Soda Music pode acabar com a letra palavra por palavra do QQ Music, se ela tiver a melhor pontuação.

### Preciso de uma conta Apple Developer para instalar?
Não. As versões são assinadas com o certificado do próprio projeto em vez de um Apple Developer ID, então nem você nem o projeto precisam de uma. É também por isso que existe um passo único do Gatekeeper, descrito em Primeiros passos, acima.

### O Lyrimuse está na Mac App Store?
Não. Instale com o Homebrew (opção A acima) ou baixe na [página de Releases](https://github.com/Yudaotor/lyrimuse/releases) (opção B). De um jeito ou de outro, depois disso as atualizações chegam pelo próprio app.

### O Lyrimuse é gratuito?
Sim. É código aberto, sob a GPL-3.0. Não há versão paga, compra dentro do app nem conta para criar. Usar o Last.fm e os outros serviços fica a seu critério. Se ele for útil para você e você quiser apoiar, pode [patrocinar no GitHub](https://github.com/sponsors/Yudaotor) ou [pagar um café para o autor](https://yudaotor.github.io/donate/) com Alipay ou WeChat Pay.

### Dá para controlar o QQ Music, o NetEase Cloud Music ou o Soda Music quando outro app está com o foco de mídia do sistema?
Sim. Quando algo como um vídeo no navegador ocupa o Reproduzindo do macOS, as teclas de mídia do sistema vão para ele; o Lyrimuse então aciona reproduzir/pausar, anterior e próxima na própria barra de menus do QQ Music, do NetEase Cloud Music, do Kuwo Music, do MyGo Music ou do Cog, na barra de reprodução do Soda Music ou do Bodian Music, na janela do modo música do IINA ou na barra de reprodução do Any Listen, deixando o player em segundo plano. Isso precisa de acesso de Acessibilidade (Ajustes → Player); sem ele, esses botões abrem essa página. Não dá para avançar ou voltar na música nesse estado. No macOS 27, a permissão fica em **Ajustes do Sistema → Privacidade e Segurança → Controle do Dispositivo e Acesso a Dados**; versões anteriores a chamam de **Acessibilidade**. Para o VLC, os mesmos comandos vão pelo próprio AppleScript dele, o que exige acesso de Automação.

### Funciona com Spotify, QQ Music ou NetEase Cloud Music, ou só com Apple Music?
Com todos esses, mais Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset (um app de YouTube Music), o Pear Desktop (app de desktop de código aberto para o YouTube Music), o Aeri (antes ytm-rs, cliente nativo do YouTube Music escrito em Rust), o Spotube (cliente de música de código aberto com catálogo vindo de plugins), o player Reamp no estilo Winamp, o player local VOX para áudio lossless e hi-res, o player local gratuito Pine Player, que toca quase qualquer formato, o clássico player local foobar2000, portado do Windows, o Cog, player local de código aberto que também toca formatos chiptune e tracker, o player local Swinsian, feito para bibliotecas grandes, o Plexamp, player de música da Plex para o seu próprio servidor, o MyGo Music, de código aberto, que toca arquivos locais e adiciona outras fontes por plugins, o Audirvana, player de alta resolução para audiófilos, o Serato DJ, software de DJ muito usado por DJs profissionais, o IINA, player de mídia de código aberto baseado no mpv, o LX Music, de código aberto, o Any Listen, player de música pessoal de código aberto, o VLC, player de mídia de código aberto da VideoLAN, o WeRead para audiolivros, e o Apple Podcasts, integrado ao macOS (episódios não são tratados como músicas, mas se o Podcasts tiver a transcrição de um episódio em cache, ela aparece palavra por palavra; exige Acesso Total ao Disco): 31 players no total. Ou deixe que ele detecte automaticamente o que o macOS mostra em Reproduzindo. Os episódios de podcast do Spotify mostram o título, o nome do programa e a capa, e se o Spotify tiver uma transcrição sincronizada, ela aparece palavra por palavra. Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana e VLC pedem acesso de Automação (Spotify, Kaset, VOX e Swinsian o usam para a sincronização exata e para os botões de reprodução; o Audirvana não informa nada ao Reproduzindo, então a música, a posição e os botões de reprodução passam todos por esse acesso; o VLC só o usa para o volume e para os botões de reprodução enquanto outro app ocupa o Reproduzindo). Os outros 24 não precisam de permissão para ler as informações básicas da música pelo MediaRemote do macOS; os botões de aleatório, repetir e curtir do QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music e Amazon Music, e o aleatório, a repetição e o volume do Reamp, do foobar2000 e do Cog, precisam de acesso de Acessibilidade; o Pine Player o usa para ler a barra de progresso, já que informa a posição só em segundos inteiros. O IINA também o usa para ler a barra de progresso, porque a posição que ele informa no começo de uma música vem alguns décimos de segundo atrasada. Com a janela do modo música aberta, o Lyrimuse também o usa para acionar o botão de repetição dessa janela e, quando outro app ocupa o Reproduzindo, os botões reproduzir/pausar, anterior e próxima. O Any Listen o usa para acionar os botões de ordem de reprodução e de favorito da barra de reprodução dele e, quando outro app ocupa o Reproduzindo, os botões reproduzir/pausar, anterior e próxima. Os botões de aleatório e repetir do VLC e a leitura da playlist dele para buscar com antecedência a letra das próximas músicas também o usam, mas só quando o Lyrimuse já tem essa permissão; ela nunca é pedida por causa do VLC. Com KKBOX, StreetVoice, Amazon Music, LX Music ou Any Listen, a letra que o app já salvou para a música também é considerada, e nenhum deles é contatado.

### Dá para mostrar a letra do KKBOX ou do Amazon Music no Mac?
Sim. Os dois são lidos pelo MediaRemote do macOS, então não há nada para autorizar, e a letra deles aparece na letra flutuante, na barra de menus, na cápsula e na janela da letra como a de qualquer outro player. Se o KKBOX ou o Amazon Music já tiverem salvo a letra da música, ela também é considerada e ganha peso extra. O Lyrimuse nunca faz login em nenhum dos dois serviços nem envia nada a eles. As outras fontes continuam sendo consultadas, então, se uma delas tiver algo melhor, como sincronização palavra por palavra, ela vence.


### Funciona com o LX Music (洛雪音乐)?
Sim. O LX Music é lido pelo MediaRemote do macOS, então não há nada para autorizar. Quando você toca uma música no LX Music, a letra que ele salvou para ela (palavra por palavra, quando a plataforma tem) também é considerada e ganha peso extra, e as próximas músicas da lista que você está tocando têm a letra preparada com antecedência. O Lyrimuse só lê os dados do LX Music no seu Mac e nunca envia nada a ele.

### Funciona com um app de YouTube Music para desktop?
Sim, com o [Kaset](https://github.com/sozercan/kaset), um app de YouTube Music nativo e de código aberto para Mac. O Kaset é lido com acesso de Automação, o que dá sincronização exata e botões de reprodução que funcionam, e a própria letra do YouTube Music está entre os resultados. O [Pear Desktop](https://github.com/pear-devs/pear-desktop), um cliente de desktop de código aberto, também funciona, pelo Reproduzindo do macOS e sem permissão extra. O [Aeri](https://github.com/grapedjuice/ytm-rs) (antes ytm-rs), cliente nativo do YouTube Music escrito em Rust, funciona da mesma forma. O YouTube Music no navegador também funciona; veja abaixo.

### Como é a letra na área de trabalho?
Como um karaokê na sua área de trabalho. A linha atual flutua sobre as janelas, cada palavra se preenche conforme é cantada quando a letra tem sincronização por palavra, e a tradução ou a romanização pode ficar junto. Você pode mudar a fonte, o tamanho, as cores do texto, do fundo e da sombra e a largura, e fazer a cor do texto seguir a capa do álbum. A mesma letra também pode ir para a barra de menus, para uma cápsula no estilo Dynamic Island abaixo do notch ou para uma janela da letra completa no estilo Apple Music, em qualquer combinação.

### A cápsula Dynamic Island funciona num Mac sem notch?
Sim. Numa tela sem notch, como um MacBook mais antigo ou um monitor externo, a cápsula fica no centro superior, com a altura da barra de menus. Você escolhe em qual tela ela aparece em Ajustes.

### A letra funciona sem conexão com a internet?
Sim, para qualquer música cuja letra ele já tenha encontrado, já que ela fica em cache no seu Mac. A primeira busca de uma música precisa de conexão, assim como a tradução online.

### Algum dado meu sai do Mac?
Para encontrar a letra, ele precisa perguntar às fontes de letras sobre a música que está tocando: NetEase, QQ, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz, Better Lyrics, Unison e Apple Music, se você o conectou. Se você adicionou fontes de letras personalizadas e elas estão ativadas, ao buscar letras as informações da música também são passadas aos scripts que você adicionou, junto com os IDs das músicas fornecidos pelo player e os que outras fontes de letras encontrarem para a música, se um script os declara e você confirmou, e cada script só pode acessar os hosts que declara. Os ajustes que você preenche para um script e os arquivos de letras da pasta que você escolhe para ele também podem ser enviados a esses hosts. As capas, os links do Apple Music e os artistas creditados de uma música vêm da iTunes Search API, e as outras grafias do nome de um artista, do MusicBrainz. Em uma ou outra música cujo título é escrito de forma diferente em cada serviço e que não dá para identificar de outro jeito, até dois versos da letra já encontrada são enviados ao NetEase como termos de busca; se você desativar o NetEase em “Fontes de letras”, eles não são enviados. A tradução automática vem desativada por padrão; com “Traduzir quando não houver tradução” ativado, a letra é traduzida primeiro no seu Mac, e só os versos que ele não consegue traduzir vão para um tradutor online (por padrão, a tradução web do Google e depois o MyMemory). Microsoft, DeepL, Niutrans, Google com a sua própria chave de API ou um modelo de IA só recebem a letra se você os configurar em “Fontes de tradução”. Seu histórico de reprodução, as letras em cache e os ajustes ficam em arquivos no seu Mac, a não ser que você conecte o Last.fm, o ListenBrainz ou o relay web opcional. Dados de uso anônimos (versões, quais recursos estão ativados, resumos de falhas; nunca títulos de músicas nem contas) são enviados uma vez por dia por padrão, e você pode desativá-los em Ajustes › Sobre. A lista completa está mais abaixo, em [Licença e direitos autorais](#licença-e-direitos-autorais).

### Dá para ter romanização de japonês/coreano ou tradução da letra para chinês?
Sim. A romanização é decidida linha por linha, então uma música que mistura idiomas só ganha leitura onde ela faz sentido. O japonês pode mostrar romaji ou furigana (hiragana sobre os kanji). A tradução vem da tradução da comunidade da fonte de letras, quando há uma; se não houver, vem da tradução automática no dispositivo ou online, depois que você ativa “Traduzir quando não houver tradução” (desativada por padrão), para qualquer um de 20 idiomas.

### Quais versões do macOS são compatíveis?
macOS 14 Sonoma ou posterior (Sequoia, Tahoe e mais recentes), em Apple Silicon ou Intel. A tradução da Apple no dispositivo exige o macOS 15 Sequoia ou posterior; no macOS 14, ative o Bergamot em “Fontes de tradução” para traduzir no seu Mac.

### Funciona em Macs com Intel?
Sim, com um pacote próprio (veja a opção B acima). As atualizações automáticas também funcionam em Intel desde a v1.5.0, então as novas versões aparecem do mesmo jeito que em Apple Silicon.

### Dá para mostrar a letra do YouTube Music ou do Spotify tocando num navegador?
Sim. Pareie o navegador uma vez em Ajustes e o YouTube Music ou o Spotify Web funcionam como qualquer outro player. A letra segue a própria barra de progresso da página em vez de adivinhar, e um teste de um clique diz, antes de você se decidir, se o seu navegador pode ser controlado. No Firefox, no Zen e em outros navegadores baseados no Firefox, instale antes a [extensão do Lyrimuse](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/).

### Dá para fazer scrobble do Apple Music no Last.fm num Mac?
Sim, essa é a outra metade do app. Conecte o Last.fm com um clique em Ajustes e toda reprodução do Apple Music (ou de qualquer outro player compatível) recebe scrobble, com um status “reproduzindo agora” ao vivo. As reproduções são salvas primeiro no seu Mac, então as de antes da conexão não se perdem: depois de conectar, clique em “Enviar pendentes” para enviar as das últimas duas semanas, mais ou menos. Você escolhe quando uma reprodução conta (50%, 75%, 90% ou a música inteira), pode deixar alguns players de fora e pode enviar para o ListenBrainz ao mesmo tempo.

### Como o Lyrimuse evita escolher a letra errada?
Ele não pega simplesmente a primeira fonte que responde. Todos os resultados de todas as fontes recebem pontuação do mesmo jeito: o quanto título, artista, álbum e duração batem, mais coisas como ter ou não sincronização por palavra. A maior pontuação vence. Você pode ver essa decisão para qualquer música, com a pontuação de cada resultado e o motivo de o vencedor ter vencido. Se uma correspondência melhor aparecer depois, o Lyrimuse pode trocar sozinho, mas a letra que você escolheu à mão fica bloqueada e nunca é substituída. A busca manual mostra as mesmas pontuações e rótulos, então é fácil identificar uma versão errada antes de escolher.

### E se a letra estiver fora de sincronia ou errada?
Se a sincronização estiver errada, desloque-a para essa música; o deslocamento fica salvo. Se for a letra errada ou a versão errada, abra a busca manual. Você vai ver todos os resultados de todas as fontes com a pontuação de cada um, e o que você escolher fica bloqueado, então a correspondência automática não vai trocá-lo. Você também pode editar à mão a letra de qualquer música no gerenciador de letras.

### Dá para salvar a letra como arquivos .lrc?
Ela já é salva assim. Toda música com letra ganha um arquivo `.lrc` com sincronização por linha, mais `.tr.lrc` para a tradução e `.roma.lrc` para a romanização, quando existem. A sincronização palavra por palavra é salva à parte, em TTML por padrão. Em Ajustes, você pode trocar para `.yrc` (o formato YRC do NetEase), Enhanced LRC, QRC ou KRC, para que outros players consigam ler, e manter mais de um. Os arquivos ficam em `~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/`, e você pode mover a pasta em Ajustes.

### O LyricsX ainda é mantido, e em que o Lyrimuse difere do LyricsX ou do Lyric Fever?
A última versão do LyricsX foi a v1.6.3, em abril de 2022. Ele roda no macOS 10.11 ou posterior e funciona com Apple Music, Spotify e alguns players mais antigos. O Lyric Fever se concentra no Spotify e no Apple Music e exige o macOS 15. O Lyrimuse exige o macOS 14 e adiciona QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead e LX Music, players no navegador, pinyin / Jyutping cantonês / Tâi-lô do min nan / romanização de japonês e coreano por linha, mais leitura para outros 18 idiomas, como russo e tailandês, e scrobble no Last.fm / ListenBrainz com suas próprias estatísticas de audição. A tabela lado a lado está na [página de comparação](docs/lyrics-apps-comparison.md).

## Solução de problemas

Se a letra não aparecer, abra **Fontes de letras** em Ajustes e clique em **Testar** para ver qual fonte não pode ser acessada. Se isso não resolver, use **Exportar diagnóstico** e anexe o arquivo a uma [issue](https://github.com/Yudaotor/lyrimuse/issues); ele já inclui o autodiagnóstico completo do serviço em segundo plano.

<details>
<summary>Autodiagnóstico pela linha de comando</summary>

A mesma verificação, executada no Terminal:

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

Acrescente `-local-only` para não usar a rede, ou `-json` para receber a saída em JSON.

</details>

## Feedback

- **Problemas e ideias**: no app, abra Ajustes › Sobre › **Comunicar problema** ou clique com o botão direito no ícone da barra de menus e escolha **Ajuda › Comunicar problema…**. Isso abre uma nova issue no GitHub com a sua versão, o macOS e o player atual já preenchidos; escolha o tipo de relato: bug, letra ausente ou errada, pedido de player ou pedido de recurso.
- **Letra errada para uma música**: abra **Buscar letras** para essa música no **Gerenciador de letras** e clique em **Não encontrou a letra certa? Avise no GitHub**, no canto inferior esquerdo. Os detalhes da música, a fonte de letras em uso e as fontes que retornaram resultados vão junto.
- **Dúvidas**: pergunte na [categoria Q&A](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a) das Discussions.
- **Converse com outros usuários**: entre no [servidor do Discord](https://discord.gg/N7gVy66Gp3), no [grupo do Telegram](https://t.me/lyrimuse) ou no [grupo do QQ](https://qm.qq.com/q/Nb4TlwfnQy) (791558369, em chinês). Lá você também pode tirar dúvidas, relatar problemas ou sugerir recursos; o chinês tem um canal de conversa e um fórum de feedback próprios no Discord.
- **Sem conta no GitHub**: envie um e-mail para yudaotor@qq.com. O botão de envelope na linha **Comunicar problema**, em Ajustes › Sobre, preenche a sua versão e o macOS; clique nele com o botão direito para copiar o endereço.
- **Problemas de segurança**: relate-os em particular, como descrito em [SECURITY.md](SECURITY.md), e não numa issue pública.

## Desinstalação

Se você instalou com o Homebrew, um comando basta. Ele também encerra o motor de letras em segundo plano:

```bash
brew uninstall --cask lyrimuse
```

Para apagar também os ajustes, o cache de letras, os logs e as credenciais das Chaves, use `brew uninstall --zap --cask lyrimuse` no lugar.

Se você instalou manualmente, **arrastar `Lyrimuse.app` para o Lixo não basta**: o motor de letras continua registrado no sistema. Baixe primeiro o script de desinstalação e veja o que está instalado:

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`: encerra os serviços em segundo plano e mantém seus dados
- `zsh uninstall.sh --purge`: apaga também ajustes, caches e logs; antes ele lista tudo e pede que você digite `yes`

Por fim, arraste `Lyrimuse.app` para o Lixo.

## Licença e direitos autorais

- **O Lyrimuse em si é [GPL-3.0](LICENSE).** Os componentes de código aberto e os dados de dicionário incluídos no app (media-control, Sparkle, KeyboardShortcuts e os dicionários OpenCC, rime-cantonese e taibun) mantêm suas próprias licenças; os textos completos estão em [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES), que também vem dentro do app e pode ser aberto em **Ajustes → Sobre → Licenças de terceiros**.
- **Letras, capas e metadados das músicas pertencem aos respectivos titulares de direitos.** O Lyrimuse só os consulta, guarda em cache e exibe: o que as APIs públicas de letras retornam fica armazenado no seu próprio Mac (`~/Library/Application Support/me.yudaotor.lyrimuse/`) para você ver. O cache pode ser apagado a qualquer momento pelo gerenciador de letras ou removendo essa pasta. As letras só saem do seu Mac por recursos que você liga: as reproduções enviadas ao ListenBrainz incluem a letra, o relay web envia a letra atual para a sua própria página de reprodução o seu status do Discord pode mostrar o verso sendo cantado e a tradução online de reserva envia os versos ao tradutor. A única exceção faz parte da própria busca de letras: com a fonte NetEase ativada, quando não dá para identificar o título de uma música de outro jeito, até dois versos da letra já encontrada são enviados ao NetEase como termos de busca. As letras do Megalobiz vêm da API pública dele, que é só para uso pessoal e não comercial: o Lyrimuse só consulta as músicas que você ouve ou busca, nunca baixa o catálogo em massa e leva à página da letra em megalobiz.com a partir das informações da música na janela de letras, da letra na web, do gerenciador de letras e da busca de letras. As letras do Better Lyrics são lidas do cache público dessa extensão de navegador de código aberto, sem chave de API; a maior parte do que está no cache vem originalmente do Apple Music. As letras do [Unison](https://unison.betterlyrics.org/) vêm da API pública dele, sem chave de API; onde quer que apareçam, o Lyrimuse mostra “Lyrics from Unison” e quem as enviou, e apaga a cópia local quando o Unison retira uma letra. Elas não são enviadas ao ListenBrainz, ao relay da web nem ao Discord.
- **O Lyrimuse é um projeto de código aberto independente.** Não é afiliado, endossado nem ligado a Apple, Tencent (QQ Music), NetEase (NetEase Cloud Music), Kugou, Kuwo, Douyin (Soda Music), KKBOX, Amazon (Amazon Music), China Mobile (Migu Music), Spotify, Kaset, LX Music, Google (YouTube Music, Google Translate), Microsoft, DeepL, Niutrans, Last.fm, ListenBrainz, MusicBrainz, LRCLIB, LyricFind, Deezer, Naver (VIBE), KT (Genie), SyncPower (PetitLyrics), VNG (Zing MP3), Megalobiz, Better Lyrics, Unison, AMLL ou SponsorBlock. Os nomes e as marcas deles pertencem aos respectivos donos e aparecem aqui só para dizer quais players, fontes de letras e serviços estão envolvidos.
- **Isto é tudo o que sai do seu Mac.** Toda solicitação de saída é gravada num log de auditoria local (só o host e a operação, nunca parâmetros ou credenciais), que “Exportar diagnóstico” inclui. Abra um item para ver os detalhes:

<details>
<summary>Busca de letras</summary>

A resolução de letras envia o artista, o título e o álbum da música (mais a duração, para as fontes que a aceitam) às 18 fontes de letras acima; uma fonte que você desativa em “Fontes de letras” deixa de ser consultada em busca de letras, e as letras já em cache continuam sendo usadas. Três das fontes fazem mais do que fornecer letras enquanto estão ativadas, e isso também para quando você as desativa. Ao NetEase é pedida a lista de faixas do álbum da música; quando poucas fontes retornam letra, o artista, o álbum e o título também são usados para buscar o título com que o NetEase registra a música, e se ainda assim nada for encontrado e já houver texto da letra, até dois versos são enviados ao NetEase como termos de busca. Ao QQ Music são pedidos a grafia usual do nome de um artista (só o nome do artista é enviado), o link da página da música no QQ Music e uma capa reserva (artista e título, depois os detalhes da música pelo ID dela no QQ Music); quando o player não informa o artista, só o título é enviado. Ao catálogo do Apple Music são pedidos o título original da música, os artistas creditados e o idioma em que ela é cantada, pelo ISRC da música ou pelo ID da faixa no Apple Music; essas solicitações são anônimas e não precisam de nenhuma conta conectada. O MusicBrainz e a iTunes Search API não são fontes de letras e não têm interruptor. O MusicBrainz é consultado pelo nome do artista: uma vez, em busca de um nome em chinês, para cada artista novo cujo nome não tem caracteres chineses, e em busca das outras grafias registradas do artista quando a busca de letras encontra pouco (a correspondência “Inteligente” do Last.fm faz o mesmo quando não encontra uma entrada oficial da música no catálogo do Last.fm, e nesse caso também envia o artista e o título à iTunes Search API e, se o nome do artista estiver em chinês, japonês ou coreano, à busca do YouTube Music, para encontrar o nome com que o artista é creditado em inglês); com o Last.fm conectado, as Paradas também consultam ali os seus artistas pelo ID do MusicBrainz para obter país/região e links, e os seus álbuns pelo ID do MusicBrainz do artista mais o nome do álbum para obter o link do álbum no Spotify. Encontrado o álbum, a página pública de incorporação dele no Spotify (open.spotify.com) é solicitada por esse ID de álbum do Spotify para obter os links do Spotify das músicas das Paradas, sem login; isso também só acontece com o Last.fm conectado.

</details>

<details>
<summary>Capas, biografias de artistas e dados das músicas</summary>

Em segundo plano, o Lyrimuse também confere as músicas do cache para reconhecer versões e grafias diferentes da mesma música: pelo ISRC com o MusicBrainz, pelo ID da faixa no Apple Music com o catálogo do Apple Music e pelo ID da música no NetEase com o NetEase. Só esses IDs são enviados, e isso continua mesmo com as fontes de letras desativadas. A iTunes Search API recebe o artista, o título e o álbum (ou um ID de faixa ou de álbum do Apple Music, quando conhecido): uma vez por música nova para a capa e o link do Apple Music, para completar o álbum quando o player não o informa e, quando a busca de letras encontra pouco, para conferir os artistas creditados e o título original da música em algumas lojas regionais; a capa do app e a visão geral de quando nada está tocando também enviam artista + título a ela. Com o Kaset ou o Pear Desktop, a capa que eles informam é baixada do servidor de imagens do YouTube Music (googleusercontent.com), e cada ID de vídeo novo que ele toca é enviado uma vez ao YouTube Music para verificar se é um episódio de podcast (esses não são tratados como músicas). Com o Aeri, um ID de vídeo que o Lyrimuse consegue identificar é verificado da mesma forma, e com a conexão Stream Deck dele ativada, o Lyrimuse só se comunica com a porta do próprio Aeri neste Mac. Com a Open API do LX Music ativada, o Lyrimuse só se comunica com a porta do próprio LX Music neste Mac e, quando o sistema não tem capa para a música, baixa uma vez a que o LX Music indicar. As notas de álbum e as biografias de artistas solicitam as páginas públicas do álbum e do artista no Apple Music pelos IDs do Apple Music, sem envolver nenhuma conta Apple; quando a interface está em chinês e o Apple Music não tem biografia do artista nem notas do álbum, o ID da música no NetEase Cloud Music é usado para consultar os artistas creditados e o álbum dela, e então a apresentação desse artista ou álbum no NetEase é obtida pelo ID, também sem login. Com a interface em chinês, as notas de música também solicitam ao QQ Music os detalhes da música pelo ID dela no QQ Music, igualmente sem login. Enquanto o QQ Music está tocando, os mesmos detalhes são solicitados uma vez por música, em qualquer idioma da interface, para distinguir audiolivros e outros programas falados de músicas (as legendas deles continuam aparecendo, mas eles não recebem scrobble nem são mostrados como música). A data de nascimento ou de formação e os gêneros de um artista são solicitados ao catálogo do Apple Music pelo ID do artista, de forma anônima. As apresentações de artista e de álbum do NetEase, as notas de música do QQ Music e essa solicitação ao catálogo do Apple Music não são feitas enquanto a fonte de letras correspondente está desativada; o que já foi obtido continua aparecendo. Quando o Apple Music não tem capa animada para o álbum, o ID do álbum no QQ Music é enviado ao QQ Music para verificar se há uma capa animada; se houver, o endereço do vídeo é solicitado pelo ID do vídeo no QQ Music enquanto a janela da letra está aberta, e o vídeo é baixado do servidor de vídeo do QQ Music (tencentmusic.com), sem login. Se o QQ Music também não tiver, o ID da música no NetEase Cloud Music é enviado ao NetEase para verificar se há uma, com a identidade anônima de convidado que o NetEase dá a visitantes sem conta; o vídeo vem do servidor de vídeo do NetEase (126.net). Enquanto o Kugou está tocando, o artista e o título vão uma vez para a busca web do Kugou para encontrar a página da música, sem login. Enquanto o Kuwo Music toca algo que ele informa sem álbum, o artista e o título vão para a busca do Kuwo, e o ID do álbum encontrado ali é enviado uma vez ao Kuwo para pedir os detalhes desse álbum, para reconhecer conteúdo falado como histórias e audiolivros (eles não recebem scrobble nem são tratados como música), sem login. Enquanto o Bodian Music toca, o ID no Kuwo do álbum da música é enviado ao Kuwo uma vez por álbum com a mesma finalidade, também sem login. O fundo Spotify Canvas da janela da letra só lê o cache que o Spotify mantém no seu Mac e não pede nada ao Spotify; um vídeo encontrado ali é baixado uma vez da CDN do Spotify (canvaz.scdn.co), enviando só o endereço do vídeo. As notas de álbum e as biografias de artistas também podem buscar o álbum no YouTube Music por artista e nome do álbum (músicas tocadas no Kaset ou no YouTube Music na web usam os IDs de álbum e de artista que o player informa) e obter a descrição da Wikipédia nas páginas do álbum e do artista; para músicas tocadas no Soda Music, as páginas públicas de compartilhamento do álbum e do artista são solicitadas pelos IDs que o Soda Music informa. Nenhum dos dois precisa de conta. Com a interface em chinês, para músicas tocadas no Bodian Music e músicas que o LX Music toca a partir do Kuwo, o ID da música no Kuwo é enviado ao Kuwo para consultar os IDs do álbum e do artista, e as apresentações do álbum e do artista são então solicitadas por esses IDs, também sem login. Para músicas tocadas no Kugou Music, o motor pergunta uma vez ao Kugou a qual álbum pertence o arquivo em reprodução; com a interface em chinês, a apresentação do álbum no Kugou é então solicitada por esse ID de álbum, e a do artista pelo ID do artista do álbum, também sem login.

</details>

<details>
<summary>Tradução</summary>

A tradução automática alternativa (desativada por padrão e usada só quando a tradução da Apple no dispositivo não está disponível) envia o **próprio texto da letra**, em partes, primeiro ao endpoint de tradução web do Google, e o que ainda ficar sem tradução ao MyMemory; a solicitação ao MyMemory leva um parâmetro de e-mail gerado aleatoriamente, nunca o seu. O download de um modelo de tradução do Bergamot (o recurso vem desativado) é feito dos servidores da Mozilla, que veem seu endereço IP e os idiomas escolhidos. Essa é a ordem padrão: em “Fontes de tradução” você pode mudá-la e ativar ou desativar cada fonte; com todas as fontes online desativadas, nenhuma letra é enviada para tradução. Microsoft Translator, DeepL e Niutrans estão na mesma lista, desativados por padrão; se você ativar um deles, o texto também vai para esse serviço quando chegar a vez dele, junto com a chave de API que você informou, guardada nas Chaves do macOS. O Google Tradutor, na mesma lista, também aceita sua própria chave de API do Google Cloud Translation: com uma chave informada, quando chega a vez do Google o texto e a chave vão primeiro para a API Cloud Translation (translation.googleapis.com), e para o endpoint de tradução web só se a chave for recusada ou não houver conexão; essa chave também fica guardada nas Chaves. A linha Modelo de IA (também desativada por padrão) envia o texto da letra, e a chave de API se você informou uma, para o endereço compatível com OpenAI que você preencher, como OpenAI, Gemini, Claude, DeepSeek, OpenRouter ou Groq; se apontar para um modelo rodando neste Mac (Ollama, LM Studio), a letra não sai do seu Mac. Essa chave também fica guardada nas Chaves.

</details>

<details>
<summary>Trechos de videoclipes, consultas DNS e atualizações</summary>

Enquanto um videoclipe toca no YouTube Music, os quatro primeiros caracteres do hash SHA-256 do ID do vídeo vão para o SponsorBlock para encontrar os trechos sem música do vídeo, para que a letra fique alinhada com a imagem; com isso, o SponsorBlock não consegue saber qual é o vídeo. Quando o DNS do sistema não consegue resolver o domínio de uma fonte de letras, ele é resolvido por DNS sobre HTTPS via Cloudflare (1.1.1.1) e Google (8.8.8.8). A página “Sobre” pede à API do GitHub o número de estrelas no máximo uma vez a cada seis horas e, se você optar por atualizações beta, a lista de versões no máximo uma vez por hora; as verificações de atualização baixam o appcast e a atualização do GitHub Releases ou do espelho do autor em dl.yudaotor.me (Atualização de software › Origem das atualizações; no Automático, a China continental tenta primeiro o espelho) e não enviam nenhum perfil do sistema. Enquanto o Last.fm estiver conectado com a API Key integrada e essa chave tiver Pro, a página do Last.fm lê um arquivo pequeno do mesmo espelho no máximo uma vez a cada seis horas para mostrar quando o Pro vence; a requisição não leva nada sobre você.

</details>

<details>
<summary>Dados de uso anônimos</summary>

“Compartilhar dados de uso anônimos” vem ativado por padrão (Ajustes › Sobre › Diagnóstico e dados; a tela de boas-vindas na primeira abertura tem a mesma opção). No máximo uma vez por dia, ele envia ao servidor do próprio autor (telemetry.yudaotor.me, um Cloudflare Worker) um ID de instalação aleatório gerado no seu Mac, se o Lyrimuse foi instalado do zero ou atualizado de uma versão anterior, as versões do Lyrimuse e do macOS, o chip, o identificador de modelo do Mac (como `Mac17,3`) e, se a tela integrada tiver notch, o tamanho dele, se a tela aceita toque e a camada, a posição e o tamanho das janelas do sistema perto do notch que ficam acima das janelas normais (só os processos da própria Apple são nomeados), os idiomas da interface e do sistema, a região definida no macOS, quais recursos estão ativados (superfícies de exibição, players selecionados, quais fontes de letras integradas estão desativadas, qual algoritmo de correspondência está escolhido, as opções de tradução e pronúncia, se o Lyrimuse aparece no Dock, abre ao iniciar sessão e recebe atualizações beta, se contas como a do Last.fm estão conectadas, em quais players e navegadores de terceiros você confia (só os bundle IDs), quais players web você pareou, se o Lyrimuse foi instalado pelo Homebrew ou por download direto, em quais formatos a sincronização palavra por palavra é salva (TTML, YRC etc.), os nomes dos ajustes que você mudou em relação ao padrão (sem os valores), qual opção está escolhida nos ajustes de escolha única, como o estilo do ícone da barra de menus, em que faixa estão a largura, a largura expandida e o tamanho da fonte da letra no notch, e quais permissões faltam aos players selecionados), o estado das atualizações (se a verificação automática e o download e a instalação automáticos estão ativados, há quanto tempo uma atualização já baixada está esperando, o resultado da última verificação de atualizações, quais origens a última verificação e o último download usaram e qual está escolhida, se o Lyrimuse roda de uma pasta Aplicativos, de uma imagem de disco, de uma cópia que o macOS moveu para um local temporário ou de outro lugar (nunca o caminho) e há quanto tempo está aberto), quais players tocaram música nos dias anteriores, quantas vezes o app travou (dos primeiros travamentos de cada dia, também quanto tempo durou, quanto tempo depois de abrir o app ou acordar o Mac, o último player usado, quais janelas do Lyrimuse estavam abertas, qual página dos Ajustes estava à mostra e quantas vezes o layout dela foi recalculado durante o travamento, se os Ajustes estavam abertos, o estado térmico e a pressão de memória do sistema, quantas páginas de memória o Lyrimuse teve de ler de volta do disco nesse meio-tempo, quanta memória o Lyrimuse usava naquele momento (como faixa), quanto tempo de CPU a thread principal usou durante o travamento, se ela estava esperando algo ou a sua vez no processador e com que prioridade, com quanto atraso rodou a própria verificação de travamentos do Lyrimuse, se foi um travamento de teste provocado de propósito por um link de depuração, se a tela estava bloqueada ou apagada, há quanto tempo o Mac tinha sido desbloqueado, se o macOS tinha baixado a prioridade do Lyrimuse e a pilha de chamadas da thread principal: nomes de funções do sistema e deslocamentos de código no Lyrimuse, junto com o ID de build do programa em execução; num travamento que não se recuperou, também as pilhas de chamadas de até quatro outras threads, na mesma forma, com os nomes das threads ou filas), quantos desses travamentos aconteceram com a tela bloqueada ou a prioridade baixada, quantas vezes o macOS interrompeu um ciclo de layout sem fim numa janela do Lyrimuse (qual janela, o nome da classe e a etapa de layout) e quantas vezes você abriu a janela da letra, escolheu uma letra manualmente, ajustou a sincronia, compartilhou um cartão de letra, gravou uma letra no arquivo da música ou expandiu a letra no notch (e quantas dessas vezes com o dedo), e quantas das músicas tocadas tiveram letra sincronizada por palavra, por linha ou só texto, eram instrumentais ou ficaram sem letra (e quantas destas porque nenhuma fonte respondeu, porque uma fonte tem a música mas não a letra ou porque nenhuma fonte a tem), de qual fonte de letras veio a letra por palavra, por linha ou só texto, se a letra por palavra e por linha foi lida do seu Mac ou buscada online, e quantas das que tinham letra eram em cada idioma (pela letra); quando o Lyrimuse ou o motor de letras falha, ele também envia um resumo da falha (o tipo de exceção e o sinal, o motivo que o macOS deu para encerrar o processo (sem os caminhos; pode incluir a posição e o tamanho de uma janela), o dia em que aconteceu, os nomes das funções na pilha sem os caminhos, o ID de build do programa que falhou, quais tipos de janelas do Lyrimuse estavam abertas, qual página dos Ajustes estava à mostra, se os Ajustes estavam abertos, e se foi uma falha de teste provocada de propósito por um link de depuração). Junto com a atividade dos dias anteriores, ele também envia, só como faixas (por exemplo, 200–400 MB) e nunca como valores exatos, a memória máxima que o Lyrimuse e o motor de letras usaram em cada dia, a que costumam usar ao longo do dia, quanto tempo de CPU cada um usou por hora em execução e por quanto tempo a janela da letra e a dos Ajustes ficaram visíveis na tela em cada dia. Também envia, por player e só como faixas, o deslocamento de sincronização das letras: quantas músicas mostraram letra sincronizada naquele player e, para o deslocamento final de cada música, se foi ajustado à mão naquele dia, mantido de uma calibração anterior ou definido para uma estação de rádio, se adianta ou atrasa a letra e de que tamanho é (menos de 0,3 s, 0,3–1 s, 1–3 s, 3 s ou mais), além da faixa do deslocamento que os Ajustes aplicam àquele player. Também conta, por dia, o que aconteceu ao gravar letras nos arquivos das músicas, separadamente para “Gravar automaticamente nos arquivos das músicas” e “Gravar no arquivo da música…”: quantas gravações deram certo, quantas substituíram uma letra gravada por outro app e quantas foram puladas ou falharam, com o motivo só como tipo (por exemplo, o arquivo está num armazenamento na nuvem ou o formato não é compatível), mais a extensão do arquivo (como M4P) quando não dá para gravar nesse formato ou nas tags dele, e nunca o nome nem o caminho do arquivo. No dia em que o Lyrimuse é instalado do zero (não depois de uma atualização), ele envia ainda, uma única vez, um resumo desse dia: até onde o guia de configuração chegou e se foi concluído, se um player foi detectado, se uma música tocou, se uma letra foi exibida e se a janela da letra foi aberta, quantas músicas tocaram e quantas delas ficaram sem letra (só como faixas), e se cada permissão pedida pelo guia foi concedida, negada, pedida mas ainda sem resposta ou pulada. Ele nunca envia títulos de músicas, artistas, álbuns, caminhos locais, nomes de contas nem credenciais; o servidor não guarda endereços IP, só o país ou região que a Cloudflare deduz deles. Desative a opção e nada é enviado.

</details>

<details>
<summary>Contas que você conecta: Last.fm, ListenBrainz, Discord</summary>

Fora isso, só os serviços que você mesmo conecta: Last.fm, ListenBrainz, plataformas de notificação push e o relay web opcional (cuja página dos 10 artistas mais ouvidos busca os avatares dos artistas no Deezer). Com “Mostrar no Discord” ativado nos ajustes do Discord, o título, o artista, o álbum, o nome do player, o progresso da reprodução, a URL da capa e os links para a música e o artista (mais a linha que está sendo cantada e os links dos seus botões, se você ativar isso) são passados ao app do Discord no seu Mac, que os mostra no seu perfil; a capa é, quando possível, a que o próprio player fornece, a que já está no seu relay web ou a mesma imagem no NetEase Cloud Music, no QQ Music ou no Apple Music (quando o motor troca para a capa do próprio player, ele baixa uma vez uma miniatura dessa imagem para verificar se correspondem); caso contrário, ela é buscada no iTunes pelo ID da música ou do álbum no Apple Music (ou por artista + título) e, para um vídeo sem mais nada, é usada a URL da miniatura do vídeo no YouTube. Com o Apple Music, a busca pelo ID da música também é feita quando o relay já tem a capa, para obter a página do artista. Depois de conectar, o avatar do Discord mostrado em Ajustes (e, se você usar uma, a decoração de avatar para a pré-visualização) é baixado do servidor de imagens do Discord (cdn.discordapp.com) e, enquanto a página do Discord em Ajustes está aberta, a pré-visualização baixa a capa da URL do seu status para desenhá-la.

</details>

<details>
<summary>Capas mais nítidas quando a do player é pequena</summary>

Quando a capa do próprio player é pequena, o motor baixa miniaturas da capa correspondente no NetEase Cloud Music, no QQ Music ou no Apple Music, da capa que o próprio player guarda (incluindo os servidores de imagens do KKBOX e do Amazon Music, e os servidores de imagens do Kuwo e do Migu por trás das capas do LX Music e do Bodian Music) e das capas que vêm com os resultados das fontes de letras (como os servidores de imagens do Kugou, do Soda Music e do Deezer), para verificar se são a mesma imagem; quando uma URL de capa não informa o tamanho, ele também baixa o início da imagem para ler as dimensões. Só a URL da imagem é enviada.

</details>

<details>
<summary>Letra na web e Saída para OBS</summary>

Com “Letra na web” ou “Saída para OBS” ativados (ambos desativados por padrão), o Lyrimuse serve uma página neste Mac (portas 3939 e 3940, a menos que você as mude); só este Mac consegue abri-la até você ativar “Permitir acesso pela rede local”; depois disso, os dispositivos da sua rede que tiverem o link (ele leva uma chave aleatória) podem ver a letra, a capa e o progresso atuais e, com “Permitir controle remoto” ativado, controlar a reprodução. Ele não envia nada a lugar nenhum por conta própria.

</details>

<details>
<summary>Fontes de letras personalizadas</summary>

Se você adicionou fontes de letras personalizadas e elas estão ativadas (em Labs; não há nenhuma até você adicionar uma), ao buscar letras cada script que você adicionou recebe o título, o artista, o álbum e a duração da música e, quando conhecido, o ISRC dela, além do idioma da interface, do idioma de tradução escolhido e, quando conhecido, do idioma da música; um script só pode enviar solicitações aos hosts que declara, e o que ele envia depende do script. Um script também pode declarar que quer receber IDs das músicas: a linha “IDs das músicas” mostrada antes da adição indica quais ele pede e, depois que você confirma, o Lyrimuse também passa a ele os IDs correspondentes fornecidos pelo player ao buscar a letra da música que está tocando ou das que vêm depois dela. São dez tipos: o ID da faixa no catálogo do Apple Music, o ID da faixa no Spotify, o ID do vídeo no YouTube, o ASIN do Amazon Music e o ID da música no NetEase, no QQ Music, no Soda Music, no Kugou, no Kuwo e no KKBOX. O script recebe apenas os que declarou e que o Lyrimuse conhece naquele momento; eles vêm do player e dos dados que ele guarda no seu Mac, e o Lyrimuse não faz nenhuma solicitação para descobri-los. Pelo tipo de ID recebido, o script também fica sabendo em qual serviço a música está tocando. Um ISRC pode indicar o mesmo, porque o Lyrimuse só o obtém do player com o Spotify e o Amazon Music. Um script também pode declarar que quer receber os IDs encontrados por outras fontes de letras, indicados na linha “IDs de outras fontes”: depois que você confirma, nessas mesmas buscas ele recebe também os IDs da música no NetEase e no QQ Music que as fontes de letras integradas NetEase e QQ Music encontraram para a música durante essa busca. Não há nenhum quando essa fonte está desativada ou não encontrou a música, e o Lyrimuse não faz nenhuma solicitação extra para obtê-los. As demais buscas (novas tentativas com outra grafia do artista ou do título, buscas em segundo plano, busca manual e o botão “Testar”) continuam enviando apenas as informações da música indicadas acima; se preferir não compartilhar esses IDs, não adicione um script que os declare, ou desative ou remova a fonte. Um script pode pedir que a letra das músicas que já usam as letras dele seja buscada de novo, por exemplo quando ele passa a fornecer mais conteúdo: na próxima vez que uma dessas músicas tocar, o Lyrimuse pede a letra a ele novamente, enviando as informações da música indicadas acima e o resultado de busca que o script tinha retornado para ela. As letras retornadas por um script podem vir acompanhadas do endereço de uma capa em um dos hosts que ele declara. O Lyrimuse baixa a imagem desse endereço quando não encontrou nenhuma capa em outro lugar e usa essa, e quando a capa fornecida pelo player é pequena, para verificar se a do script é uma cópia mais nítida da mesma imagem; se for, essa cópia é usada. O Gerenciador de letras também a baixa para mostrar a capa ao lado dos resultados do script, por exemplo ao buscar letras. Todos esses downloads vão só para os hosts que o script declara, e nenhum é feito enquanto a fonte está desativada. O endereço em si nunca é enviado ao ListenBrainz nem ao Discord, e o relay web mostra uma cópia que o motor baixou e enviou para o seu relay. Um script pode declarar ajustes, que você preenche no painel de detalhes da fonte de letras: os valores de texto ficam salvos sem criptografia neste Mac e o script pode lê-los; as credenciais ficam salvas nas suas chaves de início de sessão, um item por fonte de letras, apagado quando você remove a fonte, e o Lyrimuse não entrega os valores delas ao script: apenas os coloca, onde o script pede, nos cabeçalhos das solicitações destinadas aos hosts que ele declarou. Um script também pode declarar que lê uma pasta: depois que você escolhe uma, o script pode ler os nomes (incluindo os das subpastas), tamanhos, datas de modificação e conteúdo dos arquivos .lrc, .ttml e .txt dessa pasta e das subpastas até dois níveis abaixo, e pode enviá-los aos hosts que declara; a localização da pasta e os outros arquivos que ela contém não são entregues a ele. Quando você adiciona uma fonte com “Colar URL…”, o Lyrimuse baixa o script da URL https que você informou; para buscar atualizações, ele o baixa mais uma vez da URL de atualização indicada pelo script (ou, se ele não indicar nenhuma, da URL de onde foi adicionado): quando você clica em “Buscar atualizações” ou “Atualizar…” e, enquanto “Buscar atualizações automaticamente” está ativado (é o padrão), no máximo uma vez por dia para cada fonte de letras ativada ou desativada automaticamente. Essas solicitações levam apenas o número da versão do Lyrimuse: nada de cookies, conta, informações da música ou do dispositivo, nem a versão do script instalado. Os dados de uso anônimos não incluem nomes, endereços nem hosts dos seus scripts, e as letras vindas deles são contadas sob um único rótulo.

</details>

## Estrutura do projeto

Este repositório é o app:

- [`lyrimuse/`](lyrimuse) — o app em si (Swift, SwiftUI + AppKit)
- [`lyrimuse-engine/`](lyrimuse-engine) — o motor em segundo plano que resolve letras/capas e as entrega ao app (Go); compilado e incluído no app automaticamente

<details>
<summary>A página web opcional: dois repositórios irmãos</summary>

A experiência web opcional fica em dois repositórios irmãos, então você pode fazer fork de qualquer um deles sem mexer no app:

| Repositório | Função |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | A própria página web “reproduzindo agora” para compartilhar, mais um modelo pronto para fork |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | O relay Cloudflare Worker + o selo ao vivo para README por trás dela, com um guia de configuração completo a partir do zero |

```
this repo (app + engine)  ──push──▶  nowplaying-workers (relay)  ◀──read──  nowplaying (web page)
```

</details>

## Créditos

Obrigado ao [LyricsX](https://github.com/ddddxxx/LyricsX), que mostrou o que a letra na área de trabalho do Mac podia ser.

<details>
<summary>Projetos de código aberto e dados da comunidade em que o Lyrimuse se baseia</summary>

- [media-control](https://github.com/ungive/media-control) e [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter): leitura do que está tocando no macOS
- [Sparkle](https://github.com/sparkle-project/Sparkle): atualizações no app
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts): atalhos globais
- [OpenCC](https://github.com/BYVoid/OpenCC): conversão entre chinês simplificado e tradicional
- [rime-cantonese](https://github.com/rime/rime-cantonese): Jyutping cantonês
- [taibun](https://github.com/andreihar/taibun) e [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase): Tâi-lô do min nan
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db): letras palavra por palavra feitas pela comunidade
- [LRCLIB](https://lrclib.net): banco de dados aberto de letras sincronizadas
- [Better Lyrics](https://better-lyrics.boidu.dev/): cache público de letras de uma extensão de navegador de código aberto
- [Unison](https://unison.betterlyrics.org/): banco de letras aberto criado pela comunidade; os dados são usados sob a Unison Community License 1.0
- [SponsorBlock](https://sponsor.ajay.app): trechos sem música em videoclipes

</details>

Os textos das licenças estão em [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).
