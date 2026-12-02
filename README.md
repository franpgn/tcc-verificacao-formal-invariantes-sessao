# Verificação formal de invariantes de sessão em *data grids*: parte prática

Este repositório guarda a parte prática do Trabalho de Conclusão de Curso **"Verificação formal de invariantes de
sessão em data grids: replicação assíncrona, failover e controle orientado a SLO"**, de Francesco Pagani Galvão,
Bacharelado em Engenharia de Computação da Universidade Federal do Pampa (UNIPAMPA, Campus Bagé), com orientação do
Prof. Dr. Leonardo Bidese de Pinho.

Aqui estão a especificação TLA+ e os registros do TLC, o programa de carga com o controlador do *cluster*, a extensão
do servidor Infinispan com a política de fusão própria, a configuração do *cluster* de três nós, os injetores de falha,
os orquestradores das campanhas, a análise estatística e os guias de reprodução. A monografia, que descreve o protocolo
de cada campanha e os resultados, fica fora daqui.

O objetivo deste README é permitir que outra pessoa, em outra máquina, rode os mesmos testes do trabalho e chegue aos
resultados que ele relata. O resumo em inglês está no fim (seção 11).

## Sumário

1. [Versão de referência](#1-versão-de-referência)
2. [Dados brutos](#2-dados-brutos)
3. [Mapa do repositório](#3-mapa-do-repositório)
4. [Experimentos relatados e onde reproduzir cada um](#4-experimentos-relatados-e-onde-reproduzir-cada-um)
5. [Níveis de reprodução](#5-níveis-de-reprodução)
6. [Versões](#6-versões)
7. [Armadilhas conhecidas](#7-armadilhas-conhecidas)
8. [Parâmetros do desenho de referência (T1 a T22)](#8-parâmetros-do-desenho-de-referência-t1-a-t22)
9. [Bateria de junho (histórica)](#9-bateria-de-junho-histórica)
10. [Licença e como citar](#10-licença-e-como-citar)
11. [Summary in English](#11-summary-in-english)

## 1. Versão de referência

- Este repositório traz a versão final da parte prática num único *commit*. O histórico de desenvolvimento não o
  acompanha, e os identificadores de *commit*, de ramo e de *tag* citados em comentários, roteiros e saídas brutas se
  referem a esse histórico.
- A avaliação principal do controlador rodou numa versão anterior do código (*commit* `4b96798` do histórico). As
  campanhas de escala e de regravação vieram depois e acrescentaram funções ao programa de carga e aos orquestradores.
- A especificação TLA+ de `spec/` tem o desempate de `ts` e a variante `MesclarJoin`. A avaliação usou a especificação
  anterior, sem o desempate. As revisões usadas nas rodadas do TLC estão em `spec/revisoes/`, e os roteiros as leem de
  lá (ver o `LEIAME.md` da pasta).
- Repositório público: `https://github.com/franpgn/tcc-verificacao-formal-invariantes-sessao`.
- Os documentos internos de planejamento, de pré-registro, de validação e os relatórios de etapa citados em alguns
  comentários e guias não acompanham este repositório. O protocolo de cada campanha e os resultados estão descritos
  na monografia.

## 2. Dados brutos

Os dados brutos das campanhas na máquina virtual (calibração, recalibração, nova medição de referência e avaliação,
cerca de 250 MB só na avaliação) **não são publicados**. Ficam com o autor, identificados por SHA-256. A análise roda
sobre os dados que o leitor gerar com os roteiros deste repositório. Para comparar, os valores de referência estão:

- verificação formal: nos próprios registros do TLC em `runs/tlc/` (estes são publicados) e na Seção 5.1 da monografia;
- avaliação do controlador: no Capítulo 6 da monografia.

Os arquivos de **entrada** da avaliação estão publicados, porque são parâmetros e não dados brutos:
`cluster/avaliacao/entradas/` traz o arquivo de parâmetros da campanha, o do controlador, as duas referências de p99
e a matriz, com `SHA256SUMS` (os mesmos SHA-256 citados em `docs/reproducao/06-avaliacao-controlador.md`), e
`cluster/avaliacao/derivacao/`
traz a derivação da recalibração da qual eles saíram. O caminho de uma recalibração até essas entradas está em
`docs/reproducao/04-calibracao-s3.md`; o gerador, aplicado à derivação publicada, reproduz as entradas byte a byte.

## 3. Mapa do repositório

| Pasta | Conteúdo |
|---|---|
| `spec/` | Especificação TLA+: `SessionStore.tla` (modelo e invariantes I1 a I6), `MCSession.tla` (limites, simetria, propriedades por réplica, cenário semeado), `MCFifo.tla` (controle FIFO), `MCSessionJoin.tla` (fusão pelo máximo); configurações `MC-*.cfg`; roteiros `run-tlc*.sh`; planos `b45-plano.tsv` e `join-plano.tsv`; teste estrutural `test-mcsessionjoin.sh`; revisões anteriores usadas pelo TLC em `revisoes/` |
| `runs/tlc/` | Registros brutos de todas as rodadas do TLC (`.cfg`, `.out`, `.meta`, `resumo*.tsv`, estados dos roteiros) e a auditoria `audit-b32/` |
| `runs/` (demais) | Saídas versionadas de *smokes*, integrações e da bateria de junho (os CSV de eventos ficam fora do Git); *scripts* e testes da verificação dos injetores na VM em `runs/gate-b29/`, `runs/gate-netdegrade/`, `runs/vm-s2-2026-10-27/` a `runs/vm-s7-2026-11-04/` e `runs/ensaio-f1-silencioso-2026-11-04/` |
| `workload/` | Programa de carga em Java 17 (Maven). Pacote `br.unipampa.tcc.session` (68 classes: operações, cenários S1, S2 e S3, auditor, sondas, varredura, convergência, atuador REST) e pacote `br.unipampa.tcc.controle` (45 classes: núcleo de decisão do controlador, janelas, trilhas JSONL) |
| `extensao-servidor/` | Extensão do Infinispan com a política de fusão própria (`PoliticaFusaoSessoes`), montada em `server/lib` dos três nós |
| `cluster/` | `podman-compose.yml` (XML com os *caches*, usado na nova medição de referência), `podman-compose-sem-caches.yml` (XML sem *caches* e a extensão montada, usado na calibração e na avaliação), `jgroups-tcp.xml` (TCPPING), `caches/*.json` (os seis *caches* e a variante A1), `controlador/controlador-calibracao-s3.json`, `log/loggers-avaliacao.tsv`; `avaliacao/entradas/` (as cinco entradas da avaliação, com `SHA256SUMS`) e `avaliacao/derivacao/` (a derivação da recalibração da qual elas saíram) |
| `scripts/` | Injetores (`inject-crash.sh` F1, `inject-partition.sh` F2, `inject-jitter.sh` F3, `inject-netdegrade.sh` F4), orquestradores (`run-campanha-s3.sh`, `run-rebaseline.sh`, `run-baseline.sh` de junho), matrizes (`campanha_s3_matriz.py`, `rebaseline_matriz.py`), conferidores, amostrador e vigia h4, coletor de recursos, criação de *caches* e auditoria do TLC; a maioria dos `*.sh` tem um `*.test.sh` ao lado |
| `analysis/` | Análise em Python: `comparar_bracos.py` (avaliação), `energia_proxy.py`, `fases.py`, `apuracao_v.py`, `calibracao_s3.py` (derivação), `rebaseline.py`, `h4.py`, `poder.py`, os de junho (`percentis.py`, `bootstrap_ic.py`, `compare_scenarios.py`) e os testes `test_*.py` |
| `docs/` | Contratos de formato das saídas (`contrato-*.md`), configuração do Infinispan (`configuracao-infinispan.md`), degradação de rede (`degradacao-de-rede.md`) e o teste de uma VM nova (`checklist-vm-nova.md`) |
| `docs/reproducao/` | Guias de reprodução por experimento, com os comandos deste README em detalhe |

## 4. Experimentos relatados e onde reproduzir cada um

| # | Experimento | Guia | Onde está o valor de referência | Custo aproximado |
|---|---|---|---|---|
| 1 | Verificação TLC (todas as famílias) | [`docs/reproducao/01-verificacao-tlc.md`](docs/reproducao/01-verificacao-tlc.md) | `runs/tlc/`; monografia, Seção 5.1 | de segundos (traços com 1 *worker*) a ~4,5 h por família; ~12 h somando todas |
| 2 | Verificação dos injetores na VM, sem carga | [`docs/reproducao/03-injetores-na-vm.md`](docs/reproducao/03-injetores-na-vm.md) | `runs/gate-b29/`, `runs/gate-netdegrade/`, `runs/vm-s*` | 1 a 2 h |
| 3 | Calibração do cenário S3 (recalibração com a carga L+) | [`docs/reproducao/04-calibracao-s3.md`](docs/reproducao/04-calibracao-s3.md) | derivação W = 4 s, kLag = 1 em `cluster/avaliacao/derivacao/`; monografia, Quadro 5 | ~4,5 h na VM |
| 4 | Nova medição de referência (S1/S2, executada só em parte) | [`docs/reproducao/05-nova-medicao-referencia.md`](docs/reproducao/05-nova-medicao-referencia.md) | não usada como resultado na monografia | piloto ~1,3 h; cada noite ~6,4 h |
| 5 | Avaliação do controlador (fatorial na F2 e células descritivas) | [`docs/reproducao/06-avaliacao-controlador.md`](docs/reproducao/06-avaliacao-controlador.md) | monografia, Seção 6.4 | ~11 h de coleta na VM |
| 6 | Análise oficial, dos brutos às tabelas | [`docs/reproducao/07-analise-oficial.md`](docs/reproducao/07-analise-oficial.md) | monografia, Seção 6.4 | minutos (duração não registrada) |
| 7 | Bateria de junho (S1/S2 × F1/F3) | seção 9 | só histórica | — |

A preparação da VM, comum aos itens 2 a 5, está em [`docs/reproducao/02-maquina-virtual.md`](docs/reproducao/02-maquina-virtual.md).
O teste de uma VM nova, com os testes mínimos em ordem, está em [`docs/checklist-vm-nova.md`](docs/checklist-vm-nova.md).

## 5. Níveis de reprodução

Do mais barato ao mais caro. Cada nível depende só dos anteriores.

### A. Sem VM: verificação formal e suítes de teste

Requisitos: Git, JDK 17, Maven 3.8 ou mais novo, Python 3.12 com numpy e scipy, e o `tla2tools.jar`. Funciona em
Linux e no Git Bash do Windows. **O `tla2tools.jar` não está no repositório.** Use o da versão 1.7.4 das TLA+ Tools
(TLC2 2.19, revisão `5a47802`, SHA-256 `936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`). Os roteiros
`spec/run-tlc*.sh` e `spec/test-mcsessionjoin.sh` o procuram em `$TLA_TOOLS` e, sem ela, em `../_tools/tla2tools.jar`
(pasta irmã do clone).

```bash
git clone https://github.com/franpgn/tcc-verificacao-formal-invariantes-sessao.git tcc
cd tcc
mkdir -p ../_tools && curl -L -o ../_tools/tla2tools.jar \
  https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar
sha256sum ../_tools/tla2tools.jar     # 936a2620...
# os roteiros usam $TLA_TOOLS ou, sem ela, ../_tools/tla2tools.jar; e $JAVA ou, sem ela, o java do PATH

# TLC: um traço mínimo do desempate (1 worker, segundos) numa pasta de saída nova
B45_RUNS=$HOME/repro-tlc/runs/tlc REV_DEPOIS=a2ce4c9 REV_FIFO=8f25803 bash spec/run-tlc-b45.sh '^d-inv1-tiny-I(1|2)$'
grep -E 'd-inv1-tiny-I(1|2)\b' runs/tlc/b45-inv-w1/resumo.tsv       # referência: VIOLADA, traço de 4 e de 3 estados
JOIN_RUNS=$HOME/repro-tlc/runs/tlc bash spec/run-tlc-join.sh '^jr-particao-r2c2r3-I1MJ-inv$'
bash spec/test-mcsessionjoin.sh                                      # 0 falhas

# Suítes (contagens medidas nesta versão)
(cd extensao-servidor && mvn -q test)                                # 47 testes, 0 falhas
(cd workload && mvn -q -T1 clean test)                               # 1296 testes, 0 falhas, 2 pulados (~5 min)
python3 -E -P -m unittest discover -s analysis                       # 563 OK, 1 pulado (~90 s)
python3 -I -m unittest discover -s scripts -p "test_*.py"            # 227 OK, 1 pulado (~50 s)
bash scripts/inject-crash.test.sh        # 141 PASS
bash scripts/inject-partition.test.sh    # 140 PASS, 2 SKIP
bash scripts/inject-netdegrade.test.sh   # 298 PASS, 1 SKIP (~3 min)
bash scripts/inject-jitter.test.sh       # 35 PASS
bash scripts/cria-caches.test.sh         # 27 PASS
bash scripts/ajusta-log.test.sh          # 36 PASS
bash scripts/collect-resources.test.sh   # 196 PASS
bash scripts/amostrador-infra.test.sh    # 83 PASS
bash scripts/vigia-h4.test.sh            # 21 PASS
bash scripts/run-rebaseline.test.sh      # 130 PASS (~15 min)
bash scripts/run-campanha-s3.test.sh     # 977 PASS, medido antes desta exportação (~2,8 h; rodar sozinha na máquina)
# e as dos *scripts* da verificação dos injetores na VM (runs/gate-b29, runs/vm-s4..s7, ensaio do F1): guia 03, seção 5
```

As famílias completas do TLC, com os planos `spec/b45-plano.tsv` e `spec/join-plano.tsv`, a forma de comparar com
`runs/tlc/` e a auditoria com `scripts/audit_tlc_runs.py` e `scripts/audit_tracos.py`, estão em
`docs/reproducao/01-verificacao-tlc.md`.

### B. Criar a VM e instalar as ferramentas

VM de referência: **Ubuntu Server 24.04 LTS, 4 vCPU, 8 GB de RAM fixa, disco de 40 GB**. O hipervisor usado foi o
Hyper-V (geração 2, *Default Switch*). Passo a passo, com notas para VirtualBox e KVM/virt-manager, em
`docs/reproducao/02-maquina-virtual.md`. O essencial dentro da VM:

```bash
sudo apt update && sudo apt -y upgrade        # se o kernel mudou, reiniciar antes de seguir
sudo apt install -y git curl tmux openjdk-17-jdk maven python3 python3-venv python-is-python3 \
  podman podman-compose netavark aardvark-dns iproute2 iputils-ping util-linux \
  linux-modules-extra-$(uname -r)
sudo modprobe sch_netem && lsmod | grep sch_netem
IF=$(ip route show default | awk '{print $5; exit}'); echo "$IF"    # a interface da VM; não assumir eth0
sudo tc qdisc add dev "$IF" root netem delay 10ms && sudo tc qdisc show dev "$IF" && sudo tc qdisc del dev "$IF" root
sudo podman info --format '{{.Host.NetworkBackend}}'                 # esperado: netavark
```

O `tc ... netem` precisa ser aceito. É o motivo de existir a VM: o kernel do WSL2 não tem o `sch_netem`.

### C. Subir o *cluster* e rodar os testes mínimos

Na VM, com o repositório clonado (nível A) e as ferramentas do nível B. A sequência completa, com o resultado
esperado e o tempo de cada passo, está em `docs/checklist-vm-nova.md`. Os comandos principais:

```bash
cd ~/tcc
# 1. construir o programa de carga e a extensão (o compose monta o JAR da extensão; sem ele o "up" falha)
mvn -q -f workload/pom.xml -DskipTests package
mvn -q -f extensao-servidor/pom.xml -DskipTests package

# 2. subir os três nós (isn1 a isn3), Podman rootful
sudo podman-compose -f cluster/podman-compose-sem-caches.yml up -d
for p in 11222 11223 11224; do curl -s -m 3 --digest -u admin:infinispan \
  "http://127.0.0.1:$p/rest/v2/cache-managers/default/health" | tr -d ' \n' \
  | grep -o '"health_status":"[A-Z_]*","number_of_nodes":[0-9]*'; done   # 3 vezes HEALTHY com 3 nós

# 3. criar os seis caches pela REST, com o sessions-async na regra de fusão A1
T1=$(mktemp -d); cp cluster/caches/*.json "$T1"/; cp cluster/caches/sessions-async-a1.json "$T1"/sessions-async.json
CRIA_CACHES_SENHA=infinispan bash scripts/cria-caches.sh --url http://127.0.0.1:11222 \
  --conferir http://127.0.0.1:11222,http://127.0.0.1:11223,http://127.0.0.1:11224 --dir "$T1" \
  sessions counters sessions-async counters-async canario canario-async; echo "rc=$?"   # rc=0
for n in isn1 isn2 isn3; do echo "$n $(sudo podman logs $n 2>&1 | grep -c 'A1-POLITICA carregada')"; done  # >= 1

# 4. um smoke de cada injetor (PODMAN="sudo podman": cluster rootful); entre um e outro, esperar o passo 2 dar
#    de novo HEALTHY com 3 nós (a fusão depois da F2 leva ~46 s; a volta depois da F1, ~1 min)
mkdir -p ~/smoke/s3
PODMAN="sudo podman" bash scripts/inject-jitter.sh --node isn2 --duration 20
PODMAN="sudo podman" bash scripts/inject-partition.sh --minority isn3 --duration 90 --marker ~/smoke/f2.txt
PODMAN="sudo podman" bash scripts/inject-netdegrade.sh --target isn3 --severity N3 --duration 60 --marker ~/smoke/f4.txt
PODMAN="sudo podman" bash scripts/inject-crash.sh --node isn2 --duration 60 --marker ~/smoke/f1.txt

# 5. execução curta do cenário S3 em DIST_ASYNC, com a carga L+ da avaliação
java -jar workload/target/session-workload-0.1.0-SNAPSHOT.jar --scenario S3 --replication async \
  --duration 120 --warmup-min-sec 20 --rep 1 --seed 800100 \
  --servers 127.0.0.1:11222,127.0.0.1:11223,127.0.0.1:11224 --csv-dir ~/smoke/s3 \
  --s3-users 40 --s3-think-ms 500 --s3-session-median-sec 10 --s3-logout-prob 0.9 --s3-admin-mean-sec 5
```

### D. Campanhas na VM

Cada campanha teve protocolo fixado antes da coleta (descrito na monografia), matriz sorteada com semente, orquestrador com confirmação digitada no
terminal (o GO), critérios de recusa por execução e regras de parada. O orquestrador da calibração e da avaliação é
`scripts/run-campanha-s3.sh`; o da nova medição de referência é `scripts/run-rebaseline.sh`. Ambos rodam dentro da VM,
em `tmux`, contra o Podman do *root*, com `sudo` sem senha e com o amostrador h4 (`scripts/amostrador-infra.sh`) já
iniciado. O orquestrador da avaliação recria o *cluster*, cria os *caches* e liga o coletor de recursos
(`scripts/collect-resources.sh`) em cada execução.

Entradas da avaliação: as cinco oficiais estão em `cluster/avaliacao/entradas/`. A matriz se regenera pela semente e
dá o mesmo SHA-256 (`406a845c…`):

```bash
(cd cluster/avaliacao/entradas && sha256sum -c SHA256SUMS)
python3 -I scripts/campanha_s3_matriz.py gerar --modo fatorial \
  --nucleo "ASYNC-F2:teste:12,ASYNC-none:descritiva:4,ASYNC-F3:descritiva:4" \
  --extras "ASYNC-F1:descritiva:4,ASYNC-F4:descritiva:4" \
  --ordem-seed 20261106 --s0 800000 --passo-semente 100 --i0 0 --b0 0 --saida /tmp/matriz-fatorial.tsv
cmp /tmp/matriz-fatorial.tsv cluster/avaliacao/entradas/matriz-fatorial.tsv && echo "matriz igual a oficial"
python3 -I scripts/campanha_s3_conferir.py pareamento --matriz cluster/avaliacao/entradas/matriz-fatorial.tsv
```

Invocação de uma fase, igual à registrada na avaliação (`fat-infra/cmd-fat-nucleo.sh`, com os caminhos trocados por
variáveis; `MFAT`, `PFAT`, `CTRL`, `REF_A` e `REF_S` apontam para `cluster/avaliacao/entradas/`, como no guia 06). O
amostrador h4 sobe antes, numa *unit* própria:

```bash
H4=diag-$(date -u +%Y%m%dT%H%M%SZ); bash scripts/amostrador-infra.sh iniciar --id "$H4" --espelho-dir ~/fat-infra/"$H4"
export CS_PASSWORD="$(sed -n 's/^ *- PASS=//p' cluster/podman-compose-sem-caches.yml | head -1)"
bash scripts/run-campanha-s3.sh --matriz "$MFAT" --matriz-sha256 "$MFAT_SHA" --fase nucleo \
  --parametros "$PFAT" --parametros-sha256 "$PFAT_SHA" --controlador "$CTRL" --controlador-sha256 "$CTRL_SHA" \
  --referencia-async "$REF_A" --referencia-async-sha256 "$REF_A_SHA" --referencia-sync "$REF_S" --referencia-sync-sha256 "$REF_S_SHA" \
  --jar "$JAR" --jar-sha256 "$JAR_SHA" --boot-esperado "$(cat /proc/sys/kernel/random/boot_id)" --h4-id "$H4" \
  --saida "$SFAT" --swap-limite-kb 1048576 --exigir-trilha-completa --sonda-replay --extensao-sha256 "$EXT_SHA"
```

O orquestrador pede `go nucleo <AAAA-MM-DD>` no início e `go rede <i>` antes da primeira falha de rede. Fases:
`nucleo` (64 execuções), `extra` (16) e `reposicoes`. A coleta oficial levou cerca de 11 horas, sem contar a
interrupção por queda de energia entre as fases. Critérios de recusa, vigia, reposições e o que comparar no fim:
`docs/reproducao/06-avaliacao-controlador.md`. A calibração e a nova medição de referência estão nos guias 04 e 05.

### E. Análise

Os mesmos comandos da análise oficial (`analise-oficial/LEIAME.txt` da entrega), com Python 3.12.6, numpy 2.2.0 e
scipy 1.16.0, sempre com `python -E -P`:

```bash
python -E -P analysis/energia_proxy.py --execucao <exec> --rep 1 --cenario S3 --w-recovery-s 191 --p-max-w 181 \
  --razoes-ocioso 0.3,0.5 --marcadores <exec>/marcadores.txt --convergencia <exec>/convergencia-resumo-rep-001.json \
  --saida <exec>/energia-rep-001.json        # por execução; sem --marcadores e --convergencia na célula sem falha
python -E -P analysis/comparar_bracos.py --manifesto <copia>/manifesto-principal.tsv \
  --semente-boot 20261108 --delta-latencia 0.10 --delta 0.10 --w-analise-s 4 --w-recovery-s 191 \
  --celulas-teste ASYNC-F2 --celulas-descritivas ASYNC-F3,ASYNC-F1,ASYNC-F4 \
  --p-max-w 181 --razao-ocioso-central 0.3 --saida comparacao-principal.json
python -E -P analysis/comparar_bracos.py --manifesto <copia>/manifesto-semfalha.tsv \
  --semente-boot 20261108 --delta-latencia 0.10 --delta 0.10 --w-analise-s 4 --w-recovery-s 191 \
  --celulas-descritivas ASYNC-none --fases antes \
  --p-max-w 181 --razao-ocioso-central 0.3 --saida comparacao-semfalha.json
```

Montagem dos manifestos, regra de exclusão por *steal*, Holm com a família pré-registrada, sensibilidade com 12 blocos
e validação independente: `docs/reproducao/07-analise-oficial.md`.

## 6. Versões

| Componente | Versão | Onde foi conferida |
|---|---|---|
| Imagem do servidor | `quay.io/infinispan/server:15.0.21.Final` (JVM da imagem: OpenJDK 21.0.8, Red Hat) | `cluster/podman-compose*.yml`; log de partida dos nós na avaliação |
| JGroups | 5.3.16.Final, a do Infinispan 15.0.21 | código-fonte do Infinispan 15.0.21 |
| Cliente Hot Rod | `infinispan-client-hotrod` 15.0.0.Final | `workload/pom.xml` |
| Extensão do servidor | compila contra `infinispan-core` 15.0.21.Final | `extensao-servidor/pom.xml` |
| TLC | TLC2 2.19 de 08/08/2024, revisão `5a47802` (TLA+ Tools 1.7.4) | primeira linha dos `.out` em `runs/tlc/`; manifesto do `tla2tools.jar` |
| Java do TLC | 17.0.2 (B-32, B-45, `MesclarJoin`); 1.8.0_503 (rodadas de 03/10) | cabeçalho dos `.out`; `.meta` |
| Sistema da VM | Ubuntu Server 24.04 LTS (ponto de lançamento 24.04.x **a confirmar na VM**); *kernel* `6.8.0-147-generic`, retido com `apt-mark hold`; *swap* de 4 GB | `ambiente.md` e bloco de abertura da avaliação |
| JDK na VM | OpenJDK 17.0.20.1 (pacote do Ubuntu) | `ambiente.md` da avaliação |
| Maven | 3.8.7 na VM (em 16/10); os *jars* da avaliação foram construídos no hospedeiro, que tem o 3.9.16 (versão do dia do *build* **a confirmar**) | registro do *gate* G0 na VM; `mvn -v` no hospedeiro em 12/11 |
| Python na VM | 3.12.3 (só biblioteca padrão nos orquestradores e conferidores) | `ambiente.md` da avaliação |
| Python da análise | 3.12.6, numpy 2.2.0, scipy 1.16.0 | `analise-oficial/LEIAME.txt` |
| Podman | 4.9.3, modo *rootful* | `ambiente.md` da avaliação |
| podman-compose | 1.0.6 | `compose-dry-run.txt` da avaliação |
| netavark | *backend* de rede do Podman *rootful* (versão **a confirmar na VM**) | registro do *gate* G0 na VM |
| iproute2 (`tc`) | 6.1.0 | registro da etapa S1 da verificação dos injetores |
| tmux, util-linux, systemd | 3.4, 2.39.3, 255 | idem |
| Bibliotecas do programa | Picocli 4.7.6, HdrHistogram 2.2.2, Jackson 2.17.0, JUnit 5.10.2 | `workload/pom.xml` |

## 7. Armadilhas conhecidas

- **WSL2 sem `sch_netem`.** O kernel do WSL2 não tem o módulo, e o `tc ... netem` falha com `Specified qdisc kind is
  unknown`. Por isso a VM. No Ubuntu, o módulo vem no pacote `linux-modules-extra-$(uname -r)`, que tem de casar com o
  kernel em execução; depois de um `apt upgrade` que troque o kernel, reiniciar e instalar de novo.
- **Kernel que muda sozinho.** A VM passou de `6.8.0-124` para `6.8.0-147` no meio do trabalho. Antes das campanhas,
  desligar as atualizações automáticas e reter o kernel (`docs/reproducao/02-maquina-virtual.md`).
- **Não assumir `eth0`.** A interface da VM depende do hipervisor (Hyper-V costuma dar `eth0`; VirtualBox, `enp0s3`;
  KVM, `enp1s0`). Descubra com `ip -br link` ou `ip route show default`. Dentro dos contêineres a interface é `eth0`
  na rede *bridge* do Podman, e o orquestrador da avaliação a fixa assim (`IFACE=eth0`); confira com
  `sudo nsenter -t <pid> -n ip -br link` antes de qualquer injeção.
- **Podman *rootful*.** O *cluster* roda com `sudo podman`. No modo sem *root*, o encaminhamento de portas não passa
  pelo `eth0` do contêiner e o atraso do `netem` não chega ao cliente. Os injetores usam `PODMAN="sudo podman"`; os
  orquestradores já têm esse padrão. O `sudo` precisa funcionar sem senha (`sudo -n true`).
- **Rede do Podman.** Com o *backend* CNI, sem DNS entre contêineres, o TCPPING não resolve `isn2` e `isn3` e o
  *cluster* fica com um nó. Use netavark com aardvark-dns e confira com `sudo podman info`.
- **Extensão antes do `up`.** O `podman-compose-sem-caches.yml` monta `extensao-servidor/target/tcc-extensao-servidor.jar`.
  Construa o JAR antes de subir os nós.
- **Disco do Ubuntu com LVM.** O instalador pode deixar parte do disco fora do volume raiz. Estenda o volume
  (`docs/reproducao/02-maquina-virtual.md`). A avaliação pede pelo menos 4,8 GiB livres para as execuções e os
  *logs* dos três nós.
- **Instalador do Ubuntu.** Não marcar *snaps* na tela "Featured Server Snaps"; o `microk8s` traz interfaces de rede
  que interferem na medição.
- **Hospedeiro Windows.** O SSD do hospedeiro travou o disco virtual da VM várias vezes, e daí veio o critério h4.
  Antes das campanhas foram aplicados: economia de energia do PCIe (ASPM) desligada na tomada, `ReTrim` do SSD e
  exclusão de `C:\Hyper-V` no antivírus (Defender); o indexador de busca (`WSearch`) foi parado. Os comandos estão em
  `docs/reproducao/02-maquina-virtual.md`.
- **IP da VM muda.** Com a *Default Switch* do Hyper-V, o IP muda a cada reinício.
- **Nome do disco no amostrador h4.** `scripts/amostrador-infra.sh` lê o disco `sda` por padrão (Hyper-V e
  VirtualBox com SATA/SCSI). Com disco *virtio* no KVM o nome é `vda`: passe `--disco vda`.
- **Finais de linha.** O `.gitattributes` força LF nos *scripts*, nos XML, YAML, TSV, JSON, Markdown e nos manifestos
  (`SHA256SUMS`, `*.sha256`), então os SHA-256 registrados batem também num *checkout* no Windows. As pastas de brutos
  com `* -text` próprio ficam byte a byte. Uma cópia feita fora do Git (por exemplo, arquivos copiados de um *checkout*
  antigo no Windows) pode ter CRLF: confira com `grep -rlI $'\r' scripts spec cluster`.
- **Bit de execução.** Todos os `*.sh` de `scripts/` e `spec/` têm `+x` no Git. Os roteiros chamam os *scripts* com
  `bash <script>`, o que funciona com ou sem o bit.
- **Credenciais do Infinispan.** O usuário `admin` e a senha `infinispan` são de laboratório e já estão no *compose*
  público. Não exponha as portas 11222 a 11224 fora da VM; numa rede em ponte (*bridge*), restrinja o acesso.
- **Revisões da especificação e histórico.** `spec/run-tlc-b45.sh` lê as revisões antigas de `spec/revisoes/`, e
  `spec/run-tlc-join.sh` extrai a especificação do `HEAD` com `git show`, então o diretório precisa ser um clone do Git.
  Os testes das etapas S da verificação dos injetores (`runs/vm-s*`) comparam arquivos com *commits* do histórico de
  desenvolvimento, que não acompanha este repositório, e ficam como registro.
- **Saídas já existentes.** Os roteiros do TLC pulam o que está marcado `FEITO` em `runs/tlc/*-estado.tsv`. Para
  reproduzir, aponte `B45_RUNS` ou `JOIN_RUNS` para uma pasta nova. O orquestrador da avaliação nunca sobrescreve uma
  saída.

## 8. Parâmetros do desenho de referência (T1 a T22)

Valores do desenho de referência fixado no planejamento do trabalho. As linhas T6 a T14 e T22 descrevem o desenho
com S1 e S2; os protocolos executados fixam os próprios valores, descritos na monografia.

| ID | Parâmetro | Valor adotado | Onde está no repositório |
|---|---|---|---|
| T1 | Modo de replicação | `DIST_ASYNC` e `DIST_SYNC` na medição de referência; `DIST_ASYNC` na avaliação | `cluster/caches/*.json` (`mode` `ASYNC` ou `SYNC`); `cluster/infinispan-cluster.xml`; opção `--replication async\|sync` do programa |
| T2 | Número de nós | 3 | `cluster/podman-compose*.yml` (`isn1`, `isn2`, `isn3`) |
| T3 | `numOwners` | 2 | `owners` nos JSON e no XML |
| T4 | `numSegments` | 64 | `segments` nos JSON e no XML |
| T5 | Tamanho do valor | objeto de sessão serializado, sem enchimento | `workload/.../session/SessionState.java` |
| T6 | Distribuição de chaves | Zipfian ρ = 0,99 | `KeyGenerator.java` (`RHO_PADRAO`) |
| T7 | Mistura de operações | 50/50 (S1) e 95/5 (S2) | `Scenario.java`; opções `--scenario` e `--mix` |
| T8 | Cardinalidade de chaves | 100 000 | `KeyGenerator.java` (`TAMANHO_PADRAO_UNIVERSO`) |
| T9 | Operações por execução | 10⁶ | opção `--ops` (padrão 1 000 000); os protocolos executados usam duração de 300 s |
| T10 | Repetições por cenário | 30 | opção `--rep` (padrão 30); nova medição: 10 por célula; avaliação: 12 blocos na F2 |
| T11 | *Warm-up* | 60 s ou 10 % do total | `WarmupPolicy.java`; os protocolos executados usam `--warmup-min-sec 30` |
| T12 | Carga alvo | 75 % do pico do piloto | sem *script* no repositório; os protocolos executados usam carga em laço fechado (4 *threads* em S1/S2; tempo de pensar na S3) |
| T13 | Percentis | p50, p95, p99; p99,9 com n ≥ 10⁶ | `analysis/percentis.py`, `analysis/rebaseline.py`; p99 da ação S3 em `analysis/comparar_bracos.py` |
| T14 | Duração por cenário | 10 min sem falha; 30 min com falha | desenho; os protocolos executados usam 300 s (`duracao_s`) |
| T15 | MTU | 1500 | não configurado no repositório (padrão da rede *bridge*; não conferido) |
| T16 | Detecção de falha | FD_ALL3 com 8 s e 40 s; FD_SOCK2; VERIFY_SUSPECT2 de 1 s; MERGE3 de 10 a 30 s | `cluster/jgroups-tcp.xml` |
| T17 | Falha F1 | 1 nó, 60 s, queda silenciosa com reentrada | `scripts/inject-crash.sh` (modo `silencioso`, `--duration 60`) |
| T18 | Falha F3 | +50 ms no p99 via `tc-netem` | `scripts/inject-jitter.sh` (`delay 20ms 13ms distribution normal`) |
| T19 | Métricas coletadas | eventos, ações S3, violações, convergência, decisões do controlador e CPU por contêiner | saídas do programa em `--csv-dir`; `scripts/collect-resources.sh` (cgroup v2) |
| T20 | Fonte de saúde e topologia | API REST do servidor | `HealthRest.java`, `SondaTopologia.java`; `scripts/cria-caches.sh` |
| T21 | Espaço de estados (TLC) | 1 a 3 identidades, 2 a 3 sessões, 2 a 3 réplicas | `spec/MCSession.tla`, `spec/run-tlc-invariantes.sh`, `spec/b45-plano.tsv`, `spec/join-plano.tsv` |
| T22 | Análise estatística | Mann-Whitney por percentil; *bootstrap* com 10 000 reamostragens | `analysis/compare_scenarios.py`, `analysis/bootstrap_ic.py`, `analysis/rebaseline.py`; a avaliação usa troca de sinal exata, interseção-união e Holm em `analysis/comparar_bracos.py` |

## 9. Bateria de junho (histórica)

Em 22 e 23/06/2026 rodou uma bateria S1/S2 × {sem falha, F1, F3}, com 3 repetições de 90 s, por
`scripts/run-baseline.sh`. Os resumos estão em `runs/S1-*` e `runs/S2-*`. Ela não vale como medida: nenhuma sessão foi
criada (todo *login* voltou `BLOCKED`) e os *caches* estavam em modo síncrono. A monografia não usa os números dela, e
este README não traz roteiro para ela.

## 10. Licença e como citar

Licença MIT (arquivo [`LICENSE`](LICENSE)). As convenções de ramos e *commits* estão em [`CONTRIBUTING.md`](CONTRIBUTING.md).

Para citar a parte prática:

```bibtex
@misc{galvao_tcc_pratica_2026,
  author       = {Galvão, Francesco Pagani},
  title        = {Verificação formal de invariantes de sessão em data grids: replicação assíncrona,
                  failover e controle orientado a {SLO}. Repositório da parte prática},
  year         = {2026},
  howpublished = {\url{https://github.com/franpgn/tcc-verificacao-formal-invariantes-sessao}},
  note         = {Ramo main. Trabalho de Conclusão de Curso (Bacharelado em Engenharia de
                  Computação), Universidade Federal do Pampa, Campus Bagé. Orientador: Leonardo Bidese de Pinho}
}
```

Em ABNT: GALVÃO, Francesco Pagani. *Verificação formal de invariantes de sessão em data grids: replicação assíncrona,
failover e controle orientado a SLO*: repositório da parte prática. Bagé: UNIPAMPA, 2026. Disponível em:
https://github.com/franpgn/tcc-verificacao-formal-invariantes-sessao. Ramo `main`.

## 11. Summary in English

This repository holds the practical part of the undergraduate thesis "Formal verification of session invariants in
data grids: asynchronous replication, failover and SLO-oriented control" (Francesco Pagani Galvão, Computer
Engineering, Federal University of Pampa, Brazil, 2026). It contains the TLA+ specification of a replicated session
store and all TLC logs (`spec/`, `runs/tlc/`), a Java 17 load generator with a run-time controller that acts on a
three-node Infinispan 15.0.21 cluster through its REST API (`workload/`), a server-side merge policy (`extensao-servidor/`),
the Podman cluster configuration (`cluster/`), fault injectors for node crash, network partition, delay with jitter
and partial packet loss (`scripts/`), campaign orchestrators, and the Python analysis (`analysis/`).

This repository holds the final version in a single commit; commit, branch and tag identifiers mentioned in comments,
scripts and raw outputs refer to the development history, which is not included. The main controller evaluation ran
on an earlier version of the code, and the scale and rewrite campaigns added features afterwards. The specification
revisions used by the TLC runs are in `spec/revisoes/`. Raw campaign data are not published, but the evaluation input
files are (`cluster/avaliacao/`); reference results are in the thesis and in `runs/tlc/`. Reproduction goes from cheap
to expensive:
model checking and test suites without a VM (level A); an Ubuntu Server 24.04 VM with 4 vCPUs, 8 GB of fixed RAM and
the `sch_netem` module (level B); a three-node cluster with minimal smoke tests (level C, see
`docs/checklist-vm-nova.md`); the pre-registered campaigns (level D, about 11 hours for the controller evaluation);
and the official analysis (level E). Step-by-step guides, written in Portuguese, are in `docs/reproducao/`.
