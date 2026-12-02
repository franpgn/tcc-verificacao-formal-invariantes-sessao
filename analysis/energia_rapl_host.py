"""Energia RAPL e CPU vistas pelo hospedeiro, por execucao da VM.

Uso (da raiz do repositorio; so biblioteca padrao):
  python -I analysis/energia_rapl_host.py --host host-campanha.csv [--host outro.csv ...]
      --execucoes DIR [DIR ...] (--deslocamento-s X | --deslocamento-jsonl deslocamento.jsonl)
      --base-inicio T --base-fim T [--janela execucao|acoes] --saida rapl-host.json [--tsv rapl-host.tsv]

Entradas:
  --host            CSV do scripts/host/medidor_host.py (esquema medidor-host/1, cabecalho medidor_host.CABECALHO);
                    varios arquivos sao juntados pelo instante
  --execucoes       pastas de execucao (com execucao.json) ou pastas de campanha (as exec-* dentro delas)
  --deslocamento-s  relogio da VM menos o do hospedeiro, em s (instante no hospedeiro = instante na VM - X)
  --deslocamento-jsonl  em vez de um X fixo, as medidas do deslocamento_relogio.py (t_host_epoch_ns,
                    deslocamento_s): um X por execucao, no inicio da janela, interpolado entre as medidas
                    vizinhas (deslocamento_em: degrau de relogio entre duas medidas = a mais proxima)
  --base-inicio/fim intervalo da linha de base ociosa, no relogio do hospedeiro: ISO 8601 UTC
                    (2026-11-13T20:00:00Z) ou ns desde a epoca
  --janela          execucao (padrao): do ancora_ms (inicio da medicao, linha ANCORA da carga) ao
                    sinal_fim_carga.recebido_ms (linha "Fim da carga:") do execucao.json; sem o fim (controlador
                    desligado: o programa nao imprime a linha), ancora_ms + janela_h4.fim_desde_ancora_s; sem os dois,
                    fim_utc. acoes: do menor t_ns ao maior t_fim_ns (+1 ns) do s3-acoes-rep-001.csv, a mesma janela
                    do energia_proxy.py (a do pre-registro)

Por execucao (energia em J, potencia em W, CPU em segundos de processador; chave = campanha (pasta mae) + execucao,
porque as campanhas de cada N repetem os nomes exec-0000-...):
  e_pkg_j, e_pp0_j            energia do pacote e dos nucleos na janela (cada linha do medidor cobre
                              (t - dt, t]; a parte de uma linha dentro da janela entra proporcional ao tempo)
  p_pkg_w, p_pp0_w            potencia media (energia / duracao)
  e_pkg_acima_base_j, e_pp0_acima_base_j   energia menos a potencia media da linha de base x duracao
  vm_vcpu_s                   CPU da VM vista pelo hipervisor (vCPUs ocupadas x s)
  host_cpu_s, raiz_cpu_s      CPU do hospedeiro (psutil) e da particao raiz (hipervisor), em processadores x s
  cobertura                   fracao da janela coberta por linhas do medidor (a energia so sai com cobertura total
                              e contador sem retorno; senao null com motivo)
Exit: 0 ok, 2 uso/contrato/saida existente.
"""
import argparse
import csv
import datetime as dt
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import energia_proxy  # noqa: E402

ESQUEMA = "energia-rapl-host/1"
CABECALHO_HOST = ["ts_utc", "t_epoch_ns", "t_mono_s", "dt_s", "e_pkg_pwh", "e_pp0_pwh", "de_pkg_j", "de_pp0_j",
                  "p_pkg_w", "p_pp0_w", "p_pkg_contador_w", "vm_vcpu", "vm_vps", "root_cpu_pct", "root_vps",
                  "host_cpu_pct", "host_ncpu"]
# Tolerancia da cobertura: cada linha cobre (t - dt, t], com t do relogio de parede e dt do monotonico, lidos em
# instantes um pouco diferentes. No medidor real (78.591 linhas de 1 s) a folga entre linhas vizinhas fica em
# +-1,1 ms no p99,9 (mediana 0,3 us) e se compensa ao longo da janela (linha de base de 10 min: 0,9999994).
# 1e-4 aceita esse ruido e ainda recusa a falta de uma linha de 1 s numa janela de 5 min (3,3e-3).
TOL_COBERTURA = 1e-4
LIMIAR_DEGRAU_S = 0.5   # salto entre medidas vizinhas do deslocamento lido como degrau de relogio, e nao como deriva
COLUNAS_TSV = ("campanha", "execucao", "celula", "braco", "bloco", "n_nos", "janela", "t_ini_host_ns", "t_fim_host_ns", "duracao_s",
               "e_pkg_j", "e_pp0_j", "p_pkg_w", "p_pp0_w", "e_pkg_acima_base_j", "e_pp0_acima_base_j", "vm_vcpu_s",
               "host_cpu_s", "raiz_cpu_s", "cobertura", "deslocamento_s", "origem_deslocamento", "motivo")


