"""Avaliacao de escala do controlador: custo e efeito por numero de nos, celula e braco.

Uso (da raiz do repositorio; numpy, scipy e matplotlib no site do usuario, por isso -E -P como o comparar_bracos):
  python -E -P analysis/escala.py --campanhas DIR [DIR ...] --w-recovery-s W --saida-dir DIR
      [--rapl rapl-host.json] [--p-max-w 181 --razao-ocioso 0.3] [--semente-boot 20261113] [--n-boot 10000]
      [--incluir-todas] [--sem-figuras]

Entradas: pastas de campanha (com exec-*) ou de execucao, no formato da avaliacao oficial (execucao.json,
checagem.json, s3-acoes-rep-001.csv, rep-001.csv, violacoes/varredura, marcadores.txt, convergencia-resumo,
recursos-rep-001.csv recursos/1 ou /2, observaveis/decisoes-rep-001.jsonl nos bracos com controlador). O braco PD
(controlador desligado) nao tem trilha do controlador: os campos do controlador saem vazios. So entram as execucoes
com veredito ACEITA no checagem.json (--incluir-todas: todas com execucao.json).

Identificacao (execucao.json): celula, falha, braco, bloco; N = n_nos/nos ou os itens de --servers do comando
(energia_rapl_host.n_nos); parametros da carga do comando (--s3-users, --s3-think-ms, --s3-admin-mean-sec,
--s3-limit-accounts, --s3-session-median-sec, --s3-logout-prob, --duration) e do carga_s3. Rotulo da carga: o campo
"carga" do execucao.json, se houver, senao "p<think_ms>" (a carga L+ e a de reciprocidade diferem no tempo de pensar).
Comparacoes entre bracos sao sempre dentro da mesma carga, N, celula e bloco.

Definicoes oficiais reutilizadas (nada reimplementado): comparar_bracos.desfechos_execucao (V, taxa de violacoes,
falhas percebidas por 1000 acoes, taxa de erro dos eventos, p99 da acao S3 com espera, vazao util, descritivos do
controlador), comparar_bracos.ERROS (ERROR_TRANSPORT + ERROR_UNAVAILABLE), comparar_bracos._p99_desfecho (p99 por
posto mais proximo com n >= 1000), comparar_bracos.analisar_desfecho (log da razao ou diferenca por bloco, IC t 95 %,
IC bootstrap de blocos e troca de sinal exata), comparar_bracos.regra_de_tres, calibracao_s3.clopper_pearson,
energia_proxy.analisar_execucao (CPU por fonte e energia pelo modelo declarado, janela das acoes S3) e as fases de
fases.py. Acoes uteis = acoes sem falha percebida (as mesmas do proxy e da vazao util).

Probabilidade por operacao exposta (definicao propria desta analise, porque analysis/ nao define "operacao exposta":
a "exposicao_janela_sids" do comparar_bracos e da apuracao_v e um numerador, sids com I1 antes da fusao, e nao um
denominador de operacoes): operacao exposta = acao S3 iniciada na fase "durante" da falha (inicio <= t <= fim
pelos marcadores start/end); violacoes = V da mesma fase pela apuracao oficial
(pares distintos chave x invariante das tres origens, replay tardio e varredura atribuidos pela invalidacao).
p = V_durante / acoes_durante, com IC de Clopper-Pearson 95 % e, com V = 0, o limite da regra de tres (3/n e o exato
1 - 0,05^(1/n)). Sem falha (sem marcadores), nao se aplica.

Saidas em --saida-dir (nunca sobrescreve): escala-por-execucao.tsv, escala-resumo.tsv, escala-comparacoes.tsv,
escala-tendencia.tsv, escala-cargas.tsv, escala.json e figuras PNG (fundo branco, preto e cinza).
Exit: 0 ok, 2 uso/contrato/saida existente.
"""
import argparse
import csv
import json
import math
import sys
from pathlib import Path

import numpy as np
from scipy import stats

sys.path.insert(0, str(Path(__file__).resolve().parent))
import comparar_bracos as cb  # noqa: E402
import energia_proxy  # noqa: E402
import energia_rapl_host as rapl  # noqa: E402
import fases as _fases  # noqa: E402
import calibracao_s3  # noqa: E402
from calibracao_s3 import ler_jsonl  # noqa: E402

ESQUEMA = "escala/1"
REP = 1
NNN = "%03d" % REP
FASES_TODAS = (_fases.ANTES, _fases.DURANTE, _fases.RECUPERACAO, _fases.POS_CONVERGENCIA)
FASE_EXPOSTA = (_fases.DURANTE,)
BRACO_DESLIGADO, BRACO_OBSERVA, BRACO_AGE = "PD", "PO", "PL"
COMPARACOES = (("PL_vs_PD", BRACO_AGE, BRACO_DESLIGADO, "efeito total do controlador"),
               ("PO_vs_PD", BRACO_OBSERVA, BRACO_DESLIGADO, "custo de so observar"),
               ("PL_vs_PO", BRACO_AGE, BRACO_OBSERVA, "efeito de agir"))
OPCOES_CARGA = {"--s3-users": "s3_users", "--s3-think-ms": "s3_think_ms", "--s3-admin-mean-sec": "s3_admin_mean_sec",
                "--s3-limit-accounts": "s3_limit_accounts", "--s3-session-median-sec": "s3_session_median_sec",
                "--s3-logout-prob": "s3_logout_prob", "--duration": "duracao_s", "--threads": "threads"}
