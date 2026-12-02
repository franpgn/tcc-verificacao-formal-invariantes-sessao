# Reprodução 06: avaliação do controlador

A avaliação compara, na partição de rede (F2), o controlador observando e ativo, combinado com a regra de fusão atual
do Infinispan ou com a regra A1, num fatorial 2×2 por bloco. Quatro células descritivas (sem falha, F1, F3 e F4)
mostram o comportamento fora da partição. Roda na VM preparada pelo guia 02. As invocações abaixo são as registradas
na campanha oficial (`fat-infra/cmd-fat-nucleo.sh`, `cmd-fat-extra.sh`, `cmd-fat-reposicoes.sh` e `vars.sh` da
entrega), com os caminhos trocados por variáveis.

## 1. Pré-registros

| Registro | Documento | O que fixa |
|---|---|---|
| DT-027 (desenho executado) | `docs/pre-registro-benchmark-refeito-complemento-1-2026-11-06.md` | fatorial 2×2 na F2 com 12 blocos; células descritivas; Holm m = 2 entre os dois efeitos; perda permanente e exposição como secundárias; teto h4 de 20 blocos; semente de ordem `20261106` |
| DT-028 (valores) | `docs/pre-registro-benchmark-refeito-parte2-2026-11-06.md` | limiares do controlador, `s3_replay_late_max` 306, `fusao_teto_s` 72, `acaoP1` AC-7, *log* dos contêineres |
| DT-026 | `docs/pre-registro-benchmark-refeito-2026-11-06.md` | sonda de *replay*, varredura, V por pares distintos, carga L+ |
| DT-021 (regras estatísticas que as seguintes não mudaram) | `docs/pre-registro-b40-avaliacao-2026-11-05.md`, `docs/pre-registro-b40-avaliacao-parte2-2026-11-06.md` | troca de sinal exata, interseção-união, não inferioridade de 10 % no p99 e na vazão útil, secundários |
| DT-018, DT-019, DT-023 | `docs/pre-registro-rebaseline-complemento-3-2026-11-04.md`, `docs/pre-registro-calibracao-s3-complemento-2-2026-11-05.md` | h4 e regra de memória |

A cadeia completa, com datas e o que cada registro substituiu, está na seção 6.1 de
`docs/relatorio-tecnico-final/06-protocolo-e-instrumentacao.md`. O roteiro executado é
`docs/roteiro-avaliacao-fatorial-2026-11-06.md`.

## 2. Desenho

| Célula | Falha (nó, duração) | Papel | Braços | Blocos | Fase |
|---|---|---|---|---|---|
| ASYNC-F2 | partição de `isn3`, 90 s nominais (~96 s efetivos) | teste | PO, PL, AO, AL | 12 | `nucleo` |
| ASYNC-none | nenhuma | descritiva | A, B | 4 | `nucleo` |
| ASYNC-F3 | `netem delay 20ms 13ms distribution normal` em `isn2`, 251 s | descritiva | A, B | 4 | `nucleo` |
| ASYNC-F1 | queda silenciosa de `isn2`, 60 s | descritiva | A, B | 4 | `extra` |
| ASYNC-F4 | 20 % de perda na saída de `isn3` (N3), 90 s | descritiva | A, B | 4 | `extra` |

P = regra atual (`PREFERRED_NON_NULL`, `cluster/caches/sessions-async.json`); A = regra A1
(`cluster/caches/sessions-async-a1.json`, classe `br.unipampa.tcc.servidor.PoliticaFusaoSessoes`). O = controlador
`shadow` (decide e registra, não age); L = `active` com a ação AC-7 (o nó suspeito passa a ignorar o `sessions-async`).
Nas descritivas, A = `shadow` e B = `active`, ambos com a regra atual. Cada execução: 300 s de carga S3 com a carga L+
(`--s3-users 40 --s3-think-ms 500 --s3-session-median-sec 10 --s3-logout-prob 0.9 --s3-admin-mean-sec 5`),
aquecimento de 30 s, falha a +49 s da âncora, janela de recuperação de 191 s, laço de convergência a cada 4 s até
600 s, *replay* tardio até 306 sessões, espera pela fusão até 72 s antes da varredura final, teto de 1019 s. Todos os
números vêm do arquivo de parâmetros, cada um com a sua origem.

