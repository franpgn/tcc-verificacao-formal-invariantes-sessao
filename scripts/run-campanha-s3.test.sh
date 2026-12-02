#!/usr/bin/env bash
#
# run-campanha-s3.test.sh
#
# Testes S1..S45, SP1IC e SP64 do scripts/run-campanha-s3.sh, no estilo do run-rebaseline.test.sh: sem cluster, sem
# rede, sem VM, sem tc real. Shims em PATH para java, podman, podman-compose, sudo, nsenter, tc, ip, iptables, curl,
# systemd-run, systemctl, flock, pgrep, df, sleep, date e timeout. Relogio acelerado: o shim de sleep dorme s/ESCALA de
# verdade, o de timeout divide os prazos por ESCALA e o de date devolve T0 + (agora - T0) * ESCALA. O injetor de F1 e
# o inject-crash.sh real; os de F2 e F4 sao dubles (CS_INJ_PART, CS_INJ_DEGR) que gravam os marcadores e deixam ou
# tiram a regra de rede no estado do shim de tc. O python e o real (campanha_s3_conferir.py, campanha_s3_h4.py sobre
# analysis/h4.py, campanha_s3_matriz.py e cria-caches.sh rodam de verdade). O injetor de F3 e o
# inject-jitter.sh real contra os shims de sudo, nsenter e tc (o tc guarda o netem por PID no estado; o no parado nao
# tem netns, e o podman start da um netns novo, sem netem); /proc/meminfo e o arquivo meminfo dos shims, que o
# podman-compose down pode trocar (meminfo-apos-down-<n>); a trilha do duble de java traz linhas_perdidas no fim.
# Com ac5-apos-start, o duble de java para o no N s depois do start da falha (marcador ou falha-iniciada dos dubles),
# e nao num instante do seu relogio; java-espera-parado-<no> segura a linha de fim ate o no sair de running; o duble
# de F4 faz a verificacao por ping (40 s por padrao, f4-ping-s) e sai com 6 no fim dela se o alvo parou, como o real,
# e escreve a linha "degradacao aplicada: alvo <no>".
#
# Matriz fatorial (S33..S37): coluna fusao, blocos PO/PL/AO/AL e A/B, o sessions-async do braco (CS_DIR_CACHES:
# diretorio de caches do caso com o sessions-async-a1.json), o JAR da extensao montado no compose (CS_COMPOSE_ARQ:
# compose do caso), a politica lida de volta e a linha "A1-POLITICA carregada" nos tres nos (o shim de curl grava a
# linha no log do shim de podman quando cria o sessions-async com a classe da A1), a vista de fusao ISPN000093 (o
# duble de F2 a grava 44 s depois do end) e o --sweep-merge-timeout-sec do fusao_teto_s (o duble de java grava o
# fusao-rep-001.json da checagem de fusao; java-sem-fusao: sem fusao, com o erro da varredura). Nomes combinados com
# a analise: fusao = pnn|a1, controller, bloco e t_fusao_ns no execucao.json, e os bracos PO, PL, AO e AL no
# manifesto-bracos.tsv. Com CS_TESTE_GUARDAR, o S34 e o S36 copiam a saida (s34-saida/, s36-saida/). t_fusao_ns sai da
# trilha de observaveis (primeira amostra da sonda de topologia depois do end com os tres nos em 3); com
# --sweep-merge-timeout-sec, o duble de java grava a trilha com a fusao a end + obs-fusao-s (padrao 44; a amostra cai
# em +44,1 s) ou sem fusao (obs-sem-fusao). S37: parada depois de 3 falhas seguidas da politica da mesma variante.
# Escala (S38..S41): os shims seguem os N nos do compose que o orquestrador passa ao podman-compose (o up grava a lista
# em nos; sem ela, isn1 isn2 isn3): saude, tc, dubles de F2/F4 e linhas de log. O duble de java com --controller off
# (braco PD) nao grava trilhas nem a linha de fim, como o programa. O coletor falso grava a primeira amostra logo
# depois do cabecalho, como o real (coletor-sem-amostra: so o cabecalho).
# Regravacao do logout (S42, S43): bracos AD, AL e AR (a1) na matriz de escala. O duble de java com
# --controller-regravar-logout faz como o programa: trilha decisoes-controlador/1.5, meta com
# "regravacao":{"habilitada":true,"retroativa_ms":<ms>,"periodo_ms":1000} depois de parametros_politica, objeto
# regravacao com contadores no fim e o regravacoes-rep-001.csv (java-sem-regravacoes: sem o arquivo); com
# --sonda-persistencia-ms, o persistencia-rep-001.csv (java-sem-persistencia: sem ele); meta-regravacao (JSON) troca
# o campo regravacao da meta em todo braco com controlador.
# Detector ajustado e regravacao enxuta (S44, S45): bracos AF e AE da familia A1. O duble de java com
# --controller-regravar-modo enxuta poe "modo":"enxuta" no campo regravacao da meta. O podman-compose up guarda as
# -Djgroups.fd_all3.* do compose dado em fd-props (fd-props-forcado troca); o podman exec (jcmd) devolve java.version e
# essas linhas (jcmd-falha: erro).
#
# Uso: bash scripts/run-campanha-s3.test.sh [S1 S4 ...]   (sem argumentos: todos). Exit 0 se todos passarem.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(cd "${DIR}/.." && pwd)"
ORQ="${DIR}/run-campanha-s3.sh"
MATRIZ_PY="${DIR}/campanha_s3_matriz.py"
REAL_PY="$(command -v python3)"
REAL_DATE="$(command -v date)"
REAL_SLEEP="$(command -v sleep)"
REAL_TIMEOUT="$(command -v timeout)"
TMP="$(mktemp -d)"
trap '[[ -n "${CS_TESTE_MANTER:-}" ]] && echo "(CS_TESTE_MANTER: ${TMP} mantido)" || rm -rf "${TMP}"' EXIT
SELECAO=" ${*:-S1 S2 S3 S4 S5 S6 S7 S8 S9 S10 S11 S12 S13 S14 S15 S16 S17 S18 S19 S20 S21 S22 S23 S24 S25 S26 S26h S27 S28 S29 S30 S31 S32 S33 S34 S35 S36 S37 SP1IC SP64 S38 S39 S40 S41 S42 S43 S44 S45} "

PASS=0
FAIL=0
ok() {
    if [[ "$2" == "$3" ]]; then echo "PASS: $1"; PASS=$((PASS + 1))
    else echo "FAIL: $1 (esperado='$2' obtido='$3')"; FAIL=$((FAIL + 1)); fi
}
# sem grep -q: com pipefail, o grep -q sai no primeiro acerto e o printf de um texto grande morre de SIGPIPE
contem() {
    if printf '%s\n' "$3" | grep -F -e "$2" > /dev/null; then echo "PASS: $1"; PASS=$((PASS + 1))
    else echo "FAIL: $1 (nao encontrou '$2')"; FAIL=$((FAIL + 1)); fi
}
nao_contem() {
    if printf '%s\n' "$3" | grep -F -e "$2" > /dev/null; then echo "FAIL: $1 (encontrou '$2')"; FAIL=$((FAIL + 1))
    else echo "PASS: $1"; PASS=$((PASS + 1)); fi
}
verdade() {
    local d="$1"; shift
    if "$@"; then echo "PASS: ${d}"; PASS=$((PASS + 1)); else echo "FAIL: ${d}"; FAIL=$((FAIL + 1)); fi
}
quer() { [[ "${SELECAO}" == *" $1 "* ]]; }
agora_real_ms() { local r="${EPOCHREALTIME//[.,]/}"; echo "$((10#${r:0:13}))"; }

# ----------------------------------------------------------------------------- shims
criar_shims() {  # criar_shims <dir>
    local SH="$1"
    mkdir -p "${SH}"
    : > "${SH}/.cs-shim"
    echo "0b0b0b0b-1111-2222-3333-444444444444" > "${SH}/boot_id"
    # /proc/meminfo do portao de swap (SwapTotal - SwapFree = 0 kB por padrao)
    printf 'MemTotal:       24000000 kB\nSwapTotal:       4194300 kB\nSwapFree:        4194300 kB\n' > "${SH}/meminfo"
    cat > "${SH}/_comum.sh" <<'EOF'
vms() { local r="${EPOCHREALTIME//[.,]/}"; r=$((10#${r:0:13})); echo $(( CS_T0_MS + (r - CS_T0_MS) * CS_ESCALA )); }
registrar() { local IFS='|'; echo "$(vms) $*" >> "${CS_ESTADO}/chamadas.log"; }
dormir() { sleep "$1" & wait $!; }
pid_no() { echo $(( 1000 + ${1#isn} )); }
no_porta() { if [[ "$1" =~ ^[0-9]+$ && "$1" -ge 11222 ]]; then echo "isn$(( $1 - 11221 ))"; else echo isn3; fi; }
nos_compose() { cat "${CS_ESTADO}/nos" 2>/dev/null || echo "isn1 isn2 isn3"; }   # escala: os nos do ultimo up
EOF
    cat > "${SH}/sleep" <<EOF
#!/usr/bin/env bash
s="\$1"; int="\${s%%.*}"; frac="000"; [[ "\$s" == *.* ]] && frac="\${s#*.}000"
ms=\$(( 10#\${int:-0} * 1000 + 10#\${frac:0:3} ))
r=\$(( ms / CS_ESCALA ))
exec "${REAL_SLEEP}" "\$(( r / 1000 )).\$(printf '%03d' \$(( r % 1000 )))"
EOF
    cat > "${SH}/date" <<EOF
#!/usr/bin/env bash
if [[ "\$*" == "+%s%3N" ]]; then source "\${CS_SHIM_DIR}/_comum.sh"; vms; exit 0; fi
exec "${REAL_DATE}" "\$@"
EOF
    cat > "${SH}/timeout" <<EOF
#!/usr/bin/env bash
source "\${CS_SHIM_DIR}/_comum.sh"
registrar timeout "\$@"
esc() { local v="\${1%s}"; awk -v v="\$v" -v e="\${CS_ESCALA}" 'BEGIN { printf "%.3f", v / e }'; }
k=""; if [[ "\$1" == "-k" ]]; then k="\$(esc "\$2")"; shift 2; fi
t="\$(esc "\$1")"; shift
if [[ -n "\$k" ]]; then exec "${REAL_TIMEOUT}" -k "\$k" "\$t" "\$@"; fi
exec "${REAL_TIMEOUT}" "\$t" "\$@"
EOF
    cat > "${SH}/java" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar java "$@"
ST="${CS_ESTADO}"
case "$1" in -version) echo 'openjdk version "21" (shim)' >&2; exit 0 ;; esac
csv=""; seed=""; ctl=off; dry=0; dur=60; cfg=""; ref=""; repl=""; marker=""; fteto=""; regrava=""; sonda_p=""; regmodo=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --csv-dir) csv="$2" ;; --seed) seed="$2" ;; --controller) ctl="$2" ;; --dry-run) dry=1 ;;
        --duration) dur="$2" ;; --controller-config) cfg="$2" ;; --controller-reference) ref="$2" ;;
        --replication) repl="$2" ;; --marker) marker="$2" ;; --sweep-merge-timeout-sec) fteto="$2" ;;
        --controller-regravar-logout) regrava="$2" ;; --sonda-persistencia-ms) sonda_p="$2" ;;   # regravacao
        --controller-regravar-modo) regmodo="$2" ;;   # so o enxuto grava o campo modo na meta
    esac; shift
done
if [[ -n "${ref}" ]]; then  # como a LigacaoControlador.java: referencia de outro perfil e recusada
    perf="$(sed -n 's/.*"perfil":"\([a-z]*\)".*/\1/p' "${ref}")"
    if [[ "${perf}" != "${repl}" ]]; then
        echo "Erro: referencia ${ref} e do perfil ${perf}, mas --replication e ${repl}" >&2; exit 2
    fi
fi
if [[ "${dry}" -eq 1 ]]; then echo "dry-run, configuracao OK (shim ${ctl})"; exit "$(cat "${ST}/java-dry-rc" 2>/dev/null || echo 0)"; fi
rc="$(cat "${ST}/java-exit-${seed}" 2>/dev/null || echo 0)"
trap 'echo "morto $(vms)" >> "${ST}/java-morto-${seed}"; [[ -f "${ST}/java-ignora-term" ]] || exit 143' TERM
mkdir -p "${csv}"
# ac5-previsto diz aos dubles de F2/F4 que o no vai parar nesta execucao (braco B com ac5-alvo, ou
# java-para-sem-ac5); com ac5-apos-start eles esperam a parada antes de olhar o alvo, sem depender do relogio
if [[ -f "${ST}/ac5-apos-start" && ( ( "${ctl}" == active && -f "${ST}/ac5-alvo" ) || -f "${ST}/java-para-sem-ac5" ) ]]; then
    : > "${ST}/ac5-previsto"
else
    rm -f "${ST}/ac5-previsto"
fi
sha=""; [[ -z "${cfg}" ]] || sha="$(sha256sum "${cfg}" | cut -d' ' -f1)"
[[ -f "${ST}/meta-sha" ]] && sha="$(cat "${ST}/meta-sha")"
atu="por-tipo(AC-2=rest-infinispan,AC-5=rest-infinispan)"; [[ -f "${ST}/meta-atuador" ]] && atu="$(cat "${ST}/meta-atuador")"
pol="por-assinatura"; [[ -f "${ST}/meta-politica" ]] && pol="$(cat "${ST}/meta-politica")"
p2=false; [[ -f "${ST}/meta-p2" ]] && p2="$(cat "${ST}/meta-p2")"
# trilha 1.3 e acao_p1 na meta; meta-acao-p1 troca o valor (S-P1IC)
ap1=AC-7; [[ -f "${ST}/meta-acao-p1" ]] && ap1="$(cat "${ST}/meta-acao-p1")"
# regravacao do logout: com a opcao, a trilha 1.5 e o campo regravacao depois de
# parametros_politica (meta-regravacao troca o campo, em qualquer braco com controlador)
reg=""; esq_dec="decisoes-controlador/1.3"
if [[ -n "${regrava}" ]]; then
    esq_dec="decisoes-controlador/1.5"
    reg=",\"regravacao\":{\"habilitada\":true,\"retroativa_ms\":${regrava},\"periodo_ms\":1000$([[ "${regmodo}" != enxuta ]] || echo ',"modo":"enxuta"')}"
fi
[[ ! -f "${ST}/meta-regravacao" ]] || reg=",\"regravacao\":$(cat "${ST}/meta-regravacao")"
escrever_meta() {
printf '{"tipo":"meta","esquema":"%s","modo":"%s","param_sha256":"%s","atuador":"%s","politica":"%s","parametros_politica":{"k_lag":2,"p2_habilitada":%s,"acao_p1":"%s"}%s}\n' \
    "${esq_dec}" "${ctl}" "${sha}" "${atu}" "${pol}" "${p2}" "${ap1}" "${reg}" > "${csv}/decisoes-rep-001.jsonl"
}
# S29: a TrilhaJsonl grava por uma thread, e a meta pode chegar ao disco depois da ancora.
# java-meta-atraso (N s virtuais): a meta so sai depois da ancora, passados N s e depois de uma leitura da meta que
# saiu com 4 (py-meta-rc, gravado pelo python3 do caso). java-meta-nunca: esta carga nao grava a meta (o arquivo e
# consumido; a carga seguinte grava).
meta_modo=agora
if [[ -f "${ST}/java-meta-nunca" ]]; then rm -f "${ST}/java-meta-nunca"; meta_modo=nunca
elif [[ -f "${ST}/java-meta-atraso" ]]; then meta_modo=atraso; fi
[[ "${ctl}" != off ]] || meta_modo=nunca   # escala: sem controlador o programa nao grava a trilha de decisoes
[[ "${meta_modo}" != agora ]] || escrever_meta
echo "Configuracao: Cli{scenario=S3, seed=${seed}}"
dormir 1
if [[ ! -f "${ST}/java-sem-ancora" ]]; then
    echo "Warm-up ate +30s; medicao a partir de +44s; total ${dur}s"
    vms > "${ST}/ancora-${seed}"
fi
if [[ "${meta_modo}" == atraso ]]; then
    ate=$(( $(vms) + $(cat "${ST}/java-meta-atraso") * 1000 ))
    for k in $(seq 1 600); do
        [[ "$(vms)" -ge "${ate}" ]] && grep -qx 4 "${ST}/py-meta-rc" 2>/dev/null && break
        dormir 0.2
    done
    escrever_meta
fi
# S7: resiste ao SIGTERM ate o SIGKILL do timeout (o timeout manda o TERM ao grupo e mata o sleep; sem o laco, o duble
# terminaria sozinho antes de K)
if [[ -f "${ST}/java-ignora-term" ]]; then while :; do dormir 1; done; fi
t_anc="$(vms)"
if [[ -f "${ST}/ac5-apos-start" ]]; then
    # a parada vem N s depois do start da falha (marcador do injetor ou do orquestrador, ou falha-iniciada
    # dos dubles), e nao a dur/2 do relogio do java; assim cai dentro da janela com qualquer atraso do disparo
    for ((k = 0; k < 2 * dur; k++)); do
        if [[ -f "${ST}/falha-iniciada" ]] || grep -q ' event=start ' "${marker}" 2>/dev/null; then break; fi
        dormir 1
    done
    dormir "$(cat "${ST}/ac5-apos-start")"
else
    dormir "$(( dur / 2 ))"
fi
alvo="-"
# no parado sem AC-5 (por exemplo, um AC-5 FALHOU que parou o no); nao entra na trilha nem na linha
if [[ -f "${ST}/java-para-sem-ac5" ]]; then
    no="$(cat "${ST}/java-para-sem-ac5")"; echo exited > "${ST}/status-${no}"; echo parou >> "${ST}/parou-${no}"
fi
if [[ "${ctl}" == active && -f "${ST}/ac5-alvo" ]]; then
    alvo="$(cat "${ST}/ac5-alvo")"; no="$(no_porta "${alvo##*:}")"
    echo exited > "${ST}/status-${no}"; echo parou >> "${ST}/parou-${no}"
    printf '{"tipo":"acao","operacao":"APLICAR","executada":true,"acao":{"tipo":"AC-5","caches":["sessions-async"],"alvo":"%s","valor":null},"resultado":"APLICADA"}\n' "${alvo}" >> "${csv}/decisoes-rep-001.jsonl"
fi
# AC-7 no braco B (ac7-alvo); sem ac7-sem-reversao, a politica o desfaz antes do fim
if [[ "${ctl}" == active && -f "${ST}/ac7-alvo" ]]; then
    a7="$(cat "${ST}/ac7-alvo")"
    printf '{"tipo":"acao","operacao":"APLICAR","executada":true,"acao":{"tipo":"AC-7","caches":["sessions-async"],"alvo":"%s","valor":null},"origem":"POLITICA","resultado":"APLICADA"}\n' "${a7}" >> "${csv}/decisoes-rep-001.jsonl"
    if [[ ! -f "${ST}/ac7-sem-reversao" ]]; then
        printf '{"tipo":"acao","operacao":"REVERTER","executada":true,"acao":{"tipo":"AC-7","caches":["sessions-async"],"alvo":"%s","valor":null},"origem":"POLITICA","resultado":"APLICADA"}\n' "${a7}" >> "${csv}/decisoes-rep-001.jsonl"
    fi
fi
[[ -f "${ST}/sinal-alvo" ]] && alvo="$(cat "${ST}/sinal-alvo")"
if [[ -f "${ST}/ac5-apos-start" ]]; then
    resto=$(( dur - ($(vms) - t_anc) / 1000 )); [[ "${resto}" -ge 1 ]] || resto=1
    dormir "${resto}"
else
    dormir "$(( dur - dur / 2 ))"
fi
# com ac5-apos-start, a linha de fim (e o religamento que ela dispara) so sai depois do end da falha; sob
# carga o disparo atrasava, a janela passava do fim da carga, o no ja estava religado quando o duble olhava e o
# injetor saia com 0
if [[ -f "${ST}/ac5-apos-start" ]]; then
    for ((k = 0; k < 3000; k++)); do grep -q ' event=end ' "${marker}" 2>/dev/null && break; dormir 1; done
fi
# java-espera-parado-<no> segura a linha de fim ate o no sair de running (S25: F1 ainda em curso)
for f in "${ST}"/java-espera-parado-*; do
    [[ -e "${f}" ]] || continue
    no="${f##*-}"
    for ((k = 0; k < 3000; k++)); do [[ "$(cat "${ST}/status-${no}" 2>/dev/null || echo running)" != running ]] && break; dormir 1; done
done
[[ -f "${ST}/java-pendura" ]] && dormir 100000
# o fim de decisoes traz linhas_perdidas (contrato 1.1+); java-sem-fim: trilha sem a linha fim
if [[ ! -f "${ST}/java-sem-fim" && "${ctl}" != off ]]; then
    fimreg=""; [[ -z "${regrava}" ]] || fimreg=',"regravacao":{"confirmados":2,"regravados":1}'   # trilha 1.5
    printf '{"tipo":"fim","executor_no_prazo":true,"linhas_perdidas":%s%s}\n' "$(cat "${ST}/linhas-perdidas" 2>/dev/null || echo 0)" \
        "${fimreg}" >> "${csv}/decisoes-rep-001.jsonl"
fi
# java-sem-sinal: sem a linha nos dois bracos; java-sem-sinal-<controller>: so naquele braco (S23)
if [[ "${ctl}" != off && ! -f "${ST}/java-sem-sinal" && ! -f "${ST}/java-sem-sinal-${ctl}" ]]; then
    echo "Fim da carga: rep=1 t_fim_carga_ns=$(vms)000000 ac5_alvo=${alvo}"
fi
relig=null
if [[ "${alvo}" != "-" ]]; then
    no="$(no_porta "${alvo##*:}")"
    # como o programa: espera a topologia completa ate --rejoin-timeout-sec (30 s nos parametros dos testes)
    for k in $(seq 1 30); do [[ "$(cat "${ST}/status-${no}")" == running ]] && { relig="$(vms)000000"; break; }; dormir 1; done
    echo "${relig}" > "${ST}/relig-visto-${seed}"
fi
dormir 2
estado=convergiu
[[ "${alvo}" != "-" && "${relig}" == null ]] && estado=sem_rodada_valida
[[ -f "${ST}/conv-estado" ]] && estado="$(cat "${ST}/conv-estado")"
echo "op_id,operation,start_ns,end_ns,replica,return_code,key" > "${csv}/rep-001.csv"
printf '{\n  "t_fim_carga_ns" : 1,\n  "convergencia_estado" : "%s",\n  "t_religamento_ns" : %s\n}\n' "${estado}" "${relig}" \
    > "${csv}/convergencia-resumo-rep-001.json"
# com --sweep-merge-timeout-sec, a trilha de observaveis com a sonda de topologia (2 s, de end - 4 s a end + 60 s,
# em +0,1 s): antes de end + obs-fusao-s, isn3 em 1 e os outros em 2; depois, os tres em 3 (obs-sem-fusao: nunca). Sem
# end, tres amostras com os tres em 3
if [[ -n "${fteto}" && "${ctl}" != off ]]; then
    # com a falha iniciada, a trilha so e escrita depois do end (sob carga, o disparo atrasa e o end vem depois do fim
    # do duble; a trilha real cobre a carga inteira e o controlador fecha depois do end)
    if grep -q ' event=start ' "${marker}" 2>/dev/null; then
        for ((k = 0; k < 3000; k++)); do grep -q ' event=end ' "${marker}" 2>/dev/null && break; dormir 1; done
    fi
    te="$(sed -n 's/.* event=end t_epoch_ns=\([0-9]*\).*/\1/p' "${marker}" 2>/dev/null | head -1)"
    fus="$(cat "${ST}/obs-fusao-s" 2>/dev/null || echo 44)"
    obs_linha() {  # obs_linha <t_ms> <n1> <n2> <n3>
        printf '{"tipo":"topologia","t_ns":%s000000,"anomala":%s,"nos_min":%s,"por_no":[{"no":"127.0.0.1:11222","respondeu":true,"numero_de_nos":%s,"motivo":"m","anomalo":false},{"no":"127.0.0.1:11223","respondeu":true,"numero_de_nos":%s,"motivo":"m","anomalo":false},{"no":"127.0.0.1:11224","respondeu":true,"numero_de_nos":%s,"motivo":"m","anomalo":false}]}\n' \
            "$1" "$([[ "$4" == 3 ]] && echo false || echo true)" "$4" "$2" "$3" "$4"
    }
    {
        printf '{"tipo":"meta","esquema":"observaveis-controlador/1.2","nos_esperados":3}\n'
        if [[ -n "${te}" ]]; then
            for ((k = -4; k <= 60; k += 2)); do
                t=$(( te / 1000000 + k * 1000 + 100 ))
                if [[ ! -f "${ST}/obs-sem-fusao" && $(( k * 1000 + 100 )) -ge $(( fus * 1000 )) ]]; then obs_linha "${t}" 3 3 3
                else obs_linha "${t}" 2 2 1; fi
            done
        else
            for k in 0 2 4; do obs_linha "$(( $(vms) - 10000 + k * 1000 ))" 3 3 3; done
        fi
    } > "${csv}/observaveis-rep-001.jsonl"
fi
# com --sweep-merge-timeout-sec, a checagem de fusao antes da varredura (EsperaFusao) grava fusao-rep-001.json;
# java-sem-fusao: sem fusao no teto, a varredura nao roda e varredura-rep-001.erro.txt traz o motivo
if [[ -n "${fteto}" ]]; then
    tv="$(vms)000000"
    if [[ -f "${ST}/java-sem-fusao" ]]; then
        printf '{\n  "fundiu" : false,\n  "teto_s" : %s,\n  "t_vista_ns" : null\n}\n' "${fteto}" > "${csv}/fusao-rep-001.json"
        echo "sem fusao antes da varredura: os tres nos nao mostraram a mesma vista de 3 membros ate end + ${fteto} s (shim)" \
            > "${csv}/varredura-rep-001.erro.txt"
    else
        printf '{\n  "fundiu" : true,\n  "teto_s" : %s,\n  "t_vista_ns" : %s\n}\n' "${fteto}" "${tv}" > "${csv}/fusao-rep-001.json"
    fi
fi
# regravacao do logout: os arquivos do programa (cabecalho e uma linha de dados)
if [[ -n "${regrava}" && ! -f "${ST}/java-sem-regravacoes" ]]; then
    printf 't_ns,usuario,lado\n%s000000,u1,maioria\n' "$(vms)" > "${csv}/regravacoes-rep-001.csv"
fi
if [[ -n "${sonda_p}" && ! -f "${ST}/java-sem-persistencia" ]]; then
    printf 't_ns,no,logouts_visiveis\n%s000000,isn1,1\n' "$(vms)" > "${csv}/persistencia-rep-001.csv"
fi
# artefato do podman machine ssh no Git Bash (known_hosts num arquivo NUL no diretorio corrente)
[[ -f "${ST}/java-cria-nul" ]] && : > "${csv}/NUL"
echo "Total de operacoes: 1"
exit "${rc}"
EOF
    cat > "${SH}/podman" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar podman "$@"
ST="${CS_ESTADO}"
cmd="$1"; shift
case "${cmd}" in
    inspect)
        fmt=""; if [[ "$1" == "-f" ]]; then fmt="$2"; shift 2; fi
        no="$1"
        est="$(cat "${ST}/status-${no}" 2>/dev/null || echo running)"
        [[ "${est}" == ausente ]] && exit 125
        case "${fmt}" in
            *State.Status*) echo "${est}" ;;
            *State.Pid*) if [[ "${est}" == running ]]; then pid_no "${no}"; else echo 0; fi ;;
            *StartedAt.UnixMilli*) cat "${ST}/iniciado-ms-${no}" 2>/dev/null || echo 1000 ;;
            *FinishedAt.UnixMilli*) cat "${ST}/parado-ms-${no}" 2>/dev/null || echo 0 ;;
            *State.ExitCode*) cat "${ST}/exitcode-${no}" 2>/dev/null || echo 0 ;;
            *LogConfig.Type*) cat "${ST}/log-driver" 2>/dev/null || echo k8s-file ;;
            *) echo '[{}]' ;;
        esac ;;
    kill) no="$1"; echo exited > "${ST}/status-${no}"; vms > "${ST}/parado-ms-${no}"; echo 137 > "${ST}/exitcode-${no}"; echo parou >> "${ST}/parou-${no}" ;;
    start)
        no="$1"
        [[ -f "${ST}/start-falha-${no}" ]] && { echo "Error: start (shim)" >&2; exit 125; }
        [[ -f "${ST}/start-nao-volta-${no}" ]] && exit 0
        if [[ "$(cat "${ST}/status-${no}" 2>/dev/null || echo running)" != running ]]; then vms > "${ST}/iniciado-ms-${no}"; fi
        echo running > "${ST}/status-${no}"; rm -f "${ST}/link-$(pid_no "${no}")" "${ST}/netem-$(pid_no "${no}")"; echo "${no}"
        rm -f "${ST}/loggers-${no}" ;;  # o nivel posto pela REST nao sobrevive ao reinicio
    version) echo "Version: 5.0.0 (shim)" ;;
    ps) cat "${ST}/podman-ps" 2>/dev/null || true ;;   # escala (S40): conteineres que sobraram de outra campanha
    # o log do servidor (A1-POLITICA carregada na criacao do sessions-async, ISPN000093 na fusao); o down apaga
    logs) cat "${ST}/logs-${@: -1}" 2>/dev/null ;;
    # jcmd <main> VM.system_properties na JVM do no (as -D do compose do ultimo up; jcmd-falha: erro)
    exec) [[ -f "${ST}/jcmd-falha" ]] && { echo "jcmd: falha (shim)" >&2; exit 1; }
          echo "java.version=21"; cat "${ST}/fd-props" 2>/dev/null ;;
    *) exit 0 ;;