class ErroUso(Exception):
    """Uso invalido, contrato violado ou saida existente: exit 2."""


def instante_ns(txt):
    """ns desde a epoca a partir de inteiro (ns) ou ISO 8601 (Z ou deslocamento; sem fuso = UTC)."""
    t = str(txt).strip()
    if t.lstrip("-").isdigit():
        return int(t)
    try:
        d = dt.datetime.fromisoformat(t.replace("Z", "+00:00"))
    except ValueError:
        raise ErroUso("instante invalido: %r (use ISO 8601 UTC ou ns)" % txt) from None
    if d.tzinfo is None:
        d = d.replace(tzinfo=dt.timezone.utc)
    seg = int(d.timestamp())
    return seg * 1_000_000_000 + d.microsecond * 1000


def _num(x):
    return None if x == "" else float(x)


def ler_host(caminhos):
    """Linhas do medidor ordenadas por t_epoch_ns: dicts com t_fim_ns, t_ini_ns e as colunas numericas."""
    out = []
    for c in caminhos:
        p = Path(c)
        if not p.is_file():
            raise ErroUso("CSV do hospedeiro ausente: %s" % p)
        with open(p, newline="", encoding="utf-8") as fh:
            r = csv.reader(fh)
            cab = next(r, [])
            if cab != CABECALHO_HOST:
                raise ErroUso("cabecalho do medidor inesperado em %s: %s" % (p, ",".join(cab)))
            for x in r:
                if not x:
                    continue
                if len(x) != len(CABECALHO_HOST):
                    raise ErroUso("linha do medidor com %d colunas em %s" % (len(x), p))
                d = dict(zip(CABECALHO_HOST, x))
                try:
                    t = int(d["t_epoch_ns"])
                    dts = float(d["dt_s"])
                    lin = {k: _num(d[k]) for k in ("de_pkg_j", "de_pp0_j", "vm_vcpu", "root_cpu_pct", "root_vps",
                                                   "host_cpu_pct", "host_ncpu")}
                except ValueError:
                    raise ErroUso("campo numerico invalido em %s: %s" % (p, x)) from None
                if dts <= 0:
                    continue   # primeira linha de um medidor reaberto no mesmo arquivo nao tem intervalo
                lin["t_fim_ns"] = t
                lin["t_ini_ns"] = t - int(round(dts * 1e9))
                out.append(lin)
    out.sort(key=lambda r: r["t_fim_ns"])
    return out


def integrar(linhas, a, b):
    """Integrais em [a, b) (ns): {"e_pkg_j", "e_pp0_j", "vm_vcpu_s", "host_cpu_s", "raiz_cpu_s", "cobertura",
    "cobertura_energia", "motivo"}. Cada linha distribui o seu valor uniformemente no proprio intervalo."""
    if b <= a:
        raise ErroUso("janela vazia ou invertida: [%d, %d)" % (a, b))
    soma = {"e_pkg_j": 0.0, "e_pp0_j": 0.0, "vm_vcpu_s": 0.0, "host_cpu_s": 0.0, "raiz_cpu_s": 0.0}
    falta = {k: False for k in soma}
    coberto = coberto_e = 0
    for r in linhas:
        ini, fim = r["t_ini_ns"], r["t_fim_ns"]
        sob = min(b, fim) - max(a, ini)
        if sob <= 0:
            continue
        frac = sob / (fim - ini)
        seg = sob / 1e9
        coberto += sob
        for k, col in (("e_pkg_j", "de_pkg_j"), ("e_pp0_j", "de_pp0_j")):
            if r[col] is None:
                falta[k] = True
            else:
                soma[k] += r[col] * frac
        if r["de_pkg_j"] is not None:
            coberto_e += sob
        if r["vm_vcpu"] is None:
            falta["vm_vcpu_s"] = True
        else:
            soma["vm_vcpu_s"] += r["vm_vcpu"] * seg
        if r["host_cpu_pct"] is None or r["host_ncpu"] is None:
            falta["host_cpu_s"] = True
        else:
            soma["host_cpu_s"] += r["host_cpu_pct"] / 100.0 * r["host_ncpu"] * seg
        if r["root_cpu_pct"] is None or r["root_vps"] is None:
            falta["raiz_cpu_s"] = True
        else:
            soma["raiz_cpu_s"] += r["root_cpu_pct"] / 100.0 * r["root_vps"] * seg
    cob = coberto / (b - a)
    out = {"cobertura": cob, "cobertura_energia": coberto_e / (b - a), "motivo": None}
    incompleta = cob < 1.0 - TOL_COBERTURA
    for k, v in soma.items():
        out[k] = None if (incompleta or falta[k]) else v
    if incompleta:
        out["motivo"] = "janela fora do medidor ou com lacuna (cobertura %.4f)" % cob
    elif any(falta.values()):
        out["motivo"] = "contador indisponivel ou que voltou: " + ",".join(k for k, f in falta.items() if f)
    return out


