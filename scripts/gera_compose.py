"""Compose de N nos a partir do compose de 3 nos sem caches (campanha de escala).

So biblioteca padrao; roda com python3 -I.

  gera_compose.py --nos N --saida <arquivo> [--modelo <compose>] [--prop NOME=VALOR]...

Le o modelo (padrao cluster/podman-compose-sem-caches.yml, o compose da avaliacao oficial) e grava um compose com os
servicos isn1..isnN:
  - isn1 e copia do isn1 do modelo; isnK (K >= 2) e copia do isn2 do modelo (com o depends_on: [isn1]), com o nome
    (chave, container_name e hostname) trocado;
  - porta externa 11222 + (K - 1) no "ports" e no -Dinfinispan.hotrod.external-port do command;
  - -Djgroups.tcpping.initial_hosts=isn1[7800],...,isnN[7800] acrescentado ao fim do command de cada no (o
    cluster/jgroups-tcp.xml le ${jgroups.tcpping.initial_hosts:isn1[7800],isn2[7800],isn3[7800]}; com N = 3 o
    valor dado e igual ao padrao);
  - mesmas montagens, driver de log, healthcheck, environment, image e networks do modelo. As origens relativas dos
    volumes sao resolvidas contra o diretorio do modelo e gravadas como caminhos absolutos (o compose gerado mora
    na pasta da campanha, nao em cluster/).
Antes de gerar, confere que o modelo segue a regra: servicos isn1, isn2 e isn3, nessa ordem; o isn3 do modelo e
exatamente o isn2 derivado para K = 3 (senao a regra de copia nao vale para o modelo e o programa recusa, exit 2).
O compose gerado e relido pelo mesmo leitor e conferido (N servicos, portas e nomes unicos, initial_hosts completo).

--prop NOME=VALOR (repetivel): -DNOME=VALOR acrescentado
ao fim do command de cada no, depois do initial_hosts e na ordem dada (o server.sh da imagem passa os -D da linha de
comando a JVM, como o do initial_hosts). Uso: o compose do braco AF, com -Djgroups.fd_all3.timeout=... e
-Djgroups.fd_all3.interval=... (cluster/jgroups-tcp.xml le ${jgroups.fd_all3.timeout:40000} e
${jgroups.fd_all3.interval:8000}). NOME em [A-Za-z0-9_.-], VALOR em [A-Za-z0-9_.,:-] (sem espaco); nome repetido ou
ja posto pelo programa (infinispan.hotrod.external-port, jgroups.tcpping.initial_hosts) e recusado. As propriedades
vao numa linha a mais do cabecalho. Sem --prop, nada disso entra na saida.

Leitor e escritor de YAML proprios (subconjunto: mapas por indentacao, listas "- ", listas em fluxo JSON, escalares
simples ou entre aspas duplas; comentarios inteiros). Escalares de texto saem entre aspas duplas (JSON, que e YAML
valido); inteiros saem sem aspas.

Saida: o SHA-256 e o caminho do arquivo gravado (troca atomica). Exit: 0 ok; 2 uso ou modelo fora da regra.
"""
import argparse
import copy
import hashlib
import json
import os
import re
import sys
from pathlib import Path

AQUI = Path(__file__).resolve().parent
MODELO_PADRAO = AQUI.parent / "cluster" / "podman-compose-sem-caches.yml"
PORTA_BASE = 11222                 # porta Hot Rod/REST do isn1 no host (modelo, servico isn1)
PORTA_INTERNA = 11222              # porta do servidor dentro do conteiner
PORTA_JGROUPS = 7800               # TCP do JGroups (cluster/jgroups-tcp.xml, TCPPING initial_hosts)
PROP_PORTA = "-Dinfinispan.hotrod.external-port="
PROP_HOSTS = "-Djgroups.tcpping.initial_hosts="
NOS_MODELO = ("isn1", "isn2", "isn3")
PROP_RE = re.compile(r"^([A-Za-z0-9_.-]+)=([A-Za-z0-9_.,:-]+)$")   # --prop NOME=VALOR
PROPS_DO_PROGRAMA = (PROP_PORTA[2:-1], PROP_HOSTS[2:-1])           # postas pelo proprio programa


class ErroUso(Exception):
    pass


