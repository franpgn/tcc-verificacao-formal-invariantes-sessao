"""Campanha de escala do controlador: JSON de parametros e matriz de um N.

So biblioteca padrao; roda com python3 -I.

  gera_campanha_escala.py --base <campanha-s3-avaliacao.json> --base-sha256 <hex> --nos N
      --celulas <spec-escala> --ordem-seed S --rotulo-carga <rotulo> --saida-dir <dir>
      [--carga NOME=VALOR --carga-origem NOME=TEXTO]... [--sufixo <nome>] [--levas 0-2,3-4]
      [--provisorio <texto>]... [--nota <texto>]...
      [--campanha <nome>] [--data DD/MM/AAAA] [--nos-origem <texto>]
      [--parametro NOME=VALOR --parametro-origem NOME=TEXTO]...

Le o JSON de parametros da avaliacao oficial (esquema campanha-s3/2) e grava, em <dir>:
  campanha-escala-N<N>[-<sufixo>].json  o mesmo arquivo com, e so com, estas mudancas no bloco parametros:
      - "nos" (novo, primeiro): N, com a origem;
      - f1_no e f3_no = isn2; f2_no e f4_no = isn3 com N >= 3 e isn2 com N = 2 (regra da campanha), com a origem;
      - cada --carga NOME=VALOR (um parametro s3_* da carga, ou "usuarios"), com a origem de --carga-origem NOME=...:
        "usuarios" entra no lugar do s3_users (o conferidor o passa ao programa como --s3-users); um s3_* que a base
        tem muda de valor e de origem no mesmo lugar; um s3_* que a base nao tem entra no fim. Nenhum outro muda;
    "carga" (campo de topo) e o --rotulo-carga ("L+", "reciprocidade"), que o orquestrador grava no execucao.json
    para a analise; "versao" diz de onde deriva, e o bloco "escala" (fora de parametros, so registro) traz a carga
    mudada, a matriz (o comando que a gera, o SHA-256, as sementes e a contagem por leva de blocos) e o que ainda e
    provisorio;
  matriz-escala-N<N>[-<sufixo>].tsv     campanha_s3_matriz.py gerar --modo escala --nucleo <spec-escala>
      --ordem-seed S --s0 900000+1000*N --passo-semente 100 --i0 0 --b0 0 (semente 900 000 + 1 000 N + 100 bloco:
      nao colide com as da avaliacao oficial, 800 000 + 100 bloco, e o mesmo bloco de duas campanhas do mesmo N tem
      a mesma semente).
O JSON gravado e conferido pelo campanha_s3_conferir.py parametros (com a sonda de replay, como na avaliacao) e a
matriz pelo pareamento. Aviso (stderr) se algum bloco da matriz levar a semente para a faixa de N + 1
(>= 900 000 + 1 000 (N + 1)): as reposicoes usam o proximo bloco livre.

Opcoes da regravacao do logout, que nao mudam a saida da escala quando ausentes:
  --campanha <nome>     prefixo dos arquivos e do rotulo (padrao "escala"): campanha-<nome>-N<N>.json e
                        matriz-<nome>-N<N>.tsv, com o comando registrado gravando em cluster/<nome>/;
  --data DD/MM/AAAA     data da versao (padrao 13/11/2026, a da campanha de escala; a regra das sementes e a dos
                        nos-alvo continuam com 13/11/2026);
  --nos-origem <texto>  origem do campo nos (no lugar da da escala; o "compose gerado por ..." vem depois);
  --parametro NOME=VALOR com --parametro-origem NOME=TEXTO: numero da campanha fora da carga (por exemplo
                        regravar_logout_ms e sonda_persistencia_ms), que a base nao tem; entra no fim do bloco
                        parametros e em "escala"."parametros" (registro). O conferidor recusa nome desconhecido.

Saida: o SHA-256 dos dois arquivos. Exit: 0 ok; 2 uso ou recusa de uma conferencia.
"""
import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