# (nome, unidade, comparar entre bracos?) dos desfechos por execucao. "taxa" = contagens por acoes: a diferenca
# absoluta vai por 1000 acoes.
METRICAS = [
    ("acoes", "acoes", True), ("acoes_uteis", "acoes", True),
    ("erros_por_1000_acoes", "por 1000 acoes", True), ("taxa_erro_eventos", "fracao de eventos", True),
    ("falhas_percebidas_por_1000", "por 1000 acoes", True),
    ("v", "pares chave x invariante", True), ("violacoes_por_10000", "por 10000 acoes", True),
    ("p99_ms", "ms", True), ("p99_sucesso_ms", "ms", True), ("vazao_util", "acoes uteis por s", True),
    ("cpu_vm_s_por_1000_uteis", "CPU-s por 1000 uteis", True),
    ("cpu_vm_sem_coletor_s_por_1000_uteis", "CPU-s por 1000 uteis", True),
    ("cpu_coletor_s_por_1000_uteis", "CPU-s por 1000 uteis", True),
    ("cpu_nos_s_por_1000_uteis", "CPU-s por 1000 uteis", True),
    ("cpu_carga_s_por_1000_uteis", "CPU-s por 1000 uteis", True),
    ("cpu_thr_controle_s_por_1000_uteis", "CPU-s por 1000 uteis", True),
    ("energia_proxy_j_por_1000_uteis", "J por 1000 uteis (modelo)", True),
    ("rapl_pkg_j_por_1000_uteis", "J por 1000 uteis (RAPL)", True),
    ("rapl_pkg_acima_base_j_por_1000_uteis", "J por 1000 uteis (RAPL - base)", True),
    ("rapl_vm_vcpu_s_por_1000_uteis", "vCPU-s por 1000 uteis", True),
    ("rede_bytes_por_no_s", "bytes por no por s", True),
    ("exp_p", "violacoes por operacao exposta", True),
    # custo do controlador (so PO e PL)
    ("custo_avaliar_ns_p50", "ns", False), ("custo_avaliar_ns_p99", "ns", False), ("custo_avaliar_ns_max", "ns", False),
    ("atraso_decisao_ns_p50", "ns", False), ("atraso_decisao_ns_p99", "ns", False),
    ("topologia_duracao_ns_p50", "ns", False), ("topologia_duracao_ns_p99", "ns", False),
    ("topologia_rtt_ns_p50", "ns", False), ("topologia_rtt_ns_p99", "ns", False),
    ("defasagem_duracao_ns_p50", "ns", False), ("defasagem_duracao_ns_p99", "ns", False),
    ("sonda_leituras_por_s", "leituras Hot Rod por s", False), ("sonda_escritas_por_s", "escritas Hot Rod por s", False),
    ("rest_por_s", "pedidos REST por s", False),
    ("cpu_controle_ms_por_janela", "ms de CPU por janela", False),
    ("cpu_controle_ms_por_janela_p99", "ms de CPU por janela", False),
    ("cpu_http_ms_por_janela", "ms de CPU por janela", False),
    ("alocado_controle_kib_por_janela", "KiB por janela", False),
    ("acoes_aplicadas", "acoes", False), ("acoes_previstas", "acoes", False),
    ("frac_janelas_conservador", "fracao de janelas", False), ("entradas_conservador", "entradas", False),
    ("p1_escolhas", "linhas politica P1", False),
]
COMPARAVEIS = [m for m, _, c in METRICAS if c]
CUSTO_CONTROLADOR = ["cpu_controle_ms_por_janela", "sonda_leituras_por_s", "sonda_escritas_por_s", "rest_por_s",
                     "cpu_thr_controle_s_por_1000_uteis", "custo_avaliar_ns_p99"]
COLUNAS_ID = ["execucao", "campanha", "carga", "n_nos", "celula", "falha", "braco", "bloco", "seed", "controller",
              "veredito"] + sorted(set(OPCOES_CARGA.values())) + ["steal_excluida", "esquema_decisoes", "motivo"]
COLUNAS_EXP = ["exp_n_acoes", "exp_v", "exp_cp_lo", "exp_cp_hi", "exp_regra_tres_3n", "exp_regra_tres_exata"]
COLUNAS_FLAGS = ["alarme_falso_conservador", "alarme_falso_p1"]
COLUNAS_RECURSOS = ["janela_recursos_s", "frac_acoes_na_janela_recursos", "cpu_motivo"]


class ErroUso(Exception):
    """Uso invalido ou saida existente: exit 2."""


ERROS_USO = cb.ERROS_USO + (ErroUso, rapl.ErroUso, calibracao_s3.ErroUso)


def clopper_pearson(x, n, confianca=0.95):
    """Clopper-Pearson bilateral pela forma beta. Da o mesmo intervalo de calibracao_s3.clopper_pearson (test_escala
    compara os dois), que soma a binomial termo a termo e transborda o float com n de milhares e x de centenas."""
    x, n = int(x), int(n)
    if n <= 0 or not 0 <= x <= n:
        raise ErroUso("Clopper-Pearson com x = %r, n = %r" % (x, n))
    a = (1.0 - confianca) / 2.0
    lo = 0.0 if x == 0 else float(stats.beta.ppf(a, x, n - x + 1))
    hi = 1.0 if x == n else float(stats.beta.ppf(1.0 - a, x + 1, n - x))
    return lo, hi


# --- leitura de uma execucao

def _num(txt):
    try:
        v = float(txt)
    except (TypeError, ValueError):
        return txt
    return int(v) if v == int(v) and "." not in str(txt) else v


def parametros_carga(ej):
    """{s3_users, s3_think_ms, ...} do comando do execucao.json, completado pelo carga_s3."""
    out = {v: None for v in OPCOES_CARGA.values()}
    cmd = ej.get("comando") if isinstance(ej.get("comando"), list) else []
    for i, x in enumerate(cmd[:-1]):
        if x in OPCOES_CARGA:
            out[OPCOES_CARGA[x]] = _num(cmd[i + 1])
    for k, v in (ej.get("carga_s3") or {}).items():
        if k in out and out[k] is None:
            out[k] = v
    return out


def rotulo_carga(ej, carga):
    if isinstance(ej.get("carga"), str) and ej["carga"]:
        return ej["carga"]
    return "p%s" % carga.get("s3_think_ms")


def _percentil(vals, p):
    """Percentil por posto mais proximo (a regra de referencia_p99/comparar_bracos), None sem valor."""
    vals = [v for v in vals if v is not None]
    return None if not vals else float(cb.percentil(sorted(vals), p))


def _ler_acoes_resultado(caminho):
    """[(t_ns, t_fim_ns, resultado, falha_percebida)] do s3-acoes (contrato S3 v2; cabecalho conferido pelo proxy)."""
    energia_proxy.ler_acoes_s3(caminho)   # valida o contrato (ErroUso se nao for o v2)
    out = []
    with open(caminho, newline="", encoding="utf-8") as fh:
        r = csv.reader(fh)
        next(r, None)
        for x in r:
            if x:
                out.append((int(x[0]), int(x[8]), x[4], x[6] == "true"))
    return out


def _delta_contador(amostras, a, b):
    """(soma dos incrementos, duracao em s) de um contador acumulado (net:) nas amostras ok dentro de [a, b];
    queda do acumulado = reinicio (namespace novo): conta o valor novo a partir do zero."""
    pts = [(t, v) for t, v in amostras if v is not None and a <= t <= b]
    if len(pts) < 2:
        return None, None
    soma = 0
    for (_, v1), (_, v2) in zip(pts, pts[1:]):
        soma += v2 - v1 if v2 >= v1 else v2
    return soma, (pts[-1][0] - pts[0][0]) / 1e9


