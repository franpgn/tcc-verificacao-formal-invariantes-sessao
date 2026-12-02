#!/usr/bin/env bash
#
# gera-campanhas.sh
#
# Receita da campanha "detector ajustado + regravacao enxuta": JSON de parametros, matriz e JSON do controlador de
# cada N e a agenda da VM, a partir das entradas oficiais copiadas em cluster/escala/entradas/ e dos controladores da
# campanha de regravacao (cluster/regravacao/). Rodar da raiz do repositorio:
#   bash cluster/fd10enxuta/gera-campanhas.sh
# Regrava cluster/fd10enxuta/campanha-fd10enxuta-N*.json, matriz-fd10enxuta-N*.tsv, controlador-fd10enxuta-N*.json,
# agenda-fd10enxuta.tsv e SHA256SUMS (deterministico; o SHA256SUMS em ordem C, igual em qualquer locale).
#
# Desenho:
#   - so a celula de particao ASYNC-F2 (papel teste; a mesma falha, o mesmo no e os mesmos tempos da campanha de
#     regravacao: F2 em isn3, 90 s a +49 s da ancora), N = 3 e 4, blocos 0-2 por N, quatro bracos com a fusao propria
#     (a1) e a sonda de persistencia (--sonda-persistencia-ms 1000) em todos: 4 bracos x 3 blocos x 2 N = 24 execucoes;
#   - bracos (codigos internos, documentados em docs/implementacao.md):
#       AD  sem controlador, detector padrao (FD_ALL3 40 s / 8 s), como o AD da campanha de regravacao;
#       AF  sem controlador, detector de 10 s (FD_ALL3 timeout 10000 ms, interval 2000 ms, a mesma proporcao 5:1 do
#           padrao), passado na partida dos nos (compose do braco, scripts/gera_compose.py --prop);
#       AL  controlador atual, detector padrao, como o AL da campanha de regravacao;
#       AE  controlador com a regravacao enxuta (--controller-regravar-logout 15000 --controller-regravar-modo enxuta),
#           detector padrao;
#   - a mesma receita de carga por N e o mesmo limiar de defasagem por N da campanha de regravacao (N3: 6,71 ms; N4:
#     7,39 ms): os controladores sao copia byte a byte de cluster/regravacao/controlador-regravacao-N<N>.json (o SHA
#     de cada um e conferido contra o SHA256SUMS de la);
#   - sementes: a mesma formula das campanhas de escala e de regravacao (900 000 + 1 000 N + 100 bloco), para a carga
#     casar com os mesmos blocos das campanhas anteriores; ordem_seed 20261116 (data AAAAMMDD, como nas campanhas
#     anteriores), que sorteia a ordem dos bracos dentro de cada bloco (campanha_s3_matriz.py);
#   - agenda: uma linha por (rodada, N), rodada k = bloco k; ordem dos N alternada (r0: 3, 4; r1: 4, 3; r2: 3, 4)
#     e, no fim, uma linha de reposicoes por N (repor:0-2), na ordem da r2.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
R=cluster/fd10enxuta
ENT=cluster/escala/entradas
REG=cluster/regravacao
BASE="${ENT}/campanha-s3-avaliacao.json"
BASE_SHA=5959a3495ca8398667135f60d968f992c382354c7ce4b79829d720ee078c1e8d
ORDEM=20261116   # data no formato AAAAMMDD, como nas campanhas anteriores
DATA=16/11/2026
CELULAS="ASYNC-F2:teste:3:AD+AF+AL+AE"
REGRAVAR_MS=15000
SONDA_MS=1000
FD_TIMEOUT_MS=10000
FD_INTERVAL_MS=2000
O_NOS="campanha detector ajustado + regravacao enxuta: clusters de 3 e 4 nos"
# a carga e a da escala e da regravacao (mesma regra, mesmos textos de origem)
O_U="escala fraca: 13 usuarios por no, --s3-users = 13 n + 1 (n = 3: 40, o da avaliacao oficial)"
O_A="escala fraca: o administrador escala com n, --s3-admin-mean-sec = 15 / n s (n = 3: 5, o da avaliacao oficial)"
O_L="escala fraca: as contas de bloqueio escalam com n, --s3-limit-accounts = 10 n / 3 arredondado (n = 3: 10, o padrao do programa, S3Parametros.java:31, que a avaliacao oficial usou)"
NOTA_N3="n = 3: --s3-limit-accounts nao e passado (padrao do programa 10, S3Parametros.java:31, o mesmo da avaliacao oficial); a linha do programa da N3 e a da oficial"
O_REG="regravacao enxuta: --controller-regravar-logout ${REGRAVAR_MS} --controller-regravar-modo enxuta so no braco AE (active, a1); a janela retroativa de 15 s e a da campanha de regravacao; nos bracos AD, AF e AL a opcao nao e passada"
O_SONDA="sonda de persistencia: --sonda-persistencia-ms ${SONDA_MS} nos quatro bracos (AD, AF, AL e AE), o mesmo instrumento da campanha de regravacao"
O_FDT="detector de 10 s: FD_ALL3 timeout = ${FD_TIMEOUT_MS} ms so no braco AF (-Djgroups.fd_all3.timeout na partida dos nos); nos outros bracos vale o padrao do JGroups 5.3.16 da imagem (40000 ms, FailureDetection, conferido no jgroups-5.3.16.Final.jar)"
O_FDI="detector de 10 s: FD_ALL3 interval = ${FD_INTERVAL_MS} ms so no braco AF, a mesma proporcao 5:1 do padrao do JGroups 5.3.16 (40000 / 8000 ms); nos outros bracos, 8000 ms"
NOTA="mesma receita de carga, mesmas falhas, mesma formula de sementes e mesmo controlador por N da campanha de regravacao (cluster/regravacao/), para a carga casar com os mesmos blocos de antes; controlador de cada N em controlador-fd10enxuta-N<N>.json (copia byte a byte do controlador-regravacao-N<N>.json); agenda em agenda-fd10enxuta.tsv"
PROV="JAR com --controller-regravar-modo enxuta (feature/campanha-fd10-enxuta, 16/11: regravacao.modo = enxuta na meta so no AE, desfecho FIM_PARTICAO e quatro contadores no fim do decisoes 1.5) e jgroups-tcp.xml com o FD_ALL3 por propriedade: a conferir no smoke da VM (troca de vista do AF em ~10-13 s)"