AQUI = Path(__file__).resolve().parent
SEMENTE_BASE, SEMENTE_POR_N, PASSO = 900000, 1000, 100   # 900 000 + 1 000 N + 100 bloco
T_ENC_PIOR_S = "21"   # o do orquestrador (run-campanha-s3.sh, T_ENC_PIOR_S), so para a conferencia do teto
DATA = "13/11/2026"


class ErroUso(Exception):
    pass


def alvos(n):
    """Nos-alvo da campanha: F1 e F3 em isn2; F2 e F4 em isn3 com N >= 3, em isn2 com N = 2."""
    rede = "isn3" if n >= 3 else "isn2"
    return {"f1_no": "isn2", "f3_no": "isn2", "f2_no": rede, "f4_no": rede}


def numero(txt):
    """int se for inteiro, senao float (o conferidor confere tipo e faixa de cada um)."""
    try:
        return int(txt)
    except ValueError:
        return float(txt)


def derivar(base, base_sha, n, carga, rotulo, info, rotulo_carga, data=DATA, nos_origem=None, extra=None):
    """carga: {nome: (valor, origem)}; "usuarios" substitui o s3_users da base. extra: {nome: (valor, origem)} dos
    numeros fora da carga (regravacao do logout), no fim do bloco parametros."""
    extra = extra or {}
    ps = base.get("parametros")
    if base.get("esquema") != "campanha-s3/2" or not isinstance(ps, dict):
        raise ErroUso("a base deve ser campanha-s3/2 com o bloco parametros")
    if "s3_users" not in ps or "usuarios" in ps or "nos" in ps:
        raise ErroUso("a base deve trazer s3_users e nao trazer usuarios nem nos (e a avaliacao oficial?)")
    for k in carga:
        if k != "usuarios" and not k.startswith("s3_"):
            raise ErroUso("--carga %s: so usuarios ou um s3_* da carga" % k)
    for k in extra:
        if k in ps or k in ("usuarios", "nos") or k.startswith("s3_") or k in carga:
            raise ErroUso("--parametro %s: so um numero que a base nao tem, fora da carga (use --carga)" % k)
    regra = ("regra da campanha de escala (%s): F1 e F3 em isn2; F2 e F4 em isn3 com N >= 3 e em isn2 "
             "com N = 2" % DATA)
    orig_nos = nos_origem or "campanha de escala (%s): clusters de 2, 3, 4, 8 e 10 nos" % DATA
    novo = {"nos": {"valor": n, "origem": "%s; compose gerado por scripts/gera_compose.py --nos %d" % (orig_nos, n)}}
    for k, v in ps.items():
        if k == "s3_users" and "usuarios" in carga:
            novo["usuarios"] = {"valor": carga["usuarios"][0], "origem": carga["usuarios"][1]}
        elif k in carga:
            novo[k] = {"valor": carga[k][0], "origem": carga[k][1]}
        elif k in alvos(n):
            novo[k] = {"valor": alvos(n)[k], "origem": "%s (avaliacao oficial: %s, %s)" % (regra, v["valor"],
                                                                                          v["origem"])}
        else:
            novo[k] = v
    for k, (x, o) in carga.items():
        if k != "usuarios" and k not in ps:
            novo[k] = {"valor": x, "origem": o}
    for k, (x, o) in extra.items():
        novo[k] = {"valor": x, "origem": o}
    return {"esquema": base["esquema"],
            "versao": "%s (derivada de campanha-s3-avaliacao.json %s; %s)" % (rotulo, base_sha[:16], data),
            "carga": rotulo_carga,
            "escala": info,
            "parametros": novo}


def contagem(tsv_txt):
    linhas = [l.split("\t") for l in tsv_txt.replace("\r", "").split("\n")[1:] if l]
    por_bloco = {}
    for x in linhas:
        por_bloco[int(x[8])] = por_bloco.get(int(x[8]), 0) + 1
    return por_bloco


