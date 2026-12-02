# Checklist de VM nova: testes mínimos

Serve para validar o README numa VM criada do zero. Não roda campanha nenhuma: cada passo é curto, tem o comando, o
resultado esperado e o tempo aproximado. Siga na ordem; um passo que falha bloqueia os seguintes que dependem dele.
Use uma só sessão de *shell* do passo 12 em diante: as funções `saude` e `pid` definidas nele são usadas depois.
Os detalhes de cada passo estão em `docs/reproducao/02-maquina-virtual.md` (VM) e `docs/reproducao/03-injetores-na-vm.md`
(injetores).

VM de referência: Ubuntu Server 24.04 LTS, 4 vCPU, 8 GB de RAM fixa, disco de 40 GB, Hyper-V geração 2 na
*Default Switch*. Tempo total estimado: **cerca de 2 h**, das quais ~40 min de criação e instalação da VM. Os passos 1
a 3 exigem o operador da máquina (PowerShell como administrador, console da VM e a primeira senha do SSH); do passo 4 em diante,
tudo roda pelo SSH.

| # | Passo | Quem | Tempo |
|---|---|---|---|
| 1 | Hyper-V ativo e VM criada (PowerShell como administrador) | **operador** | 10 min |
| 2 | Ubuntu instalado (console `vmconnect`) | **operador** | 20 min |
| 3 | Acesso por SSH a partir do hospedeiro (a senha da VM é digitada uma vez) | **operador**, depois qualquer um | 5 min |
| 4 | Pacotes, disco e `sudo` | | 15 min |
| 5 | Portão do `netem` na VM | | 2 min |
| 6 | Podman com netavark e a imagem do Infinispan | | 5 min |
| 7 | Clone, finais de linha e bit de execução | | 3 min |
| 8 | Construção do programa e da extensão | | 5 a 10 min |
| 9 | Suítes rápidas, sem *cluster* | | 10 min |
| 10 | Matrizes, entradas publicadas e gerador | | 2 min |
| 11 | TLC curto (opcional) | | 3 min |
| 12 | *Cluster* de três nós | | 3 min |
| 13 | *Caches* com a regra A1 e níveis de *log* | | 2 min |
| 14 | O *kernel* aceita as disciplinas no contêiner | | 1 min |
| 15 | *Smoke* da F3 | | 2 min |
| 16 | *Smoke* da F2 | | 4 min |
| 17 | *Smoke* da F4 | | 3 min |
| 18 | *Smoke* da F1 | | 4 min |
| 19 | Execução curta do cenário S3 | | 4 min |
| 20 | Amostrador h4 | | 2 min |
| 21 | Limpeza | | 1 min |

## 1. Hyper-V ativo e VM criada

PowerShell como administrador no hospedeiro. Comandos completos em `docs/reproducao/02-maquina-virtual.md`, seção 2.

```powershell
Get-Service vmms | Select-Object Name, Status
# criar a VM com o bloco da seção 2 do guia 02 ($nome = "tcc-repro"), depois:
Get-VM tcc-repro | Select-Object Name, State, ProcessorCount, MemoryStartup
Get-VMMemory -VMName tcc-repro | Select-Object DynamicMemoryEnabled, Startup
```

Esperado: `vmms` em `Running`; VM `Running` com 4 processadores, 8 GB e `DynamicMemoryEnabled` igual a `False`.

## 2. Ubuntu instalado

Pelo `vmconnect`: usuário com `sudo`, OpenSSH marcado, **nenhum *snap*** na tela "Featured Server Snaps". Depois, tirar
a ISO e reiniciar (guia 02, seção 2).

```bash
grep PRETTY_NAME /etc/os-release
snap list 2>/dev/null | grep -i microk8s || echo "sem microk8s"
ip -br addr
```

Esperado: `Ubuntu 24.04` (LTS); `sem microk8s`; um IPv4 na interface da VM (anote para o SSH).

## 3. Acesso por SSH a partir do hospedeiro

As VMs anteriores foram operadas do Git Bash do hospedeiro por SSH com chave, sem senha, como no roteiro da avaliação
(`docs/roteiro-avaliacao-fatorial-2026-11-06.md`, seção 0): uma chave ed25519 só para a VM, `BatchMode=yes`,
`HostKeyAlias` fixo (o IP muda a cada reinício da *Default Switch*) e o IP descoberto pelo MAC da VM. No Git Bash do
hospedeiro, uma vez:

```bash
ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519_tccrepro
```

Na VM, pelo console (`vmconnect`), anote o IP (`ip -br addr`). No hospedeiro, autorize a chave uma vez, digitando a
senha do usuário da VM quando pedida:

```bash
VMIP=<ip da VM>; U=<usuario da VM>
cat ~/.ssh/id_ed25519_tccrepro.pub | ssh -o HostKeyAlias=tcc-repro "$U@$VMIP" \
  'mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys'
SSHO=(-o BatchMode=yes -o ConnectTimeout=10 -o HostKeyAlias=tcc-repro -i "$HOME/.ssh/id_ed25519_tccrepro")
ssh "${SSHO[@]}" "$U@$VMIP" 'hostname; uname -r'
vm() { sed 's/\r$//' | ssh "${SSHO[@]}" "$U@$VMIP" 'bash -s'; }
```

A função `vm` manda um bloco de comandos para a VM: `vm <<'FIM'`, as linhas do bloco e `FIM`. Quando o IP mudar, ache
o novo pelo MAC da VM, em PowerShell (o `Get-VMNetworkAdapter` pede permissão de Hyper-V; o `Get-NetNeighbor`, não):

```powershell
Get-VMNetworkAdapter -VMName tcc-repro | Select-Object MacAddress, IPAddresses
Get-NetNeighbor -LinkLayerAddress <MAC com hifens, ex.: 00-15-5D-xx-xx-xx> | Select-Object IPAddress, State
```

Esperado: o `ssh` sem senha imprime o nome da VM e o *kernel*. O `sudo` sem senha (passo 4) completa o acesso não
interativo. Os passos seguintes podem rodar pelo SSH, menos os que pedem GO digitado num terminal, que precisam de um
`tmux` na VM (`ssh -t ... tmux new -s tcc`).

## 4. Pacotes, disco e `sudo`

```bash
sudo apt update && sudo apt -y upgrade          # se trocou o kernel: sudo reboot e continuar
sudo apt install -y git curl tmux openjdk-17-jdk maven python3 python3-venv python-is-python3 \
  podman podman-compose netavark aardvark-dns iproute2 iputils-ping util-linux linux-modules-extra-$(uname -r)
dpkg -l "linux-modules-extra-$(uname -r)" | grep ^ii
sudo lvextend -r -l +100%FREE /dev/ubuntu-vg/ubuntu-lv; df -h /
echo "$(id -un) ALL=(ALL) NOPASSWD: ALL" | sudo tee /etc/sudoers.d/tcc && sudo chmod 440 /etc/sudoers.d/tcc
sudo -n true && echo "sudo ok"
java -version 2>&1 | head -1; mvn -v | head -1; python3 --version; podman --version; podman-compose --version | tail -1
```

Esperado: o `linux-modules-extra` do kernel em execução instalado (linha `ii`); `/` com quase todo o disco (cerca de
37 GB); `sudo ok`; OpenJDK 17, Maven, Python 3.12, Podman 4.9.x e `podman-compose` 1.0.x. Anote as versões: as que o
README marca como "a confirmar" se confirmam aqui.

## 5. Portão do `netem` na VM

```bash
sudo modprobe sch_netem && lsmod | grep -c sch_netem
IF=$(ip route show default | awk '{print $5; exit}'); echo "$IF"
sudo tc qdisc add dev "$IF" root netem delay 20ms 13ms distribution normal && sudo tc qdisc show dev "$IF" && sudo tc qdisc del dev "$IF" root
sudo tc qdisc show dev "$IF"
```

Esperado: `1`; o nome da interface (no Hyper-V costuma ser `eth0`, mas use o que aparecer); o `show` lista
`netem ... delay 20ms 13ms`; depois do `del`, nenhuma linha `netem`. **Se falhar, parar**: F3 e F4 não rodam nesta VM.

## 6. Podman com netavark e a imagem do Infinispan

```bash
sudo podman info --format '{{.Host.NetworkBackend}}'
sudo podman pull quay.io/infinispan/server:15.0.21.Final
sudo podman images | grep infinispan/server
```

Esperado: `netavark` (se vier `cni`, ver guia 02, seção 4.1); a imagem `15.0.21.Final` listada.