def linha_de_base(linhas, a, b):
    """Potencia media (W) do pacote e dos nucleos em [a, b) do hospedeiro; ErroUso sem cobertura total."""
    r = integrar(linhas, a, b)
    if r["e_pkg_j"] is None or r["e_pp0_j"] is None:
        raise ErroUso("linha de base sem medida completa: %s" % r["motivo"])
    dur = (b - a) / 1e9
    return {"t_ini_ns": a, "t_fim_ns": b, "duracao_s": dur, "p_pkg_w": r["e_pkg_j"] / dur,
            "p_pp0_w": r["e_pp0_j"] / dur, "vm_vcpu_media": None if r["vm_vcpu_s"] is None else r["vm_vcpu_s"] / dur,
            "host_cpu_media": None if r["host_cpu_s"] is None else r["host_cpu_s"] / dur}


def _execucao_json(d):
    p = Path(d) / "execucao.json"
    if not p.is_file():
        return None
    try:
        j = json.loads(p.read_text(encoding="utf-8"))
    except ValueError:
        raise ErroUso("execucao.json ilegivel: %s" % p) from None
    return j if isinstance(j, dict) else None


def janela_execucao(d, ej, modo="execucao"):
    """(t_ini_ns, t_fim_ns, origem) no relogio da VM."""
    if modo == "acoes":
        acoes = energia_proxy.ler_acoes_s3(Path(d) / "s3-acoes-rep-001.csv")
        if not acoes:
            raise ErroUso("s3-acoes sem acoes: %s" % d)
        return min(a[0] for a in acoes), max(a[1] for a in acoes) + 1, "acoes-s3"
    if ej is None:
        raise ErroUso("sem execucao.json: %s" % d)
    anc = ej.get("ancora_ms")
    origem_ini = "ancora_ms"
    if not isinstance(anc, int):
        anc, origem_ini = ej.get("lancamento_ms"), "lancamento_ms"
    if not isinstance(anc, int):
        raise ErroUso("execucao.json sem ancora_ms nem lancamento_ms: %s" % d)
    sinal = ej.get("sinal_fim_carga") if isinstance(ej.get("sinal_fim_carga"), dict) else {}
    jh4 = ej.get("janela_h4") if isinstance(ej.get("janela_h4"), dict) else {}
    if isinstance(sinal.get("recebido_ms"), int):
        fim, origem_fim = sinal["recebido_ms"] * 1_000_000, "sinal_fim_carga.recebido_ms"
    elif isinstance(jh4.get("fim_desde_ancora_s"), (int, float)) and origem_ini == "ancora_ms":
        fim, origem_fim = anc * 1_000_000 + int(round(jh4["fim_desde_ancora_s"] * 1e9)), \
            "ancora_ms+janela_h4.fim_desde_ancora_s"
    elif isinstance(ej.get("fim_utc"), str):
        fim, origem_fim = instante_ns(ej["fim_utc"]), "fim_utc"
    else:
        raise ErroUso("execucao.json sem fim da carga: %s" % d)
    return anc * 1_000_000, fim, origem_ini + ".." + origem_fim


def n_nos(ej):
    """Numero de nos da execucao: campo n_nos/nos do execucao.json, senao os itens de --servers do comando."""
    if not isinstance(ej, dict):
        return None
    for k in ("n_nos", "nos"):
        if isinstance(ej.get(k), int) and not isinstance(ej.get(k), bool):
            return ej[k]
    cmd = ej.get("comando")
    if isinstance(cmd, list) and "--servers" in cmd:
        i = cmd.index("--servers")
        if i + 1 < len(cmd):
            return len([x for x in str(cmd[i + 1]).split(",") if x.strip()])
    return None


