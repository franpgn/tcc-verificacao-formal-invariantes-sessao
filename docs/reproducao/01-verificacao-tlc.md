# Reprodução 01: verificação formal com o TLC

Não precisa de VM. Roda em Linux ou no Git Bash do Windows.

## 1. Preparação

- JDK 17 (as rodadas de 03/10 usaram Java 1.8.0_503; as demais, 17.0.2).
- `tla2tools.jar` das TLA+ Tools 1.7.4 (TLC2 2.19 de 08/08/2024, revisão `5a47802`), **fora do repositório**,
  SHA-256 `936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`.
- Clone completo (os roteiros extraem revisões antigas com `git show` ou `git archive`).

Os roteiros de `main` procuram o *jar* em `$TLA_TOOLS` e, sem ela, em `../_tools/tla2tools.jar` (pasta irmã do
clone), e usam `$JAVA` ou o `java` do PATH. Os roteiros das revisões antigas (seções 2.1 a 2.4) ainda procuram
`./tla2tools.jar` quando `TLA_TOOLS` não está definida; por isso o `export` abaixo.

```bash
cd ~/tcc                                   # clone de main
mkdir -p ../_tools && curl -L -o ../_tools/tla2tools.jar \
  https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar
sha256sum ../_tools/tla2tools.jar
export TLA_TOOLS="$(cd ../_tools && pwd)/tla2tools.jar"   # só é preciso nas revisões antigas extraídas com git archive
R=$HOME/repro-tlc                          # pasta de saída nova; nunca a runs/tlc/ do clone
```

Regras gerais:

- **Uma propriedade por execução.** O TLC para na primeira violação; por isso os roteiros rodam cada invariante ou
  propriedade isoladamente.
- **Traço mínimo só com 1 *worker*.** Com mais de um, o TLC não garante o traço mais curto. As pastas e grupos com
  `-w1` (`inv-w1`, `prop-w1`, `semeado-w1`, `ctrl-w1`, `join-w1`, `inv-w1` do join) são as de 1 *worker*; compare o
  tamanho do traço só nelas.
- **O que é comparável.** O veredito (VIOLADA, FECHOU, SEM_VIOLACAO_ATE_AQUI) e o tamanho do traço com 1 *worker* se
  repetem. Os números de estados até o tempo-limite dependem da máquina. Os números de uma busca que fecha
  (exaustiva) se repetem; os de uma violação com vários *workers* variam um pouco.
- **Retomada e pausa.** `run-tlc-b45.sh` e `run-tlc-join.sh` guardam o estado em `<saída>/b45-estado.tsv` e
  `<saída>/join-estado.tsv`, pulam o que está `FEITO` e param entre execuções com `touch <saída>/b45-PAUSAR` (ou
  `join-PAUSAR`). No máximo 4 *workers* por linha do plano.

## 2. Famílias

| Família | Revisão da especificação | Roteiro | Plano | Saída de referência em `runs/tlc/` | Tempo |
|---|---|---|---|---|---|
| 2.1 Rodadas do TCC I (09/07) | `9ce2f15` (igual em `bb38ddc`) | `spec/run-tlc.sh`, `spec/run-tlc-invariantes.sh` | `MC-small.cfg`, `MC-medium.cfg`, `MC-full.cfg`; `tiny` gerada | `bb38ddc:runs/tlc/inv-tiny/` (no histórico) | minutos |
| 2.2 Invariantes por configuração, com falhas (03/10) | `32af7f8` (tiny, small, medium) e `dc64154` (full) | `spec/run-tlc-invariantes.sh` | parâmetros por linha de comando | `inv-tiny/`, `inv-small/`, `inv-medium/`, `inv-full/`, `inv-full-f0/` | ~1 h |
| 2.3 Propriedades por réplica e cenário semeado (B-32, 09/10) | `48d1571` (rodar com `9b337f9`, mesmos `.tla`) | `spec/run-tlc-propriedades.sh` | parâmetros por linha de comando | `prop-*/` (inclui `prop-*-w1/`) | ~1,8 h |
| 2.4 Controle sem simetria e cobertura (auditoria do B-32, 15/10) | `9b337f9` | `scripts/run-controle-sem-simetria-b32.sh` | dentro do *script* | `audit-b32/` | ~3,5 h |
| 2.5 Desempate de `ts`: invariantes, propriedades, semeado e controle FIFO (B-45, 04 a 06/11) | ANTES `20805b0`, DEPOIS `a2ce4c9`, FIFO `8f25803` | `spec/run-tlc-b45.sh` | `spec/b45-plano.tsv` (197 linhas) | `b45-inv/`, `b45-inv-w1/`, `b45-iso/`, `b45-semeado/`, `b45-semeado-w1/`, `b45-prop/`, `b45-prop-w1/`, `b45-prop41/` | ~4,4 h |
| 2.6 Fusão pelo máximo (`MesclarJoin`, 06/11) | `58ecd38` e `682bc4b` (mesmos `.tla` da tag) | `spec/run-tlc-join.sh` | `spec/join-plano.tsv` (23 linhas) | `join-ctrl-w1/`, `join-join-w1/`, `join-inv-w1/`, `join-join/`, `join-join-red/` | ~1,2 h |

