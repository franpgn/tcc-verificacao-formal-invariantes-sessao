#!/usr/bin/env bash
#
# run-campanha-s3.sh
#
# Orquestrador das campanhas S3 do controlador: calibracao (so braco A, shadow) e avaliacao (blocos A/B, shadow x
# active), com F1 (crash silencioso), F2 (particao), F3 (jitter) e F4 (degradacao parcial). Roda dentro da VM
# tcc-f3, em tmux, contra o cluster rootful (PODMAN="sudo podman"), sob flock /var/lock/tcc-vm.lock. Uma invocacao
# executa uma fase (calibracao, nucleo, extra ou reposicoes) da matriz (scripts/campanha_s3_matriz.py).
#
# A estrutura e a do scripts/run-rebaseline.sh: pre-voo, GO por tty com texto exato, portao K1 antes de cada
# execucao, execucao.json, MANIFEST.sha256, paradas e retomada da execucao interrompida (antes da carga, o diretorio
# vira .abortada-<UTC> e o mesmo i roda de novo; depois do lancamento, RECUSADA). Alem dela:
#   - o cluster e recriado antes de cada execucao com o XML sem caches (cluster/podman-compose-sem-caches.yml), e os
#     seis caches sao criados pela REST (scripts/cria-caches.sh, com leitura de volta byte a byte em cada no). Depois,
#     o scripts/ajusta-log.sh poe pela REST os niveis de cluster/log/loggers-avaliacao.tsv (pilhas das recusas do AC-7
#     e do modo degradado fora do log), com leitura de volta. O no do F1 recebe os niveis de novo quando volta,
#     porque o nivel posto pela REST nao sobrevive ao reinicio. O compose sem caches grava o log em k8s-file com teto;
#   - camada 3 da reversao antes e depois de cada execucao: rebalancing_enabled, disponibilidade e configuracao dos
#     seis caches e niveis de log em todos os nos;
#   - stdout do programa lido por um FIFO, sem disco no caminho: ancora "Warm-up ate +" e linha de fim da carga
#     "Fim da carga: ... ac5_alvo=<host:porta|->". Com o AC-5 (parada de no pelo controlador) aplicado, o no parado
#     recebe podman start logo ao ler a linha; o programa espera a topologia completa e grava t_religamento_ns. Sem a
#     linha de fim, os nos parados sao religados e a execucao vira DESCARTADA-INFRA sem parar a fase;
#   - timeout -k K com K = T_enc no pior caso (21 s pelo contrato JSONL v1.2: AC-5 com prazo de 17 s e a P2
#     habilitada; 19 s sem ela) + encerramento_folga_s, SIGTERM antes de SIGKILL. O teto do processo conta o T_enc e
#     um periodo da convergencia (campanha_s3_conferir.py parametros);
#   - meta da trilha de decisoes: o braco B e recusado (carga parada, exit 6) se ela tiver atuador nulo, politica
#     nenhuma, sem parametros_politica ou param_sha256 diferente do --controlador (o mesmo arquivo nos dois bracos).
#     Como a trilha e gravada por uma thread com fila, a meta e relida a cada 0,2 s por ate 5 s enquanto a conferencia
#     sair com 4 (trilha ausente ou primeira linha ilegivel); se nao chegar, a carga e parada e a execucao vira
#     DESCARTADA-INFRA sem parar a fase. O exit 6 fica para a recusa (exit 5 da conferencia);
#   - P2 desligada em toda fase: o --controlador tem de ter politica.p2Habilitada = false (pre-voo) e a meta de cada
#     execucao, nos dois bracos, parametros_politica.p2_habilitada = false (senao a carga e parada, exit 6);
#   - P1 com o AC-7 (atuador de ignored-caches), trilha decisoes-controlador/1.3: com braco B na fila, o --controlador
#     tem de trazer politica.acaoP1 = "AC-7" explicito, com origem (pre-voo), e a meta de cada execucao, nos dois
#     bracos, parametros_politica.acao_p1 = "AC-7" (senao exit 6). AC-7 que termina ativo (ac7_ativa_no_fim na
#     trilha-ac5.txt) e aviso: a analise tira Delta_conv e divergencia;
#   - volta do no depois do F1 conferida pela REST, e nao pelo exit do inject-crash.sh;
#   - criterio h4 pelo scripts/campanha_s3_h4.py (sobre analysis/h4.py) depois de cada execucao, com a parada h4 e a
#     unit do amostrador conferida antes e depois;
#   - F1 por inject-crash.sh --marker, F2 por inject-partition.sh e F4 por inject-netdegrade.sh, cada uma com dead-man
#     (systemd-run, margem de 90 s, AccuracySec=1s) e marcadores start/end;
#   - F3 pelo inject-jitter.sh, com os numeros do esquema campanha-s3/2 (f3_no, f3_delay_ms, f3_jitter_ms,
#     f3_distribuicao, f3_dur_s). O injetor nao grava marcadores: o orquestrador grava "fault=F3 node=<no>
#     event=start|end t_epoch_ns=<n>" (o formato do F1/F2/F4) no lancamento e na saida dele. O dead-man vem antes do
#     netem, como no run-rebaseline.sh: systemd-run de f3_dur_s + 90 s com nsenter -t <PID> -n tc qdisc del dev eth0
#     root. O netem e conferido na raiz do no a +2 s do lancamento (sem netem, recusa). Exits que seguem: 0, 1 e 4,
#     como no rebaseline; 1 e 4 como recusa. F3 exclui F2 e F4 no no (o cleanup do inject-jitter.sh apaga a raiz que
#     houver), entao a raiz do no do F3 e conferida no disparo;
#   - injetor que sai com 1 ou 6 (F2/F4), ou com 0 (F3: o netns some com o no), porque o AC-5 parou o no da
#     falha: fica pendente e vira aviso quando a linha de fim e a trilha poem o AC-5 APLICADA nesse no e o marcador
#     start da falha esta no no (F2: tambem a linha "OK: <no> nao conecta a nenhum par" no injetor.log; F4: a linha
#     "degradacao aplicada: alvo <no>"). O execucao.json de toda falha injetada traz o fim nominal
#     (fim_nominal_desde_ancora_s = inj_inicio_offset_s + f*_dur_s) e a saida do injetor
#     (injetor_saida_desde_ancora_s), porque o F4 do braco B sai no fim do ping quando o AC-5 para o alvo;
#   - swap da VM (SwapTotal - SwapFree de /proc/meminfo) lido no portao de cada execucao, depois do K1, e gravado em
#     execucao.json (swap_usado_kb_k1). Com --swap-limite-kb N e swap >= N, o cluster e recriado uma vez pelo mesmo
#     caminho (down/up, seis caches, camada 3, K1) e a execucao roda com o mesmo i e a mesma semente. Se o swap
#     continuar >= N, a fase para com 11 sem rodar a execucao, porque swap alto depois de recriar tem outra causa e
#     nao deve contaminar dados; a retomada roda o mesmo i;
#   - trilha de decisoes sem a linha fim ou com linhas_perdidas > 0 marca trilha_incompleta no execucao.json; com
#     --exigir-trilha-completa, a execucao e DESCARTADA-INFRA (a fase segue);
#   - coletor de recursos antes da carga: o programa e lancado atras de um portao (bash que le um FIFO e faz exec do
#     programa, com o mesmo PID, dentro do timeout; a linha "comando" do execucao.json nao mostra o portao). O
#     collect-resources.sh comeca com --pid workload=<esse PID>, e a carga so e liberada depois da primeira amostra no
#     recursos-rep-001.csv (ou depois de COLETOR_PRAZO_S, com aviso). O instante da primeira amostra vai ao
#     execucao.json (coletor.primeira_amostra_ns);
#   - GO por tty: "go <fase> <AAAA-MM-DD>" no inicio e "go rede <i>" antes da primeira F2/F3/F4;
#   - progresso.json por troca atomica, recusa de retomada com o bundle alterado, arquivo PARAR entre execucoes e
#     limite de disco. O pre-voo recusa timer tcc-heal-cs-* sobrando e netem (ou outra regra) em qualquer no;
#   - uma referencia de p99 por modo de replicacao (--referencia-async, --referencia-sync), escolhida pelo modo da
#     linha da matriz e conferida no pre-voo e no --dry-run, que tambem confere o controlador e roda o --dry-run do
#     programa em cada perfil da fase.
# Opcoes de carga (as opcoes que mudam o protocolo entram no bundle):
#   - --sonda-replay acrescenta --s3-replay-probe --sweep a linha do jar (sonda de reuso da sessao depois do logout e
#     varredura final global). Desligada por padrao (sonda_replay=sim|nao no bundle);
#   - os campos s3_* opcionais do --parametros (um por opcao --s3-* do programa, menos as --s3-replay-*;
#     PARAMETROS_CARGA do campanha_s3_conferir.py) vao a linha do jar como --s3-<...> <valor>, depois de
#     --rejoin-timeout-sec e na ordem da tabela; o execucao.json traz "carga_s3" ({} sem nenhum) e o bundle uma linha
#     carga_s3:. Sem nenhum s3_*, o programa usa os proprios padroes;
#   - s3_replay_min_sec, s3_replay_max_sec e s3_replay_late_max (PARAMETROS_SONDA do conferidor) so valem com
#     --sonda-replay: o conferidor recusa o campo presente sem ela. Com ela, vao a linha do jar como os s3_* da carga
#     (--s3-replay-late-max 268 etc., antes de --s3-replay-probe --sweep), ao carga_s3 e a linha carga_s3: do bundle.
# Matriz fatorial 2x2 (campanha_s3_matriz.py gerar --modo fatorial: 14 colunas, a ultima "fusao"; com a de 13
# colunas nada muda). Os nomes sao os da analise: no execucao.json, fusao = pnn|a1, controller, bloco e t_fusao_ns;
# no manifesto-bracos.tsv, os bracos PO, PL, AO e AL do bloco 2x2 (A e B nos de 2).
#   - variante da regra de fusao por braco: o sessions-async e criado do cluster/caches/sessions-async.json
#     (fusao=pnn, PREFERRED_NON_NULL) ou do sessions-async-a1.json (fusao=a1, a classe da regra A1). Os seis JSON da
#     execucao vao para <exec>/caches/ (o cria-caches.sh le um diretorio) e a camada 3 compara com eles. O
#     counters-async fica PREFERRED_NON_NULL nos quatro bracos. O pre-voo (e o --dry-run) confere os arquivos das
#     variantes da fila (uma linha, a politica esperada) e o counters-async;
#   - confirmacao da politica no cluster: depois do K1, o ?action=config do sessions-async e do counters-async em cada
#     no e a linha "A1-POLITICA carregada" no log de cada no (>= 1 no braco a1; 0 no pnn). Se a politica nao ficou
#     (ou a criacao do sessions-async falhou no cria-caches.sh), a execucao vira DESCARTADA-INFRA sem carga e a fase
#     segue; o bloco perdido e refeito inteiro (repor). Depois de 3 falhas seguidas da politica da mesma variante (sem
#     uma execucao boa dela no meio), a fase para com 6: a falha que se repete e de infraestrutura (o JAR, a classe),
#     e nao do acaso;
#   - JAR da extensao: lido do volume do compose em /opt/infinispan/server/lib/tcc-extensao-servidor.jar, montado em
#     todos os nos ou em nenhum; com fusao=a1 na fila, obrigatorio. Montado, --extensao-sha256 e obrigatorio fora do
#     --dry-run, e o SHA-256 vai ao bundle e ao execucao.json (extensao_sha256);
#   - checagem de fusao antes da varredura: a matriz fatorial exige --sonda-replay e o fusao_teto_s do --parametros
#     (conferido pelo campanha_s3_conferir.py: so com a sonda, e inj_offset_s + f2_dur_s + fusao_teto_s <=
#     duracao_s), que vai ao programa como --sweep-merge-timeout-sec depois do --sweep. O programa grava
#     fusao-rep-001.json (sem fusao no teto, nao varre e grava varredura-rep-001.erro.txt); o orquestrador copia o
#     registro (fusao_checagem) e o instante em que a checagem viu a vista cheia (t_vista_checagem_ns, so registro);
#   - instante da fusao: t_fusao_ns e a primeira amostra da sonda de topologia do controlador
#     (observaveis-rep-001.jsonl, ~2 s, shadow e active) em ou depois do end com todos os nos na vista cheia
#     (campanha_s3_conferir.py fusao-trilha); sem fusao na trilha, o campo fica ausente. A conferencia cruzada e a
#     primeira ISPN000093 depois do end (fusao_vista, com o driver de log); a diferenca vai em fusao_trilha;
#   - quatro bracos por bloco na celula de teste e dois nas descritivas: pareamento pelo campanha_s3_conferir.py
#     pareamento (os dois formatos), bloco perdido refeito inteiro, controlador pelo braco.
# Escala (campo opcional "nos" do --parametros; ausente, N = 3, com o compose cluster/podman-compose-sem-caches.yml e
# os injetores sem --nodes):
#   - com "nos" (mesmo com N = 3), o compose e gerado por scripts/gera_compose.py --nos N (isn1..isnN, portas
#     11222..) e gravado em <saida>/cluster/ (o projeto do podman-compose continua "cluster"), com o SHA-256 no
#     execucao.json. Os injetores de F2 e F4 recebem --nodes isn1,...,isnN, tambem na cura (trap e dead-man); com
#     N = 2 o de F2 recebe ainda --permitir-metade (divisao 1|1, registrada no injetor.log). Antes do GO, nenhum
#     conteiner isnK com K > N pode existir (sobra de uma campanha maior entraria no cluster). --servers e --admin
#     padrao com N itens; saude, K1, camada 3, cria-caches.sh --conferir, ajusta-log.sh --nos e
#     collect-resources.sh --containers com os N nos;
#   - braco PD (PREFERRED_NON_NULL, controlador desligado): --controller off, sem --controller-config e
#     --controller-reference. O --controller-admin fica so com o fusao_teto_s, porque o --sweep-merge-timeout-sec do
#     programa o usa para ler a vista de cada no (com off nenhum objeto do controlador e criado). Sem controlador,
#     ficam dispensadas as conferencias que dependem dos JSONL dele: a meta, a trilha de decisoes, a linha "Fim da
#     carga:" (o programa so a escreve com controlador) e o instante da fusao pela trilha de observaveis;
#   - --blocos A-B (ou A): so as linhas da fila com bloco em A..B. A matriz e a mesma, entao a semente e o i de cada
#     linha nao mudam e uma leva nao repete a outra. Fora do bundle; recusado na fase reposicoes (que roda todas as
#     linhas pendentes). O --dry-run imprime a contagem da fila (por braco e celula);
#   - rotulo da carga: o campo de topo opcional "carga" do --parametros ("L+", "reciprocidade"; conferido pelo
#     campanha_s3_conferir.py) vai ao execucao.json como "carga", para a analise.
# Regravacao do logout (cluster/regravacao/):
#   - bracos da familia A1 na matriz de escala: AD (a1, --controller off, como o PD), AL (a1, active) e AR (a1, active
#     com --controller-regravar-logout <regravar_logout_ms> logo depois do --controller-admin). O prazo vem do campo
#     regravar_logout_ms do --parametros, obrigatorio com AR na fila (pre-voo e --dry-run);
#   - sonda de persistencia: com o campo sonda_persistencia_ms no --parametros, todo braco da fila recebe
#     --sonda-persistencia-ms <valor> no fim da linha do programa;
#   - com AR na fila, o --dry-run do programa roda tambem na linha do AR (dry-run-active-AR-<modo>.txt) e o campo
#     regravacao da meta e conferido (campanha_s3_conferir.py meta --regravacao): no AR, trilha
#     decisoes-controlador/1.5 com regravacao.habilitada = true e regravacao.retroativa_ms = regravar_logout_ms; no AL,
#     a 1.3/1.4 sem o campo. A recusa para a fase com 6, como a do braco B que nao atua. O valor lido vai ao
#     execucao.json (regravacao_meta);
#   - sem persistencia-rep-001.csv (com a sonda) ou sem regravacoes-rep-001.csv (no AR), a execucao e RECUSADA;
#     regravacoes-rep-001.csv num braco sem a regravacao e infra. So a presenca dos arquivos e conferida. O
#     execucao.json traz regravar_logout_ms (o do braco, ou null), sonda_persistencia_ms e regravacao_meta so quando a
#     campanha tem um dos dois campos. As linhas "Regravacao: ..." e "Sonda persistencia: ..." do stdout nao sao lidas;
#   - manifesto-bracos.tsv: o (celula, bloco) da familia A1 entra com os bracos que a matriz previu.
# Detector ajustado e regravacao enxuta (cluster/fd10enxuta/; so com AF ou AE na matriz, NOVA_FDENX):
#   - AF (a1, --controller off, com o FD_ALL3 do --parametros na partida dos nos) e AE (a1, active, com
#     --controller-regravar-logout <regravar_logout_ms> --controller-regravar-modo enxuta);
#   - com AF na matriz, fd_all3_timeout_ms e fd_all3_interval_ms do --parametros sao obrigatorios (e recusados sem
#     AF). Um segundo compose de N nos (gera_compose.py --prop jgroups.fd_all3.timeout=<ms> --prop
#     jgroups.fd_all3.interval=<ms>), em <saida>/cluster/ ao lado do outro, serve so a recriacao do cluster das
#     execucoes do AF. Os atributos do FD_ALL3 nao mudam em membros ja de pe, por isso vao na partida. O
#     cluster/jgroups-tcp.xml le ${jgroups.fd_all3.timeout:40000} e ${jgroups.fd_all3.interval:8000} (padroes do
#     JGroups 5.3.16);
#   - valor efetivo: depois do K1 (e da politica de fusao), as propriedades jgroups.fd_all3.* sao lidas da JVM de cada
#     no (podman exec <no> jcmd org.infinispan.server.loader.Loader VM.system_properties): no AF tem de ser as do
#     --parametros; nos outros, ausentes. Senao, a execucao vira DESCARTADA-INFRA sem carga (3 seguidas param a fase
#     com 6). Vai ao execucao.json (jgroups_fd_all3);
#   - troca de vista da particao (so registro): as ISPN000094 de cada no vao a vistas-ispn000094.txt, e o
#     campanha_s3_conferir.py vista-particao da a primeira vista com menos de N membros depois do start da falha
#     (execucao.json, vista_particao);
#   - braco AE: meta conferida com --regravacao <ms> --regravacao-modo enxuta (regravacao.modo = "enxuta"),
#     regravacoes-rep-001.csv obrigatorio como no AR e --dry-run do programa na linha do AE. O execucao.json traz
#     regravar_logout_modo (completa no AR, enxuta no AE, null nos outros) e o compose de cada execucao.
# Todo numero da campanha vem do --parametros (esquema campanha-s3/1 ou /2, cada um com a sua origem, sem padrao;
# scripts/campanha_s3_conferir.py).
#
# Uso:
#   scripts/run-campanha-s3.sh --matriz <tsv> --matriz-sha256 <hex> --fase calibracao|nucleo|extra|reposicoes
#       --parametros <json> --parametros-sha256 <hex> --controlador <json> --controlador-sha256 <hex>
#       [--referencia-async <json> --referencia-async-sha256 <hex>] [--referencia-sync <json> --referencia-sync-sha256 <hex>]
#       --saida <dir>
#       [--jar <jar> --jar-sha256 <hex> --boot-esperado <uuid> --h4-id <id>]
#       [--servers h:p,...] [--admin http://h:p,...] [--username <u>] [--password <p>] [--dry-run]
#       [--swap-limite-kb N] [--exigir-trilha-completa] [--sonda-replay] [--extensao-sha256 <hex>] [--blocos A-B]
#   (--jar, --jar-sha256, --boot-esperado e --h4-id sao obrigatorios fora do --dry-run. A referencia de cada modo de
#   replicacao presente na fase e obrigatoria: o programa recusa referencia de outro perfil.)
#   A fase "reposicoes" le <saida>/reposicoes/reposicoes.tsv, escrito antes por campanha_s3_matriz.py repor.
#   (--extensao-sha256 e obrigatorio fora do --dry-run com a matriz fatorial e o JAR da extensao montado no compose.)
#   (--servers e --admin: N itens cada, isn1..isnN nessa ordem; padrao 127.0.0.1:11222.. e http://127.0.0.1:11222..)
#
# Variaveis: PODMAN (padrao "sudo podman", exportada aos injetores), PODMAN_COMPOSE (padrao "sudo podman-compose"),
# JAVA (padrao java), CS_PASSWORD (senha, se --password nao for dado). So nos testes: CS_MODO_TESTE=1 com
# CS_SHIM_DIR (marca .cs-shim; PODMAN e PODMAN_COMPOSE tem de ser shims dele), CS_TTY_ARQUIVO (no lugar de
# /dev/tty), CS_H4_RUN (no lugar de /run/tccdiag), CS_COLETOR (no lugar de scripts/collect-resources.sh) e
# CS_INJ_PART/CS_INJ_DEGR (duble dos injetores de F2 e F4; o F1 roda o inject-crash.sh real contra os shims, e o F3 o
# inject-jitter.sh real), CS_NETEM_EFETIVA_MS (no lugar dos 2 s da conferencia do netem) e CS_LOGGERS_ARQ (no lugar
# de cluster/log/loggers-avaliacao.tsv). No modo de teste o /proc/meminfo e o arquivo meminfo de CS_SHIM_DIR.
# CS_DIR_CACHES (no lugar de cluster/caches) e CS_COMPOSE_ARQ (no lugar de cluster/podman-compose-sem-caches.yml)
# valem tambem no --dry-run.
#
# Exit codes (os do runner do rebaseline):
#   0  fase concluida ou parada por PARAR     2  uso      3  dependencia ausente     4  pre-voo recusado
#   5  GO nao dado    6  erro de infraestrutura (braco B que nao atua, cache nao criado, residuo de rede, injetor
#   com exit deterministico)    10 parada (K1, no sem volta, h4, disco, cluster que nao volta)
#   11 parada de memoria (swap >= --swap-limite-kb depois da recriacao do portao; a execucao nao roda)
# A ultima linha de <saida>/<fase>/orquestrador.log traz o exit e o motivo. Nao apaga brutos nem faz git push.
set -euo pipefail

NOME="run-campanha-s3.sh"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="${SCRIPT_DIR}/$(basename "${BASH_SOURCE[0]}")"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
CONFERIR="${SCRIPT_DIR}/campanha_s3_conferir.py"
H4S3="${SCRIPT_DIR}/campanha_s3_h4.py"
CRIA_CACHES="${SCRIPT_DIR}/cria-caches.sh"
AJUSTA_LOG="${SCRIPT_DIR}/ajusta-log.sh"
LOGGERS_ARQ="${REPO_DIR}/cluster/log/loggers-avaliacao.tsv"
INJ_CRASH="${SCRIPT_DIR}/inject-crash.sh"
INJ_PART="${SCRIPT_DIR}/inject-partition.sh"
INJ_DEGR="${SCRIPT_DIR}/inject-netdegrade.sh"
INJ_JITTER="${SCRIPT_DIR}/inject-jitter.sh"
COMPOSE_ARQ="${REPO_DIR}/cluster/podman-compose-sem-caches.yml"
GERA_COMPOSE="${SCRIPT_DIR}/gera_compose.py"              # escala: compose de N nos
DIR_CACHES="${REPO_DIR}/cluster/caches"
ARGS_ORIGINAIS=("$@")

# ------------------------------------------------------------------ constantes
readonly K1_JANELA_S=60 K1_PERIODO_S=5 K1_TIMEOUT_S=600   # portao K1, como no run-rebaseline.sh
readonly VOLTA_TIMEOUT_S=180 VOLTA_PERIODO_S=5            # volta do F1 pela REST (F1_VOLTA_TIMEOUT_S do run-rebaseline.sh)
readonly RECRIAR_TIMEOUT_S=180 RECRIAR_PERIODO_S=2        # recriacao: ate 180 s, leitura a cada 2 s
readonly ANCORA_TIMEOUT_S=120 POLL_S=0.2                  # run-rebaseline.sh (ANCORA_TIMEOUT_S, ANCORA_POLL_S)
readonly GATE_TIMEOUT_S=3600                              # run-rebaseline.sh
readonly REST_PRAZO_S=5                                   # run-rebaseline.sh (curl --max-time 5 na saude)
readonly META_PRAZO_S=5 META_PERIODO_S=0.2                # releitura da meta da trilha
readonly DEADMAN_MARGEM_S=90                              # dead-man: duracao da falha + 90 s
readonly DEADMAN_PRECISAO="AccuracySec=1s"                # o padrao do systemd e 1 min
readonly T_ENC_PIOR_S=21                                  # contrato JSONL v1.2 (AC-5 17 s; P2 habilitada; 19 s sem ela)
readonly CRIACAO_AVISO_MS=8000                            # maior criacao de cache vista: 8,0 s
readonly DISCO_FATOR_X10=15                               # disco livre >= 1,5 x volume de uma execucao
NOS="isn1 isn2 isn3"   # isn1..isnN, com N do campo nos do --parametros (ler_nos_cedo, abaixo)
readonly IFACE=eth0
readonly CACHES="sessions counters sessions-async counters-async canario canario-async"   # cluster/caches/*.json
readonly ANCORA_RE='^Warm-up ate \+([0-9]+)s; medicao a partir de \+([0-9]+)s; total ([0-9]+)s'
readonly SINAL_RE='^Fim da carga: rep=([0-9]+) t_fim_carga_ns=([0-9]+) ac5_alvo=([^ ]+)$'
readonly EXITS_F1_SEGUEM=" 0 1 4 "      # como no rebaseline: 1 e 4 sao recusa
readonly EXITS_REDE_SEGUEM=" 0 1 4 6 "  # idem, mais 6 (a falha nao se efetivou) dos injetores de rede: recusa
readonly EXITS_F3_SEGUEM=" 0 1 4 "      # INJ_EXITS_SEGUEM do run-rebaseline.sh (inject-jitter.sh); 5 e outros: exit 6
readonly NETEM_EFETIVA_APOS_S=2         # como o NETEM_EFETIVA_S do rebaseline (51 = +49 + 2); sem netem, recusa
readonly EXITS_PREVISTOS=" 0 2 3 4 5 6 10 11 130 143 "
# coletor antes da carga: prazo para a primeira amostra do collect-resources.sh (estimativa, nao medida: ele
# resolve o cgroup de cada no por um podman inspect antes da primeira amostra; 10 nos com sudo cabem com folga) e
# periodo da leitura do CSV
readonly COLETOR_PRAZO_S=20 COLETOR_PERIODO_S=0.05
readonly PORTAO_SH='IFS= read -r _ < "$0" || exit 125; exec "$@"'   # le o FIFO do portao e vira o programa (mesmo PID)
# matriz fatorial: variante da regra de fusao do sessions-async por braco
readonly FUSAO_CACHE=sessions-async                                      # so ele muda entre os bracos
readonly POLITICA_PNN=PREFERRED_NON_NULL                                 # cluster/caches/sessions-async.json
readonly POLITICA_A1=br.unipampa.tcc.servidor.PoliticaFusaoSessoes       # regra A1: sessions-async-a1.json
readonly A1_CARREGADA="A1-POLITICA carregada"                            # linha do construtor da PoliticaFusaoSessoes
readonly EXTENSAO_DESTINO=/opt/infinispan/server/lib/tcc-extensao-servidor.jar   # volume do compose
readonly LOG_FUSAO=ISPN000093                                            # vista de fusao no log
readonly FUSAO_FALHAS_PARADA=3                                           # falhas seguidas da politica que param a fase,
declare -A FUSAO_FALHAS=([pnn]=0 [a1]=0)                                 # contadas por variante, nesta invocacao
# regravacao do logout: o braco com a regravacao e os arquivos do programa na pasta da execucao
readonly BRACO_REGRAVA=AR
readonly ARQ_REGRAVACOES=regravacoes-rep-001.csv ARQ_PERSISTENCIA=persistencia-rep-001.csv
# campanha "detector ajustado + regravacao enxuta": AE = regravacao enxuta, AF = FD_ALL3 do --parametros
readonly BRACO_ENXUTA=AE BRACO_FD=AF
readonly LOG_VISTA=ISPN000094                                            # vista nova (troca de vista da particao)
readonly DETECTOR_FALHAS_PARADA=3                                        # como FUSAO_FALHAS_PARADA
braco_regrava() { [[ "$1" == "${BRACO_REGRAVA}" || "$1" == "${BRACO_ENXUTA}" ]]; }   # AR (completa) ou AE (enxuta)
modo_regrava_de() {  # modo_regrava_de <braco>: completa (AR), enxuta (AE) ou vazio
    if [[ "$1" == "${BRACO_REGRAVA}" ]]; then echo completa; elif [[ "$1" == "${BRACO_ENXUTA}" ]]; then echo enxuta; fi
    return 0
}
fusao_arquivo() { case "$1" in pnn) echo sessions-async.json ;; a1) echo sessions-async-a1.json ;; *) return 1 ;; esac; }
fusao_politica() { case "$1" in pnn) echo "${POLITICA_PNN}" ;; a1) echo "${POLITICA_A1}" ;; *) return 1 ;; esac; }