def descobrir_execucoes(dirs):
    out = []
    for d in dirs:
        p = Path(d)
        if (p / "execucao.json").is_file() or (p / "s3-acoes-rep-001.csv").is_file():
            out.append(p)
        elif p.is_dir():
            out.extend(sorted(x for x in p.glob("exec-*") if x.is_dir()))
        else:
            raise ErroUso("pasta de execucao ausente: %s" % p)
    return out


def ler_deslocamentos(caminho):
    """[(t_host_ns, deslocamento_s)] do JSONL do deslocamento_relogio.py (t_host_epoch_ns, deslocamento_s = relogio
    da VM menos o do hospedeiro), ordenados pelo instante."""
    p = Path(caminho)
    if not p.is_file():
        raise ErroUso("JSONL de deslocamento ausente: %s" % p)
    out = []
    for n, txt in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
        if not txt.strip():
            continue
        try:
            o = json.loads(txt)
            out.append((int(o["t_host_epoch_ns"]), float(o["deslocamento_s"])))
        except (ValueError, KeyError, TypeError):
            raise ErroUso("linha %d invalida em %s" % (n, p)) from None
    if not out:
        raise ErroUso("JSONL de deslocamento sem medidas: %s" % p)
    out.sort()
    return out


def deslocamento_em(pontos, t_host_ns):
    """(deslocamento_s, origem) no instante t_host_ns (relogio do hospedeiro). Entre duas medidas, interpolacao
    linear (a deriva dos relogios e lenta, cerca de 19 ppm). Fora da faixa, a medida da ponta. Duas medidas
    vizinhas que diferem mais que LIMIAR_DEGRAU_S marcam um degrau de relogio (acerto do servico de hora do
    hospedeiro) em algum ponto do intervalo. Nesse caso vale a medida mais proxima no tempo, com origem
    "degrau-vizinho" (a janela que atravessa o degrau perde cobertura no medidor e fica sem energia)."""
    if t_host_ns <= pontos[0][0]:
        return pontos[0][1], "ponta"
    if t_host_ns >= pontos[-1][0]:
        return pontos[-1][1], "ponta"
    for (t0, d0), (t1, d1) in zip(pontos, pontos[1:]):
        if t0 <= t_host_ns <= t1:
            if abs(d1 - d0) > LIMIAR_DEGRAU_S:
                return (d0, "degrau-vizinho") if t_host_ns - t0 <= t1 - t_host_ns else (d1, "degrau-vizinho")
            if t1 == t0:
                return d0, "interpolado"
            return d0 + (d1 - d0) * (t_host_ns - t0) / (t1 - t0), "interpolado"
    raise ErroUso("instante fora das medidas de deslocamento: %d" % t_host_ns)   # nao alcancavel (pontos ordenados)


def deslocamento_execucao(pontos, t_vm_ns):
    """Deslocamento no inicio da janela (relogio da VM): o instante no hospedeiro e t_vm - deslocamento, entao o
    deslocamento e procurado duas vezes (a segunda ja no relogio do hospedeiro)."""
    d, _origem = deslocamento_em(pontos, t_vm_ns)
    return deslocamento_em(pontos, t_vm_ns - int(round(d * 1e9)))