def rede_por_no(recursos_csv, a, b):
    """Bytes de rede (rx + tx) por no por segundo, media dos nos com medida; rx e tx separados. None sem net:."""
    rede = energia_proxy.ler_rede(recursos_csv)
    if not rede:
        return {"rede_bytes_por_no_s": None, "rede_rx_por_no_s": None, "rede_tx_por_no_s": None, "rede_nos": 0}
    rx, tx = [], []
    for _f, amostras in sorted(rede.items()):
        drx, d = _delta_contador([(t, r) for t, r, _, ok in amostras if ok], a, b)
        dtx, d2 = _delta_contador([(t, x) for t, _, x, ok in amostras if ok], a, b)
        if drx is None or dtx is None or not d or not d2:
            continue
        rx.append(drx / d)
        tx.append(dtx / d2)
    if not rx:
        return {"rede_bytes_por_no_s": None, "rede_rx_por_no_s": None, "rede_tx_por_no_s": None, "rede_nos": 0}
    return {"rede_bytes_por_no_s": (sum(rx) + sum(tx)) / len(rx), "rede_rx_por_no_s": sum(rx) / len(rx),
            "rede_tx_por_no_s": sum(tx) / len(tx), "rede_nos": len(rx)}


def custo_do_controlador(d, info, t0, t1):
    """Custo do controlador pelas trilhas JSONL (observaveis e decisoes); campos None sem trilha (PD)."""
    out = {m: None for m, _, c in METRICAS if not c}
    out.update({"esquema_decisoes": None, "threads_controle": None})
    trilha = cb.ler_trilha_decisoes(d / ("decisoes-rep-%s.jsonl" % NNN))
    if trilha is None:
        return out
    out["esquema_decisoes"] = trilha["meta"].get("esquema")
    decs = [o for o in trilha["linhas"] if o["tipo"] == "decisao"]
    out["custo_avaliar_ns_p50"] = _percentil([o.get("custo_avaliar_ns") for o in decs], 0.50)
    out["custo_avaliar_ns_p99"] = _percentil([o.get("custo_avaliar_ns") for o in decs], 0.99)
    cav = [o.get("custo_avaliar_ns") for o in decs if isinstance(o.get("custo_avaliar_ns"), int)]
    out["custo_avaliar_ns_max"] = float(max(cav)) if cav else None
    atrasos = [o["t_decisao_ns"] - o["t_fim_ns"] for o in decs
               if isinstance(o.get("t_decisao_ns"), int) and isinstance(o.get("t_fim_ns"), int)]
    out["atraso_decisao_ns_p50"] = _percentil(atrasos, 0.50)
    out["atraso_decisao_ns_p99"] = _percentil(atrasos, 0.99)
    ctl = info.get("controlador") or {}
    aplic = prev = 0
    for pt in (ctl.get("acoes_por_tipo") or {}).values():
        aplic += (pt.get("aplicar") or {}).get("APLICADA", 0)
        prev += (pt.get("aplicar") or {}).get("PREVISTA", 0)
    out["acoes_aplicadas"] = aplic
    out["acoes_previstas"] = prev
    n_dec = ctl.get("decisoes") or 0
    out["frac_janelas_conservador"] = None if not n_dec else ctl.get("janelas_conservador", 0) / n_dec
    out["entradas_conservador"] = ctl.get("entradas_conservador")
    out["p1_escolhas"] = (ctl.get("politicas") or {}).get("P1", 0)

    p_obs = d / ("observaveis-rep-%s.jsonl" % NNN)
    if not p_obs.is_file():
        return out
    obs = ler_jsonl(p_obs, "observaveis-controlador/")
    top = [o for o in obs if o["tipo"] == "topologia"]
    lag = [o for o in obs if o["tipo"] == "defasagem"]
    custo = [o for o in obs if o["tipo"] == "custo"]
    out["topologia_duracao_ns_p50"] = _percentil([o.get("duracao_ns") for o in top], 0.50)
    out["topologia_duracao_ns_p99"] = _percentil([o.get("duracao_ns") for o in top], 0.99)
    rtts = [x.get("rtt_ns") for o in top for x in (o.get("por_no") or []) if isinstance(x, dict)]
    out["topologia_rtt_ns_p50"] = _percentil(rtts, 0.50)
    out["topologia_rtt_ns_p99"] = _percentil(rtts, 0.99)
    dlag = [o["t_ns"] - o["t_inicio_ns"] for o in lag if isinstance(o.get("t_ns"), int)
            and isinstance(o.get("t_inicio_ns"), int)]
    out["defasagem_duracao_ns_p50"] = _percentil(dlag, 0.50)
    out["defasagem_duracao_ns_p99"] = _percentil(dlag, 0.99)
    dur = (t1 - t0) / 1e9 if t1 > t0 else None
    if len(custo) >= 2 and custo[-1]["t_ns"] > custo[0]["t_ns"]:
        # linha custo (observaveis 1.3): contadores acumulados; taxa entre a primeira e a ultima amostra
        span = (custo[-1]["t_ns"] - custo[0]["t_ns"]) / 1e9

        def taxa(*campos):
            vals = []
            for c in campos:
                a, b = custo[0].get(c), custo[-1].get(c)
                if isinstance(a, int) and isinstance(b, int):
                    vals.append(b - a)
            return None if not vals else sum(vals) / span

        out["sonda_leituras_por_s"] = taxa("hotrod_sonda_leituras")
        out["sonda_escritas_por_s"] = taxa("hotrod_sonda_escritas")
        out["rest_por_s"] = taxa("rest_saude_pedidos", "rest_atuador_pedidos", "rest_guarda_pedidos")

        def por_janela(campo, escala):
            vals = [b.get(campo) - a.get(campo) for a, b in zip(custo, custo[1:])
                    if isinstance(a.get(campo), int) and isinstance(b.get(campo), int)]
            return [v / escala for v in vals]

        cpu_j = por_janela("cpu_ns_controle", 1e6)
        out["cpu_controle_ms_por_janela"] = None if not cpu_j else sum(cpu_j) / len(cpu_j)
        out["cpu_controle_ms_por_janela_p99"] = _percentil(cpu_j, 0.99)
        http_j = por_janela("cpu_ns_http", 1e6)
        out["cpu_http_ms_por_janela"] = None if not http_j else sum(http_j) / len(http_j)
        al = por_janela("alocado_bytes_controle", 1024.0)
        out["alocado_controle_kib_por_janela"] = None if not al else sum(al) / len(al)
        out["threads_controle"] = custo[-1].get("threads_controle")
    elif dur:
        # trilhas anteriores a 1.3 (sem a linha custo): leituras e escritas pelas linhas defasagem, REST pelas
        # rodadas da sonda de topologia (uma consulta por no e rodada)
        out["sonda_leituras_por_s"] = sum((o.get("custo") or {}).get("leituras", 0) for o in lag) / dur if lag else None
        out["sonda_escritas_por_s"] = sum((o.get("custo") or {}).get("escritas", 0) for o in lag) / dur if lag else None
        out["rest_por_s"] = sum(len(o.get("por_no") or []) for o in top) / dur if top else None
    return out