PODMAN="${PODMAN:-sudo podman}"
export PODMAN
PODMAN_COMPOSE="${PODMAN_COMPOSE:-sudo podman-compose}"
JAVA="${JAVA:-java}"
read -r -a JAVA_CMD <<< "${JAVA}"
PYTHON=python3
MEMINFO=/proc/meminfo                   # swap no portao (SwapTotal - SwapFree)
NETEM_EFETIVA_MS=$(( NETEM_EFETIVA_APOS_S * 1000 ))
COLETOR="${SCRIPT_DIR}/collect-resources.sh"
H4_RUN=/run/tccdiag
LOCK=/var/lock/tcc-vm.lock

# ------------------------------------------------------------------ opcoes
MATRIZ=""; MATRIZ_SHA=""; FASE=""; PARAMS=""; PARAMS_SHA=""; CTRL=""; CTRL_SHA=""
REF_ASYNC=""; REF_ASYNC_SHA=""; REF_SYNC=""; REF_SYNC_SHA=""
JAR=""; JAR_SHA=""; SAIDA=""; BOOT_ESPERADO=""; H4_ID=""; DRY_RUN=0
SWAP_LIMITE_KB=""; SWAP_LIMITE_DADO=0; EXIGIR_TRILHA=0; SONDA_REPLAY=0; EXTENSAO_SHA=""
SERVERS=""; ADMIN=""   # padrao com N itens (127.0.0.1:11222.., http://127.0.0.1:11222..), depois de ler o N
BLOCOS=""; BLOCO_INI=""; BLOCO_FIM=""   # escala: --blocos A-B
USERNAME="admin"; PASSWORD="${CS_PASSWORD:-}"

uso() { sed -n '2,/^set -euo pipefail$/p' "${SELF}" | sed '$d' | sed 's/^# \{0,1\}//'; }
erro_uso() { echo "Erro: $*" >&2; exit 2; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --matriz|--matriz-sha256|--fase|--parametros|--parametros-sha256|--controlador|--controlador-sha256|\
--referencia-async|--referencia-async-sha256|--referencia-sync|--referencia-sync-sha256|\
--jar|--jar-sha256|--saida|--boot-esperado|--h4-id|--servers|--admin|\
--username|--password|--swap-limite-kb|--extensao-sha256|--blocos)
            [[ $# -ge 2 ]] || erro_uso "$1 exige valor"
            case "$1" in
                --matriz) MATRIZ="$2" ;; --matriz-sha256) MATRIZ_SHA="$2" ;; --fase) FASE="$2" ;;
                --parametros) PARAMS="$2" ;; --parametros-sha256) PARAMS_SHA="$2" ;;
                --controlador) CTRL="$2" ;; --controlador-sha256) CTRL_SHA="$2" ;;
                --referencia-async) REF_ASYNC="$2" ;; --referencia-async-sha256) REF_ASYNC_SHA="$2" ;;
                --referencia-sync) REF_SYNC="$2" ;; --referencia-sync-sha256) REF_SYNC_SHA="$2" ;;
                --jar) JAR="$2" ;; --jar-sha256) JAR_SHA="$2" ;; --saida) SAIDA="$2" ;;
                --boot-esperado) BOOT_ESPERADO="$2" ;; --h4-id) H4_ID="$2" ;;
                --servers) SERVERS="$2" ;; --admin) ADMIN="$2" ;;
                --username) USERNAME="$2" ;; --password) PASSWORD="$2" ;;
                --swap-limite-kb) SWAP_LIMITE_KB="$2"; SWAP_LIMITE_DADO=1 ;;
                --extensao-sha256) EXTENSAO_SHA="$2" ;;
                --blocos) BLOCOS="$2" ;;
            esac
            shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --exigir-trilha-completa) EXIGIR_TRILHA=1; shift ;;
        --sonda-replay) SONDA_REPLAY=1; shift ;;
        --referencia|--referencia-sha256)
            erro_uso "$1 deu lugar a --referencia-async/--referencia-sync: uma referencia por modo de replicacao (B2 da V-W6)" ;;
        --help|-h) uso; exit 0 ;;
        *) erro_uso "argumento desconhecido '$1'" ;;
    esac
done

case "${FASE}" in calibracao|nucleo|extra|reposicoes) ;; *) erro_uso "--fase deve ser calibracao, nucleo, extra ou reposicoes" ;; esac
[[ -n "${MATRIZ}" && -f "${MATRIZ}" ]] || erro_uso "--matriz <tsv> existente e obrigatoria"
for par in "MATRIZ_SHA:--matriz-sha256" "PARAMS_SHA:--parametros-sha256" "CTRL_SHA:--controlador-sha256"; do
    v="${par%%:*}"; [[ "${!v}" =~ ^[0-9a-f]{64}$ ]] || erro_uso "${par#*:} deve ter 64 hexadecimais"
done
for par in "PARAMS:--parametros" "CTRL:--controlador"; do
    v="${par%%:*}"; [[ -n "${!v}" && -f "${!v}" ]] || erro_uso "${par#*:} <arquivo> existente e obrigatorio"
done
for perf in async sync; do  # cada referencia vem com o seu SHA-256; qual e obrigatoria depende da fila da fase
    f="REF_${perf^^}"; s="REF_${perf^^}_SHA"
    [[ -n "${!f}${!s}" ]] || continue
    [[ -n "${!f}" && -f "${!f}" ]] || erro_uso "--referencia-${perf} <arquivo> existente e obrigatorio com --referencia-${perf}-sha256"
    [[ "${!s}" =~ ^[0-9a-f]{64}$ ]] || erro_uso "--referencia-${perf}-sha256 deve ter 64 hexadecimais"
done
[[ -n "${REF_ASYNC}${REF_SYNC}" ]] || erro_uso "--referencia-async e/ou --referencia-sync (uma por modo de replicacao da fase) e obrigatoria"
[[ -n "${SAIDA}" ]] || erro_uso "--saida e obrigatoria"
[[ -z "${EXTENSAO_SHA}" || "${EXTENSAO_SHA}" =~ ^[0-9a-f]{64}$ ]] || erro_uso "--extensao-sha256 deve ter 64 hexadecimais"
if [[ -n "${BLOCOS}" ]]; then   # escala: levas de blocos
    [[ "${BLOCOS}" =~ ^([0-9]+)(-([0-9]+))?$ ]] || erro_uso "--blocos deve ser A-B ou A (inteiros >= 0)"
    BLOCO_INI=$(( 10#${BASH_REMATCH[1]} )); BLOCO_FIM="${BASH_REMATCH[3]:-${BASH_REMATCH[1]}}"; BLOCO_FIM=$(( 10#${BLOCO_FIM} ))
    [[ "${BLOCO_FIM}" -ge "${BLOCO_INI}" ]] || erro_uso "--blocos ${BLOCOS}: fim antes do inicio"
    [[ "${FASE}" != reposicoes ]] || erro_uso "--blocos nao vale na fase reposicoes (ela roda todas as linhas pendentes do reposicoes.tsv)"
fi
if [[ "${SWAP_LIMITE_DADO}" -eq 1 && ! "${SWAP_LIMITE_KB}" =~ ^[1-9][0-9]*$ ]]; then
    erro_uso "--swap-limite-kb deve ser inteiro > 0 (kB de swap usado no portao; o pre-registro da o valor)"
fi
# opcoes que mudam o protocolo: entram no bundle (retomada com outras e recusada) e no ambiente.md
OPCOES_PROTOCOLO="swap_limite_kb=${SWAP_LIMITE_KB:--},exigir_trilha_completa=$([[ "${EXIGIR_TRILHA}" -eq 1 ]] && echo sim || echo nao)"
OPCOES_PROTOCOLO+=",sonda_replay=$([[ "${SONDA_REPLAY}" -eq 1 ]] && echo sim || echo nao)"
if [[ "${DRY_RUN}" -eq 0 ]]; then
    [[ -n "${JAR}" ]] || erro_uso "--jar e obrigatorio fora do --dry-run"
    [[ "${JAR_SHA}" =~ ^[0-9a-f]{64}$ ]] || erro_uso "--jar-sha256 deve ter 64 hexadecimais"
    [[ "${BOOT_ESPERADO}" =~ ^[0-9a-f-]{36}$ ]] || erro_uso "--boot-esperado <boot_id da VM> e obrigatorio"
    [[ "${H4_ID}" =~ ^[a-z0-9]+-[0-9]{8}T[0-9]{6}Z$ ]] || erro_uso "--h4-id <id do amostrador-infra.sh> e obrigatorio"
    [[ -n "${PASSWORD}" ]] || erro_uso "--password (ou CS_PASSWORD) e obrigatorio fora do --dry-run"
fi
[[ "${SAIDA}" == /* ]] || SAIDA="$(pwd)/${SAIDA}"
FASE_DIR="${SAIDA}/${FASE}"

# ------------------------------------------------------------------ utilitarios (os do runner do rebaseline)
LOG_ARQ=""
agora_ms() { date +%s%3N; }
iso_ms() { date -u -d "@$(( $1 / 1000 )).$(printf '%03d' $(( $1 % 1000 )))" +%Y-%m-%dT%H:%M:%S.%3NZ; }
log() {
    local l; l="[$(iso_ms "$(agora_ms)")] ${NOME}: $*"
    echo "${l}"
    if [[ -n "${LOG_ARQ}" ]]; then echo "${l}" >> "${LOG_ARQ}"; fi
}
json_str() {
    local s="$1"
    s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/\\n}"; s="${s//$'\r'/}"; s="${s//$'\t'/\\t}"
    printf '"%s"' "${s}"
}
json_ou_null() { if [[ -n "${1:-}" ]]; then printf '%s' "$1"; else printf 'null'; fi; }
json_str_ou_null() { if [[ -n "${1:-}" ]]; then json_str "$1"; else printf 'null'; fi; }
json_lista() { local x out=""; for x in "$@"; do out+="${out:+,}$(json_str "${x}")"; done; printf '[%s]' "${out}"; }
ms_para_s() {
    local v="$1" sinal=""
    if [[ "${v}" -lt 0 ]]; then sinal="-"; v=$(( -v )); fi
    printf '%s%d.%03d' "${sinal}" $(( v / 1000 )) $(( v % 1000 ))
}
dormir() { sleep "$1" & wait $!; }
sha256() { sha256sum "$1" | cut -d' ' -f1; }
gravar_atomico() { local alvo="$1"; cat > "${alvo}.tmp" && mv -f "${alvo}.tmp" "${alvo}"; }
py() {  # python3 -I com stdout e stderr sem CR (o python do Windows dos testes escreve CRLF); mantem o exit
    local rc=0 o
    o="$(${PYTHON} -I "$@" 2>&1)" || rc=$?
    printf '%s\n' "${o//$'\r'/}"
    return "${rc}"
}

# ------------------------------------------------------------------ escala: N nos
NOS_N=3; ESCALA=0
ler_nos_cedo() {  # N do campo nos do --parametros, antes das listas; a conferencia inteira e a do ler_parametros
    local rc=0 out re=$'^nos\t([0-9]+)\t(parametros|padrao)$'
    out="$(py "${CONFERIR}" nos --arquivo "${PARAMS}")" || rc=$?
    out="${out%$'\n'}"
    [[ "${rc}" -eq 0 && "${out}" =~ ${re} ]] || return 0   # arquivo ilegivel ou nos invalido: o ler_parametros recusa
    NOS_N="${BASH_REMATCH[1]}"
    [[ "${BASH_REMATCH[2]}" != parametros ]] || ESCALA=1
}
ler_nos_cedo
NOS=""; for ((k = 1; k <= NOS_N; k++)); do NOS+="${NOS:+ }isn${k}"; done
NOS_CSV="${NOS// /,}"
if [[ -z "${SERVERS}" ]]; then for ((k = 1; k <= NOS_N; k++)); do SERVERS+="${SERVERS:+,}127.0.0.1:$(( 11221 + k ))"; done; fi
if [[ -z "${ADMIN}" ]]; then for ((k = 1; k <= NOS_N; k++)); do ADMIN+="${ADMIN:+,}http://127.0.0.1:$(( 11221 + k ))"; done; fi
IFS=',' read -r -a SRV <<< "${SERVERS}"
IFS=',' read -r -a ADM <<< "${ADMIN}"
if [[ "${NOS_N}" -eq 3 ]]; then
    [[ "${#SRV[@]}" -eq 3 && "${#ADM[@]}" -eq 3 ]] || erro_uso "--servers e --admin com 3 itens cada (isn1, isn2, isn3, nessa ordem)"
else
    [[ "${#SRV[@]}" -eq "${NOS_N}" && "${#ADM[@]}" -eq "${NOS_N}" ]] || erro_uso "--servers e --admin com ${NOS_N} itens cada (isn1..isn${NOS_N}, nessa ordem; nos = ${NOS_N} no --parametros)"
fi
for k in "${!ADM[@]}"; do ADM[$k]="${ADM[$k]%/}"; [[ "${ADM[$k]}" == http://* ]] || ADM[$k]="http://${ADM[$k]}"; done
ADM_LISTA="$(IFS=,; printf '%s' "${ADM[*]}")"   # as N URLs normalizadas, na ordem (com N = 3, ADM[0],ADM[1],ADM[2])
# injetores de rede: --nodes com os N nos so na escala (sem o campo nos, sem --nodes); 1|1 so com N = 2
INJ_NOS=(); PART_METADE=()
if [[ "${ESCALA}" -eq 1 ]]; then INJ_NOS=(--nodes "${NOS_CSV}"); fi
if [[ "${ESCALA}" -eq 1 && "${NOS_N}" -eq 2 ]]; then PART_METADE=(--permitir-metade); fi
INJ_NOS_TXT="${INJ_NOS[*]:+ ${INJ_NOS[*]}}"; PART_METADE_TXT="${PART_METADE[*]:+ ${PART_METADE[*]}}"

# ------------------------------------------------------------------ modo de teste (como o do runner do rebaseline)
if [[ "${CS_MODO_TESTE:-}" == 1 ]]; then
    [[ -n "${CS_SHIM_DIR:-}" && -f "${CS_SHIM_DIR}/.cs-shim" ]] \
        || { echo "Erro: CS_MODO_TESTE=1 exige CS_SHIM_DIR com a marca .cs-shim" >&2; exit 4; }
    [[ -z "${CS_LOGGERS_ARQ:-}" ]] || LOGGERS_ARQ="${CS_LOGGERS_ARQ}"   # tambem no --dry-run
    if [[ "${DRY_RUN}" -eq 0 ]]; then
        for palavra in ${PODMAN} ${PODMAN_COMPOSE}; do
            cam="$(command -v "${palavra}" 2>/dev/null)" || cam=""
            [[ "${cam}" == "${CS_SHIM_DIR}"/* ]] \
                || { echo "Erro: CS_MODO_TESTE=1 com '${palavra}' fora dos shims (${cam})" >&2; exit 4; }
        done
        [[ -n "${CS_TTY_ARQUIVO:-}" ]] || { echo "Erro: CS_MODO_TESTE=1 exige CS_TTY_ARQUIVO" >&2; exit 4; }
        [[ -n "${CS_H4_RUN:-}" && -f "${CS_H4_RUN}/.cs-shim" ]] || { echo "Erro: CS_H4_RUN sem a marca .cs-shim" >&2; exit 4; }
        H4_RUN="${CS_H4_RUN}"
        [[ -n "${CS_COLETOR:-}" ]] && COLETOR="${CS_COLETOR}"
        [[ -n "${CS_INJ_PART:-}" ]] && INJ_PART="${CS_INJ_PART}"
        [[ -n "${CS_INJ_DEGR:-}" ]] && INJ_DEGR="${CS_INJ_DEGR}"
        if [[ -n "${CS_NETEM_EFETIVA_MS:-}" ]]; then
            [[ "${CS_NETEM_EFETIVA_MS}" =~ ^[1-9][0-9]*$ ]] || { echo "Erro: CS_NETEM_EFETIVA_MS invalido" >&2; exit 4; }
            NETEM_EFETIVA_MS="${CS_NETEM_EFETIVA_MS}"
        fi
        MEMINFO="${CS_SHIM_DIR}/meminfo"
        LOCK="${CS_SHIM_DIR}/tcc-vm.lock"
    fi
    # os JSON dos caches (com o sessions-async-a1.json) e o compose com o JAR da extensao, tambem no --dry-run
    if [[ -n "${CS_DIR_CACHES:-}" ]]; then DIR_CACHES="${CS_DIR_CACHES}"; fi
    if [[ -n "${CS_COMPOSE_ARQ:-}" ]]; then COMPOSE_ARQ="${CS_COMPOSE_ARQ}"; fi
elif [[ -n "${CS_TTY_ARQUIVO:-}${CS_H4_RUN:-}${CS_COLETOR:-}${CS_INJ_PART:-}${CS_INJ_DEGR:-}${CS_NETEM_EFETIVA_MS:-}${CS_DIR_CACHES:-}${CS_COMPOSE_ARQ:-}" ]]; then
    echo "Erro: CS_TTY_ARQUIVO, CS_H4_RUN, CS_COLETOR, CS_INJ_PART, CS_INJ_DEGR, CS_NETEM_EFETIVA_MS, CS_DIR_CACHES e CS_COMPOSE_ARQ so valem com CS_MODO_TESTE=1" >&2; exit 4
fi

# ------------------------------------------------------------------ escala: compose de N nos
COMPOSE_MODELO="${COMPOSE_ARQ}"; COMPOSE_SHA=""; COMPOSE_TMP=""
if [[ "${ESCALA}" -eq 1 ]]; then
    # gerado num temporario (o conteudo nao depende do lugar: as origens dos volumes sao absolutas); fora do --dry-run,
    # vai para <saida>/cluster/ depois do flock (instalar_compose). O modelo e o compose da avaliacao oficial
    COMPOSE_TMP="$(mktemp -d)"
    rc_g=0; out_g="$(py "${GERA_COMPOSE}" --nos "${NOS_N}" --modelo "${COMPOSE_MODELO}" \
        --saida "${COMPOSE_TMP}/podman-compose-escala-n${NOS_N}.yml")" || rc_g=$?
    if [[ "${rc_g}" -ne 0 ]]; then
        rm -rf "${COMPOSE_TMP}"
        echo "Erro: gera_compose.py --nos ${NOS_N} recusou o modelo ${COMPOSE_MODELO} (exit ${rc_g}): ${out_g//$'\n'/; }" >&2; exit 4
    fi
    COMPOSE_ARQ="${COMPOSE_TMP}/podman-compose-escala-n${NOS_N}.yml"; COMPOSE_SHA="$(sha256 "${COMPOSE_ARQ}")"
fi
instalar_compose() {  # escala: o compose gerado em <saida>/cluster/ (projeto "cluster", como o da avaliacao oficial)
    local alvo
    [[ "${ESCALA}" -eq 1 ]] || return 0
    alvo="${SAIDA}/cluster/${COMPOSE_ARQ##*/}"
    mkdir -p "${SAIDA}/cluster"
    if [[ -f "${alvo}" ]]; then
        [[ "$(sha256 "${alvo}")" == "${COMPOSE_SHA}" ]] || { echo "Erro: ${alvo} difere do compose gerado agora (modelo, gera_compose.py ou nos mudaram); retomada recusada" >&2; exit 4; }
    else
        cp "${COMPOSE_ARQ}" "${alvo}"
    fi
    rm -rf "${COMPOSE_TMP}"; COMPOSE_TMP=""; COMPOSE_ARQ="${alvo}"
    # o compose do braco AF, ao lado do outro (mesmo projeto "cluster")
    [[ -n "${COMPOSE_FD_ARQ}" ]] || return 0
    alvo="${SAIDA}/cluster/${COMPOSE_FD_ARQ##*/}"
    if [[ -f "${alvo}" ]]; then
        [[ "$(sha256 "${alvo}")" == "${COMPOSE_FD_SHA}" ]] || { echo "Erro: ${alvo} difere do compose do braco AF gerado agora (fd_all3_* do --parametros, modelo, gera_compose.py ou nos mudaram); retomada recusada" >&2; exit 4; }
    else
        cp "${COMPOSE_FD_ARQ}" "${alvo}"
    fi
    rm -rf "${COMPOSE_FD_TMP}"; COMPOSE_FD_TMP=""; COMPOSE_FD_ARQ="${alvo}"
}
# bracos AF e AE na matriz (campanha "detector ajustado + regravacao enxuta"); sem eles, nada muda
MATRIZ_TEM_AF=0; MATRIZ_TEM_AE=0; NOVA_FDENX=0
if awk -F'\t' -v b="${BRACO_FD}" 'NR > 1 && $10 == b {f = 1} END {exit !f}' "${MATRIZ}"; then MATRIZ_TEM_AF=1; fi
if awk -F'\t' -v b="${BRACO_ENXUTA}" 'NR > 1 && $10 == b {f = 1} END {exit !f}' "${MATRIZ}"; then MATRIZ_TEM_AE=1; fi
[[ "${MATRIZ_TEM_AF}" -eq 0 && "${MATRIZ_TEM_AE}" -eq 0 ]] || NOVA_FDENX=1
COMPOSE_FD_ARQ=""; COMPOSE_FD_SHA=""; COMPOSE_FD_TMP=""; FD_PROPS_TXT=""
gerar_compose_fd() {  # o compose do braco AF (N nos, com os -D do FD_ALL3), depois do ler_parametros
    local rc_g=0 out_g
    if [[ -n "${P[fd_all3_timeout_ms]:-}" && "${MATRIZ_TEM_AF}" -eq 0 ]]; then
        echo "Erro: fd_all3_timeout_ms e fd_all3_interval_ms no --parametros sem o braco AF na matriz (o numero nao valeria em nenhuma execucao)" >&2; exit 4
    fi
    [[ "${MATRIZ_TEM_AF}" -eq 1 ]] || return 0
    [[ "${ESCALA}" -eq 1 ]] || { echo "Erro: o braco AF exige o compose gerado (campo nos no --parametros, matriz de escala)" >&2; exit 4; }
    [[ -n "${P[fd_all3_timeout_ms]:-}" ]] || { echo "Erro: a matriz tem o braco AF e o --parametros nao traz fd_all3_timeout_ms e fd_all3_interval_ms (o FD_ALL3 do braco, com origem)" >&2; exit 4; }
    FD_PROPS_TXT="-Djgroups.fd_all3.timeout=${P[fd_all3_timeout_ms]} -Djgroups.fd_all3.interval=${P[fd_all3_interval_ms]}"
    COMPOSE_FD_TMP="$(mktemp -d)"
    out_g="$(py "${GERA_COMPOSE}" --nos "${NOS_N}" --modelo "${COMPOSE_MODELO}" \
        --saida "${COMPOSE_FD_TMP}/podman-compose-escala-n${NOS_N}-fd.yml" \
        --prop "jgroups.fd_all3.timeout=${P[fd_all3_timeout_ms]}" --prop "jgroups.fd_all3.interval=${P[fd_all3_interval_ms]}")" || rc_g=$?
    if [[ "${rc_g}" -ne 0 ]]; then
        rm -rf "${COMPOSE_FD_TMP}"
        echo "Erro: gera_compose.py --prop do braco AF recusou (exit ${rc_g}): ${out_g//$'\n'/; }" >&2; exit 4
    fi
    COMPOSE_FD_ARQ="${COMPOSE_FD_TMP}/podman-compose-escala-n${NOS_N}-fd.yml"; COMPOSE_FD_SHA="$(sha256 "${COMPOSE_FD_ARQ}")"
}

# ------------------------------------------------------------------ parametros da campanha
declare -A P
CARGA_S3=()          # carga S3 parametrizada: "--s3-<...>" "<valor>" dos s3_* do --parametros, na ordem do conferidor
CARGA_S3_JSON="{}"   # os mesmos, para o execucao.json
CARGA_ROTULO=""      # campo de topo "carga" do --parametros ("L+", "reciprocidade"), para a analise
ler_parametros() {
    local rc=0 out="" k v j=""
    # o teto do processo cobre tambem o T_enc, que e constante daqui
    # os s3_replay_* so passam no conferidor com a sonda ligada (sem ela, campo presente e recusa)
    out="$(py "${CONFERIR}" parametros --arquivo "${PARAMS}" --t-enc-pior-s "${T_ENC_PIOR_S}" \
        $([[ "${SONDA_REPLAY}" -eq 1 ]] && echo --sonda-replay))" || rc=$?
    if [[ "${rc}" -ne 0 ]]; then echo "Erro: parametros da campanha recusados: ${out}" >&2; exit 4; fi
    CARGA_S3=()
    while IFS=$'\t' read -r k v; do
        [[ -n "${k}" ]] || continue
        if [[ "${k}" == carga ]]; then CARGA_ROTULO="${v}"; continue; fi   # rotulo, nao numero: fora do P
        P[${k}]="${v}"
        # o conferidor so deixa passar s3_* das tabelas (carga e, com --sonda-replay, sonda), com valor conferido
        if [[ "${k}" == s3_* ]]; then CARGA_S3+=("--${k//_/-}" "${v}"); j+="${j:+, }\"${k}\": ${v}"; fi
    done <<< "${out}"
    CARGA_S3_JSON="{${j}}"
    # escala: o nos conferido tem de ser o lido cedo (o das listas, do compose e dos injetores)
    if [[ "${P[nos]:-3}" != "${NOS_N}" || ( "${ESCALA}" -eq 1 && -z "${P[nos]:-}" ) ]]; then
        echo "Erro: nos do --parametros (${P[nos]:-ausente}) difere do lido antes das listas (${NOS_N})" >&2; exit 4
    fi
}
carga_s3_txt() { if [[ ${#CARGA_S3[@]} -eq 0 ]]; then printf -- '-'; else printf '%s' "${CARGA_S3[*]}"; fi; }

# ------------------------------------------------------------------ matriz e plano
COLS="i fase rodada posicao celula modo falha papel bloco braco controlador seed repoe"
COLS_FATORIAL="${COLS} fusao"   # matriz fatorial (campanha_s3_matriz.py --modo fatorial)
FILA=()
ler_fila() {  # ler_fila <tsv> <fase|"">: linhas "i celula modo falha papel bloco braco controlador seed fusao"
    local l
    # sem a coluna fusao (13 colunas), a regra atual (pnn)
    # com --blocos A-B, so as linhas com bloco em A..B
    while IFS= read -r l; do FILA+=("${l}"); done < <(awk -F'\t' -v f="$2" -v bi="${BLOCO_INI}" -v bf="${BLOCO_FIM}" \
        'NR == 1 {k = ($14 == "fusao") ? 14 : 0; next} (f == "" || $2 == f) && (bi == "" || ($9 != "-" && $9 + 0 >= bi + 0 && $9 + 0 <= bf + 0)) {print $1, $5, $6, $7, $8, $9, $10, $11, $12, (k ? $k : "pnn")}' "$1")
}
conferir_cabecalho() {
    local cab; cab="$(head -1 "$1" | tr '\t' ' ' | tr -d '\r')"
    [[ "${cab}" == "${COLS}" || "${cab}" == "${COLS_FATORIAL}" ]] \
        || { echo "Erro: cabecalho de $1 nao e o de campanha_s3_matriz.py ('${cab}')" >&2; exit 4; }
}
dir_exec() { printf '%s/exec-%04d-%s-%s' "${SAIDA}" "$1" "$2" "$3"; }
conferir_pareamento() {  # bloco A/B ou PO/PL/AO/AL: campanha_s3_conferir.py pareamento
    local out rc=0
    out="$(py "${CONFERIR}" pareamento --matriz "$1")" || rc=$?
    if [[ "${rc}" -ne 0 ]]; then
        echo "Erro: pareamento quebrado em $1 (plano 5.2: um A e um B por bloco; DT-027: PO, PL, AO e AL no bloco fatorial; mesma celula e mesma semente): ${out//$'\n'/; }" >&2
        exit 4
    fi
}
tirar_nul() {  # o podman machine ssh do Git Bash grava o known_hosts num arquivo NUL no diretorio corrente: nao e bruto
    local x
    for x in "$@"; do
        if [[ -f "${x}/NUL" ]]; then rm -f "${x}/NUL"; log "AVISO: arquivo NUL (artefato do podman machine ssh) removido de ${x}"; fi
    done
}

ref_de() {  # ref_de <modo>: a referencia de p99 do perfil (o programa recusa a de outro perfil)
    case "$1" in sync) printf '%s' "${REF_SYNC}" ;; async) printf '%s' "${REF_ASYNC}" ;; *) printf '' ;; esac
}
ref_sha_de() { case "$1" in sync) printf '%s' "${REF_SYNC_SHA}" ;; async) printf '%s' "${REF_ASYNC_SHA}" ;; *) printf '' ;; esac; }

