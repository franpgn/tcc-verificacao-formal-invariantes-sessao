# Reprodução 04: calibração do cenário S3

A calibração mede o comportamento do sistema com o controlador só observando (braço `shadow`, que decide e registra
mas nunca chama a API) e deriva, por regras escritas antes dos dados, todos os limiares que o controlador usa na
avaliação. Roda na VM preparada pelo guia 02, depois da verificação dos injetores (guia 03).

## 1. Pré-registros

| Registro | Documento | O que fixa |
|---|---|---|
| DT-020 | `docs/pre-registro-calibracao-s3-2026-11-05.md` | desenho da calibração (26 execuções no braço que observa), regras de derivação 7.1 a 7.18, critério de falso acionamento "zero ocorrências" com 3/N |
| DT-022 | `docs/pre-registro-calibracao-s3-complemento-1-2026-11-05.md` | leituras das regras (histerese, m, grade de W, reserva de W); prevalece onde diverge |
| DT-023 | `docs/pre-registro-calibracao-s3-complemento-2-2026-11-05.md` | regra de memória: com *swap* ≥ 1 GiB no portão, recriar e rodar a mesma execução; se continuar alto, a fase para |
| DT-024 e 3a | `docs/pre-registro-calibracao-s3-complemento-3-2026-11-06.md`, `docs/pre-registro-calibracao-s3-complemento-3a-2026-11-06.md` | viabilidade da P1 e latência sem cobertura |
| DT-025 | `docs/pre-registro-b40-avaliacao-parte2-2026-11-06.md`; arquivos em `docs/b40-parte2/` | valores da calibração X-18 (**superados** pela DT-028) |
| DT-026 | `docs/pre-registro-benchmark-refeito-2026-11-06.md` | recalibração X-19: sonda de *replay* e varredura em todas as execuções, V por pares distintos, ponto de operação F2 com a carga L+, sementes a partir de 700 000 |
| DT-028 | `docs/pre-registro-benchmark-refeito-parte2-2026-11-06.md` | valores da recalibração para a avaliação (W 4 s, m 35, kLag 1, `acaoP1` AC-7 e os demais) |

Os critérios de recusa por execução (portão K1, h4, teto de tempo, política, trilha) são os do orquestrador, descritos
no guia 06, seção 4.

## 2. Campanhas da calibração

| Campanha | Roteiro | Código | Execuções | Resultado |
|---|---|---|---|---|
| X-17, ensaio do orquestrador | `docs/roteiro-x17-calibracao-2026-11-05.md` | tag `int/2026-11-05-w6` (`1f65a02`) | 2 | aprovado |
| X-18, calibração | idem | idem | 27 (26 aceitas, 1 h4a reposta) | derivação `e904b014…`, W = 12 s (DT-025, superada) |
| piloto de violações | `docs/roteiro-piloto-violacoes-2026-11-06.md` | idem | 16 em duas passagens, mais 2 testes manuais | escolheu o ponto de operação F2 com a carga L+ (DT-026) |
| **X-19, recalibração** | **`docs/roteiro-recalibracao-2026-11-06.md`** | **tag `int/2026-11-06-bench` (`cc2b71c`)** | **29 (25 aceitas, 4 descartadas por h4a)** | **derivação `b183527a…`, W = 4 s, kLag = 1 (DT-028)** |

Por que houve recalibração: a X-18 não observou nenhuma violação que conta em V, porque a carga não relia a sessão
por outro nó depois do *logout* e a varredura estava desligada (DT-026, seção 1). É a X-19 que alimenta a avaliação.
Os passos abaixo repetem a X-19; a X-18 segue o mesmo molde, com a matriz e os parâmetros do roteiro do X-17/X-18.

## 3. Recalibração X-19

### 3.1 Código e programa