def exposicao(d, w_ns, marcadores_nome):
    """x, n e intervalos da probabilidade por operacao exposta (fase durante; ver o docstring do modulo)."""
    vazio = {"exp_n_acoes": None, "exp_v": None, "exp_p": None, "exp_cp_lo": None, "exp_cp_hi": None,
             "exp_regra_tres_3n": None, "exp_regra_tres_exata": None, "exp_motivo": None}
    mk = _fases.ler_marcadores(d / marcadores_nome)
    if mk["inicio"] is None:
        vazio["exp_motivo"] = "sem marcador start (sem falha): nao se aplica"
        return vazio
    out, _ = cb.desfechos_execucao(d, REP, FASE_EXPOSTA, w_ns, marcadores_nome)
    v = out.get(cb.DESFECHO_V) or {}
    x, n = v.get("contagem"), v.get("n")
    if x is None or not n:
        vazio["exp_motivo"] = v.get("motivo") or "sem acoes na fase durante"
        vazio["exp_n_acoes"] = n
        return vazio
    lo, hi = clopper_pearson(int(x), int(n))
    exata, _ = cb.regra_de_tres(int(n))
    return {"exp_n_acoes": int(n), "exp_v": int(x), "exp_p": x / n, "exp_cp_lo": lo, "exp_cp_hi": hi,
            "exp_regra_tres_3n": (3.0 / n) if x == 0 else None, "exp_regra_tres_exata": exata if x == 0 else None,
            "exp_motivo": None}


def cpu_e_energia(d, acoes, t0, t1, p_max_w, razao):
    """CPU por 1000 acoes uteis (VM, soma dos nos, carga, thr:controle) e energia do modelo declarado, com as
    funcoes do energia_proxy (cpu_por_fase, energia_fase, steal_frac) numa janela [a, b) = acoes S3 recortadas pelas
    amostras validas da fonte vm do coletor."""
    out = {k: None for k in ("cpu_vm_s_por_1000_uteis", "cpu_vm_sem_coletor_s_por_1000_uteis",
                             "cpu_coletor_s_por_1000_uteis", "cpu_nos_s_por_1000_uteis", "cpu_carga_s_por_1000_uteis",
                             "cpu_thr_controle_s_por_1000_uteis", "energia_proxy_j_por_1000_uteis", "steal_excluida",
                             "janela_recursos_s", "frac_acoes_na_janela_recursos", "cpu_motivo")}
    rec, meta = d / ("recursos-rep-%s.csv" % NNN), d / ("recursos-meta-rep-%s.json" % NNN)
    if not rec.is_file() or not meta.is_file():
        out["cpu_motivo"] = "sem recursos-rep (coletor)"
        return out
    try:
        m = energia_proxy.ler_meta_recursos(meta)
        r = energia_proxy.ler_recursos(rec)
    except energia_proxy.ErroUso as e:
        out["cpu_motivo"] = "recursos: %s" % e
        return out
    ts = [s[0] for s in r.get(energia_proxy.FONTE_VM, []) if s[3] and s[1] is not None]
    if not ts:
        out["cpu_motivo"] = "fonte vm sem amostra valida"
        return out
    a, b = max(t0, ts[0]), min(t1, ts[-1])
    if b <= a:
        out["cpu_motivo"] = "acoes fora das amostras do coletor"
        return out
    nproc, iv = m["nproc"], m["intervalo_ms"]
    uteis = sum(1 for x in acoes if not x[3] and a <= x[0] < b)
    na = sum(1 for x in acoes if a <= x[0] < b)
    cpu = energia_proxy.cpu_por_fase(r, [("medida", a, b)], iv)

    def c(fonte):
        return (cpu.get(fonte) or {}).get("medida", {}).get("cpu_s")

    vm = c(energia_proxy.FONTE_VM)
    cgs = [c(f) for f in cpu if f.startswith("cg:")]
    nos = None if not cgs or any(x is None for x in cgs) else sum(cgs)
    dur = (b - a) / 1e9
    out.update({"cpu_vm_s_por_1000_uteis": _por_1000(vm, uteis), "cpu_nos_s_por_1000_uteis": _por_1000(nos, uteis),
                "cpu_carga_s_por_1000_uteis": _por_1000(c(energia_proxy.FONTE_WORKLOAD), uteis),
                "cpu_thr_controle_s_por_1000_uteis": _por_1000(c("thr:controle"), uteis),
                "janela_recursos_s": dur, "frac_acoes_na_janela_recursos": na / len(acoes) if acoes else None})
    # custo do proprio coletor: a fonte "coletor" so tem a linha final, com a CPU total do coletor (filhos
    # inclusos); a taxa e suposta uniforme da primeira amostra da vm ate essa linha, e a parte da janela e taxa x
    # duracao. Com N=10 o coletor recursos/2 gasta 3 a 4 % de 1 CPU (0,5 % com N=3 no recursos/1), entao a CPU da
    # VM sem ele e a que mede a carga, os nos e o controlador.
    col = [s for s in r.get(energia_proxy.FONTE_COLETOR, []) if s[3] and s[1] is not None]
    if col and col[-1][0] > ts[0]:
        cpu_col = (col[-1][1] / 1e6) / ((col[-1][0] - ts[0]) / 1e9) * dur
        out["cpu_coletor_s_por_1000_uteis"] = _por_1000(cpu_col, uteis)
        if vm is not None:
            out["cpu_vm_sem_coletor_s_por_1000_uteis"] = _por_1000(vm - cpu_col, uteis)
    if vm is not None:
        e_total, _ = energia_proxy.energia_fase(vm, dur, nproc, float(p_max_w), float(razao))
        out["energia_proxy_j_por_1000_uteis"] = _por_1000(e_total, uteis)
    out["steal_excluida"] = energia_proxy.excluida_por_steal(energia_proxy.steal_frac(r, a, b, nproc, iv))
    if vm is None:
        out["cpu_motivo"] = cpu.get(energia_proxy.FONTE_VM, {}).get("medida", {}).get("marca")
    return out


def _por_1000(x, uteis):
    return None if x is None or not uteis else 1000.0 * x / uteis