Os tempos são a soma das durações registradas nos `resumo*.tsv` ou nos `.out`, com 4 *workers* (20 nas rodadas de
03/10), num i5-14600KF. A família 2.5 é a que sustenta o resultado final do capítulo 3 do relatório técnico; as
famílias 2.1 e 2.2 são as rodadas anteriores que a monografia também relata.

### 2.1 Rodadas do TCC I (09/07)

A revisão é a do modelo inicial, antes do *broadcast* e do relógio de Lamport. O `harness` e o roteiro por invariante
foram versionados em `bb38ddc` sem mudar a especificação.

```bash
mkdir -p $R/tcci && git archive bb38ddc spec | tar -x -C $R/tcci
cd $R/tcci/spec
bash ./run-tlc.sh small        # MC-small.cfg: os seis invariantes juntos, sem limite de canal nem simetria
bash ./run-tlc.sh medium
bash ./run-tlc.sh full          # o próprio .cfg avisa que pode estourar 30 min
bash ./run-tlc-invariantes.sh tiny     # cada invariante em separado, 1-2-2, MaxCanal 2
bash ./run-tlc-invariantes.sh small
```

Comparar com `docs/relatorio-tlc-2026-07-09.md`, seção 3: `run-tlc.sh small` para em `Invariant I1 is violated` com
profundidade 6 (os números de estados variam com os *workers*: 248/243 na rodada original, 245/238 na conferência de
12/11); em `tiny`, TypeOK, I3 e I4 fecham com 424 398 estados distintos, I1 e I2 violam com traço de 4 estados, I5 e
I6 com 3. Os `.out` originais estão no histórico: `git show bb38ddc:runs/tlc/inv-tiny/tiny-I1.out`.

### 2.2 Invariantes por configuração, com falhas (03/10)

Cotas `MaxCanal` 1, `MaxRelogio` 3 e `MaxEventosFalha` 1 (as dos `.cfg` versionados). Tempo-limite de 600 s nos
invariantes que não fecham.

```bash
mkdir -p $R/0310 $R/0310full
git archive 32af7f8 spec | tar -x -C $R/0310
git archive dc64154 spec | tar -x -C $R/0310full
cd $R/0310/spec
for c in tiny small medium; do TIMEOUT_SECS=600 bash ./run-tlc-invariantes.sh $c 1 3 1; done
cd $R/0310full/spec && TIMEOUT_SECS=600 bash ./run-tlc-invariantes.sh full 1 3 1
```

O roteiro grava em `../runs/tlc/inv-<config>/` relativo a `spec/`. Comparar com `runs/tlc/inv-*/` da tag e com a
tabela 3.5.1 de `docs/relatorio-tecnico-final/03-verificacao-formal.md`: I1, I2, I5 e I6 violados nas quatro
configurações; I3 e I4 fecham em `tiny` (570 089 distintos) e ficam sem violação até o tempo-limite nas demais.

### 2.3 Propriedades por réplica e cenário semeado (B-32)

A rodada original usou `48d1571`. A revisão `9b337f9` (auditoria do B-32) tem os mesmos `.tla` e o roteiro
corrigido (diretório temporário próprio por execução, que elimina o erro `rc=150` de execuções paralelas, e as
variáveis `SEM_SIMETRIA` e `COVERAGE`); use-a. Comandos da seção 6 de
`docs/relatorio-b32-tlc-propriedades-2026-10-09.md`, mais a matriz de 1 *worker* da partição:

