# Guia do usuário

[Índice da documentação (inglês)](../../README.md) · [Visão geral do projeto](README.md)

🇺🇸 [English](../../USER-GUIDE.md) · 🇨🇳 [简体中文](../zh-CN/USER-GUIDE.md) · 🇭🇰 [繁體中文](../zh-Hant/USER-GUIDE.md) · 🇯🇵 [日本語](../ja/USER-GUIDE.md) · 🇰🇷 [한국어](../ko/USER-GUIDE.md) · 🇩🇪 [Deutsch](../de/USER-GUIDE.md) · 🇫🇷 [Français](../fr/USER-GUIDE.md) · 🇪🇸 [Español](../es/USER-GUIDE.md) · 🇧🇷 [Português](USER-GUIDE.md)

> Esta página é uma tradução de [USER-GUIDE.md](../../USER-GUIDE.md), no estado do commit
> [`68169b9`](https://github.com/noah-qin/Corta/blob/68169b98164d5780f2959377a810eaf1be55e524/docs/USER-GUIDE.md).
> Se a versão em inglês mudou desde então, ou se as duas divergirem, vale a versão em inglês.
> Os nomes da interface seguem a interface em português do Corta; chaves de configuração, comandos e código ficam no original.
> As mudanças de colagem, links e trabalho remoto foram atualizadas conforme este commit em inglês: [`6e5f7d5`](https://github.com/noah-qin/Corta/blob/6e5f7d5/docs/USER-GUIDE.md).
> [Espaços de trabalho · English](../../USER-GUIDE.md#workspaces)
> As orientações sobre conexão SFTP, compartilhamento, retomada de transferências e restauração do layout anterior das janelas seguem a versão em inglês `1ed577c6`.
> Idioma do app · [English `17080fe7`](https://github.com/noah-qin/Corta/blob/17080fe79d85305012bd485831c950ef475c54a0/docs/USER-GUIDE.md#language)
> V2 · [English `1a04fd08`](https://github.com/noah-qin/Corta/blob/1a04fd08358ca0f4c9b386a30958766b843e99c0/docs/USER-GUIDE.md)

Tudo o que o Corta faz e como chegar lá. Cada seção diz onde o recurso fica — um menu, um atalho, um ajuste — e aponta
para a referência com os detalhes. Os atalhos são os padrões, e todos, exceto Buscar próxima e Buscar anterior, podem ser
alterados ([Atalhos de teclado](#keyboard-shortcuts)).

- [Instalar e atualizar](#install-and-update)
- [Vindo de outro terminal](#coming-from-another-terminal)
- [Janelas, abas e painéis](#windows-tabs-and-panes)
  - [Salto rápido e árvores de trabalho do Git](#quick-jump-and-git-worktrees)
- [Espaços de trabalho](#workspaces)
- [Simuladores móveis](#mobile-simulators)
- [Texto, fontes e temas](#text-fonts-and-themes)
- [Sessões privadas e compartilhamento](#private-sessions-and-sharing)
- [Personalizar o terminal](#personalizing-the-terminal)
- [Quando uma sessão termina](#when-a-session-ends)
- [Histórico, busca e seleção](#scrollback-search-and-selection)
  - [Inspecionar uma falha](#inspect-a-failed-command)
  - [Modo de cópia pelo teclado](#keyboard-copy-mode)
  - [Reutilizar um argumento recente](#reuse-a-recent-argument)
- [Links e referências a arquivos](#links-and-file-references)
- [Integração com o shell](#shell-integration)
- [O diretório de trabalho](#the-working-directory)
- [Sugestões de pastas (zsh)](#directory-suggestions-zsh)
- [Sugestões do histórico (zsh)](#history-suggestions-zsh)
- [Trabalho remoto: SSH e SFTP](#remote-work-ssh-and-sftp)
  - [Marcar servidores de produção e homologação](#mark-a-production-or-staging-server)
- [Imagens no terminal](#images-in-the-terminal)
- [Criar um dispositivo e buscar apps](#simulators)
- [A paleta de comandos](#the-command-palette)
- [Integração com o macOS](#macos-integration)
- [Velocidade e bateria](#speed-and-battery)
- [Ajustes e arquivo de configuração](#settings-and-the-config-file)
- [Atalhos de teclado](#keyboard-shortcuts)
- [Quando algo dá errado](#when-something-goes-wrong)
- [Estado de agentes de código e notificações de programas](#coding-agent-state-and-program-notifications)
- [Programas que usam extensões OSC](#programs-using-osc-extensions)

<a id="install-and-update"></a>

## Instalar e atualizar

Antes de testar a V2, encerre o Corta e faça backup de `~/.config/corta/config` e `~/Library/Application Support/Corta/`, incluindo edições ainda não enviadas. Atalhos personalizados têm prioridade sobre novos padrões. O valor `copy-on-select-local-only = false` salvo é preservado.

Para [restaurar a disposição das janelas da v1.9.2](#restore-a-v192-layout), preserve os dois arquivos antes de desinstalar o Corta.

O Corta precisa de **macOS 26.0 ou posterior**, **Apple silicon** e uma **GPU compatível com Metal 4**. Uma máquina virtual
com GPU paravirtualizada não consegue desenhar o terminal. Baixe o `.dmg` e o arquivo `.sha256` dele em
[GitHub Releases](https://github.com/noah-qin/Corta/releases/latest), mantenha os dois na mesma pasta e verifique ali a
soma de verificação antes de abrir a imagem (substitua `x.y.z` pela versão baixada):

```sh
shasum -a 256 -c Corta-x.y.z.dmg.sha256
open Corta-x.y.z.dmg
```

Arraste o Corta para Aplicativos e depois ejete a imagem. As versões a partir da 1.1.9 são imagens de disco; a 1.1.8 e
anteriores mantêm os ZIPs originais.

As versões oficiais são assinadas com Developer ID e notarizadas. Se o macOS rejeitar um download, siga a
[Solução de problemas](TROUBLESHOOTING.md#installing). Se for aberto de qualquer outro lugar, o Corta se oferece para
se mover para `/Applications` (`suggest-applications-folder`).

**Atualizações.** **Corta ▸ Verificar atualizações…** verifica na hora; uma verificação em segundo plano roda uma vez por
dia, a menos que `update-auto-check = false`. Uma atualização só é instalada quando você decide.

<a id="coming-from-another-terminal"></a>

## Vindo de outro terminal

Em **Ajustes ▸ Geral ▸ Arquivo de configuração**, escolha um perfil, uma paleta ou um arquivo de preferências
do iTerm2 ou uma configuração do Ghostty. Confira as alterações, os conflitos e os itens ignorados na prévia.
Após a confirmação, o Corta grava apenas os ajustes compatíveis em `~/.config/corta/config`. Os comandos
do arquivo de origem nunca são executados. Para desfazer a última importação, abra a paleta de comandos
(⇧⌘P) antes de editar a configuração ou sair do Corta.

**Corta ▸ Importar ajustes do terminal…** também aceita arquivos de até 1 MiB. Se houver vários perfis do iTerm2, escolha um. O Corta ignora inclusões e variáveis de ambiente. **Corta ▸ Desfazer importação dos ajustes do terminal** recupera o único backup mantido na memória.

Você também pode editar esse arquivo diretamente. A tabela indica a chave do Corta para cada recurso comum.
Consulte [Configuration](../../CONFIGURATION.md) (em inglês) para saber os valores e quando entram em vigor.

| Se você dependia de… | No Corta |
| :--- | :--- |
| ⌥ como Meta / Alt (*Left Option key: Esc+* do iTerm2, `macos-option-as-alt` do Ghostty) | `option-as-meta = true`. Desativado por padrão, para que ⌥ digite `é`, `ø` e `–` como o macOS faz. |
| Copiar ao selecionar | `copy-on-select = true` · [`copy-on-select-local-only = true`](#private-sessions-and-sharing) |
| Programas que copiam para a área de transferência via `ssh` ou de dentro do `tmux` (OSC 52) | `allow-clipboard-write = true`. Desativado por padrão; ler a área de transferência não é possível em nenhum ajuste. |
| Ser perguntado antes de fechar uma janela ocupada | `confirm-close`, ativado por padrão. |
| Janelas que reabrem onde você as deixou | `restore-windows`, ativado por padrão. Layouts, abas e diretórios de trabalho voltam; processos e texto do terminal, não. |
| Seu próprio esquema de cores | Um tema definido no arquivo (`theme.<name>.*`), ou **Visualização ▸ Editor de temas…**. [Criar e editar temas](#creating-and-editing-themes). |
| Suas próprias teclas de atalho | `bind.<command> = <shortcut>`. Os nomes dos comandos estão em [Atalhos de teclado](#keyboard-shortcuts). |
| Uma fonte à sua escolha | **Ajustes ▸ Aparência ▸ Fonte**, ou `font-family`. Só são oferecidas famílias monoespaçadas que o Corta consegue posicionar na grade. |
| Ligaduras, transparência ou ajustes por perfil | Não disponíveis; [não são oferecidos](../../CONFIGURATION.md#6-what-is-deliberately-not-configurable), e cada um exige antes uma decisão. As predefinições cobrem um shell, um diretório e um ambiente ([Presets](../../CONFIGURATION.md#4a-presets)). |
| Modo de controle `tmux -CC` | Não compatível (D09). O `tmux` comum roda dentro do Corta como qualquer programa. |

**Integração com o shell.** Sessões locais padrão do zsh carregam os hooks do Corta sem mexer nos seus arquivos de
inicialização. Se o seu `~/.zshrc`, `~/.bashrc` ou `config.fish` ainda carrega a integração de outro terminal — a do
iTerm2, do WezTerm, do Visual Studio Code —, **Ajustes ▸ Terminal ▸ Integração com o shell** avisa que pode haver
conflito; as duas podem emitir marcas de prompt. Veja [Integração com o shell](#shell-integration).

**`TERM`.** O Corta se anuncia como `xterm-256color` (D08). Um host remoto que já funciona com o iTerm2 ou o Terminal.app
não precisa de nada novo; um configurado para `xterm-ghostty` ou `xterm-kitty` recebe o valor comum no lugar.

Comportamentos que diferem em detalhes menores — copiar, fechar, insígnias remotas — estão
reunidos em
[Solução de problemas → Comportamentos diferentes de outros terminais](TROUBLESHOOTING.md#behaviour-that-differs-from-other-terminals).

<a id="windows-tabs-and-panes"></a>

## Janelas, abas e painéis

As abas ficam na fileira da barra de título, ao lado dos botões de fechar, minimizar e zoom da janela. Cada uma mostra o
programa que o painel em foco executa — um bloco escuro de prompt para um shell, as cores do próprio programa nos demais
casos — e depois o nome e o diretório, alinhados à esquerda. Um programa só mostra seu ícone quando assume o terminal
— um REPL, um editor, um agente, um `ssh` conectado; um comando que só executa e imprime, como `java -version` ou
`git status`, mantém o bloco de prompt. Uma aba com painéis divididos empilha os ícones dos outros
painéis atrás do da frente, levemente girados; clicar em um painel traz o programa dele para a frente. Passe o ponteiro
sobre uma aba para ver o botão de fechar, arraste-a para reordenar, clique duas vezes para renomear e use o clique direito
para Nova aba, Renomear aba…, Fechar aba e Fechar outras abas. Quando há mais abas do que cabem, a fileira rola para o
lado — deslize sobre ela ou gire a roda do mouse em cima — e acompanha a aba que você seleciona.

![Abas na fileira da barra de título com seus ícones de programa](../../brand/native-tab-icon.png)

| Para… | Use |
| --- | --- |
| Abrir uma janela / uma aba | ⌘N / ⌘T |
| Nova janela privada | ⇧⌘N |
| Acesso rápido… | ⇧⌘J |
| Aba anterior / próxima | ⇧⌘[ / ⇧⌘], ou ⇧⌃Tab / ⌃Tab |
| Mostrar a aba 1–8 / a última | ⌘1–⌘8 / ⌘9 |
| Renomear a aba atual | Clique duas vezes no título da aba, ou clique com o botão direito ▸ Renomear aba… |
| Dividir o painel à direita / para baixo | ⌘D / ⇧⌘D |
| Mover o foco entre painéis | ⌥⌘ + tecla de seta |
| Redimensionar o painel em foco | ⌃⌘ + tecla de seta |
| Encher a janela com um painel, e voltar | ⇧⌘↩ (Ampliar painel) |
| Deixar todos os painéis do mesmo tamanho | Equalizar painéis (paleta de comandos) |
| Fechar o painel, a aba ou a janela | ⌘W |
| Trazer de volta o painel que você acabou de fechar | ⇧⌘T |

- Renomeie uma aba direto no título: clique duas vezes, ou escolha Renomear aba… no menu de contexto dela. Return salva,
  Esc cancela, e um nome vazio restaura o título automático. Nomes personalizados sobrevivem à saída do shell e à
  restauração de sessões. Os menus de contexto da aba e do terminal também oferecem Nova aba, e o botão **+** da barra de
  ferramentas também abre uma; a fileira de abas não tem **+** próprio.
- **Abas entre janelas.** Arraste uma aba para baixo, para fora da fileira, e solte para dar a ela uma janela própria,
  ou sobre a fileira de outra janela para levá-la até lá; os painéis continuam rodando. **Janela ▸ Mover aba para nova
  janela** e o menu da aba fazem o primeiro, **Janela ▸ Juntar todas as janelas** reúne todas as abas na janela da
  frente. Uma aba levada à ponta de uma fileira que rola leva a fileira junto.
- **Ampliar painel** é temporário: nada é fechado e nenhum processo é perturbado.
- **Reabrir painel fechado** restaura o lugar, o tamanho e o diretório de trabalho do painel — não o programa que rodava nele.
- Fechar um painel com um comando ainda em execução pergunta antes (`confirm-close`).
- **Restaurar janelas.** Encerre e abra de novo, e cada janela volta com suas abas, divisões, posições dos divisores e o
  diretório de trabalho de cada painel (`restore-windows`, ativado por padrão). Cada painel inicia um processo novo; texto
  do terminal e tarefas em execução não são restaurados.
- **Predefinições.** Uma predefinição é um shell, um diretório e um ambiente com nome, definidos no arquivo de
  configuração. **Shell ▸ Novo painel com predefinição** abre uma; segure ⌥ para abri-la numa janela própria
  ([Presets](../../CONFIGURATION.md#4a-presets)).
- Janelas novas abrem com `columns` × `rows` células (120 × 30 por padrão).

Para chamar o terminal de outro app, registre em **Ajustes ▸ Teclado e mouse ▸ Atalho global do terminal** uma combinação com ⌘ ou ⌃, ou use ⌥Espaço (`recall-hotkey = alt+space`). O recurso vem desativado. Se o Corta estiver rodando, ele traz a janela normal mais recente, mesmo minimizada. Ignora janelas privadas ou com diálogos abertos. Sem destino, nada se abre. Pressione de novo na mesma janela para voltar ao app anterior se ainda estiver rodando.

<a id="quick-jump-and-git-worktrees"></a>

### Salto rápido e árvores de trabalho do Git

Pressione ⇧⌘J ou escolha **Janela ▸ Acesso rápido…**. Digite projeto, branch, programa, diretório ou host SSH. Selecione com ↑↓ e pressione Return para executar a ação à direita, como focar um painel, localizar uma falha, abrir um espaço salvo ou iniciar um shell na pasta. Esc fecha a lista.

**Árvores de trabalho Git** restringe a lista às cópias de trabalho detectadas nos diretórios locais confirmados dos painéis ativos. Com HEAD destacado, aparece o ID curto do commit. O Corta lê metadados sem executar o Git. As pastas recentes exigem o histórico de diretórios ativo.

![Árvores de trabalho do Git main e fix/login no salto rápido](../../brand/quick-jump.png)

<a id="workspaces"></a>

## Espaços de trabalho

Organize as abas e os painéis de um projeto em uma janela e escolha **Arquivo ▸ Salvar janela atual como espaço de trabalho…**.
Use um nome que tenha pelo menos um caractere visível. A verificação de nomes repetidos
ignora a diferença entre maiúsculas e minúsculas. Confira no diagrama numerado a pasta
inicial ou a ação manual de cada painel. O Corta também lembra os nomes personalizados
das abas, as proporções das divisões, o tamanho da janela, a aba selecionada e o painel
que recebe o foco em cada aba. Você pode manter janelas comuns abertas ao mesmo tempo.

<a id="switch-projects"></a>

### Alternar entre projetos

Pressione **⌥⌘P** ou escolha **Janela ▸ Espaços de trabalho**. O menu funciona mesmo com todas as janelas de terminal
fechadas. Por padrão, o botão de espaços de trabalho fica ao lado de “Conectar”.
Se a janela for estreita, deixe o cursor sobre o botão para ler o nome completo.

![Dois espaços de trabalho abertos e três fechados na lista](../../brand/workspace-switcher.png)

- **Abertos** mostra primeiro as janelas usadas por último e deixa a janela atual no fim.
  Ao voltar, você encontra as mesmas tarefas em execução, aba, foco, rascunho, seleção e posição de rolagem.
  **⌥⌘B** volta ao espaço anterior. Use o atalho de novo para alternar entre dois projetos.
  Em uma janela comum, o atalho volta ao último espaço usado.
- **Fechados** lista os layouts por nome. A abertura inicia novos shells locais. Se ainda for preciso
  confirmar o fechamento de uma janela, você volta à pergunta.
- Digite o nome ou parte de um caminho salvo. As pastas superiores ajudam a distinguir pastas com o
  mesmo nome. `+3` indica mais três pastas iniciais. Use ↑ e ↓ para navegar e Return para escolher.
  Se todos os espaços estiverem fechados e a busca estiver vazia, escolha primeiro um layout.
  A paleta de comandos (**⇧⌘P**) também permite buscar espaços de trabalho.
- Esc cancela primeiro a composição de texto em andamento, depois limpa a busca e, por fim, fecha
  a lista. Um clique fora da lista também a fecha. Esse clique não é enviado ao terminal.

A paleta de comandos mostra a localização de cada agente, por exemplo **Dev › Build › Painel 2**.
Em janelas comuns, a indicação começa pela aba. **⌥⌘J** percorre os painéis que aguardam sua resposta
na ordem em que entraram na fila.

<a id="update-or-reopen-a-layout"></a>

### Salvamento em tempo real e reabertura

Os espaços de trabalho abertos são salvos automaticamente conforme você trabalha (após uma breve pausa e imediatamente ao fechar a janela ou sair).
Abas adicionadas ou fechadas, divisões, proporções, tamanho da janela, títulos personalizados, aba selecionada, painel em foco e diretórios locais confirmados (`cd`) são mantidos sem atualização manual.

Se o último salvamento falhar ou demorar demais, você pode cancelar a saída e tentar de novo. Se sair, poderá perder as alterações mais recentes.

- **⌘W** fecha o painel ou a aba atual e o remove do espaço. Fechar o último painel fecha a janela mantendo-o.
- **⇧⌘W** ou o botão de fechar fecha todo o espaço com todas as abas abertas, pronto para reabrir em **⌥⌘P**.
- Conexões remotas e predefinições continuam manuais; cartões offline, o uso único da pasta de início e um `ssh` digitado manualmente preservam a configuração salva.
- Para manter uma cópia independente e associar a janela a um novo espaço, escolha **Arquivo ▸ Salvar layout atual como…**.

Antes de reabrir o espaço, o Corta verifica se todas as abas cabem na tela. Se faltar espaço, confira o
número, o nome e as dimensões mínimas das abas afetadas. Diminua a fonte ou tente de novo em uma
tela maior. Se uma pasta estiver indisponível, tente de novo no painel, escolha outra pasta ou use a
pasta de início só desta vez. Conexões e predefinições aguardam sua escolha. Uma pasta alternativa
abre um shell local. No cartão, use **Tab** e **⇧Tab** para selecionar a ação e Return para confirmar.
Essas decisões valem só para a sessão atual. Os painéis que aguardam uma escolha continuam assim
quando a janela é restaurada.

<a id="reuse-a-layout-in-another-folder"></a>

### Reutilizar um layout em outra pasta

No menu **…** do espaço de trabalho, escolha **Reutilizar layout em outra pasta…**. Selecione a pasta de origem
e uma pasta de destino que já exista. Clique em **Pré-visualizar alterações** para conferir a pasta
inicial de cada painel. A prévia usa o último layout salvo.

**Abrir temporariamente** abre uma janela comum. **Salvar como novo espaço de trabalho** cria uma cópia independente.
Se você moveu o projeto, escolha **Alterar caminhos do espaço de trabalho…** e confirme com **Atualizar diretórios iniciais**.
Ao mover uma pasta do espaço de trabalho, confira o caminho sugerido antes de confirmar.

Confira os links e os caminhos que saem da pasta do projeto. Se uma pasta de destino
não existir, escolha outra ou use **Deixar pendente**. Um painel local pendente oferece só
a escolha de pasta: não inicia na pasta pessoal e não guarda o destino não confirmado.
O Corta não move arquivos.

<a id="move-tabs-and-manage-saved-layouts"></a>

### Mover abas e gerenciar layouts

Arraste uma das abas para fora de uma janela com várias abas para criar uma janela comum. Se for a
única aba, arrastá-la para um espaço vazio move a janela inteira. Ao soltar a aba em outra janela,
as tarefas continuam em execução. Os dois espaços salvam as alterações automaticamente. Quando a última aba sai,
a janela de origem fecha e mantém o último layout salvo.

**Janela ▸ Juntar todas as janelas** mantém a aba selecionada e pula janelas com caixas de diálogo anexadas.
Se houver espaços de trabalho, confira a janela de destino e os espaços que serão fechados.
Com os dois tipos de janela abertos, você pode escolher **Combinar apenas janelas comuns** em uma janela comum.
O espaço de destino salva as abas recebidas automaticamente. Os espaços fechados mantêm os próprios layouts.

No menu **…** da linha ou em **Janela ▸ Espaços de trabalho ▸ Gerenciar espaços de trabalho…**, você pode ver o layout e os caminhos completos (⌘I),
renomear o espaço (⌘R) ou removê-lo (⌘Delete). Em **Ajustes ▸ Privacidade e Segurança ▸ Dados locais**, confira o total e a lista antes de
apagar todos os espaços. As janelas abertas continuam como janelas comuns. Os arquivos do projeto,
a restauração de janelas, o histórico e as cópias de edição remota são preservados.
Nomes e caminhos locais confirmados ficam em texto simples em `workspaces.json`.

**Layout das janelas antes da atualização.** Antes de substituir pela primeira vez um arquivo `state.json`
que consiga ler no formato antigo, o Corta salva uma cópia em `state.pre-v2.json`. Se já houver uma cópia
com conteúdo diferente, o Corta mantém os dois arquivos intactos.

Ao limpar todos os espaços de trabalho, você remove apenas os layouts salvos e os marcadores das pastas
correspondentes (`workspace-folders.plist`). Se você desativar `restore-windows`, o Corta apagará o
`state.json` atual e o marcador `restore-in-progress` na próxima vez que salvar o layout das janelas ou
quando você encerrar o app. Nenhuma dessas ações apaga `state.pre-v2.json`, `state.failed-restore.json`
ou `state.unread.json`. Essas cópias de recuperação podem conter caminhos confidenciais e não expiram.

<a id="restore-a-v192-layout"></a>

**Voltar manualmente para a v1.9.2.** Essa versão ignora janelas salvas nos formatos 3 e 4.
Encerre o Corta e abra `~/Library/Application Support/Corta/`. Só prossiga se encontrar `state.pre-v2.json`.
Faça backups separados dele e do `state.json` atual. Mova o `state.json` atual para outra pasta e copie
`state.pre-v2.json` para a pasta original com o nome `state.json`. Abra a v1.9.2 com `restore-windows`
ativado. Só é possível restaurar o layout anterior das janelas. Esse procedimento não converte os espaços
de trabalho da V2 nem recupera os processos que estavam em execução.

<a id="mobile-simulators"></a>
## Simuladores móveis

[Criar um dispositivo e buscar apps](#simulators) · [Permissões do simulador](#simulator-cli-permissions)

Clique no telefone na barra de ferramentas e escolha um dispositivo ou “Novo Simulador”. O iOS requer um ambiente de execução compatível do Xcode. Para Android, instale o SDK, o emulador e uma imagem do sistema. Com uma versão compatível do Xcode, a moldura do iPhone Duo mostra os controles da Apple para girar, dobrar, abrir parcialmente e desdobrar o aparelho. Sem a moldura, use “Desdobrar” ou “Dobrar”. Pare a gravação antes de trocar de tela e inicie outra em seguida.

Os quatro botões do Duo têm a mesma largura e os ícones ficam na posição vertical. Passe o cursor sobre o nome do dispositivo para ver o estado. A cor laranja indica que o dispositivo está iniciando ou aguardando a primeira imagem. Com zoom de 1×, deslize rapidamente para baixo na gaveta de apps para fechá-la nos launchers Pixel e Launcher3 compatíveis. Fora do modo de economia de energia, a prévia usa mais pixels para deixar letras pequenas mais nítidas.

Nas versões compatíveis, a prévia amplia o aparelho fechado sem alterar a resolução das capturas. No iOS 27.3, a tela pode ficar preta durante a troca de painel ou mostrar o conteúdo de cabeça para baixo ao fechar o aparelho na horizontal. Espere o texto ficar legível antes de tocar na tela ou fazer uma captura. Ao fechar o dispositivo após duas rotações, o conteúdo pode ficar de lado.

Depois de girar ou dobrar o dispositivo, use `find` para consultar a nova posição do controle. As coordenadas de toques e gestos de deslizar na CLI partem do canto superior esquerdo da tela visível.

Ao ocultar a barra lateral, o dispositivo continua em execução. **Desligar** interrompe o dispositivo para todas as janelas e apps. Conclua a exportação das gravações antes de reiniciar o dispositivo, apagar os dados ou excluir o dispositivo. Se a seleção mudar antes da confirmação, atualize a lista e confira o destino novamente. O Corta preserva as imagens de disco do Android se não conseguir confirmar o desligamento ou verificar se o índice, o diretório e o ID do dispositivo correspondem entre si. Use o Android Studio para gerenciar os AVDs salvos em locais personalizados.

Por padrão, o Android solicita 2 GiB de RAM para o sistema convidado e mantém a resolução e a taxa de atualização. Para usar scripts e agentes de IA, ative `simulator-cli`, desativado por padrão, e abra um novo painel.

Se `corta sim capabilities` incluir `pinch`, use `corta sim pinch out` para ampliar o conteúdo no app do iOS e `corta sim pinch in` para reduzi-lo. O gesto no trackpad ajusta a prévia.

No Android com sensor de dobradiça, escolha a posição ou o ângulo nas opções de exibição. Girar mantém o bloqueio de rotação. Arraste com Option para simular dois dedos.

Para ampliar, clique duas vezes segurando Command ou afaste dois dedos no trackpad. Clique no nível de zoom no topo para ajustar a imagem. A prévia do Android solicita mais pixels até a resolução da tela ativa. As capturas mantêm a resolução do dispositivo.

Consulte `corta sim status --json` no mesmo painel e use `--expect-udid` + `--selection-epoch` para detectar mudanças de seleção. Se receber `DEVICE_CHANGED`, confira novamente o destino. Para definir ângulos intermediários no Duo com `corta sim hinge`, use o [executor de testes](../../../scripts/simulator-runner/README.md) opcional para iOS 27.3 ou posterior.

[Configuração e comandos](../../CONFIGURATION.md#simulator-testing) · [Medições](../../PERFORMANCE.md#android-emulator-measurements)

<a id="text-fonts-and-themes"></a>

## Texto, fontes e temas

- **Fonte.** Ajustes ▸ Aparência ▸ Fonte lista a monoespaçada do sistema (padrão) e toda família monoespaçada instalada
  que o Corta consegue posicionar na grade, em dois grupos: Fontes da Apple (incluídas no macOS, ou as fontes sob demanda
  da Apple depois de baixadas no Catálogo de Fontes) e Instaladas por você. A linha sob o menu diz de onde vem a fonte
  escolhida e se ela traz caracteres CJK próprios — uma família assim desenha também letras e símbolos no seu desenho CJK,
  um `~` elevado, por exemplo. `font-family` no arquivo de configuração é o mesmo ajuste. `font-size` é 13 pt por padrão,
  de 10 a 24 pt em pontos inteiros. A página mostra uma pré-visualização da fonte, das cores e do cursor.
- **Peso e espaçamento entre linhas.** O peso é Leve, Regular (padrão) ou Média; uma fonte sem esse peso usa a regular, e o
  texto em negrito é sempre o negrito próprio da fonte. O espaçamento entre linhas vai de 1,0 a 1,4 vez o tamanho da fonte,
  1,18 por padrão; uma fonte que precisa de uma linha mais alta a mantém, então nada é cortado. Todo caractere de todo
  idioma compartilha um mesmo tamanho de célula e uma mesma linha de base.
- **Caracteres que faltam na fonte.** Chinês, japonês e coreano vêm das fontes do próprio macOS: os ideogramas han de
  PingFang SC, PingFang TC, Hiragino Sans ou Apple SD Gothic Neo conforme o idioma do sistema, o kana de Hiragino Sans e o
  hangul de Apple SD Gothic Neo, seja qual for o idioma. Para desenhá-los numa fonte sua — Menlo para as letras e
  Sarasa Gothic ou LXGW WenKai para o chinês, por exemplo —, escolha-a em **Fonte CJK** (`font-family-cjk`). Toda fonte
  instalada com caracteres chineses, japoneses ou coreanos aparece, monoespaçada ou não: ela só desenha esses caracteres,
  centralizados nas duas células, e a fonte principal mantém o tamanho da célula. Os emoji vêm do Apple Color Emoji — ou,
  com Emoji em Monocromático quando possível, como glifo de texto quando o Apple Symbols ou o Menlo têm um. Um caractere
  largo é centralizado nas duas células. Desative **Usar outras fontes para caracteres ausentes** para ver só a fonte
  escolhida, com um retângulo onde ela não tem glifo.
- **Caracteres de largura ambígua.** Ajustes ▸ Terminal ▸ Caracteres de largura ambígua faz `±`, `§`, grego, cirílico e os
  demais caracteres "East Asian Ambiguous" ocuparem duas células, para softwares escritos para terminais CJK. Vale para a
  saída escrita depois; um shell ou editor que mede o texto por conta própria pode continuar contando-os como uma célula.
- **Sublinhados.** Programas podem desenhar sublinhados simples, duplos (`SGR 21` ou `4:2`) e ondulados (`SGR 4:3`, os
  diagnósticos do Neovim); pontilhados e tracejados são desenhados como simples. Texto piscante (`SGR 5`) é mantido, mas
  não é animado.
- **Zoom.** ⌘= / ⌘− / ⌘0 ou um gesto de pinça deixam o texto maior, menor ou de volta ao tamanho configurado, só na janela
  atual. O zoom nunca altera o arquivo de configuração. Mudanças de fonte nunca movem nem redimensionam a janela: as linhas
  e colunas visíveis se reajustam a ela, e o que sobra de uma célula aparece como fundo abaixo da última linha.
- **Tema.** Três temas embutidos, `corta`, `solarized` e `mono`, cada um com variante clara e escura; `appearance = auto`
  acompanha o macOS quando ele muda. Os modos claro e escuro escolhem seu tema separadamente em Ajustes → Temas — um
  Solarized claro ao lado de um Corta escuro é `theme = light:solarized,dark:corta`. Uma troca funde a janela nas novas
  cores. Você pode definir seu próprio tema por **Visualização ▸ Editor de temas…** ou no
  arquivo de configuração, ou herdar de um e mudar algumas cores ([Themes](../../CONFIGURATION.md#4-themes)).
- **Botões.** As ações principais usam a cor de destaque do macOS. O Corta escolhe texto claro ou escuro conforme o fundo. Mudar o tema do terminal não altera a cor dos botões. Em uma janela inativa, um botão pode ficar cinza mesmo quando a ação está disponível. Quando o vidro perde a cor, os segmentos e símbolos selecionados acompanham a aparência clara ou escura da janela.
- **Unicode.** Texto chinês, japonês e coreano ocupa duas colunas e se alinha com todo o resto; emoji, marcas combinantes,
  bandeiras e sequências de emoji são um agrupamento cada. Caracteres que faltam na fonte vêm das fontes de substituição do
  sistema. Sequências padronizadas de apresentação emoji (um caractere de texto seguido de VS16, como ⚠️ ou ✍️) ocupam duas
  colunas; a apresentação de texto continua estreita.
- **Métodos de entrada.** Pinyin, kana, hangul e todos os outros métodos de entrada do macOS compõem no lugar, com a janela
  de candidatos ao lado do cursor.
- **Cores reais.** Cor de 24 bits, a paleta de 256 cores, negrito, itálico, sublinhado, tachado, esmaecido e invertido.
- **⌥ como Meta.** Desativado por padrão, para que ⌥ digite os caracteres do layout do teclado. Use
  `option-as-meta = true` para teclas Meta no estilo do Emacs.
- **Sinal.** Um lampejo do painel (`bell = visual`) ou um som (`bell = audible`).

Em **Ajustes ▸ Teclado e mouse**, as duas teclas ⌥ usam `inherit` e seguem `option-as-meta`, desativado por padrão. Com `left-option = meta`, a esquerda envia um prefixo Esc. Com `right-option = text`, a direita permite digitar acentos.

**Visualização ▸ Diagnóstico de fontes…** mostra o tamanho da célula, as fontes realmente usadas e os glifos ausentes em oito amostras do painel ativo, incluindo caracteres latinos, han, kana, hangul, emoji e três símbolos Nerd Font. Não há suporte a ligaturas entre células.

<a id="private-sessions-and-sharing"></a>

## Sessões privadas e compartilhamento

Escolha **Arquivo ▸ Nova janela privada** (⇧⌘N). Novas abas e divisões continuam privadas. O Corta as exclui da restauração, dos layouts salvos, da reabertura, da busca compartilhada e das falhas recentes. Omite diretórios e hosts SSH recentes, notificações de programas, transferências para agentes e credenciais da CLI do simulador. Pede ao shell que evite gravar o histórico em disco. Scripts e serviços remotos podem manter registros.

Em uma janela privada, **Projetos remotos…** usa um painel separado. SSH e SFTP continuam privados. Salvar ou apagar um projeto explicitamente altera a lista compartilhada. A edição remota gerenciada fica desativada. Downloads e exportações permanecem no disco.

A janela privada tem seu próprio navegador SFTP. Você pode enviar e baixar arquivos manualmente, usar a
Visualização Rápida e compartilhar arquivos. Fechar a janela não apaga as cópias já salvas por outros apps.

**Ajustes ▸ Privacidade e Segurança ▸ Manter cópias automáticas apenas neste Mac**

Em janelas normais, as cópias automáticas ficam neste Mac por padrão. Para copiar apenas manualmente, use `copy-on-select = false`. `copy-on-select-local-only = false` permite usar a Área de Transferência Universal. Em janelas privadas, a cópia automática e a gravação por programas ficam bloqueadas mesmo com `allow-clipboard-write = true`. ⌘C copia localmente. Outros apps do Mac podem ler a cópia.

Em **Shell ▸ Comandos e saída**, escolha **Enviar seleção ao painel do agente** ou **Enviar a saída do último comando ao painel do agente** e um agente local da mesma janela. A prévia oculta localmente senhas e tokens comuns, URLs com credenciais, chaves privadas e caminhos pessoais. Você pode omitir a origem, ocultar mais um caminho literal ou desativar a proteção para esta transferência. Confira a prévia inteira, pois a detecção pode deixar passar segredos. A confirmação só adiciona o texto ao rascunho, sem enviá-lo.

![Prévia do rascunho para o agente com o token de exemplo oculto](../../brand/agent-draft.png)

<a id="simulator-cli-permissions"></a>

**Permissões do simulador**

A barra lateral funciona sem a CLI, desativada por padrão. Em **Ajustes ▸ Simuladores**, defina os limites e ative a CLI pelo assistente. Por padrão, é possível autorizar captura, controle e instalação. O desligamento fica desativado. Pule as regras opcionais de IA para preservar os arquivos das ferramentas. Em um novo painel comum, confira a descoberta e o estado limitado com `corta sim status --json`. Para `run --app`, autorize controle e instalação.
Use o caminho absoluto de um pacote existente, `.app` para o simulador de iOS ou `.apk` para Android.

No painel da ferramenta, abra **Shell ▸ Terminal e conexão ▸ Permissões do simulador…**, escolha os direitos e clique em **Permitir por 15 min**. Ali você pode ver o tempo restante e escolher **Revogar acesso**. Os ajustes limitam as opções. Os processos com as credenciais do painel compartilham a autorização. Um novo shell exige nova autorização.

<a id="personalizing-the-terminal"></a>

## Personalizar o terminal

<a id="cursor-appearance"></a>

### Aparência do cursor

Abra Ajustes (⌘,) → Aparência → Cursor. Escolha Bloco, Barra ou Sublinhado e, se quiser, ative Piscar cursor. O padrão é
**Bloco, sem piscar**. As três formas e o botão independente dão seis combinações. No arquivo de configuração, são
`cursor-shape` e `cursor-blink`. As mudanças valem para os painéis abertos. Programas do terminal podem escolher
temporariamente a própria forma e o próprio piscar via DECSCUSR; o parâmetro 0 ou uma redefinição do terminal volta aos
seus padrões configurados. O piscar pausa quando um painel está inativo, oculto ou mostrando o histórico.

<a id="input-source-indicator"></a>

### Indicador de fonte de entrada

O terminal em foco mostra uma pequena insígnia na barra de ferramentas, no canto superior direito da janela: `A` para
entrada direta confirmada, `中` para chinês, `あ` para japonês e `한` para coreano. Outras fontes mostram o código do idioma.
Passe o ponteiro por cima para ver o nome completo da fonte. Uma insígnia neutra identifica fontes cujo modo de entrada
interno o macOS não informa, incluindo IMEs de terceiros com alternância própria para o inglês. O Corta nunca deduz esse
modo a partir do texto digitado e nunca muda a fonte de entrada.

Ajustes ▸ Teclado e mouse ▸ Indicador de fonte de entrada escolhe **Automático** (padrão), **Sempre no painel ativo** ou
**Desativado**. O padrão só ativa o indicador para quem tem um layout de teclado não latino ou um IME ativados;
configurações só latinas continuam limpas. Voltar para um layout latino deixa um `A` discreto num fundo esmaecido — cinza
na barra de ferramentas, na cor de texto do próprio tema ao lado do prompt. Ao lado do prompt, layouts não latinos e modos
de IME embutidos usam um tom índigo suave; na barra de ferramentas toda fonte é cinza, e o próprio glifo as distingue. Ao lado do prompt, as cores seguem o claro ou escuro do tema
do terminal em vez do macOS. Na barra de ferramentas, a insígnia fica enquanto um programa roda — Claude Code, um editor —,
já que não cobre nenhuma saída. Na borda direita da linha de comando, a integração com o shell a esconde durante a execução
de comandos no modo **Automático**. **Sempre** pode mantê-la durante a saída dos comandos. Os dois modos de prompt a
escondem enquanto você lê o histórico ou usa um programa de tela alternativa.

O ajuste **Posição** escolhe **Barra de ferramentas da janela** (padrão) ou **Borda direita da linha de comando**. A
insígnia da barra de ferramentas fica independente dos botões de conexão e de nova aba e permanece fixa quando os comandos
crescem ou quebram de linha. Desativá-la ou escolher a linha de comando remove o espaço dela e o espaçamento de separação
na barra de ferramentas. Na linha de comando, comandos longos movem a insígnia para baixo, para um espaço livre,
mantendo-a na borda direita; ela some quando não resta nenhuma linha segura, e nunca insere uma linha nem faz o processo
filho rolar. As cores de entrada direta e de IME aceitam valores hexadecimais; esvazie um campo para o estilo discreto padrão.

[Insígnia de fonte de entrada chinesa](../../brand/input-source-indicator.png) ·
[Como ela evita comandos longos](../../brand/input-source-long-command.png)

<a id="optional-local-system-status"></a>

### Status do sistema local (opcional)

Abra Ajustes (⌘,) → Aparência, ative Mostrar estado do sistema em Barra de status inferior e escolha as métricas que quer ver: uso de CPU, carga do
sistema, uso de memória, taxas de rede, espaço livre em disco e estado térmico. Ela vem desativada; cada métrica tem seu
próprio botão. Clique na barra para ver o nome do host local, a versão do macOS, o chip, o número de núcleos e a memória
total. A barra diz Local mesmo num painel SSH; ela não monitora um servidor remoto. Em janelas estreitas, clique para ver
todas as métricas escolhidas.

A interface de rede é automática por padrão. Ela mede uma interface principal, então o tráfego da VPN não é somado ao
tráfego físico. Digite o nome de uma interface específica nos Ajustes para medir essa. A amostragem para enquanto todas as
barras ativadas estão ocultas. O estado térmico é um relatório do macOS em quatro níveis, não graus.

As métricas ficam centralizadas em grupo abaixo do terminal, com colunas separadas para download e upload. À medida que a janela
fica mais estreita, a barra oculta a carga, o espaço livre, as duas taxas de rede juntas, a memória, a CPU e
o estado térmico, nessa ordem. “Local” continua visível. Os indicadores de CPU e memória ficam cinza abaixo de
75%, laranja a partir de 75% e vermelhos a partir de 90%. A dica, o VoiceOver e os detalhes do host mostram todas
as métricas selecionadas.

<a id="creating-and-editing-themes"></a>

### Criar e editar temas

Ajustes → Temas → Novo, ao lado de Modo claro ou Modo escuro, abre um editor gráfico; o que você salvar vira o tema
desse modo. Dê um nome à sua cópia, alterne entre as variantes escura e clara
e mude as cores com seletores de cor ou valores HEX. A pré-visualização se atualiza sem mudar as janelas do terminal.
Salvar tema o ativa e o guarda; Cancelar mantém o tema anterior. Temas personalizados oferecem Editar tema. Restaurar cores
de origem redefine a variante atual. Você ainda pode editar o mesmo arquivo de configuração à mão. Se esse tema
personalizado mudar fora do editor, reabra o editor antes de salvar.

Visualização → Editor de temas abre direto a edição gráfica de cores. Visualização → Detalhes do host local mostra a
configuração do host sem precisar da barra de status opcional. O mesmo botão de detalhes do host está em
Ajustes → Terminal. As pré-visualizações de Aparência acompanham na hora as mudanças explícitas de modo e mostram a forma e
o estado de piscar do cursor escolhidos. Programas do terminal ainda podem substituir temporariamente o estilo do cursor.

<a id="compact-tab-indentation-zsh"></a>

### Indentação compacta com Tab (zsh)

Sessões locais padrão do zsh carregam automaticamente os hooks incluídos quando as sugestões de pastas ou do histórico estão
ativadas (ambas vêm ativadas por padrão). Você não precisa modificar seus arquivos de inicialização. Se usa argumentos personalizados do zsh ou desativou
essa inicialização automática, instale ou atualize a integração com o shell em Ajustes → Terminal e abra um novo shell.
Com esses hooks carregados, Tab numa linha de comando só com espaços insere quatro espaços. Tab depois de texto de comando
mantém a associação de completamento existente. É um widget do ZLE; as paradas de tabulação da saída do terminal continuam
em oito colunas, e programas em tela cheia continuam recebendo a tecla Tab. Sem a integração, o shell mantém o próprio
comportamento de Tab.

<a id="language"></a>

### Idioma

A ajuda e “Sobre o Corta” abrem o guia em inglês de `main`. Escolha uma tradução no topo da página. O site exibe um link separado para o guia da versão publicada quando a tag contém o arquivo.

Em **Ajustes ▸ Geral ▸ Idioma do app**, escolha inglês, chinês simplificado ou tradicional, japonês, coreano,
alemão, francês, espanhol ou português do Brasil. **Seguir o sistema** usa o idioma que o macOS escolhe para o Corta.
Encerre e abra o Corta novamente para aplicar a alteração. A região do macOS e as configurações regionais do shell permanecem as mesmas.

<a id="when-a-session-ends"></a>

## Quando uma sessão termina

Um painel mantém sua saída depois que o shell sai: a saída fica um pouco escurecida e um quadro diz numa frase o que
terminou e como — o código de saída, ou o sinal que o interrompeu. O cursor some, mas rolagem, seleção, cópia e a busca
com ⌘F continuam funcionando ao redor do quadro. **Nova sessão** inicia de novo o shell ou a predefinição no painel;
**Fechar painel** o fecha. Uma sessão SSH conectada diretamente diz a qual host estava conectada e oferece **Reconectar**
para iniciar uma nova conexão; o código de saída 255 do ssh é explicado como a rede caindo ou o host deixando de
responder. Os dois botões apagam a saída acima — o quadro avisa — e a nova sessão começa no tamanho e no tamanho de fonte
do painel. Sair do Python ou de outro programa de volta a um shell ativo não encerra a sessão do terminal.

Quando a entrada ou a saída de uma sessão falha, ou um painel para de desenhar, o mesmo quadro oferece **Tentar de novo**
ou, para uma conexão, **Reconectar**; o texto de erro do sistema fica em **Detalhes**.

![Sessão encerrada mantendo a última saída e as ações de recuperação](../../brand/session-ended.png)

<a id="scrollback-search-and-selection"></a>

## Histórico, busca e seleção

- **Rolagem.** O trackpad ou a roda, ou ⇧PageUp / ⇧PageDown, ⇧Home / ⇧End. Cada sessão guarda `scrollback-lines` linhas de
  histórico (10.000).
- **Busca.** ⌘F abre a barra de busca sobre o histórico; ⌘G e ⇧⌘G vão para a ocorrência seguinte e anterior.
  **Diferenciar maiúsculas** e **`*`** (expressão regular) são alternados ali, e lembram o estado no arquivo de
  configuração (`search-case-sensitive`, `search-regex`). A barra fica no canto superior direito do painel e desce enquanto
  o cursor ou a ocorrência atual ficariam embaixo dela; numa divisão estreita, ela se estreita em vez de cobrir o painel.
  Cada painel tem sua própria barra.
- **Seleção.** Arraste para selecionar, clique duas vezes para uma palavra, três vezes para uma linha. Em uma janela normal, a seleção
  concluída é copiada na hora (`copy-on-select`); ⌘C também copia. Uma cópia é confirmada por uma faixa de luz que
  percorre uma vez o texto copiado (um único brilho suave com Reduzir movimento), ou por um aviso se o texto saiu da
  vista. Dentro de um programa que usa o mouse — `vim`, `htop` —,
  segure ⌥ ao começar a arrastar para selecionar texto mesmo assim (`mouse-override-modifier`).
- **Colar.** ⌘V. O texto colado é marcado como colagem (bracketed paste), então um shell que entende isso — zsh, fish,
  bash 5.1 ou posterior — insere um comando colado sem executá-lo até você pressionar Return. Um programa pode ativar o bracketed paste sem realmente entendê-lo, então o Corta avisa antes de colar texto que contém uma
  quebra de linha nos dois casos. Ele também avisa diante de um pipe para um shell (ou `bash <(curl …)`
  e semelhantes), sudo, exclusão recursiva forçada, continuação com barra invertida ou caracteres invisíveis /
  bidirecionais. Leia as frases de risco e a pré-visualização do texto antes de escolher **Colar** ou **Cancelar**; caracteres
  ocultos aparecem como códigos do tipo `⟦U+202E⟧`. **Não avisar novamente neste painel** vale até esse painel ser fechado.
  O padrão `paste-warning = dangerous` equivale ao antigo `always`. `off` desativa os avisos comuns, mas mantém a confirmação em produção. São
  padrões cautelosos, não um analisador de shell nem uma garantia de que o resto do texto é seguro. Uma colagem grande que o
  shell ainda está processando pode ser cancelada com ⌃C: a parte ainda não enviada é descartada e a interrupção passa direto.

  Colagens acima de 64 KiB são verificadas em segundo plano e a janela continua utilizável. Colar novamente substitui o texto ainda em verificação. Acima de 4 MiB, nada é enviado e o Corta avisa.
- **Soltar arquivos.** Solte arquivos, ou arquivos fornecidos por outro app, em um painel para inserir seus caminhos entre aspas pelo canal de colagem, sem Return. Passar por cima não inicia nenhum download. O recebimento é assíncrono e para de esperar após 120 segundos; falhas aparecem no painel. Se a sessão ou o grupo de processos em primeiro plano mudar nesse meio-tempo, o Corta descarta a operação.

  **Um arquivo do Finder é usado onde está, e o Corta nunca o remove. Um arquivo que só outro app pode fornecer, como uma foto ou um anexo do Mail, chega como cópia temporária:** salve-o em outro lugar se quiser mantê-lo. A cópia é removida quando seu painel fecha, também junto com a aba ou janela, ou quando o Corta encerra. Um programa ainda em execução não poderá mais lê-la, e um caminho copiado para outro lugar deixa de valer. O mesmo vale para caminhos antigos no histórico de rolagem e do shell, e ⇧⌘T traz um painel de volta sem suas cópias. Mover o painel para outra aba ou janela as mantém. Se outro programa mantiver um arquivo aberto ou houver um instantâneo do sistema, o espaço pode demorar a voltar. **Ajustes ▸ Privacidade e segurança ▸ Dados locais** mostra o espaço e oferece **Limpar agora…**.
- **Clique direito.** O painel clicado oferece Buscar… e Copiar saída do comando para o comando concluído cuja saída contém a
  linha clicada; a cópia fica desativada sobre prompts, na tela alternativa (programas em tela cheia) e sem integração com o
  shell. Sobre um link ele oferece Abrir link e Copiar link; sobre uma referência `path:line:column`, Abrir caminho e Copiar
  caminho. Abrir usa as mesmas verificações de link, o editor configurado e a confirmação remota de um clique. Programas com
  relatório de mouse continuam recebendo os cliques direitos.
- **Exportar texto…** (⇧⌘S) salva a seleção — ou, sem seleção, todo o histórico e a tela — num arquivo.
- **Limpar.** Três comandos, porque descartam coisas diferentes:

  | Comando | Tela | Histórico | Modos e cores |
  | --- | --- | --- | --- |
  | Limpar tela (⌘K) | apagada; prompt pronto do shell e entrada mantidos | mantido | mantidos |
  | Apagar histórico | mantida | descartado | mantidos |
  | Redefinir terminal | apagada | descartado | redefinidos |

  Com integração com o shell, Limpar tela leva o prompt pronto e toda a sua entrada para o topo, mantendo o cursor de edição,
  as quebras, as cores e os caracteres largos. Não envia nenhuma tecla e nunca executa a entrada. Um prompt ainda sendo
  impresso, um comando em execução ou um shell sem marcas de prompt pronto mantêm a limpeza comum com volta ao canto superior
  esquerdo. Programas na tela alternativa, como o vim, ficam intactos; um editor cujo prompt já rolou para o histórico também,
  para não apagar parte da sua entrada.

  Apagar histórico e Redefinir terminal perguntam antes e dizem quantas linhas descartariam — a menos que o histórico
  esteja vazio, ou que `confirm-close = false` desligue a pergunta.

<a id="inspect-a-failed-command"></a>

### Inspecionar uma falha

Em **Janela ▸ Falhas recentes…**, escolha com ↑↓ e pressione ⌘I (**Ver erros**) para agrupar erros repetidos por arquivo com linha e coluna. Return volta ao comando. **Abrir no editor** usa `open-file-command`. Caminhos relativos partem do diretório local original. Arquivos remotos exigem caminho absoluto e conexão ao mesmo host. **Copiar contexto** copia somente neste Mac. **Rascunho de IA…** mostra o trecho protegido, o nome do painel e o status de saída antes de adicioná-los ao rascunho.

<a id="keyboard-copy-mode"></a>

### Modo de cópia pelo teclado

Conclua a composição e feche **Escrever texto…**. Escolha **Editar ▸ Alternar modo de cópia pelo teclado**. Mova-se com as setas ou `hjkl`, por palavra com `w b`, até as extremidades da linha com `0 $`, do documento com `g G` e por página com Page Up / Down. `v` ou Espaço, ⇧V e ⌃V selecionam por caractere, linha lógica ou retângulo. `t` seleciona URL, referência de arquivo ou palavra. `[`, `]` e `o` selecionam a saída concluída anterior, seguinte ou atual. `y` ou Return copia e sai. Esc ou `q` sai sem copiar. A posição e a seleção ainda disponível são restauradas.

<a id="reuse-a-recent-argument"></a>

### Reutilizar um argumento recente

Com **Editar ▸ Reutilizar argumento recente…**, filtre caminhos, hashes e branches do Git, contêineres, pods, portas e IDs de requisição ou rastreamento do painel. Confira as aspas e clique em **Adicionar ao rascunho**. Um argumento é acrescentado ao rascunho do painel, sem digitar no shell nem criar outro histórico. Linhas com sinais comuns de credenciais são ignoradas.

As duas consultas examinam sob demanda até 2.048 linhas físicas e 384.000 células recentes. Ignoram linhas lógicas incompletas ou acima de 4.096 bytes UTF-8. Exibem até 100 diagnósticos ou 80 argumentos distintos. Se o texto ou a sessão mudar, selecione novamente.

<a id="links-and-file-references"></a>

## Links e referências a arquivos

- **URLs** mostram o destino e a dica de ⌘-clique ao passar o ponteiro, e abrem com ⌘-clique; use
  `link-activation = click` para abri-las com um clique simples. Segure ⌘ sobre um link — inclusive um que um programa marca
  explicitamente (OSC 8, como o `ls --hyperlink` imprime) — para sublinhá-lo e ver o destino real numa dica antes de
  clicar; o clique em si o abre na hora.
- **Referências a arquivos.** Um `path:line:column` na saída de um programa — um erro de compilação, um teste que falhou —
  abre no seu editor com ⌘-clique. Diga ao Corta qual editor com `open-file-command`, começando pelo caminho completo do
  editor, por exemplo
  `open-file-command = /usr/local/bin/code --goto {file}:{line}:{column}`
  ([Following a file reference](../../CONFIGURATION.md#following-a-file-reference)).

Abrir qualquer referência a arquivo exige um `open-file-command` configurado. O Corta nunca abre arquivos vindos da saída
no aplicativo padrão do sistema: alguns tipos de arquivo executam código ao serem abertos.

Um clique abre somente o destino exibido na dica. Se a saída mudou o texto sob o ponteiro, esse clique apenas atualiza a dica; confira e clique novamente. Referências `path:line:column` continuam exigindo ⌘-clique em qualquer opção de `link-activation`.

<a id="shell-integration"></a>

## Integração com o shell

A integração com o shell permite que o Corta veja onde cada comando começa e termina. Instale-a em
**Ajustes ▸ Terminal ▸ Integração com o shell**: ela adiciona um bloco marcado ao arquivo de inicialização do seu shell —
`~/.zshrc`; no bash, tanto `~/.bashrc` quanto `~/.bash_profile` (ou o arquivo de login que o bash lê); ou
`~/.config/fish/config.fish` — e **Remover** tira exatamente esse bloco. O bloco do arquivo de inicialização só é instalado
quando você pressiona o botão. Sessões locais padrão do zsh também carregam automaticamente os hooks incluídos no Corta,
sem editar seus arquivos de inicialização, quando **Sugestões de pastas (zsh)** ou **Sugestões do histórico (zsh)** está ativado (o padrão). Argumentos
personalizados do zsh, bash, fish e shells remotos não usam essa inicialização automática. Instale hooks compatíveis
nesses shells para ter os limites dos comandos lá.

Quando os Ajustes indicarem uma integração desatualizada, escolha **Atualizar** e abra um novo shell. Atualizar só o app
não substitui um bloco instalado antes num arquivo de inicialização.

Com os hooks carregados, automaticamente ou pelo arquivo de inicialização:

- **Marcas de prompt.** Uma linha fina à esquerda de cada prompt, verde quando o comando deu certo e vermelha quando falhou.
  Um Return vazio não desenha linha nem cria uma entrada concluída no histórico de comandos.
- **Saltos.** ⌘↑ / ⌘↓ andam entre comandos e também param nas marcas que um programa define com `OSC 1337;SetMark`
  do iTerm2; ⇧⌘↑ / ⇧⌘↓, entre os que falharam. O status de saída 130 conta como interrompido, não como falha.
- **A saída de um comando.** Na paleta de comandos: **Copiar a saída do último comando**,
  **Snapshot da saída do comando em execução** (o que um build imprimiu até agora), **Exportar saída do comando…** para um
  arquivo, e **Abrir referência de arquivo na saída do comando**, que abre o último `path:line` impresso.

<a id="search-output-across-windows"></a>

### Buscar saídas em várias janelas

O Acesso rápido localiza painéis e projetos. O histórico busca comandos e ⌘F pesquisa o conteúdo do painel atual.

- **Buscar no espaço de trabalho.** Em uma janela de terminal, escolha **Janela ▸ Buscar no espaço de trabalho…**. Um espaço de
  trabalho salvo busca em seus painéis ativos; uma janela comum busca nas próprias abas. Digite uma expressão literal e pressione
  Return. A busca ignora maiúsculas e minúsculas, acompanha quebras automáticas de linha e funciona mesmo quando o shell não
  informou o status de saída. O número da linha distingue linhas idênticas em um mesmo painel. Cada linha correspondente aparece
  uma vez. Clique nela ou use ↑, ↓ e Return para selecionar a última ocorrência. Esc fecha o painel.

  Cada página mostra até 100 linhas. **Buscar em registros anteriores** substitui a página atual pelas ocorrências mais antigas.
  Clique em **Buscar** para recomeçar. Painéis aguardando início são ignorados. Um painel na tela alternativa fica pendente e
  **Buscar em registros anteriores** tenta novamente quando o shell retorna. Linhas longas ignoradas também são informadas. Se o
  texto original mudou ou expirou, busque novamente. Nenhum histórico de busca é salvo.

  **Todas as janelas** inclui outras janelas. Painéis privados são sempre excluídos. Combine palavras para filtrar host, pasta e programa em primeiro plano. **Comandos com falha** e **Último comando** exigem marcas de prompt, início da saída e conclusão. Sem os limites de saída, procure em **Toda a saída**. O botão de cópia de um resultado copia a saída inteira correspondente apenas neste Mac.

- **Falhas recentes.** Escolha **Janela ▸ Falhas recentes…** ou procure a ação na paleta de comandos. Cada linha mostra o espaço
  de trabalho (se houver), a aba, o painel, o status de saída informado e o horário. Quando duas abas têm o mesmo título na mesma
  janela, o número da aba as diferencia. Clique em uma linha ou use ↑, ↓ e Return para exibir o comando em sua aba atual. O
  comando permanece no scrollback e o Corta não envia texto nem Return ao shell. Pressione ⌘R para atualizar ou Esc para fechar.

  Esta visualização verifica os últimos 512 registros mantidos por painel ativo, até o limite configurado do histórico, e lista
  as 100 falhas mais recentes. O status 130 conta como interrompido e a ausência de status é desconhecida. O resumo conta
  separadamente os comandos em execução e sinaliza painéis sem histórico. Uma lista vazia pode indicar que o shell não informou
  status. As entradas podem expirar após limpar, reiniciar a sessão ou sair do buffer de scrollback. É preciso fechar a tela
  alternativa antes de voltar a um prompt atrás dela. ⌥⌘J continua levando **Para o próximo painel em espera**.

  ![Dois comandos com falha em espaços de trabalho separados com abas chamadas Build](../../brand/recent-failures.png)
- **Histórico de comandos.** **Pesquisar histórico de comandos…** lista cada comando com horário, status de saída e
  diretório; **Preencher** o devolve ao prompt e **Executar** o executa de novo (`command-history-limit`). Um comando que a
  lista não consegue mostrar inteiro — com mais de uma linha, cortado na borda da linha ou com uma tabulação — ou cujo texto
  mudou desde que a lista o mostrou é preenchido em vez de executado, para que fique inteiro no prompt e rode quando você
  der Return.
- **Janelas de histórico e Sobre.** O histórico de comandos abre centralizado sobre a janela que o chamou, dentro da área
  útil da sua tela; **Corta ▸ Sobre o Corta** abre no centro dessa tela, como a janela Sobre de outros apps. Uma janela já aberta fica onde você a deixou. O tamanho fixo do histórico
  mantém visíveis a busca e os filtros de diretório / projeto / estado / host; um resultado vazio mostra **Nenhum comando** e
  a contagem de resultados.
- **Notificações de tarefas longas.** Com `notify-on-long-task = true`, um comando que rodou mais de
  `notification-threshold` segundos (30) envia uma notificação ao terminar **enquanto a janela dele não é a janela
  principal**, desde que o macOS tenha dado ao Corta permissão de notificações. Ative em Ajustes ▸ Geral e confira ali o
  status da permissão. Clique na notificação para ir até o comando.

Sem integração com o shell, esses comandos ficam desativados em vez de não fazer nada em silêncio, e as notificações
recorrem a uma estimativa baseada na digitação e na saída.

<a id="the-working-directory"></a>

## O diretório de trabalho

O Corta sabe em que diretório o seu shell está quando o shell informa (a integração com o shell informa). Na paleta de
comandos:

- **Mostrar diretório de trabalho no Finder** e **Copiar caminho do diretório de trabalho**.
- **Mudar para o diretório superior** e **Mudar para a raiz do projeto** (a pasta mais próxima com `.git`) digitam o `cd`
  por você — só quando nenhum comando está rodando e o prompt está vazio.
- **Abrir diretório superior em novo painel** e **Abrir raiz do projeto em novo painel** dividem o painel com um shell
  iniciado ali.

O ícone de pasta na barra de título também é o diretório: arraste-o, ou dê ⌘-clique nele para ver o caminho. Com
`directory-history` ativado (o padrão), o Corta registra os diretórios locais em que seus comandos rodaram. Use ⇧⌘J para localizar os diretórios recentes.
**Ajustes ▸ Privacidade e Segurança ▸ Histórico** mostra quantos são e os apaga.

<a id="directory-suggestions-zsh"></a>

## Sugestões de pastas (zsh)

O Corta inclui sugestões de pastas, ativadas por padrão nas sessões locais padrão do zsh. Digite `cd ` para ver as pastas
do diretório atual num painel compacto ao lado da sua entrada. Ele aparece abaixo da entrada quando há espaço, ou acima
perto da borda inferior do painel. Uma cápsula de vidro arredondada, com fundo tingido e borda, o distingue da saída anterior;
ela pode cobrir uma pequena parte dessa saída por um momento e não reserva linhas do terminal. Continue digitando para filtrar as pastas; um sufixo
esmaecido aparece ao lado do cursor. Por exemplo, `cd De` pode sugerir `Developer/`. As sugestões são pré-visualizações:
não fazem parte do seu comando até serem aceitas.

![Painel de pastas candidatas ao lado do cd, com marcas de comandos bem-sucedidos, com falha e interrompidos](../../brand/directory-suggestions.png)

Enquanto uma sugestão está visível:

| Tecla | Ação |
| --- | --- |
| Esquerda / Direita | Selecionar a pasta anterior / seguinte em vez de mover o cursor de entrada. |
| Tab | Preencher a entrada com o diretório selecionado, sem executar. Substitui o completamento nativo com Tab enquanto as sugestões estão visíveis. |
| Esc | Fechar as sugestões da entrada atual. Pressione Esc antes de usar Esquerda / Direita para editar o comando, ou de novo para a ação de Esc do próprio shell. Com `bindkey -v`, o mesmo toque também entra no modo de comando. |
| Cima / Baixo | Manter a navegação normal pelo histórico de comandos do shell. |
| Shift+Tab | Repassar para a associação configurada no shell. |
| Return | Executar só a entrada real; nunca aceitar automaticamente uma sugestão esmaecida. |

Você pode filtrar caminhos relativos, subdiretórios e caminhos `~/`. Depois que o Tab preenche uma pasta terminada em `/`,
os subdiretórios dela viram os próximos candidatos; repita para montar um caminho mais fundo e pressione Return quando quiser
executar o `cd`. Só pastas são oferecidas, então uma pasta que contém apenas arquivos não tem mais candidatos. Pastas ocultas aparecem quando você digita um ponto
como prefixo. Expressões de shell complexas mantêm o completamento nativo. Bash e fish mantêm o próprio completamento; as
sugestões só aparecem num shell que o Corta iniciou com seus hooks automáticos de zsh, nunca em máquinas remotas nem em
comandos de shell personalizados, mesmo com a integração com o shell instalada.

**Opcional: desativar.** Em **Ajustes ▸ Terminal ▸ Shell**, desative **Sugestões de pastas (zsh)**, ou coloque isto no
seu arquivo de configuração:

```ini
directory-completion = false
```

Isso desativa na hora as sugestões do Corta e a interceptação de teclas, deixando disponíveis a edição e o completamento
nativos do shell. Reabra o shell depois de ativá-las de novo. Não há bloco de arquivo de inicialização a apagar para os
hooks locais automáticos. Se você também instalou a integração com o shell manualmente, o botão **Remover** dela tira esse
bloco separado; não é preciso removê-lo para desativar as sugestões de pastas.

<a id="history-suggestions-zsh"></a>

## Sugestões do histórico (zsh)

Numa sessão local padrão do zsh, digitar o começo de um comando anterior mostra o restante, esmaecido, depois do cursor.
Vence o comando de uma linha mais recente que combina. Por exemplo, depois de rodar `git status`, digitar `git st` sugere
`atus`. A dica é só uma pré-visualização até você aceitá-la.

![O restante de um comando do histórico local do zsh, esmaecido depois do cursor](../../brand/history-suggestions.png)

| Tecla | Ação enquanto a dica está visível |
| --- | --- |
| Direita / End | Acrescentar o restante sugerido ao fim da entrada, sem executar. |
| Esc | Fechar a dica até a entrada mudar. Com `bindkey -v`, o mesmo toque também entra no modo de comando. |
| Tab / Shift+Tab / Cima / Baixo | Manter a completação e o histórico normais do shell. |
| Return | Executar apenas a entrada real. |

Entrada vazia, cursor no meio da linha e itens de histórico com várias linhas não mostram dica. `cd ` mantém as sugestões de
pastas enquanto estão ativadas e recebe dicas do histórico quando estão desativadas. A composição por método de entrada
esconde as dicas e deixa disponíveis os candidatos do próprio método. Se o zsh-autosuggestions estiver carregado, o Corta
deixa as sugestões do histórico com ele. Bash, fish, shells remotos e comandos de inicialização personalizados mantêm sua
própria edição.

Ativadas por padrão. Desative **Ajustes ▸ Terminal ▸ Shell ▸ Sugestões do histórico (zsh)** ou defina
`history-suggestions = false` para esconder as dicas e recuperar na hora as teclas nativas. Reabra o shell depois de
ativá-las. As sugestões de pastas têm seu próprio interruptor. Ambas usam invólucros de inicialização temporários e não
alteram seus arquivos de inicialização. O Corta usa o histórico em memória do zsh, nunca lê `HISTFILE` e nunca registra nem
salva o texto sugerido. Restos com mais de 128 caracteres Unicode são omitidos.

<a id="remote-work-ssh-and-sftp"></a>

## Trabalho remoto: SSH e SFTP

O Corta usa o OpenSSH do sistema — seu `~/.ssh/config`, suas chaves, seu agente e o `ProxyJump` valem todos — e não tem
implementação própria de SSH.

<a id="preview-or-share-an-sftp-file"></a>

### Visualizar ou compartilhar um arquivo SFTP

Selecione um único arquivo comum e pressione Espaço para abri-lo na **Visualização Rápida**. Para compartilhá-lo,
escolha **Compartilhar…** no menu de contexto. As duas ações baixam uma cópia temporária pela fila de transferências.
Confira antes o tamanho do arquivo e com quem você vai compartilhá-lo. Você pode cancelar o download na lista de transferências.

Fechar a Visualização Rápida libera a cópia usada na prévia. Cancelar a escolha do serviço libera apenas a cópia
baixada para esse compartilhamento. O serviço escolhido pode continuar lendo o arquivo depois que você fecha o
navegador SFTP. Se o serviço não informar o resultado, a cópia temporária pode ficar armazenada por mais tempo.
O Corta não pode apagar as cópias que o destinatário já salvou.

<a id="mark-a-production-or-staging-server"></a>

### Marcar servidores de produção e homologação

Em **Shell ▸ Terminal e conexão ▸ Ambientes de servidor…**, digite `production:api, staging:preview` ou use `server-environments` (padrão `none`). Especifique uma regra exata por host ou apelido SSH. O Corta ignora maiúsculas, usuário e porta. Conexões iniciadas pelo Corta podem exibir produção em vermelho e homologação em laranja.

Confirme cada colagem em produção mesmo que os avisos comuns estejam desativados. Se houver regra de produção, destinos remotos não verificados também pedem confirmação, inclusive certas sessões SSH manuais. Uma mudança do destino protegido ou do grupo de processos em primeiro plano cancela a colagem. O editor remoto gerenciado avisa antes de enviar à produção e sugere cancelar por padrão. Esses controles não abrangem digitação direta ou scripts.

A execução pelo histórico e a substituição ou exclusão no navegador SFTP não geram avisos adicionais específicos de produção. Confira o destino.

<a id="link-a-remote-project"></a>

### Vincular um projeto remoto

1. Escolha **Janela ▸ Projetos remotos…** ou o menu ao lado de um espaço de trabalho salvo. Confira o nome. **Pastas iniciais neste Mac** mostra os caminhos locais do layout salvo.
2. Digite um host ou escolha um alias SSH. Um nome digitado que ainda está na configuração SSH é tratado como esse alias. Deixe usuário e porta vazios para usar sua configuração SSH. Digite uma **pasta remota** absoluta, como `/srv/My Project`. **Salvar vínculo** guarda esses dados neste Mac. Reabrir o espaço de trabalho mantém a conexão manual.
3. Escolha **Abrir SFTP…** ou **Abrir SSH…** e confira o destino. Cancelar permite editar os campos ou escolher outro host. Você pode testar um destino antes de salvá-lo. Se um alias foi renomeado, recarregue a lista e escolha o substituto.
4. O SFTP abre a pasta pedida e pode reutilizar uma conexão existente. Confira o caminho mostrado se uma pasta foi movida ou o acesso foi negado. Escolha **Editar destino…** na tela de falha para corrigir a pasta. O SSH abre um terminal separado. Entre e mude de diretório você mesmo.

![Um espaço de trabalho local vinculado a uma pasta de projeto remoto](../../brand/remote-projects.png)

**Revisar cópias** compara os arquivos locais com as últimas versões remotas conhecidas. Funciona offline, então não detecta uma edição mais nova no servidor. Uma cópia cujo envio foi ignorado ainda pode ter alterações locais. Um arquivo em uso pode já coincidir com o último download. A lista distingue cópias não verificadas, conflitos e transferências. Use os avisos habituais da edição remota para decidir o que enviar. Revise de novo depois de fazer alterações.
Cada revisão pode ler até 256 MiB no total para o projeto. Cópias que ultrapassam o limite restante podem aparecer como não verificadas.

**Remover vínculo…** esquece só esta associação. Os vínculos são independentes dos layouts salvos, então você ainda pode remover um depois de apagar o espaço de trabalho. Eles também estão em **Ajustes ▸ Espaços de trabalho ▸ Projetos remotos…**.

- **A insígnia do host.** Um painel conectado a outra máquina mostra *Remoto:* no começo do título da janela. Ela nomeia o
  host e a pasta quando o shell remoto os informa (com a integração com o shell instalada lá), e o destino que você digitou
  quando a conexão veio da folha de conexão; caso contrário, diz que o painel é remoto sem saber qual host.
- **Reconectar.** Quando uma sessão `ssh` ou `mosh` termina, **Reconectar ao host** executa o mesmo comando de novo, como
  uma nova conexão.
- **Conectar.** O botão de globo da barra de ferramentas abre **Conectar a um host**, uma folha com um seletor
  **Terminal / Arquivos (SFTP)**: um terminal via SSH ou o navegador de arquivos. Digite o host — um nome, um endereço,
  `user@host` ou um alias de SSH. O campo de host, o seletor de modo, as sugestões e os botões usam superfícies de vidro
  arredondadas. Só a lista de hosts rola. Numa janela pequena ela fica mais curta ao expandir **Avançado** para informar o
  usuário, a porta ou uma chave privada. Vazios, quem decide são o seu
  `~/.ssh/config` e os padrões do OpenSSH. Uma chave escolhida é oferecida primeiro, e outras chaves do `ssh-agent` não são
  tentadas. A folha lista as conexões recentes e os nomes `Host` do seu `~/.ssh/config`. Cada conexão recente mostra o
  destino, inclusive o usuário e a porta que você informou, e quando existem o nome da chave e o último uso. Passe o
  ponteiro sobre uma linha para ver os padrões. Hosts que só aceitam git (`github.com`, ou um `Host` com `User git`) ficam de fora, e a lista diz
  quais. Digite para filtrar a lista, clique em um (ou use ↑ e ↓ a partir do campo do host) para preencher os campos, e
  clique duas vezes ou pressione Return para conectar. Uma conexão de terminal entra na lista recente quando se estabelece
  — um host que recusa você ou não tem shell, não. Passe o ponteiro sobre um host recente e clique em ✕, ou clique com o
  botão direito nele, para esquecê-lo; Ajustes ▸ Privacidade e Segurança ▸ Hosts Recentes apaga todos.
- **Os arquivos deste painel.** Aberta a partir de um painel conectado a outra máquina, a folha oferece primeiro os
  arquivos desse host; pressione Return ou **Navegar nos arquivos** para abri-los.
- **Explorar arquivos remotos…** abre um navegador SFTP para o host do painel: listar, enviar, baixar, renomear e apagar.
  A primeira conexão a um host pede que você confirme o nome dele. Você pode retomar transferências interrompidas.
  O Corta pede confirmação antes de substituir um arquivo. O download de uma pasta para se um nome entrar em conflito com um arquivo
  temporário `.corta-part`, preservando o arquivo existente. Escolha outro destino ou resolva esse arquivo individualmente;
  uma sobrescrita da pasta inteira não consegue engolir um arquivo parcial.
- **No navegador**, como no Finder: ⌘[ e ⌘] voltam e avançam, ⌘↑ vai para a pasta acima, ⌘R atualiza, ⇧⌘G (ou um clique
  no caminho) permite digitar um caminho, ⇧⌘N cria uma pasta e ⇧⌘. mostra os arquivos ocultos. Clique no título de uma
  coluna para ordenar. Clique com o botão direito numa linha para ver as ações dela; clique duas vezes numa pasta para
  abri-la. Solte arquivos do Finder na lista — ou numa linha de pasta — para enviá-los; enquanto você arrasta, a lista (ou a linha) ganha um contorno e diz para onde os arquivos vão. Arraste um arquivo para o Finder para baixá-lo. As transferências ficam sob o botão de setas da barra de ferramentas, com velocidade, tempo restante e
  Mostrar no Finder.
  Use ⌘F para filtrar nomes em todo o diretório SFTP carregado. Após a transferência, confira os arquivos ignorados.
  Pressione Esc no filtro para voltar à página anterior sem consultar o servidor. Selecionar Tudo abrange apenas a página atual. Ao transferir pastas, você vê quantos arquivos foram transferidos, já existiam ou foram ignorados, com exemplos dos motivos.
- **Editar um arquivo remoto.** **Editar** no navegador — ou um ⌘-clique num `path:line` de um painel remoto — baixa uma
  cópia e a abre no seu editor. Configure antes **Ajustes ▸ Terminal ▸ Abrir arquivo com**, com o caminho absoluto de um
  executável de editor e os marcadores `{file}`, `{line}`, `{column}`
  ([exemplos](../../CONFIGURATION.md#following-a-file-reference)). Enviar suas mudanças é um passo separado e explícito, e o
  Corta verifica antes se o arquivo remoto mudou nesse meio-tempo. Arquivos acima de 64 MiB não são copiados desse jeito;
  baixe-os pelo navegador, que mostra o progresso e permite cancelar. Uma cópia que ninguém abriu nem alterou por 30 dias é
  removida na próxima vez que a edição remota for usada; uma com mudanças que você não enviou nem descartou permanece.
- **Nomes.** Um nome remoto com caracteres de controle, da direita para a esquerda ou de largura zero os mostra como `�`, e
  um download os salva como `_`, para que um nome não possa se passar por outro.

Quando o servidor pede uma senha, uma frase-senha de chave ou um código de uso único, ou quando um host é novo e a chave
dele precisa da sua decisão, o navegador pergunta numa caixa de diálogo na janela dele e repassa sua resposta ao OpenSSH;
nada é salvo, então uma reconexão pergunta de novo. Na caixa de diálogo da senha, **Cancelar conexão** interrompe apenas
a tentativa de conexão dessa janela e leva você de volta ao campo do host. As outras janelas mantêm suas próprias
solicitações de autenticação, mesmo quando tentam se conectar ao mesmo host.
Quando o ssh pede a frase-senha de uma chave, **Cancelar** apenas ignora essa chave e passa para a próxima
forma de entrar. A caixa de diálogo da chave do host mostra a impressão digital e tem
Cancelar como padrão. Uma chave guardada pelo `ssh-agent` ou pelas Chaves, ou uma conexão `ControlMaster` existente do
seu terminal, entra sem perguntar.

Uma conexão que falha diz por que numa frase — senha ou chave não aceita, host que não responde, chave do host
desconhecida ou alterada, servidor sem SFTP —, com as palavras do ssh em **Detalhes**, e oferece **Tentar de novo** ou
**Editar conexão**.

Os envios da edição remota comparam o conteúdo remoto além do tamanho e da data de modificação, e enviam o snapshot
privado que você aprovou. Se você salvar outra edição local depois do pedido de aprovação, o Corta pede uma nova decisão;
os salvamentos durante um envio ficam pendentes. Depois de uma falha de conexão, a próxima edição ou envio reconecta, e um
envio que falhou mantém a decisão pendente. Depois de conectado,
uma operação que não terminou em 120 segundos é interrompida e o envio é oferecido de novo: uma conexão travada não
prende uma edição para sempre. Preserve as edições locais não decididas antes de apagar os dados do app. Veja
a [política de dados em repouso](../../SECURITY.md#5-data-at-rest) (em inglês).

**Conexão travada.** Após uma queda de rede, o `ssh` pode continuar rodando e a reconexão comum fica indisponível. **Forçar encerramento e reconectar ao host…**, no menu e na paleta de comandos, pede confirmação, encerra a conexão e executa o mesmo comando novamente. Tarefas remotas podem parar e a saída do painel é apagada.

Com `ProxyJump` ou `ProxyCommand`, a pergunta pode vir de um host intermediário. O título do diálogo informa isso e a orientação sobre a chave esclarece que a impressão digital não é a do destino. Confira quem pergunta antes de digitar a senha do destino. Cada etapa da conexão tem 30 segundos, sem contar o tempo com o diálogo de autenticação aberto. Depois é possível tentar novamente.

Você pode cancelar uma transferência até durante a verificação do destino. Se cancelar uma transferência que
já havia retomado, o arquivo parcial (`.corta-part`) será mantido. Ao clicar em **Tentar novamente** nessa linha,
o Corta compara os bytes salvos com o início do arquivo de origem antes de acrescentar dados. A comparação pode
demorar em arquivos grandes. Para retomar um envio, o Corta talvez precise ler o arquivo parcial no servidor.
Se o conteúdo for diferente, o arquivo parcial fica intacto. Inicie a transferência de novo e escolha
**Manter ambos** para salvar com outro nome ou **Substituir** para sobrescrever o arquivo parcial e começar do zero.

Se o Corta não conseguir substituir o arquivo no servidor nem restaurar o anterior, confira na mensagem de erro
os caminhos do arquivo anterior (`.corta-old-…`) e do novo (`.corta-part`). Faça um backup de cada um antes
de tentar novamente. Não apague nem sobrescreva nenhum dos dois.

Se o disco local não responder em cinco segundos, a linha falha e permite tentar de novo, enquanto a janela continua utilizável. Uma nova transferência do servidor que falhar exibe o erro e oferece de novo a decisão sobre o conflito, mantendo a cópia local. Uma edição salva durante esse download é preservada e pede nova aprovação.

<a id="images-in-the-terminal"></a>

## Imagens no terminal

Programas que falam o **protocolo de gráficos do kitty** podem mostrar imagens no meio do texto:

```sh
kitten icat --transfer-mode=stream picture.png
```

As imagens rolam com o texto, ficam no histórico e são removidas por Limpar tela ou Apagar histórico junto com o texto ao
redor. Dentro da região de rolagem de um programa — o painel de um programa em tela cheia, por exemplo —, uma imagem se
move com o texto da região e é cortada onde passa da borda dela. Uma imagem pode ter até 8192 pixels de lado e 16 milhões
de pixels no total. Outras ferramentas compatíveis com o protocolo, como `timg` ou `chafa`, também podem usá-lo, desde que
enviem a própria imagem: o Corta se recusa, por projeto, a ler um caminho de arquivo indicado por um programa, e animação
não é compatível. Uma imagem maior que o painel é reduzida para caber nele.

<a id="simulators"></a>

<a id="simuladores"></a>

## Criar um dispositivo e buscar apps

**Confira o destino.** A seleção é independente em cada janela. Trocar de dispositivo não interrompe a inicialização em andamento. Solte um `.app` de simulador ou um `.apk` do Android na prévia correspondente. O Corta instala o app e tenta abri-lo. Antes de desinstalar, confira nome, identificador e dispositivo. Os dados do app também serão excluídos.

Use o **Inspetor** para testar a aparência, o tamanho do texto ou uma localização simulada. Aguarde o fim da operação e confira o resultado no dispositivo. Em caso de falha, tente novamente.

Para criar um iPad, o Xcode selecionado precisa oferecer um runtime do iOS instalado e um modelo de iPad compatível.

No menu Visualização, escolha **Mostrar ou ocultar a barra de simuladores**. Selecione um dispositivo ou clique em **Novo Simulador**. No Android, confira o nível da API, a arquitetura e a variante da imagem.

Abra **Apps Instalados** com o dispositivo em execução e digite parte do nome ou identificador. Ao limpar a busca, o campo continua em foco. Após instalar um app, escolha **Atualizar lista de apps**.

<a id="the-command-palette"></a>

## A paleta de comandos

⇧⌘P abre a paleta de comandos: todos os comandos do Corta, pesquisáveis pelo nome, com o atalho ao lado. Digite algumas
letras e pressione Return. As letras correspondem em ordem, não necessariamente juntas (`spr` encontra Split Pane Right); o
nome de um grupo (`panes`) ou o nome de configuração de um comando (`new-tab`) também o encontram. Os comandos executados
recentemente aparecem primeiro. Clicar em outra janela fecha a paleta e deixa essa janela na frente. É o jeito mais rápido
de chegar aos comandos que não têm atalho padrão.

Os títulos agrupam os resultados. Quando as setas mudam a seleção, o Corta pede ao VoiceOver que anuncie o novo resultado e o atalho, se houver. O foco permanece no campo de busca.

<a id="macos-integration"></a>

## Integração com o macOS

- **Atalhos.** Duas ações: **Abrir janela do Corta** (opcionalmente numa pasta) e **Trazer janela do Corta para a frente**.
  Nenhuma delas executa um comando num shell.
- **Serviços.** O texto selecionado no terminal é oferecido ao menu **Serviços**.
- **Entrada de teclado segura.** **Shell ▸ Entrada de teclado segura** impede que outros aplicativos leiam suas teclas
  enquanto o Corta está na frente — para digitar senhas. Um cadeado na barra de título mostra quando ela está realmente ativa.
- **VoiceOver** lê o texto do terminal e acompanha o painel em foco.
- **Área de transferência a partir de programas.** Desativada por padrão. Com `allow-clipboard-write = true`, um programa —
  inclusive dentro do `tmux` ou via `ssh` — pode colocar texto na sua área de transferência (OSC 52). Nada pode lê-lo de volta.

<a id="speed-and-battery"></a>

## Velocidade e bateria

O Corta faz sozinho o que é rápido; nada aqui precisa de ajuste. Isto é o que ele faz, para você saber o que esperar.

- **Ao digitar, o Corta solicita a taxa de atualização máxima da tela.** Enquanto você digita, cola ou compõe com um método de entrada, o
  Corta pede a taxa de quadros máxima da tela — 120 Hz numa tela ProMotion — e a deixa baixar um segundo depois da última
  tecla. O Modo de Pouca Energia, uma janela inativa e a pressão térmica baixam o teto de novo quando você não está
  digitando; a pressão térmica crítica sempre baixa.
- **Tela cheia com um painel pode reduzir a latência no macOS 27 ou posterior.** O Corta então apresenta os quadros direto
  na tela, pulando o compositor do servidor de janelas: cerca de um quadro a menos da tecla à tela no Mac medido. Uma
  divisão, a barra de busca ou qualquer outra coisa desenhada por cima do texto traz o compositor de volta enquanto estiver
  visível. No macOS 26, todas as janelas usam o caminho de cópia pela fila clássica, como medida de compatibilidade contra
  uma falha do WindowServer (#380); os números de latência acima não foram medidos nesse sistema.
  (`CORTA_DIRECT_FULLSCREEN=0` no ambiente de inicialização desativa as mudanças de tela cheia, mas não o caminho de
  compatibilidade do macOS 26.)
- **Leitura e exibição têm ritmos próprios.** O leitor do PTY continua a análise enquanto a tela apresenta o estado mais recente no seu ritmo. [Performance §5.33](../../PERFORMANCE.md#533-terminal-v2-measurements) separa as medições da V2 por análise, entrada PTY e renderização.
- **Rolagem e programas em tela cheia só redesenham o que mudou.** vim, less, tmux e uma linha de status rolam deslocando o
  que já está desenhado.
- **O histórico é compactado na memória.** Com 100.000 linhas ao passar de 120 para 140 colunas, a mediana da memória física do processo de teste cinco segundos após a recompressão caiu de 277,0 para 10,7 MiB. O uso depende do texto e do tamanho da janela.
- **Ocioso é ocioso.** Um cursor piscando é animado pelo macOS em vez de redesenhado pelo Corta, um shell ocioso não causa
  despertares periódicos, e uma janela coberta ou minimizada para de desenhar por completo.
- **Painéis ocultos cedem a vez.** Dois segundos depois que um painel fica oculto — outra aba, uma janela minimizada —, a
  saída dele é lida com prioridade de segundo plano, para não competir com o que você está vendo. Nada se perde, e digitar
  ou colar nele restaura a prioridade total na hora.

[Performance](../../PERFORMANCE.md) (em inglês) tem as medições e como elas foram feitas.

<a id="settings-and-the-config-file"></a>

## Ajustes e arquivo de configuração

Nos Ajustes, busque uma chave, um atalho ou um rótulo em inglês ou chinês simplificado. Escolha um resultado para ir ao controle. Assim como `dangerous`, a opção antiga `paste-warning = always` avisa ao colar várias linhas ou conteúdo de risco.

Todos os ajustes ficam num único arquivo de texto, `~/.config/corta/config`. **Corta ▸ Ajustes…** (⌘,) edita esse mesmo
arquivo, e editá-lo à mão tem o mesmo suporte:

Os Ajustes são uma barra lateral de categorias, no mesmo arranjo dos Ajustes do Sistema:

- **Geral** ([Idioma do app](#language) · `app-language`) — o tamanho de novas janelas, restaurar janelas, confirmar o fechamento, notificações de tarefas longas e
  atualizações.
- **Aparência** — modo claro ou escuro, fonte, tamanho, prévia, forma e intermitência do cursor, barra de estado inferior e detalhes do host.
- **Temas** — temas de cada modo e editor gráfico.
- **Terminal** — histórico de rolagem e comandos, largura de caracteres, sinal sonoro, busca, sugestões e marcas, abertura de arquivos e integração do shell.
- **Teclado e mouse** — Usar Option como Meta, como os links abrem, o modificador que seleciona texto enquanto um programa
  controla o mouse, copiar ao selecionar e os modos e cores do indicador de fonte de entrada.
- **Atalhos** — a tecla de cada comando; uma seta de redefinição aparece ao lado dos que você mudou.
- **Conexões** — Conectar a um host e predefinições salvas.
- **Espaços de trabalho** — layouts salvos e projetos remotos.
- **Simuladores** — perfil de recursos do Android, limites de permissões da CLI e instruções opcionais para agentes.
- **Privacidade e Segurança** — gravação na área de transferência por programas (OSC 52), Entrada de teclado segura, o
  histórico de diretórios e os hosts recentes.

Esses controles editam o mesmo arquivo de configuração. As cores de temas personalizados podem ser editadas graficamente
ou pelo arquivo.

O botão de globo da barra de ferramentas da janela conecta a um host, para um terminal ou para os arquivos dele: uma folha
na janela com o host — pode ser um alias da configuração — e o usuário, a porta e a chave privada em **Avançado**; ela
sugere hosts recentes e configurados, e usuário, porta ou chave vazios respeitam a configuração do OpenSSH. A partir de
um painel remoto, oferece primeiro os arquivos desse host ([Trabalho remoto](#remote-work-ssh-and-sftp)).

```ini
theme = corta
appearance = auto
font-size = 14
scrollback-lines = 20000
notify-on-long-task = true
bind.equalize-panes = ctrl+cmd+e
```

A maioria dos ajustes vale na hora; alguns (tamanho da janela, tamanho do histórico) valem para a próxima janela ou sessão.
[Configuration](../../CONFIGURATION.md) (em inglês) lista cada chave, seu padrão e quando ela passa a valer.

<a id="keyboard-shortcuts"></a>

## Atalhos de teclado

Mude qualquer atalho com `bind.<command>` no arquivo de configuração; um valor vazio o remove, e a tecla passa a chegar ao
programa no terminal:

```ini
bind.equalize-panes = ctrl+cmd+e
bind.close =
```

Com `sequence.split-right = ctrl+cmd+k > r`, pressione no terminal ⌃⌘K e depois R em até 1,25 segundo. Esc cancela. A primeira combinação deve estar livre e incluir ⌘. ⌘D continua funcionando. A composição de texto e o modo de cópia pelo teclado têm prioridade.

**Ajuda ▸ Atalhos de teclado** mostra os que estão valendo em colunas alinhadas; comandos sem atalho aparecem como
**Não definido**. O menu de contexto do terminal mostra os mesmos atalhos configurados.

O menu **Shell** mantém à mão dividir, reabrir e Limpar tela. As outras ferramentas estão agrupadas em **Mover foco**,
**Comandos e saída**, **Diretório de trabalho**, **Layout dos painéis** e **Terminal e conexão**.

Os padrões, nesta versão — [Keyboard shortcuts](../../CONFIGURATION.md#5-keyboard-shortcuts) (em inglês) é a lista de referência:

| Comando | Atalho |
| --- | --- |
| Nova janela / Nova aba | ⌘N / ⌘T |
| Nova janela privada | ⇧⌘N |
| Acesso rápido… | ⇧⌘J |
| Ir para o próximo painel em espera | ⌥⌘J |
| Fechar | ⌘W |
| Dividir painel à direita / para baixo | ⌘D / ⇧⌘D |
| Mover foco | ⌥⌘ + seta |
| Redimensionar painel | ⌃⌘ + seta |
| Ampliar painel | ⇧⌘↩ |
| Reabrir painel fechado | ⇧⌘T |
| Aumentar / Reduzir / Tamanho real | ⌘= / ⌘− / ⌘0 |
| Buscar… / Buscar próxima / Buscar anterior | ⌘F / ⌘G / ⇧⌘G (Buscar próxima e anterior são fixos) |
| Copiar / Colar / Selecionar tudo | ⌘C / ⌘V / ⌘A |
| Rolar uma página / até o topo ou o final | ⇧PageUp, ⇧PageDown / ⇧Home, ⇧End |
| Comando anterior / próximo | ⌘↑ / ⌘↓ |
| Comando anterior / próximo com falha | ⇧⌘↑ / ⇧⌘↓ |
| Exportar texto… | ⇧⌘S |
| Limpar tela | ⌘K |
| Ajustes… | ⌘, |
| Alternar espaço de trabalho… | ⌥⌘P |
| Voltar ao espaço de trabalho anterior | ⌥⌘B |
| Paleta de comandos… | ⇧⌘P |

Todos os outros comandos — Equalizar painéis, Apagar histórico, Redefinir terminal, Explorar arquivos remotos…, os
comandos de saída e de diretório de trabalho — não têm tecla padrão e estão a uma busca de distância na paleta de
comandos. [Keyboard shortcuts](../../CONFIGURATION.md#5-keyboard-shortcuts) (em inglês) tem a tabela completa com o nome
`bind.` de cada comando.

<a id="when-something-goes-wrong"></a>

## Quando algo dá errado

A [Solução de problemas](TROUBLESHOOTING.md) cobre o que você vê quando algo falha e como resolver — um download que
o macOS não abre, uma fonte recusada, um atalho que não faz nada. [Features and limitations](../../FEATURES.md) (em inglês)
lista o que o Corta ainda não faz. Relate qualquer outra coisa em
[GitHub Issues](https://github.com/noah-qin/Corta/issues/new/choose). Para perguntas de uso, vá a
[Discussions → Q&A](https://github.com/noah-qin/Corta/discussions/categories/q-a), ou pergunte em `#help` no
[Discord](https://discord.gg/QNdWfdwr7j).

<a id="coding-agent-state-and-program-notifications"></a>

## Estado de agentes de código e notificações de programas

No menu Shell, envie a seleção ou a saída do último comando ao painel do agente. “Body only” remove o cabeçalho de origem incluído por padrão. Os caminhos no texto permanecem. Pressione Return para adicionar o texto ao rascunho e ⌘Return para colá-lo na entrada do agente. Confirme o envio no próprio agente.

Se você cancelar a colagem ou a fila a recusar, reabra o campo de composição no mesmo painel. Se já houver outro rascunho, acrescente o texto pendente ao final e confira antes de pressionar ⌘Return novamente.

**Hoje o Claude Code é a única ferramenta de linha de comando com integração dedicada do estado das tarefas.** Ele foi
desenvolvido e validado com o **Claude Code 2.1.310** instalado no macOS arm64; isso não é garantia de compatibilidade com
todas as versões do Claude. Codex, Gemini CLI, pi, Kimi, Grok Build, Qwen Code, OpenCode e Aider não têm adaptador dedicado
no Corta. Os protocolos genéricos de notificação e progresso continuam disponíveis para qualquer programa; detectar o
processo não é uma integração completa de agente. Veja o
[escopo de compatibilidade e os limites da verificação](../../CONFORMANCE.md#cli-signal-compatibility) (inglês).
Nos testes, o Codex 0.166.0 informou seu estado pelo analisador genérico.

Por padrão, os painéis de agentes distinguem na aba Trabalhando (cor de destaque), Aguardando sua resposta (laranja),
Concluído (verde), Falhou (vermelho), Ocioso (cinza) e Estado desconhecido (um ponto cinza vazado). Ocioso quer dizer que
nenhuma rodada ativa foi informada, inclusive antes de o trabalho começar ou depois que ele para; só um `done` explícito quer
dizer conclusão. Um anel de progresso segue os relatórios OSC 7501 ou OSC 9;4. O Dock conta os painéis aguardando e mostra o
progresso geral. Abra a paleta de comandos ou **Janela → Agentes** para encontrar cada painel de agente em todas as janelas;
escolher um item dá foco a ele. Na paleta, os agentes aparecem primeiro ao navegar e depois dos comandos que combinam ao
buscar, e o Return continua executando o comando destacado: vá até um agente com as setas para pular para ele. Vários agentes
num painel aparecem pelo estado mais urgente. Estado e nome do aplicativo são informados pelo próprio programa; não são
identidades verificadas. Metadados genéricos OSC 21337 podem acrescentar ao estado atual uma cor de indicador e um rótulo
quando o título da tarefa está vazio. Sem estado de tarefa, o rótulo continua Estado desconhecido. `status-color` fica
guardado só como metadado; o texto das abas e menus nativos usa a cor do sistema. O Claude Code 2.1.310 não ativa esse canal
de metadados.

A sondagem de estado OSC 7501 do Claude Code não precisa de ajuste numa sessão interativa comum. Ela exige o Claude Code
2.1.295 ou posterior; a referência verificada pelo Corta é 2.1.310, não toda essa faixa de versões. O estado não atravessa o
tmux ao ativar `allow-passthrough`: o próprio Claude sonda o tmux. As sessões em segundo plano do Claude não informam OSC 7501
mesmo quando anexadas; isso é diferente de um painel oculto do Corta rodando uma sessão interativa. Remova
`CLAUDE_CODE_DISABLE_TERMINAL_TITLE` para permitir a sondagem e os relatórios. Veja os
[requisitos de terminal da Anthropic](https://code.claude.com/docs/en/terminal-config#see-session-status-in-your-terminal).
Quando um painel oculto do Corta pede permissão, faz uma pergunta ou precisa de login, o Corta publica uma mensagem fixa.
Para o texto do próprio Claude Code, defina o `preferredNotifChannel` dele como `ghostty` (OSC 777), `iterm2` (OSC 9) ou
`kitty` (OSC 99) no `settings.json` do Claude ou em `/config` → Local notifications. `auto` não escolhe um canal de
mensagens para o Corta. `terminal_bell` envia BEL, `iterm2_with_bell` acrescenta BEL ao OSC 9, e `notifications_disabled`
desativa o canal de notificações do Claude, mas não os avisos 7501 do Corta. O Corta continua se identificando como Corta.
Esses detalhes específicos do Claude se baseiam na versão de referência verificada; a disponibilidade depende da versão
instalada. Os avisos explícitos de permissão do Claude costumam esperar uns seis segundos sem digitação; os lembretes de
conclusão costumam esperar uns 60 segundos e exigem que nenhum agente em segundo plano esteja rodando. Eles são separados
dos relatórios de estado imediatos. Veja o [momento das notificações](https://code.claude.com/docs/en/hooks#notification).
Entender OSC 9;4 não significa que o Claude envie progresso no Corta: o canal de progresso do 2.1.310 exige
`terminalProgressBarEnabled` e um terminal que ele reconheça como compatível; a identidade normal do Corta não é escolhida.

Programas sem suporte a estado são detectados pelo nome do processo em primeiro plano (claude, claude-code, codex, gemini,
aider, opencode); acrescente nomes com `agent-processes = my-agent,another-agent`. Esses painéis mostram Estado desconhecido
enquanto o processo está ativo: saída e redesenho do prompt não provam que uma tarefa está andando. Voltar ao shell ou uma
saída limpa do processo significa Ocioso, não Concluído; uma saída com falha conhecida significa Falhou. Notificações e BEL
pedem atenção sem mudar o estado da tarefa. Silêncio sozinho não significa conclusão. O ajuste existente do BEL (sonoro /
visual / mudo) não muda. Um limite de comando do shell informado também encerra estado e progresso desatualizados quando uma
ferramenta que travou não consegue limpá-los. O status de saída 130 (ou uma sessão iniciada diretamente que termina por
SIGINT) significa interrompido / Ocioso, não Concluído; outras saídas diferentes de zero conhecidas significam Falhou. Um novo
comando informado apaga o resumo antigo. Sem um limite do shell ou o fim da sessão, o Corta não consegue detectar uma falha
silenciosa só pela saída.

`agent-status = false` esconde os indicadores de estado e a lista. `notify-from-programs = false` desativa os avisos de
programas e de atenção dos agentes. Mensagens de programas aparecem como mensagens do painel sob o nome do painel no Corta,
limitadas e limpas, e agrupadas em no máximo uma entrega a cada cinco segundos por painel. Enquanto um painel continua num
estado bloqueado informado, um aviso de programa atrasado não alerta de novo por uma espera já anunciada. Um aviso que chega
antes da primeira entrega pode fornecer a própria mensagem no lugar. É preciso a permissão de notificações do macOS; ative
**Indicador no ícone do app** nos ajustes de notificações do app para a contagem no Dock. A Central de Notificações pode
guardar o texto e mostrá-lo na tela bloqueada. Clicar dá foco ao painel; fechar ou reiniciar o painel cancela os avisos de
programa pendentes. Sair de um episódio bloqueado cancela o aviso fixo de atenção dele, enquanto mensagens independentes de
programas mantêm a própria vida útil. O BEL não pode substituir um texto de programa pendente nem alertar de novo por uma
espera anunciada. A visibilidade é verificada de novo antes do envio; a entrega depois do envio fica a cargo do macOS.

<a id="programs-using-osc-extensions"></a>

## Programas que usam extensões OSC

Use o `imgcat picture.png` do iTerm2 (ou um GIF animado) para mostrar uma imagem embutida; GIFs mostram o primeiro quadro.
Tamanhos em células, pixels, porcentagem e automáticos são aceitos, com a proporção mantida por padrão. As imagens rolam com
o texto; Apagar histórico remove as que estão no histórico. Downloads de arquivos são recusados.

A integração com o shell do VS Code usa os mesmos registros de prompt e de comandos que os hooks do Corta. Os relatórios de
host e diretório do iTerm2 são apenas informativos para hosts remotos. Programas do kitty podem definir cores e formatos do
ponteiro; passar sobre um link continua mostrando uma mão. Gravações na área de transferência por OSC 52, iTerm2 Copy ou o
subconjunto só de texto do OSC 5522 do kitty exigem `allow-clipboard-write = true`; leituras são sempre recusadas.

`printf '\e]1337;RequestAttention=once\a'` faz o ícone do Dock pular quando o Corta não está ativo. `yes` continua pedindo
atenção até ele ser ativado, `no` cancela e `fireworks` se comporta como `once`. Programas não podem trazer a janela para a
frente. A [tabela de veredictos OSC](../../CONFORMANCE.md#osc-verdict-table) (inglês) registra cada família suportada,
ignorada e recusada.