esac
EOF
    cat > "${SH}/podman-compose" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar podman-compose "$@"
ST="${CS_ESTADO}"
acao="${@: -1}"; [[ "${acao}" == "-d" ]] && acao=up
# escala: os nos do compose dado em -f (container_name: isnK, com ou sem aspas)
arq=""; while [[ $# -gt 0 ]]; do [[ "$1" == -f ]] && arq="$2"; shift; done
nos="$(sed -n 's/^ *container_name: *"\{0,1\}\(isn[0-9]*\)"\{0,1\} *$/\1/p' "${arq}" 2>/dev/null | paste -sd' ' -)"
[[ -n "${nos}" ]] || nos="isn1 isn2 isn3"
echo "${nos}" > "${ST}/nos"
case "${acao}" in
    down) for n in ${nos}; do echo ausente > "${ST}/status-${n}"; done
          rm -rf "${ST}/caches"; rm -f "${ST}"/netem-* "${ST}"/clsact-* "${ST}"/prio-* "${ST}"/link-* "${ST}"/logs-* "${ST}"/loggers-*
          # o down solta o swap das JVMs; meminfo-apos-down-<n> vira o /proc/meminfo depois do n-esimo down
          nd=$(( $(cat "${ST}/downs" 2>/dev/null || echo 0) + 1 )); echo "${nd}" > "${ST}/downs"
          [[ -f "${ST}/meminfo-apos-down-${nd}" ]] && cp "${ST}/meminfo-apos-down-${nd}" "${CS_SHIM_DIR}/meminfo" ;;
    up) [[ -f "${ST}/compose-up-falha" ]] && exit 1
        # as -Djgroups.fd_all3.* do compose dado (o do braco AF), para o jcmd do duble de podman
        grep -o -- '-Djgroups[.]fd_all3[.][a-z]*=[0-9]*' "${arq}" 2>/dev/null | sed 's/^-D//' | sort -u > "${ST}/fd-props"
        [[ -f "${ST}/fd-props-forcado" ]] && cp "${ST}/fd-props-forcado" "${ST}/fd-props"
        t="$(vms)"; [[ -f "${ST}/started-velho" ]] && t=1000
        for n in ${nos}; do echo running > "${ST}/status-${n}"; echo "${t}" > "${ST}/iniciado-ms-${n}"; done ;;
esac
exit 0
EOF
    cat > "${SH}/sudo" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar sudo "$@"
ST="${CS_ESTADO}"
[[ "$1" == "-n" ]] && shift
if [[ "$1" == "true" ]]; then exit 0; fi
if [[ "$1" == "readlink" ]]; then
    p="${2#/proc/}"; pid="${p%%/*}"
    if [[ "${pid}" == 1 || -f "${ST}/netns-host-${pid}" ]]; then echo "net:[4026531840]"; else echo "net:[40265${pid}]"; fi
    exit 0
fi
exec "$@"
EOF
    cat > "${SH}/readlink" <<'EOF'
#!/usr/bin/env bash
p="${1#/proc/}"; pid="${p%%/*}"
if [[ "${pid}" == 1 || -f "${CS_ESTADO}/netns-host-${pid}" ]]; then echo "net:[4026531840]"; else echo "net:[40265${pid}]"; fi
EOF
    cat > "${SH}/nsenter" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar nsenter "$@"
pid=""
while [[ $# -gt 0 ]]; do case "$1" in -t) pid="$2"; shift 2 ;; -n) shift ;; *) break ;; esac; done
export CS_NETNS_PID="${pid}"
exec "$@"
EOF
    cat > "${SH}/tc" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar tc "pid=${CS_NETNS_PID:-?}" "$@"
ST="${CS_ESTADO}"; p="${CS_NETNS_PID:-0}"
# o netns de um no parado nao existe (o nsenter falha); isn<n> tem o PID 1000 + n nos shims
k=$(( p - 1000 ))
if [[ "${k}" -ge 1 && "${k}" -le "$(nos_compose | wc -w)" && "$(cat "${ST}/status-isn${k}" 2>/dev/null || echo running)" != running ]]; then
    echo "nsenter: cannot open /proc/${p}/ns/net: No such file or directory" >&2; exit 1
fi
f="${ST}/netem-${p}"
case "$*" in
    "qdisc add dev eth0 root netem"*)
        if [[ -f "${ST}/tc-rejeita-netem" ]]; then echo "Error: Specified qdisc kind is unknown." >&2; exit 2; fi
        if [[ -f "${f}" || -f "${ST}/prio-${p}" ]]; then echo "Error: Exclusivity flag on, cannot modify." >&2; exit 2; fi
        # tc-netem-some: o add de verdade (nao o da sonda, delay 1ms) "passa" sem deixar netem (falha nao efetiva)
        if [[ -f "${ST}/tc-netem-some" && "$*" != *"delay 1ms"* ]]; then exit 0; fi
        echo "$*" > "${f}" ;;
    "qdisc del dev eth0 root")
        if [[ -f "${ST}/tc-del-falha" && "$(cat "${ST}/tc-del-n" 2>/dev/null || echo 0)" -ge 1 ]]; then exit 0; fi
        if [[ -f "${f}" ]]; then rm -f "${f}"; echo $(( $(cat "${ST}/tc-del-n" 2>/dev/null || echo 0) + 1 )) > "${ST}/tc-del-n"
        else echo "Error: Cannot delete qdisc with handle of zero." >&2; exit 2; fi ;;
    "qdisc show dev eth0")
        out="qdisc noqueue 0: root refcnt 2"
        [[ -f "${f}" ]] && out="qdisc netem 8001: root refcnt 2 limit 1000 delay 20ms  13ms"
        # S26h: raiz ocupada por um prio de fora no no <pid> so depois da ancora (o K1 passa; o disparo do F3 ve)
        if [[ -f "${ST}/tc-prio-apos-ancora" && "${p}" == "$(cat "${ST}/tc-prio-apos-ancora")" ]] && compgen -G "${ST}/ancora-*" > /dev/null; then
            out="qdisc prio 1: root refcnt 2 bands 3"
        fi
        [[ -f "${ST}/clsact-${p}" ]] && out+=$'\n'"qdisc clsact ffff: parent ffff:fff1"
        [[ -f "${ST}/prio-${p}" ]] && out=$'qdisc prio 1: root refcnt 2 bands 3\nqdisc netem 30: parent 1:3 limit 1000 loss 20%'
        echo "${out}" ;;
esac
EOF
    cat > "${SH}/ip" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar ip "pid=${CS_NETNS_PID:-?}" "$@"
f="${CS_ESTADO}/link-${CS_NETNS_PID:-0}"
mostrar() {
    if [[ -f "${f}" ]]; then echo "2: eth0@if7: <BROADCAST,MULTICAST> mtu 1500 qdisc noqueue state DOWN mode DEFAULT"
    else echo "2: eth0@if7: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc noqueue state UP mode DEFAULT"; fi
}
case "$*" in
    "link show dev eth0"|"-o link show dev eth0") mostrar ;;
    "link set dev eth0 down") : > "${f}" ;;
    "link set dev eth0 up") rm -f "${f}" ;;
    *) exit 1 ;;
esac
EOF
    cat > "${SH}/iptables" <<'EOF'
#!/usr/bin/env bash
printf -- '-P INPUT ACCEPT\n-P FORWARD ACCEPT\n-P OUTPUT ACCEPT\n'
[[ -f "${CS_ESTADO}/iptables-residuo-${CS_NETNS_PID:-0}" ]] && echo "-A INPUT -s 10.89.0.3/32 -j DROP"
exit 0
EOF
    cat > "${SH}/curl" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
ST="${CS_ESTADO}"
out=""; fmt=""; metodo=GET; dados=""; url=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) out="$2"; shift 2 ;; -w) fmt="$2"; shift 2 ;; -X) metodo="$2"; shift 2 ;;
        --data-binary) dados="${2#@}"; shift 2 ;; -K) shift 2 ;; -H|--max-time) shift 2 ;;
        -*) shift ;; *) url="$1"; shift ;;
    esac
done
cat > /dev/null
registrar curl "${metodo}" "${url}"
porta="${url#*://*:}"; porta="${porta%%/*}"; alvo="$(no_porta "${porta}")"
codigo() { [[ -n "${fmt}" ]] && printf '%s' "$1"; }
corpo() { if [[ -n "${out}" ]]; then printf '%s' "$1" > "${out}"; else printf '%s' "$1"; fi; }
if [[ "$(cat "${ST}/status-${alvo}" 2>/dev/null || echo running)" != running ]]; then codigo 000; exit 7; fi
caminho="${url#*://*/}"
case "${caminho}" in
    rest/v2/cache-managers/default/health)
        tot="$(nos_compose | wc -w)"
        n=0; for x in $(nos_compose); do [[ "$(cat "${ST}/status-${x}" 2>/dev/null || echo running)" == running ]] && n=$((n + 1)); done
        [[ -f "${ST}/saude-nunca-volta" && -f "${ST}/parou-isn2" ]] && n=$(( tot - 1 ))
        [[ -f "${ST}/saude-ruim" ]] && n=$(( tot - 1 ))
        st=HEALTHY; [[ "${n}" == "${tot}" ]] || st=DEGRADED
        corpo "{\"cluster_health\":{\"cluster_name\":\"c\",\"health_status\":\"${st}\",\"number_of_nodes\":${n},\"node_names\":[]},\"cache_health\":[]}"
        codigo 200 ;;
    rest/v2/container)
        v=true; [[ -f "${ST}/rebal-off" ]] && v=false
        corpo "{\"version\":\"15.0.21.Final\",\"rebalancing_enabled\":${v}}"; codigo 200 ;;
    rest/v2/caches/*\?action=get-availability)
        corpo "$(cat "${ST}/disponibilidade" 2>/dev/null || echo AVAILABLE)"; codigo 200 ;;
    rest/v2/caches/*\?action=config)
        c="${caminho#rest/v2/caches/}"; c="${c%%\?*}"
        if [[ ! -f "${ST}/caches/${c}.json" ]]; then corpo "nao existe"; codigo 404; exit 0; fi
        b="$(cat "${ST}/caches/${c}.json")"
        [[ -f "${ST}/config-diverge-${c}" ]] && b="${b/17500/15000}"
        corpo "{\"${c}\":${b}}"; codigo 200 ;;
    rest/v2/logging/loggers/*)
        # PUT .../loggers/<categoria>?level=<nivel> por no; logger-put-falha -> 400
        cat="${caminho#rest/v2/logging/loggers/}"; nivel="${cat#*\?level=}"; cat="${cat%%\?*}"
        if [[ -f "${ST}/logger-put-falha" ]]; then corpo "ISPN080036: Invalid level"; codigo 400; exit 0; fi
        f="${ST}/loggers-${alvo}"; touch "${f}"; grep -v "^${cat} " "${f}" > "${f}.n"; echo "${cat} ${nivel}" >> "${f}.n"; mv "${f}.n" "${f}"
        corpo ""; codigo 204 ;;
    rest/v2/logging/loggers)
        # formato do Infinispan 15.0.21; logger-diverge-<no>: ERROR no lugar do nivel guardado
        b='[{"name":"","level":"INFO","appenders":["STDOUT","FILE"]}'
        if [[ -f "${ST}/loggers-${alvo}" ]]; then
            while read -r c n; do
                [[ -f "${ST}/logger-diverge-${alvo}" ]] && n=ERROR
                b+=",{\"name\":\"${c}\",\"level\":\"${n}\",\"appenders\":[]}"
            done < "${ST}/loggers-${alvo}"
        fi
        corpo "${b}]"; codigo 200 ;;
    rest/v2/caches/*)
        c="${caminho#rest/v2/caches/}"
        if [[ "${metodo}" == POST ]]; then
            if [[ "${c}" == sessions-async && -f "${ST}/a1-post-falha" ]] && grep -q PoliticaFusaoSessoes "${dados}"; then
                corpo "ISPN000327: Cannot find class br.unipampa.tcc.servidor.PoliticaFusaoSessoes (shim)"; codigo 500; exit 0
            fi
            mkdir -p "${ST}/caches"; tr -d '\r\n' < "${dados}" > "${ST}/caches/${c}.json"
            if [[ "${c}" == sessions-async ]] && { grep -q PoliticaFusaoSessoes "${dados}" || [[ -f "${ST}/a1-log-sempre" ]]; }; then
                for n in $(nos_compose); do
                    [[ -f "${ST}/a1-sem-log-${n}" ]] || echo "2026-11-07 12:00:00,000 INFO  [b.u.t.s.PoliticaFusaoSessoes] A1-POLITICA carregada classe=br.unipampa.tcc.servidor.PoliticaFusaoSessoes versao=0.1.0-SNAPSHOT (shim)" >> "${ST}/logs-${n}"
                done
            fi
            corpo ""; codigo 200
        else corpo "{}"; codigo 200; fi ;;
    *) corpo "?"; codigo 404 ;;
esac
exit 0
EOF
    cat > "${SH}/systemd-run" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar systemd-run "$@"
ST="${CS_ESTADO}"
[[ -f "${ST}/systemd-run-falha" ]] && exit 1
u=""; for a in "$@"; do [[ "${a}" == --unit=* ]] && u="${a#--unit=}"; done
: > "${ST}/timer-${u}"
EOF
    cat > "${SH}/systemctl" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar systemctl "$@"
ST="${CS_ESTADO}"
case "$1" in
    stop) u="${2%.timer}"; [[ -f "${ST}/desarme-falha" ]] || rm -f "${ST}/timer-${u}" ;;
    list-timers) for f in "${ST}"/timer-*; do [[ -e "${f}" ]] && echo "n/a ${f##*/timer-}.timer ${f##*/timer-}.service"; done ;;
    is-active) [[ -f "${ST}/h4-inativa" ]] && exit 3; exit 0 ;;
esac
exit 0
EOF
    cat > "${SH}/flock" <<'EOF'
#!/usr/bin/env bash
conf=1
while [[ $# -gt 0 && "$1" == -* ]]; do case "$1" in -E) conf="$2"; shift 2 ;; *) shift ;; esac; done
shift
[[ -f "${CS_ESTADO}/lock-ocupado" ]] && exit "${conf}"
exec "$@"
EOF
    cat > "${SH}/pgrep" <<'EOF'
#!/usr/bin/env bash
echo 4242
EOF
    cat > "${SH}/df" <<'EOF'
#!/usr/bin/env bash
echo "Filesystem 1048576-blocks Used Available Capacity Mounted on"
echo "/dev/mapper/vg 28000 1000 $(cat "${CS_ESTADO}/df-livre" 2>/dev/null || echo 100000) 5% /"
EOF
    cat > "${SH}/coletor-falso.sh" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar coletor "$@"
saida=""; while [[ $# -gt 0 ]]; do [[ "$1" == --saida ]] && saida="$2"; shift; done
echo "t_epoch_ns,fonte,cpu_usec_acum,mem_bytes,steal_usec_acum,estado" > "${saida}/recursos-rep-001.csv"
# como o real: a primeira amostra logo depois do cabecalho (coletor-sem-amostra: nunca)
[[ -f "${CS_ESTADO}/coletor-sem-amostra" ]] || echo "$(vms)000000,vm,1,1,0,ok" >> "${saida}/recursos-rep-001.csv"
trap 'echo "{\"fim\":true}" > "${saida}/recursos-meta-rep-001.json"; exit 0' TERM
while :; do dormir 1; done
EOF
    cat > "${SH}/inject-partition-falso.sh" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar inject-partition "$@"
ST="${CS_ESTADO}"
heal=0; no=""; dur=0; marker=""
while [[ $# -gt 0 ]]; do
    case "$1" in --heal) heal=1; shift ;; --minority) no="$2"; shift 2 ;; --duration) dur="$2"; shift 2 ;;
        --marker) marker="$2"; shift 2 ;; *) shift ;; esac
done
if [[ "${heal}" -eq 1 ]]; then [[ -f "${ST}/heal-falha" ]] && exit 1; rm -f "${ST}"/clsact-*; exit 0; fi
# S36: o end e, 44 s depois dele, a linha de fusao do servidor (UTC, ms, com o codigo de cor), nos tres nos
fim_f2() {
    local te t ts n
    te="$(vms)"; echo "fault=F2 node=${no} event=end t_epoch_ns=${te}000000" >> "${marker}"
    [[ -f "${ST}/sem-fusao-log" ]] && return 0
    t=$(( te + $(cat "${ST}/ispn-fusao-s" 2>/dev/null || echo 44) * 1000 )); ts="$(date -u -d "@$(( t / 1000 ))" '+%Y-%m-%d %H:%M:%S'),$(printf '%03d' $(( t % 1000 )))"
    for n in $(nos_compose); do
        printf '\033[0m%s INFO  [o.i.CLUSTER] ISPN000093: Received new, MERGED cluster view for channel cluster-tcc: MergeView::[isn2-1|6] (3) [isn2-1, isn1-2, isn3-3], 2 subgroups: [isn3-3|5] (1) [isn3-3], [isn2-1|5] (2) [isn2-1, isn1-2]\033[m\n' "${ts}" >> "${ST}/logs-${n}"
    done
}
p="$(pid_no "${no}")"
# inj-sem-start omite o marcador de inicio (o real nunca omite; e o caso negativo do alvo parado pelo AC-5)
[[ -f "${ST}/inj-sem-start" ]] || echo "fault=F2 node=${no} event=start t_epoch_ns=$(vms)000000" >> "${marker}"
: > "${ST}/falha-iniciada"
: > "${ST}/clsact-${p}"
# a linha que o inject-partition.sh real escreve depois de conferir o corte
[[ -f "${ST}/inj-sem-ok" ]] || echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] inject-partition.sh: OK: ${no} nao conecta a nenhum par em :7800"
trap 'rm -f "${ST}/clsact-${p}"; echo "fault=F2 node=${no} event=end t_epoch_ns=$(vms)000000" >> "${marker}"; exit 143' TERM
dormir "${dur}"
# com ac5-previsto, a parada do java cai dentro da janela tambem com o host carregado
if [[ -f "${ST}/ac5-previsto" ]]; then
    for ((k = 0; k < 3000; k++)); do [[ "$(cat "${ST}/status-${no}" 2>/dev/null || echo running)" != running ]] && break; dormir 1; done
fi
# como o real: no-alvo parado no fim da janela (AC-5) -> o netns sumiu, a soma dos contadores pelo
# nsenter falha sob set -euo pipefail e o trap sai com 1, gravando o end
if [[ "$(cat "${ST}/status-${no}" 2>/dev/null || echo running)" != running ]]; then
    rm -f "${ST}/clsact-${p}"
    fim_f2
    exit 1
fi
[[ -f "${ST}/del-falha" ]] || rm -f "${ST}/clsact-${p}"
fim_f2
exit "$(cat "${ST}/inj-rc" 2>/dev/null || echo 0)"
EOF
    cat > "${SH}/inject-netdegrade-falso.sh" <<'EOF'
#!/usr/bin/env bash
source "${CS_SHIM_DIR}/_comum.sh"
registrar inject-netdegrade "$@"
ST="${CS_ESTADO}"
heal=0; no=""; dur=0; marker=""
while [[ $# -gt 0 ]]; do
    case "$1" in --heal) heal=1; shift ;; --target) no="$2"; shift 2 ;; --duration) dur="$2"; shift 2 ;;
        --marker) marker="$2"; shift 2 ;; *) shift ;; esac
done
if [[ "${heal}" -eq 1 ]]; then [[ -f "${ST}/heal-falha" ]] && exit 1; rm -f "${ST}"/prio-*; exit 0; fi
for n in $(nos_compose); do : > "${ST}/prio-$(pid_no "${n}")"; done
[[ -f "${ST}/inj-sem-start" ]] || echo "fault=F4 node=${no} event=start t_epoch_ns=$(vms)000000" >> "${marker}"
: > "${ST}/falha-iniciada"
pares=""; for n in $(nos_compose); do [[ "${n}" == "${no}" ]] || pares+="${pares:+ }${n}"; done
# a linha que o inject-netdegrade.sh real escreve logo depois do start
[[ -f "${ST}/inj-sem-aplicada" ]] || echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] inject-netdegrade.sh: degradacao aplicada: alvo ${no}, pares ${pares}, direcao both"
# como o real: verificacao por ping (200 x 0,2 s = 40 s); com o alvo
# parado durante o ping, sem resumo ou perda fora de 3 sigma: exit 6 e end no fim do ping, nao no fim da janela
ping_s="$(cat "${ST}/f4-ping-s" 2>/dev/null || echo 40)"
dormir "${ping_s}"
# com ac5-previsto, o ping so acaba depois da parada do java (a parada cai dentro dele com o host carregado)
if [[ -f "${ST}/ac5-previsto" ]]; then
    for ((k = 0; k < 3000; k++)); do [[ "$(cat "${ST}/status-${no}" 2>/dev/null || echo running)" != running ]] && break; dormir 1; done
fi
if [[ "$(cat "${ST}/status-${no}" 2>/dev/null || echo running)" != running ]]; then
    echo "Erro: a degradacao nao se efetivou ou nao foi mensuravel: sem resumo de ping (duble)" >&2
    rm -f "${ST}"/prio-*
    echo "fault=F4 node=${no} event=end t_epoch_ns=$(vms)000000" >> "${marker}"
    exit 6
fi
resto=$(( dur - ping_s )); [[ "${resto}" -le 0 ]] || dormir "${resto}"
# como o real: alvo parado no fim da janela -> contadores zerados, exit 6
if [[ "$(cat "${ST}/status-${no}" 2>/dev/null || echo running)" != running ]]; then
    rm -f "${ST}"/prio-*
    echo "fault=F4 node=${no} event=end t_epoch_ns=$(vms)000000" >> "${marker}"
    exit 6
