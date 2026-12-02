# workload

Programa de carga em Java 17 com o cliente Hot Rod (`infinispan-client-hotrod` 15.0.0.Final). Gera as operações de
sessão (O1 a O7) contra o *cluster* Infinispan de três nós, grava os eventos com marcas de tempo em nanossegundos,
audita os invariantes I1 a I6 e, opcionalmente, roda o controlador do *cluster*. É o mesmo código que rodou na
avaliação do controlador (commit `4b96798`). Como reproduzir os experimentos: `README.md` da raiz e `docs/reproducao/`.

## Pacotes

| Pacote | Conteúdo |
|---|---|
| `br.unipampa.tcc.session` (68 classes) | ponto de entrada (`WorkloadMain`, `Cli`), operações (`SessionOps`), cenários S1 e S2 (`Scenario`, `MisturaV3`, `KeyGenerator`, `WarmupPolicy`) e S3 (`S3Simulacao`, `S3Parametros`, atores), auditor (`InvariantAuditor`), sondas (`SondaReplay`, `SondaHotrod`), varredura final, laço de convergência, saúde e atuador pela REST |
| `br.unipampa.tcc.controle` (45 classes) | controlador do *cluster*: núcleo de decisão (`Controlador`, `PoliticaPorAssinatura`), agregador de janelas, sondas de topologia e de defasagem, executor de ações e trilhas JSONL |

## Construção e testes

```bash
mvn -q -f workload/pom.xml -DskipTests package     # target/session-workload-0.1.0-SNAPSHOT.jar (com dependências)
(cd workload && mvn -q -T1 clean test)              # 1224 testes, 0 falhas, 1 pulado na tag da avaliação (~5 min)
```

O *jar* inclui as dependências (Maven Shade) e tem `br.unipampa.tcc.session.WorkloadMain` como classe principal. Ele
não é reprodutível byte a byte (carimbos de tempo); confira pelo SHA-256 do arquivo construído.

## Uso

```bash
java -jar workload/target/session-workload-0.1.0-SNAPSHOT.jar --help
```

Opções principais (padrões entre parênteses):

| Grupo | Opções |
|---|---|
| Cenário e *cluster* | `--scenario S1\|S2\|S3` (S1); `--replication sync\|async` (`sync` usa `sessions` e `counters`; `async`, `sessions-async` e `counters-async`); `--servers` (os três nós em 127.0.0.1:11222 a 11224); `--username` e `--password` (`admin`, `infinispan`) |
| Duração e repetições | `--duration` (600 s); `--warmup-min-sec` (60 s; o aquecimento é o maior entre esse valor e 10 % da duração); `--rep` (30); `--ops` (10⁶; 0 = só a duração); `--seed` (42) |
| S1 e S2 | `--threads` (8); `--mix v1\|v2\|v3` (v2; as medições usam v3); `--reset-state on\|off` (on: esvazia os dois *caches* antes do aquecimento) |
| S3 | `--s3-users`, `--s3-think-ms`, `--s3-session-median-sec`, `--s3-logout-prob`, `--s3-admin-mean-sec` e as demais `--s3-*`; `--client-mode pinned\|topology`; `--admin-node`; `--hotrod-timeout-ms` (2000); `--hotrod-retries` (1); sonda de *replay* `--s3-replay-probe`, `--s3-replay-min-sec`, `--s3-replay-max-sec`, `--s3-replay-late-max` |
| Instrumentos | `--csv-dir`; `--marker` (marcadores de falha); `--w-recovery-sec`; `--convergence`, `--convergence-period-sec`, `--convergence-timeout-sec`; `--sweep`; `--sweep-merge-timeout-sec`; `--rest-url`; `--stop-at-fault-end` |
| Controlador | `--controller off\|shadow\|active` (off); `--controller-config`; `--controller-reference`; `--controller-admin`; `--rejoin-timeout-sec` |
| Outros | `--dry-run` (confere a configuração sem conectar) |

Exemplo, uma execução curta de S3 em `DIST_ASYNC` com a carga L+ da avaliação:

```bash
java -jar workload/target/session-workload-0.1.0-SNAPSHOT.jar --scenario S3 --replication async \
  --duration 120 --warmup-min-sec 20 --rep 1 --seed 800100 --csv-dir ~/smoke/s3 \
  --s3-users 40 --s3-think-ms 500 --s3-session-median-sec 10 --s3-logout-prob 0.9 --s3-admin-mean-sec 5
```

A linha exata de cada execução da avaliação está no campo `comando` do `execucao.json` que o orquestrador
(`scripts/run-campanha-s3.sh`) grava; um exemplo está em `docs/reproducao/06-avaliacao-controlador.md`.

## Saídas em `--csv-dir`

| Arquivo | Conteúdo |
|---|---|
| `rep-NNN.csv` | eventos: `op_id,operation,start_ns,end_ns,replica,return_code,key` (mais `phase` com `--marker`); contrato em `docs/contrato-csv-v2.md` |
| `meta-csv-rep-NNN.json` | metadados do CSV de eventos |
| `violacoes-rep-NNN.csv` | violações detectadas pelo auditor (com `fase`, `classificacao` e `origem` conforme as opções) |
| `s3-acoes-rep-NNN.csv`, `s3-resumo-rep-NNN.json` | ações S3 colapsadas e resumo (S3); contrato em `docs/contrato-s3-acoes-v2.md` |
| `convergencia-rep-NNN.csv`, `convergencia-resumo-rep-NNN.json` | laço de convergência (`--convergence`) |
| `varredura-rep-NNN.csv`, `varredura-identidades-rep-NNN.csv`, `fusao-rep-NNN.json` | varredura final e checagem de fusão (`--sweep`) |
| `observaveis-rep-NNN.jsonl`, `decisoes-rep-NNN.jsonl` | trilhas do controlador (`--controller shadow\|active`); contrato em `docs/contrato-jsonl-controlador-v1.md` |