Matriz: 80 execuções, 28 blocos (0 a 27), semente da execução 800 000 + 100·bloco, a mesma para os braços do bloco.

## 3. Preparação

### 3.1 Código, programa e extensão

```bash
CS3=~/tcc; cd $CS3                                          # clone de main
git diff --stat 4b96798 HEAD -- workload extensao-servidor analysis   # vazio: o código da avaliação é o mesmo
mvn -q -f workload/pom.xml -DskipTests package
mvn -q -f extensao-servidor/pom.xml -DskipTests package
JAR=$CS3/workload/target/session-workload-0.1.0-SNAPSHOT.jar;  JAR_SHA=$(sha256sum $JAR | cut -c1-64)
EXT_SHA=$(sha256sum $CS3/extensao-servidor/target/tcc-extensao-servidor.jar | cut -c1-64)
```

Os dois *jars* não são reprodutíveis byte a byte; os oficiais foram `6fda9330…` (programa) e `83588127…` (extensão).
A campanha oficial levou à VM um `git archive` do commit `4b96798` (`cs3-4b96798.tar`, `e880fd6e…`) e os *jars*
construídos no hospedeiro, conferidos por SHA-256 dos dois lados (roteiro, seções 2.1 e 2.3). Rodar do clone de `main`
é equivalente: entre `4b96798` e `main`, em `scripts/` e `cluster/` só mudaram o bit de execução e a pasta nova
`cluster/avaliacao/` (`git diff --stat 4b96798 HEAD -- scripts cluster`).

Conferências dos arquivos congelados (roteiro, seção 2.1): 18 dos 21 SHA-256 de `congelados-fat.sha256` estão
escritos no roteiro (injetores, amostrador, `h4.py`, `cria-caches.sh`, coletor, XML, JGroups, controlador da
calibração e os sete JSON de *caches*) e dão OK no clone; os outros três (*compose*, *loggers* e `ajusta-log.sh`)
foram tirados da própria tag. Por exemplo:

```bash
sha256sum cluster/caches/sessions-async.json cluster/caches/sessions-async-a1.json   # b68c3ca5... e df3c290d...
bash scripts/ajusta-log.sh --validar                                                  # duas categorias em FATAL, rc=0
grep -c 'tcc-extensao-servidor.jar:/opt/infinispan/server/lib/tcc-extensao-servidor.jar:ro' cluster/podman-compose-sem-caches.yml   # 3
```

### 3.2 Entradas

As cinco entradas da avaliação oficial estão em `cluster/avaliacao/entradas/`, com `SHA256SUMS`. Elas saíram da
derivação da recalibração (`cluster/avaliacao/derivacao/`) pelo gerador do roteiro (guia 04, seção 3.6); só a matriz
não depende de dados e se regenera pela semente.

```bash
E=$CS3/cluster/avaliacao/entradas; mkdir -p ~/fat-infra
(cd $E && sha256sum -c SHA256SUMS)                                   # 5 OK
python3 -I scripts/campanha_s3_matriz.py gerar --modo fatorial \
  --nucleo "ASYNC-F2:teste:12,ASYNC-none:descritiva:4,ASYNC-F3:descritiva:4" \
  --extras "ASYNC-F1:descritiva:4,ASYNC-F4:descritiva:4" \
  --ordem-seed 20261106 --s0 800000 --passo-semente 100 --i0 0 --b0 0 --saida ~/fat-infra/matriz-regenerada.tsv
cmp ~/fat-infra/matriz-regenerada.tsv $E/matriz-fatorial.tsv && echo "matriz igual a oficial"
python3 -I scripts/campanha_s3_conferir.py pareamento --matriz $E/matriz-fatorial.tsv
#   formato fatorial (14 colunas); linhas 80; blocos_ab 16; blocos_fatorial 12; sem_bloco 0; fusao pnn,a1
```

Quem refizer a recalibração e quiser os próprios limiares troca `E` pela pasta que o gerador escreveu (guia 04, seção
3.6); a matriz continua a mesma. Conferência das entradas pelo conferidor do orquestrador:

```bash
C=scripts/campanha_s3_conferir.py
python3 -I $C parametros --arquivo $E/campanha-s3-avaliacao.json --t-enc-pior-s 21 --sonda-replay | tail -9
python3 -I $C controlador --arquivo $E/controlador-avaliacao-s3.json --hotrod-timeout-ms 2000 \
  --exigir-politica --exigir-p2-desabilitada --exigir-acao-p1 AC-7
for p in async sync; do python3 -I $C referencia --arquivo $E/referencia-S3-$p.json --perfil $p | tail -1; done
```

SHA-256 oficiais: `163b88b0…` (controlador), `5959a349…` (parâmetros, 31 números), `dec07fb7…` e `32bb1c60…`
(referências), `406a845c…` (matriz).

### 3.3 Variáveis e plano

```bash
MFAT=$E/matriz-fatorial.tsv;                 MFAT_SHA=$(sha256sum $MFAT | cut -c1-64)
PFAT=$E/campanha-s3-avaliacao.json;           PFAT_SHA=$(sha256sum $PFAT | cut -c1-64)
CTRL=$E/controlador-avaliacao-s3.json;        CTRL_SHA=$(sha256sum $CTRL | cut -c1-64)
REF_A=$E/referencia-S3-async.json;            REF_A_SHA=$(sha256sum $REF_A | cut -c1-64)
REF_S=$E/referencia-S3-sync.json;             REF_S_SHA=$(sha256sum $REF_S | cut -c1-64)
SFAT=$CS3/runs/campanha-s3-fatorial
OFAT="--swap-limite-kb 1048576 --exigir-trilha-completa --sonda-replay --extensao-sha256 $EXT_SHA"
for F in nucleo extra; do
  bash scripts/run-campanha-s3.sh --dry-run --matriz $MFAT --matriz-sha256 $MFAT_SHA --fase $F \
    --parametros $PFAT --parametros-sha256 $PFAT_SHA --controlador $CTRL --controlador-sha256 $CTRL_SHA \
    --referencia-async $REF_A --referencia-async-sha256 $REF_A_SHA --referencia-sync $REF_S --referencia-sync-sha256 $REF_S_SHA \
    --jar $JAR --jar-sha256 $JAR_SHA --saida $SFAT $OFAT 2>&1 | tee ~/fat-infra/dry-run-$F.txt | grep -E '^(DRY-RUN|PLANO execucoes|Erro)'
done
```

Esperado (roteiro, seção 2.4): `PLANO execucoes=64` no `nucleo` e `16` na `extra`; as linhas `DRY-RUN` dos parâmetros
(31 números, todos com origem), do controlador (`acao_p1=AC-7`, `p2_habilitada=false`), das opções, da carga S3, da
fusão (`pnn` e `a1` no `nucleo`), da espera pela fusão (72 s), da extensão ("montado nos 3 nos (SHA-256 confere)") e
dos *loggers* (duas categorias em `FATAL`); a primeira execução `PLANO i=0 … bloco=0 braco=PO controller=shadow
fusao=pnn seed=800000`.

### 3.4 Ambiente antes do GO

- VM sem outra fase em curso: `pgrep -af 'run-campanha-s3|run-rebaseline'` vazio, trava `/var/lock/tcc-vm.lock`
  livre, nenhuma *unit* `tcc-heal*` nem `tcc-amostrador-*`.
- Disco livre na VM de pelo menos 4,8 GiB (`df -h /`).
- *Log* dos contêineres em `k8s-file` com teto de 512 MB (o *compose* declara; conferir com
  `sudo podman inspect isn1 --format '{{.HostConfig.LogConfig.Type}} {{.HostConfig.LogConfig.Size}}'` depois de uma
  recriação). Se o `podman-compose` não traduzir o bloco `logging`, as alternativas estão no roteiro, seção 2.6.
- Hospedeiro em silêncio há pelo menos 5 min (guia 02, seção 2.1).

## 4. Critérios de recusa e de parada

O orquestrador recria o *cluster* (*compose* sem *caches*, `down` e `up`), cria os seis *caches* com a variante de
fusão do braço, põe os níveis de *log*, confere a configuração nos três nós e passa pelo portão K1 antes de cada
execução. Depois, aplica o critério h4 e grava o veredito (`ACEITA`, `DESCARTADA-INFRA` ou `PULADA`) em
`checagem.json` (`docs/relatorio-tecnico-final/06-protocolo-e-instrumentacao.md`, seção 6.9):