fi
[[ -f "${ST}/del-falha" ]] || rm -f "${ST}"/prio-*
echo "fault=F4 node=${no} event=end t_epoch_ns=$(vms)000000" >> "${marker}"
exit "$(cat "${ST}/inj-rc" 2>/dev/null || echo 0)"
EOF
    chmod +x "${SH}"/*
}

# ----------------------------------------------------------------------------- caso
H4_ID="calibracao-20261107T120000Z"
novo_caso() {  # novo_caso <nome> [escala]
    CASO="${TMP}/$1"
    SH="${CASO}/shims"; ST="${CASO}/estado"; OUT="${CASO}/saida"; H4R="${CASO}/run"
    mkdir -p "${ST}" "${OUT}" "${H4R}/${H4_ID}"
    : > "${H4R}/.cs-shim"
    criar_shims "${SH}"
    JAR="${CASO}/workload.jar"; echo "jar falso $1" > "${JAR}"; JAR_SHA="$(sha256sum "${JAR}" | cut -d' ' -f1)"
    export CS_SHIM_DIR="${SH}" CS_ESTADO="${ST}" CS_ESCALA="${2:-20}" CS_T0_MS="$(agora_real_ms)"
    export CS_MODO_TESTE=1 CS_TTY_ARQUIVO="${ST}/tty" CS_PASSWORD="segredo" PODMAN="sudo podman" \
        PODMAN_COMPOSE="sudo podman-compose" JAVA="java" CS_H4_RUN="${H4R}" CS_COLETOR="${SH}/coletor-falso.sh" \
        CS_INJ_PART="${SH}/inject-partition-falso.sh" CS_INJ_DEGR="${SH}/inject-netdegrade-falso.sh"
    export PATH_TESTE="${SH}:${PATH}"
    unset CS_DIR_CACHES CS_COMPOSE_ARQ   # so os casos fatoriais os definem
    : > "${ST}/chamadas.log"
    HOJE="$("${REAL_DATE}" +%F)"
    BOOT="$(cat "${SH}/boot_id")"
    parametros
    controlador
    amostras
}

parametros() {  # parametros [f3] [chave=valor ...]: campanha-s3/1 (ou /2 com "f3") com origem "teste" em tudo
    "${REAL_PY}" -I - "${CASO}/parametros.json" "$@" <<'PY'
import json, sys
v = {"duracao_s": 60, "warmup_min_s": 30, "inj_offset_s": 10, "f1_no": "isn2", "f1_dur_s": 20, "f2_no": "isn3",
     "f2_dur_s": 20, "f4_no": "isn3", "f4_severidade": "N3", "f4_direcao": "both", "f4_dur_s": 20,
     "hotrod_timeout_ms": 2000, "convergencia_teto_s": 60, "convergencia_periodo_s": 5, "w_recovery_s": 30,
     "religamento_prazo_s": 30, "exec_teto_s": 200, "encerramento_folga_s": 2, "volume_exec_mb": 10}
esquema = "campanha-s3/1"
args = sys.argv[2:]
if args[:1] == ["f3"]:
    esquema, args = "campanha-s3/2", args[1:]
    v.update({"f3_no": "isn2", "f3_delay_ms": 20, "f3_jitter_ms": 13, "f3_distribuicao": "normal", "f3_dur_s": 40})
for kv in args:
    k, x = kv.split("=", 1)
    if x.lstrip("-").isdigit():
        x = int(x)
    else:
        try:
            x = float(x)   # carga S3 parametrizada: s3_logout_prob=0.9
        except ValueError:
            pass
    v[k] = x
obj = {"esquema": esquema, "versao": "teste",
       "parametros": {k: {"valor": x, "origem": "teste"} for k, x in v.items()}}
open(sys.argv[1], "w", encoding="utf-8").write(json.dumps(obj))
PY
    PARAMS="${CASO}/parametros.json"; PARAMS_SHA="$(sha256sum "${PARAMS}" | cut -d' ' -f1)"
}

controlador() {  # controlador [sem-politica]
    if [[ "${1:-}" == sem-politica ]]; then
        echo '{"versao":"t","wNs":5000000000,"defasagem":{"lagInMs":2000,"lagOutMs":1000,"passoLeituraMs":20,"origem":{}}}' > "${CASO}/controlador.json"
    else
        echo '{"versao":"t","wNs":5000000000,"politica":{"kLag":2,"tetoLagMs":2000,"tRebNs":60000000000,"cotaAc5":1,"p2Habilitada":false,"acaoP1":"AC-7","origem":{"acaoP1":"teste"}},"defasagem":{"lagInMs":2000,"lagOutMs":1000,"passoLeituraMs":20,"origem":{}}}' > "${CASO}/controlador.json"
    fi
    CTRL="${CASO}/controlador.json"; CTRL_SHA="$(sha256sum "${CTRL}" | cut -d' ' -f1)"
    # uma referencia por perfil (o programa recusa a de outro perfil; o duble de java tambem)
    echo '{"esquema":"referencia-p99/1","cenario":"S3","perfil":"async","p99_ns":{"Login":10000000000}}' > "${CASO}/referencia-async.json"
    echo '{"esquema":"referencia-p99/1","cenario":"S3","perfil":"sync","p99_ns":{"Login":10000000000}}' > "${CASO}/referencia-sync.json"
    REF_A="${CASO}/referencia-async.json"; REF_A_SHA="$(sha256sum "${REF_A}" | cut -d' ' -f1)"
    REF_S="${CASO}/referencia-sync.json"; REF_S_SHA="$(sha256sum "${REF_S}" | cut -d' ' -f1)"
    REFS=(--referencia-async "${REF_A}" --referencia-async-sha256 "${REF_A_SHA}" --referencia-sync "${REF_S}" --referencia-sync-sha256 "${REF_S_SHA}")
}

amostras() {  # amostras [io_full_por_amostra_s]: arquivo do amostrador cobrindo o tempo virtual do caso
    "${REAL_PY}" -I - "${H4R}/${H4_ID}/amostras.txt" "${CS_T0_MS}" "${1:-0}" <<'PY'
import sys
arq, t0_ms, degrau = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
linhas = ["# tcc-amostrador-infra v1 id=calibracao-20261107T120000Z inicio=2026-11-07T12:00:00+00:00 boot_id=b "
          "host=vm disco=sda periodo_s=1 pid=1 versao_script_sha256=%s" % ("0" * 64)]
full = 10 * 10**6
for k in range(-200, 30000):
    t = t0_ms * 1000 + k * 10**6
    full += int(degrau * 10**6)
    linhas.append("%d.%06d %d.000000 io 7 %d cpu 3 - mem 0 0 sda %s"
                  % (t // 10**6, t % 10**6, 1000 + k + 200, full, " ".join(["1"] * 17)))
open(arq, "w", encoding="ascii", newline="\n").write("\n".join(linhas) + "\n")
PY
}

python_anota_meta() {  # python3 no PATH do caso: o real, anotando em py-meta-rc o exit de cada "conferir meta"
    # (so a chamada "-I <...>/campanha_s3_conferir.py meta ...": os motivos com "meta" passados a outros python nao contam)
    cat > "${SH}/python3" <<EOF
#!/usr/bin/env bash
rc=0; "${REAL_PY}" "\$@" || rc=\$?
[[ "\$2" != *campanha_s3_conferir.py || "\$3" != meta ]] || echo "\${rc}" >> "\${CS_ESTADO}/py-meta-rc"
exit "\${rc}"
EOF
    chmod +x "${SH}/python3"
}

matriz_calib() {  # matriz_calib "<CELULA:calibracao:N>,..."
    "${REAL_PY}" -I "${MATRIZ_PY}" gerar --modo calibracao --celulas "$1" --ordem-seed 7 --s0 60000 \
        --passo-semente 100 --i0 0 --saida "${CASO}/matriz.tsv" > /dev/null
    MAT="${CASO}/matriz.tsv"; MAT_SHA="$(sha256sum "${MAT}" | cut -d' ' -f1)"
}
matriz_aval() {  # matriz_aval "<CELULA:teste:N>,..."
    "${REAL_PY}" -I "${MATRIZ_PY}" gerar --modo avaliacao --nucleo "$1" --ordem-seed 7 --s0 70000 \
        --passo-semente 100 --i0 0 --b0 1 --saida "${CASO}/matriz.tsv" > /dev/null
    MAT="${CASO}/matriz.tsv"; MAT_SHA="$(sha256sum "${MAT}" | cut -d' ' -f1)"
}

# ---- matriz fatorial
matriz_fat() {  # matriz_fat "<nucleo>" ["<extras>"]: matriz fatorial (14 colunas, coluna fusao)
    "${REAL_PY}" -I "${MATRIZ_PY}" gerar --modo fatorial --nucleo "$1" ${2:+--extras "$2"} --ordem-seed 7 --s0 80000 \
        --passo-semente 100 --i0 0 --b0 0 --saida "${CASO}/matriz.tsv" > /dev/null
    MAT="${CASO}/matriz.tsv"; MAT_SHA="$(sha256sum "${MAT}" | cut -d' ' -f1)"
}
caches_fat() {  # caches_fat [sem-a1|a1-pnn]: os seis JSON do repositorio e o sessions-async-a1.json (A1) em CS_DIR_CACHES
    CACHES_T="${CASO}/caches"; mkdir -p "${CACHES_T}"
    cp "${RAIZ}"/cluster/caches/{sessions,counters,sessions-async,counters-async,canario,canario-async}.json "${CACHES_T}/"
    case "${1:-}" in
        sem-a1) rm -f "${CACHES_T}/sessions-async-a1.json" ;;
        a1-pnn) cp "${CACHES_T}/sessions-async.json" "${CACHES_T}/sessions-async-a1.json" ;;
        *) sed 's/"merge-policy":"PREFERRED_NON_NULL"/"merge-policy":"br.unipampa.tcc.servidor.PoliticaFusaoSessoes"/' \
               "${CACHES_T}/sessions-async.json" > "${CACHES_T}/sessions-async-a1.json" ;;
    esac
    export CS_DIR_CACHES="${CACHES_T}"
}
compose_fat() {  # compose_fat [sem-jar|dois-nos|sem-arquivo]: compose do caso com o JAR da extensao em server/lib dos tres nos
    mkdir -p "${CASO}/cluster" "${CASO}/extensao-servidor/target"
    EXT="${CASO}/extensao-servidor/target/tcc-extensao-servidor.jar"; echo "jar da extensao falso" > "${EXT}"
    EXT_SHA="$(sha256sum "${EXT}" | cut -d' ' -f1)"
    local n=3
    case "${1:-}" in sem-jar) n=0 ;; dois-nos) n=2 ;; sem-arquivo) rm -f "${EXT}" ;; esac
    # sem o volume que o compose do repositorio ja tiver: o caso decide quantos nos montam o JAR
    awk -v n="${n}" '/tcc-extensao-servidor[.]jar/ {next} {print} /jgroups-tcp.xml:\/opt\/infinispan\/server\/conf\/jgroups-tcp.xml:ro/ && k < n {k++
        print "      - ../extensao-servidor/target/tcc-extensao-servidor.jar:/opt/infinispan/server/lib/tcc-extensao-servidor.jar:ro"}' \
        "${RAIZ}/cluster/podman-compose-sem-caches.yml" > "${CASO}/cluster/podman-compose-sem-caches.yml"
    export CS_COMPOSE_ARQ="${CASO}/cluster/podman-compose-sem-caches.yml"
}
dry_fat() {  # dry_fat <fase> [args extras]: RC e OUTD do --dry-run
    local fase="$1"; shift
    OUTD="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase "${fase}" \
        --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
        "${REFS[@]}" --saida "${OUT}" "$@" 2>&1)"; RC=$?
}

matriz_esc() {  # matriz_esc "<spec da escala>" [s0]: matriz de escala (14 colunas, bracos PD/PO/PL)
    "${REAL_PY}" -I "${MATRIZ_PY}" gerar --modo escala --nucleo "$1" --ordem-seed 7 --s0 "${2:-902000}" \
        --passo-semente 100 --i0 0 --b0 0 --saida "${CASO}/matriz.tsv" > /dev/null
    MAT="${CASO}/matriz.tsv"; MAT_SHA="$(sha256sum "${MAT}" | cut -d' ' -f1)"
}

rodar() {  # rodar <fase> [args extras]: RC e SAIDA_TXT
    local fase="$1"; shift
    SAIDA_TXT="$(PATH="${PATH_TESTE}" bash "${ORQ}" --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase "${fase}" \
        --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
        "${REFS[@]}" --jar "${JAR}" --jar-sha256 "${JAR_SHA}" --saida "${OUT}" \
        --boot-esperado "${BOOT}" --h4-id "${H4_ID}" "$@" 2>&1)"; RC=$?
}
rodar_fundo() {  # como rodar, em segundo plano; PID em BG
    local fase="$1"; shift
    PATH="${PATH_TESTE}" bash "${ORQ}" --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase "${fase}" \
        --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
        "${REFS[@]}" --jar "${JAR}" --jar-sha256 "${JAR_SHA}" --saida "${OUT}" \
        --boot-esperado "${BOOT}" --h4-id "${H4_ID}" "$@" > "${CASO}/out.txt" 2>&1 &
    BG=$!
}
chamadas() { cat "${ST}/chamadas.log"; }
linha_de() { local n; n="$(grep -nF -e "$1" "${ST}/chamadas.log" | sed -n "${2:-1}p" | cut -d: -f1)"; echo "${n:-0}"; }
conta() { grep -cF -e "$1" "${ST}/chamadas.log"; }
cargas() { grep -F " java|-jar|" "${ST}/chamadas.log" | grep -vcF -- "--dry-run"; }
json() { "${REAL_PY}" -c "import json,sys; d=json.load(open(sys.argv[1], encoding='utf-8')); print(eval(sys.argv[2]))" "$1" "$2"; }
exec_dir() { ls -d "${OUT}"/exec-"$(printf '%04d' "$1")"-* 2>/dev/null | grep -v abortada | head -1; }
log_fase() { cat "${OUT}/$1/orquestrador.log" 2>/dev/null; }
esperar_por() { local k; for ((k = 0; k < $2 * 10; k++)); do grep -qF -e "$1" "${ST}/chamadas.log" && return 0; "${REAL_SLEEP}" 0.1; done; return 1; }

# ============================================================================= S1
if quer S1; then
echo "== S1: --dry-run da calibracao e da avaliacao: plano, timeout -k 23s (21 + 2), nada executado =="
novo_caso s1
matriz_calib "ASYNC-none:calibracao:1,ASYNC-F1:calibracao:1,ASYNC-F2:calibracao:1"
OUT1="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao \
    --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
    "${REFS[@]}" --saida "${OUT}" 2>&1)"; RC=$?
ok "S1 calibracao exit 0" "0" "${RC}"
ok "S1 calibracao: 3 linhas PLANO" "3" "$(grep -c '^PLANO i=' <<< "${OUT1}")"
contem "S1 timeout -k (T_enc pior caso 21 s + folga 2 s) e teto" "timeout -k 23s 200s java -jar" "${OUT1}"
contem "S1 comando S3 com controlador shadow, religamento e convergencia" "--controller shadow --controller-config ${CTRL} --controller-reference ${REF_A}" "${OUT1}"
contem "S1 --rejoin-timeout-sec do parametro" "--rejoin-timeout-sec 30" "${OUT1}"
contem "S1 F2 com dead-man de 20 + 90 s" "dead-man 110 s" "${OUT1}"
contem "S1 senha mascarada" "--password ***" "${OUT1}"
nao_contem "S1 senha nao aparece" "segredo" "${OUT1}"
ok "S1 nenhuma chamada a java/podman/sudo/curl" "0" "$(grep -cE ' (java|podman|podman-compose|sudo|curl|systemd-run)([|]|$)' "${ST}/chamadas.log")"
matriz_aval "ASYNC-F2:teste:2"
OUT2="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase nucleo \
    --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
    "${REFS[@]}" --saida "${OUT}" 2>&1)"; RC=$?
ok "S1 avaliacao exit 0" "0" "${RC}"
ok "S1 avaliacao: 2 blocos x 2 bracos" "4" "$(grep -c '^PLANO i=' <<< "${OUT2}")"
ok "S1 avaliacao: 2 active e 2 shadow" "2 2" "$(grep -c 'controller=active' <<< "${OUT2}") $(grep -c 'controller=shadow' <<< "${OUT2}")"
OUT3="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "$(printf '0%.0s' {1..64})" --fase nucleo \
    --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
    "${REFS[@]}" --saida "${OUT}" 2>&1)"; RC=$?
ok "S1 SHA-256 errado da matriz -> exit 4" "4" "${RC}"
# o --dry-run roda o campanha_s3_conferir.py controlador (bloco politica, p2Habilitada, tetoLagMs)
contem "S1 dry-run da calibracao confere o controlador" "controlador conferido: sha256=${CTRL_SHA} politica=sim p2_habilitada=false" "${OUT1}"
dry() {
    PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase "$1" \
        --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
        "${REFS[@]}" --saida "${OUT}" 2>&1
}
controlador sem-politica
OUT4="$(dry nucleo)"; RC=$?
ok "S1 dry-run: braco B sem bloco politica -> exit 4 (sem VM)" "4" "${RC}"
contem "S1 dry-run: motivo politica" "politica" "${OUT4}"
controlador
"${REAL_PY}" -I -c "import json,sys; p=sys.argv[1]; o=json.load(open(p)); o['politica']['tetoLagMs']=1500; open(p,'w').write(json.dumps(o))" "${CTRL}"
CTRL_SHA="$(sha256sum "${CTRL}" | cut -d' ' -f1)"
OUT5="$(dry nucleo)"; RC=$?
ok "S1 dry-run: tetoLagMs != hotrod_timeout_ms -> exit 4" "4" "${RC}"
controlador
matriz_calib "ASYNC-none:calibracao:1"
"${REAL_PY}" -I -c "import json,sys; p=sys.argv[1]; o=json.load(open(p)); o['politica']['p2Habilitada']=True; open(p,'w').write(json.dumps(o))" "${CTRL}"
CTRL_SHA="$(sha256sum "${CTRL}" | cut -d' ' -f1)"
OUT6="$(dry calibracao)"; RC=$?
ok "S1 dry-run: p2Habilitada true na calibracao -> exit 4" "4" "${RC}"
contem "S1 dry-run: motivo p2Habilitada" "p2Habilitada" "${OUT6}"
ok "S1 dry-runs recusados nao chamam java/podman/sudo/curl/systemctl" "0" "$(grep -cE ' (java|podman|podman-compose|sudo|curl|systemd-run|systemctl)([|]|$)' "${ST}/chamadas.log")"
if [[ -n "${CS_TESTE_GUARDAR:-}" ]]; then printf '%s\n' "${OUT1}" > "${CS_TESTE_GUARDAR}/dry-run-calibracao.txt"; printf '%s\n' "${OUT2}" > "${CS_TESTE_GUARDAR}/dry-run-avaliacao.txt"; fi
# o --help imprime o cabecalho ate o set -euo pipefail
AJUDA="$(bash "${ORQ}" --help 2>&1)"; RC=$?
ok "S1 --help exit 0" "0" "${RC}"
contem "S1 --help mostra as variaveis" "Variaveis: PODMAN" "${AJUDA}"
contem "S1 --help mostra os exit codes" "Exit codes" "${AJUDA}"
contem "S1 --help mostra o exit 11 (P-59)" "11 parada de memoria" "${AJUDA}"
contem "S1 --help vai ate o fim do cabecalho" "nem faz git push" "${AJUDA}"
nao_contem "S1 --help nao imprime codigo" "set -euo pipefail" "${AJUDA}"
fi

# ============================================================================= S2
if quer S2; then
echo "== S2: parametro sem origem, boot diferente, lock ocupado e controlador sem politica no braco B -> exit 4 =="
novo_caso s2
matriz_calib "ASYNC-none:calibracao:1"
"${REAL_PY}" -I -c "import json,sys; p=sys.argv[1]; o=json.load(open(p)); o['parametros']['inj_offset_s']['origem']=''; open(p,'w').write(json.dumps(o))" "${PARAMS}"
PARAMS_SHA="$(sha256sum "${PARAMS}" | cut -d' ' -f1)"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S2 parametro sem origem -> exit 4" "4" "${RC}"
contem "S2 motivo cita o parametro" "inj_offset_s" "${SAIDA_TXT}"
ok "S2 nenhum java" "0" "$(cargas)"
parametros exec_teto_s=175
rodar calibracao
ok "S2 teto abaixo de duracao + T_enc + religamento + convergencia + periodo (M1 da V-W6) -> exit 4" "4" "${RC}"
contem "S2 M1: o minimo conta o T_enc do orquestrador" "t_enc_pior_s (21)" "${SAIDA_TXT}"
contem "S2 M1: o minimo conta um periodo da convergencia" "convergencia_periodo_s (5)" "${SAIDA_TXT}"
parametros
: > "${ST}/timer-tcc-heal-cs-7"
rodar calibracao
ok "S2 timer tcc-heal-cs-* sobrando de outra invocacao -> exit 4 no pre-voo (S2 da V-W6)" "4" "${RC}"
contem "S2 motivo cita o timer" "tcc-heal-cs-7" "${SAIDA_TXT}"
rm -f "${ST}/timer-tcc-heal-cs-7"
rodar calibracao --boot-esperado "ffffffff-1111-2222-3333-444444444444"
ok "S2 boot diferente -> exit 4" "4" "${RC}"
: > "${ST}/lock-ocupado"; rodar calibracao; rm -f "${ST}/lock-ocupado"
ok "S2 lock ocupado -> exit 4" "4" "${RC}"
matriz_aval "ASYNC-F2:teste:1"
controlador sem-politica
rodar nucleo
ok "S2 braco B sem bloco politica -> exit 4" "4" "${RC}"
contem "S2 motivo politica" "politica" "${SAIDA_TXT}"
ok "S2 nenhum compose" "0" "$(conta 'podman-compose|')"
fi

# ============================================================================= S3
if quer S3; then
echo "== S3: GO da fase e GO de rede (texto exato por tty, como no runner do rebaseline) =="
novo_caso s3
matriz_calib "ASYNC-none:calibracao:1,ASYNC-F2:calibracao:1"
printf 'go calibracao 1999-01-01\n' > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S3 GO da fase errado -> exit 5" "5" "${RC}"
ok "S3 sem compose nem java" "0" "$(( $(conta 'podman-compose|') + $(cargas) ))"
verdade "S3 gates.json registra o recusado" grep -q '"aceito": false' "${OUT}/calibracao/gates.json"
novo_caso s3b
matriz_calib "ASYNC-none:calibracao:1,ASYNC-F2:calibracao:1"
PRIMEIRA_REDE="$(awk -F'\t' 'NR > 1 && $7 == "F2" {print $1; exit}' "${MAT}")"
printf 'go calibracao %s\ngo rede 9999\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S3 GO de rede errado -> exit 5" "5" "${RC}"
ok "S3 nenhuma particao sem o GO de rede" "0" "$(conta 'inject-partition|')"
verdade "S3 GO de rede errado nao deixa o diretorio da F2" test -z "$(ls -d "${OUT}"/exec-"$(printf '%04d' "${PRIMEIRA_REDE}")"-* 2>/dev/null)"
fi

# ============================================================================= S4
if quer S4; then
echo "== S4: calibracao none + F1 + F2: recriacao, seis caches, camada 3, K1, carga, falhas, marcadores, ACEITA =="
novo_caso s4
matriz_calib "ASYNC-none:calibracao:1,ASYNC-F1:calibracao:1,ASYNC-F2:calibracao:1"
printf 'go calibracao %s\ngo rede %s\n' "${HOJE}" "$(awk -F'\t' 'NR > 1 && $7 == "F2" {print $1; exit}' "${MAT}")" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S4 exit 0" "0" "${RC}"
contem "S4 ultima linha" "exit=0" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
ok "S4 tres ups" "3" "$(grep -c ' podman-compose|.*|up|-d' "${ST}/chamadas.log")"
ok "S4 tres downs" "3" "$(grep -c ' podman-compose|.*|down' "${ST}/chamadas.log")"
ok "S4 seis caches criados por execucao (POST)" "18" "$(grep -c 'curl|POST|.*rest/v2/caches/' "${ST}/chamadas.log")"
for i in 0 1 2; do
    D="$(exec_dir "${i}")"
    ok "S4 i=${i} ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
    ok "S4 i=${i} K1 ok" "True" "$(json "${D}/portao.json" 'd["ok"]')"
    ok "S4 i=${i} janela_h4 da linha do programa" "[44, 60]" "$(json "${D}/execucao.json" '[d["janela_h4"]["ini_desde_ancora_s"], d["janela_h4"]["fim_desde_ancora_s"]]')"
    ok "S4 i=${i} encerramento K = 21 + 2" "23" "$(json "${D}/execucao.json" 'd["encerramento"]["kill_apos_s"]')"
    ok "S4 i=${i} camada 3 antes sem divergencia" "None" "$(json "${D}/execucao.json" 'd["camada3_pre"]["divergencias"]')"
    verdade "S4 i=${i} MANIFEST.sha256 da execucao" test -s "${D}/MANIFEST.sha256"
    verdade "S4 i=${i} MANIFEST confere com os arquivos (stdout.log ja completo; S6 da V-W6)" \
        bash -c 'cd "$1" && sha256sum -c --quiet MANIFEST.sha256 > /dev/null 2>&1' _ "${D}"
    verdade "S4 i=${i} stdout.log com a linha de fim da carga" grep -q '^Fim da carga: rep=1 ' "${D}/stdout.log"
    verdade "S4 i=${i} caches.tsv com seis POST 200" test "$(awk -F'\t' '$3 == "POST" && $5 == 200' "${D}/caches.tsv" | wc -l)" -eq 6
done
DF1="$(ls -d "${OUT}"/exec-*-ASYNC-F1-A)"; DF2="$(ls -d "${OUT}"/exec-*-ASYNC-F2-A)"
ok "S4 F1: marcadores start e end do inject-crash.sh" "start end" "$(sed -n 's/.*fault=F1 node=isn2 event=\([a-z]*\) .*/\1/p' "${DF1}/marcadores.txt" | paste -sd' ')"
ok "S4 F1: volta pela REST registrada (P-35)" "True" "$(json "${DF1}/execucao.json" 'd["volta_f1"]["ok"]')"
ok "S4 F2: marcadores start e end" "start end" "$(sed -n 's/.*fault=F2 node=isn3 event=\([a-z]*\) .*/\1/p' "${DF2}/marcadores.txt" | paste -sd' ')"
SR="$(linha_de 'systemd-run|')"; INJ="$(linha_de 'inject-partition|--minority')"
verdade "S4 F2: dead-man armado antes da particao" test "${SR}" -gt 0 -a "${SR}" -lt "${INJ}"
contem "S4 F2: dead-man de 20 + 90 s com AccuracySec=1s" "--on-active=110s|--timer-property=AccuracySec=1s" "$(chamadas)"
contem "S4 F2: dead-man cura com inject-partition.sh --heal" "--heal|--minority|isn3" "$(grep 'systemd-run|' "${ST}/chamadas.log")"
ok "S4 F2: nenhum timer sobrando" "0" "$(ls "${ST}"/timer-* 2>/dev/null | grep -c .)"
contem "S4 carga com timeout -k 23s e o teto" "timeout|-k|23s|200s|bash|-c|" "$(chamadas)"
contem "S4 o portao do coletor faz exec do programa" "|java|-jar|" "$(chamadas)"
J="$(grep ' java|-jar|.*--controller|shadow' "${ST}/chamadas.log" | head -1)"
for a in "--scenario|S3" "--marker|" "--convergence|" "--rejoin-timeout-sec|30" "--hotrod-timeout-ms|2000" "--controller-admin|http://127.0.0.1:11222,http://127.0.0.1:11223,http://127.0.0.1:11224" "--w-recovery-sec|30"; do
    contem "S4 java recebe ${a}" "${a}" "${J}"
done
contem "S4 bundle cobre o collect-resources.sh (S4 da V-W6)" "coletor-falso.sh" "$(cat "${OUT}/calibracao/bundle.sha256")"
for f in resumo.json resumo.md MANIFEST.sha256 ambiente.md gates.json progresso.json bundle.sha256; do verdade "S4 ${f}" test -s "${OUT}/calibracao/${f}"; done
ok "S4 h4 sem execucoes h4" "0" "$(json "${OUT}/h4/h4-calibracao.json" 'd["contagem"]["h4"]')"
ok "S4 h4 avaliou as tres" "3" "$(json "${OUT}/h4/h4-calibracao.json" 'd["contagem"]["execucoes"]')"
verdade "S4 MANIFEST da fase cobre o stdout do F2" grep -q "${DF2##*/}/stdout.log" "${OUT}/calibracao/MANIFEST.sha256"
fi

# ============================================================================= S5
if quer S5; then
echo "== S5: bloco A/B com F2; AC-5 no braco B: podman start do no parado ao ler a linha de fim da carga =="
novo_caso s5
# o AC-5 do duble vem 2 s depois do start da F2, e nao a dur/2 do relogio do java: sob carga a parada cairia antes
# do disparo, e a guarda de netns pararia a fase com 6
parametros exec_teto_s=900
matriz_aval "ASYNC-F2:teste:1"
echo "127.0.0.1:11224" > "${ST}/ac5-alvo"
echo 2 > "${ST}/ac5-apos-start"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo
ok "S5 exit 0" "0" "${RC}"
DA="$(ls -d "${OUT}"/exec-*-ASYNC-F2-A)"; DB="$(ls -d "${OUT}"/exec-*-ASYNC-F2-B)"
ok "S5 A ACEITA" "ACEITA" "$(json "${DA}/checagem.json" 'd["veredito"]')"
ok "S5 B ACEITA" "ACEITA" "$(json "${DB}/checagem.json" 'd["veredito"]')"
ok "S5 B: religamento de isn3" "isn3" "$(json "${DB}/execucao.json" 'd["religamento"]["no"]')"
ok "S5 A: sem religamento" "None" "$(json "${DA}/execucao.json" 'd["religamento"]')"
SEED_B="$(json "${DB}/execucao.json" 'd["seed"]')"
verdade "S5 o programa viu isn3 de volta (t_religamento_ns)" test "$(cat "${ST}/relig-visto-${SEED_B}" 2>/dev/null)" != null
START="$(grep -n 'podman|start|isn3' "${ST}/chamadas.log" | tail -1 | cut -d' ' -f1 | cut -d: -f2)"
FIMJ="$(json "${DB}/execucao.json" 'd["sinal_fim_carga"]["recebido_ms"]')"
verdade "S5 podman start isn3 depois da linha de fim da carga" test "${START:-0}" -ge "${FIMJ:-1}"
# o religamento vem logo depois do sinal, dentro do prazo que o programa espera
# (religamento_prazo_s = 30 s), e portanto antes do laco de convergencia e do seu teto
verdade "S5 podman start dentro do prazo do religamento (< 30 s virtuais depois do sinal)" test "$(( ${START:-0} - ${FIMJ:-0} ))" -lt 30000
ok "S5 convergencia_estado do braco B" "convergiu" "$(json "${DB}/convergencia-resumo-rep-001.json" 'd["convergencia_estado"]')"
ok "S5 mesma semente nos dois bracos do bloco" "$(json "${DA}/execucao.json" 'd["seed"]')" "$(json "${DB}/execucao.json" 'd["seed"]')"
ok "S5 trilha e linha de fim concordam" $'trilha_ac5	127.0.0.1:11224' "$(head -1 "${DB}/trilha-ac5.txt")"
verdade "S5 manifesto-bracos.tsv para o comparar_bracos.py" test "$(wc -l < "${OUT}/manifesto-bracos.tsv")" -eq 3
ok "S5 cabecalho do manifesto" $'bloco	celula	braco	execucao' "$(head -1 "${OUT}/manifesto-bracos.tsv")"
fi

# ============================================================================= S6
if quer S6; then
echo "== S6: braco B que nao atua (atuador nulo / politica nenhuma / sha diferente) -> carga parada, exit 6 =="
for caso in atuador politica sha; do
    novo_caso "s6-${caso}"
    matriz_aval "ASYNC-none:descritiva:1"
    case "${caso}" in
        atuador) echo nulo > "${ST}/meta-atuador" ;;
        politica) echo nenhuma > "${ST}/meta-politica" ;;
        sha) printf 'b%.0s' {1..64} > "${ST}/meta-sha" ;;
    esac
    printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
    rodar nucleo
    ok "S6 ${caso}: exit 6" "6" "${RC}"
    contem "S6 ${caso}: motivo meta" "meta" "$(tail -1 "${OUT}/nucleo/orquestrador.log")"
    ok "S6 ${caso}: uma execucao DESCARTADA-INFRA (a recusada)" "1" "$(grep -l '"veredito": "DESCARTADA-INFRA"' "${OUT}"/exec-*/checagem.json 2>/dev/null | wc -l | tr -d ' ')"
    verdade "S6 ${caso}: carga morta antes do fim" test -n "$(cat "${ST}"/java-morto-* 2>/dev/null)"
done
fi

# ============================================================================= S7
if quer S7; then
echo "== S7: encerramento: TERM no orquestrador -> SIGTERM a carga, SIGKILL so depois de K = 23 s (virtuais) =="
novo_caso s7 10
matriz_calib "ASYNC-none:calibracao:1"
: > "${ST}/java-ignora-term"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar_fundo calibracao
verdade "S7 carga lancada" esperar_por 'timeout|-k|23s' 120
"${REAL_SLEEP}" 2
T0="$(agora_real_ms)"
kill -TERM "${BG}"; wait "${BG}"; RC=$?
DT=$(( $(agora_real_ms) - T0 ))
ok "S7 orquestrador sai com 143" "143" "${RC}"
verdade "S7 a carga recebeu SIGTERM" test -n "$(cat "${ST}"/java-morto-* 2>/dev/null)"
echo "   (TERM -> fim em ${DT} ms reais; K = 23 s virtuais = $(( 23000 / 10 )) ms reais)"
verdade "S7 SIGKILL nao veio antes de K = 2300 ms reais (o processo resistiu ao TERM ate o timeout matar)" test "${DT}" -ge 2300
verdade "S7 nenhum java vivo" test -z "$(ps -ef 2>/dev/null | grep -F "${CASO}" | grep -F java | grep -v grep)"
novo_caso s7b 20
parametros exec_teto_s=176   # o teto minimo: 60 + 21 + 30 + 60 + 5
matriz_calib "ASYNC-none:calibracao:1"
: > "${ST}/java-pendura"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S7 teto estourado: fase segue (exit 0)" "0" "${RC}"
D="$(exec_dir 0)"
ok "S7 teto estourado: RECUSADA" "RECUSADA" "$(json "${D}/checagem.json" 'd["veredito"]')"
ok "S7 teto marcado" "True" "$(json "${D}/execucao.json" 'd["teto_estourado"]')"
fi