def analisar_execucao(d, campanha, w_ns, p_max_w, razao, rapl_por_exec, marcadores_nome="marcadores.txt"):
    """Linha por execucao (dicionario) com identificacao, parametros de carga, desfechos e custo."""
    ej = cb.ler_execucao_json(d) or {}
    ch = d / "checagem.json"
    veredito = json.loads(ch.read_text(encoding="utf-8")).get("veredito") if ch.is_file() else None
    carga = parametros_carga(ej)
    lin = {"execucao": d.name, "campanha": campanha, "carga": rotulo_carga(ej, carga), "n_nos": rapl.n_nos(ej),
           "celula": ej.get("celula"), "falha": ej.get("falha"), "braco": ej.get("braco"),
           "bloco": None if ej.get("bloco") is None else str(ej.get("bloco")), "seed": ej.get("seed"),
           "controller": ej.get("controller"), "veredito": veredito, "motivo": None}
    lin.update(carga)
    out, info = cb.desfechos_execucao(d, REP, FASES_TODAS, w_ns, marcadores_nome)
    acoes = _ler_acoes_resultado(d / ("s3-acoes-rep-%s.csv" % NNN))
    n = len(acoes)
    uteis = sum(1 for a in acoes if not a[3])
    t0, t1 = min(a[0] for a in acoes), max(a[1] for a in acoes) + 1
    v = out.get(cb.DESFECHO_V) or {}
    lin.update({"acoes": n, "acoes_uteis": uteis,
                "erros_por_1000_acoes": _por_1000(sum(1 for a in acoes if a[2] in cb.ERROS), n),
                "taxa_erro_eventos": (out.get(cb.DESFECHO_ERRO) or {}).get("y"),
                "falhas_percebidas_por_1000": (out.get(cb.DESFECHO_FALHAS) or {}).get("y"),
                "v": v.get("contagem"),
                "violacoes_por_10000": None if v.get("contagem") is None or not v.get("n")
                else 10000.0 * v["contagem"] / v["n"],
                "vazao_util": (out.get(cb.DESFECHO_NI) or {}).get("y")})
    p99 = (out.get(cb.DESFECHO_L) or {}).get("y")
    lin["p99_ms"] = None if p99 is None else p99 / 1e6
    p99s = cb._p99_desfecho([tf - t for t, tf, _, falha in acoes if not falha])["y"]
    lin["p99_sucesso_ms"] = None if p99s is None else p99s / 1e6

    # CPU e energia pelas funcoes do proxy oficial, na janela das acoes S3 recortada pelas amostras do coletor (o
    # coletor comeca na linha ANCORA e a primeira acao pode vir antes da primeira amostra; o proxy nunca extrapola).
    # Acoes uteis do denominador: as que comecam dentro dessa janela.
    lin.update(cpu_e_energia(d, acoes, t0, t1, p_max_w, razao))
    rec = d / ("recursos-rep-%s.csv" % NNN)
    if rec.is_file():
        lin.update(rede_por_no(rec, t0, t1))
    else:
        lin.update({"rede_bytes_por_no_s": None, "rede_rx_por_no_s": None, "rede_tx_por_no_s": None, "rede_nos": 0})
    r = rapl_da_execucao(rapl_por_exec, d)
    lin["rapl_pkg_j_por_1000_uteis"] = _por_1000(r.get("e_pkg_j"), uteis)
    lin["rapl_pkg_acima_base_j_por_1000_uteis"] = _por_1000(r.get("e_pkg_acima_base_j"), uteis)
    lin["rapl_vm_vcpu_s_por_1000_uteis"] = _por_1000(r.get("vm_vcpu_s"), uteis)

    lin.update(custo_do_controlador(d, info, t0, t1))
    lin.update(exposicao(d, w_ns, marcadores_nome))
    sem_falha = lin["falha"] in (None, "none")
    lin["alarme_falso_conservador"] = (None if lin["entradas_conservador"] is None or not sem_falha
                                       else lin["entradas_conservador"] > 0)
    lin["alarme_falso_p1"] = (None if lin["p1_escolhas"] is None or lin["falha"] == "F2"
                              else lin["p1_escolhas"] > 0)
    return lin


def indice_rapl(j, origem):
    """{(campanha, execucao): item} do JSON do energia_rapl_host.py. As campanhas de cada N repetem os nomes das
    execucoes (exec-0000-ASYNC-none-PD em todas), entao a chave leva a campanha (pasta mae da execucao). Um JSON
    antigo, sem o campo campanha, so vale se os nomes nao se repetirem."""
    idx = {}
    for e in j.get("execucoes", []):
        k = (e.get("campanha"), e["execucao"])
        if k in idx:
            raise ErroUso("execucao repetida em %s: %s (campanha %s); sem o campo campanha, rode de novo o "
                          "energia_rapl_host.py" % (origem, k[1], k[0]))
        idx[k] = e
    return idx


def rapl_da_execucao(rapl_por_exec, d):
    if not rapl_por_exec:
        return {}
    return rapl_por_exec.get((d.parent.name, d.name)) or rapl_por_exec.get((None, d.name)) or {}


def descobrir(campanhas, incluir_todas):
    """[(Path da execucao, rotulo da campanha)] das execucoes aceitas."""
    out = []
    for c in campanhas:
        p = Path(c)
        if not p.is_dir():
            raise ErroUso("pasta ausente: %s" % p)
        execs = [p] if (p / "execucao.json").is_file() else sorted(x for x in p.glob("exec-*") if x.is_dir())
        for d in execs:
            if not (d / "execucao.json").is_file():
                continue
            ch = d / "checagem.json"
            v = json.loads(ch.read_text(encoding="utf-8")).get("veredito") if ch.is_file() else None
            if incluir_todas or v == "ACEITA":
                out.append((d, p.name))
    return out


# --- agregacao

def _vals(linhas, m):
    return [x[m] for x in linhas if isinstance(x.get(m), (int, float)) and not isinstance(x.get(m), bool)
            and math.isfinite(x[m])]


def resumo(linhas):
    """Por (carga, N, celula, braco): n e media, desvio, minimo e maximo de cada metrica; exposicao agregada."""
    grupos = {}
    for x in linhas:
        grupos.setdefault((x["carga"], x["n_nos"], x["celula"], x["braco"]), []).append(x)
    out = []
    for (carga, n, cel, br), g in sorted(grupos.items(), key=lambda kv: tuple(str(k) for k in kv[0])):
        r = {"carga": carga, "n_nos": n, "celula": cel, "braco": br, "execucoes": len(g),
             "blocos": ",".join(sorted({str(x["bloco"]) for x in g}))}
        for m, _, _ in METRICAS:
            v = _vals(g, m)
            r[m + ":media"] = float(np.mean(v)) if v else None
            r[m + ":dp"] = float(np.std(v, ddof=1)) if len(v) >= 2 else None
            r[m + ":min"] = float(min(v)) if v else None
            r[m + ":max"] = float(max(v)) if v else None
        xs = [x for x in g if x.get("exp_n_acoes") and x.get("exp_v") is not None]
        sx, sn = sum(x["exp_v"] for x in xs), sum(x["exp_n_acoes"] for x in xs)
        if sn:
            lo, hi = clopper_pearson(sx, sn)
            r.update({"exp_agregado_v": sx, "exp_agregado_n": sn, "exp_agregado_p": sx / sn, "exp_agregado_cp_lo": lo,
                      "exp_agregado_cp_hi": hi, "exp_agregado_regra_tres_3n": 3.0 / sn if sx == 0 else None})
        else:
            r.update({"exp_agregado_v": None, "exp_agregado_n": None, "exp_agregado_p": None, "exp_agregado_cp_lo": None,
                      "exp_agregado_cp_hi": None, "exp_agregado_regra_tres_3n": None})
        for f in COLUNAS_FLAGS:
            fl = [x[f] for x in g if x.get(f) is not None]
            r[f + ":execucoes"] = sum(1 for b in fl if b) if fl else None
        out.append(r)
    return out