| Regra | O que acontece |
|---|---|
| portão K1 | 3 nós saudáveis há 60 s, sem rebalanceamento e sem `netem`, antes de cada execução |
| h4a, h4b, h4c | na janela de medição, 1,5 s ou mais de pressão de E/S *full* em 10 s, intervalo entre amostras de 3 s ou mais, ou cobertura incompleta: DESCARTADA-INFRA, sem olhar desfecho |
| reposição | o bloco que perde um braço é refeito inteiro, com bloco e semente novos, uma vez só; o braço restante de um bloco perdido vira PULADA |
| teto de reposições | 20 blocos |
| parada h4 | 5 h4 entre as últimas 12 execuções, 4 seguidas, um h4c ou amostrador inativo: a fase para com código 10 |
| memória | *swap* ≥ 1 GiB no portão: recria o *cluster* e roda a mesma execução; se continuar alto, para com código 11 |
| política de fusão | a do braço não ficou nos três nós: DESCARTADA-INFRA sem carga; três seguidas da mesma variante param a fase (código 6) |
| níveis de *log* | `ajusta-log.sh` falhou: a fase para (código 6) |
| trilha incompleta | trilha de decisões sem `fim` ou com linhas perdidas: DESCARTADA-INFRA (`--exigir-trilha-completa`) |
| teto de tempo | `timeout -k 23s 1019s` por execução |
| arquivo `PARAR` | `touch $SFAT/PARAR` para a fase entre execuções |

Códigos de saída do orquestrador: 0 fase concluída ou parada por `PARAR`; 2 uso; 3 dependência ausente; 4 pré-voo
recusado; 5 GO não dado; 6 erro de infraestrutura; 10 parada; 11 parada de memória. A última linha de
`$SFAT/<fase>/orquestrador.log` traz o código e o motivo.

## 5. Execução

```bash
cd $CS3; tmux new -s fat
H4=diag-$(date -u +%Y%m%dT%H%M%SZ)
bash scripts/amostrador-infra.sh iniciar --id $H4 --espelho-dir ~/fat-infra/$H4
bash scripts/amostrador-infra.sh estado --id $H4
BOOT=$(cat /proc/sys/kernel/random/boot_id)
export CS_PASSWORD="$(sed -n 's/^ *- PASS=//p' cluster/podman-compose-sem-caches.yml | head -1)"
for F in nucleo extra reposicoes; do cat > ~/fat-infra/cmd-fat-$F.sh <<EOF
#!/bin/bash
cd $CS3 || exit 2
export CS_PASSWORD="\$(sed -n 's/^ *- PASS=//p' cluster/podman-compose-sem-caches.yml | head -1)"
bash scripts/run-campanha-s3.sh --matriz $MFAT --matriz-sha256 $MFAT_SHA --fase $F \\
  --parametros $PFAT --parametros-sha256 $PFAT_SHA --controlador $CTRL --controlador-sha256 $CTRL_SHA \\
  --referencia-async $REF_A --referencia-async-sha256 $REF_A_SHA --referencia-sync $REF_S --referencia-sync-sha256 $REF_S_SHA \\
  --jar $JAR --jar-sha256 $JAR_SHA --boot-esperado $BOOT --h4-id $H4 --saida $SFAT $OFAT
rc=\$?; printf '\nORQ_RC=%s %s\n' "\$rc" "\$(date -u +%FT%TZ)"
EOF
done
bash ~/fat-infra/cmd-fat-nucleo.sh
```

GO, digitado no terminal do orquestrador: `go nucleo <AAAA-MM-DD>` no início e `go rede 0` (na ordem de 20261106 a
i = 0 é uma F2). Depois do `nucleo`, `bash ~/fat-infra/cmd-fat-extra.sh` com `go extra <data>` e `go rede 66` (a
primeira F4; a F1 não pede GO de rede).

Se a VM reiniciar entre fases (foi o que aconteceu em 07/11, por queda de energia do hospedeiro), o `boot_id` e o
amostrador mudam: inicie um amostrador novo e regenere os comandos com o `BOOT` e o `H4` novos (roteiro, seção 5.0).
Nenhuma execução pode atravessar um reinício; com código 10 no meio de uma fase, a retomada é decisão de quem conduz.