```bash
mkdir -p $R/b32 && git archive 9b337f9 spec scripts | tar -x -C $R/b32
cd $R/b32
bash spec/run-tlc-propriedades.sh semeado particao r3 I1F I4F I2Fa I2Fb I1M I4M I4Fp I4Mp   # matriz, coluna partição
bash spec/run-tlc-propriedades.sh semeado sem r3 I1F                                          # coluna sem falha
TAG=c2r3 MAXCANAL=2 MAXRELOGIO=3 bash spec/run-tlc-propriedades.sh semeado sem r3 I1F         # fecha de forma exaustiva
WORKERS=1 TAG=w1 bash spec/run-tlc-propriedades.sh semeado particao r3 I1F I1M I2Fa I2Fb I4F I4Fp I4M   # traços mínimos
WORKERS=1 TAG=w1 bash spec/run-tlc-propriedades.sh livre sem r3 I1P I1F                       # traço mínimo, modelo livre
SIMULATE=2000000 TAG=n2m bash spec/run-tlc-propriedades.sh livre queda r3 I1F                 # simulação (só acha traço)
```

O roteiro recebe `MODO` (`semeado` ou `livre`), `FALHA` (`sem`, `queda`, `particao`), `CARD` (`r2`, `r3`) e a lista de
propriedades. A saída vai para `runs/tlc/prop-<falha>[-<TAG>]/` (semeado) ou `prop-livre-<falha>[-<TAG>]/` (livre),
com um `resumo-<card>.tsv`. As outras pastas `prop-*` da tag seguem o mesmo padrão: o nome dá modo, falha e `TAG`, o
`resumo-*.tsv` dá cardinalidade e propriedades, e o `.cfg` de cada execução dá as cotas (`MaxCanal`, `MaxRelogio`,
`MaxEventosFalha`, `LIMITE`). Comparar com a mesma pasta da tag; a auditoria da seção 3 recalcula as 100 execuções.

### 2.4 Controle sem simetria e cobertura (auditoria do B-32)

```bash
mkdir -p $R/audit && git archive 9b337f9 spec scripts | tar -x -C $R/audit
cd $R/audit
bash scripts/run-controle-sem-simetria-b32.sh violacoes     # também: extras, cobertura, fechamentos, tudo
```

`fechamentos` roda três tarefas de até 4 h em paralelo, com 1 *worker* cada. Saída em `runs/tlc/audit-b32/ctrl-*/` e
`cov-*/`. Comparar com as mesmas pastas da tag e com `docs/relatorio-b32-auditoria-2026-10-15.md`.

### 2.5 Desempate de `ts` (B-45)

O plano declara cada execução: grupo, revisão (ANTES, DEPOIS ou FIFO), módulo, especificação, cardinalidade, cotas,
restrição de falha, propriedade, simetria, *workers* e tempo-limite. O filtro é uma expressão regular sobre o `id`.

```bash
mkdir -p $R/b45/spec && cp spec/b45-plano.tsv $R/b45/spec/
export B45_RUNS=$R/b45/runs/tlc
# por grupo, do mais barato ao mais caro (soma das durações registradas)
REV_DEPOIS=a2ce4c9 REV_FIFO=8f25803 bash spec/run-tlc-b45.sh '^[adf]-inv1-'   # inv-w1, 36 linhas, ~1 min
bash spec/run-tlc-b45.sh '^[adf]-sem1-'                                    # semeado-w1, 10 linhas, < 1 min
bash spec/run-tlc-b45.sh '^d-prop1-'                                       # prop-w1, 15 linhas, < 1 min
bash spec/run-tlc-b45.sh '^[adf]-iso-'                                     # iso, 20 linhas, ~4 min
bash spec/run-tlc-b45.sh '^d-prop41-'                                      # prop41, 4 linhas, ~16 min
bash spec/run-tlc-b45.sh '^d-prop-'                                        # prop, 30 linhas, ~55 min
bash spec/run-tlc-b45.sh '^[adf]-sem-'                                     # semeado, 28 linhas, ~65 min
bash spec/run-tlc-b45.sh '^[adf]-inv-'                                     # inv, 54 linhas, ~2 h
```

Prefixo do `id`: `a` = ANTES (`20805b0`, sem desempate), `d` = DEPOIS (`a2ce4c9`), `f` = controle FIFO (`8f25803`).
Na primeira chamada as revisões ficam gravadas em `<saída>/b45-revs.tsv`; nas seguintes não é preciso repetir
`REV_DEPOIS` e `REV_FIFO`. Sem filtro, o roteiro roda as 197 linhas na ordem do plano.

Comparar com o oficial, recalculando tudo dos `.out` (não do `resumo.tsv`):