def _analise_par(y_b, y_a, semente, indice, n_boot):
    """Razao (log, so com todos > 0) e diferenca por bloco, pelo analisar_desfecho oficial (sem p de teste)."""
    razao = None
    if y_a and all(v > 0 for v in y_a + y_b):
        r = cb.analisar_desfecho(y_a, y_b, semente, indice, n_boot, escala=cb.ESCALA_LOG, permutar=len(y_a) <= 16)
        razao = {"estimativa": r["estimativa"], "ic_t": r["ic_t"], "ic_boot_blocos": r["ic_boot_blocos"],
                 "p_permutacao": r["p_permutacao"]}
    dif = None
    if y_a:
        r = cb.analisar_desfecho(y_a, y_b, semente, indice + 500_000, n_boot, escala=cb.ESCALA_DIF,
                                 permutar=len(y_a) <= 16)
        dif = {"estimativa": r["estimativa"], "ic_t": r["ic_t"], "ic_boot_blocos": r["ic_boot_blocos"],
               "p_permutacao": r["p_permutacao"]}
    return razao, dif


def comparacoes(linhas, semente, n_boot):
    """Pares por bloco dentro de (carga, N, celula): PL x PD, PO x PD, PL x PO, onde os dois bracos existirem."""
    por = {}
    for x in linhas:
        por.setdefault((x["carga"], x["n_nos"], x["celula"]), {}).setdefault(x["braco"], {})[x["bloco"]] = x
    out = []
    idx = 0
    for chave in sorted(por, key=lambda k: tuple(str(v) for v in k)):
        bracos = por[chave]
        for nome, b, a, desc in COMPARACOES:
            if b not in bracos or a not in bracos:
                continue
            blocos = sorted(set(bracos[a]) & set(bracos[b]), key=cb._chave_bloco)
            for m in COMPARAVEIS:
                idx += 1
                pares = [(bracos[a][k][m], bracos[b][k][m]) for k in blocos
                         if isinstance(bracos[a][k].get(m), (int, float)) and isinstance(bracos[b][k].get(m), (int, float))
                         and not isinstance(bracos[a][k].get(m), bool)]
                y_a = [float(p[0]) for p in pares]
                y_b = [float(p[1]) for p in pares]
                razao, dif = _analise_par(y_b, y_a, semente, idx, n_boot)
                out.append({"carga": chave[0], "n_nos": chave[1], "celula": chave[2], "comparacao": nome,
                            "descricao": desc, "metrica": m, "unidade": dict((k, u) for k, u, _ in METRICAS)[m],
                            "blocos": len(pares), "media_ref": float(np.mean(y_a)) if y_a else None,
                            "media_braco": float(np.mean(y_b)) if y_b else None,
                            "razao": None if razao is None else razao["estimativa"],
                            "razao_ic_t": None if razao is None else razao["ic_t"],
                            "razao_ic_boot": None if razao is None else razao["ic_boot_blocos"],
                            "razao_motivo": None if razao is not None else (
                                "sem bloco" if not y_a else "valor zero em algum braco (razao indefinida)"),
                            "diferenca": None if dif is None else dif["estimativa"],
                            "diferenca_ic_t": None if dif is None else dif["ic_t"],
                            "diferenca_ic_boot": None if dif is None else dif["ic_boot_blocos"],
                            "p_permutacao_diferenca": None if dif is None else dif["p_permutacao"]})
    return out


def comparacao_cargas(linhas, semente, n_boot):
    """Probabilidade por operacao exposta entre cargas, nos mesmos (N, celula, braco, bloco): diferenca por bloco
    (carga 2 menos carga 1) e o agregado de cada carga com Clopper-Pearson."""
    por = {}
    for x in linhas:
        if x.get("exp_n_acoes"):
            por.setdefault((x["n_nos"], x["celula"], x["braco"]), {}).setdefault(x["carga"], {})[x["bloco"]] = x
    out = []
    idx = 900_000
    for chave in sorted(por, key=lambda k: tuple(str(v) for v in k)):
        cargas = sorted(por[chave])
        for i, c1 in enumerate(cargas):
            for c2 in cargas[i + 1:]:
                blocos = sorted(set(por[chave][c1]) & set(por[chave][c2]), key=cb._chave_bloco)
                if not blocos:
                    continue
                idx += 1
                x1 = [por[chave][c1][k] for k in blocos]
                x2 = [por[chave][c2][k] for k in blocos]
                y1 = [float(x["exp_p"]) for x in x1]
                y2 = [float(x["exp_p"]) for x in x2]
                _, dif = _analise_par(y2, y1, semente, idx, n_boot)
                lin = {"n_nos": chave[0], "celula": chave[1], "braco": chave[2], "carga_1": c1, "carga_2": c2,
                       "blocos": ",".join(blocos), "diferenca_p": dif["estimativa"], "diferenca_ic_t": dif["ic_t"],
                       "diferenca_ic_boot": dif["ic_boot_blocos"], "p_permutacao": dif["p_permutacao"]}
                for rot, xs in (("1", x1), ("2", x2)):
                    sv, sn = sum(x["exp_v"] for x in xs), sum(x["exp_n_acoes"] for x in xs)
                    lo, hi = clopper_pearson(sv, sn)
                    lin.update({"v_" + rot: sv, "n_" + rot: sn, "p_" + rot: sv / sn, "cp_lo_" + rot: lo,
                                "cp_hi_" + rot: hi, "regra_tres_3n_" + rot: 3.0 / sn if sv == 0 else None})
                out.append(lin)
    return out