```bash
cd ~/tcc
git worktree add ~/cs3-cc2b71c cc2b71c        # ou: git -c core.autocrlf=false archive cc2b71c | tar -x -C <pasta>
cd ~/cs3-cc2b71c
mvn -q -f workload/pom.xml -DskipTests package
JAR=$PWD/workload/target/session-workload-0.1.0-SNAPSHOT.jar; JAR_SHA=$(sha256sum "$JAR" | cut -c1-64)
```

O *jar* não é reprodutível byte a byte (carimbos de tempo do Maven); vale o SHA-256 do que você construir. O oficial
foi `7d5fc2fe…`. A extensão do servidor não existe nessa tag; o *compose* dela não a monta.

### 3.2 Entradas

Todas as entradas da X-19 saem do repositório. Os arquivos auxiliares estão embutidos nos roteiros e se extraem com
a mesma função `awk` que os roteiros usam:

```bash
extrair() { awk -v m="<!-- arquivo: $2 -->" '$0 == m {f = 1; next} f == 1 && /^```/ {f = 2; next} f == 2 && /^```$/ {exit} f == 2 {print}' "$1"; }
E=~/rc-entrada; mkdir -p $E ~/rc-infra
X17=docs/roteiro-x17-calibracao-2026-11-05.md; RC=docs/roteiro-recalibracao-2026-11-06.md
extrair $X17 campanha-s3-calibracao-v1.json   > $E/campanha-s3-calibracao-v1.json     # cfd5fa6a... (os 19 números da DT-020)
extrair $X17 referencia-S3-async-inerte.json  > $E/referencia-S3-async-inerte.json    # 05342de4...
extrair $X17 referencia-S3-sync-inerte.json   > $E/referencia-S3-sync-inerte.json     # 30dee87f...
extrair $RC  rc-param.py                      > ~/rc-infra/rc-param.py                # d3c8ba8c...
for f in recriar-cs3.sh supervisor-cs3.sh av-conferir.py; do extrair $RC $f > ~/rc-infra/$f; done
python3 -I ~/rc-infra/rc-param.py --base $E/campanha-s3-calibracao-v1.json --saida $E/campanha-s3-recalibracao.json \
  --late-max 268 --late-max-origem "DT-026 (P-3): maior numero de logouts confirmados por execucao no piloto de 06/11, 267, mais 1"
python3 -I scripts/campanha_s3_matriz.py gerar --modo calibracao \
  --celulas "ASYNC-none:calibracao:5,ASYNC-F1:calibracao:5,ASYNC-F2:calibracao:5,SYNC-F2:calibracao:3,SYNC-none:calibracao:3,ASYNC-F4:calibracao:5" \
  --ordem-seed 20261106 --s0 700000 --passo-semente 100 --i0 0 --saida $E/matriz-recalibracao.tsv
sha256sum $E/* cluster/controlador/controlador-calibracao-s3.json
```

Os três auxiliares do roteiro são opcionais: `recriar-cs3.sh` recria e confere o *cluster* fora do orquestrador,
`supervisor-cs3.sh` foi o supervisor que digitou os GO e vigiou o progresso na campanha oficial, e `av-conferir.py`
confere o protocolo de cada execução. Uso no roteiro da recalibração, seções 2.5, 4.3 e 4.4.

SHA-256 esperados (conferidos em 12/11 a partir do repositório): `campanha-s3-recalibracao.json` `1ca5877f…`,
`matriz-recalibracao.tsv` `3f20219d…`, `controlador-calibracao-s3.json` `c4e05c3c…` (num *checkout* do Windows com
CRLF dá outro valor; ver README, seção 7). Conferência dos parâmetros: `python3 -I scripts/campanha_s3_conferir.py
parametros --arquivo $E/campanha-s3-recalibracao.json --t-enc-pior-s 21 --sonda-replay` (sem `--sonda-replay` o
conferidor recusa o `s3_replay_late_max`, como esperado).

### 3.3 Execução

