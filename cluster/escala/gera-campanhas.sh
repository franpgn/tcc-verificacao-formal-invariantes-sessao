#!/usr/bin/env bash
#
# gera-campanhas.sh
#
# Receita dos JSON de parametros e das matrizes da campanha de escala, a partir das entradas oficiais copiadas em
# cluster/escala/entradas/ (SHA256SUMS). Rodar da raiz do repositorio:
#   bash cluster/escala/gera-campanhas.sh
# Regrava cluster/escala/campanha-escala-N*.json, matriz-escala-N*.tsv e SHA256SUMS (deterministico).
#
# Desenho:
#   - N = 2, 3, 4, 8, 10; celulas sem falha, F1, F2, F3, F4 (ASYNC); bracos PD (controlador desligado) e PL (age) nas
#     cinco, PO (so observa) so na sem falha; 5 blocos planejados, em duas levas (0-2 e 3-4) com a mesma matriz;
#   - sementes 900 000 + 1 000 N + 100 bloco (campanha_s3_matriz.py --s0 900000+1000N --passo-semente 100);
#   - nos-alvo: F1 e F3 em isn2; F2 e F4 em isn3 (N >= 3) ou isn2 (N = 2);
#   - carga em escala fraca: 13 usuarios por no (--s3-users 13n + 1), administrador 15/n s (--s3-admin-mean-sec) e
#     contas de bloqueio 10 n / 3 arredondado (--s3-limit-accounts). Com n = 3 os tres sao os da avaliacao oficial
#     (40, 5 e o padrao 10 do programa). Na N3 o --s3-limit-accounts nao e passado, para a linha do programa ficar
#     igual a da oficial. O resto da carga L+ e o da avaliacao oficial;
#   - campanha extra de reciprocidade (depois da primeira leva): N = 3, so a celula F2, PD e PL, blocos 0-2 com as
#     sementes da N3, carga L+ com so --s3-users 20 e --s3-think-ms 1000.
# Rotulo da carga (campo de topo "carga", gravado pelo orquestrador no execucao.json): "L+" nas cinco campanhas (a L+
# da avaliacao oficial em escala fraca) e "reciprocidade" na extra.
# O controlador e a referencia de p99 sao os oficiais, iguais em todos os N (sem recalibrar).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
E=cluster/escala
BASE="${E}/entradas/campanha-s3-avaliacao.json"
BASE_SHA=5959a3495ca8398667135f60d968f992c382354c7ce4b79829d720ee078c1e8d
ORDEM=20261113   # data no formato AAAAMMDD, como nas campanhas anteriores
CELULAS="ASYNC-none:descritiva:5:PD+PO+PL,ASYNC-F1:descritiva:5:PD+PL,ASYNC-F2:teste:5:PD+PL,ASYNC-F3:descritiva:5:PD+PL,ASYNC-F4:descritiva:5:PD+PL"
PROV="papel das celulas (teste na ASYNC-F2 e descritiva nas outras, como na avaliacao oficial) e ordem_seed ${ORDEM}: a validar"
O_U="escala fraca: 13 usuarios por no, --s3-users = 13 n + 1 (n = 3: 40, o da avaliacao oficial)"
O_A="escala fraca: o administrador escala com n, --s3-admin-mean-sec = 15 / n s (n = 3: 5, o da avaliacao oficial)"
O_L="escala fraca: as contas de bloqueio escalam com n, --s3-limit-accounts = 10 n / 3 arredondado (n = 3: 10, o padrao do programa, S3Parametros.java:31, que a avaliacao oficial usou)"
NOTA_N3="n = 3: --s3-limit-accounts nao e passado (padrao do programa 10, S3Parametros.java:31, o mesmo da avaliacao oficial); a linha do programa da N3 e a da oficial"

gerar() {  # gerar <N> <usuarios> <admin-mean-sec> <limit-accounts|->
    local extra=()
    if [[ "$4" != - ]]; then extra=(--carga "s3_limit_accounts=$4" --carga-origem "s3_limit_accounts=${O_L}"); else extra=(--nota "${NOTA_N3}"); fi
    python3 -I scripts/gera_campanha_escala.py --base "${BASE}" --base-sha256 "${BASE_SHA}" --nos "$1" \
        --celulas "${CELULAS}" --ordem-seed "${ORDEM}" --rotulo-carga "L+" --saida-dir "${E}" --provisorio "${PROV}" \
        --carga "usuarios=$2" --carga-origem "usuarios=${O_U}" \
        --carga "s3_admin_mean_sec=$3" --carga-origem "s3_admin_mean_sec=${O_A}" "${extra[@]}"
}
gerar 2 27 7.5 7
gerar 3 40 5 -
gerar 4 53 3.75 13
gerar 8 105 1.875 27
gerar 10 131 1.5 33

# N = 6 fecha o intervalo entre 4 e 8 nos.
# Mesma receita: 13 n + 1 = 79 usuarios, administrador 15 / 6 = 2,5 s, contas de bloqueio 10 * 6 / 3 = 20.
NOTA_N6="N = 6 acrescentado depois da campanha de 2, 3, 4, 8 e 10 nos, com a mesma receita de carga, o mesmo controlador e a mesma referencia (sem recalibrar)"
python3 -I scripts/gera_campanha_escala.py --base "${BASE}" --base-sha256 "${BASE_SHA}" --nos 6 \
    --celulas "${CELULAS}" --ordem-seed "${ORDEM}" --rotulo-carga "L+" --saida-dir "${E}" --provisorio "${PROV}" \
    --carga "usuarios=79" --carga-origem "usuarios=${O_U}" \
    --carga "s3_admin_mean_sec=2.5" --carga-origem "s3_admin_mean_sec=${O_A}" \
    --carga "s3_limit_accounts=20" --carga-origem "s3_limit_accounts=${O_L}" --nota "${NOTA_N6}"

O_R="reciprocidade: N = 3, so a celula F2, PD e PL, blocos 0-2 com as sementes da campanha N3; a carga L+ da avaliacao oficial com so duas mudancas, --s3-users 20 e --s3-think-ms 1000"
python3 -I scripts/gera_campanha_escala.py --base "${BASE}" --base-sha256 "${BASE_SHA}" --nos 3 --sufixo reciprocidade \
    --celulas "ASYNC-F2:teste:3:PD+PL" --ordem-seed "${ORDEM}" --rotulo-carga reciprocidade --saida-dir "${E}" --levas 0-2 \
    --carga "usuarios=20" --carga-origem "usuarios=${O_R}" --carga "s3_think_ms=1000" --carga-origem "s3_think_ms=${O_R}" \
    --nota "rodar depois da primeira leva (blocos 0-2) das cinco campanhas; --saida propria"

( cd "${E}" && sha256sum campanha-escala-N*.json matriz-escala-N*.tsv | sed 's/ \*/  /' > SHA256SUMS )
cat "${E}/SHA256SUMS"
