#!/usr/bin/env bash
#
# gera-campanhas.sh
#
# Receita da campanha "regravacao do logout": JSON de parametros, matrizes e JSON do controlador de cada N, e a agenda
# da VM, a partir das entradas oficiais copiadas em cluster/escala/entradas/ (com o SHA256SUMS de la). Rodar da raiz
# do repositorio:
#   bash cluster/regravacao/gera-campanhas.sh
# Regrava cluster/regravacao/campanha-regravacao-N*.json, matriz-regravacao-N*.tsv, controlador-regravacao-N*.json,
# agenda-regravacao.tsv e SHA256SUMS (deterministico; o SHA256SUMS em ordem C, igual em qualquer locale).
#
# Desenho:
#   - so a celula de particao ASYNC-F2 (papel teste), N = 2, 3, 4, 6, 8 e 10, blocos 0-2 por N: 3 bracos x 3 blocos x
#     6 N = 54 execucoes;
#   - os tres bracos com a politica de fusao propria (A1, fusao=a1): AD (controlador desligado, --controller off, como
#     o PD da escala), AL (--controller active, o controlador atual) e AR (active mais --controller-regravar-logout
#     15000: regrava, pelo outro lado do corte, cada logout confirmado enquanto o controlador esta em alerta). Os tres
#     com a sonda de persistencia, --sonda-persistencia-ms 1000 (instrumento novo, igual nos tres). Os dois numeros
#     vao no bloco parametros (regravar_logout_ms, sonda_persistencia_ms), com origem, como todo numero da campanha;
#   - a mesma receita de carga por N da campanha de escala (cluster/escala/gera-campanhas.sh: 13 n + 1 usuarios,
#     administrador 15 / n s, contas de bloqueio 10 n / 3, com a excecao da N3, que nao passa a opcao), as mesmas falhas
#     (F2 em isn3, isn2 com N = 2; 90 s a +49 s da ancora) e a mesma formula de sementes (900 000 + 1 000 N + 100 bloco),
#     para a sequencia da carga casar com a das execucoes de particao da escala nos mesmos blocos; ordem_seed 20261115
#     (data AAAAMMDD, como nas campanhas anteriores);
#   - controlador por N: o da avaliacao oficial (controlador-avaliacao-s3.json) com so defasagem.lagInMs, a origem dele
#     e a versao mudados (limiar calibrado por tamanho); o resto igual (lagOutMs 0.939831, p2Habilitada false, acaoP1
#     AC-7). A referencia de p99 e a oficial (entradas/referencia-S3-async.json), igual em todos os N;
#   - agenda: uma linha por (rodada, N), rodada k = bloco k, no formato da agenda da escala (rotulo, campanha = N,
#     blocos, [parar antes de i], [saida]); a ordem dos N em cada rodada e uma linha de um quadrado de Williams 6 x 6
#     (linhas 0 a 2; nenhum N na mesma posicao em duas rodadas, nenhum par de N vizinhos repetido na mesma ordem), com
#     os N sorteados para os simbolos por random.Random(20261115); no fim, uma linha de reposicoes por N (repor:0-2).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
R=cluster/regravacao
ENT=cluster/escala/entradas
BASE="${ENT}/campanha-s3-avaliacao.json"
BASE_SHA=5959a3495ca8398667135f60d968f992c382354c7ce4b79829d720ee078c1e8d
CTRL_BASE="${ENT}/controlador-avaliacao-s3.json"
CTRL_BASE_SHA=163b88b01a6d049eab86cdebe4357e2ea17f738166f1710f9ce561f3c52ff032
ORDEM=20261115   # data no formato AAAAMMDD, como nas campanhas anteriores
DATA=15/11/2026
CELULAS="ASYNC-F2:teste:3:AD+AL+AR"
REGRAVAR_MS=15000
SONDA_MS=1000
O_NOS="campanha regravacao do logout: clusters de 2, 3, 4, 6, 8 e 10 nos"
# a carga e a da escala (mesma regra, mesmos textos de origem)
O_U="escala fraca: 13 usuarios por no, --s3-users = 13 n + 1 (n = 3: 40, o da avaliacao oficial)"
O_A="escala fraca: o administrador escala com n, --s3-admin-mean-sec = 15 / n s (n = 3: 5, o da avaliacao oficial)"
O_L="escala fraca: as contas de bloqueio escalam com n, --s3-limit-accounts = 10 n / 3 arredondado (n = 3: 10, o padrao do programa, S3Parametros.java:31, que a avaliacao oficial usou)"
NOTA_N3="n = 3: --s3-limit-accounts nao e passado (padrao do programa 10, S3Parametros.java:31, o mesmo da avaliacao oficial); a linha do programa da N3 e a da oficial"
O_REG="regravacao do logout: --controller-regravar-logout ${REGRAVAR_MS} so no braco AR (active, a1); nos bracos AD e AL a opcao nao e passada"
O_SONDA="sonda de persistencia: --sonda-persistencia-ms ${SONDA_MS} nos tres bracos (AD, AL e AR), o mesmo instrumento"
NOTA="mesma receita de carga, mesmas falhas e mesma formula de sementes da campanha de escala (cluster/escala/gera-campanhas.sh), para a sequencia da carga casar com a das execucoes de particao da escala nos mesmos blocos; controlador de cada N em controlador-regravacao-N<N>.json; agenda em agenda-regravacao.tsv"
PROV="JAR com as opcoes novas (workload 4078784 em feature/regravacao-logout: trilha decisoes-controlador/1.5 so no AR, regravacao {habilitada, retroativa_ms, periodo_ms} na meta, regravacoes-rep-001.csv so no AR e persistencia-rep-001.csv nos tres) e colunas do regravacoes-rep-001.csv (ainda ganham tres campos no fim; o orquestrador so confere a presenca): a conferir no smoke da VM"
HOTROD="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["parametros"]["hotrod_timeout_ms"]["valor"])' "${BASE}")"

