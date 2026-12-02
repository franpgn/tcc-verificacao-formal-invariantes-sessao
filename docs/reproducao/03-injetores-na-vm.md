# Reprodução 03: verificação dos injetores na VM, sem carga

Antes de qualquer campanha, cada injetor foi verificado na VM, sem o programa de carga, do risco menor ao maior. Este
guia descreve a sequência executada e como repeti-la numa VM nova preparada pelo guia 02.

## 1. O que foi executado e onde estão os registros

| Etapa | O que verificou | Registros |
|---|---|---|
| Suítes com *shims* | lógica dos quatro injetores, sem tocar a rede | `scripts/inject-*.test.sh`; contagens em `docs/testes.md` |
| *Gate* G-0 a G-6 (16/10) | F2 real em `isn3` (contadores, vistas, fusão), sinais `TERM`/`KILL` com `--heal`, coexistência de F3 e F2 | `docs/relatorio-b29-implementacao-2026-10-09.md` (seção 4, definição e comandos); `docs/relatorio-tb-gate-g0-2026-10-16.md`, `docs/relatorio-tb-v3-execucao-2026-10-16.md`; *scripts* e brutos em `runs/gate-b29/` |
| Etapas S0 a S7 (27/10 a 05/11) | S1 leitura e suítes na VM; S2 o *kernel* aceita as disciplinas da F4; S3 temporizador de limpeza da F4; S4 nova partição; S5 primeira F4 real (20 % de perda por 60 s); S6 recomposição depois da partição com o injetor encerrado; S7 temporizador de segurança da F2 disparando sozinho | *scripts* e testes neste ramo (`runs/vm-s2-2026-10-27/` a `runs/vm-s7-2026-11-04/`, `runs/gate-netdegrade/`, `runs/gate-b29/g5b.sh` e `recriar.sh`); roteiros (`ROTEIRO-S*.md`), brutos e validações (`V-S*.md`) no ramo **`test/b29-gate-v4`** |
| Ensaio do F1 silencioso (05/11) | a queda com a interface desligada antes do `SIGKILL` é detectada pelo FD_ALL3, não pelo FD_SOCK2 | `docs/relatorio-f1-silencioso-2026-10-27.md`; *script* e teste neste ramo (`runs/ensaio-f1-silencioso-2026-11-04/ensaio-f1.sh`); roteiro, brutos e validação no ramo **`test/ensaio-f1-silencioso`** |

Resultado: S5, S6 e S7 válidos (S7 na terceira tentativa, depois das mitigações do hospedeiro); ensaio do F1 com 3
execuções válidas de 4 (`docs/relatorio-tecnico-final/07-historico-e-decisoes.md`, seção 7.2). No G-4 da REP=3, a
vista única de 3 nós voltou 46 s depois do fim da partição.

Há dois caminhos numa VM nova: a sequência genérica da seção 3, que usa só os injetores de `scripts/`, ou os próprios
*scripts* das etapas S e do ensaio do F1, trazidos para este ramo com as variáveis de ambiente da seção 5.

## 2. Suítes na VM

Com `flock` real (na VM, ao contrário do Git Bash, nenhum caso deve sair SKIP por falta de `flock`):

```bash
cd ~/tcc
bash scripts/inject-crash.test.sh        # 141 PASS na tag da avaliação
bash scripts/inject-partition.test.sh    # 125 PASS, 2 SKIP no hospedeiro; 101/0/1 na VM em 16/10 (versão anterior)
bash scripts/inject-netdegrade.test.sh   # 298 PASS, 1 SKIP no hospedeiro
bash scripts/inject-jitter.test.sh       # 35 PASS
bash scripts/collect-resources.test.sh   # 147 PASS
bash scripts/amostrador-infra.test.sh    # 83 PASS
bash scripts/vigia-h4.test.sh            # 21 PASS
```

As contagens de referência são as de `docs/testes.md` e dos relatórios de cada bloco. Uma contagem diferente com 0
FAIL não invalida a VM; um FAIL, sim.

## 3. Sequência genérica numa VM nova

Pré-condições: *cluster* de pé com os três nós HEALTHY (README, nível C, ou `docs/checklist-vm-nova.md`), nenhum
`tc` residual e `sudo -n true` funcionando. Rode cada bloco num `tmux`, com um segundo painel para observar.