def analisar(host_csvs, execucoes, deslocamento_s, base_ini, base_fim, janela="execucao", deslocamentos=None):
    """deslocamento_s: um valor para todas as execucoes; ou deslocamentos (ler_deslocamentos): um por execucao,
    no inicio da janela (deslocamento_s fica None)."""
    if (deslocamento_s is None) == (deslocamentos is None):
        raise ErroUso("de exatamente um entre deslocamento_s e deslocamentos")
    linhas = ler_host(host_csvs)
    if not linhas:
        raise ErroUso("CSV do hospedeiro sem linhas")
    base = linha_de_base(linhas, base_ini, base_fim)
    res = []
    for d in descobrir_execucoes(execucoes):
        ej = _execucao_json(d)
        # a campanha (pasta mae) entra na chave: as execucoes de cada N repetem os nomes (exec-0000-ASYNC-none-PD)
        item = {"campanha": d.parent.name, "execucao": d.name, "celula": (ej or {}).get("celula"),
                "braco": (ej or {}).get("braco"), "bloco": (ej or {}).get("bloco"), "n_nos": n_nos(ej),
                "janela": janela}
        try:
            a_vm, b_vm, origem = janela_execucao(d, ej, janela)
        except (ErroUso, energia_proxy.ErroUso) as e:
            item.update({"motivo": str(e)})
            res.append(item)
            continue
        if deslocamentos is None:
            desl, origem_desl = float(deslocamento_s), "fixo"
        else:
            desl, origem_desl = deslocamento_execucao(deslocamentos, a_vm)
        item.update({"deslocamento_s": desl, "origem_deslocamento": origem_desl})
        desl_ns = int(round(desl * 1e9))
        a, b = a_vm - desl_ns, b_vm - desl_ns
        r = integrar(linhas, a, b)
        dur = (b - a) / 1e9
        item.update({"origem_janela": origem, "t_ini_vm_ns": a_vm, "t_fim_vm_ns": b_vm, "t_ini_host_ns": a,
                     "t_fim_host_ns": b, "duracao_s": dur, "cobertura": r["cobertura"],
                     "cobertura_energia": r["cobertura_energia"], "motivo": r["motivo"]})
        for k in ("e_pkg_j", "e_pp0_j", "vm_vcpu_s", "host_cpu_s", "raiz_cpu_s"):
            item[k] = r[k]
        item["p_pkg_w"] = None if r["e_pkg_j"] is None else r["e_pkg_j"] / dur
        item["p_pp0_w"] = None if r["e_pp0_j"] is None else r["e_pp0_j"] / dur
        item["e_pkg_acima_base_j"] = None if r["e_pkg_j"] is None else r["e_pkg_j"] - base["p_pkg_w"] * dur
        item["e_pp0_acima_base_j"] = None if r["e_pp0_j"] is None else r["e_pp0_j"] - base["p_pp0_w"] * dur
        res.append(item)
    return {"esquema": ESQUEMA, "janela": janela,
            "deslocamento_vm_menos_host_s": None if deslocamento_s is None else float(deslocamento_s),
            "deslocamento_medidas": None if deslocamentos is None else {
                "n": len(deslocamentos), "t_ini_host_ns": deslocamentos[0][0], "t_fim_host_ns": deslocamentos[-1][0],
                "min_s": min(x[1] for x in deslocamentos), "max_s": max(x[1] for x in deslocamentos)},
            "linha_de_base": base, "host_csv": [str(Path(c).name) for c in host_csvs], "execucoes": res,
            "nota": "energia RAPL do pacote inteiro do hospedeiro (VM, raiz e demais processos); a linha de base "
                    "ociosa sai da diferenca acima_base; nenhuma separacao por no ou por conteiner"}


def tsv(resultado):
    linhas = ["\t".join(COLUNAS_TSV)]
    for e in resultado["execucoes"]:
        vals = []
        for c in COLUNAS_TSV:
            v = e.get(c)
            vals.append("" if v is None else ("%.6f" % v if isinstance(v, float) else str(v)))
        linhas.append("\t".join(vals))
    return "\n".join(linhas) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description="Energia RAPL e CPU do hospedeiro por execucao da VM.")
    ap.add_argument("--host", action="append", required=True)
    ap.add_argument("--execucoes", nargs="+", required=True)
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--deslocamento-s", type=float)
    g.add_argument("--deslocamento-jsonl")
    ap.add_argument("--base-inicio", required=True)
    ap.add_argument("--base-fim", required=True)
    ap.add_argument("--janela", choices=("execucao", "acoes"), default="execucao")
    ap.add_argument("--saida", required=True)
    ap.add_argument("--tsv")
    a = ap.parse_args(argv)
    try:
        for s in (a.saida, a.tsv):
            if s and Path(s).exists():
                raise ErroUso("saida ja existe (nunca sobrescreve): %s" % s)
        pontos = ler_deslocamentos(a.deslocamento_jsonl) if a.deslocamento_jsonl else None
        r = analisar(a.host, a.execucoes, a.deslocamento_s, instante_ns(a.base_inicio), instante_ns(a.base_fim),
                     a.janela, deslocamentos=pontos)
        with open(a.saida, "x", encoding="utf-8", newline="\n") as fh:
            json.dump(r, fh, indent=1, ensure_ascii=False, sort_keys=True)
            fh.write("\n")
        if a.tsv:
            with open(a.tsv, "x", encoding="utf-8", newline="\n") as fh:
                fh.write(tsv(r))
    except (ErroUso, energia_proxy.ErroUso, FileExistsError) as e:
        print("ERRO: %s" % e, file=sys.stderr)
        return 2
    print("energia do hospedeiro gravada em %s (%d execucoes)" % (a.saida, len(r["execucoes"])))
    return 0


if __name__ == "__main__":
    sys.exit(main())