def tendencia(linhas):
    """Ajuste custo(N) = a + b N + c N^2 (minimos quadrados; linear com 2 valores de N; nada com 1) por braco."""
    out = []
    for br in (BRACO_OBSERVA, BRACO_AGE):
        for m in CUSTO_CONTROLADOR:
            pts = [(x["n_nos"], x[m]) for x in linhas if x["braco"] == br and isinstance(x.get("n_nos"), int)
                   and isinstance(x.get(m), (int, float)) and not isinstance(x.get(m), bool)]
            ns = sorted({p[0] for p in pts})
            lin = {"braco": br, "metrica": m, "pontos": len(pts), "valores_de_n": ",".join(map(str, ns)), "grau": None,
                   "a": None, "b": None, "c": None, "r2": None}
            if len(ns) >= 2:
                grau = 2 if len(ns) >= 3 else 1
                xn = np.array([p[0] for p in pts], dtype=float)
                yv = np.array([p[1] for p in pts], dtype=float)
                coef = np.polyfit(xn, yv, grau)[::-1]
                pred = np.polyval(coef[::-1], xn)
                ss_res = float(np.sum((yv - pred) ** 2))
                ss_tot = float(np.sum((yv - yv.mean()) ** 2))
                lin.update({"grau": grau, "a": float(coef[0]), "b": float(coef[1]),
                            "c": float(coef[2]) if grau == 2 else 0.0,
                            "r2": None if ss_tot == 0 else 1.0 - ss_res / ss_tot})
            out.append(lin)
    return out


# --- saidas

def _fmt(v):
    if v is None:
        return ""
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, float):
        return "%.6g" % v
    if isinstance(v, (list, tuple)):
        return "[" + ";".join(_fmt(x) for x in v) + "]"
    return str(v)


def tsv(linhas, colunas):
    out = ["\t".join(colunas)]
    for x in linhas:
        out.append("\t".join(_fmt(x.get(c)) for c in colunas))
    return "\n".join(out) + "\n"


def figuras(linhas, comps, pasta):
    """PNGs em preto e tons de cinza, fundo branco, eixos com unidade. Devolve os nomes gravados."""
    import matplotlib  # noqa: PLC0415
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt  # noqa: PLC0415
    plt.rcParams.update({"figure.facecolor": "white", "axes.facecolor": "white", "savefig.facecolor": "white",
                         "axes.edgecolor": "black", "text.color": "black", "axes.labelcolor": "black",
                         "xtick.color": "black", "ytick.color": "black", "font.size": 9})
    estilos = {BRACO_DESLIGADO: ("0.65", "s", "--"), BRACO_OBSERVA: ("0.35", "^", ":"), BRACO_AGE: ("0.0", "o", "-")}
    gravadas = []

    def por_braco(m, ylabel, nome, titulo):
        fig, ax = plt.subplots(figsize=(5.0, 3.4))
        algum = False
        for br, (cor, marca, traco) in estilos.items():
            pts = sorted((x["n_nos"], x[m]) for x in linhas if x["braco"] == br and isinstance(x.get("n_nos"), int)
                         and isinstance(x.get(m), (int, float)) and not isinstance(x.get(m), bool))
            if not pts:
                continue
            algum = True
            ns = sorted({p[0] for p in pts})
            med = [float(np.mean([p[1] for p in pts if p[0] == n])) for n in ns]
            ax.scatter([p[0] for p in pts], [p[1] for p in pts], color=cor, marker=marca, s=14, alpha=0.6)
            ax.plot(ns, med, color=cor, linestyle=traco, marker=marca, label=br)
        if not algum:
            plt.close(fig)
            return
        todos_n = sorted({x["n_nos"] for x in linhas if isinstance(x.get("n_nos"), int)})
        ax.set_xticks(todos_n)
        ax.set_xlabel("numero de nos (N)")
        ax.set_ylabel(ylabel)
        ax.set_title(titulo)
        ax.legend(frameon=False)
        ax.grid(color="0.85", linewidth=0.5)
        fig.tight_layout()
        fig.savefig(pasta / nome, dpi=150)
        plt.close(fig)
        gravadas.append(nome)

    por_braco("cpu_controle_ms_por_janela", "CPU das threads do controlador (ms por janela)",
              "escala-cpu-controlador.png", "Custo de CPU do controlador")
    por_braco("sonda_leituras_por_s", "leituras Hot Rod da sonda (por s)", "escala-sonda-leituras.png",
              "Operacoes da sonda de defasagem")
    por_braco("cpu_vm_s_por_1000_uteis", "CPU da VM (CPU-s por 1000 acoes uteis)", "escala-cpu-vm.png",
              "CPU da VM por trabalho util")
    por_braco("energia_proxy_j_por_1000_uteis", "energia estimada (J por 1000 acoes uteis)", "escala-energia.png",
              "Energia (modelo declarado)")
    por_braco("violacoes_por_10000", "violacoes por 10000 acoes", "escala-violacoes.png", "Violacoes")
    por_braco("p99_ms", "p99 da acao S3 (ms)", "escala-p99.png", "Latencia co-principal")

    # razao PL/PD por N, uma linha por celula (tons de cinza e marcas)
    for m, ylabel, nome in (("violacoes_por_10000", "razao PL/PD de violacoes por 10000 acoes", "escala-razao-v.png"),
                            ("p99_ms", "razao PL/PD do p99 (ms/ms)", "escala-razao-p99.png"),
                            ("cpu_vm_s_por_1000_uteis", "razao PL/PD de CPU-s por 1000 uteis", "escala-razao-cpu.png")):
        sel = [c for c in comps if c["comparacao"] == "PL_vs_PD" and c["metrica"] == m and c["razao"] is not None
               and isinstance(c["n_nos"], int)]
        if not sel:
            continue
        fig, ax = plt.subplots(figsize=(5.0, 3.4))
        celulas = sorted({c["celula"] for c in sel})
        marcas = "osD^vP*X"
        for i, cel in enumerate(celulas):
            pts = sorted((c["n_nos"], c["razao"], c["razao_ic_t"]) for c in sel if c["celula"] == cel)
            cor = str(0.75 * i / max(1, len(celulas) - 1))
            ax.plot([p[0] for p in pts], [p[1] for p in pts], color=cor, marker=marcas[i % len(marcas)], label=cel)
            for n, r, ic in pts:
                if ic:
                    ax.plot([n, n], ic, color=cor, linewidth=0.8)
        ax.axhline(1.0, color="black", linewidth=0.6)
        ax.set_xticks(sorted({c["n_nos"] for c in sel}))
        ax.set_xlabel("numero de nos (N)")
        ax.set_ylabel(ylabel)
        ax.legend(frameon=False, fontsize=7)
        ax.grid(color="0.85", linewidth=0.5)
        fig.tight_layout()
        fig.savefig(pasta / nome, dpi=150)
        plt.close(fig)
        gravadas.append(nome)
    return gravadas