gerar() {  # gerar <N> <usuarios> <admin-mean-sec> <limit-accounts|->
    local extra=()
    if [[ "$4" != - ]]; then extra=(--carga "s3_limit_accounts=$4" --carga-origem "s3_limit_accounts=${O_L}"); else extra=(--nota "${NOTA_N3}"); fi
    python3 -I scripts/gera_campanha_escala.py --base "${BASE}" --base-sha256 "${BASE_SHA}" --nos "$1" \
        --campanha fd10enxuta --data "${DATA}" --nos-origem "${O_NOS}" --levas 0-2 \
        --celulas "${CELULAS}" --ordem-seed "${ORDEM}" --rotulo-carga "L+" --saida-dir "${R}" --provisorio "${PROV}" \
        --carga "usuarios=$2" --carga-origem "usuarios=${O_U}" \
        --carga "s3_admin_mean_sec=$3" --carga-origem "s3_admin_mean_sec=${O_A}" "${extra[@]}" \
        --parametro "regravar_logout_ms=${REGRAVAR_MS}" --parametro-origem "regravar_logout_ms=${O_REG}" \
        --parametro "sonda_persistencia_ms=${SONDA_MS}" --parametro-origem "sonda_persistencia_ms=${O_SONDA}" \
        --parametro "fd_all3_timeout_ms=${FD_TIMEOUT_MS}" --parametro-origem "fd_all3_timeout_ms=${O_FDT}" \
        --parametro "fd_all3_interval_ms=${FD_INTERVAL_MS}" --parametro-origem "fd_all3_interval_ms=${O_FDI}" \
        --nota "${NOTA}"
}

controlador() {  # controlador <N>: copia byte a byte do controlador da campanha de regravacao (SHA conferido)
    local orig="${REG}/controlador-regravacao-N$1.json" saida="${R}/controlador-fd10enxuta-N$1.json" esp
    esp="$(awk -v f="controlador-regravacao-N$1.json" '$2 == f {print $1}' "${REG}/SHA256SUMS")"
    [[ -n "${esp}" && "$(sha256sum "${orig}" | cut -d' ' -f1)" == "${esp}" ]] \
        || { echo "Erro: ${orig} difere do ${REG}/SHA256SUMS" >&2; exit 2; }
    cp "${orig}" "${saida}"
    echo "$(sha256sum "${saida}" | cut -d' ' -f1)  ${saida}"
}

# N, usuarios, administrador, contas de bloqueio (a receita da escala e da regravacao)
gerar 3 40 5 -;          controlador 3
gerar 4 53 3.75 13;      controlador 4

python3 -I - "${R}/agenda-fd10enxuta.tsv" "${ORDEM}" <<'PY'
import sys
from pathlib import Path
saida, ordem = Path(sys.argv[1]), int(sys.argv[2])
rodadas = [[3, 4], [4, 3], [3, 4]]   # ordem dos N alternada
txt = ["# rotulo\tcampanha (N)\tblocos (A-B ou repor:A-B)\t[parar antes de i]\t[saida, se nao a da campanha]",
       "# campanha detector ajustado + regravacao enxuta: ASYNC-F2, bracos AD, AF, AL e AE, N = 3 "
       "e 4, blocos 0-2; rodada k = bloco k",
       "# ordem dos N alternada: %s" % "; ".join("r%d %s" % (r, " ".join(map(str, rd)))
                                                                     for r, rd in enumerate(rodadas)),
       "# no fim, as reposicoes (plano 5.2) de cada N, na ordem da r2: repor --blocos 0-2 com --ordem-seed %d e "
       "--s0 900000 + 1000 N" % ordem]
for r, rd in enumerate(rodadas):
    txt += ["r%d-N%d\t%d\t%d-%d" % (r, n, n, r, r) for n in rd]
txt += ["rep-N%d\t%d\trepor:0-2" % (n, n) for n in rodadas[-1]]
saida.write_bytes(("\n".join(txt) + "\n").encode("ascii"))
PY

( cd "${R}" && LC_ALL=C sha256sum $(LC_ALL=C ls campanha-fd10enxuta-N*.json matriz-fd10enxuta-N*.tsv \
    controlador-fd10enxuta-N*.json agenda-fd10enxuta.tsv | LC_ALL=C sort) | sed 's/ \*/  /' > SHA256SUMS )
cat "${R}/SHA256SUMS"