## 7. Clone, finais de linha e bit de execução

```bash
git clone https://github.com/franpgn/tcc-verificacao-formal-invariantes-sessao.git ~/tcc
cd ~/tcc && git log -1 --format='%h %s'
git merge-base --is-ancestor pratica-final-2026-11-11 HEAD && echo "contem a tag"
git merge-base --is-ancestor 4b96798 HEAD && echo "4b96798 e ancestral"
grep -rlI $'\r' scripts spec cluster analysis workload extensao-servidor || echo "sem CR"
sha256sum cluster/controlador/controlador-calibracao-s3.json cluster/caches/sessions-async-a1.json | cut -c1-16
ls -l scripts/*.sh spec/*.sh | grep -vc '^-rwx'
```

Esperado: a ponta de `main`; `contem a tag`; `4b96798 e ancestral`; `sem CR`; `c4e05c3cc40c1900` e
`df3c290dfe424ab8`; `0` (todos os `*.sh` de `scripts/` e `spec/` com bit de execução).

## 8. Construção do programa e da extensão

```bash
cd ~/tcc
mvn -q -f workload/pom.xml -DskipTests package
mvn -q -f extensao-servidor/pom.xml -DskipTests package
ls -l workload/target/session-workload-0.1.0-SNAPSHOT.jar extensao-servidor/target/tcc-extensao-servidor.jar
```

Esperado: os dois arquivos. A primeira construção baixa as dependências do Maven e demora mais.

## 9. Suítes rápidas, sem *cluster*

```bash
cd ~/tcc
(cd extensao-servidor && mvn -q test) && echo "extensao ok"
python3 -I -m unittest discover -s scripts -p "test_*.py" 2>&1 | tail -3
bash scripts/inject-jitter.test.sh   | tail -1
bash scripts/inject-crash.test.sh    | tail -1
bash scripts/cria-caches.test.sh     | tail -1
bash scripts/ajusta-log.test.sh      | tail -1
bash runs/gate-b29/recriar.test.sh   | tail -1
```

Esperado: `extensao ok` (47 testes); `Ran 150 tests` e `OK`; `35 PASS, 0 FAIL`; `141 PASS, 0 FAIL`; `26 PASS, 0 FAIL`;
`36 PASS, 0 FAIL`; o teste do `recriar.sh` com 0 FAIL. O que importa é 0 FAIL; uma contagem um pouco diferente vale anotar. As suítes longas (programa de
carga, ~5 min; orquestrador, ~2,8 h) ficam para depois (README, nível A).

## 10. Matrizes, entradas publicadas e gerador

```bash
cd ~/tcc; M=$(mktemp -d)
python3 -I scripts/campanha_s3_matriz.py gerar --modo fatorial \
  --nucleo "ASYNC-F2:teste:12,ASYNC-none:descritiva:4,ASYNC-F3:descritiva:4" \
  --extras "ASYNC-F1:descritiva:4,ASYNC-F4:descritiva:4" \
  --ordem-seed 20261106 --s0 800000 --passo-semente 100 --i0 0 --b0 0 --saida $M/fatorial.tsv
python3 -I scripts/campanha_s3_matriz.py gerar --modo calibracao \
  --celulas "ASYNC-none:calibracao:5,ASYNC-F1:calibracao:5,ASYNC-F2:calibracao:5,SYNC-F2:calibracao:3,SYNC-none:calibracao:3,ASYNC-F4:calibracao:5" \
  --ordem-seed 20261106 --s0 700000 --passo-semente 100 --i0 0 --saida $M/recalibracao.tsv
python3 -I scripts/rebaseline_matriz.py gerar --ordem-seed 231023 --s0 50000 --saida $M/rebaseline.tsv
sha256sum $M/*.tsv | cut -c1-16
```

Esperado: `406a845cd785cb29` (fatorial), `8654900cd23b9b46` (*rebaseline*), `3f20219d2e8f01de` (recalibração), os
SHA-256 das matrizes oficiais.

Entradas da avaliação publicadas e a cadeia que as gera: os parâmetros da recalibração a partir do arquivo embutido no
roteiro do X-17, e as quatro entradas a partir da derivação publicada.