# ============================================================================= S8
if quer S8; then
echo "== S8: P-35: inject-crash.sh sai com 0 mas isn2 nao volta -> conferido pela REST, exit 10 =="
novo_caso s8
matriz_calib "ASYNC-F1:calibracao:1,ASYNC-none:calibracao:1"
: > "${ST}/saude-nunca-volta"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S8 exit 10" "10" "${RC}"
D="$(ls -d "${OUT}"/exec-*-ASYNC-F1-A)"
ok "S8 injetor saiu com 0" "0" "$(json "${D}/execucao.json" 'd["injetor_exit"]')"
ok "S8 volta registrada como falha" "False" "$(json "${D}/execucao.json" 'd["volta_f1"]["ok"]')"
contem "S8 motivo P-35" "P-35" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
# a ordem da matriz e sorteada: cargas lancadas = posicao do F1 na fila (nenhuma depois dele)
POS_F1="$(awk -F'\t' 'NR > 1 && $7 == "F1" {print NR - 1; exit}' "${MAT}")"
ok "S8 nenhuma carga depois da execucao F1 (posicao ${POS_F1} na fila)" "${POS_F1}" "$(cargas)"
fi

# ============================================================================= S9
if quer S9; then
echo "== S9: resto de particao que o --heal nao remove -> exit 6, dead-man mantido; resto curado -> segue =="
novo_caso s9
matriz_calib "ASYNC-F2:calibracao:1"
: > "${ST}/del-falha"; : > "${ST}/heal-falha"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S9 resto nao curado -> exit 6" "6" "${RC}"
contem "S9 motivo" "resto de rede" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
ok "S9 dead-man continua armado" "1" "$(ls "${ST}"/timer-* 2>/dev/null | grep -c .)"
novo_caso s9b
matriz_calib "ASYNC-F2:calibracao:1"
: > "${ST}/del-falha"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S9 resto curado pelo --heal -> exit 0" "0" "${RC}"
ok "S9 heal extra registrado" "True" "$(json "$(exec_dir 0)/execucao.json" 'd["rede_pos"]["heal_extra"]')"
ok "S9 sem timer no fim" "0" "$(ls "${ST}"/timer-* 2>/dev/null | grep -c .)"
fi

# ============================================================================= S10
if quer S10; then
echo "== S10: DT-014: interrompida antes da carga (abortada, mesmo i) e depois (RECUSADA) =="
novo_caso s10
matriz_calib "ASYNC-none:calibracao:2"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
D0="${OUT}/exec-0000-ASYNC-none-A"; mkdir -p "${D0}"; echo '{}' > "${D0}/portao.json"
D1="${OUT}/exec-0001-ASYNC-none-A"; mkdir -p "${D1}"; echo "parcial" > "${D1}/stdout.log"
rodar calibracao
ok "S10 exit 0" "0" "${RC}"
verdade "S10 antes da carga: diretorio .abortada-<UTC> mantido" test -s "$(ls -d "${D0}".abortada-* | head -1)/portao.json"
ok "S10 o mesmo i=0 roda de novo (semente 60000)" "1" "$(grep -c ' java|-jar|.*|--seed|60000|' "${ST}/chamadas.log")"
ok "S10 depois da carga: RECUSADA sem relancar" "RECUSADA 0" "$(json "${D1}/checagem.json" 'd["veredito"]') $(grep -c ' java|-jar|.*|--seed|60100|' "${ST}/chamadas.log")"
contem "S10 motivo DT-014" "DT-014" "$(json "${D1}/checagem.json" 'd["motivos"][0]')"
verdade "S10 MANIFEST cobre a abortada" grep -q '.abortada-' "${OUT}/calibracao/MANIFEST.sha256"
fi

# ============================================================================= S11
if quer S11; then
echo "== S11: PARAR entre execucoes; retomada com o bundle alterado e recusada =="
novo_caso s11
matriz_calib "ASYNC-none:calibracao:2"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
: > "${OUT}/PARAR"
rodar calibracao
ok "S11 PARAR -> exit 0 sem carga" "0 0" "${RC} $(cargas)"
contem "S11 motivo PARAR" "PARAR" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
rm -f "${OUT}/PARAR"
printf '{"fase": "calibracao", "bundle_sha256": "%s"}\n' "$(printf 'c%.0s' {1..64})" > "${OUT}/calibracao/progresso.json"
rodar calibracao
ok "S11 bundle diferente do progresso -> exit 4" "4" "${RC}"
contem "S11 motivo bundle" "bundle mudou" "${SAIDA_TXT}"
fi

# ============================================================================= S12
if quer S12; then
echo "== S12: camada 3 (configuracao lida de volta diverge) e StartedAt anterior a recriacao -> exit 6 =="
novo_caso s12
matriz_calib "ASYNC-none:calibracao:1"
: > "${ST}/config-diverge-sessions"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S12 leitura de volta divergente na criacao -> exit 6" "6" "${RC}"
contem "S12 motivo cria-caches" "cria-caches" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
ok "S12 sem carga" "0" "$(cargas)"
novo_caso s12b
matriz_calib "ASYNC-none:calibracao:1"
echo DEGRADED_MODE > "${ST}/disponibilidade"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S12 disponibilidade != AVAILABLE antes da carga -> exit 6" "6" "${RC}"
contem "S12 motivo camada 3" "camada 3" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
novo_caso s12c
matriz_calib "ASYNC-none:calibracao:1"
: > "${ST}/started-velho"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S12 StartedAt anterior a recriacao -> exit 6" "6" "${RC}"
contem "S12 motivo StartedAt" "StartedAt" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
fi

# ============================================================================= S13
if quer S13; then
echo "== S13: h4 (C3): execucao h4 vira DESCARTADA-INFRA; 4 seguidas param a fase; unit inativa para antes =="
novo_caso s13
matriz_calib "ASYNC-none:calibracao:4"
amostras 2
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S13 4 h4 seguidas -> parada (exit 10)" "10" "${RC}"
contem "S13 motivo parada h4" "parada h4" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
ok "S13 primeira execucao h4a" "DESCARTADA-INFRA" "$(json "$(exec_dir 0)/checagem.json" 'd["veredito"]')"
contem "S13 motivo h4a" "h4: h4a" "$(json "$(exec_dir 0)/checagem.json" 'd["motivos"]')"
novo_caso s13b
matriz_calib "ASYNC-none:calibracao:1"
: > "${ST}/h4-inativa"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S13 unit do amostrador inativa -> exit 4 no pre-voo" "4" "${RC}"
fi

# ============================================================================= S14
if quer S14; then
echo "== S14: bloco perdido no primeiro braco -> o segundo braco e PULADA (o bloco inteiro e refeito) =="
novo_caso s14
matriz_aval "ASYNC-none:descritiva:1"
PRIMEIRO="$(awk -F'\t' 'NR == 2 {print $12}' "${MAT}")"
echo 3 > "${ST}/java-exit-${PRIMEIRO}"
printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo
ok "S14 exit 0" "0" "${RC}"
ok "S14 primeiro braco RECUSADA (carga saiu com 3)" "RECUSADA" "$(json "$(exec_dir 0)/checagem.json" 'd["veredito"]')"
ok "S14 segundo braco PULADA" "PULADA" "$(json "$(exec_dir 1)/checagem.json" 'd["veredito"]')"
ok "S14 so uma carga lancada" "1" "$(cargas)"
ok "S14 repor refaz o bloco inteiro" "2" "$("${REAL_PY}" -I "${MATRIZ_PY}" repor --matriz "${MAT}" --saida "${OUT}" --ordem-seed 7 --s0 70000 --passo-semente 100 --teto-h4 5 > /dev/null && awk 'NR > 1' "${OUT}/reposicoes/reposicoes.tsv" | wc -l | tr -d ' ')"
fi

# ============================================================================= S15
if quer S15; then
echo "== S15: limite de disco (livre < 1,5 x volume de uma execucao) -> exit 10 antes da carga =="
novo_caso s15
matriz_calib "ASYNC-none:calibracao:1"
echo 14 > "${ST}/df-livre"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S15 exit 10" "10" "${RC}"
contem "S15 motivo disco" "disco" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
ok "S15 sem carga" "0" "$(cargas)"
echo 15 > "${ST}/df-livre"; rm -f "${OUT}/calibracao/progresso.json"
rodar calibracao
ok "S15 com 1,5 x exatos segue" "0" "${RC}"
fi

# ============================================================================= S16
if quer S16; then
echo "== S16: F4 com dead-man e marcadores; nenhum '|| true' em linha de carga, injetor ou analise =="
novo_caso s16
matriz_calib "ASYNC-F4:calibracao:1"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S16 exit 0" "0" "${RC}"
D="$(exec_dir 0)"
ok "S16 ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
ok "S16 marcadores F4" "start end" "$(sed -n 's/.*fault=F4 node=isn3 event=\([a-z]*\) .*/\1/p' "${D}/marcadores.txt" | paste -sd' ')"
contem "S16 dead-man F4 cura com inject-netdegrade --heal" "--heal" "$(grep 'systemd-run|' "${ST}/chamadas.log")"
contem "S16 injetor F4 com severidade e direcao" "inject-netdegrade|--target|isn3|--severity|N3|--direction|both|--duration|20" "$(chamadas)"
ok "S16 nenhum '|| true' nas linhas que lancam carga, injetor, conferencia, h4 ou caches" "0" \
   "$(grep -E '"[$][{]CMD|bash "[$][{]INJ_|(-I|py) "[$][{](CONFERIR|H4S3)|bash "[$][{]CRIA_CACHES' "${ORQ}" | grep -c '|| *true')"
fi

# ============================================================================= S17
if quer S17; then
echo "== S17: carga que termina sem a ancora antes dos 120 s -> RECUSADA 'sem ancora', sem injecao =="
novo_caso s17
matriz_calib "ASYNC-F1:calibracao:1"
: > "${ST}/java-sem-ancora"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S17 exit 0" "0" "${RC}"
D="$(exec_dir 0)"
ok "S17 RECUSADA" "RECUSADA" "$(json "${D}/checagem.json" 'd["veredito"]')"
contem "S17 motivo sem ancora" "sem ancora" "$(json "${D}/checagem.json" 'd["motivos"]')"
ok "S17 nenhuma injecao" "0" "$(conta 'podman|kill')"
ok "S17 janela_h4 nula" "None" "$(json "${D}/execucao.json" 'd["janela_h4"]')"
fi

# ============================================================================= S18
if quer S18; then
echo "== S18: D-B: p2Habilitada != false no controlador recusa no pre-voo; p2_habilitada != false na meta para a carga =="
novo_caso s18
matriz_calib "ASYNC-none:calibracao:1"
"${REAL_PY}" -I -c "import json,sys; p=sys.argv[1]; o=json.load(open(p)); o['politica']['p2Habilitada']=True; open(p,'w').write(json.dumps(o))" "${CTRL}"
CTRL_SHA="$(sha256sum "${CTRL}" | cut -d' ' -f1)"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S18 p2Habilitada true -> exit 4 no pre-voo" "4" "${RC}"
contem "S18 motivo p2Habilitada" "p2Habilitada" "${SAIDA_TXT}"
ok "S18 sem compose nem carga" "0" "$(( $(conta 'podman-compose|') + $(cargas) ))"
novo_caso s18c
matriz_calib "ASYNC-none:calibracao:1"
controlador sem-politica
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S18 sem bloco politica -> exit 4 (calibracao tambem exige p2Habilitada = false)" "4" "${RC}"
contem "S18 motivo do sem bloco" "p2Habilitada" "${SAIDA_TXT}"
novo_caso s18b
matriz_aval "ASYNC-none:descritiva:1"
echo true > "${ST}/meta-p2"
printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo
ok "S18 meta com p2_habilitada true -> exit 6" "6" "${RC}"
contem "S18 motivo p2_habilitada" "p2_habilitada" "$(tail -1 "${OUT}/nucleo/orquestrador.log")"
verdade "S18 carga parada" test -n "$(cat "${ST}"/java-morto-* 2>/dev/null)"
ok "S18 a primeira execucao (qualquer braco) e DESCARTADA-INFRA" "1" "$(grep -l '"veredito": "DESCARTADA-INFRA"' "${OUT}"/exec-*/checagem.json 2>/dev/null | wc -l | tr -d ' ')"
fi

# ============================================================================= S19
if quer S19; then
echo "== S19: arquivo NUL (podman machine ssh no Git Bash) nunca fica em runs/ nem no manifesto =="
novo_caso s19
matriz_calib "ASYNC-none:calibracao:1"
: > "${OUT}/NUL"
: > "${ST}/java-cria-nul"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S19 exit 0" "0" "${RC}"
ok "S19 nenhum NUL em saida/" "0" "$(find "${OUT}" -name NUL | wc -l | tr -d ' ')"
ok "S19 nenhum NUL no MANIFEST da fase" "0" "$(grep -c '/NUL$\| NUL$' "${OUT}/calibracao/MANIFEST.sha256")"
ok "S19 nenhum NUL no MANIFEST da execucao" "0" "$(grep -c '/NUL$' "$(exec_dir 0)/MANIFEST.sha256")"
contem "S19 remocao registrada no log" "NUL" "$(cat "${OUT}/calibracao/orquestrador.log")"
fi

# ============================================================================= S20
if quer S20; then
echo "== S20: pareamento: bloco com sementes diferentes, celulas diferentes ou braco faltando -> exit 4 no pre-voo =="
for caso in semente celula braco; do
    novo_caso "s20-${caso}"
    matriz_aval "ASYNC-none:descritiva:2"
    case "${caso}" in
        semente) awk -F'\t' 'BEGIN {OFS = "\t"} NR > 1 && $10 == "B" && !feito {$12 = $12 + 1; feito = 1} {print}' "${MAT}" > "${MAT}.x" ;;
        celula) awk -F'\t' 'BEGIN {OFS = "\t"} NR > 1 && $10 == "B" && !feito {$5 = "ASYNC-F1"; $7 = "F1"; feito = 1} {print}' "${MAT}" > "${MAT}.x" ;;
        braco) awk -F'\t' 'NR > 1 && $10 == "B" && !feito {feito = 1; next} {print}' "${MAT}" > "${MAT}.x" ;;
    esac
    mv "${MAT}.x" "${MAT}"; MAT_SHA="$(sha256sum "${MAT}" | cut -d' ' -f1)"
    printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
    rodar nucleo
    ok "S20 ${caso}: exit 4" "4" "${RC}"
    contem "S20 ${caso}: motivo pareamento" "pareamento" "${SAIDA_TXT}"
    ok "S20 ${caso}: sem compose nem carga" "0" "$(( $(conta 'podman-compose|') + $(cargas) ))"
done
fi

# ============================================================================= S21
if quer S21; then
echo "== S21: convergencia sem rodada valida (no parado e nao religado) vira aviso na checagem =="
novo_caso s21
matriz_calib "ASYNC-none:calibracao:1"
echo sem_rodada_valida > "${ST}/conv-estado"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S21 exit 0" "0" "${RC}"
D="$(exec_dir 0)"
ok "S21 ACEITA (o desfecho V nao depende da convergencia)" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
contem "S21 aviso sem_rodada_valida" "sem_rodada_valida" "$(json "${D}/checagem.json" 'd["avisos"]')"
fi

# ============================================================================= S22
if quer S22; then
echo "== S22: B1 da V-W6: injetor de F2/F4 sai com 1/6 porque o AC-5 parou o no da falha -> pendente, nao recusa =="
# o duble de java para o no 2 s virtuais depois do start da falha (ac5-apos-start), nao a dur/2 do seu
# relogio, e so escreve a linha de fim depois do end da falha; os dubles de F2/F4 esperam a parada (ac5-previsto)
# antes de olhar o alvo, entao ela cai dentro da janela (F2) ou do ping (F4) mesmo com o host carregado. F2: janela de
# 80 s numa carga de 120 s; o duble sai no fim da janela com o alvo parado (1). F4: janela de 300 s numa carga de 340 s
# (sob carga o arranque do duble, do lancamento ao start, come a folga que uma janela de 120 s daria); como o real, o
# duble faz a verificacao por ping de 40 s e sai com 6 no fim dela. Teto de 900 s: sob carga o disparo atrasa e a
# carga espera o end. No F4 o aviso exige a linha "degradacao aplicada: alvo <no>" e o start; na F2, o start (alem da
# linha OK).
for caso in f2 f4 f2-sem-ok f2-sem-start f4-sem-aplicada f4-sem-start; do
    novo_caso "s22-${caso}"
    F="F2"; DUR=80; CARGA=120; [[ "${caso}" == f4* ]] && { F="F4"; DUR=300; CARGA=340; }
    parametros duracao_s="${CARGA}" "${F,,}_dur_s=${DUR}" exec_teto_s=900
    matriz_aval "ASYNC-${F}:teste:1"
    echo "127.0.0.1:11224" > "${ST}/ac5-alvo"
    echo 2 > "${ST}/ac5-apos-start"
    case "${caso}" in
        f2-sem-ok) : > "${ST}/inj-sem-ok" ;;
        *-sem-start) : > "${ST}/inj-sem-start" ;;
        f4-sem-aplicada) : > "${ST}/inj-sem-aplicada" ;;
    esac
    printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
    rodar nucleo
    ok "S22 ${caso}: exit 0 (a fase segue)" "0" "${RC}"
    DB="$(ls -d "${OUT}"/exec-*-ASYNC-${F}-B)"
    EXIT_ESP=1; [[ "${F}" == F4 ]] && EXIT_ESP=6
    ok "S22 ${caso}: o injetor do braco B saiu com ${EXIT_ESP} (duble fiel ao real)" "${EXIT_ESP}" "$(json "${DB}/execucao.json" 'd["injetor_exit"]')"
    ok "S22 ${caso}: alvo parado registrado na execucao" "isn3" "$(json "${DB}/execucao.json" 'd["injetor_alvo_parado"]')"
    case "${caso}" in
        f2|f4)
            ok "S22 ${caso}: braco B ACEITA" "ACEITA" "$(json "${DB}/checagem.json" 'd["veredito"]')"
            contem "S22 ${caso}: aviso da falha efetiva ate o AC-5" "contadores do injetor nao lidos" "$(json "${DB}/checagem.json" 'd["avisos"]')"
            ok "S22 ${caso}: religamento de isn3 pela linha de fim" "isn3" "$(json "${DB}/execucao.json" 'd["religamento"]["no"]')"
            DA="$(ls -d "${OUT}"/exec-*-ASYNC-${F}-A)"
            ok "S22 ${caso}: braco A (no de pe) com injetor 0 e ACEITA" "0 ACEITA" "$(json "${DA}/execucao.json" 'd["injetor_exit"]') $(json "${DA}/checagem.json" 'd["veredito"]')"
            ok "S22 ${caso}: braco A sem alvo parado" "None" "$(json "${DA}/execucao.json" 'd["injetor_alvo_parado"]')"
            # fim nominal (inj_inicio_offset_s + dur) e saida do injetor, relativos a ancora, nos dois bracos
            ok "S22 ${caso}: fim nominal = disparo + ${DUR} s (B)" "True" "$(json "${DB}/execucao.json" "abs(d['fim_nominal_desde_ancora_s'] - d['inj_inicio_offset_s'] - ${DUR}) < 0.01")"
            ok "S22 ${caso}: braco A sai depois do fim nominal" "True" "$(json "${DA}/execucao.json" 'd["injetor_saida_desde_ancora_s"] >= d["fim_nominal_desde_ancora_s"]')"
            if [[ "${F}" == F4 ]]; then
                ok "S22 f4: N1, braco B sai no fim do ping, bem antes do fim nominal" "True" "$(json "${DB}/execucao.json" 'd["injetor_saida_desde_ancora_s"] < d["fim_nominal_desde_ancora_s"] - 20')"
            else
                ok "S22 f2: braco B sai no fim nominal (o end da F2 nao adianta)" "True" "$(json "${DB}/execucao.json" 'd["injetor_saida_desde_ancora_s"] >= d["fim_nominal_desde_ancora_s"]')"
            fi ;;
        *)
            ok "S22 ${caso}: a recusa de antes" "RECUSADA" "$(json "${DB}/checagem.json" 'd["veredito"]')"
            case "${caso}" in
                f2-sem-ok) M="nao conecta a nenhum par" ;;
                f4-sem-aplicada) M="degradacao aplicada: alvo isn3" ;;
                *) M="sem o marcador start de ${F} em isn3" ;;
            esac
            contem "S22 ${caso}: motivo cita o que faltou" "${M}" "$(json "${DB}/checagem.json" 'd["motivos"]')" ;;
    esac
done
novo_caso s22-neg
matriz_calib "ASYNC-F2:calibracao:1"
echo 1 > "${ST}/inj-rc"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S22 negativo: exit 0" "0" "${RC}"
D="$(exec_dir 0)"
ok "S22 negativo: injetor 1 com o no de pe -> RECUSADA" "RECUSADA" "$(json "${D}/checagem.json" 'd["veredito"]')"
contem "S22 negativo: motivo injetor" "injetor F2 saiu com 1" "$(json "${D}/checagem.json" 'd["motivos"]')"
ok "S22 negativo: sem alvo parado" "None" "$(json "${D}/execucao.json" 'd["injetor_alvo_parado"]')"
ok "S22 negativo: N1 tambem na calibracao (fim nominal e saida)" "True" "$(json "${D}/execucao.json" 'd["fim_nominal_desde_ancora_s"] is not None and d["injetor_saida_desde_ancora_s"] is not None')"
novo_caso s22-sem-ac5
parametros duracao_s=120 f2_dur_s=80 exec_teto_s=900
matriz_calib "ASYNC-F2:calibracao:1"
echo isn3 > "${ST}/java-para-sem-ac5"
echo 2 > "${ST}/ac5-apos-start"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S22 no parado sem AC-5: exit 0 (a fase segue)" "0" "${RC}"
D="$(exec_dir 0)"
ok "S22 no parado sem AC-5: injetor 1 com isn3 parado" "1 isn3" "$(json "${D}/execucao.json" 'd["injetor_exit"]') $(json "${D}/execucao.json" 'd["injetor_alvo_parado"]')"
ok "S22 no parado sem AC-5: DESCARTADA-INFRA (religamento do O8)" "DESCARTADA-INFRA" "$(json "${D}/checagem.json" 'd["veredito"]')"
contem "S22 no parado sem AC-5: recusa do injetor mantida" "injetor F2 saiu com 1" "$(json "${D}/checagem.json" 'd["motivos"]')"
contem "S22 no parado sem AC-5: motivo O8 marcado como infra" "infra: no(s) parado(s) no fim da carga sem AC-5 APLICADA" "$(json "${D}/checagem.json" 'd["motivos"]')"
ok "S22 no parado sem AC-5: isn3 religado" "running" "$(cat "${ST}/status-isn3")"
fi

# ============================================================================= S23
if quer S23; then
echo "== S23: S3 da V-W6: carga sem a linha de fim depois de um AC-5 -> religa o no, DESCARTADA-INFRA, a fase segue =="
novo_caso s23
matriz_aval "ASYNC-none:descritiva:1"
echo "127.0.0.1:11224" > "${ST}/ac5-alvo"
: > "${ST}/java-sem-sinal-active"
printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo
ok "S23 exit 0 (sem parada 10)" "0" "${RC}"
DB="$(ls -d "${OUT}"/exec-*-ASYNC-none-B)"
ok "S23 braco B DESCARTADA-INFRA" "DESCARTADA-INFRA" "$(json "${DB}/checagem.json" 'd["veredito"]')"
contem "S23 motivo sem a linha de fim com o religamento" "infra: sem a linha de fim da carga: no(s) parado(s) isn3 religado(s)" "$(json "${DB}/checagem.json" 'd["motivos"]')"
ok "S23 isn3 de volta" "running" "$(cat "${ST}/status-isn3")"
verdade "S23 podman start isn3 pelo orquestrador" test "$(conta 'podman|start|isn3')" -ge 1
nao_contem "S23 a fase nao parou por cluster sem 3 HEALTHY" "sem 3 HEALTHY" "$(cat "${OUT}/nucleo/orquestrador.log")"
fi

# ============================================================================= S24
if quer S24; then
echo "== S24: B2 da V-W6: fase com SYNC e ASYNC: referencia por perfil, --dry-run do programa em cada perfil =="
novo_caso s24
matriz_calib "SYNC-none:calibracao:1,ASYNC-none:calibracao:1"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S24 exit 0" "0" "${RC}"
DS="$(ls -d "${OUT}"/exec-*-SYNC-none-A)"; DA="$(ls -d "${OUT}"/exec-*-ASYNC-none-A)"
ok "S24 SYNC e ASYNC ACEITA" "ACEITA ACEITA" "$(json "${DS}/checagem.json" 'd["veredito"]') $(json "${DA}/checagem.json" 'd["veredito"]')"
CARGAS_J="$(grep -F ' java|-jar|' "${ST}/chamadas.log" | grep -vF -- '--dry-run')"
contem "S24 carga SYNC com a referencia sync" "--replication|sync|" "$(grep -F -- "--controller-reference|${REF_S}|" <<< "${CARGAS_J}")"
contem "S24 carga ASYNC com a referencia async" "--replication|async|" "$(grep -F -- "--controller-reference|${REF_A}|" <<< "${CARGAS_J}")"
DRYS="$(grep -F ' java|-jar|' "${ST}/chamadas.log" | grep -F -- '--dry-run')"
ok "S24 pre-voo 4: --dry-run do programa nos dois perfis" "1 1" "$(grep -cF -- '--replication|sync|' <<< "${DRYS}") $(grep -cF -- '--replication|async|' <<< "${DRYS}")"
ok "S24 execucao.json registra a referencia de cada perfil" "${REF_S_SHA} ${REF_A_SHA}" "$(json "${DS}/execucao.json" 'd["referencia_sha256"]') $(json "${DA}/execucao.json" 'd["referencia_sha256"]')"
contem "S24 bundle cobre a referencia sync" "referencia-sync.json" "$(cat "${OUT}/calibracao/bundle.sha256")"
contem "S24 bundle cobre a referencia async" "referencia-async.json" "$(cat "${OUT}/calibracao/bundle.sha256")"
# referencias trocadas: recusa no pre-voo, antes de qualquer cluster (sem ela a carga SYNC sairia com 2 ao abrir)
novo_caso s24b
matriz_calib "SYNC-none:calibracao:1,ASYNC-none:calibracao:1"
REFS=(--referencia-async "${REF_S}" --referencia-async-sha256 "${REF_S_SHA}" --referencia-sync "${REF_A}" --referencia-sync-sha256 "${REF_A_SHA}")
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S24 referencias trocadas -> exit 4 no pre-voo" "4" "${RC}"
contem "S24 motivo perfil" "perfil" "${SAIDA_TXT}"
ok "S24 trocadas: sem compose nem carga" "0" "$(( $(conta 'podman-compose|') + $(cargas) ))"
DRY_TXT="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao \
    --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
    "${REFS[@]}" --saida "${OUT}" 2>&1)"; RC=$?
ok "S24 referencias trocadas -> exit 4 tambem no --dry-run (sem VM)" "4" "${RC}"
# falta a referencia de um perfil presente na fase
novo_caso s24c
matriz_calib "SYNC-none:calibracao:1,ASYNC-none:calibracao:1"
REFS=(--referencia-async "${REF_A}" --referencia-async-sha256 "${REF_A_SHA}")
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S24 celula SYNC sem --referencia-sync -> exit 4" "4" "${RC}"
contem "S24 motivo cita --referencia-sync" "--referencia-sync" "${SAIDA_TXT}"
ok "S24 sem referencia: sem compose nem carga" "0" "$(( $(conta 'podman-compose|') + $(cargas) ))"
# fase so ASYNC nao precisa da referencia sync; --referencia antiga e recusada como uso
matriz_calib "ASYNC-none:calibracao:1"
DRY_TXT="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao \
    --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
    "${REFS[@]}" --saida "${OUT}" 2>&1)"; RC=$?
