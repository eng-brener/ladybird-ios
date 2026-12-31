# Ladybird para iOS

> Projeto **não oficial** e em desenvolvimento, sem ligação com o projeto Ladybird. Ainda não foi testado em um iPhone real.

Navegador nativo para iPhone e iPad com o motor do [Ladybird](https://github.com/ladybirdbrowser/ladybird): o HTML, o CSS e o
JavaScript rodam no motor dele (LibWeb e LibJS), sem o WebKit da Apple. A interface é UIKit. O resultado é um IPA **não
assinado**, pensado para o LiveContainer, e funciona **sem JIT**.

O próprio Ladybird ainda é pré-alfa: há sites que não funcionam bem.

## Baixar

O IPA está em [Releases](https://github.com/eng-brener/ladybird-ios/releases).

## Compilar

É preciso um Mac com Xcode e: `brew install cmake ninja nasm autoconf autoconf-archive automake libtool rustup`.

```sh
git submodule update --init --depth 1 upstream
scripts/sync.sh              # Ladybird fixado + nossas mudanças
scripts/build.sh device      # dist/Ladybird-<versão>-unsigned.ipa
scripts/build.sh simulator   # build/iphonesimulator/Ladybird.app
```

A primeira vez compila também as bibliotecas de terceiros (Skia, ANGLE, FFmpeg, ICU…), com cache em `build/vcpkg-cache`.

### Sem um Mac

O workflow `IPA` compila em um Mac do GitHub, e o IPA fica nos artefatos da execução:

```sh
gh workflow run ipa.yml
gh run download <execução>
```

Se uma execução passar do limite de seis horas, rode de novo: a próxima continua de onde ela parou.

### Instalar

O IPA sai sem assinatura nenhuma, também nas bibliotecas de dentro dele. Importe-o no LiveContainer, ou assine-o com a ferramenta
que preferir. Exige iOS 17.4 ou mais novo e um aparelho arm64.

As bibliotecas em `Frameworks` também precisam ser assinadas. Se o app mostrar "O navegador não pôde iniciar. posix_spawn: Exec
format error", o provável é que elas não foram.

### Testar

```sh
scripts/build.sh simulator
scripts/test.sh <UDID>       # um simulador de `xcrun simctl list devices`
```

`ios/tests` controla o app como um usuário: toques, teclado, diálogos, menus, rolagem, muitas abas, rotação e segundo plano. As
páginas do teste vêm de um servidor local. As capturas de tela ficam em `build/test/shots`.

## Puxar as atualizações do Ladybird

```sh
scripts/sync.sh --update     # master mais novo + nossas mudanças
scripts/build.sh device
git add upstream && git commit
```

Sem argumento, `sync.sh` volta à versão fixada pelo repositório; com um commit, usa esse. Ele se recusa a rodar se houver em
`upstream/` edições que não estão em `patches/`.

O `sync.sh` faz três coisas em `upstream/`:

1. põe a versão pedida do Ladybird;
2. roda `scripts/transform.py`, a parte mecânica do port: o que o Ladybird restringe ao macOS passa a valer para iOS. Não gera
   conflitos, pois é refeita a cada versão;
3. aplica `patches/`, o que foi mudado à mão.

Se um patch conflitar, o script diz qual. Resolva os marcadores em `upstream/`, rode `scripts/save-patches.sh` e compile. O mesmo
vale para mudar qualquer coisa no motor: edite em `upstream/`, compile e rode `scripts/save-patches.sh`. As edições ficam em
`patches/`; o submódulo continua apontando para um commit do próprio Ladybird.

## Como funciona

| Onde | O quê |
| --- | --- |
| `ios/app` | O app: interface (`BrowserViewController`, `PageView`, `TabsViewController`) e a ponte com o motor (`Engine`) |
| `ios/app/InProcess*` | Processos auxiliares dentro do app |
| `ios/port` | Implementações para iOS de partes que o Ladybird só tem para macOS |
| `ios/cmake`, `ios/vcpkg` | Compilação |
| `patches`, `scripts` | Mudanças no Ladybird e atualização |

O Ladybird usa vários processos (página, rede, imagens, composição…). Um app de iOS não pode criar processos, então cada
auxiliar vira uma biblioteca em `Ladybird.app/Frameworks`, cujo `main()` roda em uma thread. Cada instância carrega sua própria
cópia da biblioteca e tem assim suas próprias variáveis globais.

O auxiliar das páginas é o único com várias instâncias que vêm e vão. Quando uma termina, `InProcessHelper.c` para as threads dela,
devolve a memória e os arquivos abertos e restaura as variáveis globais; a próxima página reaproveita a mesma biblioteca.

O heap de JavaScript precisa ficar nos primeiros endereços da memória. O app reserva até 1 GiB deles ao abrir e dá de 64 a
512 MiB a cada página, que os devolve quando termina.

Um app de iOS tem pouco espaço de endereços, e todas as abas dividem o mesmo. Por isso as reservas de memória do motor são menores
do que no macOS, e só a aba visível e até 3 outras ficam carregadas, em geral. As demais são descartadas e recarregam quando você
volta a elas. Abas que ainda carregam ou tocam som, por exemplo, esperam; com pouca memória, o app descarta todas as que puder.

## Limitações

- **Não há isolamento entre páginas**, e se um auxiliar falha, o app inteiro fecha. É menos seguro do que um navegador comum.
- Sem JIT, nem de JavaScript nem de WebAssembly: páginas pesadas ficam mais lentas.
- O heap de JavaScript de cada aba tem no máximo 512 MiB, e menos quando falta espaço de endereços. Páginas muito grandes podem
  falhar.
- Uma aba descartada recarrega do servidor, e o que só existia na página se perde.
- Só foi testado no simulador até agora, **não em um aparelho nem no LiveContainer**.