```bash
(cd cluster/avaliacao/entradas && sha256sum -c SHA256SUMS) && (cd cluster/avaliacao/derivacao && sha256sum -c SHA256SUMS)
extrair() { awk -v m="<!-- arquivo: $2 -->" '$0 == m {f = 1; next} f == 1 && /^```/ {f = 2; next} f == 2 && /^```$/ {exit} f == 2 {print}' "$1"; }
extrair docs/roteiro-x17-calibracao-2026-11-05.md campanha-s3-calibracao-v1.json > $M/v1.json
extrair docs/roteiro-recalibracao-2026-11-06.md rc-param.py > $M/rc-param.py
extrair docs/roteiro-avaliacao-fatorial-2026-11-06.md gerar-entradas-fatorial.py > $M/gerar.py
python3 -I $M/rc-param.py --base $M/v1.json --saida $M/rc.json --late-max 268 \
  --late-max-origem "DT-026 (P-3): maior numero de logouts confirmados por execucao no piloto de 06/11, 267, mais 1"
python3 -I $M/gerar.py --derivacao cluster/avaliacao/derivacao/calibracao-s3-derivacao.json \
  --derivacao-sha256 b183527a4c88476a1feda51bfd6e7fedb832949344d04ad59c80606b25126121 \
  --referencias-dir cluster/avaliacao/entradas --controlador-base cluster/controlador/controlador-calibracao-s3.json \
  --parametros-base $M/rc.json --saida-dir $M/entradas > /dev/null
(cd cluster/avaliacao/entradas && grep -v matriz SHA256SUMS) | (cd $M/entradas && sha256sum -c -)
```

Esperado: 5 OK e 1 OK nos manifestos; os quatro arquivos gerados com OK, iguais aos publicados.

## 11. TLC curto (opcional)

Precisa do `tla2tools.jar` da versão 1.7.4 em `~/_tools/`, pasta irmã do clone (README, nível A). Os roteiros o acham
lá sozinhos e usam o `java` do PATH.

```bash
cd ~/tcc; sha256sum ../_tools/tla2tools.jar | cut -c1-16
bash spec/test-mcsessionjoin.sh | tail -1
B45_RUNS=$HOME/repro-tlc/runs/tlc REV_DEPOIS=a2ce4c9 REV_FIFO=8f25803 bash spec/run-tlc-b45.sh '^d-inv1-tiny-I(1|2)$' | grep -E 'VIOLADA|FECHOU'
JOIN_RUNS=$HOME/repro-tlc/runs/tlc bash spec/run-tlc-join.sh '^jr-particao-r2c2r3-I1MJ-inv$' | grep -E 'VIOLADA|FECHOU'
```

Esperado: `936a262061c91469`; `falhas: 0`; `d-inv1-tiny-I1 … VIOLADA traco_de_4_estados 110 30 23` e
`d-inv1-tiny-I2 … VIOLADA traco_de_3_estados 36 10 7` (iguais a `runs/tlc/b45-inv-w1/resumo.tsv`);
`jr-particao-r2c2r3-I1MJ-inv … VIOLADA traco_de_4_estados 264 78 63 … Initial,Logout,Particionar,MesclarJoin`.

## 12. *Cluster* de três nós

```bash
cd ~/tcc
sudo podman-compose -f cluster/podman-compose-sem-caches.yml up -d
saude() { for p in 11222 11223 11224; do curl -s -m 3 --digest -u admin:infinispan \
  "http://127.0.0.1:$p/rest/v2/cache-managers/default/health" | tr -d ' \n' \
  | grep -o '"health_status":"[A-Z_]*","number_of_nodes":[0-9]*' || echo "$p:ERR"; done; }
for i in $(seq 1 60); do r=$(saude | paste -sd' '); echo "$(date +%T) $r"; \
  [ "$(echo "$r" | grep -o '"HEALTHY","number_of_nodes":3' | wc -l)" = 3 ] && break; sleep 3; done
pid() { sudo podman inspect -f '{{.State.Pid}}' "$1"; }
for n in isn1 isn2 isn3; do sudo nsenter -t "$(pid $n)" -n ip -br link | grep -v '^lo'; done
sudo podman inspect isn1 --format '{{.HostConfig.LogConfig.Type}} {{.HostConfig.LogConfig.Size}}'
```