K_ENC=0
montar_cmd() {  # montar_cmd <modo> <seed> <csv-dir> <controlador> <marcadores> [<braco>] -> CMD e CMD_MASC
    K_ENC=$(( T_ENC_PIOR_S + P[encerramento_folga_s] ))
    CMD=(timeout -k "${K_ENC}s" "${P[exec_teto_s]}s" "${JAVA_CMD[@]}" -jar "${JAR:-<jar>}"
         --scenario S3 --replication "$1" --reset-state on --duration "${P[duracao_s]}"
         --warmup-min-sec "${P[warmup_min_s]}" --rep 1 --seed "$2" --servers "${SERVERS}"
         --username "${USERNAME}" --password "${PASSWORD}" --csv-dir "$3" --rest-url "${ADM[0]}"
         --marker "$5" --w-recovery-sec "${P[w_recovery_s]}" --convergence
         --convergence-timeout-sec "${P[convergencia_teto_s]}" --convergence-period-sec "${P[convergencia_periodo_s]}")
    if [[ "$4" == off ]]; then
        # braco sem controlador (PD, AD, AF): sem --controller-config nem --controller-reference; o
        # --controller-admin so com o fusao_teto_s (o --sweep-merge-timeout-sec le a vista de cada no por ele)
        CMD+=(--controller off)
        [[ -z "${P[fusao_teto_s]:-}" ]] || CMD+=(--controller-admin "${ADMIN}")
    else
        CMD+=(--controller "$4" --controller-config "${CTRL}" --controller-reference "$(ref_de "$1")"
              --controller-admin "${ADMIN}")
        # regravacao do logout: so no braco AR, logo depois das opcoes do controlador
        [[ "${6:-}" != "${BRACO_REGRAVA}" ]] || CMD+=(--controller-regravar-logout "${P[regravar_logout_ms]}")
        # braco AE: a regravacao enxuta, no mesmo lugar
        [[ "${6:-}" != "${BRACO_ENXUTA}" ]] \
            || CMD+=(--controller-regravar-logout "${P[regravar_logout_ms]}" --controller-regravar-modo enxuta)
    fi
    CMD+=(--hotrod-timeout-ms "${P[hotrod_timeout_ms]}" --rejoin-timeout-sec "${P[religamento_prazo_s]}")
    # carga S3 parametrizada: so os s3_* presentes no --parametros
    [[ ${#CARGA_S3[@]} -eq 0 ]] || CMD+=("${CARGA_S3[@]}")
    # sonda de replay e varredura final, so com --sonda-replay
    [[ "${SONDA_REPLAY}" -eq 0 ]] || CMD+=(--s3-replay-probe --sweep)
    # checagem de fusao antes da varredura (o conferidor so aceita fusao_teto_s com a sonda)
    [[ -z "${P[fusao_teto_s]:-}" ]] || CMD+=(--sweep-merge-timeout-sec "${P[fusao_teto_s]}")
    # regravacao do logout: a sonda de persistencia em todos os bracos, com o campo no --parametros
    [[ -z "${P[sonda_persistencia_ms]:-}" ]] || CMD+=(--sonda-persistencia-ms "${P[sonda_persistencia_ms]}")
    CMD_MASC=("${CMD[@]}")
    local k
    for k in "${!CMD_MASC[@]}"; do
        if [[ "${CMD_MASC[$k]}" == "--password" ]]; then CMD_MASC[$((k + 1))]="***"; fi
    done
}

descrever_falha() {  # descrever_falha <falha>
    case "$1" in
        F1) echo "F1: inject-crash.sh --node ${P[f1_no]} --duration ${P[f1_dur_s]} --marker a +${P[inj_offset_s]} s da ancora; volta pela REST em ate ${VOLTA_TIMEOUT_S} s" ;;
        F2) echo "F2: inject-partition.sh --minority ${P[f2_no]} --duration ${P[f2_dur_s]} --marker${INJ_NOS_TXT}${PART_METADE_TXT} a +${P[inj_offset_s]} s da ancora; dead-man $(( P[f2_dur_s] + DEADMAN_MARGEM_S )) s" ;;
        F4) echo "F4: inject-netdegrade.sh --target ${P[f4_no]} --severity ${P[f4_severidade]} --direction ${P[f4_direcao]} --duration ${P[f4_dur_s]} --marker${INJ_NOS_TXT} a +${P[inj_offset_s]} s da ancora; dead-man $(( P[f4_dur_s] + DEADMAN_MARGEM_S )) s" ;;
        F3) echo "F3: inject-jitter.sh --node ${P[f3_no]} --iface ${IFACE} --delay ${P[f3_delay_ms]}ms --jitter ${P[f3_jitter_ms]}ms --distribution ${P[f3_distribuicao]} --duration ${P[f3_dur_s]} a +${P[inj_offset_s]} s da ancora; marcadores pelo orquestrador; netem conferido a +${NETEM_EFETIVA_APOS_S} s do disparo; dead-man $(( P[f3_dur_s] + DEADMAN_MARGEM_S )) s" ;;
        *) echo "sem falha" ;;
    esac
}

imprimir_plano() {
    local t0 k=0 l i cel modo falha papel bloco braco ctl seed fusao por_exec
    t0="$(agora_ms)"
    # pior caso por execucao: recriacao + portao K1 + teto do processo (estimativa de calendario, nao limiar); com o
    # --swap-limite-kb, mais uma recriacao e um K1
    por_exec=$(( RECRIAR_TIMEOUT_S + K1_JANELA_S + P[exec_teto_s] ))
    [[ -z "${SWAP_LIMITE_KB}" ]] || por_exec=$(( por_exec + RECRIAR_TIMEOUT_S + K1_JANELA_S ))
    for l in "${FILA[@]}"; do
        read -r i cel modo falha papel bloco braco ctl seed fusao <<< "${l}"
        montar_cmd "${modo}" "${seed}" "$(dir_exec "${i}" "${cel}" "${braco}")/.scratch" "${ctl}" \
            "$(dir_exec "${i}" "${cel}" "${braco}")/marcadores.txt" "${braco}"
        echo "PLANO i=${i} celula=${cel} papel=${papel} bloco=${bloco} braco=${braco} controller=${ctl}$([[ "${FATORIAL}" -eq 0 ]] || echo " fusao=${fusao}")$(plano_extra "${braco}") seed=${seed} inicio_ate=$(iso_ms $(( t0 + k * por_exec * 1000 ))) $(descrever_falha "${falha}")"
        echo "      ${CMD_MASC[*]}"
        k=$((k + 1))
    done
    imprimir_contagem
    echo "PLANO execucoes=${#FILA[@]} encerramento: SIGTERM no teto (${P[exec_teto_s]} s) e SIGKILL ${K_ENC} s depois (T_enc pior caso ${T_ENC_PIOR_S} s + folga ${P[encerramento_folga_s]} s) fim_no_pior_caso=$(iso_ms $(( t0 + k * por_exec * 1000 )))"
}

plano_extra() {  # plano_extra <braco>: regravacao (AR; AE com o modo) e detector (AF) na linha PLANO
    case "$1" in
        "${BRACO_REGRAVA}") echo " regravacao=${P[regravar_logout_ms]}ms" ;;
        "${BRACO_ENXUTA}") echo " regravacao=${P[regravar_logout_ms]}ms modo=enxuta" ;;
        "${BRACO_FD}") echo " detector=FD_ALL3:${P[fd_all3_timeout_ms]:-?}/${P[fd_all3_interval_ms]:-?}ms" ;;
    esac
}

imprimir_contagem() {  # contagem da fila (por braco, por celula, blocos), no --dry-run e no plano
    local l _i c _m _f _p b br _ct _s _fu por_br="" por_cel="" bls="" x
    declare -A NB=() NC=() VB=()
    for l in "${FILA[@]}"; do
        read -r _i c _m _f _p b br _ct _s _fu <<< "${l}"
        NB[${br}]=$(( ${NB[${br}]:-0} + 1 )); NC[${c}]=$(( ${NC[${c}]:-0} + 1 )); VB[${b}]=1
    done
    for x in A B PD PO PL AD AO AL AR AF AE; do [[ -z "${NB[${x}]:-}" ]] || por_br+="${por_br:+ }${x}=${NB[${x}]}"; done
    for x in $(printf '%s\n' "${!NC[@]}" | LC_ALL=C sort); do por_cel+="${por_cel:+ }${x}=${NC[${x}]}"; done
    bls="$(printf '%s\n' "${!VB[@]}" | LC_ALL=C sort -n | paste -sd, -)"
    echo "CONTAGEM execucoes=${#FILA[@]} nos=${NOS_N} blocos=${bls:--}${BLOCOS:+ (--blocos ${BLOCOS})} por_braco: ${por_br:--} por_celula: ${por_cel:--}"
}

TEM_B=0; TEM_REDE=0; TEM_F3=0; TEM_PD=0; TEM_AR=0; TEM_AE=0; TEM_AF=0; PERFIS=" "; FUSOES=" "; OFF_BRACOS=" "
marcar_fila() {  # TEM_B (algum braco active: B, PL, AL, AR ou AE), TEM_PD (braco com controlador off: PD, AD ou AF),
    # TEM_AR (braco AR), TEM_AE (regravacao enxuta), TEM_AF (detector do --parametros), OFF_BRACOS (os desligados da
    # fila), TEM_REDE (alguma F2/F3/F4), TEM_F3, PERFIS e FUSOES da fila
    local l _i _c m f _p _b _br ct _s fu
    TEM_B=0; TEM_REDE=0; TEM_F3=0; TEM_PD=0; TEM_AR=0; TEM_AE=0; TEM_AF=0; PERFIS=" "; FUSOES=" "; OFF_BRACOS=" "
    for l in "${FILA[@]}"; do
        read -r _i _c m f _p _b _br ct _s fu <<< "${l}"
        [[ "${ct}" == active ]] && TEM_B=1
        [[ "${ct}" == off ]] && TEM_PD=1
        [[ "${ct}" != off || "${OFF_BRACOS}" == *" ${_br} "* ]] || OFF_BRACOS+="${_br} "
        [[ "${_br}" == "${BRACO_REGRAVA}" ]] && TEM_AR=1
        [[ "${_br}" == "${BRACO_ENXUTA}" ]] && TEM_AE=1
        [[ "${_br}" == "${BRACO_FD}" ]] && TEM_AF=1
        [[ "${FUSOES}" == *" ${fu} "* ]] || FUSOES+="${fu} "
        [[ "${f}" == F2 || "${f}" == F3 || "${f}" == F4 ]] && TEM_REDE=1
        [[ "${f}" == F3 ]] && TEM_F3=1
        [[ "${PERFIS}" == *" ${m} "* ]] || PERFIS+="${m} "
    done
    return 0
}
conferir_esquema_f3() {  # F3 na fila exige os numeros do F3 (esquema campanha-s3/2)
    [[ "${TEM_F3}" -eq 0 || -n "${P[f3_no]:-}" ]] && return 0
    echo "Erro: a fila tem F3 e o --parametros nao e campanha-s3/2 (faltam f3_no, f3_delay_ms, f3_jitter_ms, f3_distribuicao e f3_dur_s; W-6c, B-40 secao 4.3)" >&2
    exit 4
}
conferir_referencias() {  # a referencia de cada perfil da fila existe, tem o SHA-256 dado e e daquele perfil
    local perf f s rc out
    for perf in ${PERFIS}; do
        case "${perf}" in sync|async) ;; *) echo "Erro: modo '${perf}' na fila (esperado sync ou async)" >&2; exit 4 ;; esac
    done
    for perf in async sync; do
        f="REF_${perf^^}"; s="REF_${perf^^}_SHA"
        if [[ -z "${!f}" ]]; then
            [[ "${PERFIS}" != *" ${perf} "* ]] || { echo "Erro: a fase tem celula ${perf^^} e falta --referencia-${perf} (B2 da V-W6: o programa recusa referencia de outro perfil)" >&2; exit 4; }
            continue
        fi
        [[ "$(sha256 "${!f}")" == "${!s}" ]] || { echo "Erro: SHA-256 de ${!f} difere do registrado" >&2; exit 4; }
        rc=0; out="$(py "${CONFERIR}" referencia --arquivo "${!f}" --perfil "${perf}")" || rc=$?
        [[ "${rc}" -eq 0 ]] || { echo "Erro: --referencia-${perf} recusada: ${out}" >&2; exit 4; }
    done
}
LOGGERS_INFO=""
conferir_loggers() {  # o arquivo das categorias de log reduzidas na origem e valido (sem rede)
    local rc=0 out=""
    out="$(bash "${AJUSTA_LOG}" --validar --arquivo "${LOGGERS_ARQ}" 2>&1)" || rc=$?
    [[ "${rc}" -eq 0 ]] || { echo "Erro: arquivo de loggers recusado (${LOGGERS_ARQ}): ${out}" >&2; exit 4; }
    LOGGERS_INFO="$(tr '\t' '=' <<< "${out}" | paste -sd' ')"
}
REG_INFO=""
conferir_regravacao() {  # AR ou AE na fila exige o regravar_logout_ms do --parametros
    if [[ ( "${TEM_AR}" -eq 1 || "${TEM_AE}" -eq 1 ) && -z "${P[regravar_logout_ms]:-}" ]]; then
        echo "Erro: a fila tem o braco $([[ "${TEM_AR}" -eq 1 ]] && echo AR || echo AE) e o --parametros nao traz regravar_logout_ms (o prazo do --controller-regravar-logout, com origem; regravacao do logout)" >&2
        exit 4
    fi
    REG_INFO=""
    [[ "${TEM_AR}" -eq 0 ]] || REG_INFO="braco AR com --controller-regravar-logout ${P[regravar_logout_ms]} (os outros bracos sem a opcao; campo regravacao da meta conferido)"
    [[ "${TEM_AE}" -eq 0 ]] || REG_INFO+="${REG_INFO:+; }braco AE com --controller-regravar-logout ${P[regravar_logout_ms]} --controller-regravar-modo enxuta (regravacao enxuta; regravacao.modo da meta conferido)"
    [[ -z "${P[sonda_persistencia_ms]:-}" ]] || REG_INFO+="${REG_INFO:+; }--sonda-persistencia-ms ${P[sonda_persistencia_ms]} em todos os bracos (${ARQ_PERSISTENCIA} obrigatorio)"
    return 0
}
CTRL_INFO=""
conferir_controlador() {  # politica obrigatoria com braco B; p2Habilitada = false e tetoLagMs = hotrod_timeout_ms
    # com braco B (avaliacao), acaoP1 = AC-7 explicito no arquivo, com origem
    local rc=0 out=""
    out="$(py "${CONFERIR}" controlador --arquivo "${CTRL}" --hotrod-timeout-ms "${P[hotrod_timeout_ms]}" \
        --exigir-p2-desabilitada $([[ "${TEM_B}" -eq 1 ]] && echo --exigir-politica --exigir-acao-p1 AC-7))" || rc=$?
    [[ "${rc}" -eq 0 ]] || { echo "Erro: --controlador recusado: ${out}" >&2; exit 4; }
    CTRL_INFO="${out}"
}