# ------------------------------------------------------------------ leitor (subconjunto de YAML)
def _escalar(txt, n):
    t = txt.strip()
    if not t:
        raise ErroUso("linha %d: valor vazio" % n)
    if t[0] in "[{\"":
        try:
            return json.loads(t)
        except ValueError as e:
            raise ErroUso("linha %d: valor em fluxo/aspas fora do subconjunto JSON (%s): %r" % (n, e, t))
    if t[0] in "'&*!|>%@`":
        raise ErroUso("linha %d: construcao de YAML fora do subconjunto: %r" % (n, t))
    if re.fullmatch(r"-?[0-9]+", t):
        return int(t)
    if t in ("true", "false"):
        return t == "true"
    if t in ("null", "~"):
        return None
    return t


def _linhas(texto):
    out = []
    for n, bruta in enumerate(texto.replace("\r", "").split("\n"), start=1):
        if "\t" in bruta:
            raise ErroUso("linha %d: tabulacao (fora do subconjunto)" % n)
        s = bruta.strip()
        if not s or s.startswith("#"):
            continue
        out.append((len(bruta) - len(bruta.lstrip(" ")), s, n))
    return out


def _bloco(linhas, i, ind):
    """(valor, proximo i) do bloco que comeca em linhas[i] com indentacao ind."""
    if linhas[i][1].startswith("- ") or linhas[i][1] == "-":
        lista = []
        while i < len(linhas) and linhas[i][0] == ind and linhas[i][1].startswith("-"):
            _ind, s, n = linhas[i]
            if s == "-" or not s.startswith("- "):
                raise ErroUso("linha %d: item de lista vazio ou aninhado (fora do subconjunto)" % n)
            lista.append(_escalar(s[2:], n))
            i += 1
        return lista, i
    mapa = {}
    while i < len(linhas) and linhas[i][0] == ind:
        _ind, s, n = linhas[i]
        if s.startswith("-"):
            raise ErroUso("linha %d: item de lista no meio de um mapa" % n)
        m = re.fullmatch(r"([A-Za-z0-9_.-]+):(?:\s+(.*))?", s)
        if not m:
            raise ErroUso("linha %d: esperado 'chave: valor' ou 'chave:': %r" % (n, s))
        k, v = m.group(1), m.group(2)
        if k in mapa:
            raise ErroUso("linha %d: chave repetida %r" % (n, k))
        i += 1
        if v is not None and v.strip():
            mapa[k] = _escalar(v, n)
        elif i < len(linhas) and linhas[i][0] > ind:
            mapa[k], i = _bloco(linhas, i, linhas[i][0])
        else:
            mapa[k] = None
    if i < len(linhas) and linhas[i][0] > ind:
        raise ErroUso("linha %d: indentacao inesperada" % linhas[i][2])
    return mapa, i


def ler_yaml(texto):
    """O documento (mapa) do subconjunto de YAML deste compose; ErroUso fora dele."""
    linhas = _linhas(texto)
    if not linhas:
        raise ErroUso("documento vazio")
    if linhas[0][0] != 0:
        raise ErroUso("linha %d: o documento deve comecar na coluna 0" % linhas[0][2])
    doc, i = _bloco(linhas, 0, 0)
    if i != len(linhas) or not isinstance(doc, dict):
        raise ErroUso("documento fora do subconjunto (mapa na raiz)")
    return doc