ok "S24 fase so ASYNC com so --referencia-async -> dry-run exit 0" "0" "${RC}"
DRY_TXT="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao \
    --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
    --referencia "${REF_A}" --referencia-sha256 "${REF_A_SHA}" --saida "${OUT}" 2>&1)"; RC=$?
ok "S24 --referencia unica (antiga) -> exit 2" "2" "${RC}"
contem "S24 motivo da opcao antiga" "--referencia-async/--referencia-sync" "${DRY_TXT}"
fi

# ============================================================================= S25
if quer S25; then
echo "== S25: F1 ainda em curso na linha de fim da carga: o O8 nao religa o no do F1 (o inject-crash.sh religa) =="
# F1 de +10 a +60 s da ancora, com 60 s de carga: o inject-crash.sh real religa isn2 depois da linha de fim (o disparo
# sai depois da ancora vista pelo orquestrador). Se o orquestrador religasse isn2 por conta propria, a execucao viraria
# DESCARTADA-INFRA.
novo_caso s25
parametros f1_dur_s=50 exec_teto_s=900
matriz_calib "ASYNC-F1:calibracao:1"
# a linha de fim espera isn2 parado pelo inject-crash.sh, que so o religa 50 s depois; sem isso, sob
# carga o kill atrasava, a linha chegava com isn2 de pe e a mutacao do S25 passava. Teto de 900 s: com quatro suites
# em paralelo o kill chegou depois dos 200 s do teto padrao, e o timeout matava a carga antes da linha de fim
: > "${ST}/java-espera-parado-isn2"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S25 exit 0" "0" "${RC}"
D="$(exec_dir 0)"
ok "S25 ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
ok "S25 linha de fim sem outros parados" "None" "$(json "${D}/execucao.json" 'd["sinal_fim_carga"]["outros_parados"]')"
ok "S25 so o inject-crash.sh religou isn2 (um podman start)" "1" "$(conta ' podman|start|isn2')"
ok "S25 marcadores do F1 completos" "start end" "$(sed -n 's/.*fault=F1 node=isn2 event=\([a-z]*\) .*/\1/p' "${D}/marcadores.txt" | paste -sd' ')"
contem "S25 a linha de fim chegou com isn2 parado pelo F1 (o caminho do S25 foi exercitado)" "parado pelo F1 ainda em curso" "$(log_fase calibracao)"
fi

# ============================================================================= S26
if quer S26; then
echo "== S26: W-6c: F3 com o inject-jitter.sh real: GO de rede, dead-man antes do netem, marcadores do orquestrador, netem a +2 s =="
# Escala 5 e amostra do netem a +60 s virtuais do disparo (CS_NETEM_EFETIVA_MS, so com CS_MODO_TESTE=1): no Git Bash o
# injetor real leva cerca de 3,6 s reais para aplicar o netem pelos shims (dezenas de processos bash: sudo, podman,
# nsenter, sh, tc), e o laco do orquestrador anda em passos de 0,1 a 0,2 s reais. Com a escala 20 isso passava de 70 s
# virtuais e a amostra caia antes do netem ou depois do fim da janela. O valor do protocolo, +2 s, e conferido no
# --dry-run (S26g) e no S26b, sem o ajuste.
novo_caso s26 5
parametros f3 duracao_s=160 f3_dur_s=120 exec_teto_s=900
matriz_aval "ASYNC-F3:descritiva:1"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
CS_NETEM_EFETIVA_MS=60000 rodar nucleo
ok "S26 exit 0" "0" "${RC}"
DA="$(ls -d "${OUT}"/exec-*-ASYNC-F3-A)"; DB="$(ls -d "${OUT}"/exec-*-ASYNC-F3-B)"
for D in "${DA}" "${DB}"; do
    b="${D: -1}"
    ok "S26 ${b}: ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
    ok "S26 ${b}: marcadores start e end do orquestrador" "start end" "$(sed -n 's/^fault=F3 node=isn2 event=\([a-z]*\) t_epoch_ns=[0-9]*$/\1/p' "${D}/marcadores.txt" | paste -sd' ')"
    ok "S26 ${b}: injetor 0" "0" "$(json "${D}/execucao.json" 'd["injetor_exit"]')"
    ok "S26 ${b}: netem na raiz de isn2 na amostra depois do disparo" "True" "$(json "${D}/execucao.json" 'd["falha_efetiva"]["netem_efetiva"]["netem"]')"
    ok "S26 ${b}: dead-man de 120 + 90 s armado" "True 210" "$(json "${D}/execucao.json" 'd["deadman"]["armado"]') $(json "${D}/execucao.json" 'd["deadman"]["on_active_s"]')"
    ok "S26 ${b}: sem resto de rede depois" "False" "$(json "${D}/execucao.json" 'd["rede_pos"]["residuo"]')"
    contem "S26 ${b}: injetor com os parametros do campanha-s3/2" "NODE=isn2 IFACE=eth0 DELAY=20ms JITTER=13ms DIST=normal DURACAO=120s" "$(cat "${D}/injetor.log")"
done
G="$(json "${OUT}/nucleo/gates.json" '[g["tipo"] for g in d["execucoes_do_orquestrador"][-1]["gates"]]')"
ok "S26 GO de rede antes da primeira F3" "['fase', 'rede']" "${G}"
SR="$(linha_de 'systemd-run|')"; ADD="$(linha_de 'qdisc|add|dev|eth0|root|netem')"
verdade "S26 dead-man armado antes do netem (e da sonda do injetor)" test "${SR}" -gt 0 -a "${SR}" -lt "${ADD}"
contem "S26 dead-man: nsenter no PID de isn2 e tc qdisc del da raiz, 210 s, AccuracySec=1s" "--on-active=210s|--timer-property=AccuracySec=1s|${SH}/nsenter|-t|1002|-n|${SH}/tc|qdisc|del|dev|eth0|root" "$(grep 'systemd-run|' "${ST}/chamadas.log" | head -1)"
contem "S26 dead-man na unit tcc-heal-cs-<i>" "--unit=tcc-heal-cs-" "$(grep 'systemd-run|' "${ST}/chamadas.log" | head -1)"
ok "S26 nenhum netem sobrando" "0" "$(ls "${ST}"/netem-* 2>/dev/null | grep -c .)"
ok "S26 nenhum timer sobrando" "0" "$(ls "${ST}"/timer-* 2>/dev/null | grep -c .)"
contem "S26 bundle cobre o inject-jitter.sh" "inject-jitter.sh" "$(cat "${OUT}/nucleo/bundle.sha256")"
INI="$(sed -n 's/^fault=F3 node=isn2 event=start t_epoch_ns=\([0-9]*\)$/\1/p' "${DA}/marcadores.txt")"
FIM="$(sed -n 's/^fault=F3 node=isn2 event=end t_epoch_ns=\([0-9]*\)$/\1/p' "${DA}/marcadores.txt")"
verdade "S26 end depois do start" test "${FIM:-0}" -gt "${INI:-0}"

echo "-- S26b: netem ausente a +2 s do disparo -> RECUSADA (B-40 secao 4.3); +2 s sem ajuste"
novo_caso s26b
parametros f3
matriz_calib "ASYNC-F3:calibracao:1"
: > "${ST}/tc-netem-some"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S26b exit 0 (a fase segue)" "0" "${RC}"
D="$(exec_dir 0)"
ok "S26b RECUSADA" "RECUSADA" "$(json "${D}/checagem.json" 'd["veredito"]')"
contem "S26b motivo sem netem" "F3 sem netem em isn2 a +2 s do disparo" "$(json "${D}/checagem.json" 'd["motivos"]')"
ok "S26b amostra a +2 s, sem netem" "2 False" "$(json "${D}/execucao.json" 'd["falha_efetiva"]["netem_efetiva"]["apos_disparo_s"]') $(json "${D}/execucao.json" 'd["falha_efetiva"]["netem_efetiva"]["netem"]')"

echo "-- S26c: netem rejeitado pelo kernel (exit 5) com o no de pe -> exit 6, sem netem, dead-man desarmado"
novo_caso s26c
parametros f3
matriz_calib "ASYNC-F3:calibracao:1"
: > "${ST}/tc-rejeita-netem"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S26c exit 6" "6" "${RC}"
D="$(exec_dir 0)"
ok "S26c injetor 5" "5" "$(json "${D}/execucao.json" 'd["injetor_exit"]')"
ok "S26c DESCARTADA-INFRA" "DESCARTADA-INFRA" "$(json "${D}/checagem.json" 'd["veredito"]')"
contem "S26c motivo" "injetor F3 saiu com 5" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
ok "S26c sem timer" "0" "$(ls "${ST}"/timer-* 2>/dev/null | grep -c .)"

echo "-- S26d: netem que o injetor e o orquestrador nao removem -> exit 6, dead-man mantido"
novo_caso s26d 5
parametros f3 duracao_s=160 f3_dur_s=120 exec_teto_s=900
matriz_calib "ASYNC-F3:calibracao:1"
: > "${ST}/tc-del-falha"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
CS_NETEM_EFETIVA_MS=60000 rodar calibracao
ok "S26d exit 6" "6" "${RC}"
contem "S26d motivo resto de rede" "resto de rede" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
ok "S26d dead-man continua armado" "1" "$(ls "${ST}"/timer-* 2>/dev/null | grep -c .)"
ok "S26d remocao extra registrada" "True True" "$(json "$(exec_dir 0)/execucao.json" 'd["rede_pos"]["heal_extra"]') $(json "$(exec_dir 0)/execucao.json" 'd["rede_pos"]["residuo"]')"

echo "-- S26e: B1 no F3: o AC-5 do braco B para isn2 sob o netem; o injetor sai com 0 -> aviso, ACEITA"
# escala 5, carga de 220 s: AC-5 do duble 90 s virtuais depois do start do F3 (o marcador do orquestrador),
# depois da amostra do netem a +60 s do disparo; netem por 180 s
novo_caso s26e 5
parametros f3 duracao_s=220 f3_dur_s=180 exec_teto_s=900
matriz_aval "ASYNC-F3:descritiva:1"
echo "127.0.0.1:11223" > "${ST}/ac5-alvo"
echo 90 > "${ST}/ac5-apos-start"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
CS_NETEM_EFETIVA_MS=60000 rodar nucleo
ok "S26e exit 0" "0" "${RC}"
DB="$(ls -d "${OUT}"/exec-*-ASYNC-F3-B)"; DA="$(ls -d "${OUT}"/exec-*-ASYNC-F3-A)"
ok "S26e B: injetor 0 com isn2 parado" "0 isn2" "$(json "${DB}/execucao.json" 'd["injetor_exit"]') $(json "${DB}/execucao.json" 'd["injetor_alvo_parado"]')"
ok "S26e B: ACEITA" "ACEITA" "$(json "${DB}/checagem.json" 'd["veredito"]')"
contem "S26e B: aviso da falha efetiva ate o AC-5" "falha efetiva ate a parada do no pelo AC-5" "$(json "${DB}/checagem.json" 'd["avisos"]')"
ok "S26e B: religamento de isn2" "isn2" "$(json "${DB}/execucao.json" 'd["religamento"]["no"]')"
ok "S26e A: injetor 0, sem alvo parado, ACEITA" "0 None ACEITA" "$(json "${DA}/execucao.json" 'd["injetor_exit"]') $(json "${DA}/execucao.json" 'd["injetor_alvo_parado"]') $(json "${DA}/checagem.json" 'd["veredito"]')"
ok "S26e nenhum netem sobrando" "0" "$(ls "${ST}"/netem-* 2>/dev/null | grep -c .)"
ok "S26e N1 no F3: fim nominal e saida do injetor registrados" "True" "$(json "${DB}/execucao.json" 'abs(d["fim_nominal_desde_ancora_s"] - d["inj_inicio_offset_s"] - 180) < 0.01 and d["injetor_saida_desde_ancora_s"] is not None')"


echo "-- S26f: TERM no orquestrador com o F3 em curso: netem removido, end gravado, dead-man desarmado"
novo_caso s26f 5
parametros f3 duracao_s=160 f3_dur_s=120 exec_teto_s=900
matriz_calib "ASYNC-F3:calibracao:1"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
CS_NETEM_EFETIVA_MS=60000 rodar_fundo calibracao
verdade "S26f netem aplicado" esperar_por 'qdisc|add|dev|eth0|root|netem|delay|20ms' 120
kill -TERM "${BG}"; wait "${BG}"; RC=$?
ok "S26f exit 143" "143" "${RC}"
ok "S26f sem netem" "0" "$(ls "${ST}"/netem-* 2>/dev/null | grep -c .)"
ok "S26f sem timer" "0" "$(ls "${ST}"/timer-* 2>/dev/null | grep -c .)"
ok "S26f marcadores start e end" "start end" "$(sed -n 's/^fault=F3 node=isn2 event=\([a-z]*\) .*/\1/p' "$(exec_dir 0)/marcadores.txt" | paste -sd' ')"

echo "-- S26g: pre-voo: netem sobrando na raiz de um no -> exit 4; F3 sem o campanha-s3/2 -> exit 4; GO de rede errado -> 5"
novo_caso s26g
parametros f3
matriz_calib "ASYNC-F3:calibracao:1"
: > "${ST}/netem-1001"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S26g netem na raiz de isn1 no pre-voo -> exit 4" "4" "${RC}"
contem "S26g motivo cita isn1" "isn1" "${SAIDA_TXT}"
ok "S26g sem compose nem carga" "0" "$(( $(conta 'podman-compose|') + $(cargas) ))"
rm -f "${ST}/netem-1001"
parametros
rodar calibracao
ok "S26g F3 com campanha-s3/1 -> exit 4" "4" "${RC}"
contem "S26g motivo esquema" "campanha-s3/2" "${SAIDA_TXT}"
OUTD="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao \
    --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
    "${REFS[@]}" --saida "${OUT}" 2>&1)"; RC=$?
ok "S26g F3 com campanha-s3/1 -> exit 4 tambem no --dry-run" "4" "${RC}"
parametros f3 inj_offset_s=49 f3_dur_s=251 duracao_s=300 exec_teto_s=500
OUTD="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao \
    --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
    "${REFS[@]}" --saida "${OUT}" 2>&1)"; RC=$?
ok "S26g dry-run com os numeros do rebaseline: exit 0" "0" "${RC}"
contem "S26g plano do F3 (parametros do rebaseline, PR secao 2 e DT-011)" "F3: inject-jitter.sh --node isn2 --iface eth0 --delay 20ms --jitter 13ms --distribution normal --duration 251 a +49 s da ancora; marcadores pelo orquestrador; netem conferido a +2 s do disparo; dead-man 341 s" "${OUTD}"
printf 'go calibracao %s\ngo rede 9\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
parametros f3
rodar calibracao
ok "S26g GO de rede errado antes da primeira F3 -> exit 5" "5" "${RC}"
ok "S26g nenhum netem sem o GO" "0" "$(grep -c 'tc|.*|qdisc|add' "${ST}/chamadas.log")"
fi

# ============================================================================= S26h
if quer S26h; then
echo "== S26h: W-6c: raiz do no do F3 ocupada no disparo (F2/F4 de fora) -> exit 6, sem netem nem dead-man =="
novo_caso s26h
parametros f3
matriz_calib "ASYNC-F3:calibracao:1"
echo 1002 > "${ST}/tc-prio-apos-ancora"
printf 'go calibracao %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S26h exit 6" "6" "${RC}"
contem "S26h motivo raiz ocupada" "raiz de isn2 ocupada ou ilegivel antes da F3" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
ok "S26h nenhum netem aplicado nem dead-man armado" "0 0" "$(grep -c 'tc|.*|qdisc|add' "${ST}/chamadas.log") $(grep -c ' systemd-run|' "${ST}/chamadas.log")"
fi

# ============================================================================= S27
if quer S27; then
echo "== S27: W-6c: swap no portao: registrado sempre; com --swap-limite-kb e swap >= limite, recria antes (mesmo i e semente) =="
novo_caso s27
matriz_calib "ASYNC-none:calibracao:1"
printf 'MemTotal:       24000000 kB\nSwapTotal:       4194300 kB\nSwapFree:        3145724 kB\n' > "${SH}/meminfo"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S27 sem limite: exit 0" "0" "${RC}"
D="$(exec_dir 0)"
ok "S27 sem limite: swap_usado_kb_k1 registrado (SwapTotal - SwapFree)" "1048576" "$(json "${D}/execucao.json" 'd["swap_usado_kb_k1"]')"
ok "S27 sem limite: sem recriacao a mais" "1 None False" "$(grep -c ' podman-compose|.*|up|-d' "${ST}/chamadas.log") $(json "${D}/execucao.json" 'd["swap_portao"]["limite_kb"]') $(json "${D}/execucao.json" 'd["swap_portao"]["recriado"]')"

echo "-- S27b: limite 1048576, swap = limite no portao da primeira -> recria e roda; a segunda ja abaixo"
novo_caso s27b
matriz_calib "ASYNC-none:calibracao:2"
printf 'MemTotal:       24000000 kB\nSwapTotal:       4194300 kB\nSwapFree:        3145724 kB\n' > "${SH}/meminfo"
printf 'MemTotal:       24000000 kB\nSwapTotal:       4194300 kB\nSwapFree:        4194044 kB\n' > "${ST}/meminfo-apos-down-2"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao --swap-limite-kb 1048576
ok "S27b exit 0" "0" "${RC}"
D0="$(exec_dir 0)"; D1="$(exec_dir 1)"
ok "S27b i=0 ACEITA (recriar nao e recusa)" "ACEITA" "$(json "${D0}/checagem.json" 'd["veredito"]')"
ok "S27b i=0 leituras e recriacao" "[1048576, 256] True 1048576" "$(json "${D0}/execucao.json" 'd["swap_portao"]["leituras_kb"]') $(json "${D0}/execucao.json" 'd["swap_portao"]["recriado"]') $(json "${D0}/execucao.json" 'd["swap_portao"]["limite_kb"]')"
ok "S27b i=0 swap_usado_kb_k1 = leitura antes do lancamento" "256" "$(json "${D0}/execucao.json" 'd["swap_usado_kb_k1"]')"
ok "S27b i=1 sem recriacao a mais" "[256] False" "$(json "${D1}/execucao.json" 'd["swap_portao"]["leituras_kb"]') $(json "${D1}/execucao.json" 'd["swap_portao"]["recriado"]')"
ok "S27b tres ups (duas execucoes e uma recriacao pelo swap)" "3" "$(grep -c ' podman-compose|.*|up|-d' "${ST}/chamadas.log")"
ok "S27b i=0 roda uma vez com a semente 60000" "1" "$(grep -c ' java|-jar|.*|--seed|60000|' "${ST}/chamadas.log" | head -1)"
verdade "S27b brutos da primeira recriacao guardados" test -f "${D0}/antes-recriacao-swap/compose-up.log" -a -s "${D0}/antes-recriacao-swap/portao.json" -a -s "${D0}/antes-recriacao-swap/caches.tsv"
verdade "S27b K1 de novo depois da recriacao" test -s "${D0}/portao.json"
contem "S27b log da recriacao pelo swap" "swap 1048576 kB >= 1048576 kB" "$(cat "${OUT}/calibracao/orquestrador.log")"

echo "-- S27c: swap continua >= limite depois da recriacao -> a fase para com 11 sem rodar a execucao (P-59); retomada roda o mesmo i"
novo_caso s27c
matriz_calib "ASYNC-none:calibracao:1"
printf 'MemTotal:       24000000 kB\nSwapTotal:       4194300 kB\nSwapFree:        2000000 kB\n' > "${SH}/meminfo"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao --swap-limite-kb 1048576
ok "S27c exit 11 (parada de memoria, P-59)" "11" "${RC}"
D="$(exec_dir 0)"
ok "S27c a execucao nao rodou (nenhuma carga)" "0" "$(cargas)"
ok "S27c dois ups (a recriacao pelo swap aconteceu)" "2" "$(grep -c ' podman-compose|.*|up|-d' "${ST}/chamadas.log")"
contem "S27c motivo na ultima linha do log" "parada swap: swap continua 2194300 kB >= 1048576 kB depois da recriacao" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
contem "S27c motivo no execucao.json" "swap continua 2194300 kB >= 1048576 kB depois da recriacao" "$(json "${D}/execucao.json" 'd["swap_portao"]["parada"]')"
ok "S27c leituras no execucao.json" "[2194300, 2194300] True 2194300" "$(json "${D}/execucao.json" 'd["swap_portao"]["leituras_kb"]') $(json "${D}/execucao.json" 'd["swap_portao"]["recriado"]') $(json "${D}/execucao.json" 'd["swap_usado_kb_k1"]')"
verdade "S27c sem checagem.json (nao e veredito da execucao)" test ! -e "${D}/checagem.json"
# retomada com o swap baixo: o diretorio sem stdout.log vira .abortada-<UTC> e o mesmo i roda
printf 'MemTotal:       24000000 kB\nSwapTotal:       4194300 kB\nSwapFree:        4194300 kB\n' > "${SH}/meminfo"
rodar calibracao --swap-limite-kb 1048576
ok "S27c retomada exit 0" "0" "${RC}"
verdade "S27c diretorio da parada guardado como abortada" test -s "$(ls -d "${OUT}"/exec-0000-ASYNC-none-A.abortada-* 2>/dev/null | head -1)/execucao.json"
ok "S27c o mesmo i roda na retomada (semente 60000, uma carga)" "1" "$(grep -c ' java|-jar|.*|--seed|60000|' "${ST}/chamadas.log")"
ok "S27c ACEITA na retomada" "ACEITA" "$(json "$(exec_dir 0)/checagem.json" 'd["veredito"]')"

echo "-- S27d: --swap-limite-kb invalido -> 2; /proc/meminfo sem Swap com limite -> 4 no pre-voo; dry-run mostra o limite"
novo_caso s27d
matriz_calib "ASYNC-none:calibracao:1"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
for ruim in 0 -5 abc 1.5; do
    rodar calibracao --swap-limite-kb "${ruim}"
    ok "S27d --swap-limite-kb ${ruim} -> exit 2" "2" "${RC}"
done
printf 'MemTotal:       24000000 kB\n' > "${SH}/meminfo"
rodar calibracao --swap-limite-kb 1048576
ok "S27d meminfo sem Swap com limite -> exit 4" "4" "${RC}"
contem "S27d motivo meminfo" "meminfo" "${SAIDA_TXT}"
ok "S27d sem compose" "0" "$(conta 'podman-compose|')"
OUTD="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao \
    --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
    "${REFS[@]}" --saida "${OUT}" --swap-limite-kb 1048576 --exigir-trilha-completa 2>&1)"; RC=$?
ok "S27d dry-run exit 0" "0" "${RC}"
contem "S27d dry-run mostra as opcoes" "swap_limite_kb=1048576 exigir_trilha_completa=sim" "${OUTD}"
fi

# ============================================================================= S28
if quer S28; then
echo "== S28: W-6c: trilha sem fim ou com linhas_perdidas > 0 -> trilha_incompleta; com --exigir-trilha-completa, DESCARTADA-INFRA =="
novo_caso s28
matriz_calib "ASYNC-none:calibracao:1"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao --exigir-trilha-completa
ok "S28 trilha completa: exit 0, ACEITA, trilha_incompleta false" "0 ACEITA False" "${RC} $(json "$(exec_dir 0)/checagem.json" 'd["veredito"]') $(json "$(exec_dir 0)/execucao.json" 'd["trilha_incompleta"]')"
ok "S28 trilha completa: linhas_perdidas 0 registrado" "True 0" "$(json "$(exec_dir 0)/execucao.json" 'd["trilha"]["fim"]') $(json "$(exec_dir 0)/execucao.json" 'd["trilha"]["linhas_perdidas"]')"
rodar calibracao
ok "S28 retomada sem a opcao (bundle de opcoes mudou) -> exit 4" "4" "${RC}"
contem "S28 motivo bundle" "bundle mudou" "${SAIDA_TXT}"
for caso in perdidas sem-fim; do
    for exigir in nao sim; do
        novo_caso "s28-${caso}-${exigir}"
        matriz_calib "ASYNC-none:calibracao:1"
        if [[ "${caso}" == perdidas ]]; then echo 2 > "${ST}/linhas-perdidas"; else : > "${ST}/java-sem-fim"; fi
        printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
        if [[ "${exigir}" == sim ]]; then rodar calibracao --exigir-trilha-completa; else rodar calibracao; fi
        D="$(exec_dir 0)"
        ok "S28 ${caso} exigir=${exigir}: exit 0 (a fase segue)" "0" "${RC}"
        ok "S28 ${caso} exigir=${exigir}: trilha_incompleta" "True" "$(json "${D}/execucao.json" 'd["trilha_incompleta"]')"
        if [[ "${caso}" == perdidas ]]; then M="linhas_perdidas = 2"; else M="sem a linha fim"; fi
        contem "S28 ${caso} exigir=${exigir}: motivo no execucao.json" "${M}" "$(json "${D}/execucao.json" 'd["trilha"]["motivo"]')"
        if [[ "${exigir}" == sim ]]; then
            ok "S28 ${caso}: DESCARTADA-INFRA" "DESCARTADA-INFRA" "$(json "${D}/checagem.json" 'd["veredito"]')"
            contem "S28 ${caso}: motivo infra" "infra: trilha de decisoes incompleta (${M}" "$(json "${D}/checagem.json" 'd["motivos"]')"
        else
            ok "S28 ${caso}: sem a opcao, ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
            contem "S28 ${caso}: aviso" "trilha de decisoes incompleta (${M}" "$(json "${D}/checagem.json" 'd["avisos"]')"
        fi
    done
done
fi

# ============================================================================= S29
if quer S29; then
echo "== S29: I-1 da V-W6: meta da trilha 1 s depois da ancora (gravadora com fila do W-2b): releitura a cada 0,2 s ate 5 s =="
# Escala 4: o prazo de 5 s virtuais e 1,25 s reais, varias leituras do python do Windows. O duble so grava a meta
# depois de uma leitura que saiu com 4, entao a primeira leitura sempre falha.
novo_caso s29 4
python_anota_meta
matriz_calib "ASYNC-none:calibracao:1"
echo 1 > "${ST}/java-meta-atraso"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S29 meta atrasada: exit 0 (a fase nao para)" "0" "${RC}"
D="$(exec_dir 0)"
ok "S29 meta atrasada: ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]' 2>/dev/null)"
ok "S29 primeira leitura da meta saiu com 4 (arquivo ainda ausente)" "4" "$(head -1 "${ST}/py-meta-rc" 2>/dev/null)"
ok "S29 ultima leitura da meta saiu com 0" "0" "$(tail -1 "${ST}/py-meta-rc" 2>/dev/null)"
verdade "S29 carga nao foi parada" test -z "$(cat "${ST}"/java-morto-* 2>/dev/null)"
contem "S29 log da releitura" "meta da trilha lida na leitura" "$(log_fase calibracao)"

echo "== S29n: meta que nao chega em 5 s: carga parada, DESCARTADA-INFRA sem injecao, e a fase segue (exit 0, nao 6) =="
# inj_offset_s = 3 s, antes do fim do prazo da meta: a falha nao pode ser disparada numa carga ja parada.
novo_caso s29n 4
python_anota_meta
parametros inj_offset_s=3
matriz_calib "ASYNC-F1:calibracao:2"
: > "${ST}/java-meta-nunca"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S29n exit 0 (disco lento nao e erro de configuracao)" "0" "${RC}"
D0="$(exec_dir 0)"; D1="$(exec_dir 1)"
ok "S29n i=0 DESCARTADA-INFRA" "DESCARTADA-INFRA" "$(json "${D0}/checagem.json" 'd["veredito"]' 2>/dev/null)"
contem "S29n i=0 motivo meta ausente" "meta da trilha ausente ou ilegivel" "$(json "${D0}/checagem.json" 'd["motivos"]' 2>/dev/null)"
ok "S29n i=1 ACEITA (a fase seguiu)" "ACEITA" "$(json "${D1}/checagem.json" 'd["veredito"]' 2>/dev/null)"
ok "S29n uma carga parada (a de i=0)" "1" "$(ls "${ST}"/java-morto-* 2>/dev/null | wc -l | tr -d ' ')"
N4="$(grep -cx 4 "${ST}/py-meta-rc" 2>/dev/null)"
verdade "S29n i=0 releu a meta (mais de uma leitura com 4)" test "${N4:-0}" -ge 2
ok "S29n i=0 sem injecao (marcadores vazios)" "" "$(grep -F 'fault=F1' "${D0}/marcadores.txt" 2>/dev/null)"
# ' podman|kill|': so a linha do shim de podman (a do sudo, "sudo|podman|kill|...", contaria a mesma chamada duas vezes)
ok "S29n um so podman kill (o F1 de i=1)" "1" "$(conta ' podman|kill|')"
fi