```bash
cd ~/tcc && export PODMAN="sudo podman"
pid() { sudo podman inspect -f '{{.State.Pid}}' "$1"; }
qd()  { sudo nsenter -t "$(pid "$1")" -n tc qdisc show dev eth0; }
saude() { for p in 11222 11223 11224; do curl -s -m 3 --digest -u admin:infinispan \
  "http://127.0.0.1:$p/rest/v2/cache-managers/default/health" | tr -d ' \n' \
  | grep -o '"health_status":"[A-Z_]*","number_of_nodes":[0-9]*' || echo "$p:ERR"; done; }
mkdir -p ~/gate
```

**3.1 Interface e IPv4 nos contêineres.** Esperado `eth0` e só IPv4 na porta 7800 do JGroups (os filtros `u32` são
IPv4).

```bash
for n in isn1 isn2 isn3; do sudo nsenter -t "$(pid $n)" -n ip -br addr; done
sudo nsenter -t "$(pid isn3)" -n ss -tn | grep 7800
```

**3.2 G-0: o kernel aceita as disciplinas, sem efeito no tráfego** (endereço de teste `192.0.2.1`, TEST-NET).

```bash
P=$(pid isn3)
sudo nsenter -t $P -n tc qdisc add dev eth0 clsact
sudo nsenter -t $P -n tc filter add dev eth0 ingress protocol ip prio 1 u32 match ip src 192.0.2.1/32 action drop
sudo nsenter -t $P -n tc filter add dev eth0 egress  protocol ip prio 1 u32 match ip dst 192.0.2.1/32 action drop
sudo nsenter -t $P -n tc qdisc del dev eth0 clsact
qd isn3                                                 # esperado: noqueue, como antes
```

**3.3 Planos sem efeito.** Todos saem com 0 e não chamam `podman`, `sudo`, `nsenter` nem `tc`.

```bash
bash scripts/inject-crash.sh --dry-run
bash scripts/inject-jitter.sh --dry-run
bash scripts/inject-partition.sh --minority isn3 --dry-run
bash scripts/inject-netdegrade.sh --target isn3 --severity N3 --dry-run
```

**3.4 F3 real (G-6 parcial).** Durante a janela, `qd isn2` mostra `netem delay 20ms 13ms`; ao fim, nada.

```bash
bash scripts/inject-jitter.sh --node isn2 --duration 30; echo "rc=$?"     # rc=0
qd isn2
```

**3.5 F2 real (G-1 a G-4).** Em outro painel, durante a janela: `sudo nsenter -t $(pid isn3) -n tc -s filter show dev
eth0 ingress` (contadores crescendo) e `saude` (isn3 com 1 nó, a maioria com 2).

```bash
bash scripts/inject-partition.sh --minority isn3 --duration 90 --marker ~/gate/f2.txt; echo "rc=$?"   # rc=0
cat ~/gate/f2.txt                                       # uma linha event=start e uma event=end
qd isn3                                                 # sem clsact
for i in $(seq 1 60); do r=$(saude); echo "$(date +%T) $r"; \
  [ "$(echo "$r" | grep -c '"HEALTHY","number_of_nodes":3')" = 3 ] && break; sleep 2; done
sudo podman logs isn1 2>&1 | grep -E 'ISPN000094|ISPN000093' | tail -3   # vista de 2 e depois a fusão (MergeView de 3)
```

Referência: janela real de ~96 s entre `start` e `end`; fusão ~46 s depois do `end` (REP=3 do gate, 16/10).

**3.6 Sinais e `--heal` (G-5).**

```bash
bash scripts/inject-partition.sh --minority isn3 --duration 120 & P=$!; sleep 60; kill -TERM $P; wait $P; echo "rc=$?"
qd isn3                                                 # sem clsact: o trap limpou
bash scripts/inject-partition.sh --minority isn3 --duration 120 & P=$!; sleep 60; kill -KILL $P
qd isn3                                                 # clsact AINDA presente (esperado: nenhum trap pega SIGKILL)
bash scripts/inject-partition.sh --heal --minority isn3
qd isn3                                                 # sem clsact
```