def analisar(campanhas, w_recovery_s, saida_dir, rapl_json=None, p_max_w=181.0, razao=0.3, semente=20261113,
             n_boot=cb.N_BOOT_PADRAO, incluir_todas=False, com_figuras=True):
    w_ns = int(round(float(w_recovery_s) * 1e9))
    pasta = Path(saida_dir)
    nomes = ["escala-por-execucao.tsv", "escala-resumo.tsv", "escala-comparacoes.tsv", "escala-tendencia.tsv",
             "escala-cargas.tsv", "escala.json"]
    for n in nomes:
        if (pasta / n).exists():
            raise ErroUso("saida ja existe (nunca sobrescreve): %s" % (pasta / n))
    rapl_por_exec = {}
    if rapl_json:
        j = json.loads(Path(rapl_json).read_text(encoding="utf-8"))
        if j.get("esquema") != rapl.ESQUEMA:
            raise ErroUso("esquema inesperado em %s: %r" % (rapl_json, j.get("esquema")))
        rapl_por_exec = indice_rapl(j, rapl_json)
    linhas, erros = [], []
    for d, camp in descobrir(campanhas, incluir_todas):
        try:
            linhas.append(analisar_execucao(d, camp, w_ns, p_max_w, razao, rapl_por_exec))
        except ERROS_USO as e:
            erros.append({"execucao": d.name, "campanha": camp, "erro": str(e)})
    if not linhas:
        raise ErroUso("nenhuma execucao analisavel (%d com erro)" % len(erros))
    res = resumo(linhas)
    comps = comparacoes(linhas, semente, n_boot)
    tend = tendencia(linhas)
    cargas = comparacao_cargas(linhas, semente, n_boot)
    pasta.mkdir(parents=True, exist_ok=True)
    col_exec = COLUNAS_ID + [m for m, _, _ in METRICAS] + COLUNAS_EXP + ["exp_motivo", "rede_rx_por_no_s",
                                                                          "rede_tx_por_no_s", "rede_nos",
                                                                          "threads_controle"] + COLUNAS_FLAGS +         COLUNAS_RECURSOS
    col_res = ["carga", "n_nos", "celula", "braco", "execucoes", "blocos"] + \
        [m + s for m, _, _ in METRICAS for s in (":media", ":dp", ":min", ":max")] + \
        ["exp_agregado_v", "exp_agregado_n", "exp_agregado_p", "exp_agregado_cp_lo", "exp_agregado_cp_hi",
         "exp_agregado_regra_tres_3n"] + [f + ":execucoes" for f in COLUNAS_FLAGS]
    col_comp = ["carga", "n_nos", "celula", "comparacao", "descricao", "metrica", "unidade", "blocos", "media_ref",
                "media_braco", "razao", "razao_ic_t", "razao_ic_boot", "razao_motivo", "diferenca", "diferenca_ic_t",
                "diferenca_ic_boot", "p_permutacao_diferenca"]
    col_tend = ["braco", "metrica", "pontos", "valores_de_n", "grau", "a", "b", "c", "r2"]
    col_cargas = ["n_nos", "celula", "braco", "carga_1", "carga_2", "blocos", "v_1", "n_1", "p_1", "cp_lo_1", "cp_hi_1",
                  "regra_tres_3n_1", "v_2", "n_2", "p_2", "cp_lo_2", "cp_hi_2", "regra_tres_3n_2", "diferenca_p",
                  "diferenca_ic_t", "diferenca_ic_boot", "p_permutacao"]
    escritos = []
    for nome, dados, cols in (("escala-por-execucao.tsv", linhas, col_exec), ("escala-resumo.tsv", res, col_res),
                              ("escala-comparacoes.tsv", comps, col_comp), ("escala-tendencia.tsv", tend, col_tend),
                              ("escala-cargas.tsv", cargas, col_cargas)):
        with open(pasta / nome, "x", encoding="utf-8", newline="\n") as fh:
            fh.write(tsv(dados, cols))
        escritos.append(nome)
    figs = figuras(linhas, comps, pasta) if com_figuras else []
    tudo = {"esquema": ESQUEMA, "parametros": {"w_recovery_s": float(w_recovery_s), "p_max_w": p_max_w,
                                               "razao_ocioso": razao, "semente_boot": semente, "n_boot": n_boot,
                                               "rapl": None if not rapl_json else str(rapl_json),
                                               "incluir_todas": incluir_todas, "campanhas": [str(c) for c in campanhas]},
            "definicoes": {"operacao_exposta": "acao S3 iniciada na fase durante (fases.py:7), PROPOSTA desta analise "
                                               "(analysis/ nao define); violacoes = V oficial da mesma fase",
                           "comparacoes": "por bloco dentro de (carga, N, celula); razao pelo log (so com valores > 0) "
                                          "e diferenca, IC t 95 % e bootstrap de blocos do comparar_bracos"},
            "por_execucao": linhas, "resumo": res, "comparacoes": comps, "tendencia": tend, "cargas": cargas,
            "erros": erros, "figuras": figs, "arquivos": escritos}
    with open(pasta / "escala.json", "x", encoding="utf-8", newline="\n") as fh:
        json.dump(cb._f(tudo), fh, indent=1, ensure_ascii=False, sort_keys=True, default=str)
        fh.write("\n")
    return tudo


def main(argv=None):
    ap = argparse.ArgumentParser(description="Avaliacao de escala do controlador (custo e efeito por N).")
    ap.add_argument("--campanhas", nargs="+", required=True)
    ap.add_argument("--w-recovery-s", type=float, required=True)
    ap.add_argument("--saida-dir", required=True)
    ap.add_argument("--rapl")
    ap.add_argument("--p-max-w", type=float, default=181.0)
    ap.add_argument("--razao-ocioso", type=float, default=0.3)
    ap.add_argument("--semente-boot", type=int, default=20261113)
    ap.add_argument("--n-boot", type=int, default=cb.N_BOOT_PADRAO)
    ap.add_argument("--incluir-todas", action="store_true")
    ap.add_argument("--sem-figuras", action="store_true")
    a = ap.parse_args(argv)
    try:
        r = analisar(a.campanhas, a.w_recovery_s, a.saida_dir, a.rapl, a.p_max_w, a.razao_ocioso, a.semente_boot,
                     a.n_boot, a.incluir_todas, not a.sem_figuras)
    except ERROS_USO + (FileExistsError,) as e:
        print("ERRO: %s" % e, file=sys.stderr)
        return 2
    print("escala: %d execucoes, %d comparacoes, %d com erro; saida em %s"
          % (len(r["por_execucao"]), len(r["comparacoes"]), len(r["erros"]), a.saida_dir))
    return 0


if __name__ == "__main__":
    sys.exit(main())