```bash
cd ~/cs3-cc2b71c
H4=diag-$(date -u +%Y%m%dT%H%M%SZ); bash scripts/amostrador-infra.sh iniciar --id "$H4" --espelho-dir ~/rc-infra/"$H4"
bash scripts/amostrador-infra.sh estado --id "$H4"
export CS_PASSWORD="$(sed -n 's/^ *- PASS=//p' cluster/podman-compose-sem-caches.yml | head -1)"
SRC=$PWD/runs/campanha-s3-recalibracao
ARGS=(--matriz $E/matriz-recalibracao.tsv --matriz-sha256 3f20219d2e8f01ded10fea80d51f2d7c87f4c7361abc45a51f8a122baa7c0351
  --parametros $E/campanha-s3-recalibracao.json --parametros-sha256 1ca5877f3b2ea01982477fd45e52befb9a794a71d5bf7d39f025560942d7222b
  --controlador $PWD/cluster/controlador/controlador-calibracao-s3.json --controlador-sha256 c4e05c3cc40c1900378de7f709ac3f99fea896a1ba2d1f0addd9d78a53a574ff
  --referencia-async $E/referencia-S3-async-inerte.json --referencia-async-sha256 05342de490d817208d4c26625a4718f4969f4d02244b4b24758bdc73a2016d15
  --referencia-sync $E/referencia-S3-sync-inerte.json --referencia-sync-sha256 30dee87fb79cb69dbf3f9a61caa6a2a9354f20a8d10f2370af5f9925a532212f
  --jar $JAR --jar-sha256 $JAR_SHA --saida $SRC --swap-limite-kb 1048576 --sonda-replay)
bash scripts/run-campanha-s3.sh --dry-run --fase calibracao "${ARGS[@]}"     # PLANO execucoes=26; nada executado
tmux new -s rc
bash scripts/run-campanha-s3.sh --fase calibracao "${ARGS[@]}" --boot-esperado "$(cat /proc/sys/kernel/random/boot_id)" --h4-id "$H4"
```

Esta é a linha registrada em `rc-infra/cmd-rc-calibracao.sh` da recalibração, com os caminhos trocados por variáveis.
No terminal, digite exatamente o que o orquestrador pedir: `go calibracao <AAAA-MM-DD>` no início e `go rede 1` antes
da i = 1 (a primeira F2/F4 da ordem). Ordem das 26 execuções, sementes 700 000 + 100·i: 0 ASYNC-none, 1 SYNC-F2,
2 ASYNC-F1, 3 ASYNC-F4, 4 ASYNC-F2, 5 SYNC-none, …, 25 ASYNC-none (lista completa no roteiro, seção 2.4).

Reposições, uma vez, depois do fim da fase (teto h4 de 6):

```bash
python3 -I scripts/campanha_s3_matriz.py repor --matriz $E/matriz-recalibracao.tsv --saida $SRC --ordem-seed 20261106 \
  --s0 700000 --passo-semente 100 --teto-h4 6 --fase calibracao --dry-run
python3 -I scripts/campanha_s3_matriz.py repor --matriz $E/matriz-recalibracao.tsv --saida $SRC --ordem-seed 20261106 \
  --s0 700000 --passo-semente 100 --teto-h4 6 --fase calibracao
bash scripts/run-campanha-s3.sh --fase reposicoes "${ARGS[@]}" --boot-esperado "$(cat /proc/sys/kernel/random/boot_id)" --h4-id "$H4"
bash scripts/amostrador-infra.sh parar --id "$H4" --espelho-dir ~/rc-infra/"$H4"
```

Tempo: ~2,9 h para as 26 execuções (~395 s cada), ~6,6 min por reposição, ~4 a 4,5 h no total com o preparo.

### 3.4 Derivação

```bash
python3 -I analysis/calibracao_s3.py --campanha $SRC --parametros $E/campanha-s3-recalibracao.json \
  --saida ~/rc-derivacao/calibracao-s3-derivacao.json --referencias-dir ~/rc-derivacao/referencias
```