# ============================================================================= S30
if quer S30; then
echo "== S30: W-10: --sonda-replay acrescenta --s3-replay-probe --sweep a linha do jar; sem ela a linha e a de antes =="
novo_caso s30
matriz_calib "ASYNC-none:calibracao:1"
OUTD="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao     --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}"     "${REFS[@]}" --saida "${OUT}" 2>&1)"; RC=$?
ok "S30 dry-run sem a opcao: exit 0" "0" "${RC}"
contem "S30 sem a opcao: sonda_replay=nao nas opcoes" "exigir_trilha_completa=nao sonda_replay=nao" "${OUTD}"
nao_contem "S30 sem a opcao: plano sem --s3-replay-probe" "--s3-replay-probe" "${OUTD}"
nao_contem "S30 sem a opcao: plano sem --sweep" "--sweep" "${OUTD}"
OUTD="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao     --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}"     "${REFS[@]}" --saida "${OUT}" --sonda-replay 2>&1)"; RC=$?
ok "S30 dry-run com a opcao: exit 0" "0" "${RC}"
contem "S30 com a opcao: sonda_replay=sim nas opcoes" "sonda_replay=sim" "${OUTD}"
contem "S30 com a opcao: plano com --s3-replay-probe --sweep no fim" "--rejoin-timeout-sec 30 --s3-replay-probe --sweep" "${OUTD}"
printf 'go calibracao %s
' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao --sonda-replay
ok "S30 execucao com a opcao: exit 0, ACEITA" "0 ACEITA" "${RC} $(json "$(exec_dir 0)/checagem.json" 'd["veredito"]')"
ok "S30 a carga e o pre-voo recebem --s3-replay-probe e --sweep" "$(grep -cF ' java|-jar|' "${ST}/chamadas.log")"     "$(grep -F ' java|-jar|' "${ST}/chamadas.log" | grep -cF -- '|--s3-replay-probe|--sweep')"
contem "S30 execucao.json com a linha do jar da sonda" "--s3-replay-probe" "$(json "$(exec_dir 0)/execucao.json" 'd["comando"]')"
rodar calibracao
ok "S30 retomada sem a opcao (bundle de opcoes mudou) -> exit 4" "4" "${RC}"
fi

# ============================================================================= S31
if quer S31; then
echo "== S31: carga S3 parametrizada: os s3_* do --parametros viram --s3-* na linha do jar; ausentes, a linha e a de antes =="
novo_caso s31
matriz_calib "ASYNC-none:calibracao:1"
dry31() {  # dry31 [args extras do orquestrador]: RC, OUTD e LJAR (a linha do jar no plano)
    OUTD="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao         --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}"         "${REFS[@]}" --saida "${OUT}" "$@" 2>&1)"; RC=$?
    LJAR="$(printf '%s
' "${OUTD}" | grep -F -- ' --scenario S3 ' | head -1)"
}
dry31
ok "S31 sem s3_*: dry-run exit 0" "0" "${RC}"
L0="${LJAR}"
ok "S31 sem s3_*: a linha do jar termina como antes (--rejoin-timeout-sec 30)" "--rejoin-timeout-sec 30" "${L0: -23}"
nao_contem "S31 sem s3_*: nenhuma opcao --s3-" "--s3-" "${L0}"
contem "S31 sem s3_*: dry-run diz que a carga e a padrao do programa" "DRY-RUN carga S3: padrao do programa" "${OUTD}"
parametros s3_users=30 s3_think_ms=500 s3_logout_prob=0.9
dry31
ok "S31 com s3_*: dry-run exit 0" "0" "${RC}"
ok "S31 com s3_*: linha do jar = a de antes + as opcoes, na ordem da tabela"     "${L0} --s3-users 30 --s3-think-ms 500 --s3-logout-prob 0.9" "${LJAR}"
contem "S31 com s3_*: dry-run mostra a carga" "DRY-RUN carga S3: --s3-users 30 --s3-think-ms 500 --s3-logout-prob 0.9" "${OUTD}"
dry31 --sonda-replay
ok "S31 com s3_* e --sonda-replay: carga antes da sonda"     "${L0} --s3-users 30 --s3-think-ms 500 --s3-logout-prob 0.9 --s3-replay-probe --sweep" "${LJAR}"
for ruim in s3_logout_prob=1.5 s3_users=-1 s3_think_ms=0 s3_users=2.5 s3_foo=1; do
    parametros "${ruim}"
    dry31
    ok "S31 ${ruim}: dry-run recusa (exit 4)" "4" "${RC}"
    contem "S31 ${ruim}: motivo com o nome" "${ruim%%=*}" "${OUTD}"
done
parametros s3_users=30 s3_think_ms=500 s3_logout_prob=0.9
printf 'go calibracao %s
' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
D="$(exec_dir 0)"
ok "S31 execucao com s3_*: exit 0, ACEITA" "0 ACEITA" "${RC} $(json "${D}/checagem.json" 'd["veredito"]')"
ok "S31 a carga e o pre-voo recebem as opcoes" "$(grep -cF ' java|-jar|' "${ST}/chamadas.log")"     "$(grep -F ' java|-jar|' "${ST}/chamadas.log" | grep -cF -- '|--rejoin-timeout-sec|30|--s3-users|30|--s3-think-ms|500|--s3-logout-prob|0.9')"
ok "S31 execucao.json: carga_s3" "{'s3_users': 30, 's3_think_ms': 500, 's3_logout_prob': 0.9}" "$(json "${D}/execucao.json" 'd["carga_s3"]')"
contem "S31 execucao.json: comando com as opcoes" "'--s3-logout-prob', '0.9'" "$(json "${D}/execucao.json" 'd["comando"]')"
contem "S31 bundle com a carga" "carga_s3:--s3-users 30 --s3-think-ms 500 --s3-logout-prob 0.9" "$(cat "${OUT}/calibracao/bundle.sha256")"
contem "S31 ambiente.md com os parametros de carga" "s3_logout_prob=0.9" "$(cat "${OUT}/calibracao/ambiente.md")"
parametros s3_users=31 s3_think_ms=500 s3_logout_prob=0.9
rodar calibracao
ok "S31 retomada com outra carga (bundle mudou) -> exit 4" "4" "${RC}"
contem "S31 motivo bundle" "bundle mudou" "${SAIDA_TXT}"

echo "-- S31b: execucao sem s3_*: carga_s3 vazio, linha do jar sem --s3-, bundle com carga_s3:-"
novo_caso s31b
matriz_calib "ASYNC-none:calibracao:1"
printf 'go calibracao %s
' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
D="$(exec_dir 0)"
ok "S31b exit 0, ACEITA" "0 ACEITA" "${RC} $(json "${D}/checagem.json" 'd["veredito"]')"
ok "S31b execucao.json: carga_s3 vazio" "{}" "$(json "${D}/execucao.json" 'd["carga_s3"]')"
ok "S31b nenhuma linha do jar com --s3-" "0" "$(grep -F ' java|-jar|' "${ST}/chamadas.log" | grep -cF -- '|--s3-')"
contem "S31b bundle com carga_s3:-" "carga_s3:-" "$(cat "${OUT}/calibracao/bundle.sha256")"
fi

# ============================================================================= S32
if quer S32; then
echo "== S32: D-1 da recalibracao: s3_replay_late_max/min_sec/max_sec do --parametros so com --sonda-replay, como --s3-replay-* na linha do jar =="
novo_caso s32
matriz_calib "ASYNC-none:calibracao:1"
dry32() {  # dry32 [args extras do orquestrador]: RC, OUTD e LJAR (a linha do jar no plano)
    OUTD="$(PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase calibracao \
        --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}" \
        "${REFS[@]}" --saida "${OUT}" "$@" 2>&1)"; RC=$?
    LJAR="$(printf '%s\n' "${OUTD}" | grep -F -- ' --scenario S3 ' | head -1)"
}
dry32
L0="${LJAR}"
for campo in s3_replay_late_max=268 s3_replay_min_sec=2 s3_replay_max_sec=4; do
    parametros "${campo}"
    dry32
    ok "S32 ${campo} sem --sonda-replay: recusado no dry-run (exit 4)" "4" "${RC}"
    contem "S32 ${campo} sem --sonda-replay: motivo com o nome" "${campo%%=*}" "${OUTD}"
    contem "S32 ${campo} sem --sonda-replay: motivo cita a opcao" "--sonda-replay" "${OUTD}"
done
parametros s3_replay_late_max=268
dry32 --sonda-replay
ok "S32 late-max com --sonda-replay: dry-run exit 0" "0" "${RC}"
ok "S32 late-max com --sonda-replay: linha do jar" "${L0} --s3-replay-late-max 268 --s3-replay-probe --sweep" "${LJAR}"
contem "S32 dry-run mostra o late-max na carga S3" "DRY-RUN carga S3: --s3-replay-late-max 268" "${OUTD}"
parametros s3_users=40 s3_replay_late_max=268 s3_replay_min_sec=2 s3_replay_max_sec=4.5
dry32 --sonda-replay
ok "S32 carga e os tres da sonda: linha do jar na ordem do conferidor" \
    "${L0} --s3-users 40 --s3-replay-min-sec 2 --s3-replay-max-sec 4.5 --s3-replay-late-max 268 --s3-replay-probe --sweep" "${LJAR}"
for ruim in s3_replay_late_max=-1 s3_replay_late_max=2.5 s3_replay_min_sec=0 s3_replay_max_sec=0.5; do
    parametros "${ruim}"
    dry32 --sonda-replay
    ok "S32 ${ruim} com --sonda-replay: recusado (exit 4)" "4" "${RC}"
    contem "S32 ${ruim}: motivo com o nome" "${ruim%%=*}" "${OUTD}"
done
parametros s3_replay_late_max=268
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao --sonda-replay
D="$(exec_dir 0)"
ok "S32 execucao com late-max e --sonda-replay: exit 0, ACEITA" "0 ACEITA" "${RC} $(json "${D}/checagem.json" 'd["veredito"]')"
ok "S32 a carga e o pre-voo recebem --s3-replay-late-max 268" "$(grep -cF ' java|-jar|' "${ST}/chamadas.log")" \
    "$(grep -F ' java|-jar|' "${ST}/chamadas.log" | grep -cF -- '|--rejoin-timeout-sec|30|--s3-replay-late-max|268|--s3-replay-probe|--sweep')"
ok "S32 execucao.json: carga_s3 com o late-max" "{'s3_replay_late_max': 268}" "$(json "${D}/execucao.json" 'd["carga_s3"]')"
contem "S32 bundle com o late-max" "carga_s3:--s3-replay-late-max 268" "$(cat "${OUT}/calibracao/bundle.sha256")"
contem "S32 bundle com a sonda nas opcoes" "sonda_replay=sim" "$(cat "${OUT}/calibracao/bundle.sha256")"
fi

# ============================================================================= S33
if quer S33; then
echo "== S33: DT-027: --dry-run da matriz fatorial: fusao no plano, os dois JSON e o JAR conferidos, teto da fusao na linha =="
novo_caso s33
parametros fusao_teto_s=20
caches_fat; compose_fat
matriz_fat "ASYNC-F2:teste:1,ASYNC-none:descritiva:1"
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S33 dry-run fatorial: exit 0" "0" "${RC}"
ok "S33 seis execucoes no plano (4 + 2)" "6" "$(grep -c '^PLANO i=' <<< "${OUTD}")"
ok "S33 fusao no plano: 4 pnn (PO, PL, A, B) e 2 a1 (AO, AL)" "4 2" "$(grep -c '^PLANO i=.* fusao=pnn ' <<< "${OUTD}") $(grep -c '^PLANO i=.* fusao=a1 ' <<< "${OUTD}")"
for br in PO:shadow:pnn PL:active:pnn AO:shadow:a1 AL:active:a1 A:shadow:pnn B:active:pnn; do
    IFS=: read -r b c f <<< "${br}"
    ok "S33 braco ${b}: controller=${c} fusao=${f}" "1" "$(grep -c "^PLANO i=.* braco=${b} controller=${c} fusao=${f} " <<< "${OUTD}")"
done
contem "S33 linha do programa com o teto da fusao depois do --sweep" "--s3-replay-probe --sweep --sweep-merge-timeout-sec 20" "${OUTD}"
contem "S33 os dois JSON da regra de fusao conferidos" "DRY-RUN fusao: pnn=sessions-async.json PREFERRED_NON_NULL" "${OUTD}"
contem "S33 o JSON da A1 com a classe" "a1=sessions-async-a1.json br.unipampa.tcc.servidor.PoliticaFusaoSessoes" "${OUTD}"
contem "S33 teto da fusao antes da varredura" "DRY-RUN fusao antes da varredura: fusao_teto_s=20" "${OUTD}"
contem "S33 JAR da extensao montado nos tres nos, SHA-256 conferido" "DRY-RUN extensao: ${EXT} montado nos 3 nos (SHA-256 confere)" "${OUTD}"
dry_fat nucleo --extensao-sha256 "${EXT_SHA}"
ok "S33 matriz fatorial sem --sonda-replay -> exit 4" "4" "${RC}"
contem "S33 motivo: instrumentos da DT-026" "--sonda-replay" "${OUTD}"
parametros
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S33 matriz fatorial sem fusao_teto_s -> exit 4" "4" "${RC}"
contem "S33 motivo: fusao_teto_s" "fusao_teto_s" "${OUTD}"
parametros fusao_teto_s=31
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S33 fusao_teto_s que passa do fim da carga (10 + 20 + 31 > 60) -> exit 4" "4" "${RC}"
parametros fusao_teto_s=20
dry_fat nucleo --sonda-replay --extensao-sha256 "$(printf 'c%.0s' {1..64})"
ok "S33 SHA-256 do JAR da extensao errado -> exit 4" "4" "${RC}"
contem "S33 motivo: JAR da extensao" "extensao" "${OUTD}"
caches_fat sem-a1
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S33 sem o sessions-async-a1.json -> exit 4" "4" "${RC}"
contem "S33 motivo cita o arquivo" "sessions-async-a1.json" "${OUTD}"
caches_fat a1-pnn
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S33 sessions-async-a1.json com PREFERRED_NON_NULL -> exit 4" "4" "${RC}"
contem "S33 motivo: politica do arquivo" "PoliticaFusaoSessoes" "${OUTD}"
caches_fat
for c in sem-jar dois-nos sem-arquivo; do
    compose_fat "${c}"
    dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
    ok "S33 compose ${c} com braco A1 -> exit 4" "4" "${RC}"
    contem "S33 compose ${c}: motivo extensao" "extensao" "${OUTD}"
done
compose_fat
awk -F'\t' 'NR > 1 && $10 == "AL" {next} {print}' "${MAT}" > "${MAT}.x"; mv "${MAT}.x" "${MAT}"; MAT_SHA="$(sha256sum "${MAT}" | cut -d' ' -f1)"
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S33 bloco fatorial sem o AL -> exit 4" "4" "${RC}"
contem "S33 motivo pareamento" "pareamento" "${OUTD}"
ok "S33 dry-runs nao chamam java/podman/sudo/curl" "0" "$(grep -cE ' (java|podman|podman-compose|sudo|curl|systemd-run)([|]|$)' "${ST}/chamadas.log")"
matriz_calib "ASYNC-none:calibracao:1"
compose_fat sem-jar; unset CS_DIR_CACHES
parametros
dry_fat calibracao
ok "S33 matriz de 13 colunas sem o JAR nem o JSON da A1: como antes (exit 0)" "0" "${RC}"
nao_contem "S33 matriz de 13 colunas: sem fusao= no plano" "fusao=" "$(grep '^PLANO i=' <<< "${OUTD}")"
fi

# ============================================================================= S34
if quer S34; then
echo "== S34: DT-027: bloco 2x2 executado: JSON do braco criado e lido de volta, politica e A1-POLITICA nos tres nos, manifesto fatorial =="
novo_caso s34
parametros fusao_teto_s=20
caches_fat; compose_fat
matriz_fat "ASYNC-none:teste:1"
printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S34 exit 0" "0" "${RC}"
POL_A1="br.unipampa.tcc.servidor.PoliticaFusaoSessoes"
declare -A CTL_DE=([PO]=shadow [PL]=active [AO]=shadow [AL]=active)
for br in PO:pnn:PREFERRED_NON_NULL PL:pnn:PREFERRED_NON_NULL AO:a1:${POL_A1} AL:a1:${POL_A1}; do
    IFS=: read -r b f pol <<< "${br}"
    D="$(ls -d "${OUT}"/exec-*-ASYNC-none-"${b}")"
    ok "S34 ${b} ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
    ok "S34 ${b} checagem com a fusao" "${f}" "$(json "${D}/checagem.json" 'd["fusao"]')"
    ok "S34 ${b} execucao.json: fusao (nome combinado com o W-5e)" "${f}" "$(json "${D}/execucao.json" 'd["fusao"]')"
    ok "S34 ${b} execucao.json: controller e bloco" "${CTL_DE[${b}]} 0" "$(json "${D}/execucao.json" 'd["controller"] + " " + d["bloco"]')"
    ok "S34 ${b} execucao.json: arquivo da variante" "sessions-async$([[ ${f} == a1 ]] && echo -a1).json" "$(json "${D}/execucao.json" 'd["fusao_config"]["arquivo"]')"
    ok "S34 ${b} SHA-256 do arquivo da variante" "$(sha256sum "${CACHES_T}/$(json "${D}/execucao.json" 'd["fusao_config"]["arquivo"]')" | cut -d' ' -f1)" "$(json "${D}/execucao.json" 'd["fusao_config"]["arquivo_sha256"]')"
    ok "S34 ${b} politica lida de volta nos tres nos" "${pol} ${pol} ${pol}" "$(json "${D}/execucao.json" '" ".join(d["fusao_config"]["politica_lida"])')"
    ok "S34 ${b} counters-async PREFERRED_NON_NULL nos tres (TD-020 da A1)" "PREFERRED_NON_NULL PREFERRED_NON_NULL PREFERRED_NON_NULL" "$(json "${D}/execucao.json" '" ".join(d["fusao_config"]["counters_async_lida"])')"
    if [[ "${f}" == a1 ]]; then n=1; else n=0; fi
    ok "S34 ${b} A1-POLITICA carregada por no" "${n} ${n} ${n}" "$(json "${D}/execucao.json" '" ".join(str(x) for x in d["fusao_config"]["a1_politica_carregada"])')"
    ok "S34 ${b} fusao_config ok" "True" "$(json "${D}/execucao.json" 'd["fusao_config"]["ok"]')"
    ok "S34 ${b} t_vista_checagem_ns = o instante da checagem do programa (fusao-rep-001.json), so registro" "$(json "${D}/fusao-rep-001.json" 'd["t_vista_ns"]')" "$(json "${D}/execucao.json" 'd.get("t_vista_checagem_ns")')"
    ok "S34 ${b} sem falha (sem end): t_fusao_ns ausente (P-65: o instante vem da trilha, depois do end)" "False" "$(json "${D}/execucao.json" '"t_fusao_ns" in d')"
    contem "S34 ${b} fusao_trilha diz por que" "end" "$(json "${D}/execucao.json" 'd["fusao_trilha"]["motivo"]')"
    verdade "S34 ${b} sessions-async criado com o JSON do braco" cmp -s "${D}/caches/sessions-async.json" "${CACHES_T}/sessions-async$([[ ${f} == a1 ]] && echo -a1).json"
    ok "S34 ${b} extensao_sha256" "${EXT_SHA}" "$(json "${D}/execucao.json" 'd["extensao_sha256"]')"
    ok "S34 ${b} camada 3 antes sem divergencia (contra o JSON do braco)" "None" "$(json "${D}/execucao.json" 'd["camada3_pre"]["divergencias"]')"
    # niveis de log com o fatorial: o ajusta-log.sh roda depois dos caches de cada execucao, tambem com a variante a1
    ok "S34 ${b} P-64: ajusta-log.sh depois dos caches (dois PUT 204 por no)" "6" "$(awk -F'\t' '$3 == "PUT" && $5 == 204' "${D}/loggers.tsv" 2>/dev/null | wc -l | tr -d ' ')"
    ok "S34 ${b} P-64: niveis lidos de volta nos tres nos" "3" "$(awk -F'\t' '$3 == "GET" && $5 == 200' "${D}/loggers.tsv" 2>/dev/null | wc -l | tr -d ' ')"
    contem "S34 ${b} linha do programa com --sweep-merge-timeout-sec 20" "'--sweep', '--sweep-merge-timeout-sec', '20'" "$(json "${D}/execucao.json" 'd["comando"]')"
done
ok "S34 mesma semente nos quatro bracos" "1" "$(cat "${OUT}"/exec-*/execucao.json | grep -o '"seed": [0-9]*' | sort -u | wc -l | tr -d ' ')"
ok "S34 manifesto-bracos.tsv: o cabecalho de sempre (comparar_bracos.py)" $'bloco\tcelula\tbraco\texecucao' "$(head -1 "${OUT}/manifesto-bracos.tsv" 2>/dev/null)"
ok "S34 manifesto-bracos.tsv: os quatro bracos do bloco 0 (PO, PL, AO, AL)" "0 ASYNC-none AL|0 ASYNC-none AO|0 ASYNC-none PL|0 ASYNC-none PO" "$(awk -F'\t' 'NR > 1 {print $1 " " $2 " " $3}' "${OUT}/manifesto-bracos.tsv" 2>/dev/null | sort | paste -sd'|')"
ok "S34 manifesto-bracos.tsv: cada braco aponta o seu diretorio" "4" "$(awk -F'\t' 'NR > 1 && $4 ~ ("^exec-[0-9]+-ASYNC-none-" $3 "$")' "${OUT}/manifesto-bracos.tsv" 2>/dev/null | wc -l | tr -d ' ')"
if [[ -n "${CS_TESTE_GUARDAR:-}" ]]; then rm -rf "${CS_TESTE_GUARDAR}/s34-saida"; cp -r "${OUT}" "${CS_TESTE_GUARDAR}/s34-saida"; fi
contem "S34 bundle com o sessions-async-a1.json" "sessions-async-a1.json" "$(cat "${OUT}/nucleo/bundle.sha256")"
contem "S34 bundle com o JAR da extensao" "${EXT_SHA}  tcc-extensao-servidor.jar" "$(cat "${OUT}/nucleo/bundle.sha256")"
contem "S34 ambiente.md com o JAR da extensao" "extensao: ${EXT}" "$(cat "${OUT}/nucleo/ambiente.md")"
rodar nucleo --sonda-replay
ok "S34 sem --extensao-sha256 fora do --dry-run (JAR montado) -> exit 2" "2" "${RC}"
contem "S34 motivo --extensao-sha256" "--extensao-sha256" "${SAIDA_TXT}"
fi

# ============================================================================= S35
if quer S35; then
echo "== S35: DT-027: politica que nao ficou (criacao recusada, A1-POLITICA ausente num no, classe carregada no braco PNN) -> DESCARTADA-INFRA sem carga, a fase segue =="
for caso in post-falha sem-log-isn2 log-no-pnn; do
    novo_caso "s35-${caso}"
    parametros fusao_teto_s=20
    caches_fat; compose_fat
    matriz_fat "ASYNC-none:teste:1"
    case "${caso}" in
        post-falha) : > "${ST}/a1-post-falha"; ALVO="$(awk -F'\t' 'NR > 1 && $14 == "a1" {print $10; exit}' "${MAT}")" ;;
        sem-log-isn2) : > "${ST}/a1-sem-log-isn2"; ALVO="$(awk -F'\t' 'NR > 1 && $14 == "a1" {print $10; exit}' "${MAT}")" ;;
        log-no-pnn) : > "${ST}/a1-log-sempre"; ALVO="$(awk -F'\t' 'NR > 1 && $14 == "pnn" {print $10; exit}' "${MAT}")" ;;
    esac
    printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
    rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
    ok "S35 ${caso}: exit 0 (a fase segue)" "0" "${RC}"
    D="$(ls -d "${OUT}"/exec-*-ASYNC-none-"${ALVO}")"
    IALVO="$(json "${D}/checagem.json" 'd["i"]')"
    ok "S35 ${caso}: ${ALVO} DESCARTADA-INFRA" "DESCARTADA-INFRA" "$(json "${D}/checagem.json" 'd["veredito"]')"
    contem "S35 ${caso}: motivo infra: fusao" "infra: fusao" "$(json "${D}/checagem.json" '"; ".join(d["motivos"])')"
    ok "S35 ${caso}: fusao_config ok false no execucao.json" "False" "$(json "${D}/execucao.json" 'd["fusao_config"]["ok"]')"
    ok "S35 ${caso}: fusao e controller do braco descartado no execucao.json" "$([[ ${ALVO} == A* ]] && echo a1 || echo pnn)" "$(json "${D}/execucao.json" 'd["fusao"]')"
    ok "S35 ${caso}: sem t_fusao_ns no braco sem carga" "False" "$(json "${D}/execucao.json" '"t_fusao_ns" in d')"
    verdade "S35 ${caso}: sem carga no braco descartado (sem stdout.log)" test ! -e "${D}/stdout.log"
    verdade "S35 ${caso}: MANIFEST do braco descartado" test -s "${D}/MANIFEST.sha256"
    ok "S35 ${caso}: cargas = bracos antes do descartado" "${IALVO}" "$(cargas)"
    for d2 in "${OUT}"/exec-*-ASYNC-none-*; do
        i2="$(json "${d2}/checagem.json" 'd["i"]')"
        if [[ "${i2}" -gt "${IALVO}" ]]; then ok "S35 ${caso}: i=${i2} depois do descartado PULADA (bloco refeito inteiro)" "PULADA" "$(json "${d2}/checagem.json" 'd["veredito"]')"; fi
        if [[ "${i2}" -lt "${IALVO}" ]]; then ok "S35 ${caso}: i=${i2} antes do descartado ACEITA" "ACEITA" "$(json "${d2}/checagem.json" 'd["veredito"]')"; fi
    done
    case "${caso}" in
        post-falha) contem "S35 post-falha: motivo cita a criacao do sessions-async" "sessions-async" "$(json "${D}/checagem.json" '"; ".join(d["motivos"])')" ;;
        sem-log-isn2) contem "S35 sem-log-isn2: motivo cita isn2 e a linha" "A1-POLITICA carregada" "$(json "${D}/checagem.json" '"; ".join(d["motivos"])')"
                      ok "S35 sem-log-isn2: contagem por no" "1 0 1" "$(json "${D}/execucao.json" '" ".join(str(x) for x in d["fusao_config"]["a1_politica_carregada"])')" ;;
        log-no-pnn) contem "S35 log-no-pnn: motivo cita a linha no braco PNN" "A1-POLITICA carregada" "$(json "${D}/checagem.json" '"; ".join(d["motivos"])')" ;;
    esac
    ok "S35 ${caso}: repor refaz o bloco com os quatro" "4" "$("${REAL_PY}" -I "${MATRIZ_PY}" repor --matriz "${MAT}" --saida "${OUT}" --ordem-seed 7 --s0 80000 --passo-semente 100 --teto-h4 5 > /dev/null && awk 'NR > 1' "${OUT}/reposicoes/reposicoes.tsv" | wc -l | tr -d ' ')"
done
fi