gerar() {  # gerar <N> <usuarios> <admin-mean-sec> <limit-accounts|->
    local extra=()
    if [[ "$4" != - ]]; then extra=(--carga "s3_limit_accounts=$4" --carga-origem "s3_limit_accounts=${O_L}"); else extra=(--nota "${NOTA_N3}"); fi
    python3 -I scripts/gera_campanha_escala.py --base "${BASE}" --base-sha256 "${BASE_SHA}" --nos "$1" \
        --campanha regravacao --data "${DATA}" --nos-origem "${O_NOS}" --levas 0-2 \
        --celulas "${CELULAS}" --ordem-seed "${ORDEM}" --rotulo-carga "L+" --saida-dir "${R}" --provisorio "${PROV}" \
        --carga "usuarios=$2" --carga-origem "usuarios=${O_U}" \
        --carga "s3_admin_mean_sec=$3" --carga-origem "s3_admin_mean_sec=${O_A}" "${extra[@]}" \
        --parametro "regravar_logout_ms=${REGRAVAR_MS}" --parametro-origem "regravar_logout_ms=${O_REG}" \
        --parametro "sonda_persistencia_ms=${SONDA_MS}" --parametro-origem "sonda_persistencia_ms=${O_SONDA}" \
        --nota "${NOTA}"
}

controlador() {  # controlador <N> <lagInMs>: a copia do oficial com o limiar de entrada da defasagem do N
    local saida="${R}/controlador-regravacao-N$1.json"
    python3 -I - "${CTRL_BASE}" "${CTRL_BASE_SHA}" "$1" "$2" "${DATA}" "${saida}" <<'PY'
import hashlib, json, sys
from pathlib import Path
base, sha, n, lag, data, saida = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5], Path(sys.argv[6])
bruto = Path(base).read_bytes()
if hashlib.sha256(bruto).hexdigest() != sha:
    sys.exit("Erro: SHA-256 de %s difere do registrado" % base)
o = json.loads(bruto.decode("utf-8"))
# a forma do oficial (indent 1, UTF-8) sai do mesmo json.dumps byte a byte: so os tres campos mudam no arquivo
if (json.dumps(o, indent=1, ensure_ascii=False) + "\n").encode("utf-8") != bruto:
    sys.exit("Erro: %s nao sai igual do json.dumps(indent=1); a copia mudaria a forma" % base)