Só entram execuções ACEITA. A saída é um JSON determinístico, com cada parâmetro, a regra aplicada, os dados usados e
a incerteza, e grava `referencia-S3-async.json` e `referencia-S3-sync.json`. A curva de poder, opcional, roda depois
com o comando que a própria derivação registra (`python -E -P analysis/poder.py --taxas-a taxas-<celula>.txt
--semente 20261105 --n-sim 10000 --m-celulas 2 --blocos 12 --saida poder-<celula>.json`, com as taxas por execução
tiradas do JSON).

### 3.5 O que comparar

Referência oficial: 26 execuções mais 3 reposições, 25 aceitas (ASYNC-none 5, ASYNC-F1 5, ASYNC-F2 4, ASYNC-F4 5,
SYNC-F2 3, SYNC-none 3); derivação com **W = 4 s, kLag = 1, AC-5 viável, 25 execuções usadas**; demais valores na
tabela da seção 4.9 de `docs/relatorio-tecnico-final/04-controlador.md` e na DT-028, seção 1 (θ_lat 0,0578 e 0,
`lag_in` 6,88 ms e `lag_out` 0,94 ms, m 35, `T_cooldown` 140 s, `T_hold_viol` 69,5 s, convergência de 600 s com
período de 4 s). Como a derivação depende dos dados, valores próximos são o esperado; valores exatamente iguais, não.

### 3.6 Das derivações às entradas da avaliação

O gerador da avaliação fatorial está embutido no roteiro da avaliação e monta as quatro entradas a partir da
derivação, sem escolher valor nenhum:

```bash
cd ~/tcc
extrair docs/roteiro-avaliacao-fatorial-2026-11-06.md gerar-entradas-fatorial.py > ~/fat-infra/gerar-entradas-fatorial.py   # b8b962c6...
D=~/rc-derivacao                 # a sua derivação (seção 3.4)
python3 -I ~/fat-infra/gerar-entradas-fatorial.py --derivacao $D/calibracao-s3-derivacao.json \
  --derivacao-sha256 "$(sha256sum $D/calibracao-s3-derivacao.json | cut -c1-64)" --referencias-dir $D/referencias \
  --controlador-base ~/tcc/cluster/controlador/controlador-calibracao-s3.json \
  --parametros-base $E/campanha-s3-recalibracao.json --saida-dir ~/fat-entradas
```

Saem `controlador-avaliacao-s3.json`, `campanha-s3-avaliacao.json`, as duas referências e um `SHA256SUMS`. Com uma
derivação nova, os SHA-256 serão outros.

A derivação oficial está publicada em `cluster/avaliacao/derivacao/calibracao-s3-derivacao.json` (`b183527a…`), e as
entradas que saíram dela, em `cluster/avaliacao/entradas/`. Para conferir a cadeia sem rodar a recalibração (o
arquivo de parâmetros da recalibração sai da seção 3.2; as referências da derivação são as mesmas das entradas):

```bash
python3 -I ~/fat-infra/gerar-entradas-fatorial.py --derivacao cluster/avaliacao/derivacao/calibracao-s3-derivacao.json \
  --derivacao-sha256 b183527a4c88476a1feda51bfd6e7fedb832949344d04ad59c80606b25126121 \
  --referencias-dir cluster/avaliacao/entradas --controlador-base cluster/controlador/controlador-calibracao-s3.json \
  --parametros-base $E/campanha-s3-recalibracao.json --saida-dir ~/fat-entradas-oficial
(cd cluster/avaliacao/entradas && grep -v matriz SHA256SUMS) | (cd ~/fat-entradas-oficial && sha256sum -c -)   # 4 OK
```

Conferido em 12/11: os quatro arquivos saem idênticos aos oficiais (`163b88b0…`, `5959a349…`, `dec07fb7…`,
`32bb1c60…`).