# ============================================================================= S36
if quer S36; then
echo "== S36: DT-027/P-65: F2 no bloco fatorial: t_fusao_ns pela trilha de observaveis, conferido pela ISPN000093, e o instante da checagem a parte =="
novo_caso s36
parametros exec_teto_s=900 fusao_teto_s=20
caches_fat; compose_fat
matriz_fat "ASYNC-F2:teste:1"
# a fusao 20 s depois do end na trilha e no log (dentro da carga de 60 s virtuais do caso; na VM, ~44 s)
echo 20 > "${ST}/obs-fusao-s"; echo 20 > "${ST}/ispn-fusao-s"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S36 exit 0" "0" "${RC}"
for b in PO PL AO AL; do
    D="$(ls -d "${OUT}"/exec-*-ASYNC-F2-"${b}")"
    ok "S36 ${b} ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
    ok "S36 ${b} fusao do braco na checagem" "$([[ ${b} == A* ]] && echo a1 || echo pnn)" "$(json "${D}/checagem.json" 'd["fusao"]')"
    ok "S36 ${b} vista de fusao (ISPN000093) 20 s depois do end" "20.0" "$(json "${D}/execucao.json" 'd["fusao_vista"]["desde_end_s"]')"
    ok "S36 ${b} os tres nos com a linha" "3" "$(json "${D}/execucao.json" 'sum(1 for v in d["fusao_vista"]["por_no"].values() if v["primeira_apos_end_ms"] is not None)')"
    ok "S36 ${b} fonte da vista" "ISPN000093" "$(json "${D}/execucao.json" 'd["fusao_vista"]["fonte"].split()[0]')"
    ok "S36 ${b} driver de log" "k8s-file" "$(json "${D}/execucao.json" 'd["fusao_vista"]["log_driver"]')"
    verdade "S36 ${b} linhas ISPN000093 guardadas" test "$(grep -c ISPN000093 "${D}/fusao-ispn000093.txt")" -eq 3
    END_B="$(sed -n 's/.* event=end t_epoch_ns=\([0-9]*\).*/\1/p' "${D}/marcadores.txt" | head -1)"
    ok "S36 ${b} t_fusao_ns = primeira amostra da trilha com os tres em 3 depois do end (end + 20,1 s)" "$(( END_B / 1000000 + 20100 ))000000" "$(json "${D}/execucao.json" 'd.get("t_fusao_ns")')"
    ok "S36 ${b} fusao_trilha: 20,1 s depois do end" "20.1" "$(json "${D}/execucao.json" 'd["fusao_trilha"]["desde_end_s"]')"
    ok "S36 ${b} diferenca para a ISPN000093 (20,0 s): 0,1 s" "0.1" "$(json "${D}/execucao.json" 'd["fusao_trilha"]["dif_ispn000093_s"]')"
    ok "S36 ${b} t_vista_checagem_ns a parte (fusao-rep-001.json)" "$(json "${D}/fusao-rep-001.json" 'd["t_vista_ns"]')" "$(json "${D}/execucao.json" 'd.get("t_vista_checagem_ns")')"
    ok "S36 ${b} t_vista_checagem_ns inteiro" "True" "$(json "${D}/execucao.json" 'isinstance(d.get("t_vista_checagem_ns"), int)')"
done
ok "S36 manifesto-bracos.tsv com os quatro bracos" "5" "$(wc -l < "${OUT}/manifesto-bracos.tsv" | tr -d ' ')"
if [[ -n "${CS_TESTE_GUARDAR:-}" ]]; then rm -rf "${CS_TESTE_GUARDAR}/s36-saida"; cp -r "${OUT}" "${CS_TESTE_GUARDAR}/s36-saida"; fi
novo_caso s36b
parametros exec_teto_s=900 fusao_teto_s=20
caches_fat; compose_fat
matriz_fat "ASYNC-F2:descritiva:1"
: > "${ST}/sem-fusao-log"; echo journald > "${ST}/log-driver"; : > "${ST}/java-sem-fusao"; : > "${ST}/obs-sem-fusao"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
D="$(exec_dir 0)"
ok "S36b sem a linha de fusao no log: exit 0, ACEITA (so registro)" "0 ACEITA" "${RC} $(json "${D}/checagem.json" 'd["veredito"]')"
ok "S36b instante da fusao nulo" "None" "$(json "${D}/execucao.json" 'd["fusao_vista"]["primeira_apos_end_ms"]')"
contem "S36b motivo com o driver de log" "journald" "$(json "${D}/execucao.json" 'd["fusao_vista"]["motivo"]')"
ok "S36b sem fusao na trilha: t_fusao_ns ausente" "False" "$(json "${D}/execucao.json" '"t_fusao_ns" in d')"
contem "S36b fusao_trilha diz por que" "nenhuma amostra" "$(json "${D}/execucao.json" 'd["fusao_trilha"]["motivo"]')"
ok "S36b sem a ISPN000093, sem diferenca" "None" "$(json "${D}/execucao.json" 'd["fusao_trilha"]["dif_ispn000093_s"]')"
ok "S36b sem fusao na checagem do programa: t_vista_checagem_ns nulo" "None" "$(json "${D}/execucao.json" 'd["t_vista_checagem_ns"]')"
verdade "S36b varredura-rep-001.erro.txt do programa guardado na execucao" test -s "${D}/varredura-rep-001.erro.txt"
ok "S36b registro da checagem no execucao.json" "False" "$(json "${D}/execucao.json" 'd["fusao_checagem"]["fundiu"]')"
fi

# ============================================================================= S37
if quer S37; then
echo "== S37: DT-027: 3 falhas seguidas da politica da mesma variante -> a fase para (exit 6) depois do terceiro DESCARTADA-INFRA =="
novo_caso s37
parametros fusao_teto_s=20
caches_fat; compose_fat
matriz_fat "ASYNC-none:teste:3"
: > "${ST}/a1-post-falha"   # o braco a1 nunca fica (classe que nao carrega); o pnn fica
# em cada bloco, o primeiro braco a1 falha e os seguintes viram PULADA; os pnn antes dele rodam
CARGAS_ESP="$(awk -F'\t' 'NR > 1 {if (!($9 in vista)) {if ($14 == "a1") vista[$9] = 1; else n++}} END {print n + 0}' "${MAT}")"
I3="$(awk -F'\t' 'NR > 1 && $14 == "a1" && !($9 in vista) {vista[$9] = 1; k++; if (k == 3) {print $1; exit}}' "${MAT}")"
printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S37 exit 6 (parada de infraestrutura)" "6" "${RC}"
contem "S37 motivo: 3 falhas seguidas da politica de fusao" "3 falhas seguidas da politica de fusao (fusao=a1)" "$(tail -1 "${OUT}/nucleo/orquestrador.log")"
ok "S37 a terceira falha do a1 (i=${I3}) gravada DESCARTADA-INFRA" "DESCARTADA-INFRA" "$(json "$(exec_dir "${I3}")/checagem.json" 'd["veredito"]')"
ok "S37 nenhuma execucao depois da terceira falha" "0" "$(ls -d "${OUT}"/exec-* | awk -F'exec-' '{split($2, a, "-"); if (a[1] + 0 > '"${I3}"') n++} END {print n + 0}')"
ok "S37 so os bracos pnn antes do primeiro a1 de cada bloco rodaram carga" "${CARGAS_ESP}" "$(cargas)"
ok "S37 tres DESCARTADA-INFRA por fusao" "3" "$(cat "${OUT}"/exec-*/checagem.json | grep -c 'infra: fusao')"
fi

# ============================================================================= S-P1IC
if quer SP1IC; then
echo "== S-P1IC: AC-7 no P1: acaoP1 explicito no braco B, meta 1.3 com acao_p1, AC-7 ativo no fim e aviso =="
novo_caso sp1ic
matriz_aval "ASYNC-none:descritiva:1"
"${REAL_PY}" -I -c "import json,sys; p=sys.argv[1]; o=json.load(open(p)); del o['politica']['acaoP1']; del o['politica']['origem']['acaoP1']; open(p,'w').write(json.dumps(o))" "${CTRL}"
CTRL_SHA="$(sha256sum "${CTRL}" | cut -d' ' -f1)"
printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo
ok "S-P1IC braco B sem acaoP1 explicito -> exit 4 no pre-voo" "4" "${RC}"
contem "S-P1IC motivo acaoP1" "acaoP1" "${SAIDA_TXT}"
ok "S-P1IC sem compose nem carga" "0" "$(( $(conta 'podman-compose|') + $(cargas) ))"
novo_caso sp1icb
matriz_aval "ASYNC-none:descritiva:1"
echo AC-5 > "${ST}/meta-acao-p1"
printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo
ok "S-P1IC meta com acao_p1 AC-5 -> exit 6" "6" "${RC}"
contem "S-P1IC motivo acao_p1" "acao_p1" "$(tail -1 "${OUT}/nucleo/orquestrador.log")"
novo_caso sp1icc
matriz_aval "ASYNC-F2:teste:1"
echo "127.0.0.1:11224" > "${ST}/ac7-alvo"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo
ok "S-P1IC AC-7 desfeito: exit 0" "0" "${RC}"
DB="$(ls -d "${OUT}"/exec-*-ASYNC-F2-B)"
ok "S-P1IC B ACEITA" "ACEITA" "$(json "${DB}/checagem.json" 'd["veredito"]')"
ok "S-P1IC sem religamento com o AC-7" "None" "$(json "${DB}/execucao.json" 'd["religamento"]')"
contem "S-P1IC trilha do AC-7" $'trilha_ac7\t127.0.0.1:11224' "$(cat "${DB}/trilha-ac5.txt")"
contem "S-P1IC AC-7 desfeito" $'ac7_ativa_no_fim\tnao' "$(cat "${DB}/trilha-ac5.txt")"
novo_caso sp1icd
matriz_aval "ASYNC-F2:teste:1"
echo "127.0.0.1:11224" > "${ST}/ac7-alvo"
: > "${ST}/ac7-sem-reversao"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo
DB="$(ls -d "${OUT}"/exec-*-ASYNC-F2-B)"
# aviso, nao descarte: a analise tira Delta_conv e divergencia (descartar tiraria do braco ativo as falhas do controlador)
ok "S-P1IC AC-7 ativo no fim -> B ACEITA com aviso" "ACEITA" "$(json "${DB}/checagem.json" 'd["veredito"]')"
contem "S-P1IC aviso AC-7 ativo" "AC-7 ativo no fim" "$(json "${DB}/checagem.json" 'd["avisos"]')"
contem "S-P1IC aviso com o alvo" "trilha_ac7=127.0.0.1:11224" "$(json "${DB}/checagem.json" 'd["avisos"]')"
fi

# ============================================================================= S-P64
if quer SP64; then
echo "== S-P64: log das pilhas reduzido na origem pela REST (ajusta-log.sh) nos tres nos, depois dos caches, conferido na camada 3 e reposto no no do F1 =="
dry64() {  # o dry() do S1 so existe quando o S1 roda
    PATH="${PATH_TESTE}" bash "${ORQ}" --dry-run --matriz "${MAT}" --matriz-sha256 "${MAT_SHA}" --fase "$1"         --parametros "${PARAMS}" --parametros-sha256 "${PARAMS_SHA}" --controlador "${CTRL}" --controlador-sha256 "${CTRL_SHA}"         "${REFS[@]}" --saida "${OUT}" 2>&1
}
novo_caso sp64
matriz_calib "ASYNC-F1:calibracao:1"
OUTD="$(dry64 calibracao)"; RC=$?
ok "S-P64 dry-run exit 0" "0" "${RC}"
contem "S-P64 dry-run mostra as categorias" "DRY-RUN loggers: org.infinispan.server.hotrod.BaseRequestProcessor=FATAL org.infinispan.interceptors.impl.InvocationContextInterceptor=FATAL" "${OUTD}"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S-P64 exit 0" "0" "${RC}"
D="$(exec_dir 0)"
ok "S-P64 ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
ok "S-P64 loggers.tsv: dois PUT 204 por no" "6" "$(awk -F'\t' '$3 == "PUT" && $5 == 204' "${D}/loggers.tsv" | wc -l | tr -d ' ')"
ok "S-P64 loggers.tsv: leitura de volta nos tres nos" "3" "$(awk -F'\t' '$3 == "GET" && $5 == 200' "${D}/loggers.tsv" | wc -l | tr -d ' ')"
L_CACHE="$(linha_de 'rest/v2/caches/canario-async')"; L_LOG="$(linha_de 'rest/v2/logging/loggers/')"
verdade "S-P64 os niveis depois dos seis caches" test "${L_LOG:-0}" -gt "${L_CACHE:-0}"
ok "S-P64 camada 3 antes sem divergencia" "None" "$(json "${D}/execucao.json" 'd["camada3_pre"]["divergencias"]')"
ok "S-P64 no do F1 recebe os niveis de novo depois da volta (2 + 2 PUT no isn2)" "4" "$(grep -c 'curl|PUT|http://127.0.0.1:11223/rest/v2/logging/loggers/' "${ST}/chamadas.log")"
ok "S-P64 reposicao registrada" "2" "$(awk -F'\t' '$3 == "PUT" && $5 == 204' "${D}/loggers-volta-f1.tsv" | wc -l | tr -d ' ')"
ok "S-P64 camada 3 depois sem divergencia (o isn2 religado tem os niveis)" "None" "$(json "${D}/execucao.json" 'd["camada3_pos"]["divergencias"]')"
contem "S-P64 bundle com o ajusta-log.sh e o arquivo das categorias" "loggers-avaliacao.tsv" "$(cat "${OUT}/calibracao/bundle.sha256")"
novo_caso sp64b
matriz_calib "ASYNC-none:calibracao:1"
: > "${ST}/logger-put-falha"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S-P64 PUT recusado -> exit 6 antes da carga" "6" "${RC}"
contem "S-P64 motivo ajusta-log.sh" "ajusta-log.sh saiu com 3" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
ok "S-P64 sem carga" "0" "$(cargas)"
novo_caso sp64c
matriz_calib "ASYNC-none:calibracao:1"
: > "${ST}/logger-diverge-isn3"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S-P64 leitura de volta divergente -> exit 6" "6" "${RC}"
contem "S-P64 motivo com o no" "http://127.0.0.1:11224" "$(tail -1 "${OUT}/calibracao/orquestrador.log")"
novo_caso sp64d
matriz_calib "ASYNC-none:calibracao:1"
printf 'org.x.Y\tSILENT\to\n' > "${CASO}/loggers-ruim.tsv"
OUTD="$(CS_LOGGERS_ARQ="${CASO}/loggers-ruim.tsv" dry64 calibracao)"; RC=$?
ok "S-P64 arquivo de categorias invalido -> exit 4 no dry-run" "4" "${RC}"
contem "S-P64 motivo do arquivo" "arquivo de loggers recusado" "${OUTD}"
fi

# ============================================================================= S38
if quer S38; then
echo "== S38: escala: --dry-run com N = 2 e N = 10, bracos PD/PO/PL, --blocos, injetores com --nodes e a N = 3 igual a oficial =="
novo_caso s38
parametros f3 fusao_teto_s=20 nos=2 f2_no=isn2 f4_no=isn2 usuarios=40
caches_fat; compose_fat
matriz_esc "ASYNC-none:descritiva:2:PD+PO+PL,ASYNC-F2:teste:2:PD+PL"
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}" --blocos 0-0
ok "S38 N=2 dry-run exit 0" "0" "${RC}"
contem "S38 contagem da leva 0 (3 + 2)" "CONTAGEM execucoes=5 nos=2 blocos=0 (--blocos 0-0) por_braco: PD=2 PO=1 PL=2" "${OUTD}"
ok "S38 so o bloco 0 no plano" "5 0" "$(grep -c '^PLANO i=.* bloco=0 ' <<< "${OUTD}") $(grep -c '^PLANO i=.* bloco=1 ' <<< "${OUTD}")"
PD_L="$(grep -A1 '^PLANO i=.* braco=PD ' <<< "${OUTD}" | sed -n 2p)"
contem "S38 PD: --controller off" "--controller off --controller-admin http://127.0.0.1:11222,http://127.0.0.1:11223 --hotrod-timeout-ms" "${PD_L}"
nao_contem "S38 PD: sem --controller-config" "--controller-config" "${PD_L}"
nao_contem "S38 PD: sem --controller-reference" "--controller-reference" "${PD_L}"
PO_L="$(grep -A1 '^PLANO i=.* braco=PO ' <<< "${OUTD}" | sed -n 2p)"
contem "S38 PO: shadow com config e referencia" "--controller shadow --controller-config ${CTRL} --controller-reference ${REF_A} --controller-admin" "${PO_L}"
PL_L="$(grep -A1 '^PLANO i=.* braco=PL ' <<< "${OUTD}" | head -2 | sed -n 2p)"
contem "S38 PL: active" "--controller active --controller-config ${CTRL}" "${PL_L}"
contem "S38 N=2: --servers com 2 nos" "--servers 127.0.0.1:11222,127.0.0.1:11223 --username" "${PL_L}"
contem "S38 usuarios vai ao programa como --s3-users" "--s3-users 40" "${PL_L}"
contem "S38 F2 com --nodes e --permitir-metade (1|1)" "inject-partition.sh --minority isn2 --duration 20 --marker --nodes isn1,isn2 --permitir-metade" "${OUTD}"
contem "S38 linha da escala no dry-run" "DRY-RUN escala: nos=2 (isn1 isn2)" "${OUTD}"
contem "S38 JAR da extensao nos 2 nos do compose gerado" "montado nos 2 nos (SHA-256 confere)" "${OUTD}"
contem "S38 PD explicado no dry-run" "DRY-RUN braco PD: --controller off" "${OUTD}"
verdade "S38 dry-run nao cria a saida" test ! -e "${OUT}/cluster"
I0="$(grep -o '^PLANO i=[0-9]*' <<< "${OUTD}" | cut -d= -f2 | sort -n | paste -sd, -)"
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}" --blocos 1-1
ok "S38 leva 1: exit 0 e 5 execucoes" "0 5" "${RC} $(grep -c '^PLANO i=.* bloco=1 ' <<< "${OUTD}")"
I1="$(grep -o '^PLANO i=[0-9]*' <<< "${OUTD}" | cut -d= -f2 | sort -n | paste -sd, -)"
ok "S38 as levas nao repetem execucoes (i)" "0,1,2,3,4 5,6,7,8,9" "${I0} ${I1}"
ok "S38 semente do bloco 1 = s0 + 100 (nos bracos e nas celulas)" "902100" "$(grep -o '^PLANO i=.* bloco=1 .* seed=[0-9]*' <<< "${OUTD}" | sed 's/.*seed=//' | sort -u | paste -sd, -)"
dry_fat reposicoes --sonda-replay --extensao-sha256 "${EXT_SHA}" --blocos 0-0
ok "S38 --blocos na fase reposicoes -> exit 2" "2" "${RC}"
parametros f3 fusao_teto_s=20 nos=2 usuarios=40
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S38 N=2 com f2_no=isn3 -> exit 4" "4" "${RC}"
contem "S38 motivo: isn1..isn2" "isn1..isn2" "${OUTD}"
parametros f3 fusao_teto_s=20 nos=2 f2_no=isn2 f4_no=isn2
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}" --servers 127.0.0.1:11222,127.0.0.1:11223,127.0.0.1:11224
ok "S38 N=2 com --servers de 3 itens -> exit 2" "2" "${RC}"
parametros f3 fusao_teto_s=20 nos=1
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S38 nos=1 -> exit 4" "4" "${RC}"
# N = 10
parametros f3 fusao_teto_s=20 nos=10
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}" --blocos 0-0
ok "S38 N=10 dry-run exit 0" "0" "${RC}"
contem "S38 N=10: --servers com 10 nos" "--servers 127.0.0.1:11222,127.0.0.1:11223,127.0.0.1:11224,127.0.0.1:11225,127.0.0.1:11226,127.0.0.1:11227,127.0.0.1:11228,127.0.0.1:11229,127.0.0.1:11230,127.0.0.1:11231 --username" "${OUTD}"
contem "S38 N=10: F2 com --nodes e sem --permitir-metade" "--minority isn3 --duration 20 --marker --nodes isn1,isn2,isn3,isn4,isn5,isn6,isn7,isn8,isn9,isn10 a +10 s" "${OUTD}"
contem "S38 N=10: extensao nos 10 nos" "montado nos 10 nos" "${OUTD}"
# N = 3 da escala x avaliacao oficial (sem o campo nos), na mesma matriz: a linha do programa e a mesma
parametros f3 fusao_teto_s=20 s3_users=40
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
OFIC="${OUTD}"
parametros f3 fusao_teto_s=20 nos=3 usuarios=40
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S38 N=3 da escala e oficial: exit 0" "0 0" "$(grep -c '^Erro' <<< "${OFIC}") ${RC}"
ok "S38 N=3: seis linhas PO/PL comparadas" "6 6" "$(grep '^      timeout' <<< "${OFIC}" | grep -vc -- '--controller off') $(grep '^      timeout' <<< "${OUTD}" | grep -vc -- '--controller off')"
ok "S38 N=3: as linhas do programa iguais as da oficial (sem o campo nos)" "$(grep '^      timeout' <<< "${OFIC}" | grep -v -- '--controller off' | sha256sum)" "$(grep '^      timeout' <<< "${OUTD}" | grep -v -- '--controller off' | sha256sum)"
nao_contem "S38 oficial: sem a linha da escala" "DRY-RUN escala" "${OFIC}"
nao_contem "S38 oficial: injetores sem --nodes" "--nodes" "${OFIC}"
contem "S38 escala N=3: injetores com --nodes" "--nodes isn1,isn2,isn3" "${OUTD}"
ok "S38 dry-runs nao chamam java/podman/sudo/curl" "0" "$(grep -cE ' (java|podman|podman-compose|sudo|curl|systemd-run)([|]|$)' "${ST}/chamadas.log")"
fi

# ============================================================================= S39
if quer S39; then
echo "== S39: escala: N = 2, bloco F2 com PD e PL: compose gerado, 2 nos, --nodes e --permitir-metade, PD sem trilhas, coletor antes da carga =="
novo_caso s39
parametros f3 exec_teto_s=900 fusao_teto_s=20 nos=2 f2_no=isn2 f4_no=isn2
# rotulo da carga (campo de topo "carga" do JSON da campanha), para a analise
"${REAL_PY}" -I -c "import json,sys; p=sys.argv[1]; o=json.load(open(p)); o['carga']='L+'; open(p,'w').write(json.dumps(o))" "${PARAMS}"
PARAMS_SHA="$(sha256sum "${PARAMS}" | cut -d' ' -f1)"
caches_fat; compose_fat
matriz_esc "ASYNC-F2:teste:1:PD+PL"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S39 exit 0" "0" "${RC}"
COMP="${OUT}/cluster/podman-compose-escala-n2.yml"
verdade "S39 compose gerado em <saida>/cluster" test -s "${COMP}"
ok "S39 compose com isn1 e isn2" "isn1 isn2" "$(cat "${ST}/nos")"
contem "S39 podman-compose com o compose gerado" "podman-compose|-f|${COMP}|up|-d" "$(chamadas)"
nao_contem "S39 nenhuma chamada ao isn3" "127.0.0.1:11224" "$(chamadas)"
for b in PD PL; do
    D="$(ls -d "${OUT}"/exec-*-ASYNC-F2-"${b}")"
    ok "S39 ${b} ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
    ok "S39 ${b} nos=2 no execucao.json" "2" "$(json "${D}/execucao.json" 'd["nos"]')"
    ok "S39 ${b} rotulo da carga no execucao.json" "L+" "$(json "${D}/execucao.json" 'd["carga"]')"
    ok "S39 ${b} SHA-256 do compose no execucao.json" "$(sha256sum "${COMP}" | cut -d' ' -f1)" "$(json "${D}/execucao.json" 'd["compose"]["sha256"]')"
    ok "S39 ${b} coletor: primeira amostra antes da liberacao da carga" "True" "$(json "${D}/execucao.json" 'isinstance(d["coletor"]["primeira_amostra_ns"], int) and d["coletor"]["primeira_amostra_ns"] <= d["coletor"]["carga_liberada_ms"] * 10**6 and d["coletor"]["motivo"] is None')"
    ok "S39 ${b} fusao vista nos 2 nos (sem isn3 no por_no)" "isn1,isn2" "$(json "${D}/execucao.json" '",".join(sorted(d["fusao_vista"]["por_no"]))')"
    contem "S39 ${b} injetor F2 com --nodes e --permitir-metade" "inject-partition|--minority|isn2|--duration|20|--marker|${D}/marcadores.txt|--nodes|isn1,isn2|--permitir-metade" "$(chamadas)"
done
DPD="$(ls -d "${OUT}"/exec-*-ASYNC-F2-PD)"
ok "S39 PD: comando com --controller off" "True" "$(json "${DPD}/execucao.json" '"--controller" in d["comando"] and d["comando"][d["comando"].index("--controller") + 1] == "off"')"
ok "S39 PD: sem --controller-config nem --controller-reference" "False False" "$(json "${DPD}/execucao.json" 'str("--controller-config" in d["comando"]) + " " + str("--controller-reference" in d["comando"])')"
ok "S39 PD: trilha dispensada" "True" "$(json "${DPD}/execucao.json" 'd["trilha"]["dispensada"]')"
verdade "S39 PD: sem decisoes-rep-001.jsonl" test ! -e "${DPD}/decisoes-rep-001.jsonl"
contem "S39 PD: instante da fusao pela trilha dispensado" "braco PD" "$(json "${DPD}/execucao.json" 'd["fusao_trilha"]["motivo"]')"
ok "S39 PD: instante da checagem do programa (fusao-rep-001.json) registrado" "True" "$(json "${DPD}/execucao.json" 'isinstance(d.get("t_vista_checagem_ns"), int)')"
contem "S39 dead-man com --nodes e --permitir-metade" "--heal|--minority|isn2|--nodes|isn1,isn2|--permitir-metade" "$(chamadas)"
contem "S39 coletor com os 2 nos" "coletor|--saida" "$(chamadas)"
contem "S39 coletor com --containers dos 2 nos" "--containers|isn1 isn2|" "$(chamadas)"
ok "S39 manifesto-bracos.tsv: PD e PL do bloco 0" "0 ASYNC-F2 PD|0 ASYNC-F2 PL" "$(awk -F'\t' 'NR > 1 {print $1 " " $2 " " $3}' "${OUT}/manifesto-bracos.tsv" 2>/dev/null | sort | paste -sd'|')"
contem "S39 bundle com o gera_compose.py e o compose gerado" "gera_compose.py" "$(cat "${OUT}/nucleo/bundle.sha256")"
contem "S39 bundle com o compose gerado" "podman-compose-escala-n2.yml" "$(cat "${OUT}/nucleo/bundle.sha256")"
contem "S39 MANIFEST da fase cobre o compose gerado" "cluster/podman-compose-escala-n2.yml" "$(cat "${OUT}/nucleo/MANIFEST.sha256")"
contem "S39 ambiente.md com a escala" "escala: nos=2" "$(cat "${OUT}/nucleo/ambiente.md")"
# o compose da saida mudou: retomada recusada
echo "# mudado" >> "${COMP}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S39 compose da saida alterado -> exit 4" "4" "${RC}"
contem "S39 motivo: compose" "difere do compose gerado agora" "${SAIDA_TXT}"
fi

# ============================================================================= S40
if quer S40; then
echo "== S40: escala: conteiner isnK com K > N de outra campanha -> exit 4 antes do GO; levas de blocos na mesma saida =="
novo_caso s40
parametros f3 fusao_teto_s=20 nos=2 f2_no=isn2 f4_no=isn2
caches_fat; compose_fat
matriz_esc "ASYNC-none:descritiva:2:PD+PL"
printf 'isn1\nisn2\nisn3\nisn10\noutro\n' > "${ST}/podman-ps"
printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}" --blocos 0-0
ok "S40 sobra isn3 e isn10 com N=2 -> exit 4" "4" "${RC}"
contem "S40 motivo cita os conteineres" "isn3,isn10" "${SAIDA_TXT}"
ok "S40 nenhum compose" "0" "$(conta 'podman-compose|')"
printf 'isn1\nisn2\n' > "${ST}/podman-ps"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}" --blocos 0-0
ok "S40 leva 0: exit 0" "0" "${RC}"
ok "S40 leva 0: duas cargas (PD e PL do bloco 0)" "2" "$(cargas)"
printf 'go nucleo %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}" --blocos 1-1
ok "S40 leva 1 na mesma saida: exit 0 (mesmo bundle)" "0" "${RC}"
ok "S40 leva 1: mais duas cargas, nenhuma repetida" "4" "$(cargas)"
ok "S40 quatro execucoes ACEITA, i de 0 a 3" "0:ACEITA 1:ACEITA 2:ACEITA 3:ACEITA" "$(for i in 0 1 2 3; do printf '%s:%s ' "${i}" "$(json "$(exec_dir "${i}")/checagem.json" 'd["veredito"]')"; done | sed 's/ $//')"
ok "S40 sementes por bloco: 902000 e 902100" "902000,902100" "$(cat "${OUT}"/exec-*/execucao.json | grep -o '"seed": [0-9]*' | cut -d' ' -f2 | sort -u | paste -sd, -)"
ok "S40 manifesto com os dois blocos" "4" "$(awk 'NR > 1' "${OUT}/manifesto-bracos.tsv" | wc -l | tr -d ' ')"
fi

