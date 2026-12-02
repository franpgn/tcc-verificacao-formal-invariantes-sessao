# Reprodução 05: nova medição de referência (S1 e S2)

A nova medição de referência ("*rebaseline*") mede os cenários S1 e S2 em `DIST_SYNC` e `DIST_ASYNC`, sem falha, com
F1 e com F3. **O trabalho só executou parte do protocolo**: o piloto (12 execuções, todas aceitas) e a noite 1
(60 execuções, 56 aceitas e 4 recusadas, 7 com h4a). A noite 2 foi suspensa em 06/11 e não rodou, e a monografia
relata a medição como parcial, sem usá-la como resultado. Este guia descreve o protocolo inteiro, para quem quiser
completá-lo.

## 1. Pré-registro

| Registro | Documento |
|---|---|
| DT-009 (vinculante) | `docs/pre-registro-rebaseline-aprovado-2026-10-23.md` (o rascunho `docs/pre-registro-rebaseline-2026-10-23.md` fica como histórico) |
| DT-010 a DT-017 | `docs/decisoes-tecnicas.md` (DT-011 troca a injeção para +49 s da âncora e a F3 para 251 s) |
| complementos 1 e 2 | `docs/pre-registro-rebaseline-complemento-1-2026-10-27.md`, `docs/pre-registro-rebaseline-complemento-2-2026-10-27.md` |
| complemento 3 (DT-018, DT-019) | `docs/pre-registro-rebaseline-complemento-3-2026-11-04.md`: critério h4, regras de parada por h4, covariáveis do hospedeiro |

Desenho (PR, seções 2 a 4): 12 células (S1 e S2 com a mistura v3 × `sync` e `async` × sem falha, F1 e F3), 10 rodadas
de 12, ou 120 execuções em duas noites de 60, mais um piloto de 12 com `i` a partir de 1000. Cada execução: 300 s,
4 *threads*, aquecimento mínimo de 30 s, F1 de 60 s e F3 de 20 ms ± 13 ms (normal) por 251 s, as duas em `isn2`, a
+49 s da âncora `Warm-up ate`. Sementes a partir de 50 000, passo 100.

## 2. Código congelado

A medição usa o código da tag `int/2026-10-28-20805b0` (`20805b0`), com o *jar* congelado de SHA-256 `5eced136…`, o
*runner* `scripts/run-rebaseline.sh` `d95305fe…` (igual no `main`) e o *cluster* de `cluster/podman-compose.yml`, cujo
XML (`infinispan-cluster.xml`, `6d52413b…`) já declara os quatro *caches* (`sessions`, `counters`, `sessions-async`,
`counters-async`). Ela não usa a extensão A1 nem os *caches* canário.

```bash
cd ~/tcc && git worktree add ~/rb-20805b0 20805b0
cd ~/rb-20805b0
mvn -q -f workload/pom.xml -DskipTests package
export RB=$PWD SAIDA=$PWD/runs/rebaseline MATRIZ=$PWD/runs/rebaseline/matriz.tsv
export MATRIZ_SHA=8654900cd23b9b46e65163a5d106bd6f86113632d2ce621ff962f637cd645c35
export JAR=$PWD/workload/target/session-workload-0.1.0-SNAPSHOT.jar; export JAR_SHA=$(sha256sum "$JAR" | cut -c1-64)
sha256sum "$MATRIZ"                                         # 8654900c...
```

A matriz está versionada em `runs/rebaseline/matriz.tsv` e se regenera com
`python3 -I scripts/rebaseline_matriz.py gerar --ordem-seed 231023 --s0 50000 --saida <arquivo>` (mesmo SHA-256,
conferido em 12/11). O *jar* que você construir terá outro SHA-256; o *runner* só exige que ele bata com
`--jar-sha256`.

## 3. Execução de uma fase

Fases, na ordem: `piloto`, `noite1`, `noite2`, `reposicoes`. Roteiros executados: `docs/roteiro-piloto-2026-11-05.md`
e `docs/roteiro-noite1-2026-11-05.md`.