Esperar a fusão (laço de `saude` da 3.5) antes do bloco seguinte.

**3.7 Coexistência de F3 e F2 (G-6).** Cada limpeza remove só a sua regra.

```bash
bash scripts/inject-jitter.sh --node isn2 --duration 130 &
sleep 5; bash scripts/inject-partition.sh --minority isn3 --duration 90
wait; qd isn2; qd isn3                                   # os dois limpos
```

**3.8 F4 real (S5, L-1).** 20 % de perda na saída de `isn3` para os pares, por 60 s, com o *cluster* ocioso. O injetor
mede a perda no fio com `ping` dentro do *netns* e sai com 6 se ela não bater com a configurada.

```bash
bash scripts/inject-netdegrade.sh --target isn3 --loss 20 --duration 60 --ping-count 300 --marker ~/gate/f4.txt; echo "rc=$?"
qd isn3                                                 # sem prio
```

**3.9 F1 silencioso (ensaio do F1).** O nó para sem avisar; os pares só percebem pelo FD_ALL3, ~40 s depois.

```bash
bash scripts/inject-crash.sh --node isn2 --duration 60 --marker ~/gate/f1.txt; echo "rc=$?"   # rc=0; log com ExitCode=137
cat ~/gate/f1.txt
sudo podman logs isn1 2>&1 | grep -E 'ISPN000094' | tail -2       # vista sem isn2 cerca de 40 s depois do start
```

Depois, esperar `saude` com 3 nós.

**3.10 Temporizador de segurança (S3, S7).** Os orquestradores armam, antes de cada falha de rede, uma *unit*
`systemd-run` que roda o `--heal` se o injetor morrer (`tcc-heal-*`, margem de 90 s). A prova de que essa *unit*
dispara sozinha foi feita nas etapas S3 (F4) e S7 (F2), com `runs/gate-netdegrade/l0c.sh` e `runs/gate-b29/g5b.sh`
(seção 5). Ao fim de qualquer sequência, confira que não sobrou nenhuma:

```bash
systemctl list-timers --all --no-legend 'tcc-heal*' | grep -c .   # 0
```

## 4. Critério de aprovação

Cada passo com o código de saída esperado, nenhuma regra `tc` residual nos três nós, nenhuma *unit* `tcc-heal*`
sobrando e o *cluster* de volta a HEALTHY com 3 nós depois de cada falha. Um passo fora disso pede leitura dos
registros antes de seguir para as campanhas.

## 5. Etapas S e ensaio do F1 com os *scripts* originais

Os *scripts* das etapas S2 a S7 e do ensaio do F1, com os testes deles e a única amostra de que os testes precisam
(`runs/vm-s3-2026-10-28/00-portao51-pre-console.txt`), estão neste ramo nos caminhos originais. Foram escritos para a
VM original e conferem valores dela. As linhas originais ficaram como estavam, porque os testes conferem o texto e o
SHA-256 de vários deles (o `recriar.sh`, por exemplo, tem de ser o da VM, byte a byte). Em 12/11 entraram só linhas
de sobreposição, logo depois das originais, com variáveis de ambiente cujo padrão é o valor original:

| Variável | Padrão (VM original) | *Scripts* | Numa VM nova |
|---|---|---|---|
| `TCC_DIR_ESPERADO` | `$HOME/tcc-gate` | `s4.sh` a `s7.sh`, `ensaio-f1.sh` | não precisa, com o *link* abaixo |
| `TCC_KERNEL_ESPERADO` | `6.8.0-147-generic` | `s4.sh`, `s5.sh` | `$(uname -r)` |
| `TCC_BOOT_ESPERADO` | `5d7119b8-…` (boot do S4) | `s4.sh` | `$(cat /proc/sys/kernel/random/boot_id)` |
| `TCC_JAR_ESPERADO` | `3594c690…` (*jar* do S4) | `s5.sh` | SHA-256 do `workload/target/session-workload-*.jar` construído |
| `TCC_JAR_RB_SHA`, `TCC_LISTA_RB_SHA` | `5eced136…`, `003814e9…` (*rebaseline* congelado) | `ensaio-f1.sh` | SHA-256 do *jar* do `--rb-dir` e a lista recalculada (abaixo) |