# ============================================================================= S41
if quer S41; then
echo "== S41: coletor antes da carga (todas as campanhas): a carga sai do portao depois da primeira amostra; sem amostra, aviso e a carga segue =="
novo_caso s41
matriz_calib "ASYNC-none:calibracao:1"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
ok "S41 exit 0" "0" "${RC}"
D="$(exec_dir 0)"
ok "S41 ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
T_AM="$(json "${D}/execucao.json" 'd["coletor"]["primeira_amostra_ns"] // 10**6')"
T_JAVA="$(grep -F ' java|-jar|' "${ST}/chamadas.log" | grep -vF -- '--dry-run' | head -1 | cut -d' ' -f1)"
verdade "S41 o programa comeca depois da primeira amostra (${T_AM} <= ${T_JAVA})" test "${T_AM}" -le "${T_JAVA}"
L_COL="$(linha_de 'coletor|--saida')"; L_JAVA="$(grep -nF ' java|-jar|' "${ST}/chamadas.log" | grep -vF -- '--dry-run' | head -1 | cut -d: -f1)"
verdade "S41 coletor lancado antes do programa" test "${L_COL}" -lt "${L_JAVA}"
contem "S41 coletor com a JVM (PID do portao)" "--pid|workload=4242" "$(chamadas)"
ok "S41 comando do execucao.json sem o portao (a linha de antes)" "timeout -k" "$(json "${D}/execucao.json" '" ".join(d["comando"][:2])')"
nao_contem "S41 comando do execucao.json sem bash -c" "bash" "$(json "${D}/execucao.json" '" ".join(d["comando"][:5])')"
nao_contem "S41 avaliacao oficial: sem nos no execucao.json" "True" "$(json "${D}/execucao.json" '"nos" in d')"
nao_contem "S41 avaliacao oficial: sem rotulo da carga no execucao.json" "True" "$(json "${D}/execucao.json" '"carga" in d')"
novo_caso s41b
matriz_calib "ASYNC-none:calibracao:1"
: > "${ST}/coletor-sem-amostra"
printf 'go calibracao %s\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar calibracao
D="$(exec_dir 0)"
ok "S41b sem a primeira amostra: exit 0 e ACEITA" "0 ACEITA" "${RC} $(json "${D}/checagem.json" 'd["veredito"]')"
contem "S41b aviso do coletor" "coletor: sem primeira amostra em 20 s" "$(json "${D}/checagem.json" 'd["avisos"]')"
ok "S41b primeira_amostra_ns nulo" "None" "$(json "${D}/execucao.json" 'd["coletor"]["primeira_amostra_ns"]')"
ok "S41b a carga rodou" "1" "$(cargas)"
fi

# ============================================================================= S42
if quer S42; then
echo "== S42: regravacao do logout: --dry-run com N = 3 e N = 10, bracos AD/AL/AR, regravacao so no AR, sonda nos tres, pre-voo da A1 com N nos =="
novo_caso s42
parametros f3 fusao_teto_s=20 nos=3 usuarios=40 regravar_logout_ms=15000 sonda_persistencia_ms=1000
caches_fat; compose_fat
matriz_esc "ASYNC-F2:teste:2:AD+AL+AR"
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S42 N=3 dry-run exit 0" "0" "${RC}"
contem "S42 contagem" "CONTAGEM execucoes=6 nos=3 blocos=0,1 por_braco: AD=2 AL=2 AR=2 por_celula: ASYNC-F2=6" "${OUTD}"
AR_L="$(grep -A1 '^PLANO i=.* braco=AR ' <<< "${OUTD}" | sed -n 2p)"
AL_L="$(grep -A1 '^PLANO i=.* braco=AL ' <<< "${OUTD}" | sed -n 2p)"
AD_L="$(grep -A1 '^PLANO i=.* braco=AD ' <<< "${OUTD}" | sed -n 2p)"
contem "S42 AR: active com a regravacao logo depois do --controller-admin" "--controller active --controller-config ${CTRL} --controller-reference ${REF_A} --controller-admin http://127.0.0.1:11222,http://127.0.0.1:11223,http://127.0.0.1:11224 --controller-regravar-logout 15000 --hotrod-timeout-ms" "${AR_L}"
contem "S42 AL: active sem a regravacao" "--controller active --controller-config ${CTRL} --controller-reference ${REF_A} --controller-admin http://127.0.0.1:11222,http://127.0.0.1:11223,http://127.0.0.1:11224 --hotrod-timeout-ms" "${AL_L}"
nao_contem "S42 AL: sem --controller-regravar-logout" "--controller-regravar-logout" "${AL_L}"
contem "S42 AD: --controller off" "--controller off --controller-admin http://127.0.0.1:11222,http://127.0.0.1:11223,http://127.0.0.1:11224 --hotrod-timeout-ms" "${AD_L}"
nao_contem "S42 AD: sem --controller-regravar-logout" "--controller-regravar-logout" "${AD_L}"
nao_contem "S42 AD: sem --controller-config" "--controller-config" "${AD_L}"
for L in "${AR_L}" "${AL_L}" "${AD_L}"; do
    ok "S42 sonda de persistencia no fim da linha" "--sweep-merge-timeout-sec 20 --sonda-persistencia-ms 1000" "$(grep -o -- '--sweep-merge-timeout-sec .*$' <<< "${L}")"
done
ok "S42 PLANO do AR marca a regravacao (e so ele)" "2 2" "$(grep -c '^PLANO i=.* braco=AR .* regravacao=15000ms ' <<< "${OUTD}") $(grep -c '^PLANO i=.* regravacao=' <<< "${OUTD}")"
ok "S42 fusao=a1 nos seis" "6" "$(grep -c '^PLANO i=.* fusao=a1 ' <<< "${OUTD}")"
contem "S42 AD explicado no dry-run" "DRY-RUN braco AD: --controller off" "${OUTD}"
nao_contem "S42 sem PD no dry-run" "DRY-RUN braco PD" "${OUTD}"
contem "S42 regravacao no dry-run" "DRY-RUN regravacao do logout: braco AR com --controller-regravar-logout 15000" "${OUTD}"
contem "S42 sonda no dry-run" "--sonda-persistencia-ms 1000 em todos os bracos" "${OUTD}"
contem "S42 politica a1 conferida" "DRY-RUN fusao: a1=sessions-async-a1.json br.unipampa.tcc.servidor.PoliticaFusaoSessoes" "${OUTD}"
contem "S42 JAR da extensao nos 3 nos" "montado nos 3 nos (SHA-256 confere)" "${OUTD}"
# N = 10: a mesma conferencia da A1 com 10 nos
parametros f3 fusao_teto_s=20 nos=10 regravar_logout_ms=15000 sonda_persistencia_ms=1000
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S42 N=10 dry-run exit 0" "0" "${RC}"
contem "S42 N=10: JAR da extensao nos 10 nos" "montado nos 10 nos (SHA-256 confere)" "${OUTD}"
contem "S42 N=10: AR com os 10 nos no --controller-admin" "--controller-admin http://127.0.0.1:11222,http://127.0.0.1:11223,http://127.0.0.1:11224,http://127.0.0.1:11225,http://127.0.0.1:11226,http://127.0.0.1:11227,http://127.0.0.1:11228,http://127.0.0.1:11229,http://127.0.0.1:11230,http://127.0.0.1:11231 --controller-regravar-logout 15000" "${OUTD}"
# recusas do pre-voo (tambem no --dry-run)
parametros f3 fusao_teto_s=20 nos=3 sonda_persistencia_ms=1000
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S42 AR sem regravar_logout_ms -> exit 4" "4" "${RC}"
contem "S42 motivo: regravar_logout_ms" "nao traz regravar_logout_ms" "${OUTD}"
parametros f3 fusao_teto_s=20 nos=4 regravar_logout_ms=15000 sonda_persistencia_ms=1000
compose_fat sem-jar
dry_fat nucleo --sonda-replay
ok "S42 a1 sem o JAR da extensao no compose -> exit 4" "4" "${RC}"
contem "S42 motivo: os N nos" "nao monta o JAR da extensao em /opt/infinispan/server/lib/tcc-extensao-servidor.jar nos 4 nos" "${OUTD}"
compose_fat; caches_fat sem-a1
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S42 a1 sem sessions-async-a1.json -> exit 4" "4" "${RC}"
caches_fat
parametros f3 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S42 a1 sem fusao_teto_s -> exit 4" "4" "${RC}"
# escala sem os campos novos: nenhuma opcao nova na linha
parametros f3 fusao_teto_s=20 nos=3
matriz_esc "ASYNC-F2:teste:1:PD+PL"
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S42 escala sem os campos novos: exit 0" "0" "${RC}"
nao_contem "S42 escala: sem --sonda-persistencia-ms" "--sonda-persistencia-ms" "${OUTD}"
nao_contem "S42 escala: sem --controller-regravar-logout" "--controller-regravar-logout" "${OUTD}"
nao_contem "S42 escala: sem a linha da regravacao" "DRY-RUN regravacao" "${OUTD}"
ok "S42 dry-runs nao chamam java/podman/sudo/curl" "0" "$(grep -cE ' (java|podman|podman-compose|sudo|curl|systemd-run)([|]|$)' "${ST}/chamadas.log")"
fi

# ============================================================================= S43
if quer S43; then
echo "== S43: regravacao do logout: bloco F2 com AD, AL e AR (a1, N = 3): opcoes do braco, meta.regravacao, arquivos novos, execucao.json, manifesto =="
novo_caso s43
parametros f3 exec_teto_s=900 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000
caches_fat; compose_fat
matriz_esc "ASYNC-F2:teste:1:AD+AL+AR"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S43 exit 0" "0" "${RC}"
for b in AD AL AR; do
    D="$(ls -d "${OUT}"/exec-*-ASYNC-F2-"${b}")"
    ok "S43 ${b} ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
    ok "S43 ${b} fusao a1 com A1-POLITICA nos 3 nos" "a1 True" "$(json "${D}/execucao.json" 'd["fusao"] + " " + str(len(d["fusao_config"]["a1_politica_carregada"]) == 3 and all(x >= 1 for x in d["fusao_config"]["a1_politica_carregada"]))')"
    ok "S43 ${b} sonda no comando e no execucao.json" "True 1000" "$(json "${D}/execucao.json" 'str(d["comando"][-2:] == ["--sonda-persistencia-ms", "1000"]) + " " + str(d["sonda_persistencia_ms"])')"
    verdade "S43 ${b} persistencia-rep-001.csv" test -s "${D}/persistencia-rep-001.csv"
    contem "S43 ${b} MANIFEST com o persistencia-rep-001.csv" "persistencia-rep-001.csv" "$(cat "${D}/MANIFEST.sha256")"
done
DAR="$(ls -d "${OUT}"/exec-*-ASYNC-F2-AR)"; DAL="$(ls -d "${OUT}"/exec-*-ASYNC-F2-AL)"; DAD="$(ls -d "${OUT}"/exec-*-ASYNC-F2-AD)"
ok "S43 AR: --controller-regravar-logout 15000 no comando" "15000" "$(json "${DAR}/execucao.json" 'd["comando"][d["comando"].index("--controller-regravar-logout") + 1]')"
# o regravacao_meta so sai do conferidor com --regravacao: a meta do AR foi conferida com o prazo
ok "S43 AR: regravar_logout_ms e regravacao_meta" "15000 {'habilitada': True, 'retroativa_ms': 15000, 'periodo_ms': 1000}" "$(json "${DAR}/execucao.json" 'str(d["regravar_logout_ms"]) + " " + str(d["regravacao_meta"])')"
verdade "S43 AR: regravacoes-rep-001.csv" test -s "${DAR}/regravacoes-rep-001.csv"
ok "S43 AR: trilha 1.5 com a regravacao no fim, completa" "decisoes-controlador/1.5 False" "$(head -1 "${DAR}/decisoes-rep-001.jsonl" | "${REAL_PY}" -c 'import json,sys; print(json.loads(sys.stdin.readline())["esquema"])') $(json "${DAR}/execucao.json" 'd["trilha_incompleta"]')"
ok "S43 AL: trilha 1.3/1.4 (sem a 1.5) e sem o regravacoes-rep-001.csv" "decisoes-controlador/1.3 False" "$(head -1 "${DAL}/decisoes-rep-001.jsonl" | "${REAL_PY}" -c 'import json,sys; print(json.loads(sys.stdin.readline())["esquema"])') $([[ -e "${DAL}/regravacoes-rep-001.csv" ]] && echo True || echo False)"
ok "S43 AL: sem a opcao, regravar_logout_ms e regravacao_meta nulos" "False None None" "$(json "${DAL}/execucao.json" 'str("--controller-regravar-logout" in d["comando"]) + " " + str(d["regravar_logout_ms"]) + " " + str(d["regravacao_meta"])')"
ok "S43 AD: off, sem a opcao, sem meta" "off False None None" "$(json "${DAD}/execucao.json" 'd["controller"] + " " + str("--controller-regravar-logout" in d["comando"]) + " " + str(d["regravar_logout_ms"]) + " " + str(d["regravacao_meta"])')"
contem "S43 AD: trilha dispensada com o nome do braco" "braco AD (controlador desligado)" "$(json "${DAD}/execucao.json" 'd["trilha"]["motivo"]')"
verdade "S43 pre-voo 4: --dry-run do programa na linha do AR" test -s "${OUT}/nucleo/dry-run-active-AR-async.txt"
contem "S43 pre-voo 4: a linha do AR com a regravacao" "--controller-regravar-logout|15000" "$(grep -F -- '--dry-run' "${ST}/chamadas.log")"
ok "S43 manifesto-bracos.tsv: AD, AL e AR do bloco 0" "0 ASYNC-F2 AD|0 ASYNC-F2 AL|0 ASYNC-F2 AR" "$(awk -F'\t' 'NR > 1 {print $1 " " $2 " " $3}' "${OUT}/manifesto-bracos.tsv" 2>/dev/null | sort | paste -sd'|')"
contem "S43 ambiente.md com a regravacao" "regravacao do logout: braco AR com --controller-regravar-logout 15000" "$(cat "${OUT}/nucleo/ambiente.md")"
# sem o regravacoes-rep-001.csv no AR: RECUSADA (o bloco e refeito pelo repor)
novo_caso s43b
parametros f3 exec_teto_s=900 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000
caches_fat; compose_fat
matriz_esc "ASYNC-F2:teste:1:AD+AR"
: > "${ST}/java-sem-regravacoes"; : > "${ST}/java-sem-persistencia"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S43b exit 0 (recusa nao para a fase)" "0" "${RC}"
D0="$(exec_dir 0)"
ok "S43b a primeira execucao RECUSADA" "RECUSADA" "$(json "${D0}/checagem.json" 'd["veredito"]')"
contem "S43b motivo: sem persistencia-rep-001.csv" "sem persistencia-rep-001.csv (sonda de persistencia ligada" "$(json "${D0}/checagem.json" 'd["motivos"]')"
if [[ "${D0}" == *-AR ]]; then
    contem "S43b AR: sem regravacoes-rep-001.csv" "sem regravacoes-rep-001.csv (braco AR" "$(json "${D0}/checagem.json" 'd["motivos"]')"
else
    nao_contem "S43b AD: sem cobrar o regravacoes-rep-001.csv" "regravacoes" "$(json "${D0}/checagem.json" 'd["motivos"]')"
fi
ok "S43b a outra do bloco PULADA" "PULADA" "$(json "$(exec_dir 1)/checagem.json" 'd["veredito"]')"
# a meta do AR com a regravacao desligada: o JAR nao aplicou a opcao; a fase para com 6 (como o braco B que nao atua)
novo_caso s43c
parametros f3 exec_teto_s=900 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000
caches_fat; compose_fat
matriz_esc "ASYNC-F2:teste:1:AL+AR+AD"
echo '{"habilitada":false,"retroativa_ms":15000,"periodo_ms":1000}' > "${ST}/meta-regravacao"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S43c meta do AR sem a regravacao -> exit 6" "6" "${RC}"
contem "S43c motivo: regravacao desligada no braco AR" "desligada no braco AR" "$(tail -1 "${OUT}/nucleo/orquestrador.log")"
fi

# ============================================================================= S44
if quer S44; then
echo "== S44: detector ajustado + regravacao enxuta: --dry-run com AD, AF, AL e AE; compose do AF; recusas =="
novo_caso s44
parametros f3 fusao_teto_s=20 nos=3 usuarios=40 regravar_logout_ms=15000 sonda_persistencia_ms=1000 fd_all3_timeout_ms=10000 fd_all3_interval_ms=2000
caches_fat; compose_fat
matriz_esc "ASYNC-F2:teste:1:AD+AF+AL+AE"
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S44 dry-run exit 0" "0" "${RC}"
contem "S44 contagem" "CONTAGEM execucoes=4 nos=3 blocos=0 por_braco: AD=1 AL=1 AF=1 AE=1 por_celula: ASYNC-F2=4" "${OUTD}"
AE_L="$(grep -A1 '^PLANO i=.* braco=AE ' <<< "${OUTD}" | sed -n 2p)"
AF_L="$(grep -A1 '^PLANO i=.* braco=AF ' <<< "${OUTD}" | sed -n 2p)"
AL_L="$(grep -A1 '^PLANO i=.* braco=AL ' <<< "${OUTD}" | sed -n 2p)"
AD_L="$(grep -A1 '^PLANO i=.* braco=AD ' <<< "${OUTD}" | sed -n 2p)"
contem "S44 AE: active com a regravacao enxuta logo depois do --controller-admin" "--controller-admin http://127.0.0.1:11222,http://127.0.0.1:11223,http://127.0.0.1:11224 --controller-regravar-logout 15000 --controller-regravar-modo enxuta --hotrod-timeout-ms" "${AE_L}"
contem "S44 AF: --controller off, linha igual a do AD" "--controller off --controller-admin http://127.0.0.1:11222,http://127.0.0.1:11223,http://127.0.0.1:11224 --hotrod-timeout-ms" "${AF_L}"
ok "S44 AF e AD com a mesma linha do programa" "$(sed 's/exec-0*[0-9]*-ASYNC-F2-AD/X/g' <<< "${AD_L}")" "$(sed 's/exec-0*[0-9]*-ASYNC-F2-AF/X/g' <<< "${AF_L}")"
nao_contem "S44 AL sem a regravacao" "--controller-regravar" "${AL_L}"
ok "S44 PLANO: AE com modo=enxuta, AF com o detector" "1 1" "$(grep -c '^PLANO i=.* braco=AE .* regravacao=15000ms modo=enxuta ' <<< "${OUTD}") $(grep -c '^PLANO i=.* braco=AF .* detector=FD_ALL3:10000/2000ms ' <<< "${OUTD}")"
contem "S44 AF explicado no dry-run" "DRY-RUN braco AF: --controller off e os nos com -Djgroups.fd_all3.timeout=10000 -Djgroups.fd_all3.interval=2000 na partida" "${OUTD}"
contem "S44 regravacao enxuta no dry-run" "braco AE com --controller-regravar-logout 15000 --controller-regravar-modo enxuta" "${OUTD}"
contem "S44 campanha nova no dry-run" "DRY-RUN campanha nova:" "${OUTD}"
# recusas
parametros f3 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S44 AF sem fd_all3_* -> exit 4" "4" "${RC}"
contem "S44 motivo: fd_all3" "nao traz fd_all3_timeout_ms e fd_all3_interval_ms" "${OUTD}"
parametros f3 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000 fd_all3_timeout_ms=10000
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S44 so um dos fd_all3_* -> exit 4" "4" "${RC}"
contem "S44 motivo: os dois juntos" "vao juntos" "${OUTD}"
parametros f3 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000 fd_all3_timeout_ms=2000 fd_all3_interval_ms=2000
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S44 interval >= timeout -> exit 4" "4" "${RC}"
parametros f3 fusao_teto_s=20 nos=3 sonda_persistencia_ms=1000 fd_all3_timeout_ms=10000 fd_all3_interval_ms=2000
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S44 AE sem regravar_logout_ms -> exit 4" "4" "${RC}"
contem "S44 motivo: regravar_logout_ms do AE" "a fila tem o braco AE e o --parametros nao traz regravar_logout_ms" "${OUTD}"
parametros f3 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000 fd_all3_timeout_ms=10000 fd_all3_interval_ms=2000
matriz_esc "ASYNC-F2:teste:1:AD+AL+AR"
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S44 fd_all3_* sem o AF na matriz -> exit 4" "4" "${RC}"
contem "S44 motivo: sem o AF" "sem o braco AF na matriz" "${OUTD}"
# a matriz AD, AL, AR sem os campos fd_all3_*: nada da campanha nova
parametros f3 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000
dry_fat nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S44 AD/AL/AR de antes: exit 0" "0" "${RC}"
nao_contem "S44 AD/AL/AR: sem a campanha nova" "campanha nova" "${OUTD}"
nao_contem "S44 AD/AL/AR: sem o modo" "--controller-regravar-modo" "${OUTD}"
ok "S44 dry-runs nao chamam java/podman/sudo/curl" "0" "$(grep -cE ' (java|podman|podman-compose|sudo|curl|systemd-run)([|]|$)' "${ST}/chamadas.log")"
fi

# ============================================================================= S45
if quer S45; then
echo "== S45: detector ajustado + regravacao enxuta: bloco F2 com AD, AF, AL e AE (a1, N = 3): compose do AF, jcmd, meta, execucao.json, manifesto =="
novo_caso s45
parametros f3 exec_teto_s=900 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000 fd_all3_timeout_ms=10000 fd_all3_interval_ms=2000
caches_fat; compose_fat
matriz_esc "ASYNC-F2:teste:1:AD+AF+AL+AE"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S45 exit 0" "0" "${RC}"
COMP="${OUT}/cluster/podman-compose-escala-n3.yml"; COMP_FD="${OUT}/cluster/podman-compose-escala-n3-fd.yml"
verdade "S45 compose do AF instalado" test -s "${COMP_FD}"
ok "S45 compose do AF com as -D no fim do command dos 3 nos" "3" "$(grep -cF '"-Djgroups.tcpping.initial_hosts=isn1[7800],isn2[7800],isn3[7800]", "-Djgroups.fd_all3.timeout=10000", "-Djgroups.fd_all3.interval=2000"]' "${COMP_FD}")"
ok "S45 compose de sempre sem fd_all3" "0" "$(grep -c 'fd_all3' "${COMP}")"
for b in AD AF AL AE; do
    D="$(ls -d "${OUT}"/exec-*-ASYNC-F2-"${b}")"
    ok "S45 ${b} ACEITA" "ACEITA" "$(json "${D}/checagem.json" 'd["veredito"]')"
    ok "S45 ${b} vista_particao registrada (sem ISPN000094 no duble)" "True" "$(json "${D}/execucao.json" 'str(d["vista_particao"]["motivo"].startswith("nenhuma vista"))')"
    verdade "S45 ${b} vistas-ispn000094.txt" test -f "${D}/vistas-ispn000094.txt"
done
DAF="$(ls -d "${OUT}"/exec-*-ASYNC-F2-AF)"; DAD="$(ls -d "${OUT}"/exec-*-ASYNC-F2-AD)"
DAE="$(ls -d "${OUT}"/exec-*-ASYNC-F2-AE)"; DAL="$(ls -d "${OUT}"/exec-*-ASYNC-F2-AL)"
ok "S45 AF: compose do braco e jcmd com 10000/2000 nos 3 nos" "${COMP_FD} True 10000 2000" "$(json "${DAF}/execucao.json" 'd["compose"]["arquivo"] + " " + str(d["jgroups_fd_all3"]["ok"]) + " " + " ".join(sorted({v["timeout"] for v in d["jgroups_fd_all3"]["lido_jvm"].values()} | {v["interval"] for v in d["jgroups_fd_all3"]["lido_jvm"].values()}))')"
ok "S45 AF: propriedades e esperado" "-Djgroups.fd_all3.timeout=10000 -Djgroups.fd_all3.interval=2000 10000 2000" "$(json "${DAF}/execucao.json" 'd["jgroups_fd_all3"]["propriedades"] + " " + str(d["jgroups_fd_all3"]["esperado_ms"]["timeout"]) + " " + str(d["jgroups_fd_all3"]["esperado_ms"]["interval"])')"
ok "S45 AD: compose de sempre, padrao (sem as propriedades) e esperado 40000/8000" "${COMP} True None 40000 8000" "$(json "${DAD}/execucao.json" 'd["compose"]["arquivo"] + " " + str(d["jgroups_fd_all3"]["ok"]) + " " + str(d["jgroups_fd_all3"]["propriedades"]) + " " + str(d["jgroups_fd_all3"]["esperado_ms"]["timeout"]) + " " + str(d["jgroups_fd_all3"]["esperado_ms"]["interval"])')"
contem "S45 podman-compose up do AF com o compose dele" "podman-compose|-f|${COMP_FD}|up|-d" "$(chamadas)"
contem "S45 jcmd pedido aos nos" "podman|exec|isn1|jcmd|org.infinispan.server.loader.Loader|VM.system_properties" "$(chamadas)"
ok "S45 AE: modo enxuta na linha, na meta e no execucao.json" "enxuta enxuta enxuta" "$(json "${DAE}/execucao.json" 'd["comando"][d["comando"].index("--controller-regravar-modo") + 1] + " " + d["regravacao_meta"]["modo"] + " " + d["regravar_logout_modo"]')"
verdade "S45 AE: regravacoes-rep-001.csv" test -s "${DAE}/regravacoes-rep-001.csv"
ok "S45 AL e AF: regravar_logout_modo nulo" "None None" "$(json "${DAL}/execucao.json" 'str(d["regravar_logout_modo"])') $(json "${DAF}/execucao.json" 'str(d["regravar_logout_modo"])')"
verdade "S45 pre-voo 4: --dry-run do programa na linha do AE" test -s "${OUT}/nucleo/dry-run-active-AE-async.txt"
ok "S45 manifesto-bracos.tsv: AD, AL, AF e AE do bloco 0" "0 ASYNC-F2 AD|0 ASYNC-F2 AE|0 ASYNC-F2 AF|0 ASYNC-F2 AL" "$(awk -F'\t' 'NR > 1 {print $1 " " $2 " " $3}' "${OUT}/manifesto-bracos.tsv" 2>/dev/null | sort | paste -sd'|')"
contem "S45 ambiente.md com o detector do AF" "detector do braco AF: -Djgroups.fd_all3.timeout=10000 -Djgroups.fd_all3.interval=2000" "$(cat "${OUT}/nucleo/ambiente.md")"
contem "S45 MANIFEST da fase com o compose do AF" "cluster/podman-compose-escala-n3-fd.yml" "$(cat "${OUT}/nucleo/MANIFEST.sha256")"
# o detector lido na JVM fora do esperado: DESCARTADA-INFRA sem carga; 3 seguidas param a fase com 6
novo_caso s45b
parametros f3 exec_teto_s=900 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000 fd_all3_timeout_ms=10000 fd_all3_interval_ms=2000
caches_fat; compose_fat
matriz_esc "ASYNC-F2:teste:1:AD+AF+AL+AE"
printf 'jgroups.fd_all3.timeout=10000\njgroups.fd_all3.interval=2000\n' > "${ST}/fd-props-forcado"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
D0="$(exec_dir 0)"
if [[ "${D0}" == *-AF ]]; then
    ok "S45b AF com o esperado: ACEITA" "ACEITA" "$(json "${D0}/checagem.json" 'd["veredito"]')"
else
    ok "S45b braco sem o AF com o FD_ALL3 de 10 s na JVM: DESCARTADA-INFRA" "DESCARTADA-INFRA" "$(json "${D0}/checagem.json" 'd["veredito"]')"
    contem "S45b motivo: detector" "infra: detector: isn1 com jgroups.fd_all3.timeout='10000'" "$(json "${D0}/checagem.json" 'd["motivos"]')"
fi
novo_caso s45c
parametros f3 exec_teto_s=900 fusao_teto_s=20 nos=3 regravar_logout_ms=15000 sonda_persistencia_ms=1000 fd_all3_timeout_ms=10000 fd_all3_interval_ms=2000
caches_fat; compose_fat
# tres blocos: a primeira execucao de cada um falha no detector (as outras do bloco ficam PULADA, sem contar)
matriz_esc "ASYNC-F2:teste:3:AD+AF+AL+AE"
: > "${ST}/jcmd-falha"
printf 'go nucleo %s\ngo rede 0\n' "${HOJE}" > "${CS_TTY_ARQUIVO}"
rodar nucleo --sonda-replay --extensao-sha256 "${EXT_SHA}"
ok "S45c jcmd que falha 3 vezes -> exit 6" "6" "${RC}"
contem "S45c motivo: 3 falhas seguidas do detector" "3 falhas seguidas do detector" "$(tail -1 "${OUT}/nucleo/orquestrador.log")"
ok "S45c nenhuma carga" "0" "$(cargas)"
fi

echo
echo "==== RESULTADO: ${PASS} PASS, ${FAIL} FAIL ===="
[[ "${FAIL}" -eq 0 ]]
