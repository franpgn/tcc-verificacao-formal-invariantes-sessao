# Contrato `recursos/2`: coletor de recursos com threads da carga e rede por contêiner (escala, 13/11)

Produtor: `scripts/collect-resources.sh` (versão 2.0.0). Consumidores: `analysis/energia_proxy.py` (lê `recursos/1` e
`recursos/2`) e `analysis/escala.py`. O `recursos/2` é **aditivo** sobre o `recursos/1` (`docs/contrato-recursos-v1.md`,
que continua valendo para os dados da avaliação oficial): as seis colunas do `/1` ficam na mesma posição, com o mesmo
significado; entram três colunas no fim e três famílias de fonte.

## 1. CSV `recursos-rep-NNN.csv`

Cabeçalho exato:

```text
t_epoch_ns,fonte,cpu_usec_acum,mem_bytes,steal_usec_acum,estado,rx_bytes_acum,tx_bytes_acum,n_threads
```

| Fonte | `cpu_usec_acum` | `mem_bytes` | `steal_usec_acum` | `rx_bytes_acum`, `tx_bytes_acum` | `n_threads` |
|---|---|---|---|---|---|
| `cg:<contêiner>` | como no `/1` | como no `/1` | vazio | vazio | vazio |
| `pid:<rótulo>` | como no `/1` | como no `/1` | vazio | vazio | vazio |
| `thr:controle` (novo) | soma de `utime + stime` de `/proc/<pid>/task/*/stat` das threads vivas cujo `comm` começa por um dos prefixos do controlador, × 1 000 000 / CLK_TCK | vazio | vazio | vazio | threads do grupo |
| `thr:resto` (novo) | o mesmo para as demais threads vivas do processo | vazio | vazio | vazio | threads do grupo |
| `net:<contêiner>` (novo) | vazio | vazio | vazio | `rx_bytes` e `tx_bytes` da interface `--iface-rede` (padrão `eth0`) em `/proc/<pid>/net/dev` | vazio |
| `vm` | como no `/1` | como no `/1` | como no `/1` | vazio | vazio |
| `coletor` (última linha) | como no `/1` | como no `/1` | vazio | vazio | vazio |

- Ordem das linhas de uma amostra: `cg:` (ordem de `--containers`), `pid:` (ordem de `--pid`), `thr:controle`,
  `thr:resto`, `net:` (ordem de `--containers`), `vm`. Todas com o mesmo `t_epoch_ns`, numa única escrita.
- `estado`: `ok` ou `erro:<motivo>`; com erro, **todas** as colunas numéricas da linha ficam vazias (nunca 0), também
  as três novas. Motivos novos: `erro:sem-pid` (o `podman inspect` não deu o PID do contêiner e o `cgroup.procs` não
  trouxe nenhum) e, nas `thr:`, `erro:pid-ausente` e `erro:leitura` (nenhuma thread legível).
- Linha `ok` de `net:` exige `rx_bytes_acum` e `tx_bytes_acum`; linha `ok` das demais fontes exige `cpu_usec_acum`.

### Grupos de threads

Processo: o `--pid` cujo rótulo é `--threads-de` (padrão `workload`, o rótulo que o `run-campanha-s3.sh` já usa;
`--threads-de ""` desliga; rótulo sem `--pid` correspondente: nenhuma linha `thr:`). O Linux trunca o nome da thread em
15 caracteres no `comm`; os prefixos de `thr:controle` são `controlador-`, `sonda-topologi`, `sonda-defasage` e
`trilha-jsonl`, que cobrem `controlador-laco`, `controlador-atuador`, `controlador-gancho`, `controlador-guarda-ac7`,
`sonda-topologia`, `sonda-topologia-no-<i>`, `sonda-defasagem`, `sonda-defasagem-tarefa-<i>`,
`sonda-defasagem-gravador` e `trilha-jsonl-<arquivo>` (os nomes do código Java; a mesma lista de
`MedidorDeCustoJvm.PREFIXOS_CONTROLE`). As threads do cliente HTTP da REST (`HttpClient-<n>-...`) e do Netty do Hot Rod
ficam em `thr:resto`: o nome não diz se são da carga ou do controlador. Limites: a CPU de uma thread que já terminou
some dos dois grupos (continua só no `pid:`, que conta o processo inteiro), então `thr:controle + thr:resto` pode ser
menor que o `pid:` do mesmo instante; `thr:` e `pid:` são lidos em instantes ligeiramente diferentes do mesmo ciclo.