Esperado: em menos de 2 min, as três portas com `"health_status":"HEALTHY","number_of_nodes":3`; dentro de cada
contêiner a interface `eth0@if…` (o orquestrador e os injetores supõem `eth0`); *log* `k8s-file` com teto de 512 MB.
Se o *cluster* ficar com 1 nó, o DNS entre contêineres não funciona (passo 6).

## 13. *Caches* com a regra A1 e níveis de *log*

```bash
cd ~/tcc; T1=$(mktemp -d)
cp cluster/caches/*.json $T1/ && cp cluster/caches/sessions-async-a1.json $T1/sessions-async.json
CRIA_CACHES_SENHA=infinispan bash scripts/cria-caches.sh --url http://127.0.0.1:11222 \
  --conferir http://127.0.0.1:11222,http://127.0.0.1:11223,http://127.0.0.1:11224 --dir $T1 \
  sessions counters sessions-async counters-async canario canario-async > ~/caches.tsv; echo "cria-caches rc=$?"
for p in 11222 11223 11224; do curl -s --digest -u admin:infinispan \
  "http://127.0.0.1:$p/rest/v2/caches/sessions-async?action=config" | grep -oE '"merge-policy":"[^"]+"'; done
for n in isn1 isn2 isn3; do echo "$n $(sudo podman logs $n 2>&1 | grep -c 'A1-POLITICA carregada')"; done
AJUSTA_LOG_SENHA=infinispan bash scripts/ajusta-log.sh --nos http://127.0.0.1:11222,http://127.0.0.1:11223,http://127.0.0.1:11224 > ~/loggers.tsv; echo "ajusta-log rc=$?"
```

Esperado: `cria-caches rc=0` (seis `POST` com 200 e a leitura de volta igual nos três nós); três vezes
`"merge-policy":"br.unipampa.tcc.servidor.PoliticaFusaoSessoes"`; contagem de `A1-POLITICA carregada` de pelo menos
1 em cada nó; `ajusta-log rc=0`.

## 14. O *kernel* aceita as disciplinas no contêiner

```bash
P=$(pid isn3)
sudo nsenter -t $P -n tc qdisc add dev eth0 clsact
sudo nsenter -t $P -n tc filter add dev eth0 ingress protocol ip prio 1 u32 match ip src 192.0.2.1/32 action drop
sudo nsenter -t $P -n tc filter add dev eth0 egress  protocol ip prio 1 u32 match ip dst 192.0.2.1/32 action drop
sudo nsenter -t $P -n tc qdisc del dev eth0 clsact && sudo nsenter -t $P -n tc qdisc show dev eth0
```

Esperado: os quatro comandos sem erro; no fim, só `noqueue`. O endereço `192.0.2.1` é de teste e não afeta o tráfego.

## 15. *Smoke* da F3

```bash
cd ~/tcc; export PODMAN="sudo podman"; mkdir -p ~/smoke
bash scripts/inject-jitter.sh --node isn2 --duration 20 & J=$!; sleep 5
sudo nsenter -t "$(pid isn2)" -n tc qdisc show dev eth0; wait $J; echo "rc=$?"
sudo nsenter -t "$(pid isn2)" -n tc qdisc show dev eth0
```

Esperado: durante a janela, `qdisc netem … delay 20ms 13ms`; `rc=0`; depois, sem `netem`.

## 16. *Smoke* da F2

```bash
bash scripts/inject-partition.sh --minority isn3 --duration 90 --marker ~/smoke/f2.txt; echo "rc=$?"
cat ~/smoke/f2.txt
sudo nsenter -t "$(pid isn3)" -n tc qdisc show dev eth0
for i in $(seq 1 60); do r=$(saude | paste -sd' '); echo "$(date +%T) $r"; \
  [ "$(echo "$r" | grep -o '"HEALTHY","number_of_nodes":3' | wc -l)" = 3 ] && break; sleep 3; done
```

Esperado: `rc=0`; uma linha `fault=F2 node=isn3 event=start` e uma `event=end`, cerca de 96 s depois; sem `clsact` no
fim; o *cluster* volta a 3 nós HEALTHY cerca de 46 s depois do `end` (fusão das partições).

## 17. *Smoke* da F4

```bash
bash scripts/inject-netdegrade.sh --target isn3 --severity N3 --duration 60 --marker ~/smoke/f4.txt; echo "rc=$?"
sudo nsenter -t "$(pid isn3)" -n tc qdisc show dev eth0
```