def pares(lista, opcao):
    out = {}
    for item in lista:
        k, sep, v = item.partition("=")
        if not sep or not k or not v.strip():
            raise ErroUso("%s espera NOME=VALOR: %r" % (opcao, item))
        if k in out:
            raise ErroUso("%s %s repetido" % (opcao, k))
        out[k] = v
    return out


def main(argv):
    ap = argparse.ArgumentParser(prog="gera_campanha_escala.py")
    ap.add_argument("--base", required=True)
    ap.add_argument("--base-sha256", required=True)
    ap.add_argument("--nos", type=int, required=True)
    ap.add_argument("--celulas", required=True)
    ap.add_argument("--ordem-seed", type=int, required=True)
    ap.add_argument("--rotulo-carga", required=True)   # campo de topo "carga" (L+, reciprocidade) para a analise
    ap.add_argument("--carga", action="append", default=[])          # NOME=VALOR
    ap.add_argument("--carga-origem", action="append", default=[])   # NOME=TEXTO (obrigatoria para cada --carga)
    ap.add_argument("--sufixo", default="")
    ap.add_argument("--levas", default="0-2,3-4")   # so para a contagem registrada
    ap.add_argument("--saida-dir", required=True)
    ap.add_argument("--provisorio", action="append", default=[])   # o que ainda falta decidir (registro)
    ap.add_argument("--nota", action="append", default=[])         # registro (por exemplo, um padrao do programa)
    # regravacao do logout: nome da campanha, data da versao, origem do nos e numeros fora da carga
    ap.add_argument("--campanha", default="escala")
    ap.add_argument("--data", default=DATA)
    ap.add_argument("--nos-origem")
    ap.add_argument("--parametro", action="append", default=[])          # NOME=VALOR
    ap.add_argument("--parametro-origem", action="append", default=[])   # NOME=TEXTO (obrigatoria para cada um)
    try:
        a = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    try:
        if a.nos < 2:
            raise ErroUso("--nos deve ser >= 2")
        if a.sufixo and not a.sufixo.replace("-", "").isalnum():
            raise ErroUso("--sufixo so com letras, digitos e '-'")
        valores, origens = pares(a.carga, "--carga"), pares(a.carga_origem, "--carga-origem")
        if set(valores) != set(origens):
            raise ErroUso("cada --carga precisa da sua --carga-origem (e so ela): %s x %s"
                          % (sorted(valores), sorted(origens)))
        carga = {k: (numero(v), origens[k]) for k, v in valores.items()}
        if not re.fullmatch(r"[a-z][a-z0-9-]*", a.campanha):
            raise ErroUso("--campanha so com letras minusculas, digitos e '-': %r" % a.campanha)
        if not re.fullmatch(r"[0-3][0-9]/[01][0-9]/20[0-9][0-9]", a.data):
            raise ErroUso("--data deve ser DD/MM/AAAA: %r" % a.data)
        pvals, porig = pares(a.parametro, "--parametro"), pares(a.parametro_origem, "--parametro-origem")
        if set(pvals) != set(porig):
            raise ErroUso("cada --parametro precisa da sua --parametro-origem (e so ela): %s x %s"
                          % (sorted(pvals), sorted(porig)))
        extra = {k: (numero(v), porig[k]) for k, v in pvals.items()}
        bruto = Path(a.base).read_bytes()
        sha = hashlib.sha256(bruto).hexdigest()
        if sha != a.base_sha256:
            raise ErroUso("SHA-256 da base (%s) difere do dado" % sha)
        d = Path(a.saida_dir)
        d.mkdir(parents=True, exist_ok=True)
        rotulo = "%s-N%d%s" % (a.campanha, a.nos, "-" + a.sufixo if a.sufixo else "")
        s0 = SEMENTE_BASE + SEMENTE_POR_N * a.nos
        mtz = d / ("matriz-%s.tsv" % rotulo)
        cmd = ["scripts/campanha_s3_matriz.py", "gerar", "--modo", "escala", "--nucleo", a.celulas,
               "--ordem-seed", str(a.ordem_seed), "--s0", str(s0), "--passo-semente", str(PASSO), "--i0", "0",
               "--b0", "0", "--saida", "cluster/%s/%s" % (a.campanha, mtz.name)]
        r = subprocess.run([sys.executable, "-I", str(AQUI / "campanha_s3_matriz.py")] + cmd[1:-1] + [str(mtz)],
                           capture_output=True, text=True)
        if r.returncode != 0:
            raise ErroUso("campanha_s3_matriz.py saiu com %d: %s" % (r.returncode, r.stderr.strip()))
        r = subprocess.run([sys.executable, "-I", str(AQUI / "campanha_s3_conferir.py"), "pareamento", "--matriz",
                            str(mtz)], capture_output=True, text=True)
        if r.returncode != 0:
            raise ErroUso("pareamento da matriz recusado: %s" % r.stderr.strip())
        txt = mtz.read_text(encoding="ascii")
        por_bloco = contagem(txt)
        teto = SEMENTE_BASE + SEMENTE_POR_N * (a.nos + 1)
        if s0 + PASSO * max(por_bloco) >= teto:
            print("Aviso: o bloco %d leva a semente a %d, na faixa de N + 1 (>= %d)" % (max(por_bloco), s0 + PASSO *
                  max(por_bloco), teto), file=sys.stderr)
        levas = {}
        for lv in a.levas.split(","):
            ini, _, fim = lv.partition("-")
            ini, fim = int(ini), int(fim or ini)
            levas[lv] = sum(c for b, c in por_bloco.items() if ini <= b <= fim)
        info = {"carga": {k: v for k, (v, _o) in carga.items()},
                "matriz": {"arquivo": mtz.name, "sha256": hashlib.sha256(txt.encode("ascii")).hexdigest(),
                           "comando": "python3 -I " + " ".join(cmd[:5]) + " '%s' " % a.celulas + " ".join(cmd[6:]),
                           "ordem_seed": a.ordem_seed, "s0": s0, "passo_semente": PASSO,
                           "semente": "900000 + 1000 * nos + 100 * bloco (%s)" % DATA,
                           "blocos": sorted(por_bloco), "execucoes_por_bloco": {str(b): c for b, c in
                                                                                sorted(por_bloco.items())},
                           "execucoes_por_leva": levas},
                "orquestrador": "scripts/run-campanha-s3.sh --fase nucleo --blocos <leva> (a mesma matriz e a "
                                "mesma --saida em todas as levas)",
                "derivada_de": {"arquivo": Path(a.base).name, "sha256": sha},
                "provisorio": a.provisorio, "notas": a.nota}
        if extra:   # regravacao do logout: registro dos numeros fora da carga, so quando existem
            info["parametros"] = {k: v for k, (v, _o) in extra.items()}
        obj = derivar(json.loads(bruto.decode("utf-8")), sha, a.nos, carga, rotulo, info, a.rotulo_carga, a.data,
                      a.nos_origem, extra)
        js = d / ("campanha-%s.json" % rotulo)
        dados = (json.dumps(obj, indent=1, ensure_ascii=False) + "\n").encode("utf-8")
        js.write_bytes(dados)
        r = subprocess.run([sys.executable, "-I", str(AQUI / "campanha_s3_conferir.py"), "parametros", "--arquivo",
                            str(js), "--t-enc-pior-s", T_ENC_PIOR_S, "--sonda-replay"], capture_output=True, text=True)
        if r.returncode != 0:
            js.unlink()
            raise ErroUso("parametros recusados pelo conferidor: %s" % r.stderr.strip())
        print("%s  %s" % (hashlib.sha256(dados).hexdigest(), js))
        print("%s  %s" % (info["matriz"]["sha256"], mtz))
        return 0
    except (ErroUso, OSError, ValueError) as e:
        print("Erro: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