o["versao"] = ("regravacao-N%d: %s com defasagem.lagInMs = %s, limiar calibrado por tamanho (%s; "
               "controlador-avaliacao-s3.json %s)" % (n, o["versao"], lag, data, sha[:16]))
o["defasagem"]["lagInMs"] = float(lag)
o["defasagem"]["origem"]["lagInMs"] = (
    "q99 do lag_max_ms das janelas das 6 execucoes sem falha (PL e PO, blocos 0-2) da campanha de escala com %d nos "
    "(13-15/11/2026); limiar calibrado por tamanho em %s" % (n, data))
if not o["defasagem"]["lagInMs"] > o["defasagem"]["lagOutMs"]:
    sys.exit("Erro: lagInMs %s nao fica acima do lagOutMs %s" % (lag, o["defasagem"]["lagOutMs"]))
saida.write_bytes((json.dumps(o, indent=1, ensure_ascii=False) + "\n").encode("utf-8"))
PY
    python3 -I scripts/campanha_s3_conferir.py controlador --arquivo "${saida}" --hotrod-timeout-ms "${HOTROD}" \
        --exigir-politica --exigir-p2-desabilitada --exigir-acao-p1 AC-7 > /dev/null
    echo "$(sha256sum "${saida}" | cut -d' ' -f1)  ${saida}"
}

# N, usuarios, administrador, contas de bloqueio (a receita da escala) e lagInMs do controlador
gerar 2 27 7.5 7;        controlador 2 24.714973
gerar 3 40 5 -;          controlador 3 6.709748
gerar 4 53 3.75 13;      controlador 4 7.394445
gerar 6 79 2.5 20;       controlador 6 8.441397
gerar 8 105 1.875 27;    controlador 8 14.081851
gerar 10 131 1.5 33;     controlador 10 13.721595

python3 -I - "${R}/agenda-regravacao.tsv" "${ORDEM}" <<'PY'
import random, sys
from pathlib import Path
saida, ordem = Path(sys.argv[1]), int(sys.argv[2])
ns = [2, 3, 4, 6, 8, 10]
k = len(ns)
# quadrado de Williams (k par): linha 0 = 0, 1, k-1, 2, k-2, ...; linha r = linha 0 + r (mod k)
base = [0]
for j in range(1, k):
    base.append((j + 1) // 2 if j % 2 else k - j // 2)
simbolo = list(ns)
random.Random(ordem).shuffle(simbolo)
rodadas = [[simbolo[(x + r) % k] for x in base] for r in range(3)]
for p in range(k):   # quadrado latino: nenhum N na mesma posicao em duas rodadas
    assert len({rd[p] for rd in rodadas}) == 3
txt = ["# rotulo\tcampanha (N)\tblocos (A-B ou repor:A-B)\t[parar antes de i]\t[saida, se nao a da campanha]",
       "# campanha regravacao do logout: ASYNC-F2, bracos AD, AL e AR, N = 2, 3, 4, 6, 8 e 10, "
       "blocos 0-2; rodada k = bloco k",
       "# quadrado latino (linhas 0 a 2 de um quadrado de Williams 6 x 6, N sorteados para os simbolos por "
       "random.Random(%d)): %s" % (ordem, "; ".join("r%d %s" % (r, " ".join(map(str, rd)))
                                                    for r, rd in enumerate(rodadas))),
       "# no fim, as reposicoes (plano 5.2) de cada N, na ordem da r2: repor --blocos 0-2 com --ordem-seed %d e "
       "--s0 900000 + 1000 N" % ordem]
for r, rd in enumerate(rodadas):
    txt += ["r%d-N%d\t%d\t%d-%d" % (r, n, n, r, r) for n in rd]
txt += ["rep-N%d\t%d\trepor:0-2" % (n, n) for n in rodadas[-1]]
saida.write_bytes(("\n".join(txt) + "\n").encode("ascii"))
PY

( cd "${R}" && LC_ALL=C sha256sum $(LC_ALL=C ls campanha-regravacao-N*.json matriz-regravacao-N*.tsv \
    controlador-regravacao-N*.json agenda-regravacao.tsv | LC_ALL=C sort) | sed 's/ \*/  /' > SHA256SUMS )
cat "${R}/SHA256SUMS"