Esperado: `rc=0` (a perda medida no fio com `ping` é compatível com os 20 % configurados); no fim, sem `prio`. Com
`rc=6`, a perda observada não bateu: repetir uma vez antes de concluir.

## 18. *Smoke* da F1

```bash
bash scripts/inject-crash.sh --node isn2 --duration 60 --marker ~/smoke/f1.txt 2>&1 | tee ~/smoke/f1.log; echo "rc=${PIPESTATUS[0]}"
grep -E 'ExitCode=137|start isn2' ~/smoke/f1.log
sudo podman logs isn1 2>&1 | grep ISPN000094 | tail -2
for i in $(seq 1 60); do r=$(saude | paste -sd' '); echo "$(date +%T) $r"; \
  [ "$(echo "$r" | grep -o '"HEALTHY","number_of_nodes":3' | wc -l)" = 3 ] && break; sleep 3; done
```

Esperado: `rc=0`; o *log* com `ExitCode=137` e `start isn2`; em `isn1`, uma vista sem `isn2` cerca de 40 s depois do
`start` (detecção pelo FD_ALL3) e outra com os três depois da volta; *cluster* de novo HEALTHY com 3 nós. Depois da
volta, refaça o `ajusta-log.sh` do passo 13 se for usar o *cluster* para mais testes (o nível de *log* não sobrevive ao
reinício do nó).

## 19. Execução curta do cenário S3

```bash
cd ~/tcc; mkdir -p ~/smoke/s3
java -jar workload/target/session-workload-0.1.0-SNAPSHOT.jar --scenario S3 --replication async \
  --duration 120 --warmup-min-sec 20 --rep 1 --seed 800100 \
  --servers 127.0.0.1:11222,127.0.0.1:11223,127.0.0.1:11224 --csv-dir ~/smoke/s3 \
  --s3-users 40 --s3-think-ms 500 --s3-session-median-sec 10 --s3-logout-prob 0.9 --s3-admin-mean-sec 5 \
  2>&1 | tee ~/smoke/s3.log; echo "exit=${PIPESTATUS[0]}"
grep -E 'Warm-up ate|Eventos gravados' ~/smoke/s3.log
ls ~/smoke/s3; wc -l ~/smoke/s3/violacoes-rep-001.csv
```

Esperado: `exit=0`; as linhas `Warm-up ate +…` e `Eventos gravados em …`; em `~/smoke/s3/`,
`rep-001.csv`, `meta-csv-rep-001.json`, `violacoes-rep-001.csv`, `s3-acoes-rep-001.csv` e `s3-resumo-rep-001.json`;
sem falha injetada, o arquivo de violações só com o cabeçalho (na avaliação, a célula sem falha não teve nenhuma
violação). O usuário e a senha são os padrão do programa (`admin`, `infinispan`). O programa esvazia os *caches*
`sessions-async` e `counters-async` antes do aquecimento.

## 20. Amostrador h4

```bash
cd ~/tcc; ID=diag-$(date -u +%Y%m%dT%H%M%SZ)
bash scripts/amostrador-infra.sh iniciar --id $ID --espelho-dir ~/smoke/$ID; echo "rc=$?"
sleep 15; bash scripts/amostrador-infra.sh estado --id $ID
wc -l /run/tccdiag/$ID/amostras.txt
bash scripts/amostrador-infra.sh parar --id $ID --espelho-dir ~/smoke/$ID; echo "rc=$?"
```

Esperado: `rc=0` nos dois; o estado com as duas *units* ativas; umas 15 linhas de amostra (uma por segundo). Em KVM
com disco *virtio*, acrescente `--disco vda` ao `iniciar`.

## 21. Limpeza

```bash
cd ~/tcc
sudo podman-compose -f cluster/podman-compose-sem-caches.yml down
systemctl list-timers --all --no-legend 'tcc-heal*' | grep -c .
systemctl list-units --all --no-legend 'tcc-amostrador-*' | grep -c .
```

Esperado: os três contêineres removidos; `0` e `0`.

## Registro

Ao fim, anote para cada passo: resultado (OK ou não), tempo real e qualquer diferença. Os itens "a confirmar na VM"
do README (versão do netavark, ponto de lançamento do Ubuntu, tamanho do *swap*) saem dos passos 2, 4 e 6.