```bash
cd $RB
# 1. recriar o cluster com o instante UTC registrado antes (vai em --cluster-criado-apos)
export CRIADO_APOS=$(date -u +%FT%TZ); sleep 1
sudo podman-compose -f cluster/podman-compose.yml down; sudo podman-compose -f cluster/podman-compose.yml up -d
#    esperar 3 nós HEALTHY por 20 s seguidos (o laço "saude" do guia 03), e conferir os quatro caches vazios:
for p in 11222 11223 11224; do for c in sessions counters sessions-async counters-async; do
  echo "$c $p: $(curl -s -m 5 --digest -u admin:infinispan "http://127.0.0.1:$p/rest/v2/caches/$c?action=size")"; done; done  # 12 vezes 0

# 2. amostrador h4 (unit própria) e vigia numa janela tmux à parte
tmux new -s rebaseline
export ID=piloto-$(date -u +%Y%m%dT%H%M%SZ)                 # noite1-<UTC>, noite2-<UTC> ou reposicoes-<UTC>
bash scripts/amostrador-infra.sh iniciar --id "$ID"
bash scripts/amostrador-infra.sh estado --id "$ID"
#    em outra janela do tmux:
bash scripts/vigia-h4.sh --id "$ID" --saida "$SAIDA" --fase piloto

# 3. plano e fase
bash scripts/run-rebaseline.sh --dry-run --matriz "$MATRIZ" --matriz-sha256 "$MATRIZ_SHA" --fase piloto
read -rs RB_PASSWORD && export RB_PASSWORD              # a senha do cluster (infinispan), fora do histórico
bash scripts/run-rebaseline.sh --matriz "$MATRIZ" --matriz-sha256 "$MATRIZ_SHA" \
  --jar "$JAR" --jar-sha256 "$JAR_SHA" --fase piloto --cluster-criado-apos "$CRIADO_APOS" --saida "$SAIDA"
echo "RUNNER_RC=$?"
bash scripts/amostrador-infra.sh parar --id "$ID"
```

O *runner* pega sozinho a trava `/var/lock/tcc-vm.lock` (não envolva com `flock`) e pede, em `/dev/tty`, exatamente
`go <fase> <AAAA-MM-DD>` no início e `go f3 <i>` antes da primeira F3 da fase. A fase `reposicoes` monta sozinha a
fila a partir do estado da campanha (`analysis/rebaseline.py estado --listar-reposicoes`).

Tempo: piloto ~1,3 h; cada noite ~6,4 h (60 × ~300 s mais preparo e convergência).

## 4. Critérios de recusa e de parada

- **Por execução, K1 a K10** (PR, seção 6; avaliados por `analysis/rebaseline.py checar`): K1 portão (3 nós HEALTHY
  há 60 s ou mais, sem rebalanceamento, sem `netem`, *caches* zerados antes da carga); K2 *exit* 0 do programa; K3
  `VerificadorSanidade` OK; K4 estacionariedade da mistura (C1, C2, C3) e carga inicial de 200 000 entradas (C8); K5
  contagens de *login*, validação e reposição (C4, C5); K6 falha como prevista (disparo entre +48 e +51 s da âncora pela
  DT-011; no F1, os sinais do modo silencioso no *log* do injetor); K7 sementes (R-S3); K8 no máximo um `ISPN006010` por
  nó (**parada**); K9 em SYNC sem falha, nenhuma violação de I1, I2 ou I4 (**parada**); K10 em ASYNC, violações só
  reportadas.
- **Por fase, paradas (a) a (g)** (PR, seção 6) e **(h)** (complemento 1, seção 1.2): duas recusas na mesma célula;
  mais de 6 recusas no total; qualquer K8 ou K9; duas reprovações de C3; *cluster* que não volta a 3 nós em 180 s ou
  portão que não passa em 10 min; `netem` residual; erro do próprio *runner*. Uma recusa isolada é reposta no fim, uma
  vez por célula. A noite 1 parou na `i = 17` pela parada (c): o `clear()` do *cache* estourou o tempo-limite antes da
  carga, por falta de memória na VM, e o K9 sem arquivo de violações virou parada
  (`docs/validacao-noite1-2026-11-05.md`, seção 0).
- **h4** (complemento 3): execução DESCARTADA-INFRA quando alguma janela de 10 s tem 1,5 s ou mais de pressão de E/S
  *full* (h4a), intervalo entre amostras de 3 s ou mais (h4b) ou cobertura incompleta (h4c). A decisão não olha
  nenhum desfecho, e a execução é reposta.

## 5. Análise e o que comparar

`checar` e `estado` rodam na VM, chamados pelo *runner* (só biblioteca padrão). No hospedeiro, com numpy e scipy:

```bash
python -E -P analysis/rebaseline.py piloto  --saida <copia de runs/rebaseline> --matriz runs/rebaseline/matriz.tsv
python -E -P analysis/rebaseline.py tabelas --saida <copia de runs/rebaseline> --matriz runs/rebaseline/matriz.tsv --destino <dir>
```

Os contrastes da seção 7 do PR (Mann-Whitney por percentil, *bootstrap* com 10 000 reamostragens e semente 231024,
p99 com n ≥ 1000) exigem pelo menos 8 execuções aceitas por célula (`MIN_EXEC_CONTRASTE`). Com só a noite 1 (5 por
célula), as tabelas não saem, e é por isso que a medição ficou como parcial.

Referências da parte executada: `docs/validacao-piloto-2026-11-05.md` (piloto, 12 aceitas) e
`docs/validacao-noite1-2026-11-05.md` (noite 1, retomada e contagens); situação geral em
`docs/relatorio-tecnico-final/07-historico-e-decisoes.md` (seção 7.2) e `08-desvios-ameacas-limitacoes.md`.