# ------------------------------------------------------------------ matriz fatorial, regra de fusao e extensao
FATORIAL=0
[[ "$(head -1 "${MATRIZ}" | tr '\t' ' ' | tr -d '\r')" != "${COLS_FATORIAL}" ]] || FATORIAL=1
EXT_MONTAGENS=0; EXT_FONTES=" "; EXTENSAO_JAR=""; EXT_INFO="nao montado no compose"; EXT_SHA_LIDO=""
ler_extensao() {  # volumes do compose em ${EXTENSAO_DESTINO}: quantos e de onde (relativo ao diretorio do compose)
    local l src
    while IFS= read -r l || [[ -n "${l}" ]]; do
        l="${l%$'\r'}"
        # o compose gerado da escala grava o item entre aspas duplas e com a origem absoluta
        [[ "${l}" =~ ^[[:space:]]*-[[:space:]]*\"?([^[:space:]\"]+):${EXTENSAO_DESTINO}(:ro)?\"?[[:space:]]*$ ]] || continue
        src="${BASH_REMATCH[1]}"; EXT_MONTAGENS=$(( EXT_MONTAGENS + 1 ))
        [[ "${EXT_FONTES}" == *" ${src} "* ]] || EXT_FONTES+="${src} "
    done < "${COMPOSE_ARQ}"
    src="${EXT_FONTES# }"; src="${src% }"
    if [[ "${EXT_MONTAGENS}" -gt 0 && "${src}" != *" "* ]]; then
        if [[ "${src}" == /* || "${src}" =~ ^[A-Za-z]:/ ]]; then EXTENSAO_JAR="${src}"; else EXTENSAO_JAR="$(realpath -m "$(dirname "${COMPOSE_ARQ}")/${src}")"; fi
    fi
}
if [[ "${FATORIAL}" -eq 1 ]]; then
    ler_extensao
    if [[ "${DRY_RUN}" -eq 0 && "${EXT_MONTAGENS}" -gt 0 && -z "${EXTENSAO_SHA}" ]]; then
        erro_uso "--extensao-sha256 <hex> e obrigatorio fora do --dry-run com a matriz fatorial e o JAR da extensao montado no compose (DT-027 secao 5, item 2)"
    fi
fi
FUSAO_INFO=""
conferir_fusao_arquivos() {  # matriz fatorial: sonda, fusao_teto_s, JSON de cada variante da fila, counters-async
    local v f pol
    [[ "${FATORIAL}" -eq 1 ]] || return 0
    if [[ "${SONDA_REPLAY}" -ne 1 ]]; then
        echo "Erro: a matriz fatorial (DT-027) roda com a sonda de replay e a varredura (--sonda-replay; instrumentos da DT-026 secao 2.1)" >&2; exit 4
    fi
    if [[ -z "${P[fusao_teto_s]:-}" ]]; then
        echo "Erro: a matriz fatorial (DT-027 secao 5, item 3) exige fusao_teto_s no --parametros (teto da espera pela fusao antes da varredura, contado do end, com origem)" >&2; exit 4
    fi
    FUSAO_INFO=""
    for v in pnn a1; do
        [[ "${FUSOES}" == *" ${v} "* ]] || continue
        f="${DIR_CACHES}/$(fusao_arquivo "${v}")"; pol="$(fusao_politica "${v}")"
        [[ -f "${f}" ]] || { echo "Erro: a fila tem fusao=${v} e ${f##*/} nao existe em ${DIR_CACHES} (DT-027 secao 5, item 1)" >&2; exit 4; }
        [[ "$(tr -d '\r' < "${f}" | grep -c .)" -eq 1 ]] || { echo "Erro: ${f##*/} deve ter uma linha so (JSON compacto, como no cria-caches.sh)" >&2; exit 4; }
        [[ "$(grep -o '"merge-policy":"[^"]*"' "${f}")" == "\"merge-policy\":\"${pol}\"" ]] \
            || { echo "Erro: ${f##*/} sem \"merge-policy\":\"${pol}\" (fusao=${v}; DT-027 secao 1)" >&2; exit 4; }
        FUSAO_INFO+="${FUSAO_INFO:+ }${v}=${f##*/} ${pol} $(sha256 "${f}" | cut -c1-12)"
    done
    f="${DIR_CACHES}/counters-async.json"
    [[ "$(grep -o '"merge-policy":"[^"]*"' "${f}" 2>/dev/null)" == "\"merge-policy\":\"${POLITICA_PNN}\"" ]] \
        || { echo "Erro: counters-async.json sem \"merge-policy\":\"${POLITICA_PNN}\" (fica a regra atual nos quatro bracos; DT-027 secao 5, item 1; TD-020 da A1)" >&2; exit 4; }
}
conferir_extensao() {  # o JAR da extensao nos N nos ou em nenhum; obrigatorio com fusao=a1
    [[ "${FATORIAL}" -eq 1 ]] || return 0
    if [[ "${EXT_MONTAGENS}" -eq 0 ]]; then
        [[ -z "${EXTENSAO_SHA}" ]] || { echo "Erro: --extensao-sha256 dado, mas o compose (${COMPOSE_ARQ}) nao monta o JAR da extensao em ${EXTENSAO_DESTINO}" >&2; exit 4; }
        if [[ "${FUSOES}" == *" a1 "* ]]; then
            echo "Erro: a fila tem fusao=a1 e o compose (${COMPOSE_ARQ}) nao monta o JAR da extensao em ${EXTENSAO_DESTINO} nos ${NOS_N} nos (DT-027 secao 5, item 2)" >&2; exit 4
        fi
        EXT_INFO="nao montado no compose"; return 0
    fi
    if [[ "${EXT_MONTAGENS}" -ne "${NOS_N}" || -z "${EXTENSAO_JAR}" ]]; then
        echo "Erro: o JAR da extensao montado em ${EXT_MONTAGENS} servico(s) do compose, de:${EXT_FONTES% } (esperado os ${NOS_N} nos, da mesma fonte; DT-027 secao 5, item 2)" >&2; exit 4
    fi
    [[ -f "${EXTENSAO_JAR}" ]] || { echo "Erro: JAR da extensao ${EXTENSAO_JAR} ausente (mvn -f extensao-servidor/pom.xml package; o git archive nao leva target/)" >&2; exit 4; }
    EXT_SHA_LIDO="$(sha256 "${EXTENSAO_JAR}")"
    if [[ -n "${EXTENSAO_SHA}" ]]; then
        [[ "${EXT_SHA_LIDO}" == "${EXTENSAO_SHA}" ]] || { echo "Erro: SHA-256 do JAR da extensao ${EXTENSAO_JAR} (${EXT_SHA_LIDO}) difere do --extensao-sha256" >&2; exit 4; }
        EXT_INFO="${EXTENSAO_JAR} montado nos ${NOS_N} nos (SHA-256 confere)"
    else
        EXT_INFO="${EXTENSAO_JAR} montado nos ${NOS_N} nos (SHA-256 ${EXT_SHA_LIDO}; sem --extensao-sha256 no --dry-run)"
    fi
}

ARQ_FILA="${MATRIZ}"
[[ "${FASE}" != reposicoes ]] || ARQ_FILA="${SAIDA}/reposicoes/reposicoes.tsv"

# ------------------------------------------------------------------ dry-run
if [[ "${DRY_RUN}" -eq 1 ]]; then
    for par in "MATRIZ:MATRIZ_SHA" "PARAMS:PARAMS_SHA" "CTRL:CTRL_SHA"; do
        a="${par%%:*}"; s="${par#*:}"
        [[ "$(sha256 "${!a}")" == "${!s}" ]] || { echo "Erro: SHA-256 de ${!a} difere do registrado" >&2; exit 4; }
    done
    if [[ -n "${JAR}" && -n "${JAR_SHA}" && "$(sha256 "${JAR}")" != "${JAR_SHA}" ]]; then
        echo "Erro: SHA-256 do jar difere do registrado" >&2; exit 4
    fi
    conferir_cabecalho "${MATRIZ}"
    ler_parametros
    gerar_compose_fd   # o compose do braco AF (so com AF na matriz)
    PASSWORD="***"
    if [[ "${FASE}" == reposicoes ]]; then
        [[ -f "${ARQ_FILA}" ]] && ler_fila "${ARQ_FILA}" ""
    else
        ler_fila "${MATRIZ}" "${FASE}"
    fi
    [[ ! -f "${ARQ_FILA}" ]] || conferir_pareamento "${ARQ_FILA}"
    # a mesma conferencia do pre-voo, para o dry-run do pre-registro pegar o erro sem VM
    marcar_fila
    conferir_esquema_f3
    conferir_controlador
    conferir_referencias
    conferir_fusao_arquivos
    conferir_extensao
    conferir_loggers
    conferir_regravacao
    echo "DRY-RUN fase=${FASE} matriz=${MATRIZ} (SHA-256 confere) parametros=${PARAMS} ($(grep -c . <<< "$(printf '%s\n' "${!P[@]}")") numeros, todos com origem) controlador=${CTRL}"
    echo "DRY-RUN controlador conferido: $(tr '\t\n' '= ' <<< "${CTRL_INFO}" | sed 's/ *$//')"
    echo "DRY-RUN perfis da fase:${PERFIS% } (referencia de cada um conferida)"
    echo "DRY-RUN loggers: ${LOGGERS_INFO} (P-64: postos pela REST nos tres nos depois dos caches)"
    if [[ "${ESCALA}" -eq 1 ]]; then
        echo "DRY-RUN escala: nos=${NOS_N} (${NOS}); compose gerado por gera_compose.py de ${COMPOSE_MODELO}, SHA-256 ${COMPOSE_SHA} (fora do --dry-run: ${SAIDA}/cluster/${COMPOSE_ARQ##*/}); injetores de rede com${INJ_NOS_TXT}${PART_METADE_TXT}"
    fi
    for b in ${OFF_BRACOS}; do   # PD (escala) e AD (regravacao do logout): controlador desligado
        echo "DRY-RUN braco ${b}: --controller off, sem --controller-config e --controller-reference$([[ -n "${P[fusao_teto_s]:-}" ]] && echo "; --controller-admin so pelo --sweep-merge-timeout-sec (Cli.java:551)"); meta, trilha, linha de fim e instante da fusao pela trilha dispensados"
    done
    [[ -z "${REG_INFO}" ]] || echo "DRY-RUN regravacao do logout: ${REG_INFO}"
    [[ -z "${COMPOSE_FD_ARQ}" ]] || echo "DRY-RUN braco AF: --controller off e os nos com ${FD_PROPS_TXT} na partida (compose do braco gerado por gera_compose.py --prop, SHA-256 ${COMPOSE_FD_SHA}; fora do --dry-run: ${SAIDA}/cluster/${COMPOSE_FD_ARQ##*/}); nos outros bracos, o padrao do jgroups-tcp.xml (40000/8000)"
    [[ "${NOVA_FDENX}" -eq 0 ]] || echo "DRY-RUN campanha nova: jgroups.fd_all3.* lidos da JVM de cada no antes da carga (jcmd); ISPN000094 de cada no e troca de vista da particao no execucao.json"
    echo "DRY-RUN opcoes: ${OPCOES_PROTOCOLO//,/ }"
    if [[ ${#CARGA_S3[@]} -eq 0 ]]; then
        echo "DRY-RUN carga S3: padrao do programa (nenhum s3_* no --parametros)"
    else
        echo "DRY-RUN carga S3: $(carga_s3_txt) (tipo e faixa conferidos)${CARGA_ROTULO:+; rotulo da carga: ${CARGA_ROTULO}}"
    fi
    if [[ "${FATORIAL}" -eq 1 ]]; then
        echo "DRY-RUN fusao: ${FUSAO_INFO} (politica de cada arquivo conferida; counters-async ${POLITICA_PNN})"
        echo "DRY-RUN fusao antes da varredura: fusao_teto_s=${P[fusao_teto_s]} s contados do end (--sweep-merge-timeout-sec)"
        echo "DRY-RUN extensao: ${EXT_INFO}"
    fi
    imprimir_plano
    [[ -z "${COMPOSE_TMP}" ]] || rm -rf "${COMPOSE_TMP}"
    [[ -z "${COMPOSE_FD_TMP}" ]] || rm -rf "${COMPOSE_FD_TMP}"
    echo "DRY-RUN: nada executado (sem java, podman, sudo, tty)"
    exit 0
fi

# ------------------------------------------------------------------ pre-voo 1: flock (reexecuta-se)
if [[ -z "${CS_SOB_FLOCK:-}" ]]; then
    command -v flock > /dev/null 2>&1 || { echo "Erro: 'flock' nao encontrado" >&2; exit 3; }
    export CS_SOB_FLOCK=1
    [[ -z "${COMPOSE_TMP}" ]] || rm -rf "${COMPOSE_TMP}"   # o processo sob o flock gera de novo (mesmo conteudo)
    exec flock -n -F -E 4 "${LOCK}" bash "${SELF}" "${ARGS_ORIGINAIS[@]}"
fi

# ------------------------------------------------------------------ pre-voo 2: hashes, dependencias, boot, parametros
for par in "MATRIZ:MATRIZ_SHA" "PARAMS:PARAMS_SHA" "CTRL:CTRL_SHA" "JAR:JAR_SHA"; do
    a="${par%%:*}"; s="${par#*:}"
    [[ -f "${!a}" ]] || { echo "Erro: '${!a}' ausente" >&2; exit 4; }
    [[ "$(sha256 "${!a}")" == "${!s}" ]] || { echo "Erro: SHA-256 de ${!a} difere do registrado" >&2; exit 4; }
done
for dep in "${JAVA_CMD[0]}" "${PYTHON}" curl sudo nsenter tc systemd-run systemctl flock sha256sum awk timeout mkfifo df; do
    command -v "${dep}" > /dev/null 2>&1 || { echo "Erro: dependencia '${dep}' ausente" >&2; exit 3; }
done
for dep in ${PODMAN} ${PODMAN_COMPOSE}; do command -v "${dep}" > /dev/null 2>&1 || { echo "Erro: '${dep}' ausente" >&2; exit 3; }; done
rc_sudo=0; sudo -n true > /dev/null 2>&1 || rc_sudo=$?
[[ "${rc_sudo}" -eq 0 ]] || { echo "Erro: 'sudo -n true' falhou (sudo sem senha e obrigatorio)" >&2; exit 3; }
NSENTER_BIN="$(command -v nsenter)"; TC_BIN="$(command -v tc)"
# um dead-man de outra invocacao ainda armado quer dizer rede possivelmente suja e um --heal agendado no
# meio da proxima carga; recusa antes de gastar uma execucao (a pos-checagem so o via depois da primeira)
rc_t=0; resto_t="$(systemctl list-timers --all --no-legend 'tcc-heal-cs-*' 2>&1)" || rc_t=$?
if [[ "${rc_t}" -ne 0 || -n "${resto_t//[[:space:]]/}" ]]; then
    echo "Erro: timer(s) de dead-man tcc-heal-cs-* de uma invocacao anterior (systemctl rc=${rc_t}): ${resto_t//$'\n'/; }; confira a rede dos tres nos e desarme-os antes" >&2
    exit 4
fi
ler_boot() { cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r\n'; }
if [[ "${CS_MODO_TESTE:-}" == 1 ]]; then ler_boot() { cat "${CS_SHIM_DIR}/boot_id" | tr -d '\r\n'; }; fi
BOOT="$(ler_boot)"
[[ "${BOOT}" == "${BOOT_ESPERADO}" ]] || { echo "Erro: boot_id da VM (${BOOT}) difere de --boot-esperado (${BOOT_ESPERADO})" >&2; exit 4; }
ler_swap_kb() {  # swap usado (SwapTotal - SwapFree, kB) de /proc/meminfo; exit 1 se ilegivel
    awk '/^SwapTotal:/ {t = $2; a = 1} /^SwapFree:/ {f = $2; b = 1}
         END {if (a && b && t ~ /^[0-9]+$/ && f ~ /^[0-9]+$/) print t - f; else exit 1}' "${MEMINFO}" 2> /dev/null
}
SWAP_PRE=""; SWAP_PRE="$(ler_swap_kb)" || SWAP_PRE=""
if [[ -n "${SWAP_LIMITE_KB}" && -z "${SWAP_PRE}" ]]; then
    echo "Erro: ${MEMINFO} sem SwapTotal/SwapFree legiveis, e o --swap-limite-kb exige o swap no portao (W-6c)" >&2; exit 4
fi
conferir_cabecalho "${MATRIZ}"
ler_parametros
gerar_compose_fd   # o compose do braco AF (so com AF na matriz)

# ------------------------------------------------------------------ fila da fase
mkdir -p "${SAIDA}" "${FASE_DIR}"
instalar_compose
if [[ -f "${SAIDA}/matriz.tsv" ]]; then
    [[ "$(sha256 "${SAIDA}/matriz.tsv")" == "${MATRIZ_SHA}" ]] || { echo "Erro: ${SAIDA}/matriz.tsv difere da matriz dada" >&2; exit 4; }
else
    cp "${MATRIZ}" "${SAIDA}/matriz.tsv"
fi
if [[ "${FASE}" == reposicoes ]]; then
    [[ -f "${ARQ_FILA}" ]] || { echo "Erro: ${ARQ_FILA} ausente (rode antes campanha_s3_matriz.py repor)" >&2; exit 4; }
    conferir_cabecalho "${ARQ_FILA}"
    ler_fila "${ARQ_FILA}" ""
else
    ler_fila "${MATRIZ}" "${FASE}"
fi
[[ "${#FILA[@]}" -gt 0 ]] || { echo "Erro: nenhuma execucao da fase ${FASE} em ${ARQ_FILA}" >&2; exit 4; }
conferir_pareamento "${ARQ_FILA}"
marcar_fila
conferir_esquema_f3
conferir_referencias
conferir_fusao_arquivos
conferir_extensao
conferir_loggers
conferir_regravacao

# ------------------------------------------------------------------ pre-voo 3: controlador, h4, bundle
conferir_controlador
H4_UNIT="tcc-amostrador-${H4_ID}"
H4_AMOSTRAS="${H4_RUN}/${H4_ID}/amostras.txt"
h4_unit_ativa() { systemctl is-active --quiet "${H4_UNIT}"; }
h4_unit_ativa || { echo "Erro: unit ${H4_UNIT} inativa (inicie o amostrador-infra.sh antes; C3 secao 2)" >&2; exit 4; }
[[ -s "${H4_AMOSTRAS}" ]] || { echo "Erro: ${H4_AMOSTRAS} ausente ou vazio" >&2; exit 4; }

podman_campo() { ${PODMAN} inspect -f "$1" "$2" 2>/dev/null; }
pid_de() {
    local p="" rc=0
    p="$(podman_campo '{{.State.Pid}}' "$1")" || rc=$?
    [[ "${rc}" -eq 0 && "${p}" =~ ^[0-9]+$ && "${p}" != 0 ]] || return 1
    echo "${p}"
}
RESIDUO=""
residuo_rede() {  # 0 (verdade) se algum netns tem netem, clsact ou o prio do inject-netdegrade; ou iptables alem das politicas
    local no p out rc
    RESIDUO=""
    for no in ${NOS}; do
        p="$(pid_de "${no}")" || continue
        rc=0; out="$(sudo "${NSENTER_BIN}" -t "${p}" -n "${TC_BIN}" qdisc show dev "${IFACE}" 2>&1)" || rc=$?
        if [[ "${rc}" -ne 0 || "${out}" == *netem* || "${out}" == *clsact* || "${out}" == *"prio 1:"* ]]; then
            RESIDUO+="${RESIDUO:+,}${no}:tc"
        fi
        if command -v iptables > /dev/null 2>&1; then
            rc=0; out="$(sudo "${NSENTER_BIN}" -t "${p}" -n iptables -S 2>&1)" || rc=$?
            if [[ "${rc}" -eq 0 ]] && grep -qv '^-P ' <<< "${out}"; then RESIDUO+="${RESIDUO:+,}${no}:iptables"; fi
        fi
    done
    [[ -n "${RESIDUO}" ]]
}
# nenhum no de pe com netem na raiz (F3 de uma invocacao morta) nem outra regra de rede, antes do GO
if residuo_rede; then
    echo "Erro: resto de rede nos nos de pe antes da fase (${RESIDUO}): netem na raiz, clsact, prio do inject-netdegrade ou iptables; confira os tres nos e os timers tcc-heal-cs-* (W-6c)" >&2
    exit 4
fi
# escala: conteiner isnK com K > N (sobra de uma campanha maior) entraria no cluster pelo TCPPING dele, e o
# down do compose de N nos nao o remove
if [[ "${ESCALA}" -eq 1 ]]; then
    rc_ps=0; sobra_ps="$(${PODMAN} ps -a --format '{{.Names}}' 2>&1)" || rc_ps=$?
    [[ "${rc_ps}" -eq 0 ]] || { echo "Erro: ${PODMAN} ps -a saiu com ${rc_ps} (conferencia dos conteineres isnK com K > ${NOS_N})" >&2; exit 4; }
    sobra_ps="$(tr -d '\r' <<< "${sobra_ps}" | awk -v n="${NOS_N}" '/^isn[0-9]+$/ && substr($0, 4) + 0 > n + 0' | paste -sd, -)"
    if [[ -n "${sobra_ps}" ]]; then
        echo "Erro: conteiner(es) ${sobra_ps} de uma campanha com mais nos (nos = ${NOS_N} aqui): entrariam no cluster; remova-os antes (podman-compose -f <compose daquela campanha> down)" >&2
        exit 4
    fi
fi

bundle_lista() {  # SHA-256 de tudo o que a fase usa; a retomada recusa se mudar
    local f refs=()
    [[ -z "${REF_ASYNC}" ]] || refs+=("${REF_ASYNC}")
    [[ -z "${REF_SYNC}" ]] || refs+=("${REF_SYNC}")
    for f in "${SELF}" "${CONFERIR}" "${H4S3}" "${SCRIPT_DIR}/campanha_s3_matriz.py" "${REPO_DIR}/analysis/h4.py" \
             "${CRIA_CACHES}" "${INJ_CRASH}" "${INJ_PART}" "${INJ_DEGR}" "${INJ_JITTER}" "${COLETOR}" "${COMPOSE_ARQ}" \
             "${AJUSTA_LOG}" "${LOGGERS_ARQ}" \
             "${REPO_DIR}/cluster/infinispan-sem-caches.xml" "${REPO_DIR}/cluster/jgroups-tcp.xml" \
             "${DIR_CACHES}"/*.json "${JAR}" "${MATRIZ}" "${PARAMS}" "${CTRL}" "${refs[@]}" \
             $([[ "${FATORIAL}" -eq 1 && -n "${EXT_SHA_LIDO}" ]] && printf '%s' "${EXTENSAO_JAR}") \
             $([[ "${ESCALA}" -eq 1 ]] && printf '%s %s' "${GERA_COMPOSE}" "${COMPOSE_MODELO}") \
             $([[ -n "${COMPOSE_FD_ARQ}" ]] && printf '%s' "${COMPOSE_FD_ARQ}"); do
        printf '%s  %s\n' "$(sha256 "${f}")" "${f##*/}"
    done
    # as opcoes que mudam o protocolo (swap no portao, trilha completa, sonda) tambem
    printf '%s  opcoes:%s\n' "$(printf '%s' "${OPCOES_PROTOCOLO}" | sha256sum | cut -d' ' -f1)" "${OPCOES_PROTOCOLO}"
    # carga S3 parametrizada: as opcoes --s3-* da linha do jar ("-" sem nenhuma; o --parametros ja esta acima)
    printf '%s  carga_s3:%s\n' "$(carga_s3_txt | sha256sum | cut -d' ' -f1)" "$(carga_s3_txt)"
}
BUNDLE_LISTA="$(bundle_lista)"
BUNDLE_SHA="$(printf '%s\n' "${BUNDLE_LISTA}" | sha256sum | cut -d' ' -f1)"
PROGRESSO="${FASE_DIR}/progresso.json"
if [[ -f "${PROGRESSO}" ]]; then
    ant="$(sed -n 's/.*"bundle_sha256": *"\([0-9a-f]*\)".*/\1/p' "${PROGRESSO}" | head -1)"
    [[ "${ant}" == "${BUNDLE_SHA}" ]] || { echo "Erro: bundle mudou desde a ultima execucao da fase (${ant} -> ${BUNDLE_SHA}); retomada recusada" >&2; exit 4; }
fi
printf '%s\n' "${BUNDLE_LISTA}" > "${FASE_DIR}/bundle.sha256"

# ------------------------------------------------------------------ pre-voo 4: o programa aceita as duas linhas de comando
# em cada perfil (modo de replicacao) da fila, com a referencia daquele perfil
for modo in ${PERFIS}; do
    for ctl in shadow active off; do
        [[ "${ctl}" == shadow || ( "${ctl}" == active && "${TEM_B}" -eq 1 ) || ( "${ctl}" == off && "${TEM_PD}" -eq 1 ) ]] || continue
        mkdir -p "${FASE_DIR}/.dry-run"
        montar_cmd "${modo}" 1 "${FASE_DIR}/.dry-run" "${ctl}" "${FASE_DIR}/.dry-run/marcadores.txt"
        rc=0; "${CMD[@]:4}" --dry-run > "${FASE_DIR}/dry-run-${ctl}-${modo}.txt" 2>&1 || rc=$?
        [[ "${rc}" -eq 0 ]] || { echo "Erro: o programa recusou a linha de comando ${ctl} ${modo} (--dry-run exit ${rc}): $(tail -3 "${FASE_DIR}/dry-run-${ctl}-${modo}.txt")" >&2; exit 4; }
    done
    # regravacao do logout: a linha do AR (active com --controller-regravar-logout)
    if [[ "${TEM_AR}" -eq 1 ]]; then
        montar_cmd "${modo}" 1 "${FASE_DIR}/.dry-run" active "${FASE_DIR}/.dry-run/marcadores.txt" "${BRACO_REGRAVA}"
        rc=0; "${CMD[@]:4}" --dry-run > "${FASE_DIR}/dry-run-active-${BRACO_REGRAVA}-${modo}.txt" 2>&1 || rc=$?
        [[ "${rc}" -eq 0 ]] || { echo "Erro: o programa recusou a linha de comando do braco ${BRACO_REGRAVA} ${modo} (--dry-run exit ${rc}): $(tail -3 "${FASE_DIR}/dry-run-active-${BRACO_REGRAVA}-${modo}.txt")" >&2; exit 4; }
    fi
    # a linha do AE (active com a regravacao enxuta)
    if [[ "${TEM_AE}" -eq 1 ]]; then
        montar_cmd "${modo}" 1 "${FASE_DIR}/.dry-run" active "${FASE_DIR}/.dry-run/marcadores.txt" "${BRACO_ENXUTA}"
        rc=0; "${CMD[@]:4}" --dry-run > "${FASE_DIR}/dry-run-active-${BRACO_ENXUTA}-${modo}.txt" 2>&1 || rc=$?
        [[ "${rc}" -eq 0 ]] || { echo "Erro: o programa recusou a linha de comando do braco ${BRACO_ENXUTA} ${modo} (--dry-run exit ${rc}): $(tail -3 "${FASE_DIR}/dry-run-active-${BRACO_ENXUTA}-${modo}.txt")" >&2; exit 4; }
    fi
done

# ------------------------------------------------------------------ estado e encerramento
WPID=""; LPID=""; INJ_PID=""; COL_PID=""; EV_FD=""; GATE_FD=""; F1_ATIVA=0; REDE_ATIVA=""; DEADMAN_UNIT=""
E_DIR=""; F3_MARCA=""; PID_ALVO=""; NETEM_ESTADO=""; NETEM_AMOSTRA_MS=0
MOTIVO=""; FASE_CRIADA=1
LOG_ARQ="${FASE_DIR}/orquestrador.log"

finalizar() { MOTIVO="$2"; exit "$1"; }

parar_carga() {  # SIGTERM ao timeout (que repassa ao java e arma o SIGKILL K s depois); espera ate K + 2 s
    local k
    [[ -n "${WPID}" ]] || return 0
    E_PAROU=1
    if kill -0 "${WPID}" 2>/dev/null; then
        kill -TERM "${WPID}" 2>/dev/null || true
        for ((k = 0; k < (K_ENC + 2) * 5; k++)); do kill -0 "${WPID}" 2>/dev/null || break; sleep 0.2; done
        if kill -0 "${WPID}" 2>/dev/null; then
            log "AVISO: carga ainda viva ${K_ENC} s depois do SIGTERM; SIGKILL"
            kill -KILL "${WPID}" 2>/dev/null || true
        fi
    fi
}

curar_rede() {  # curar_rede: --heal do injetor ativo e confere; 0 se nao sobra regra
    local rc=0
    case "${REDE_ATIVA}" in
        F2) bash "${INJ_PART}" --heal --minority "${P[f2_no]}" "${INJ_NOS[@]}" "${PART_METADE[@]}" > /dev/null 2>&1 || rc=$? ;;
        F4) bash "${INJ_DEGR}" --heal "${INJ_NOS[@]}" > /dev/null 2>&1 || rc=$? ;;
        F3) local p  # o inject-jitter.sh nao tem --heal: remove a raiz do no do F3, como o remover_netem do runner
            p="$(pid_de "${P[f3_no]}")" || p=""
            [[ -z "${p}" ]] || sudo "${NSENTER_BIN}" -t "${p}" -n "${TC_BIN}" qdisc del dev "${IFACE}" root > /dev/null 2>&1 || rc=$? ;;
        *) return 0 ;;
    esac
    residuo_rede && return 1
    return 0
}

desarmar_deadman() {
    local rc=0 resto=""
    [[ -n "${DEADMAN_UNIT}" ]] || return 0
    sudo systemctl stop "${DEADMAN_UNIT}.timer" > /dev/null 2>&1 || rc=$?
    rc=0; resto="$(systemctl list-timers --all --no-legend 'tcc-heal-cs-*' 2>&1)" || rc=$?
    if [[ "${rc}" -eq 0 && -z "${resto//[[:space:]]/}" ]]; then DEADMAN_UNIT=""; return 0; fi
    log "timers tcc-heal-cs-* restantes (rc=${rc}): ${resto}"
    return 1
}

limpar() {
    local rc=$?
    trap - EXIT INT TERM
    if [[ -n "${INJ_PID}" ]] && kill -0 "${INJ_PID}" 2>/dev/null; then
        # o inject-jitter.sh dorme em primeiro plano e so trata o TERM depois do sleep: o filho vai antes (matar do runner)
        if [[ "${REDE_ATIVA}" == F3 ]] && command -v pkill > /dev/null 2>&1; then pkill -TERM -P "${INJ_PID}" 2>/dev/null || true; fi
        kill -TERM "${INJ_PID}" 2>/dev/null || true; wait "${INJ_PID}" 2>/dev/null || true
    fi
    if [[ -n "${REDE_ATIVA}" ]]; then
        if curar_rede; then
            log "trap: ${REDE_ATIVA} curada; desarmando o dead-man ${DEADMAN_UNIT}"
            desarmar_deadman || log "trap: AVISO: dead-man nao confirmou o desarme"
        else
            log "trap: AVISO: regra de rede continua; dead-man ${DEADMAN_UNIT} MANTIDO armado"
        fi
    fi
    if [[ "${F3_MARCA}" == start ]]; then marcar_f3 "${E_DIR}" end; fi
    if [[ "${F1_ATIVA}" -eq 1 ]]; then
        local r2=0
        log "trap: F1 em curso; ${PODMAN} start ${P[f1_no]}"
        ${PODMAN} start "${P[f1_no]}" > /dev/null 2>&1 || r2=$?
        [[ "${r2}" -eq 0 ]] || log "trap: AVISO: podman start ${P[f1_no]} saiu com ${r2}"
    fi
    parar_carga
    if [[ -n "${GATE_FD}" ]]; then exec {GATE_FD}>&- 2>/dev/null || true; GATE_FD=""; fi
    if [[ -n "${COL_PID}" ]]; then kill -TERM "${COL_PID}" 2>/dev/null || true; wait "${COL_PID}" 2>/dev/null || true; fi
    if [[ -n "${LPID}" ]]; then kill -TERM "${LPID}" 2>/dev/null || true; fi
    if [[ "${EXITS_PREVISTOS}" != *" ${rc} "* ]]; then
        MOTIVO="infra: erro inesperado do orquestrador (exit ${rc})${MOTIVO:+; ${MOTIVO}}"
        rc=6
    fi
    MOTIVO="${MOTIVO:-interrompido (exit ${rc})}"
    MOTIVO="${MOTIVO//$'\n'/ | }"   # a ultima linha do log traz exit e motivo inteiros (contrato do runner)
    gravar_progresso "" "fim"
    gravar_resumo
    tirar_nul "${SAIDA}" "${FASE_DIR}"
    log "FIM exit=${rc} motivo=${MOTIVO}"
    gravar_manifesto
    exit "${rc}"
}

dirs_da_fase() {
    local l i cel _m _f _p _b br _ct _s _fu d
    DIRS_FASE=()
    for l in "${FILA[@]}"; do
        read -r i cel _m _f _p _b br _ct _s _fu <<< "${l}"
        d="$(dir_exec "${i}" "${cel}" "${br}")"
        if [[ -d "${d}" ]]; then DIRS_FASE+=("${d##*/}"); fi
        for d in "${d}".abortada-*; do if [[ -d "${d}" ]]; then DIRS_FASE+=("${d##*/}"); fi; done
    done
}

gravar_progresso() {  # gravar_progresso <i em curso ou ""> <passo>: troca atomica
    local i="$1" passo="$2"
    printf '{"fase": %s, "bundle_sha256": %s, "boot_id": %s, "em_curso": {"i": %s, "passo": %s}, "atualizado_utc": %s}\n' \
        "$(json_str "${FASE}")" "$(json_str "${BUNDLE_SHA}")" "$(json_str "${BOOT}")" "$(json_ou_null "${i}")" \
        "$(json_str "${passo}")" "$(json_str "$(iso_ms "$(agora_ms)")")" | gravar_atomico "${PROGRESSO}"
}

gravar_resumo() {
    local rc=0
    dirs_da_fase
    ${PYTHON} -I - "${SAIDA}" "${FASE_DIR}" "${MOTIVO}" "${DIRS_FASE[@]}" <<'PY' || rc=$?
import json, sys
from pathlib import Path
saida, fase_dir, motivo, dirs = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], sys.argv[4:]
ex = []
for d in dirs:
    c = saida / d / "checagem.json"
    ch = json.loads(c.read_text(encoding="utf-8")) if c.exists() else {}
    ex.append({"dir": d, "i": ch.get("i"), "celula": ch.get("celula"), "braco": ch.get("braco"),
               "bloco": ch.get("bloco"),
               "veredito": "ABORTADA (DT-014)" if ".abortada-" in d else ch.get("veredito", "SEM CHECAGEM"),
               "motivos": ch.get("motivos", []), "avisos": ch.get("avisos", [])})
cont = {}
for e in ex:
    cont[e["veredito"]] = cont.get(e["veredito"], 0) + 1
res = {"fase": fase_dir.name, "motivo_fim": motivo, "execucoes": ex, "contagem": cont}
(fase_dir / "resumo.json").write_bytes((json.dumps(res, indent=1, ensure_ascii=False) + "\n").encode("utf-8"))
md = ["# Resumo da fase %s" % fase_dir.name, "", "Fim: %s" % motivo, "",
      "| Execucao | Veredito | Motivos | Avisos |", "|---|---|---|---|"]
md += ["| %s | %s | %s | %s |" % (e["dir"], e["veredito"], "; ".join(e["motivos"]).replace("|", "/") or "-",
                                  "; ".join(e["avisos"]).replace("|", "/") or "-") for e in ex]
md += ["", "Contagem: " + ", ".join("%s=%d" % kv for kv in sorted(cont.items()))]
(fase_dir / "resumo.md").write_bytes(("\n".join(md) + "\n").encode("utf-8"))
# manifesto do comparar_bracos.py (cabecalho bloco/celula/braco/execucao): so blocos com todos os bracos ACEITA (A e B;
# no fatorial 2x2, PO, PL, AO e AL), de todas as fases ja rodadas nesta saida
# escala: os bracos de cada (celula, bloco) da matriz e das reposicoes, para os blocos com PD
esperados = {}
for tsv in (saida / "matriz.tsv", saida / "reposicoes" / "reposicoes.tsv"):
    if tsv.is_file():
        ls = tsv.read_text(encoding="ascii").replace("\r", "").split("\n")
        cab = ls[0].split("\t")
        for l in ls[1:]:
            if l:
                x = dict(zip(cab, l.split("\t")))
                esperados.setdefault((x["celula"], x["bloco"]), set()).add(x["braco"])
blocos = {}
for c in sorted(saida.glob("exec-*/checagem.json")):
    if ".abortada-" in c.parent.name:
        continue
    ch = json.loads(c.read_text(encoding="utf-8"))
    if ch.get("bloco") in (None, "-") or ch.get("veredito") != "ACEITA":
        continue
    blocos.setdefault((ch["celula"], str(ch["bloco"])), {})[ch["braco"]] = c.parent.name
linhas = ["bloco\tcelula\tbraco\texecucao"]
for (cel, b), par in sorted(blocos.items(), key=lambda kv: (kv[0][0], int(kv[0][1]))):
    for bracos in (("A", "B"), ("PO", "PL", "AO", "AL")):
        if set(par) == set(bracos):
            linhas += ["%s\t%s\t%s\t%s" % (b, cel, br, par[br]) for br in bracos]
    # escala: o bloco entra com todos os bracos que a matriz previu para ele (PD e PL; PO tambem na celula sem falha)
    esp = esperados.get((cel, b))
    if esp and "PD" in esp and esp <= {"PD", "PO", "PL"} and set(par) == esp:
        linhas += ["%s\t%s\t%s\t%s" % (b, cel, br, par[br]) for br in ("PD", "PO", "PL") if br in par]
    # familia A1: o bloco entra com os bracos que a matriz previu (AD e os seus pares entre AL, AR, AF e AE)
    if esp and "AD" in esp and esp <= {"AD", "AL", "AR", "AF", "AE"} and set(par) == esp:
        linhas += ["%s\t%s\t%s\t%s" % (b, cel, br, par[br]) for br in ("AD", "AL", "AR", "AF", "AE") if br in par]
if len(linhas) > 1:
    (saida / "manifesto-bracos.tsv").write_bytes(("\n".join(linhas) + "\n").encode("utf-8"))
PY
    [[ "${rc}" -eq 0 ]] || log "AVISO: resumo nao gravado (python rc=${rc})"
}

gravar_manifesto() {
    local rc=0 alvos=("${FASE}" matriz.tsv) d
    [[ "${FASE}" != reposicoes ]] || alvos+=(reposicoes)
    [[ "${ESCALA}" -eq 0 || ! -d "${SAIDA}/cluster" ]] || alvos+=(cluster)   # escala: o compose gerado
    dirs_da_fase
    for d in "${DIRS_FASE[@]}"; do alvos+=("${d}"); done
    ( cd "${SAIDA}" && find "${alvos[@]}" -type f ! -path "${FASE}/MANIFEST.sha256" ! -name '*.fifo' ! -name NUL -print0 \
        | LC_ALL=C sort -z | xargs -0 sha256sum ) > "${FASE_DIR}/MANIFEST.sha256.tmp" || rc=$?
    if [[ "${rc}" -eq 0 ]]; then mv -f "${FASE_DIR}/MANIFEST.sha256.tmp" "${FASE_DIR}/MANIFEST.sha256"
    else echo "AVISO: MANIFEST.sha256 nao gravado (rc=${rc})" >&2; fi
}

trap 'limpar' EXIT
trap 'MOTIVO="sinal TERM"; exit 143' TERM
trap 'MOTIVO="sinal INT"; exit 130' INT
log "inicio fase=${FASE} saida=${SAIDA} matriz=${MATRIZ} bundle=${BUNDLE_SHA} boot=${BOOT} h4=${H4_ID}$([[ "${ESCALA}" -eq 1 ]] && echo " nos=${NOS_N} compose=${COMPOSE_SHA}")${COMPOSE_FD_SHA:+ compose_af=${COMPOSE_FD_SHA}}${BLOCOS:+ blocos=${BLOCOS}}"
tirar_nul "${SAIDA}"
gravar_progresso "" "pre-voo"

# ------------------------------------------------------------------ ambiente.md
cmd_txt() { local rc=0 o=""; o="$("$@" 2>&1)" || rc=$?; printf '%s' "${o}"; [[ "${rc}" -eq 0 ]] || printf '\n(falhou: exit %s)' "${rc}"; }
{
    echo "## Pre-voo $(iso_ms "$(agora_ms)") (fase ${FASE})"
    echo
    echo '```'
    echo "date -u: $(date -u)"
    echo "uname -a: $(cmd_txt uname -a)"
    echo "boot_id: ${BOOT}"
    echo "java -version:"; cmd_txt "${JAVA_CMD[@]}" -version; echo
    echo "podman version:"; cmd_txt ${PODMAN} version; echo
    echo "python3: $(cmd_txt "${PYTHON}" --version)"
    echo "bundle_sha256: ${BUNDLE_SHA} (lista em ${FASE}/bundle.sha256)"
    echo "loggers (P-64): ${LOGGERS_INFO}"
    echo "controlador: ${CTRL} ${CTRL_INFO//$'\n'/ }"
    echo "parametros:"; for k in "${!P[@]}"; do echo "  ${k}=${P[${k}]}"; done | sort
    echo "constantes: K1=${K1_JANELA_S}/${K1_PERIODO_S}/${K1_TIMEOUT_S}s volta=${VOLTA_TIMEOUT_S}s recriar=${RECRIAR_TIMEOUT_S}s ancora=${ANCORA_TIMEOUT_S}s dead-man=+${DEADMAN_MARGEM_S}s ${DEADMAN_PRECISAO} T_enc_pior=${T_ENC_PIOR_S}s netem_F3=+$(ms_para_s "${NETEM_EFETIVA_MS}")s do disparo"
    echo "opcoes: ${OPCOES_PROTOCOLO}"
    echo "carga_s3: $(carga_s3_txt)"
    [[ -z "${CARGA_ROTULO}" ]] || echo "carga (rotulo da campanha): ${CARGA_ROTULO}"
    [[ -z "${REG_INFO}" ]] || echo "regravacao do logout: ${REG_INFO}"
    [[ -z "${COMPOSE_FD_ARQ}" ]] || echo "detector do braco AF: ${FD_PROPS_TXT} na partida dos nos (compose ${COMPOSE_FD_ARQ} SHA-256 ${COMPOSE_FD_SHA}); nos outros bracos, o padrao do jgroups-tcp.xml"
    [[ "${NOVA_FDENX}" -eq 0 ]] || echo "campanha nova: jgroups.fd_all3.* lidos da JVM de cada no antes da carga; troca de vista da particao (ISPN000094) no execucao.json"
    if [[ "${FATORIAL}" -eq 1 ]]; then
        echo "fusao: ${FUSAO_INFO} (DT-027)"
        echo "extensao: ${EXT_INFO}"
    fi
    if [[ "${ESCALA}" -eq 1 ]]; then
        echo "escala: nos=${NOS_N} (${NOS}); compose ${COMPOSE_ARQ} SHA-256 ${COMPOSE_SHA} (gera_compose.py de ${COMPOSE_MODELO}); injetores de rede com${INJ_NOS_TXT}${PART_METADE_TXT}"
    fi
    [[ -z "${BLOCOS}" ]] || echo "blocos: ${BLOCOS} (so as linhas da fila com bloco em ${BLOCO_INI}..${BLOCO_FIM})"
    echo "swap usado no pre-voo: ${SWAP_PRE:-ilegivel} kB (${MEMINFO})"
    echo "h4: unit ${H4_UNIT}, amostras ${H4_AMOSTRAS}"
    echo '```'
    echo
    echo "Execucoes da fase (ordem da matriz):"
    echo
    for l in "${FILA[@]}"; do echo "- ${l}"; done
    echo
} >> "${FASE_DIR}/ambiente.md"

# ------------------------------------------------------------------ GO (como o runner do rebaseline)
GATES_JSON=""; TTY_N=0; INICIO_ORQ="$(iso_ms "$(agora_ms)")"
gravar_gates() {
    ${PYTHON} -I - "${FASE_DIR}/gates.json" "${INICIO_ORQ}" "[${GATES_JSON}]" <<'PY'
import json, sys
from pathlib import Path
p, inicio, gates = Path(sys.argv[1]), sys.argv[2], json.loads(sys.argv[3])
d = json.loads(p.read_text(encoding="utf-8")) if p.exists() else {"execucoes_do_orquestrador": []}
ex = [e for e in d["execucoes_do_orquestrador"] if e.get("inicio") != inicio]
ex.append({"inicio": inicio, "gates": gates})
d["execucoes_do_orquestrador"] = ex
p.write_bytes((json.dumps(d, indent=1, ensure_ascii=False) + "\n").encode("utf-8"))
PY
}
ler_gate() {  # ler_gate <tipo> <esperado> [i]
    local tipo="$1" esperado="$2" linha="" rc=0 agora
    if [[ "${CS_MODO_TESTE:-}" == 1 ]]; then
        TTY_N=$((TTY_N + 1))
        linha="$(sed -n "${TTY_N}p" "${CS_TTY_ARQUIVO}")"
    else
        { printf 'Digite exatamente: %s\n> ' "${esperado}" > /dev/tty; } 2> /dev/null || log "AVISO: /dev/tty indisponivel para o prompt"
        IFS= read -r -t "${GATE_TIMEOUT_S}" linha < /dev/tty || rc=$?
        if [[ "${rc}" -ne 0 ]]; then log "leitura de /dev/tty falhou (gate ${tipo}, rc=${rc})"; linha=""; fi
    fi
    agora="$(iso_ms "$(agora_ms)")"
    [[ -z "${GATES_JSON}" ]] || GATES_JSON+=","
    GATES_JSON+="{\"tipo\":$(json_str "${tipo}"),\"i\":$(json_ou_null "${3:-}"),\"esperado\":$(json_str "${esperado}"),\"digitado\":$(json_str "${linha}"),\"utc\":$(json_str "${agora}"),\"aceito\":$([[ "${linha}" == "${esperado}" ]] && echo true || echo false)}"
    gravar_gates
    if [[ "${linha}" != "${esperado}" ]]; then
        log "go recusado (${tipo}): digitado '${linha}', esperado '${esperado}'"
        finalizar 5 "go nao dado (${tipo})"
    fi
    log "go aceito (${tipo}): '${linha}' em ${agora}"
}

PASSWORD_REAL="${PASSWORD}"
PASSWORD="***"
imprimir_plano | tee -a "${LOG_ARQ}"
PASSWORD="${PASSWORD_REAL}"
HOJE="$(date +%F)"
log "GATE fase pedido: aguardando 'go ${FASE} ${HOJE}' em /dev/tty"
ler_gate fase "go ${FASE} ${HOJE}"

# ------------------------------------------------------------------ REST, saude e netns
REST_COD=""
rest() {  # rest <metodo> <url> <arquivo-do-corpo>: codigo HTTP em REST_COD (000 se o curl falhou)
    local cred rc=0
    cred="${USERNAME}:${PASSWORD_REAL}"; cred="${cred//\\/\\\\}"; cred="${cred//\"/\\\"}"
    REST_COD="$(printf 'user = "%s"\n' "${cred}" | curl -s -o "$3" -w '%{http_code}' --max-time "${REST_PRAZO_S}" \
        --digest -K - -X "$1" "$2" 2>/dev/null)" || rc=$?
    [[ "${rc}" -eq 0 && "${REST_COD}" =~ ^[0-9]{3}$ ]] || REST_COD=000
}
TMPC="$(mktemp -d)"
guarda_netns() {  # a guarda de netns do inject-netdegrade.sh (copiada do runner)
    local p ns_no="" ns_host="" rc=0
    p="$(pid_de "$1")" || { log "PID de $1 nao resolvido"; return 1; }
    ns_no="$(sudo readlink "/proc/${p}/ns/net" 2>/dev/null)" || rc=$?
    ns_host="$(sudo readlink /proc/1/ns/net 2>/dev/null)" || rc=$?
    [[ "${rc}" -eq 0 && -n "${ns_no}" && -n "${ns_host}" && "${ns_no}" != "${ns_host}" ]]
}
AM_OK=0; AM_JSON=""
amostra_saude() {  # AM_OK=1 se os N endpoints dizem HEALTHY com N nos (escala; N = 3 na avaliacao oficial)
    local ok=1 partes="" k st nn corpo
    for k in "${!ADM[@]}"; do
        rest GET "${ADM[$k]}/rest/v2/cache-managers/default/health" "${TMPC}/saude"
        corpo="$(cat "${TMPC}/saude" 2>/dev/null)"; st=""; nn=""
        if [[ "${corpo}" =~ \"health_status\":\"([A-Z_]+)\" ]]; then st="${BASH_REMATCH[1]}"; fi
        if [[ "${corpo}" =~ \"number_of_nodes\":([0-9]+) ]]; then nn="${BASH_REMATCH[1]}"; fi
        if [[ "${REST_COD}" != 200 || "${st}" != HEALTHY || "${nn}" != "${NOS_N}" ]]; then ok=0; fi
        partes+="${partes:+,}{\"url\":$(json_str "${ADM[$k]}"),\"http\":${REST_COD},\"health_status\":$(json_str "${st}"),\"number_of_nodes\":$(json_ou_null "${nn}")}"
    done
    AM_OK="${ok}"
    AM_JSON="{\"utc\":$(json_str "$(iso_ms "$(agora_ms)")"),\"ok\":$([[ ${ok} -eq 1 ]] && echo true || echo false),\"endpoints\":[${partes}]}"
}
esperar_saude() {  # esperar_saude <timeout-s> <periodo-s>: 0 quando N HEALTHY; ESPERA_MS
    local t0 agora
    t0="$(agora_ms)"
    while :; do
        amostra_saude
        agora="$(agora_ms)"; ESPERA_MS=$(( agora - t0 ))
        [[ "${AM_OK}" -eq 1 ]] && return 0
        [[ $(( agora - t0 )) -lt $(( $1 * 1000 )) ]] || return 1
        dormir "$2"
    done
}
portao_k1() {  # N HEALTHY e sem residuo de rede em todas as amostras dos ultimos 60 s (ate 600 s)
    local d="$1" t0 agora inicio_bom="" amostras="" ok=0 res
    t0="$(agora_ms)"
    while :; do
        amostra_saude
        res=0; residuo_rede && res=1
        amostras+="${amostras:+,}${AM_JSON%\}},\"residuo\":$(json_str "${RESIDUO}")}"
        agora="$(agora_ms)"
        if [[ "${AM_OK}" -eq 1 && "${res}" -eq 0 ]]; then
            [[ -n "${inicio_bom}" ]] || inicio_bom="${agora}"
            if [[ $(( agora - inicio_bom )) -ge $(( K1_JANELA_S * 1000 )) ]]; then ok=1; break; fi
        else
            inicio_bom=""
        fi
        [[ $(( agora - t0 )) -lt $(( K1_TIMEOUT_S * 1000 )) ]] || break
        dormir "${K1_PERIODO_S}"
    done
    printf '{"ok":%s,"janela_s":%d,"periodo_s":%d,"timeout_s":%d,"amostras":[%s]}\n' \
        "$([[ ${ok} -eq 1 ]] && echo true || echo false)" "${K1_JANELA_S}" "${K1_PERIODO_S}" "${K1_TIMEOUT_S}" \
        "${amostras}" > "${d}/portao.json"
    [[ "${ok}" -eq 1 ]]
}
started_at() {  # StartedAt (ms) dos N nos, "isn1=<ms> isn2=<ms> ..."
    local no v out=""
    for no in ${NOS}; do v="$(podman_campo '{{.State.StartedAt.UnixMilli}}' "${no}")" || v="?"; out+="${out:+ }${no}=${v}"; done
    echo "${out}"
}
no_do_rotulo() {  # no_do_rotulo <host:porta>: isn1..isnN pela posicao em --admin
    local k
    for k in "${!ADM[@]}"; do [[ "${ADM[$k]#http://}" == "$1" ]] && { echo "isn$((k + 1))"; return 0; }; done
    return 1
}

# ------------------------------------------------------------------ camada 3 (configuracao lida de volta)
CAM3_JSON=""; CAM3_DIVERGE=""; CAM3_CONFIG_DIVERGE=0
camada3() {  # camada3 <pre|pos>: rebalanceamento, disponibilidade e configuracao dos 6 caches nos N nos
    local k c u esperado obtido partes=""
    CAM3_DIVERGE=""; CAM3_CONFIG_DIVERGE=0
    for k in "${!ADM[@]}"; do
        u="${ADM[$k]}"
        rest GET "${u}/rest/v2/container" "${TMPC}/c3"
        if [[ "${REST_COD}" != 200 ]] || ! grep -q '"rebalancing_enabled":true' "${TMPC}/c3"; then
            CAM3_DIVERGE+="${CAM3_DIVERGE:+; }isn$((k + 1)) rebalancing_enabled!=true (HTTP ${REST_COD})"
        fi
        for c in ${CACHES}; do
            rest GET "${u}/rest/v2/caches/${c}?action=get-availability" "${TMPC}/c3"
            obtido="$(tr -d '\r\n' < "${TMPC}/c3" 2>/dev/null)"
            if [[ "${REST_COD}" != 200 || "${obtido}" != AVAILABLE ]]; then
                CAM3_DIVERGE+="${CAM3_DIVERGE:+; }isn$((k + 1)) ${c} disponibilidade='${obtido}' (HTTP ${REST_COD})"
            fi
            rest GET "${u}/rest/v2/caches/${c}?action=config" "${TMPC}/c3"
            esperado="{\"${c}\":$(tr -d '\r\n' < "${E_DIR_CACHES:-${DIR_CACHES}}/${c}.json")}"
            obtido="$(tr -d '\r\n' < "${TMPC}/c3" 2>/dev/null)"
            if [[ "${REST_COD}" != 200 || "${obtido}" != "${esperado}" ]]; then
                CAM3_DIVERGE+="${CAM3_DIVERGE:+; }isn$((k + 1)) ${c} configuracao difere do JSON (HTTP ${REST_COD})"
                CAM3_CONFIG_DIVERGE=1
            fi
        done
    done
    # os niveis de log das categorias do arquivo, lidos de volta em todos os nos
    if ! AJUSTA_LOG_SENHA="${PASSWORD_REAL}" bash "${AJUSTA_LOG}" --so-conferir --nos "${ADM_LISTA}" \
            --usuario "${USERNAME}" --arquivo "${LOGGERS_ARQ}" --prazo-s "${REST_PRAZO_S}" > /dev/null 2> "${TMPC}/c3log"; then
        CAM3_DIVERGE+="${CAM3_DIVERGE:+; }loggers: $(head -c 200 "${TMPC}/c3log" | tr '\n' ' ' | sed 's/ *$//')"
    fi
    CAM3_JSON="{\"momento\":$(json_str "$1"),\"utc\":$(json_str "$(iso_ms "$(agora_ms)")"),\"divergencias\":$(json_str_ou_null "${CAM3_DIVERGE}")}"
    [[ -z "${CAM3_DIVERGE}" ]]
}

# ------------------------------------------------------------------ recriacao do cluster e criacao dos caches
recriar_cluster() {  # recriar_cluster <dir>: down/up com o XML sem caches, N HEALTHY, seis caches, StartedAt
    local d="$1" rc=0 t0 no s linha_c nome dur
    t0="$(agora_ms)"
    E_RECRIACAO_MS="${t0}"
    # o compose da execucao (o do braco AF tem o FD_ALL3 do --parametros; os outros, o de sempre)
    ${PODMAN_COMPOSE} -f "${E_COMPOSE_ARQ:-${COMPOSE_ARQ}}" down > "${d}/compose-down.log" 2>&1 || rc=$?
    [[ "${rc}" -eq 0 ]] || finalizar 6 "infra: podman-compose down saiu com ${rc} antes de i=${E_I}"
    rc=0; ${PODMAN_COMPOSE} -f "${E_COMPOSE_ARQ:-${COMPOSE_ARQ}}" up -d > "${d}/compose-up.log" 2>&1 || rc=$?
    [[ "${rc}" -eq 0 ]] || finalizar 6 "infra: podman-compose up saiu com ${rc} antes de i=${E_I}"
    esperar_saude "${RECRIAR_TIMEOUT_S}" "${RECRIAR_PERIODO_S}" \
        || finalizar 10 "parada: cluster recriado sem ${NOS_N} HEALTHY em ${RECRIAR_TIMEOUT_S} s antes de i=${E_I}"
    for no in ${NOS}; do
        guarda_netns "${no}" || finalizar 4 "pre-voo: guarda de netns de ${no} falhou (netns do host ou ilegivel)"
        s="$(podman_campo '{{.State.StartedAt.UnixMilli}}' "${no}")" || s=""
        [[ "${s}" =~ ^[0-9]+$ && "${s}" -ge $(( t0 - 1000 )) ]] \
            || finalizar 6 "infra: StartedAt de ${no} (${s}) anterior a recriacao"
    done
    rc=0
    CRIA_CACHES_SENHA="${PASSWORD_REAL}" bash "${CRIA_CACHES}" --url "${ADM[0]}" \
        --conferir "${ADM_LISTA}" --usuario "${USERNAME}" --dir "${E_DIR_CACHES:-${DIR_CACHES}}" ${CACHES} \
        > "${d}/caches.tsv" 2> "${d}/caches.err" || rc=$?
    # a criacao ou a leitura de volta do sessions-async (o cache da variante do braco) que falha descarta a
    # execucao (a politica nao ficou), sem parar a fase; nos outros caches, a falha para a fase com 6
    if [[ "${rc}" -ne 0 && "${FATORIAL}" -eq 1 ]] && grep -qE "^(criacao|leitura de volta) de ${FUSAO_CACHE} " "${d}/caches.err" 2>/dev/null; then
        E_FUSAO_FALHA="cria-caches.sh saiu com ${rc} no ${FUSAO_CACHE} do braco: $(head -c 300 "${d}/caches.err" | tr '\n' ' ')"
        E_STARTED_PRE="$(started_at)"
        log "exec i=${E_I}: ${E_FUSAO_FALHA}"
        return 0
    fi
    [[ "${rc}" -eq 0 ]] || finalizar 6 "infra: cria-caches.sh saiu com ${rc} antes de i=${E_I} ($(head -c 200 "${d}/caches.err"))"
    while IFS=$'\t' read -r _u nome m _url cod dur; do
        [[ "${m}" == POST && "${dur}" =~ ^[0-9]+\.[0-9]+$ ]] || continue
        if [[ "${dur/./}" =~ ^0*([0-9]+)$ ]] && [[ $(( 10#${BASH_REMATCH[1]} )) -gt "${CRIACAO_AVISO_MS}" ]]; then
            E_AVISOS+=("criacao de ${nome} levou ${dur} s (> 8,0 s, acoes-controlador secao 6.4; anotado, sem abortar)")
        fi
    done < "${d}/caches.tsv"
    # pilhas das recusas e do modo degradado fora do log, em todos os nos e igual em todos os bracos
    rc=0
    AJUSTA_LOG_SENHA="${PASSWORD_REAL}" bash "${AJUSTA_LOG}" --nos "${ADM_LISTA}" --usuario "${USERNAME}" \
        --arquivo "${LOGGERS_ARQ}" --prazo-s "${REST_PRAZO_S}" > "${d}/loggers.tsv" 2> "${d}/loggers.err" || rc=$?
    [[ "${rc}" -eq 0 ]] || finalizar 6 "infra: ajusta-log.sh saiu com ${rc} antes de i=${E_I} ($(head -c 200 "${d}/loggers.err" | tr '\n' ' '))"
    E_STARTED_PRE="$(started_at)"
}

reaplicar_log() {  # reaplicar_log <no> <rotulo>: repoe os niveis no no que reiniciou (a REST nao os guarda)
    local k rc=0
    k=$(( ${1#isn} - 1 ))
    AJUSTA_LOG_SENHA="${PASSWORD_REAL}" bash "${AJUSTA_LOG}" --nos "${ADM[$k]}" --usuario "${USERNAME}" \
        --arquivo "${LOGGERS_ARQ}" --prazo-s "${REST_PRAZO_S}" > "${E_DIR}/loggers-$2.tsv" 2> "${E_DIR}/loggers-$2.err" || rc=$?
    [[ "${rc}" -eq 0 ]] || E_AVISOS+=("niveis de log do P-64 nao repostos em $1 depois de $2 (ajusta-log.sh saiu com ${rc}: $(head -c 200 "${E_DIR}/loggers-$2.err" | tr '\n' ' '))")
}

preparar_cluster() {  # preparar_cluster <dir> <passo>: recriacao, camada 3 antes e portao K1 (o caminho de toda execucao)
    local d="$1"
    gravar_progresso "${E_I}" "$2"
    log "exec i=${E_I} ${E_CEL} braco=${E_BRACO} bloco=${E_BLOCO} seed=${E_SEED}$([[ "${FATORIAL}" -eq 0 ]] || echo " fusao=${E_FUSAO}"): recriando o cluster"
    recriar_cluster "${d}"
    [[ -z "${E_FUSAO_FALHA}" ]] || return 0   # sem o sessions-async do braco, sem camada 3 nem K1
    if ! camada3 pre; then
        finalizar 6 "infra: camada 3 antes de i=${E_I}: ${CAM3_DIVERGE}"
    fi
    E_CAM3_PRE="${CAM3_JSON}"
    gravar_progresso "${E_I}" "k1"
    log "exec i=${E_I}: portao K1"
    portao_k1 "${d}" || finalizar 10 "parada (e): portao K1 nao passou em ${K1_TIMEOUT_S} s antes de i=${E_I}"
}

portao_swap() {  # swap usado no portao; com --swap-limite-kb e swap >= limite, recria uma vez e passa o K1 de novo
    local d="$1" kb="" f
    kb="$(ler_swap_kb)" || kb=""
    E_SWAP_LEIT+="${E_SWAP_LEIT:+,}${kb:-null}"
    log "exec i=${E_I}: swap usado no portao: ${kb:-ilegivel} kB${SWAP_LIMITE_KB:+ (limite ${SWAP_LIMITE_KB} kB)}"
    if [[ -n "${kb}" && -n "${SWAP_LIMITE_KB}" && "${kb}" -ge "${SWAP_LIMITE_KB}" ]]; then
        log "exec i=${E_I}: swap ${kb} kB >= ${SWAP_LIMITE_KB} kB no portao; recriando o cluster antes da execucao (mesmo i, mesma semente; nao e recusa)"
        mkdir -p "${d}/antes-recriacao-swap"
        for f in compose-down.log compose-up.log caches.tsv caches.err loggers.tsv loggers.err portao.json; do
            if [[ -e "${d}/${f}" ]]; then mv -f "${d}/${f}" "${d}/antes-recriacao-swap/"; fi
        done
        E_SWAP_RECRIADO=true
        preparar_cluster "${d}" "recriacao-swap"
        kb="$(ler_swap_kb)" || kb=""
        E_SWAP_LEIT+=",${kb:-null}"
        log "exec i=${E_I}: swap usado depois da recriacao: ${kb:-ilegivel} kB"
        if [[ -n "${kb}" && "${kb}" -ge "${SWAP_LIMITE_KB}" ]]; then
            # swap alto depois de recriar tem outra causa; para a fase sem rodar a execucao. Sem checagem.json: na
            # retomada o diretorio vira .abortada-<UTC> e o mesmo i roda
            E_SWAP_KB="${kb}"
            E_SWAP_PARADA="parada swap: swap continua ${kb} kB >= ${SWAP_LIMITE_KB} kB depois da recriacao, antes de i=${E_I}; a execucao nao roda (P-59: nas recriacoes medidas o swap caiu para 39 a 51 MB)"
            montar_cmd "${E_MODO}" "${E_SEED}" "${d}/.scratch" "${E_CTL}" "${d}/marcadores.txt" "${E_BRACO}"
            gravar_execucao "${d}"
            log "exec i=${E_I}: ${E_SWAP_PARADA}"
            finalizar 11 "${E_SWAP_PARADA}"
        fi
    fi
    [[ -n "${kb}" ]] || E_AVISOS+=("swap ilegivel em ${MEMINFO} no portao")
    E_SWAP_KB="${kb}"
}

# ------------------------------------------------------------------ matriz fatorial: a politica do braco no cluster
montar_caches_braco() {  # <dir>: os seis JSON da execucao em <dir>/caches, com o sessions-async da variante do braco
    local d="$1" c
    E_DIR_CACHES="${DIR_CACHES}"
    [[ "${FATORIAL}" -eq 1 ]] || return 0
    E_DIR_CACHES="${d}/caches"
    mkdir -p "${E_DIR_CACHES}"
    for c in ${CACHES}; do cp "${DIR_CACHES}/${c}.json" "${E_DIR_CACHES}/${c}.json"; done
    cp "${DIR_CACHES}/$(fusao_arquivo "${E_FUSAO}")" "${E_DIR_CACHES}/${FUSAO_CACHE}.json"
}
politica_lida() {  # politica_lida <url> <cache>: o merge-policy do ?action=config, ou "-(HTTP <cod>)"
    local v=""
    rest GET "$1/rest/v2/caches/$2?action=config" "${TMPC}/fz"
    if [[ "${REST_COD}" == 200 ]]; then v="$(grep -o '"merge-policy":"[^"]*"' "${TMPC}/fz" 2>/dev/null | head -1)"; fi
    v="${v#\"merge-policy\":\"}"; v="${v%\"}"
    printf '%s' "${v:--(HTTP ${REST_COD})}"
}
conferir_fusao_cluster() {  # politica lida de volta e A1-POLITICA carregada nos N nos
    local d="$1" k n esperada lida cnt c rc pols="" cnts="" a1s="" falhas=()
    esperada="$(fusao_politica "${E_FUSAO}")"
    [[ -z "${E_FUSAO_FALHA}" ]] || falhas+=("${E_FUSAO_FALHA}")
    for k in "${!ADM[@]}"; do
        n="isn$((k + 1))"
        lida="$(politica_lida "${ADM[$k]}" "${FUSAO_CACHE}")"
        cnt="$(politica_lida "${ADM[$k]}" counters-async)"
        rc=0; c="$(${PODMAN} logs "${n}" 2>&1 | grep -cF -e "${A1_CARREGADA}")" || rc=$?
        [[ "${c}" =~ ^[0-9]+$ ]] || c=""
        pols+="${pols:+,}$(json_str "${lida}")"; cnts+="${cnts:+,}$(json_str "${cnt}")"; a1s+="${a1s:+,}${c:-null}"
        [[ "${lida}" == "${esperada}" ]] || falhas+=("${FUSAO_CACHE} com merge-policy '${lida}' em ${n} (esperada ${esperada}, fusao=${E_FUSAO})")
        [[ "${cnt}" == "${POLITICA_PNN}" ]] || falhas+=("counters-async com merge-policy '${cnt}' em ${n} (esperada ${POLITICA_PNN})")
        if [[ -z "${c}" ]]; then
            falhas+=("log de ${n} ilegivel (podman logs) para a linha '${A1_CARREGADA}'")
        elif [[ "${E_FUSAO}" == a1 && "${c}" -lt 1 ]]; then
            falhas+=("'${A1_CARREGADA}' ausente do log de ${n} (o braco a1 espera >= 1 linha em cada no)")
        elif [[ "${E_FUSAO}" == pnn && "${c}" -gt 0 ]]; then
            falhas+=("'${A1_CARREGADA}' em ${n} (${c} linha(s)) num braco pnn (esperado 0)")
        fi
    done
    E_FUSAO_OK=true; [[ "${#falhas[@]}" -eq 0 ]] || E_FUSAO_OK=false
    local mot=""; [[ "${E_FUSAO_OK}" == true ]] || mot="$(printf '%s; ' "${falhas[@]}")"; mot="${mot%; }"
    E_FUSAO_CONFIG_JSON="{\"arquivo\":$(json_str "$(fusao_arquivo "${E_FUSAO}")"),\"arquivo_sha256\":$(json_str "$(sha256 "${DIR_CACHES}/$(fusao_arquivo "${E_FUSAO}")")"),\"politica_esperada\":$(json_str "${esperada}"),\"politica_lida\":[${pols}],\"counters_async_lida\":[${cnts}],\"a1_politica_carregada\":[${a1s}],\"cria_caches\":$(json_str_ou_null "${E_FUSAO_FALHA}"),\"ok\":${E_FUSAO_OK},\"motivo\":$(json_str_ou_null "${mot}")}"
    if [[ "${E_FUSAO_OK}" == true ]]; then
        log "exec i=${E_I}: fusao=${E_FUSAO}: ${FUSAO_CACHE} com ${esperada} nos ${NOS_N} nos; '${A1_CARREGADA}' por no: ${a1s}"
    else
        E_MOTIVOS+=("infra: fusao: ${mot} (DT-027 secao 5: a politica do braco nao ficou no cluster)")
        log "exec i=${E_I}: fusao=${E_FUSAO}: a politica do braco nao ficou: ${mot}"
    fi
}
DETECTOR_FALHAS=0
conferir_detector_cluster() {  # jgroups.fd_all3.* lidos da JVM de cada no (o valor que vale na partida)
    local n out rc t i lidos="" falhas=() esp_t="" esp_i="" mot=""
    if [[ "${E_BRACO}" == "${BRACO_FD}" ]]; then esp_t="${P[fd_all3_timeout_ms]}"; esp_i="${P[fd_all3_interval_ms]}"; fi
    for n in ${NOS}; do
        rc=0; out="$(${PODMAN} exec "${n}" jcmd org.infinispan.server.loader.Loader VM.system_properties 2>&1)" || rc=$?
        out="${out//$'\r'/}"
        t="$(sed -n 's/^jgroups[.]fd_all3[.]timeout=\([0-9]*\)[[:space:]]*$/\1/p' <<< "${out}" | head -1)"
        i="$(sed -n 's/^jgroups[.]fd_all3[.]interval=\([0-9]*\)[[:space:]]*$/\1/p' <<< "${out}" | head -1)"
        lidos+="${lidos:+,}$(json_str "${n}"):{\"rc\":${rc},\"timeout\":$(json_str_ou_null "${t}"),\"interval\":$(json_str_ou_null "${i}")}"
        if [[ "${rc}" -ne 0 ]] || ! grep -q '^java[.]version=' <<< "${out}"; then
            falhas+=("jcmd em ${n} saiu com ${rc} sem as propriedades da JVM ($(head -c 160 <<< "${out}" | tr '\n' ' '))")
        elif [[ "${t}" != "${esp_t}" || "${i}" != "${esp_i}" ]]; then
            falhas+=("${n} com jgroups.fd_all3.timeout='${t}' e interval='${i}' (esperado '${esp_t}' e '${esp_i}'; vazio = padrao do jgroups-tcp.xml)")
        fi
    done
    E_FD_OK=true; [[ "${#falhas[@]}" -eq 0 ]] || { E_FD_OK=false; mot="$(printf '%s; ' "${falhas[@]}")"; mot="${mot%; }"; }
    E_FD_JSON="{\"propriedades\":$(json_str_ou_null "$([[ -n "${esp_t}" ]] && echo "${FD_PROPS_TXT}")"),\"esperado_ms\":{\"timeout\":${esp_t:-40000},\"interval\":${esp_i:-8000}},\"fonte_esperado\":$(json_str "$([[ -n "${esp_t}" ]] && echo "--parametros (fd_all3_timeout_ms, fd_all3_interval_ms), compose do braco ${BRACO_FD}" || echo "padrao do cluster/jgroups-tcp.xml (JGroups 5.3.16), sem as propriedades")"),\"compose\":$(json_str "${E_COMPOSE_ARQ}"),\"lido_jvm\":{${lidos}},\"metodo\":\"podman exec <no> jcmd org.infinispan.server.loader.Loader VM.system_properties\",\"ok\":${E_FD_OK},\"motivo\":$(json_str_ou_null "${mot}")}"
    if [[ "${E_FD_OK}" == true ]]; then
        DETECTOR_FALHAS=0
        log "exec i=${E_I}: detector: jgroups.fd_all3 ${esp_t:-padrao}/${esp_i:-padrao} lido da JVM dos ${NOS_N} nos"
    else
        DETECTOR_FALHAS=$(( DETECTOR_FALHAS + 1 ))
        E_MOTIVOS+=("infra: detector: ${mot} (o FD_ALL3 do braco nao e o esperado na JVM dos nos)")
        log "exec i=${E_I}: detector fora do esperado: ${mot}"
    fi
}
registrar_vista_particao() {  # so registro: ISPN000094 de cada no e a troca de vista da particao
    local d="$1" n rc out arq
    arq="${d}/vistas-${LOG_VISTA,,}.txt"
    : > "${arq}"
    for n in ${NOS}; do
        rc=0; ${PODMAN} logs "${n}" 2>&1 | grep -F -e "${LOG_VISTA}" | sed "s/^/${n}\t/" >> "${arq}" || rc=$?
    done
    rc=0; out="$(py "${CONFERIR}" vista-particao --logs "${arq}" --marcadores "${d}/marcadores.txt" --nos "${NOS_CSV}")" || rc=$?
    if [[ "${rc}" -eq 0 ]]; then
        E_VISTA_JSON="${out%$'\n'}"
        log "exec i=${E_I}: troca de vista da particao (ISPN000094): $(sed -n 's/.*"primeira_desde_start_s": \([0-9.]*\|null\).*/\1/p' <<< "${E_VISTA_JSON}") s depois do start"
    else
        E_AVISOS+=("vista-particao saiu com ${rc}: ${out//$'\n'/ }")
    fi
}

descartar_sem_carga() {  # DESCARTADA-INFRA sem carga; a fase segue (o cluster e recriado antes da proxima)
    local d="$1"
    montar_cmd "${E_MODO}" "${E_SEED}" "${d}/.scratch" "${E_CTL}" "${d}/marcadores.txt" "${E_BRACO}"
    gravar_execucao "${d}"
    gravar_checagem "${d}" DESCARTADA-INFRA
    tirar_nul "${d}"
    ( cd "${d}" && find . -type f ! -name MANIFEST.sha256 ! -name NUL -print0 | LC_ALL=C sort -z | xargs -0 sha256sum ) > "${d}/MANIFEST.sha256"
    log "exec i=${E_I}: DESCARTADA-INFRA sem carga (${E_MOTIVOS[*]})"
    gravar_progresso "" "entre-execucoes"
}
registrar_fusao() {  # depois da carga: checagem do programa, vista ISPN000093 e instante da fusao pela trilha
    local d="$1" n rc out drv="" l
    E_T_FUSAO=""; E_T_VISTA_CHEC=""; E_FUSAO_CHEC_JSON=""; E_FUSAO_VISTA_JSON=""; E_FUSAO_TRILHA_JSON=""
    if [[ -f "${d}/fusao-rep-001.json" ]]; then
        rc=0; out="$(py -c 'import json, sys
j = json.load(open(sys.argv[1], encoding="utf-8"))
t = j.get("t_vista_ns")
print(json.dumps(j, ensure_ascii=True, separators=(",", ":")))
print(t if j.get("fundiu") is True and isinstance(t, int) and not isinstance(t, bool) else "-")' "${d}/fusao-rep-001.json")" || rc=$?
        if [[ "${rc}" -eq 0 ]]; then
            E_FUSAO_CHEC_JSON="$(head -1 <<< "${out}")"; l="$(sed -n 2p <<< "${out}")"
            [[ "${l}" == "-" ]] || E_T_VISTA_CHEC="${l}"
        else
            E_AVISOS+=("fusao-rep-001.json ilegivel (${out//$'\n'/ })")
        fi
    else
        E_AVISOS+=("sem fusao-rep-001.json (a checagem de fusao do programa nao gravou)")
    fi
    : > "${d}/fusao-${LOG_FUSAO,,}.txt"
    for n in ${NOS}; do
        rc=0; ${PODMAN} logs "${n}" 2>&1 | grep -F -e "${LOG_FUSAO}" | sed "s/^/${n}\t/" >> "${d}/fusao-${LOG_FUSAO,,}.txt" || rc=$?
    done
    drv="$(podman_campo '{{.HostConfig.LogConfig.Type}}' isn1)" || drv=""
    rc=0; out="$(py "${CONFERIR}" fusao-vista --logs "${d}/fusao-${LOG_FUSAO,,}.txt" --marcadores "${d}/marcadores.txt" \
        ${drv:+--log-driver "${drv}"} $([[ "${ESCALA}" -eq 1 ]] && echo --nos "${NOS_CSV}"))" || rc=$?
    if [[ "${rc}" -eq 0 ]]; then E_FUSAO_VISTA_JSON="${out}"; else E_AVISOS+=("fusao-vista saiu com ${rc}: ${out//$'\n'/ }"); fi
    # braco sem controlador: nao ha trilha de observaveis e t_fusao_ns fica ausente (o instante da checagem do
    # programa, t_vista_checagem_ns, e a ISPN000093 continuam)
    if [[ "${E_CTL}" == off ]]; then
        E_FUSAO_TRILHA_JSON="{\"t_fusao_ns\":null,\"motivo\":\"braco ${E_BRACO} (controlador desligado): sem trilha de observaveis; dispensado\"}"
        return 0
    fi
    # o instante da fusao pela trilha de observaveis, com a diferenca para a primeira ISPN000093 depois do end
    rc=0; out="$(py "${CONFERIR}" fusao-trilha --observaveis "${d}/observaveis-rep-001.jsonl" --marcadores "${d}/marcadores.txt")" || rc=$?
    if [[ "${rc}" -ne 0 ]]; then E_AVISOS+=("fusao-trilha saiu com ${rc}: ${out//$'\n'/ }; t_fusao_ns ausente"); return 0; fi
    rc=0; out="$(py -c 'import json, sys
t = json.loads(sys.argv[1])
v = json.loads(sys.argv[2]) if sys.argv[2] else {}
a, b = t.get("t_fusao_ns"), v.get("primeira_apos_end_ns")
t["dif_ispn000093_s"] = round((a - b) / 1e9, 3) if isinstance(a, int) and isinstance(b, int) else None
print(json.dumps(t, ensure_ascii=True))
print(a if isinstance(a, int) and not isinstance(a, bool) else "-")' "${out}" "${E_FUSAO_VISTA_JSON}")" || rc=$?
    if [[ "${rc}" -ne 0 ]]; then E_AVISOS+=("instante da fusao ilegivel (${out//$'\n'/ }); t_fusao_ns ausente"); return 0; fi
    E_FUSAO_TRILHA_JSON="$(head -1 <<< "${out}")"; l="$(sed -n 2p <<< "${out}")"
    [[ "${l}" == "-" ]] || E_T_FUSAO="${l}"
    log "exec i=${E_I}: instante da fusao pela trilha: t_fusao_ns=${E_T_FUSAO:-ausente}; checagem do programa: ${E_T_VISTA_CHEC:-sem fusao}"
}

# ------------------------------------------------------------------ uma execucao
gravar_execucao() {
    local d="$1" cmdj="" a reg=""
    montar_json_fatorial
    E_REG_JSON=""   # regravacao do logout: so com regravar_logout_ms ou sonda_persistencia_ms no --parametros
    if [[ -n "${P[regravar_logout_ms]:-}${P[sonda_persistencia_ms]:-}" ]]; then
        ! braco_regrava "${E_BRACO}" || reg="${P[regravar_logout_ms]:-}"
        E_REG_JSON=",
 \"regravar_logout_ms\": $(json_ou_null "${reg}"),
 \"sonda_persistencia_ms\": $(json_ou_null "${P[sonda_persistencia_ms]:-}"),
 \"regravacao_meta\": ${E_REG_META:-null}"
    fi
    if [[ "${NOVA_FDENX}" -eq 1 ]]; then   # so com AF ou AE na matriz
        E_REG_JSON+=",
 \"regravar_logout_modo\": $(json_str_ou_null "$(modo_regrava_de "${E_BRACO}")"),
 \"jgroups_fd_all3\": ${E_FD_JSON:-null},
 \"vista_particao\": ${E_VISTA_JSON:-null}"
    fi
    E_ESC_JSON=""   # rotulo da carga e, na escala, nos e compose gerado
    [[ -z "${CARGA_ROTULO}" ]] || E_ESC_JSON=",
 \"carga\": $(json_str "${CARGA_ROTULO}")"
    [[ "${ESCALA}" -eq 0 ]] || E_ESC_JSON+=",
 \"nos\": ${NOS_N},
 \"compose\": {\"arquivo\": $(json_str "${E_COMPOSE_ARQ:-${COMPOSE_ARQ}}"), \"sha256\": $(json_str "${E_COMPOSE_SHA:-${COMPOSE_SHA}}"), \"modelo\": $(json_str "${COMPOSE_MODELO}"), \"injetores_rede\": $(json_str "${INJ_NOS_TXT# }${PART_METADE_TXT}")}"
    for a in "${CMD_MASC[@]}"; do cmdj+="${cmdj:+,}$(json_str "${a}")"; done
    cat > "${d}/execucao.json" <<EOF
{
 "i": ${E_I},
 "fase": $(json_str "${FASE}"),
 "celula": $(json_str "${E_CEL}"),
 "papel": $(json_str "${E_PAPEL}"),
 "bloco": $(json_str "${E_BLOCO}"),
 "braco": $(json_str "${E_BRACO}"),
 "controller": $(json_str "${E_CTL}"),
 "modo": $(json_str "${E_MODO}"),
 "falha": $(json_str "${E_FALHA}"),
 "seed": ${E_SEED},
 "jar_sha256": $(json_str "${JAR_SHA}"),
 "parametros_sha256": $(json_str "${PARAMS_SHA}"),
 "carga_s3": ${CARGA_S3_JSON},
 "controlador_sha256": $(json_str "${CTRL_SHA}"),
 "referencia_sha256": $(json_str "$(ref_sha_de "${E_MODO}")"),
 "bundle_sha256": $(json_str "${BUNDLE_SHA}"),
 "boot_id": $(json_str "${BOOT}"),
 "comando": [${cmdj}],
 "encerramento": {"timeout_s": ${P[exec_teto_s]}, "kill_apos_s": ${K_ENC}, "t_enc_pior_s": ${T_ENC_PIOR_S}, "folga_s": ${P[encerramento_folga_s]}},
 "recriacao_ms": $(json_ou_null "${E_RECRIACAO_MS}"),
 "started_at_pre": $(json_str_ou_null "${E_STARTED_PRE}"),
 "started_at_pos": $(json_str_ou_null "${E_STARTED_POS}"),
 "camada3_pre": ${E_CAM3_PRE:-null},
 "camada3_pos": ${E_CAM3_POS:-null},
 "lancamento_ms": $(json_ou_null "${E_LANC_MS}"),
 "lancamento_utc": $(json_str_ou_null "${E_LANC_UTC}"),
 "ancora_ms": $(json_ou_null "${E_ANC_MS}"),
 "ancora_utc": $(json_str_ou_null "${E_ANC_UTC}"),
 "janela_h4": ${E_JANELA_H4:-null},
 "disparo_ms": $(json_ou_null "${E_DISP_MS}"),
 "inj_inicio_offset_s": $(json_ou_null "${E_OFFSET}"),
 "injetor_exit": $(json_ou_null "${E_IEXIT}"),
 "fim_nominal_desde_ancora_s": $(json_ou_null "$(fim_nominal_s)"),
 "injetor_saida_desde_ancora_s": $(json_ou_null "$([[ -n "${E_INJ_SAIDA_MS}" && -n "${E_ANC_MS}" ]] && ms_para_s $(( E_INJ_SAIDA_MS - E_ANC_MS )))"),
 "injetor_alvo_parado": $(json_str_ou_null "${E_INJ_PARADO}"),
 "deadman": ${E_DEADMAN:-null},
 "rede_pos": ${E_REDE_POS:-null},
 "falha_efetiva": ${E_FALHA_EF:-null},
 "volta_f1": ${E_VOLTA_F1:-null},
 "sinal_fim_carga": ${E_SINAL_JSON:-null},
 "religamento": ${E_RELIG_JSON:-null},
 "fim_utc": $(json_str_ou_null "${E_FIM_UTC}"),
 "workload_exit": $(json_ou_null "${E_WEXIT}"),
 "teto_estourado": ${E_TETO:-false},
 "swap_usado_kb_k1": $(json_ou_null "${E_SWAP_KB}"),
 "swap_portao": {"limite_kb": $(json_ou_null "${SWAP_LIMITE_KB}"), "leituras_kb": [${E_SWAP_LEIT}], "recriado": ${E_SWAP_RECRIADO}, "parada": $(json_str_ou_null "${E_SWAP_PARADA}"), "fonte": $(json_str "${MEMINFO}")},
 "trilha_incompleta": ${E_TRILHA_INC:-null},
 "trilha": ${E_TRILHA_JSON:-null},
 "coletor": ${E_COL_JSON:-null}${E_ESC_JSON}${E_FAT_JSON}${E_REG_JSON}
}
EOF
}

montar_json_fatorial() {  # campos do execucao.json da matriz fatorial (nomes combinados com a analise)
    E_FAT_JSON=""
    [[ "${FATORIAL}" -eq 1 ]] || return 0
    E_FAT_JSON=",
 \"fusao\": $(json_str "${E_FUSAO}"),
 \"fusao_config\": ${E_FUSAO_CONFIG_JSON:-null},
 \"fusao_teto_s\": $(json_ou_null "${P[fusao_teto_s]:-}"),
 \"fusao_checagem\": ${E_FUSAO_CHEC_JSON:-null},
 \"t_vista_checagem_ns\": $(json_ou_null "${E_T_VISTA_CHEC}"),
 \"fusao_vista\": ${E_FUSAO_VISTA_JSON:-null},
 \"fusao_trilha\": ${E_FUSAO_TRILHA_JSON:-null},
 \"extensao_sha256\": $(json_str_ou_null "${EXT_SHA_LIDO}")"
    # o instante da fusao pela trilha; sem fusao na trilha (ou sem end), t_fusao_ns fica ausente
    [[ -z "${E_T_FUSAO}" ]] || E_FAT_JSON+=",
 \"t_fusao_ns\": ${E_T_FUSAO}"
}

fim_nominal_s() {  # inj_inicio_offset_s + f*_dur_s (o fim da falha pelo plano, nao pelo end do injetor)
    [[ -n "${E_DISP_MS}" && -n "${E_ANC_MS}" && "${E_FALHA}" != none ]] || return 0
    ms_para_s $(( E_DISP_MS - E_ANC_MS + P[${E_FALHA,,}_dur_s] * 1000 ))
}

gravar_checagem() {  # gravar_checagem <dir> <veredito> : motivos em E_MOTIVOS, avisos em E_AVISOS
    local d="$1" v="$2" fus=""
    # com a matriz fatorial, a variante da regra de fusao no fim (mesmo formato de linha unica)
    [[ "${FATORIAL}" -eq 0 ]] || fus=", \"fusao\": $(json_str "${E_FUSAO}")"
    printf '{"i": %s, "fase": %s, "celula": %s, "bloco": %s, "braco": %s, "veredito": %s, "motivos": %s, "avisos": %s%s}\n' \
        "${E_I}" "$(json_str "${FASE}")" "$(json_str "${E_CEL}")" "$(json_str "${E_BLOCO}")" "$(json_str "${E_BRACO}")" \
        "$(json_str "${v}")" "$(json_lista "${E_MOTIVOS[@]}")" \
        "$(json_lista "${E_AVISOS[@]}")" "${fus}" > "${d}/checagem.json"
}

instante_efetivo_f1() {  # como no runner: parada e reinicio do no do F1 pelo podman, relativos a ancora
    local rc=0 fim="" ini="" pj="null" rj="null" no="${P[f1_no]}"
    fim="$(podman_campo '{{.State.FinishedAt.UnixMilli}}' "${no}")" || rc=$?
    if [[ "${rc}" -eq 0 && "${fim}" =~ ^[0-9]+$ ]]; then pj="$(ms_para_s $(( fim - E_ANC_MS )))"; fi
    rc=0; ini="$(podman_campo '{{.State.StartedAt.UnixMilli}}' "${no}")" || rc=$?
    if [[ "${rc}" -eq 0 && "${ini}" =~ ^[0-9]+$ ]]; then rj="$(ms_para_s $(( ini - E_ANC_MS )))"; fi
    E_FALHA_EF="{\"f1_parado_desde_ancora_s\":${pj},\"f1_reiniciado_desde_ancora_s\":${rj}}"
}

disparar_injecao() {
    local d="$1" rc=0 dur unit
    E_DISP_MS="$(agora_ms)"
    E_OFFSET="$(ms_para_s $(( E_DISP_MS - E_ANC_MS )))"
    case "${E_FALHA}" in
        F1)
            bash "${INJ_CRASH}" --node "${P[f1_no]}" --duration "${P[f1_dur_s]}" --marker "${d}/marcadores.txt" \
                > "${d}/injetor.log" 2>&1 &
            INJ_PID=$!; F1_ATIVA=1 ;;
        F2|F4)
            if [[ "${E_FALHA}" == F2 ]]; then dur="${P[f2_dur_s]}"; else dur="${P[f4_dur_s]}"; fi
            unit="tcc-heal-cs-${E_I}"
            if [[ "${E_FALHA}" == F2 ]]; then
                sudo systemd-run --quiet --unit="${unit}" --on-active="$(( dur + DEADMAN_MARGEM_S ))s" \
                    --timer-property="${DEADMAN_PRECISAO}" --setenv=PODMAN="${PODMAN}" --working-directory="${REPO_DIR}" \
                    bash "${INJ_PART}" --heal --minority "${P[f2_no]}" "${INJ_NOS[@]}" "${PART_METADE[@]}" > "${d}/deadman.log" 2>&1 || rc=$?
            else
                sudo systemd-run --quiet --unit="${unit}" --on-active="$(( dur + DEADMAN_MARGEM_S ))s" \
                    --timer-property="${DEADMAN_PRECISAO}" --setenv=PODMAN="${PODMAN}" --working-directory="${REPO_DIR}" \
                    bash "${INJ_DEGR}" --heal "${INJ_NOS[@]}" > "${d}/deadman.log" 2>&1 || rc=$?
            fi
            if [[ "${rc}" -ne 0 ]]; then
                E_DEADMAN="{\"unit\":$(json_str "${unit}"),\"armado\":false,\"rc\":${rc}}"
                E_INFRA_STOP=6; E_MOTIVOS+=("infra: dead-man ${unit} nao armou (systemd-run rc=${rc}); falha nao aplicada")
                parar_carga; return 0
            fi
            DEADMAN_UNIT="${unit}"; REDE_ATIVA="${E_FALHA}"
            E_DEADMAN="{\"unit\":$(json_str "${unit}"),\"armado\":true,\"on_active_s\":$(( dur + DEADMAN_MARGEM_S )),\"precisao\":$(json_str "${DEADMAN_PRECISAO}")}"
            if [[ "${E_FALHA}" == F2 ]]; then
                bash "${INJ_PART}" --minority "${P[f2_no]}" --duration "${dur}" --marker "${d}/marcadores.txt" \
                    "${INJ_NOS[@]}" "${PART_METADE[@]}" > "${d}/injetor.log" 2>&1 &
            else
                bash "${INJ_DEGR}" --target "${P[f4_no]}" --severity "${P[f4_severidade]}" --direction "${P[f4_direcao]}" \
                    --duration "${dur}" --marker "${d}/marcadores.txt" "${INJ_NOS[@]}" > "${d}/injetor.log" 2>&1 &
            fi
            INJ_PID=$! ;;
        F3) disparar_f3 "${d}" || return 0 ;;
    esac
    INJ_ESTADO=rodando
    log "exec i=${E_I}: ${E_FALHA} disparada a +${E_OFFSET} s da ancora"
}

marcar_f3() {  # marcar_f3 <dir> <start|end>: o inject-jitter.sh nao grava marcadores; o orquestrador grava, no formato deles
    local rc=0
    printf 'fault=F3 node=%s event=%s t_epoch_ns=%s\n' "${P[f3_no]}" "$2" "$(date +%s%N)" >> "$1/marcadores.txt" 2>/dev/null || rc=$?
    F3_MARCA="$2"
    if [[ "${rc}" -ne 0 ]]; then
        E_MOTIVOS+=("infra: marcador F3 event=$2 nao gravado em $1/marcadores.txt (rc=${rc}); sem ele as fases da execucao ficam erradas")
        log "AVISO: marcador F3 event=$2 nao gravado (rc=${rc})"
    fi
}

disparar_f3() {  # disparar_f3 <dir>: dead-man antes do netem (como no run-rebaseline.sh), start, inject-jitter.sh real
    local d="$1" rc=0 no="${P[f3_no]}" dur="${P[f3_dur_s]}" unit="tcc-heal-cs-${E_I}" out=""
    if ! PID_ALVO="$(pid_de "${no}")"; then
        E_INFRA_STOP=6; E_MOTIVOS+=("infra: PID de ${no} nao resolvido antes da F3"); parar_carga; INJ_ESTADO=feita; return 1
    fi
    # uma falha por execucao: o cleanup do inject-jitter.sh apaga a raiz que houver no no, inclusive a de F2/F4; so o
    # no do F3 importa aqui (o K1 ja viu os tres), e uma leitura so atrasa o disparo menos que o residuo_rede inteiro
    out="$(sudo "${NSENTER_BIN}" -t "${PID_ALVO}" -n "${TC_BIN}" qdisc show dev "${IFACE}" 2>&1)" || rc=$?
    if [[ "${rc}" -ne 0 || "${out}" == *netem* || "${out}" == *clsact* || "${out}" == *"prio 1:"* ]]; then
        E_INFRA_STOP=6
        E_MOTIVOS+=("infra: raiz de ${no} ocupada ou ilegivel antes da F3 (tc rc=${rc}: ${out//$'\n'/; }); F3 nao aplicada (F3 exclui F2 e F4 no mesmo no)")
        parar_carga; INJ_ESTADO=feita; return 1
    fi
    rc=0
    sudo systemd-run --quiet --unit="${unit}" --on-active="$(( dur + DEADMAN_MARGEM_S ))s" \
        --timer-property="${DEADMAN_PRECISAO}" "${NSENTER_BIN}" -t "${PID_ALVO}" -n "${TC_BIN}" qdisc del dev "${IFACE}" root \
        > "${d}/deadman.log" 2>&1 || rc=$?
    if [[ "${rc}" -ne 0 ]]; then
        E_DEADMAN="{\"unit\":$(json_str "${unit}"),\"armado\":false,\"rc\":${rc}}"
        E_INFRA_STOP=6; E_MOTIVOS+=("infra: dead-man ${unit} nao armou (systemd-run rc=${rc}); netem nao aplicado")
        parar_carga; INJ_ESTADO=feita; return 1
    fi
    DEADMAN_UNIT="${unit}"; REDE_ATIVA=F3
    E_DEADMAN="{\"unit\":$(json_str "${unit}"),\"armado\":true,\"on_active_s\":$(( dur + DEADMAN_MARGEM_S )),\"precisao\":$(json_str "${DEADMAN_PRECISAO}"),\"pid\":${PID_ALVO}}"
    # o disparo do F3 e o lancamento do injetor (E_DISP_MS do runner do rebaseline)
    E_DISP_MS="$(agora_ms)"; E_OFFSET="$(ms_para_s $(( E_DISP_MS - E_ANC_MS )))"
    marcar_f3 "${d}" start
    bash "${INJ_JITTER}" --node "${no}" --iface "${IFACE}" --delay "${P[f3_delay_ms]}ms" --jitter "${P[f3_jitter_ms]}ms" \
        --distribution "${P[f3_distribuicao]}" --duration "${dur}" > "${d}/injetor.log" 2>&1 &
    INJ_PID=$!
    NETEM_AMOSTRA_MS=$(( E_DISP_MS + NETEM_EFETIVA_MS )); NETEM_ESTADO=pendente
    return 0
}

amostra_netem_f3() {  # netem na raiz do no do F3 a +2 s do disparo; sem netem, recusa
    local rc=0 out="" netem=false agora re='qdisc netem [0-9a-f]+: root'
    out="$(sudo "${NSENTER_BIN}" -t "${PID_ALVO}" -n "${TC_BIN}" qdisc show dev "${IFACE}" 2>&1)" || rc=$?
    agora="$(agora_ms)"
    if [[ "${rc}" -eq 0 && "${out}" =~ ${re} ]]; then netem=true; fi
    NETEM_ESTADO=feita
    E_FALHA_EF="{\"netem_efetiva\":{\"apos_disparo_s\":$(( NETEM_EFETIVA_MS / 1000 )),\"desde_disparo_s\":$(ms_para_s $(( agora - E_DISP_MS ))),\"offset_s\":$(ms_para_s $(( agora - E_ANC_MS ))),\"netem\":${netem},\"rc\":${rc},\"saida\":$(json_str "${out}")}}"
    if [[ "${netem}" != true ]]; then
        E_RECUSAS+=("F3 sem netem em ${P[f3_no]} a +$(( NETEM_EFETIVA_MS / 1000 )) s do disparo (tc rc=${rc}; recusa, B-40 secao 4.3)")
        log "exec i=${E_I}: F3 sem netem na raiz de ${P[f3_no]} a +$(ms_para_s $(( agora - E_DISP_MS ))) s do disparo"
    fi
}

concluir_injecao() {
    local rc=0 seguem
    wait "${INJ_PID}" || rc=$?
    E_INJ_SAIDA_MS="$(agora_ms)"   # no laco, a saida e vista na volta seguinte (passo de POLL_S)
    E_IEXIT="${rc}"; INJ_PID=""; INJ_ESTADO=feita
    log "exec i=${E_I}: injetor saiu com ${rc}"
    if [[ "${E_FALHA}" == F1 ]]; then
        F1_ATIVA=0; seguem="${EXITS_F1_SEGUEM}"
        instante_efetivo_f1
        # o exit do inject-crash.sh nao prova a volta do no; a REST prova
        VOLTA_ESTADO=esperando; VOLTA_T0="$(agora_ms)"; VOLTA_PROX=0
    else
        seguem="${EXITS_REDE_SEGUEM}"
        if [[ "${E_FALHA}" == F3 ]]; then
            seguem="${EXITS_F3_SEGUEM}"
            marcar_f3 "${E_DIR}" end
            # o injetor saiu antes da conferencia de +2 s: o netem ja saiu com ele
            if [[ "${NETEM_ESTADO}" == pendente ]]; then amostra_netem_f3; fi
        fi
        local residual=false extra=false
        if residuo_rede; then
            extra=true
            log "exec i=${E_I}: resto de rede depois do injetor (${RESIDUO}); --heal uma vez"
            curar_rede || residual=true
        fi
        E_REDE_POS="{\"residuo\":${residual},\"heal_extra\":${extra},\"onde\":$(json_str "${RESIDUO}")}"
        if [[ "${residual}" == true ]]; then
            E_INFRA_STOP=6; E_MOTIVOS+=("infra: resto de rede (${RESIDUO}) que o --heal nao removeu; dead-man ${DEADMAN_UNIT} mantido")
            parar_carga; return 0
        fi
        REDE_ATIVA=""
        if ! desarmar_deadman; then
            E_INFRA_STOP=6; E_MOTIVOS+=("infra: dead-man ${DEADMAN_UNIT} nao desarmou"); parar_carga; return 0
        fi
    fi
    if [[ "${seguem}" != *" ${E_IEXIT} "* ]]; then
        if [[ "${E_FALHA}" == F3 && "${E_IEXIT}" -eq 5 ]] && alvo_rede_parado; then
            # o no do F3 parou (AC-5) entre a guarda e a sonda do injetor: o netem nao entrou, nao e o kernel
            E_RECUSAS+=("injetor F3 saiu com 5 com ${ALVO_REDE} parado: o netem nao entrou (recusa)")
        else
            E_INFRA_STOP=6; E_MOTIVOS+=("infra: injetor ${E_FALHA} saiu com ${E_IEXIT} (so${seguem}seguem)")
            parar_carga
        fi
    elif [[ "${E_FALHA}" == F3 && "${E_IEXIT}" -eq 0 ]] && alvo_rede_parado; then
        # no F3, o AC-5 parou o no sob o netem; o netns foi junto e o inject-jitter.sh sai com 0 (a remocao falha
        # em silencio). A pos-checagem confere o AC-5 APLICADA no no
        E_INJ_PARADO="${ALVO_REDE}"
        log "exec i=${E_I}: injetor F3 saiu com 0 com ${E_INJ_PARADO} parado; pendente ate a pos-checagem (AC-5?)"
    elif [[ ( "${E_FALHA}" == F2 || "${E_FALHA}" == F4 ) && ( "${E_IEXIT}" -eq 1 || "${E_IEXIT}" -eq 6 ) ]] && alvo_rede_parado; then
        # o AC-5 do braco B pode parar o no da falha antes do fim da janela; o injetor real sai com 1
        # (F2: contadores lidos pelo nsenter com o PID morto, sob pipefail) ou 6 (F4: contadores zerados). A decisao
        # fica para a pos-checagem, que confere a linha de fim e a trilha
        E_INJ_PARADO="${ALVO_REDE}"
        log "exec i=${E_I}: injetor ${E_FALHA} saiu com ${E_IEXIT} com ${E_INJ_PARADO} parado; pendente ate a pos-checagem (AC-5?)"
    elif [[ "${E_IEXIT}" -ne 0 ]]; then
        E_RECUSAS+=("injetor ${E_FALHA} saiu com ${E_IEXIT} (recusa, como o K6 do rebaseline)")
    fi
}

alvo_rede_parado() {  # o no da F2/F4 esta fora de running, ou ja foi religado na linha de fim (AC-5 ou outro parado)
    local est
    ALVO_REDE="${P[${E_FALHA,,}_no]}"
    [[ "${ALVO_REDE}" == "${E_RELIG_NO:-}" ]] && return 0
    [[ "${E_RELIG_OUTROS}" == *" ${ALVO_REDE} "* ]] && return 0
    est="$(podman_campo '{{.State.Status}}' "${ALVO_REDE}")" || est="?"
    [[ "${est}" != running ]]
}

amostra_volta_f1() {
    local agora
    amostra_saude
    agora="$(agora_ms)"
    if [[ "${AM_OK}" -eq 1 ]]; then
        VOLTA_ESTADO=ok
        E_VOLTA_F1="{\"ok\":true,\"espera_s\":$(ms_para_s $(( agora - VOLTA_T0 ))),\"metodo\":\"REST (P-35)\"}"
        log "exec i=${E_I}: ${P[f1_no]} de volta (${NOS_N} HEALTHY pela REST) em $(ms_para_s $(( agora - VOLTA_T0 ))) s"
        reaplicar_log "${P[f1_no]}" volta-f1
    elif [[ $(( agora - VOLTA_T0 )) -ge $(( VOLTA_TIMEOUT_S * 1000 )) ]]; then
        VOLTA_ESTADO=falhou
        E_VOLTA_F1="{\"ok\":false,\"espera_s\":$(ms_para_s $(( agora - VOLTA_T0 ))),\"metodo\":\"REST (P-35)\",\"ultima\":${AM_JSON}}"
        E_INFRA_STOP=10; E_MOTIVOS+=("infra: ${P[f1_no]} nao voltou a ${NOS_N} HEALTHY pela REST em ${VOLTA_TIMEOUT_S} s depois do F1 (P-35; parada (e))")
        parar_carga
    else
        VOLTA_PROX=$(( agora + VOLTA_PERIODO_S * 1000 ))
    fi
}

religar_parados() {  # religar_parados <no a ignorar|"">: podman start de cada no fora de running; lista em PARADOS
    local n est rc
    PARADOS=""
    for n in ${NOS}; do
        [[ "${n}" == "$1" ]] && continue
        # o no de um F1 em curso esta parado pelo inject-crash.sh, que o religa e grava o end; nao e desvio
        if [[ "${F1_ATIVA}" -eq 1 && "${n}" == "${P[f1_no]}" ]]; then
            log "exec i=${E_I}: ${n} parado pelo F1 ainda em curso; o inject-crash.sh o religa"
            continue
        fi
        est="$(podman_campo '{{.State.Status}}' "${n}")" || est="?"
        [[ "${est}" != running ]] || continue
        PARADOS+="${PARADOS:+,}${n}"; E_RELIG_OUTROS+=" ${n} "
        rc=0; ${PODMAN} start "${n}" >> "${E_DIR}/religamento.log" 2>&1 || rc=$?
        [[ "${rc}" -eq 0 ]] || E_INFRAS+=("religamento: podman start ${n} saiu com ${rc}")
    done
}

tratar_sinal_fim() {  # tratar_sinal_fim <alvo>: religa o no parado pelo AC-5
    local alvo="$1" no rc=0 t0
    E_SINAL_MS="$(agora_ms)"; E_SINAL_ALVO="${alvo}"
    if [[ "${alvo}" != "-" ]]; then
        if no="$(no_do_rotulo "${alvo}")"; then
            t0="$(agora_ms)"
            ${PODMAN} start "${no}" > "${E_DIR}/religamento.log" 2>&1 || rc=$?
            E_RELIG_NO="${no}"
            E_RELIG_JSON="{\"alvo\":$(json_str "${alvo}"),\"no\":$(json_str "${no}"),\"podman_start_ms\":${t0},\"podman_start_rc\":${rc},\"duracao_ms\":$(( $(agora_ms) - t0 ))}"
            [[ "${rc}" -eq 0 ]] || E_INFRAS+=("religamento: podman start ${no} saiu com ${rc}")
        else
            E_INFRAS+=("religamento: alvo do AC-5 '${alvo}' nao corresponde a nenhuma URL de --admin")
        fi
    fi
    # um no parado sem AC-5 APLICADA (por exemplo, AC-5 FALHOU que parou o no) e desvio; religa
    religar_parados "${E_RELIG_NO:-}"
    [[ -z "${PARADOS}" ]] || E_INFRAS+=("no(s) parado(s) no fim da carga sem AC-5 APLICADA na linha de fim: ${PARADOS} (religado(s); O8 da V-W2a)")
    E_SINAL_JSON="{\"recebido_ms\":${E_SINAL_MS},\"ac5_alvo\":$(json_str "${alvo}"),\"outros_parados\":$(json_str_ou_null "${PARADOS}")}"
    log "exec i=${E_I}: linha de fim da carga (ac5_alvo=${alvo})${E_RELIG_NO:+; podman start ${E_RELIG_NO}}"
}

leitor_stdout() {  # stdin: saida do programa; stdout: eventos (FIFO em memoria); o log vai a disco por outro processo
    local l catpid
    exec 3> >(cat >> "$1")
    catpid=$!
    while IFS= read -r l || [[ -n "${l}" ]]; do
        if [[ "${l}" =~ ${ANCORA_RE} ]]; then printf 'ANCORA %s %s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"; fi
        if [[ "${l}" =~ ${SINAL_RE} ]]; then printf 'SINAL %s\n' "${BASH_REMATCH[3]}"; fi
        printf '%s\n' "${l}" >&3
    done
    exec 3>&-
    # o stdout.log so esta completo quando o cat sai; o EOF vai depois, e o MANIFEST vem depois do EOF
    wait "${catpid}" 2>/dev/null || true
    printf 'EOF\n'
}

conferir_meta() {  # conferir_meta <decisoes>: braco certo e, no B, que ele atua
    # a TrilhaJsonl grava por uma thread com fila, entao a meta pode chegar ao disco depois da ancora (disco lento,
    # o caso h4). Exit 4 (trilha ausente ou primeira linha ilegivel): nova leitura a cada META_PERIODO_S ate
    # META_PRAZO_S contados da primeira. Ainda 4: a carga e parada e a execucao vira DESCARTADA-INFRA, mas a fase
    # segue (disco lento nao e erro de configuracao). Qualquer outro exit (5, recusa; 2, uso) para a fase com 6.
    local rc out t0 leituras=0 reg=()
    t0="$(agora_ms)"
    # com AR ou AE na fila, o campo regravacao da meta (ligado com o prazo no AR e no AE, desligado nos outros)
    if [[ "${TEM_AR}" -eq 1 || "${TEM_AE}" -eq 1 ]]; then
        reg=(--regravacao off)
        if [[ "${E_BRACO}" == "${BRACO_REGRAVA}" ]]; then
            reg=(--regravacao "${P[regravar_logout_ms]}")
            [[ "${TEM_AE}" -eq 0 ]] || reg+=(--regravacao-modo completa)   # com AE na fila, o AR sem o modo
        fi
        # o AE com regravacao.modo = "enxuta"
        [[ "${E_BRACO}" != "${BRACO_ENXUTA}" ]] || reg=(--regravacao "${P[regravar_logout_ms]}" --regravacao-modo enxuta)
    fi
    while :; do
        rc=0; out=""; leituras=$(( leituras + 1 ))
        # com braco active na fase (TEM_B), a meta de todos os bracos exige acao_p1 = AC-7
        out="$(py "${CONFERIR}" meta --decisoes "$1" --braco "$([[ "${E_CTL}" == active ]] && echo B || echo A)" --param-sha256 "${CTRL_SHA}" --exigir-p2-desabilitada $([[ "${TEM_B}" -eq 1 ]] && echo --exigir-acao-p1 AC-7) "${reg[@]}")" || rc=$?
        [[ "${rc}" -eq 4 && $(( $(agora_ms) - t0 )) -lt $(( META_PRAZO_S * 1000 )) ]] || break
        dormir "${META_PERIODO_S}"
    done
    E_META="${out//$'\n'/ }"
    E_REG_META="$(awk -F'\t' '$1 == "regravacao" && $2 != "-" {print $2; exit}' <<< "${out}")"
    if [[ "${rc}" -eq 0 ]]; then
        [[ "${leituras}" -eq 1 ]] || log "exec i=${E_I}: meta da trilha lida na leitura ${leituras} (exit 4 antes; I-1)"
    elif [[ "${rc}" -eq 4 ]]; then
        E_MOTIVOS+=("infra: meta da trilha ausente ou ilegivel ${META_PRAZO_S} s depois da ancora (exit 4, ${leituras} leituras): ${E_META}")
        log "exec i=${E_I}: meta da trilha ausente ou ilegivel depois de ${leituras} leituras em ${META_PRAZO_S} s: ${E_META}; parando a carga (a fase segue)"
        parar_carga
    else
        E_INFRA_STOP=6; E_MOTIVOS+=("infra: meta da trilha recusada (exit ${rc}): ${E_META}")
        log "exec i=${E_I}: meta recusada: ${E_META}; parando a carga"
        parar_carga
    fi
}

rodar_carga() {  # lanca o programa, le os eventos e conduz a falha; volta quando o stdout fecha
    local d="$1" scratch="$2" ev tipo agora
    rm -f "${d}/.java.fifo" "${d}/.eventos.fifo" "${d}/.carga.fifo"
    mkfifo "${d}/.java.fifo" "${d}/.eventos.fifo" "${d}/.carga.fifo"
    exec {EV_FD}<> "${d}/.eventos.fifo"
    exec {GATE_FD}<> "${d}/.carga.fifo"   # leitura e escrita: a escrita do portao nunca bloqueia
    leitor_stdout "${d}/stdout.log" < "${d}/.java.fifo" > "${d}/.eventos.fifo" &
    LPID=$!
    E_LANC_MS="$(agora_ms)"; E_LANC_UTC="$(iso_ms "${E_LANC_MS}")"
    log "exec i=${E_I}: lancando a carga (${CMD_MASC[*]}); o programa sai do portao depois da primeira amostra do coletor"
    # o timeout roda o portao (bash que le o FIFO e faz exec do programa, com o mesmo PID); CMD[0..3] e o
    # "timeout -k K T" do montar_cmd, e o resto e a linha do programa, a mesma do execucao.json
    "${CMD[@]:0:4}" bash -c "${PORTAO_SH}" "${d}/.carga.fifo" "${CMD[@]:4}" > "${d}/.java.fifo" 2>&1 &
    WPID=$!
    iniciar_coletor "${d}"
    liberar_carga
    INJ_ESTADO=pendente; VOLTA_ESTADO=""; local fim_stdout=0
    while [[ "${fim_stdout}" -eq 0 ]]; do
        # Eventos ja disponiveis: read -t 0 so testa (nao le); a leitura da linha disponivel bloqueia ate o '\n', que o
        # leitor escreve junto. A espera entre as voltas e o dormir (sleep & wait), o padrao do runner do rebaseline:
        # o SIGTERM chega no wait e o trap roda. Com read -t 0,2 esperando no FIFO, o bash do Git Bash caiu com SIGSEGV
        # ao receber o SIGTERM, e a leitura vencida no meio da linha perdia o evento.
        while [[ "${fim_stdout}" -eq 0 ]] && IFS= read -r -t 0 -u "${EV_FD}" 2>/dev/null; do
            ev=""
            IFS= read -r -u "${EV_FD}" ev || break
            tipo="${ev%% *}"
            case "${tipo}" in
                ANCORA)
                    if [[ -z "${E_ANC_MS}" ]]; then
                        E_ANC_MS="$(agora_ms)"; E_ANC_UTC="$(iso_ms "${E_ANC_MS}")"
                        read -r _t _w ini tot <<< "${ev}"
                        local f1p=null
                        [[ "${E_FALHA}" != F1 ]] || f1p=$(( P[inj_offset_s] + P[f1_dur_s] ))
                        E_JANELA_H4="{\"ini_desde_ancora_s\":${ini},\"fim_desde_ancora_s\":${tot},\"f1_reinicio_padrao_desde_ancora_s\":${f1p}}"
                        log "exec i=${E_I}: ancora a +$(ms_para_s $(( E_ANC_MS - E_LANC_MS ))) s do lancamento (medicao +${ini}..+${tot} s)"
                        # sem controlador nao ha trilha de decisoes nem meta
                        [[ "${E_CTL}" == off ]] || conferir_meta "${scratch}/decisoes-rep-001.jsonl"
                    fi ;;
                SINAL) tratar_sinal_fim "${ev#SINAL }" ;;
                EOF) fim_stdout=1 ;;
            esac
        done
        agora="$(agora_ms)"
        if [[ -z "${E_ANC_MS}" && -z "${E_SEM_ANCORA}" && $(( agora - E_LANC_MS )) -ge $(( ANCORA_TIMEOUT_S * 1000 )) ]]; then
            E_SEM_ANCORA=1; E_RECUSAS+=("sem ancora em ${ANCORA_TIMEOUT_S} s"); log "exec i=${E_I}: sem ancora; parando a carga"
            parar_carga
        fi
        # sem injecao numa carga que o orquestrador ja parou (E_PAROU: meta que nao chegou, sem E_INFRA_STOP)
        if [[ -n "${E_ANC_MS}" && "${E_FALHA}" != none && "${INJ_ESTADO}" == pendente && -z "${E_INFRA_STOP}" \
              && -z "${E_PAROU}" && "${agora}" -ge $(( E_ANC_MS + P[inj_offset_s] * 1000 )) ]]; then
            if [[ "${E_FALHA}" != F1 ]]; then
                guarda_netns "${P[${E_FALHA,,}_no]}" || { E_INFRA_STOP=6; E_MOTIVOS+=("infra: guarda de netns antes da ${E_FALHA}"); parar_carga; INJ_ESTADO=feita; }
            fi
            [[ "${INJ_ESTADO}" != pendente ]] || disparar_injecao "${d}"
        fi
        if [[ "${E_FALHA}" == F3 && "${NETEM_ESTADO}" == pendente && "${INJ_ESTADO}" == rodando && "${agora}" -ge "${NETEM_AMOSTRA_MS}" ]]; then
            amostra_netem_f3
        fi
        if [[ "${INJ_ESTADO}" == rodando ]] && ! kill -0 "${INJ_PID}" 2>/dev/null; then concluir_injecao; fi
        if [[ "${VOLTA_ESTADO}" == esperando && "${agora}" -ge "${VOLTA_PROX}" ]]; then amostra_volta_f1; fi
        [[ "${fim_stdout}" -eq 1 ]] || dormir "${POLL_S}"
    done
    local rc=0
    wait "${WPID}" || rc=$?
    E_WEXIT="${rc}"; WPID=""
    # 124: o timeout mandou o SIGTERM no teto; 137 sem parada pedida: SIGKILL do timeout (teto + K)
    if [[ "${rc}" -eq 124 || ( "${rc}" -eq 137 && -z "${E_PAROU}" ) ]]; then E_TETO=true; fi
    # carga que terminou sem a ancora antes do prazo de 120 s: tambem e recusa "sem ancora" (como no rebaseline)
    if [[ -z "${E_ANC_MS}" && -z "${E_SEM_ANCORA}" ]]; then E_SEM_ANCORA=1; E_RECUSAS+=("sem ancora (a carga terminou antes)"); fi
    wait "${LPID}" 2>/dev/null || true
    LPID=""
    exec {EV_FD}>&-
    EV_FD=""
    rm -f "${d}/.java.fifo" "${d}/.eventos.fifo" "${d}/.carga.fifo"
    if [[ "${INJ_ESTADO}" == rodando ]]; then concluir_injecao; fi
    while [[ "${VOLTA_ESTADO}" == esperando ]]; do amostra_volta_f1; [[ "${VOLTA_ESTADO}" != esperando ]] || dormir "${VOLTA_PERIODO_S}"; done
    parar_coletor
    E_FIM_UTC="$(iso_ms "$(agora_ms)")"
    log "exec i=${E_I}: carga saiu com ${E_WEXIT}$([[ "${E_TETO}" == true ]] && echo " (teto estourado)")"
}

iniciar_coletor() {  # energia estimada: collect-resources.sh durante a carga, com a JVM do programa
    # comeca antes da carga, com o PID do portao (que vira a JVM no exec), e espera a primeira amostra
    local d="$1" jpid="" k t0 agora l="" n=0 t_am="" motivo=""
    t0="$(agora_ms)"
    for ((k = 0; k < 40; k++)); do   # o filho do timeout aparece logo depois do fork (ate 2 s)
        jpid="$(pgrep -P "${WPID}" 2>/dev/null | head -1)" || jpid=""
        [[ -z "${jpid}" ]] || break
        dormir "${COLETOR_PERIODO_S}"
    done
    if [[ -n "${jpid}" ]]; then
        PODMAN="${PODMAN}" bash "${COLETOR}" --saida "${d}" --rep 1 --containers "${NOS}" --pid "workload=${jpid}" \
            > "${d}/coletor.log" 2>&1 &
    else
        E_AVISOS+=("coletor sem a JVM do programa (pgrep -P ${WPID} vazio)")
        PODMAN="${PODMAN}" bash "${COLETOR}" --saida "${d}" --rep 1 --containers "${NOS}" > "${d}/coletor.log" 2>&1 &
    fi
    COL_PID=$!
    # a primeira amostra e a segunda linha completa do recursos-rep-001.csv (contrato recursos/1: cabecalho e depois
    # as fontes de um ciclo, todas com o mesmo t_epoch_ns, numa escrita so)
    while :; do
        if [[ -f "${d}/recursos-rep-001.csv" ]]; then
            n="$(wc -l < "${d}/recursos-rep-001.csv" 2>/dev/null | tr -d ' ')" || n=0
            if [[ "${n}" =~ ^[0-9]+$ && "${n}" -ge 2 ]]; then
                l="$(sed -n '2{p;q}' "${d}/recursos-rep-001.csv" 2>/dev/null)" || l=""
                t_am="${l%%,*}"; [[ "${t_am}" =~ ^[0-9]+$ ]] || { t_am=""; motivo="primeira linha do CSV ilegivel"; }
                break
            fi
        fi
        if ! kill -0 "${COL_PID}" 2>/dev/null; then motivo="coletor saiu antes da primeira amostra (coletor.log)"; break; fi
        agora="$(agora_ms)"
        if [[ $(( agora - t0 )) -ge $(( COLETOR_PRAZO_S * 1000 )) ]]; then motivo="sem primeira amostra em ${COLETOR_PRAZO_S} s"; break; fi
        dormir "${COLETOR_PERIODO_S}"
    done
    E_COL_PRIMEIRA_NS="${t_am}"; E_COL_MOTIVO="${motivo}"; E_COL_PID="${jpid}"; E_COL_ESPERA_MS=$(( $(agora_ms) - t0 ))
    if [[ -n "${motivo}" ]]; then
        E_AVISOS+=("coletor: ${motivo}; a carga foi liberada sem a amostra antes dela")
        log "exec i=${E_I}: AVISO: coletor: ${motivo}; liberando a carga"
    else
        log "exec i=${E_I}: primeira amostra do coletor em t_epoch_ns=${t_am} ($(ms_para_s "${E_COL_ESPERA_MS}") s depois do lancamento do coletor)"
    fi
}
liberar_carga() {  # abre o portao: o programa comeca (exec) depois da primeira amostra do coletor
    local rc=0
    printf 'go\n' >&"${GATE_FD}" 2>/dev/null || rc=$?
    E_COL_LIBERADA_MS="$(agora_ms)"
    exec {GATE_FD}>&-; GATE_FD=""
    [[ "${rc}" -eq 0 ]] || E_AVISOS+=("portao da carga: escrita no FIFO saiu com ${rc}")
    E_COL_JSON="{\"pid_workload\":$(json_ou_null "${E_COL_PID}"),\"primeira_amostra_ns\":$(json_ou_null "${E_COL_PRIMEIRA_NS}"),\"carga_liberada_ms\":${E_COL_LIBERADA_MS},\"espera_ms\":${E_COL_ESPERA_MS},\"prazo_s\":${COLETOR_PRAZO_S},\"motivo\":$(json_str_ou_null "${E_COL_MOTIVO}")}"
}
parar_coletor() {
    [[ -n "${COL_PID}" ]] || return 0
    kill -TERM "${COL_PID}" 2>/dev/null || true
    wait "${COL_PID}" 2>/dev/null || true
    COL_PID=""
}

pos_execucao() {  # pos-checagem igual a pre: boot, StartedAt explicado, saude, residuo, camada 3, trilha
    local d="$1" n antes depois rc out rc_trilha=""
    [[ "$(ler_boot)" == "${BOOT}" ]] || E_MOTIVOS+=("infra: boot_id mudou durante a execucao")
    if [[ -z "${E_SINAL_MS}" ]]; then
        # sem a linha de fim ninguem religou o no de um AC-5; religa os parados, e a execucao vira
        # DESCARTADA-INFRA sem parar a fase (senao a saude abaixo falharia e a fase sairia com 10)
        religar_parados ""
        if [[ "${E_CTL}" == off ]]; then   # sem controlador nao ha linha de fim, e no parado no fim e desvio
            [[ -z "${PARADOS}" ]] || E_INFRAS+=("braco ${E_BRACO} (sem controlador): no(s) parado(s) ${PARADOS} no fim da carga, religado(s) pelo orquestrador")
        else
            [[ -z "${PARADOS}" ]] || E_INFRAS+=("sem a linha de fim da carga: no(s) parado(s) ${PARADOS} religado(s) pelo orquestrador (S3 da V-W6, como o O8 da V-W2a)")
        fi
    fi
    E_STARTED_POS="$(started_at)"
    for n in ${NOS}; do
        antes="$(sed -n "s/.*${n}=\([0-9?]*\).*/\1/p" <<< "${E_STARTED_PRE}")"
        depois="$(sed -n "s/.*${n}=\([0-9?]*\).*/\1/p" <<< "${E_STARTED_POS}")"
        if [[ "${antes}" != "${depois}" ]]; then
            if [[ ( "${E_FALHA}" == F1 && "${n}" == "${P[f1_no]}" ) || "${n}" == "${E_RELIG_NO:-}" ]]; then continue; fi
            # religado por religar_parados: ja tem o seu motivo
            [[ "${E_RELIG_OUTROS}" != *" ${n} "* ]] || continue
            E_MOTIVOS+=("infra: ${n} reiniciou sem F1 nem religamento (StartedAt ${antes} -> ${depois})")
        fi
    done
    if ! esperar_saude "${VOLTA_TIMEOUT_S}" "${VOLTA_PERIODO_S}"; then
        E_INFRA_STOP=10; E_MOTIVOS+=("infra: cluster sem ${NOS_N} HEALTHY ${VOLTA_TIMEOUT_S} s depois da execucao")
    fi
    if residuo_rede; then E_INFRA_STOP=6; E_MOTIVOS+=("infra: resto de rede depois da execucao (${RESIDUO})"); fi
    out="$(systemctl list-timers --all --no-legend 'tcc-heal-cs-*' 2>&1)" || true
    [[ -z "${out//[[:space:]]/}" ]] || { E_INFRA_STOP=6; E_MOTIVOS+=("infra: timer de dead-man sobrando: ${out}"); }
    camada3 pos || true
    E_CAM3_POS="${CAM3_JSON}"
    if [[ -n "${CAM3_DIVERGE}" ]]; then
        if [[ "${CAM3_CONFIG_DIVERGE}" -eq 1 ]]; then
            E_MOTIVOS+=("infra: camada 3 depois da execucao: configuracao de cache mudou (${CAM3_DIVERGE})")
        else
            E_AVISOS+=("camada 3 depois da execucao: ${CAM3_DIVERGE} (o cluster e recriado antes da proxima)")
        fi
    fi
    local t_fim="" t_lp="" t_inc="" t_mot=""
    if [[ "${E_CTL}" == off ]]; then
        # braco sem controlador: nao ha trilha de decisoes nem linha de fim (o programa so a escreve com controlador)
        E_TRILHA_JSON="{\"dispensada\":true,\"motivo\":\"braco ${E_BRACO} (controlador desligado): sem decisoes-rep-001.jsonl\"}"
        [[ ! -e "${d}/decisoes-rep-001.jsonl" ]] || E_MOTIVOS+=("infra: braco ${E_BRACO} com decisoes-rep-001.jsonl (o controlador nao estava desligado?)")
    elif [[ -f "${d}/decisoes-rep-001.jsonl" ]]; then
        rc=0; out="$(py "${CONFERIR}" trilha --decisoes "${d}/decisoes-rep-001.jsonl" \
            --sinal-alvo "${E_SINAL_ALVO:--}")" || rc=$?
        printf '%s\n' "${out}" > "${d}/trilha-ac5.txt"
        rc_trilha="${rc}"
        case "${rc}" in
            0) [[ "${out}" == *$'ac5_falhou_executada	0'* ]] || E_AVISOS+=("AC-5 FALHOU executado na trilha (O8 da V-W2a): $(grep ac5_falhou_alvos <<< "${out}")") ;;
            5) E_MOTIVOS+=("infra: trilha e linha de fim da carga discordam sobre o AC-5: ${out//$'\n'/ }") ;;
            *) E_MOTIVOS+=("infra: trilha ilegivel (exit ${rc})") ;;
        esac
        # AC-7 que termina ativo (reversao que falhou) e aviso, nao descarte: a trilha o explica,
        # o cluster e recriado antes da proxima execucao e a analise tira Delta_conv e divergencia desta execucao
        # (comparar_bracos.py, resumo_ac7); descartar tiraria do braco ativo justamente as falhas do controlador
        if [[ "${out}" == *$'ac7_ativa_no_fim\tsim'* ]]; then
            E_AVISOS+=("AC-7 ativo no fim (sem reversao executada com sucesso; $(grep -E '^(trilha_ac7|ac7_desfazer)' <<< "${out}" | tr '\t\n' '= ' | sed 's/ *$//')): Delta_conv e divergencia nao avaliaveis na analise")
        fi
        if [[ "${rc}" -eq 0 || "${rc}" -eq 5 ]]; then
            t_fim="$(awk -F'\t' '$1 == "fim" {print $2; exit}' <<< "${out}")"
            t_lp="$(awk -F'\t' '$1 == "linhas_perdidas" {print $2; exit}' <<< "${out}")"
            t_inc="$(awk -F'\t' '$1 == "trilha_incompleta" {print $2; exit}' <<< "${out}")"
            t_mot="$(awk -F'\t' '$1 == "trilha_incompleta_motivo" {print $2; exit}' <<< "${out}")"
            [[ "${t_mot}" != "-" ]] || t_mot=""
            [[ -n "${t_inc}" ]] || { t_inc=sim; t_mot="a conferencia da trilha nao disse se ela esta completa"; }
        else
            t_inc=sim; t_mot="trilha ilegivel (exit ${rc})"
        fi
    else
        E_RECUSAS+=("sem decisoes-rep-001.jsonl")
        t_inc=sim; t_mot="sem a trilha de decisoes (decisoes-rep-001.jsonl)"
    fi
    # trilha sem fim ou com linhas perdidas; com --exigir-trilha-completa, recusa de infraestrutura
    if [[ "${E_CTL}" != off ]]; then
        E_TRILHA_INC=false; [[ "${t_inc}" == nao ]] || E_TRILHA_INC=true
        E_TRILHA_JSON="{\"fim\":$([[ "${t_fim}" == sim ]] && echo true || echo false),\"linhas_perdidas\":$([[ "${t_lp}" =~ ^[0-9]+$ ]] && echo "${t_lp}" || echo null),\"motivo\":$(json_str_ou_null "${t_mot}"),\"exigir_completa\":$([[ "${EXIGIR_TRILHA}" -eq 1 ]] && echo true || echo false)}"
        if [[ "${E_TRILHA_INC}" == true ]]; then
            if [[ "${EXIGIR_TRILHA}" -eq 1 ]]; then
                E_MOTIVOS+=("infra: trilha de decisoes incompleta (${t_mot}) com --exigir-trilha-completa (B-7 do B-40: o disco, nao o efeito, decide)")
            else
                E_AVISOS+=("trilha de decisoes incompleta (${t_mot}); marcada trilha_incompleta no execucao.json")
            fi
        fi
    fi
    [[ -n "${E_SINAL_MS}" || "${E_CTL}" == off ]] || E_RECUSAS+=("sem a linha de fim da carga")
    # regravacao do logout: os arquivos do programa (sem eles, a execucao nao mede o que a campanha mede)
    if [[ -n "${P[sonda_persistencia_ms]:-}" && ! -f "${d}/${ARQ_PERSISTENCIA}" ]]; then
        E_RECUSAS+=("sem ${ARQ_PERSISTENCIA} (sonda de persistencia ligada: --sonda-persistencia-ms ${P[sonda_persistencia_ms]})")
    fi
    # so a presenca do regravacoes-rep-001.csv e conferida, nao as colunas
    if braco_regrava "${E_BRACO}"; then   # AR e AE
        [[ -f "${d}/${ARQ_REGRAVACOES}" ]] || E_RECUSAS+=("sem ${ARQ_REGRAVACOES} (braco ${E_BRACO}: --controller-regravar-logout ${P[regravar_logout_ms]})")
    elif [[ -e "${d}/${ARQ_REGRAVACOES}" ]]; then
        E_MOTIVOS+=("infra: braco ${E_BRACO} com ${ARQ_REGRAVACOES} (o programa so o grava com --controller-regravar-logout: a regravacao nao estava desligada?)")
    fi
    if [[ -n "${E_INJ_PARADO}" ]]; then resolver_injetor_parado "${d}" "${rc_trilha}"; fi
    if [[ -n "${E_RELIG_NO:-}" ]] && ! grep -q '"t_religamento_ns" : [0-9]' "${d}/convergencia-resumo-rep-001.json" 2>/dev/null; then
        E_AVISOS+=("AC-5 religado sem t_religamento_ns no resumo (Delta_conv nao avaliavel na analise, P-6 da V-W5)")
    fi
    if grep -q '"convergencia_estado" : "sem_rodada_valida"' "${d}/convergencia-resumo-rep-001.json" 2>/dev/null; then
        E_AVISOS+=("convergencia sem rodada valida (convergencia_estado = sem_rodada_valida): Delta_conv e divergencia nao avaliaveis na analise")
    fi
    [[ "${FATORIAL}" -eq 0 ]] || registrar_fusao "${d}"
    [[ "${NOVA_FDENX}" -eq 0 ]] || registrar_vista_particao "${d}"   # so registro
    # o veredito DESCARTADA-INFRA olha o prefixo "infra"; sem ele um no religado terminaria ACEITA
    for n in "${E_INFRAS[@]}"; do E_MOTIVOS+=("infra: ${n}"); done
}

resolver_injetor_parado() {  # resolver_injetor_parado <dir> <exit da conferencia da trilha|"">: injetor com o alvo parado
    local d="$1" rc_trilha="$2" no_ac5="" falta=""
    if [[ "${E_SINAL_ALVO:--}" != "-" ]]; then no_ac5="$(no_do_rotulo "${E_SINAL_ALVO}")" || no_ac5=""; fi
    [[ "${no_ac5}" == "${E_INJ_PARADO}" ]] || falta="linha de fim com ac5_alvo=${E_SINAL_ALVO:--}"
    [[ "${rc_trilha}" == 0 ]] || falta+="${falta:+; }trilha sem AC-5 APLICADA igual a linha (exit ${rc_trilha:-sem trilha})"
    if [[ "${E_FALHA}" == F2 ]] && ! grep -F -e "OK: ${E_INJ_PARADO} nao conecta a nenhum par" "${d}/injetor.log" > /dev/null 2>&1; then
        falta+="${falta:+; }injetor.log sem 'OK: ${E_INJ_PARADO} nao conecta a nenhum par' (corte nao confirmado)"
    fi
    # a falha comecou no no (start) e, no F4, o injetor aplicou a degradacao nele
    if ! grep -E -e "^fault=${E_FALHA} node=${E_INJ_PARADO} event=start " "${d}/marcadores.txt" > /dev/null 2>&1; then
        falta+="${falta:+; }marcadores.txt sem o marcador start de ${E_FALHA} em ${E_INJ_PARADO}"
    fi
    if [[ "${E_FALHA}" == F4 ]] && ! grep -F -e "degradacao aplicada: alvo ${E_INJ_PARADO}," "${d}/injetor.log" > /dev/null 2>&1; then
        falta+="${falta:+; }injetor.log sem 'degradacao aplicada: alvo ${E_INJ_PARADO}' (degradacao nao confirmada)"
    fi
    if [[ -z "${falta}" && "${E_FALHA}" == F3 ]]; then
        E_AVISOS+=("falha efetiva ate a parada do no pelo AC-5; o netem saiu com o netns de ${E_INJ_PARADO} (F3 saiu com ${E_IEXIT}, ${E_INJ_PARADO} parado pelo AC-5 APLICADA; B1 da V-W6 no F3)")
    elif [[ -z "${falta}" ]]; then
        E_AVISOS+=("falha efetiva ate a parada do no pelo AC-5; contadores do injetor nao lidos (${E_FALHA} saiu com ${E_IEXIT}, ${E_INJ_PARADO} parado pelo AC-5 APLICADA; B1 da V-W6)")
    else
        E_RECUSAS+=("injetor ${E_FALHA} saiu com ${E_IEXIT} com ${E_INJ_PARADO} parado, sem as provas do B1 (${falta}) (recusa, como o K6 do rebaseline)")
    fi
}

avaliar_h4() {  # criterio h4 pelo campanha_s3_h4.py, com a parada h4
    local d="$1" rc=0 out v
    if ! h4_unit_ativa; then
        E_MOTIVOS+=("h4c: unit ${H4_UNIT} inativa (C3 secao 4.3, regra 3)"); E_INFRA_STOP=10; return 0
    fi
    out="$(py "${H4S3}" fase --amostras "${H4_AMOSTRAS}" --saida "${SAIDA}" --fase "${FASE}" --exec "${d}")" || rc=$?
    printf '%s\n' "${out}" > "${d}/h4.txt"
    v="$(sed -n 's/^VEREDITO [0-9]* //p' <<< "${out}")"
    case "${rc}" in
        0|30) ;;
        4) E_MOTIVOS+=("h4c: amostras ilegiveis (C3 secao 3.3)"); E_INFRA_STOP=10; return 0 ;;
        *) E_INFRA_STOP=6; E_MOTIVOS+=("infra: campanha_s3_h4.py saiu com ${rc}"); return 0 ;;
    esac
    if [[ "${v}" == *h4* ]]; then E_MOTIVOS+=("h4: ${v}"); fi
    [[ "${rc}" -ne 30 ]] || { E_INFRA_STOP=10; E_PARADA_H4="$(grep '^PARADA H4' <<< "${out}" | head -1)"; }
}

rodar_execucao() {  # rodar_execucao "<i> <celula> <modo> <falha> <papel> <bloco> <braco> <controlador> <seed> <fusao>"
    read -r E_I E_CEL E_MODO E_FALHA E_PAPEL E_BLOCO E_BRACO E_CTL E_SEED E_FUSAO <<< "$1"
    local d scratch f outro
    d="$(dir_exec "${E_I}" "${E_CEL}" "${E_BRACO}")"; E_DIR="${d}"
    E_RECRIACAO_MS=""; E_STARTED_PRE=""; E_STARTED_POS=""; E_CAM3_PRE=""; E_CAM3_POS=""; E_LANC_MS=""; E_LANC_UTC=""
    E_ANC_MS=""; E_ANC_UTC=""; E_JANELA_H4=""; E_DISP_MS=""; E_OFFSET=""; E_IEXIT=""; E_DEADMAN=""; E_REDE_POS=""
    E_FALHA_EF=""; E_VOLTA_F1=""; E_SINAL_JSON=""; E_SINAL_MS=""; E_SINAL_ALVO=""; E_RELIG_JSON=""; E_RELIG_NO=""
    E_FIM_UTC=""; E_WEXIT=""; E_TETO=false; E_SEM_ANCORA=""; E_INFRA_STOP=""; E_PARADA_H4=""; E_META=""; E_PAROU=""
    E_INJ_PARADO=""; E_RELIG_OUTROS=" "; PARADOS=""
    E_SWAP_KB=""; E_SWAP_LEIT=""; E_SWAP_RECRIADO=false; E_SWAP_PARADA=""; E_TRILHA_INC=""; E_TRILHA_JSON=""; E_INJ_SAIDA_MS=""
    F3_MARCA=""; PID_ALVO=""; NETEM_ESTADO=""; NETEM_AMOSTRA_MS=0
    E_DIR_CACHES="${DIR_CACHES}"; E_FUSAO_FALHA=""; E_FUSAO_OK=""; E_FUSAO_CONFIG_JSON=""; E_FUSAO_CHEC_JSON=""
    E_FUSAO_VISTA_JSON=""; E_T_FUSAO=""; E_FAT_JSON=""; E_T_VISTA_CHEC=""; E_FUSAO_TRILHA_JSON=""
    E_COL_JSON=""; E_COL_PRIMEIRA_NS=""; E_COL_MOTIVO=""; E_COL_PID=""; E_COL_ESPERA_MS=0; E_COL_LIBERADA_MS=""; E_ESC_JSON=""
    E_REG_META=""; E_REG_JSON=""
    # o compose da execucao (o do AF tem o FD_ALL3 do --parametros), o detector lido e a troca de vista
    E_COMPOSE_ARQ="${COMPOSE_ARQ}"; E_COMPOSE_SHA="${COMPOSE_SHA}"; E_FD_JSON=""; E_FD_OK=""; E_VISTA_JSON=""
    if [[ "${E_BRACO}" == "${BRACO_FD}" ]]; then E_COMPOSE_ARQ="${COMPOSE_FD_ARQ}"; E_COMPOSE_SHA="${COMPOSE_FD_SHA}"; fi
    E_MOTIVOS=(); E_RECUSAS=(); E_AVISOS=(); E_INFRAS=()
    if [[ -d "${d}" ]]; then
        if [[ -f "${d}/checagem.json" ]]; then log "exec i=${E_I} ${E_CEL} ${E_BRACO}: ja checada; pulando"; return 0; fi
        if [[ ! -e "${d}/stdout.log" ]]; then
            local ab; ab="${d}.abortada-$(date -u +%Y%m%dT%H%M%SZ)"
            mv "${d}" "${ab}"
            log "exec i=${E_I}: interrompida antes da carga (DT-014); mantida em ${ab##*/}; o mesmo i roda de novo"
        else
            log "exec i=${E_I}: interrompida depois do lancamento da carga (DT-014); RECUSADA e reposta"
            E_MOTIVOS=("interrompida depois do lancamento da carga (DT-014)")
            gravar_checagem "${d}" RECUSADA
            return 0
        fi
    fi
    # bloco ja perdido: os outros bracos nao sao rodados (o bloco inteiro e refeito)
    if [[ "${E_BLOCO}" != "-" ]]; then
        for outro in "${SAIDA}"/exec-*-"${E_CEL}"-*; do
            [[ "${outro##*/}" =~ ^exec-[0-9]{4}-${E_CEL}-(A|B|PO|PL|AO|AL|PD|AD|AR|AF|AE)$ ]] || continue
            [[ -f "${outro}/checagem.json" && "${outro}" != "${d}" ]] || continue
            grep -q "\"bloco\": \"${E_BLOCO}\"" "${outro}/checagem.json" || continue
            if ! grep -q '"veredito": "ACEITA"' "${outro}/checagem.json"; then
                mkdir -p "${d}"
                E_MOTIVOS=("bloco ${E_BLOCO} ja perdido em ${outro##*/}: o bloco sera refeito inteiro (plano 5.2)")
                gravar_checagem "${d}" PULADA
                log "exec i=${E_I}: PULADA (bloco ${E_BLOCO} ja perdido)"
                return 0
            fi
        done
    fi
    # GO de rede antes da primeira F2/F3/F4 da invocacao, antes do diretorio e do K1 (como no runner do rebaseline)
    if [[ ( "${E_FALHA}" == F2 || "${E_FALHA}" == F3 || "${E_FALHA}" == F4 ) && "${GATE_REDE_DADO}" -eq 0 ]]; then
        log "GATE rede pedido: primeira F2/F3/F4 (i=${E_I}); aguardando 'go rede ${E_I}' em /dev/tty"
        ler_gate rede "go rede ${E_I}" "${E_I}"
        GATE_REDE_DADO=1
    fi
    mkdir -p "${d}"
    montar_caches_braco "${d}"
    preparar_cluster "${d}" "recriacao"
    [[ -n "${E_FUSAO_FALHA}" ]] || portao_swap "${d}"
    if [[ "${FATORIAL}" -eq 1 ]]; then
        conferir_fusao_cluster "${d}"
        if [[ "${E_FUSAO_OK}" != true ]]; then
            FUSAO_FALHAS[${E_FUSAO}]=$(( FUSAO_FALHAS[${E_FUSAO}] + 1 ))
            descartar_sem_carga "${d}"
            if [[ "${FUSAO_FALHAS[${E_FUSAO}]}" -ge "${FUSAO_FALHAS_PARADA}" ]]; then
                finalizar 6 "infra: ${FUSAO_FALHAS_PARADA} falhas seguidas da politica de fusao (fusao=${E_FUSAO}), a ultima em i=${E_I}: ${E_MOTIVOS[*]}"
            fi
            return 0
        fi
        FUSAO_FALHAS[${E_FUSAO}]=0
    fi
    # o FD_ALL3 que vale na JVM dos nos (campanha nova); fora do esperado, sem carga
    if [[ "${NOVA_FDENX}" -eq 1 && -z "${E_FUSAO_FALHA}" ]]; then
        conferir_detector_cluster
        if [[ "${E_FD_OK}" != true ]]; then
            descartar_sem_carga "${d}"
            if [[ "${DETECTOR_FALHAS}" -ge "${DETECTOR_FALHAS_PARADA}" ]]; then
                finalizar 6 "infra: ${DETECTOR_FALHAS_PARADA} falhas seguidas do detector lido na JVM dos nos, a ultima em i=${E_I}: ${E_MOTIVOS[*]}"
            fi
            return 0
        fi
    fi
    scratch="${d}/.scratch"
    mkdir -p "${scratch}"
    montar_cmd "${E_MODO}" "${E_SEED}" "${scratch}" "${E_CTL}" "${d}/marcadores.txt" "${E_BRACO}"
    gravar_progresso "${E_I}" "carga"
    rodar_carga "${d}" "${scratch}"
    for f in "${scratch}"/* "${scratch}"/.[!.]*; do [[ -e "${f}" ]] || continue; mv -n "${f}" "${d}/"; done
    rmdir "${scratch}" 2> /dev/null || log "exec i=${E_I}: AVISO: ${scratch} nao ficou vazio"
    gravar_progresso "${E_I}" "pos"
    pos_execucao "${d}"
    [[ "${E_WEXIT}" -eq 0 ]] || E_RECUSAS+=("carga saiu com ${E_WEXIT}")
    [[ "${E_TETO}" != true ]] || E_RECUSAS+=("teto do processo (${P[exec_teto_s]} s) estourado")
    gravar_execucao "${d}"
    avaliar_h4 "${d}"
    local v=ACEITA
    if [[ "${#E_RECUSAS[@]}" -gt 0 ]]; then v=RECUSADA; E_MOTIVOS+=("${E_RECUSAS[@]}"); fi
    if [[ -n "${E_INFRA_STOP}" ]] || printf '%s\n' "${E_MOTIVOS[@]}" | grep -qE '^(infra|h4)'; then v=DESCARTADA-INFRA; fi
    gravar_checagem "${d}" "${v}"
    tirar_nul "${d}"
    ( cd "${d}" && find . -type f ! -name MANIFEST.sha256 ! -name NUL -print0 | LC_ALL=C sort -z | xargs -0 sha256sum ) > "${d}/MANIFEST.sha256"
    log "exec i=${E_I}: ${v}${E_MOTIVOS[*]+ (${E_MOTIVOS[*]})}"
    gravar_progresso "" "entre-execucoes"
    if [[ -n "${E_PARADA_H4}" ]]; then finalizar 10 "parada h4 depois de i=${E_I}: ${E_PARADA_H4}"; fi
    case "${E_INFRA_STOP}" in
        6) finalizar 6 "infra em i=${E_I}: ${E_MOTIVOS[*]}" ;;
        10) finalizar 10 "parada em i=${E_I}: ${E_MOTIVOS[*]}" ;;
    esac
}

# ------------------------------------------------------------------ laco da fase
GATE_REDE_DADO=0
for linha in "${FILA[@]}"; do
    if [[ -e "${SAIDA}/PARAR" ]]; then finalizar 0 "parada pedida pelo arquivo PARAR (antes de $(cut -d' ' -f1 <<< "${linha}"))"; fi
    [[ "$(ler_boot)" == "${BOOT}" ]] || finalizar 10 "parada: boot_id mudou (queda da VM; complemento 1, h1)"
    h4_unit_ativa || finalizar 10 "parada h4: unit ${H4_UNIT} inativa (C3 secao 4.3, regra 3)"
    livre="$(df -Pm "${SAIDA}" | awk 'NR == 2 {print $4}')"
    [[ "${livre}" =~ ^[0-9]+$ && $(( livre * 10 )) -ge $(( P[volume_exec_mb] * DISCO_FATOR_X10 )) ]] \
        || finalizar 10 "parada: disco com ${livre} MB livres < 1,5 x ${P[volume_exec_mb]} MB (volume de uma execucao)"
    rodar_execucao "${linha}"
done
finalizar 0 "fase ${FASE} concluida"