`s5.sh`, `s6.sh`, `s7.sh` e `ensaio-f1.sh` já recebiam o `boot_id` por `--boot-esperado`. O `recriar.sh` e o
`g-lib.sh` trabalham em `~/tcc-gate` (o `g-lib.sh` aceita `TCC_DIR`); a forma mais simples numa VM nova é um *link*
com esse nome para o clone e rodar tudo a partir dele. Cada etapa pede um GO digitado no terminal, e as de S4 em diante
rodam dentro de um `tmux` aberto sob a trava da VM:

```bash
ln -s ~/tcc ~/tcc-gate && cd ~/tcc-gate
export PODMAN="sudo podman" TCC_KERNEL_ESPERADO=$(uname -r)
B=$(cat /proc/sys/kernel/random/boot_id)
bash runs/gate-netdegrade/l0.sh                       # S2: o kernel aceita prio, netem e u32 (sem efeito no tráfego)
bash runs/gate-netdegrade/l0c.sh                      # S3: o temporizador de limpeza da F4 dispara sozinho
bash runs/vm-s3-2026-10-28/02-pos-l0c-leitura.sh      #     leitura depois do S3
flock /var/lock/tcc-vm.lock tmux new -s gate          # as etapas seguintes, dentro deste tmux, de ~/tcc-gate
TCC_BOOT_ESPERADO=$B bash runs/vm-s4-2026-10-28/s4.sh # S4: partição de 90 s em isn3 com coleta mínima
TCC_JAR_ESPERADO=$(sha256sum workload/target/session-workload-0.1.0-SNAPSHOT.jar | cut -c1-64) \
  bash runs/vm-s5-2026-10-28/s5.sh --boot-esperado $B                                  # S5: F4 real, 20 % por 60 s
bash runs/vm-s6-2026-11-04/s6.sh --boot-esperado $B --bloco-anterior runs/vm-s5-2026-10-28/vm-<UTC>   # S6
bash runs/vm-s7-2026-11-04/s7.sh --boot-esperado $B --bloco-anterior runs/vm-s6-2026-11-04/vm-<UTC>   # S7
```

O ensaio do F1 roda contra o código congelado da nova medição de referência (`--rb-dir`, um `git archive` de
`20805b0` com o *jar* construído; guia 05) e lê o bloco do S7:

```bash
RB=~/rb-20805b0
export TCC_JAR_RB_SHA=$(sha256sum $RB/workload/target/session-workload-0.1.0-SNAPSHOT.jar | cut -c1-64)
export TCC_LISTA_RB_SHA=$(bash runs/ensaio-f1-silencioso-2026-11-04/ensaio-f1.sh --hashes | head -7 \
  | sed 's/^[0-9a-f]* \*//' | (cd $RB && xargs sha256sum -b) | sha256sum | cut -c1-64)
read -rs RB_PASSWORD && export RB_PASSWORD
bash runs/ensaio-f1-silencioso-2026-11-04/ensaio-f1.sh --rb-dir $RB --boot-esperado $B \
  --bloco-anterior runs/vm-s7-2026-11-04/vm-<UTC>
```

O que cada etapa confere, os critérios de validade e os resultados da VM original estão nos `ROTEIRO-S*.md`, nos
`V-S*.md` e no `ROTEIRO-ENSAIO-F1.md` dos ramos `test/b29-gate-v4` e `test/ensaio-f1-silencioso`
(`git show origin/test/b29-gate-v4:runs/vm-s5-2026-10-28/ROTEIRO-S5.md`, por exemplo). Os testes com *shims* rodam sem
VM; alguns comparam os arquivos com commits desses ramos (`902654b`, `f276676`), que um clone normal traz:

```bash
bash runs/gate-b29/recriar.test.sh
bash runs/gate-b29/g5b.test.sh
bash runs/gate-netdegrade/l-gate.test.sh
bash runs/vm-s4-2026-10-28/s4.test.sh
bash runs/vm-s5-2026-10-28/s5.test.sh
bash runs/vm-s6-2026-11-04/s6.test.sh
bash runs/vm-s7-2026-11-04/s7.test.sh
bash runs/ensaio-f1-silencioso-2026-11-04/ensaio-f1.test.sh     # o mais longo (~30 min)
```