### Rede

PID de cada contêiner por `podman inspect --format '{{.State.Pid}}'`, uma vez no início (falha aqui não impede a medida
de CPU). A cada amostra, `/proc/<pid>/net/dev` desse PID, que mostra o namespace de rede do contêiner. Se o processo
sumir (nó parado e religado na F1), o coletor troca o PID pelo primeiro do `cgroup.procs` do contêiner, sem criar
processo; o contador do namespace novo recomeça do zero, e o leitor trata a queda do acumulado como reinício (soma o
valor novo, e o que o nó transmitiu entre a última amostra e a parada se perde). Com os contêineres num *pod* (WSL), o
namespace é um só e as linhas `net:` não separam os nós; o meta registra quantos namespaces distintos havia.

## 2. Meta `recursos-meta-rep-NNN.json`

As chaves do `/1`, com `"contrato": "recursos/2"` e `"versao_coletor": "2.0.0"`, mais:

- `"rede"`: `null` com `--sem-rede`; senão `{"iface", "fontes": [{"fonte": "net:<c>", "pid_inicio", "pid_fim",
  "netns"}], "netns_distintos", "trocas_de_pid"}` (`netns` = alvo de `/proc/<pid>/ns/net` no início, ou
  `desconhecido`).
- `"threads"`: `null` sem processo; senão `{"de": "pid:<rótulo>", "pid", "prefixos_controle": [...]}`.
- `"custo_coletor"`: `{"ciclos_medidos", "trabalho_ns_total", "trabalho_ns_max"}`, o tempo de relógio de cada ciclo, do
  início dele à leitura do relógio antes de dormir (o último ciclo, que encerra, não é medido). O custo de CPU do
  coletor continua na linha `coletor` do CSV (`utime + stime + cutime + cstime` do próprio processo, filhos incluídos),
  como no `/1`.

`"fontes"` continua só com `cg:` e `pid:`, como no `/1`.

## 3. Interface

```text
scripts/collect-resources.sh --saida DIR --rep N --containers "isn1 isn2 isn3"
    [--pid rotulo=PID]... [--intervalo-ms 1000] [--podman-stats-s 10]
    [--threads-de ROTULO] [--iface-rede eth0 | --sem-rede]
    [--duracao-s S | --max-amostras N] [--dry-run] [--help]
```

Códigos de saída e caminho quente sem *fork* como no `/1` (o teste R12 inspeciona `ler_threads` e `ler_rede` também).
Sem opção nova na chamada, o coletor produz o `recursos/2` completo: o `run-campanha-s3.sh` (que passa
`--pid workload=<jpid>`) não precisa mudar.

## 4. Leitores

- `analysis/energia_proxy.py`: aceita os dois cabeçalhos e os dois contratos no meta. As fontes `net:` ficam fora da CPU
  (`ler_rede` as devolve); as `thr:` entram em `cpu_s` por fonte, fora dos agregados (`vm`, `soma_cg`,
  `pid:workload`), que têm a mesma definição. Conferido: nas 90 execuções da avaliação oficial, a saída antes e depois
  da mudança é igual, campo a campo, fora o SHA-256 do próprio script (86 iguais, 4 com o mesmo erro nos dois: meta de
  recursos ausente).
- `docs/validacao-analise-oficial-2026-11-11/*.py` e `runs/b37-smoke/analise.py` são registros da análise de dados
  `recursos/1` e não leem o `/2`.