# ------------------------------------------------------------------ escritor
def _txt(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if v is None:
        return "null"
    if isinstance(v, int):
        return str(v)
    return json.dumps(v, ensure_ascii=False)


def _emitir(v, ind, out, entre=False):
    for j, (k, x) in enumerate(v.items()):
        if entre and j:
            out.append("")   # uma linha em branco entre os servicos, como no modelo
        if isinstance(x, dict):
            out.append("%s%s:" % (" " * ind, k))
            _emitir(x, ind + 2, out, entre=(ind == 0 and k == "services"))
        elif isinstance(x, list):
            if k in ("command", "test"):   # como no modelo: em fluxo, uma linha
                out.append("%s%s: [%s]" % (" " * ind, k, ", ".join(_txt(y) for y in x)))
            else:
                out.append("%s%s:" % (" " * ind, k))
                out.extend("%s- %s" % (" " * (ind + 2), _txt(y)) for y in x)
        else:
            out.append("%s%s: %s" % (" " * ind, k, _txt(x)))


def escrever_yaml(doc, cabecalho):
    out = ["# " + l if l else "#" for l in cabecalho]
    for k, x in doc.items():
        out.append("")
        _emitir({k: x}, 0, out)
    return "\n".join(out) + "\n"


# ------------------------------------------------------------------ regra de copia
def porta_de(k):
    return PORTA_BASE + (k - 1)


def hosts_de(n):
    return ",".join("isn%d[%d]" % (k, PORTA_JGROUPS) for k in range(1, n + 1))


def _trocar_porta(cmd, k, nome):
    vistos = [c for c in cmd if isinstance(c, str) and c.startswith(PROP_PORTA)]
    if len(vistos) != 1:
        raise ErroUso("command de %s sem exatamente um %s" % (nome, PROP_PORTA))
    return [PROP_PORTA + str(porta_de(k)) if isinstance(c, str) and c.startswith(PROP_PORTA) else c for c in cmd]


def derivar(base, k):
    """O servico isnK a partir de base (isn1 do modelo para K = 1, isn2 para K >= 2), sem o initial_hosts."""
    s = copy.deepcopy(base)
    nome = "isn%d" % k
    for campo in ("container_name", "hostname"):
        if campo not in s:
            raise ErroUso("servico do modelo sem %s" % campo)
        s[campo] = nome
    if not isinstance(s.get("command"), list):
        raise ErroUso("servico do modelo sem command em lista")
    s["command"] = _trocar_porta(s["command"], k, nome)
    portas = s.get("ports")
    if not (isinstance(portas, list) and len(portas) == 1 and isinstance(portas[0], str)
            and portas[0].endswith(":%d" % PORTA_INTERNA)):
        raise ErroUso("servico do modelo com ports diferente de [\"<externa>:%d\"]" % PORTA_INTERNA)
    s["ports"] = ["%d:%d" % (porta_de(k), PORTA_INTERNA)]
    return s


def conferir_modelo(doc):
    """Os tres servicos do modelo seguem a regra de copia; devolve (isn1, isn2)."""
    sv = doc.get("services")
    if not isinstance(sv, dict) or tuple(sv) != NOS_MODELO:
        raise ErroUso("o modelo deve ter os servicos %s, nessa ordem (tem %s)"
                      % (", ".join(NOS_MODELO), ", ".join(sv) if isinstance(sv, dict) else "nenhum"))
    for k, nome in enumerate(NOS_MODELO, start=1):
        if derivar(sv[nome], k) != sv[nome]:
            raise ErroUso("%s do modelo fora da regra de nome e porta (porta externa %d)" % (nome, porta_de(k)))
    if derivar(sv["isn2"], 3) != sv["isn3"]:
        raise ErroUso("o isn3 do modelo nao e o isn2 com nome e porta trocados: a regra de copia nao vale para ele")
    if any(PROP_HOSTS in str(c) for s in sv.values() for c in s["command"]):
        raise ErroUso("o modelo ja traz %s no command" % PROP_HOSTS)
    if "depends_on" in sv["isn1"] or sv["isn2"].get("depends_on") != ["isn1"]:
        raise ErroUso("o modelo deve ter isn1 sem depends_on e isn2 com depends_on: [isn1]")
    return sv["isn1"], sv["isn2"]


def absolutizar(servico, dir_modelo):
    """Origens relativas dos volumes ("./x:/y[:ro]", "../x:/y") resolvidas contra o diretorio do modelo."""
    vs = servico.get("volumes")
    if vs is None:
        return servico
    out = []
    for v in vs:
        if not isinstance(v, str) or ":" not in v:
            raise ErroUso("volume fora do formato origem:destino[:modo]: %r" % (v,))
        origem, resto = v.split(":", 1)
        if origem.startswith("./") or origem.startswith("../"):
            origem = Path(os.path.normpath(str(Path(dir_modelo) / origem))).as_posix()
        out.append("%s:%s" % (origem, resto))
    servico["volumes"] = out
    return servico


def ler_props(lista):
    """[(nome, valor)] de --prop NOME=VALOR, na ordem dada; ErroUso fora da forma, repetido ou do programa."""
    out, vistos = [], set()
    for txt in lista or []:
        m = PROP_RE.match(txt)
        if not m:
            raise ErroUso("--prop deve ser NOME=VALOR (NOME em [A-Za-z0-9_.-], VALOR em [A-Za-z0-9_.,:-]): %r" % txt)
        nome, valor = m.group(1), m.group(2)
        if nome in PROPS_DO_PROGRAMA:
            raise ErroUso("--prop %s: posta pelo proprio programa" % nome)
        if nome in vistos:
            raise ErroUso("--prop %s repetida" % nome)
        vistos.add(nome)
        out.append((nome, valor))
    return out


def gerar(doc_modelo, n, dir_modelo, props=()):
    if isinstance(n, bool) or not isinstance(n, int) or n < 2:
        raise ErroUso("--nos deve ser inteiro >= 2: %r" % (n,))
    isn1, isn2 = conferir_modelo(doc_modelo)
    doc = {k: copy.deepcopy(v) for k, v in doc_modelo.items() if k != "services"}
    servicos = {}
    for k in range(1, n + 1):
        s = absolutizar(derivar(isn1 if k == 1 else isn2, k), dir_modelo)
        s["command"] = s["command"] + [PROP_HOSTS + hosts_de(n)] + ["-D%s=%s" % nv for nv in props]
        servicos["isn%d" % k] = s
    # a chave services fica na posicao do modelo
    out = {}
    for k in doc_modelo:
        out[k] = servicos if k == "services" else doc[k]
    return out


def conferir_gerado(doc, n, props=()):
    """Releitura: N servicos isn1..isnN, portas e nomes unicos, initial_hosts completo em todos, e as --prop no fim."""
    sv = doc.get("services") or {}
    nomes = ["isn%d" % k for k in range(1, n + 1)]
    if list(sv) != nomes:
        raise ErroUso("compose gerado com servicos %s (esperado %s)" % (list(sv), nomes))
    portas = [s["ports"][0].split(":")[0] for s in sv.values()]
    if len(set(portas)) != n or len({s["container_name"] for s in sv.values()}) != n:
        raise ErroUso("compose gerado com portas ou nomes repetidos")
    k = len(props)
    for nome, s in sv.items():
        if s["command"][-1 - k] != PROP_HOSTS + hosts_de(n):
            raise ErroUso("command de %s sem o initial_hosts completo" % nome)
        if k and s["command"][-k:] != ["-D%s=%s" % nv for nv in props]:
            raise ErroUso("command de %s sem as --prop no fim" % nome)


def main(argv):
    ap = argparse.ArgumentParser(prog="gera_compose.py")
    ap.add_argument("--nos", type=int, required=True)
    ap.add_argument("--saida", required=True)
    ap.add_argument("--modelo", default=str(MODELO_PADRAO))
    ap.add_argument("--prop", action="append", default=[])   # -DNOME=VALOR no fim do command de cada no
    try:
        a = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    try:
        modelo = Path(a.modelo).resolve()
        if not modelo.is_file():
            raise ErroUso("modelo ausente: %s" % modelo)
        bruto = modelo.read_bytes()
        props = ler_props(a.prop)
        doc = gerar(ler_yaml(bruto.decode("utf-8")), a.nos, modelo.parent, props)
        cab = ["GERADO por scripts/gera_compose.py --nos %d (campanha de escala); nao editar." % a.nos,
               "Modelo: %s (SHA-256 %s)." % (modelo.as_posix(), hashlib.sha256(bruto).hexdigest()),
               "isn1 = isn1 do modelo; isn2..isn%d = isn2 do modelo com nome e porta trocados; porta externa"
               % a.nos,
               "11222 + (K - 1); %s<isn1..isn%d> no command; volumes com a origem absoluta." % (PROP_HOSTS, a.nos)]
        if props:   # so com --prop
            cab.append("--prop (depois do initial_hosts, no command de cada no): %s."
                       % " ".join("-D%s=%s" % nv for nv in props))
        texto = escrever_yaml(doc, cab)
        conferir_gerado(ler_yaml(texto), a.nos, props)
        dados = texto.encode("utf-8")
        saida = Path(a.saida)
        saida.parent.mkdir(parents=True, exist_ok=True)
        tmp = saida.with_name(saida.name + ".tmp")
        tmp.write_bytes(dados)
        os.replace(tmp, saida)
        print("%s  %s" % (hashlib.sha256(dados).hexdigest(), saida))
        return 0
    except ErroUso as e:
        print("Erro: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