```bash
python3 -I scripts/b45_tabela.py . $R/b45-oficial.tsv                   # 197 linhas, 0 divergências
python3 -I scripts/b45_tabela.py $R/b45 $R/b45-reproducao.tsv           # as não rodadas saem PENDENTE
# id, resultado e tamanho do traço (colunas 1, 17 e 25), lado a lado
awk -F'\t' 'NR==FNR {o[$1]=$17" "$25; next} FNR>1 && $17!="PENDENTE" {print $1, (o[$1]==$17" "$25 ? "igual" : "DIFERE: oficial="o[$1]" reproducao="$17" "$25)}' \
  $R/b45-oficial.tsv $R/b45-reproducao.tsv
```

O tamanho do traço só precisa bater nos grupos de 1 *worker* (`inv-w1`, `prop-w1`, `semeado-w1`). Valores de
referência: tabelas 3.5.2, 3.5.3 e 3.6.1 de `docs/relatorio-tecnico-final/03-verificacao-formal.md` e
`docs/relatorio-b45-desempate-ts.md`. Exemplo conferido em 12/11: `d-inv1-tiny-I1` e `d-inv1-tiny-I2` saem VIOLADA com
traços de 4 e 3 estados e os mesmos números de estados de `runs/tlc/b45-inv-w1/resumo.tsv`.

### 2.6 Fusão pelo máximo (`MesclarJoin`)

```bash
bash spec/test-mcsessionjoin.sh                                     # teste estrutural da variante: 0 falhas
JOIN_RUNS=$R/join/runs/tlc bash spec/run-tlc-join.sh '^(c1|j1|i1)-'  # traços com 1 worker
JOIN_RUNS=$R/join/runs/tlc bash spec/run-tlc-join.sh '^(j|jr|jx)-'   # buscas com 4 workers
```

`REV` (padrão `HEAD`) escolhe a revisão; na tag, os `.tla` são os mesmos de `58ecd38` e `682bc4b`, que rodaram em
06/11 (SHA-256 iguais em `runs/tlc/join-snapshots.tsv`). O `BASE` padrão do teste estrutural é `a2ce4c9`, o commit do
desempate, com os mesmos `.tla` da ponta de `fix/b45-desempate-ts`.
A última linha do plano (`jx-particao-r3c2r3-I1F-I1MJ`) ficou `PAUSADO` na rodada original.

Comparar com `runs/tlc/join-*/resumo.tsv` (colunas de resultado, detalhe e ações do traço) e com a seção 3.7 do
capítulo 3: a ordem de conteúdo não viola I1F, I1MJ nem MesclarPerdeChaveJ; a ordem invertida viola em 4 estados
(`Initial,Logout,Particionar,MesclarJoin`, conferido em 12/11 com `jr-particao-r2c2r3-I1MJ-inv`).

## 3. Auditoria das saídas

`scripts/audit_tlc_runs.py` recalcula, só dos `.out` e `.cfg`, o resultado, os números e o tamanho do traço de cada
execução. `scripts/audit_tracos.py` grava cada traço de violação em Markdown, com as ações e o estado compacto.

```bash
python3 -I scripts/audit_tlc_runs.py runs/tlc $R/aud-prop.tsv runs/tlc/audit-b32/alegacoes-relatorio.tsv 'prop-*'
#   100 .out processados; divergencias tsv: 0; alegacoes divergentes: 0
python3 -I scripts/audit_tlc_runs.py $R/b45/runs/tlc $R/aud-b45.tsv '' 'b45-*'
python3 -I scripts/audit_tracos.py runs/tlc $R/tracos 'b45-prop-w1'      # 15 traços
python3 -I scripts/audit_tracos.py $R/b45/runs/tlc $R/tracos-repro 'b45-prop-w1'
```

O terceiro argumento do `audit_tlc_runs.py` é o arquivo de alegações (opcional; passe `''` sem ele) e o quarto, o
padrão das pastas (padrão `prop-*`). A coluna `diverge_tsv` só tem sentido nas pastas `prop-*`, que têm
`resumo-<card>.tsv`; nas pastas `b45-*` e `join-*` o resumo tem outro formato e a coluna sai `SEM_LINHA_TSV`. Nelas,
use as colunas `resultado_do_out` e `estados_do_traco`, ou o `b45_tabela.py` da seção 2.5. O
`scripts/audit-tlc-runs.sh` é o envoltório usado na auditoria do B-32 (grava em `runs/tlc/audit-b32/`).