Reposições, uma vez, depois do fim da `extra`:

```bash
python3 -I scripts/campanha_s3_matriz.py repor --matriz $MFAT --saida $SFAT --ordem-seed 20261106 --s0 800000 \
  --passo-semente 100 --teto-h4 20 --dry-run
python3 -I scripts/campanha_s3_matriz.py repor --matriz $MFAT --saida $SFAT --ordem-seed 20261106 --s0 800000 \
  --passo-semente 100 --teto-h4 20
python3 -I scripts/campanha_s3_conferir.py pareamento --matriz $SFAT/reposicoes/reposicoes.tsv
bash ~/fat-infra/cmd-fat-reposicoes.sh          # GO: go reposicoes <data> e go rede <i> da primeira F2/F3/F4
bash scripts/amostrador-infra.sh parar --id $H4 --espelho-dir ~/fat-infra/$H4
```

Os blocos repostos começam no 28 (semente 802 800, i = 80). O `repor` sai com 3 se o teto h4 estourar. Bloco reposto
perdido de novo não é reposto outra vez.

### 5.1 Vigia por execução e supervisor

A conferência de protocolo da campanha oficial foi o `fat-conferir.py`, embutido no roteiro (seção 11.3), depois de
cada veredito. O supervisor `supervisor-cs3.sh` (seção 11.2) digitou os GO e vigiou o progresso; ele é opcional.

```bash
extrair() { awk -v m="<!-- arquivo: $2 -->" '$0 == m {f = 1; next} f == 1 && /^```/ {f = 2; next} f == 2 && /^```$/ {exit} f == 2 {print}' "$1"; }
R=docs/roteiro-avaliacao-fatorial-2026-11-06.md
for f in recriar-cs3.sh supervisor-cs3.sh fat-conferir.py; do extrair $R $f > ~/fat-infra/$f; done
(cd ~/fat-infra && sha256sum recriar-cs3.sh supervisor-cs3.sh fat-conferir.py)   # e8b96d61..., f606b9e2..., 28f99667...
python3 -I ~/fat-infra/fat-conferir.py piloto $SFAT --desde-i <i> --ate-i <i> --extensao-sha256 $EXT_SHA
```

O piloto embutido da campanha oficial foi a leitura dos três primeiros blocos (i = 0 a 7) antes de seguir; o
*checklist* só olha protocolo, nunca V, latência, vazão ou convergência. `FALHA` só de veredito e h4 numa
DESCARTADA-INFRA por h4 não pede nada; `FALHA` de outro item pede `touch $SFAT/PARAR` e leitura dos registros.

## 6. Fim e o que comparar

```bash
cd $SFAT
for d in exec-*/; do [ -f $d/MANIFEST.sha256 ] && (cd $d && sha256sum -c --quiet MANIFEST.sha256) || echo "sem MANIFEST ou DIVERGE: $d"; done
python3 -I ~/fat-infra/fat-conferir.py execucoes $SFAT --tsv ~/fat-infra/execucoes-final.tsv | grep -E '^BLOCOS'
awk -F'\t' 'NR>1{print $2, $3}' manifesto-bracos.tsv | sort | uniq -c       # só blocos completos (gravado pelo orquestrador)
systemctl list-timers --all --no-legend 'tcc-heal*' | grep -c .                # 0
```

Referência oficial (`docs/relatorio-tecnico-final/05-resultados.md`, seção 5.2, e
`06-protocolo-e-instrumentacao.md`, seção 6.10): 90 execuções, 80 ACEITA, 6 DESCARTADA-INFRA (todas por h4a), 4
PULADA; blocos completos F2 12, F3 4, sem falha 4, F4 4, F1 3; 5 blocos repostos de 20; `manifesto-bracos.tsv` com
78 linhas. A coleta levou cerca de 11 horas: `nucleo` das 00:33 às 07:41 UTC, `extra` e `reposicoes` das 15:18 às
19:33 UTC de 07/11, com a queda de energia entre as duas. O número de descartes por h4 depende do disco do
hospedeiro e não precisa coincidir. A análise dos dados que você gerar está no guia 07.
