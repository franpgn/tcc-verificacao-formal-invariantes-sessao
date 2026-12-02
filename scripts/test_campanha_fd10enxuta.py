"""Testes da campanha "detector ajustado + regravacao enxuta".

- campanha_s3_conferir.py parametros: fd_all3_timeout_ms e fd_all3_interval_ms opcionais (inteiros > 0 com origem, os
  dois ou nenhum, interval < timeout), impressos depois dos da regravacao; meta --regravacao-modo (enxuta no AE,
  ausente ou completa no AR; so com --regravacao <ms>); vista-particao (primeira ISPN000094 com menos de N membros
  depois do start, por no); pareamento com AF e AE na familia A1.
- campanha_s3_matriz.py: AF (off) e AE (active) na familia A1, a1 nos dois, no fim da ordem canonica dos bracos.
- gera_compose.py --prop: -DNOME=VALOR no fim do command de cada no, depois do initial_hosts; sem --prop, o compose
  nao ganha propriedades; recusas.
- cluster/jgroups-tcp.xml: FD_ALL3 com timeout e interval por propriedade e os padroes do JGroups 5.3.16.
- cluster/fd10enxuta: dois JSON (os da regravacao do mesmo N mais fd_all3_*), duas matrizes (AD, AF, AL e AE; sementes
  da regravacao nos mesmos blocos; 24 execucoes), controladores identicos aos da regravacao, agenda e SHA256SUMS; o
  gera-campanhas.sh refeito numa copia sai igual, byte a byte.

Uso: python -I scripts/test_campanha_fd10enxuta.py
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

AQUI = Path(__file__).resolve().parent
RAIZ = AQUI.parent
ESCALA = RAIZ / "cluster" / "escala"
REGRAVACAO = RAIZ / "cluster" / "regravacao"
FDENX = RAIZ / "cluster" / "fd10enxuta"
MODELO = RAIZ / "cluster" / "podman-compose-sem-caches.yml"
sys.path.insert(0, str(AQUI))
import campanha_s3_matriz as cm  # noqa: E402
import gera_compose as gc  # noqa: E402

EXTRA = ("--t-enc-pior-s", "21")
NS = (3, 4)
BASH = shutil.which("bash")


def py(script, *args):
    r = subprocess.run([sys.executable, "-I", str(AQUI / script)] + list(args), capture_output=True, text=True)
    return r.returncode, r.stdout, r.stderr


def conferir(*a):
    return py("campanha_s3_conferir.py", *a)


def escrever(d, nome, obj):
    p = Path(d) / nome
    p.write_text(obj if isinstance(obj, str) else json.dumps(obj), encoding="utf-8")
    return p


def base(**muda):
    v = {"duracao_s": 300, "warmup_min_s": 30, "inj_offset_s": 49, "f1_no": "isn2", "f1_dur_s": 60,
         "f2_no": "isn3", "f2_dur_s": 90, "f4_no": "isn3", "f4_severidade": "N3", "f4_direcao": "both",
         "f4_dur_s": 90, "hotrod_timeout_ms": 2000, "convergencia_teto_s": 600, "convergencia_periodo_s": 5,
         "w_recovery_s": 161, "religamento_prazo_s": 180, "exec_teto_s": 1300, "encerramento_folga_s": 2,
         "volume_exec_mb": 200}
    v.update(muda)
    return {"esquema": "campanha-s3/1", "versao": "teste",
            "parametros": {k: {"valor": x, "origem": "teste"} for k, x in v.items() if x is not None}}


def saida_dict(out):
    return [tuple(l.split("\t")) for l in out.strip().split("\n")]


def ler_tsv(p):
    ls = Path(p).read_text(encoding="ascii").split("\n")
    cab = ls[0].split("\t")
    return cab, [dict(zip(cab, l.split("\t"))) for l in ls[1:] if l]


def sums(d):
    out = {}
    for l in (Path(d) / "SHA256SUMS").read_text(encoding="ascii").splitlines():
        h, nome = l.split("  ", 1)
        out[nome] = h
    return out


# ------------------------------------------------------------------ conferidor: parametros do detector
class ParametrosDoDetector(unittest.TestCase):
    def test_presentes_depois_da_regravacao(self):
        with tempfile.TemporaryDirectory() as d:
            p = escrever(d, "p.json", base(regravar_logout_ms=15000, sonda_persistencia_ms=1000,
                                           fd_all3_timeout_ms=10000, fd_all3_interval_ms=2000))
            rc, out, err = conferir("parametros", *EXTRA, "--arquivo", str(p))
            self.assertEqual(0, rc, err)
            self.assertEqual([("regravar_logout_ms", "15000"), ("sonda_persistencia_ms", "1000"),
                              ("fd_all3_timeout_ms", "10000"), ("fd_all3_interval_ms", "2000")], saida_dict(out)[-4:])

    def test_ausentes_saida_de_antes(self):
        with tempfile.TemporaryDirectory() as d:
            rc, out, err = conferir("parametros", *EXTRA, "--arquivo", str(escrever(d, "p.json", base())))
            self.assertEqual(0, rc, err)
            self.assertNotIn("fd_all3", out)

    def test_recusas(self):
        casos = [
            (dict(fd_all3_timeout_ms=10000), "vao juntos"),
            (dict(fd_all3_interval_ms=2000), "vao juntos"),
            (dict(fd_all3_timeout_ms=2000, fd_all3_interval_ms=2000), "menor que"),
            (dict(fd_all3_timeout_ms=10000, fd_all3_interval_ms=0), "inteiro >= 1"),
            (dict(fd_all3_timeout_ms=10000.5, fd_all3_interval_ms=2000), "inteiro"),
            (dict(fd_all3_timeout_ms="10000", fd_all3_interval_ms=2000), "inteiro"),
        ]
        for muda, msg in casos:
            with self.subTest(muda=muda), tempfile.TemporaryDirectory() as d:
                rc, _out, err = conferir("parametros", *EXTRA, "--arquivo", str(escrever(d, "p.json", base(**muda))))
                self.assertEqual(2, rc, err)
                self.assertIn(msg, err)
        with tempfile.TemporaryDirectory() as d:   # sem origem
            o = base(fd_all3_timeout_ms=10000, fd_all3_interval_ms=2000)
            o["parametros"]["fd_all3_timeout_ms"]["origem"] = " "
            rc, _out, err = conferir("parametros", *EXTRA, "--arquivo", str(escrever(d, "p.json", o)))
            self.assertEqual(2, rc)
            self.assertIn("sem origem", err)


# ------------------------------------------------------------------ conferidor: meta do AE
def meta(regravacao=None, esquema="decisoes-controlador/1.5"):
    m = {"tipo": "meta", "esquema": esquema, "modo": "active", "param_sha256": "a" * 64, "atuador": "x",
         "politica": "por-assinatura", "parametros_politica": {"p2_habilitada": False, "acao_p1": "AC-7"}}
    if regravacao is not None:
        m["regravacao"] = regravacao
    return json.dumps(m) + "\n"


class MetaDoAE(unittest.TestCase):
    def rodar(self, d, m, *a):
        p = escrever(d, "decisoes.jsonl", m)
        return conferir("meta", "--decisoes", str(p), "--braco", "B", "--param-sha256", "a" * 64, *a)

    def test_enxuta(self):
        with tempfile.TemporaryDirectory() as d:
            r = {"habilitada": True, "retroativa_ms": 15000, "periodo_ms": 1000, "modo": "enxuta"}
            rc, out, err = self.rodar(d, meta(r), "--regravacao", "15000", "--regravacao-modo", "enxuta")
            self.assertEqual(0, rc, err)
            self.assertIn('regravacao\t{"habilitada":true,"retroativa_ms":15000,"periodo_ms":1000,"modo":"enxuta"}', out)
            # sem o campo modo (o JAR nao aplicou a opcao): recusa
            r.pop("modo")
            rc, _out, err = self.rodar(d, meta(r), "--regravacao", "15000", "--regravacao-modo", "enxuta")
            self.assertEqual(5, rc)
            self.assertIn("regravacao.modo = None no braco AE", err)

    def test_completa(self):
        with tempfile.TemporaryDirectory() as d:
            r = {"habilitada": True, "retroativa_ms": 15000, "periodo_ms": 1000}
            self.assertEqual(0, self.rodar(d, meta(r), "--regravacao", "15000", "--regravacao-modo", "completa")[0])
            r["modo"] = "completa"
            self.assertEqual(0, self.rodar(d, meta(r), "--regravacao", "15000", "--regravacao-modo", "completa")[0])
            r["modo"] = "enxuta"
            self.assertEqual(5, self.rodar(d, meta(r), "--regravacao", "15000", "--regravacao-modo", "completa")[0])
            # sem --regravacao-modo o campo modo nao e olhado
            self.assertEqual(0, self.rodar(d, meta(r), "--regravacao", "15000")[0])

    def test_modo_so_com_o_prazo(self):
        with tempfile.TemporaryDirectory() as d:
            rc, _out, err = self.rodar(d, meta(None, "decisoes-controlador/1.4"), "--regravacao-modo", "enxuta")
            self.assertEqual(2, rc)
            self.assertIn("so vale com --regravacao <ms>", err)
            rc, _out, err = self.rodar(d, meta(None, "decisoes-controlador/1.4"), "--regravacao", "off",
                                       "--regravacao-modo", "enxuta")
            self.assertEqual(2, rc)


# ------------------------------------------------------------------ conferidor: vista da particao
LINHA = ("\x1b[0m2026-11-16 %s INFO  [o.i.CLUSTER] ISPN000094: Received new cluster view for channel cluster-tcc: "
         "[isn1-1|%d] (%d) [%s]\x1b[m")
START_NS = 1794830400 * 10 ** 9 + 500_000_000   # 2026-11-16 12:00:00,500 UTC


class VistaDaParticao(unittest.TestCase):
    def rodar(self, d, linhas, marcadores, nos="isn1,isn2,isn3"):
        logs = escrever(d, "vistas.txt", "".join("%s\t%s\n" % x for x in linhas))
        mk = escrever(d, "marcadores.txt", marcadores)
        rc, out, err = conferir("vista-particao", "--logs", str(logs), "--marcadores", str(mk), "--nos", nos)
        self.assertEqual(0, rc, err)
        return json.loads(out)

    def test_primeira_vista_menor_depois_do_start(self):
        linhas = [
            ("isn1", LINHA % ("11:59:00,000", 0, 1, "isn1-1")),                 # formacao (antes do start)
            ("isn1", LINHA % ("11:59:02,000", 2, 3, "isn1-1, isn2-2, isn3-3")),
            ("isn1", LINHA % ("12:00:12,300", 3, 2, "isn1-1, isn2-2")),         # 11,8 s depois do start
            ("isn2", LINHA % ("12:00:12,310", 3, 2, "isn1-1, isn2-2")),
            ("isn3", LINHA % ("12:00:11,900", 3, 1, "isn3-3")),                 # o isolado ve antes
            ("isn1", LINHA % ("12:02:30,000", 4, 3, "isn1-1, isn2-2, isn3-3")),  # depois da fusao: 3 membros
        ]
        mk = "fault=F2 node=isn3 event=start t_epoch_ns=%d\nfault=F2 node=isn3 event=end t_epoch_ns=%d\n" % (
            START_NS, START_NS + 90 * 10 ** 9)
        with tempfile.TemporaryDirectory() as d:
            o = self.rodar(d, linhas, mk)
        self.assertEqual(3, o["n"])
        self.assertEqual(START_NS, o["start_ns"])
        self.assertEqual({"isn1": 11.8, "isn2": 11.81, "isn3": 11.4},
                         {k: v["desde_start_s"] for k, v in o["por_no"].items()})
        self.assertEqual({"isn1": 2, "isn2": 2, "isn3": 1}, {k: v["membros"] for k, v in o["por_no"].items()})
        self.assertEqual((11.4, "isn3", None), (o["primeira_desde_start_s"], o["no"], o["motivo"]))

    def test_sem_vista_ou_sem_start(self):
        with tempfile.TemporaryDirectory() as d:
            o = self.rodar(d, [("isn1", LINHA % ("12:00:20,000", 2, 3, "isn1-1, isn2-2, isn3-3"))],
                           "fault=F2 node=isn3 event=start t_epoch_ns=%d\n" % START_NS)
            self.assertIsNone(o["primeira_desde_start_s"])
            self.assertTrue(o["motivo"].startswith("nenhuma vista com menos de 3 membros"))
            o = self.rodar(d, [], "")
            self.assertEqual("sem marcador start", o["motivo"][:18])

    def test_nos_invalidos(self):
        with tempfile.TemporaryDirectory() as d:
            mk = escrever(d, "m.txt", "")
            rc, _o, _e = conferir("vista-particao", "--logs", str(mk), "--marcadores", str(mk), "--nos", "n1,n2")
            self.assertEqual(2, rc)


# ------------------------------------------------------------------ matriz e pareamento
class MatrizComAFeAE(unittest.TestCase):
    def test_bracos_novos(self):
        with tempfile.TemporaryDirectory() as d:
            saida = Path(d) / "m.tsv"
            rc, _o, err = py("campanha_s3_matriz.py", "gerar", "--modo", "escala", "--nucleo",
                             "ASYNC-F2:teste:2:AD+AF+AL+AE", "--ordem-seed", "20261116", "--s0", "903000",
                             "--passo-semente", "100", "--i0", "0", "--b0", "0", "--saida", str(saida))
            self.assertEqual(0, rc, err)
            _cab, ls = ler_tsv(saida)
            self.assertEqual(8, len(ls))
            por = {x["braco"]: (x["controlador"], x["fusao"]) for x in ls}
            self.assertEqual({"AD": ("off", "a1"), "AF": ("off", "a1"), "AL": ("active", "a1"),
                              "AE": ("active", "a1")}, por)
            for b in ("0", "1"):
                self.assertEqual({"903%d00" % int(b)}, {x["seed"] for x in ls if x["bloco"] == b})
            self.assertEqual(0, conferir("pareamento", "--matriz", str(saida))[0])

    def test_ordem_canonica_de_antes(self):
        self.assertEqual(("PD", "PO", "PL", "AD", "AL", "AR", "AF", "AE"), cm.BRACOS_ESCALA)
        # a celula com AD, AL e AR sorteia sobre a mesma lista de bracos
        self.assertEqual(("AD", "AL", "AR"), cm.ler_celulas_escala("ASYNC-F2:teste:3:AD+AL+AR")[0][3])

    def test_recusas(self):
        for spec in ("ASYNC-F2:teste:1:AF+AE", "ASYNC-F2:teste:1:PD+AF", "ASYNC-F2:teste:1:AD+AE+PL"):
            with self.subTest(spec=spec), tempfile.TemporaryDirectory() as d:
                rc, _o, err = py("campanha_s3_matriz.py", "gerar", "--modo", "escala", "--nucleo", spec,
                                 "--ordem-seed", "1", "--s0", "903000", "--passo-semente", "100", "--i0", "0",
                                 "--b0", "0", "--saida", str(Path(d) / "m.tsv"))
                self.assertEqual(2, rc, err)


# ------------------------------------------------------------------ gera_compose.py --prop
class ComposeComProp(unittest.TestCase):
    def gerar(self, d, *prop):
        saida = Path(d) / "c.yml"
        args = ["--nos", "3", "--saida", str(saida), "--modelo", str(MODELO)]
        for x in prop:
            args += ["--prop", x]
        rc, out, err = py("gera_compose.py", *args)
        return rc, saida, err

    def test_prop_no_fim_do_command(self):
        with tempfile.TemporaryDirectory() as d:
            rc, saida, err = self.gerar(d, "jgroups.fd_all3.timeout=10000", "jgroups.fd_all3.interval=2000")
            self.assertEqual(0, rc, err)
            doc = gc.ler_yaml(saida.read_text(encoding="utf-8"))
            for k in range(1, 4):
                cmd = doc["services"]["isn%d" % k]["command"]
                self.assertEqual(["-Djgroups.tcpping.initial_hosts=isn1[7800],isn2[7800],isn3[7800]",
                                  "-Djgroups.fd_all3.timeout=10000", "-Djgroups.fd_all3.interval=2000"], cmd[-3:])
            self.assertIn("# --prop (depois do initial_hosts, no command de cada no): -Djgroups.fd_all3.timeout=10000 "
                          "-Djgroups.fd_all3.interval=2000.", saida.read_text(encoding="utf-8"))

    def test_sem_prop_igual_ao_de_antes(self):
        with tempfile.TemporaryDirectory() as d:
            rc, saida, err = self.gerar(d)
            self.assertEqual(0, rc, err)
            txt = saida.read_text(encoding="utf-8")
            self.assertNotIn("fd_all3", txt)
            self.assertNotIn("--prop", txt)
            doc = gc.ler_yaml(txt)
            self.assertEqual(gc.gerar(gc.ler_yaml(MODELO.read_text(encoding="utf-8")), 3, MODELO.parent), doc)

    def test_recusas(self):
        for prop in ("jgroups.fd_all3.timeout", "a b=1", "x=1 2", "jgroups.tcpping.initial_hosts=isn1[7800]",
                     "infinispan.hotrod.external-port=1"):
            with self.subTest(prop=prop), tempfile.TemporaryDirectory() as d:
                self.assertEqual(2, self.gerar(d, prop)[0])
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(2, self.gerar(d, "a=1", "a=2")[0])


# ------------------------------------------------------------------ jgroups-tcp.xml
class PilhaJGroups(unittest.TestCase):
    def test_fd_all3_por_propriedade_com_os_padroes_do_jgroups(self):
        xml = (RAIZ / "cluster" / "jgroups-tcp.xml").read_text(encoding="utf-8")
        sem_comentarios = re.sub(r"<!--.*?-->", "", xml, flags=re.S)
        self.assertEqual(['<FD_ALL3 timeout="${jgroups.fd_all3.timeout:40000}" '
                          'interval="${jgroups.fd_all3.interval:8000}"/>'],
                         re.findall(r"<FD_ALL3[^>]*>", sem_comentarios))


# ------------------------------------------------------------------ cluster/fd10enxuta
def copia_minima(d):
    for f in ("gera_campanha_escala.py", "campanha_s3_matriz.py", "campanha_s3_conferir.py"):
        (d / "scripts").mkdir(parents=True, exist_ok=True)
        shutil.copy2(AQUI / f, d / "scripts" / f)
    shutil.copytree(ESCALA / "entradas", d / "cluster" / "escala" / "entradas")
    (d / "cluster" / "regravacao").mkdir(parents=True, exist_ok=True)
    for f in ["SHA256SUMS"] + ["controlador-regravacao-N%d.json" % n for n in (2, 3, 4, 6, 8, 10)]:
        shutil.copy2(REGRAVACAO / f, d / "cluster" / "regravacao" / f)
    (d / "cluster" / "fd10enxuta").mkdir(parents=True, exist_ok=True)
    shutil.copy2(FDENX / "gera-campanhas.sh", d / "cluster" / "fd10enxuta" / "gera-campanhas.sh")


class EntradasDaCampanha(unittest.TestCase):
    def test_sha256sums(self):
        s = sums(FDENX)
        esperados = ({"campanha-fd10enxuta-N%d.json" % n for n in NS} | {"matriz-fd10enxuta-N%d.tsv" % n for n in NS}
                     | {"controlador-fd10enxuta-N%d.json" % n for n in NS} | {"agenda-fd10enxuta.tsv"})
        self.assertEqual(esperados, set(s))
        for nome, h in s.items():
            self.assertEqual(h, hashlib.sha256((FDENX / nome).read_bytes()).hexdigest(), nome)
        self.assertEqual(sorted(s), list(s))

    def test_campanhas(self):
        total = 0
        for n in NS:
            with self.subTest(n=n):
                o = json.loads((FDENX / ("campanha-fd10enxuta-N%d.json" % n)).read_text(encoding="utf-8"))
                r = json.loads((REGRAVACAO / ("campanha-regravacao-N%d.json" % n)).read_text(encoding="utf-8"))
                ps, pr = o["parametros"], r["parametros"]
                # os mesmos numeros da regravacao do mesmo N; entram so os dois do detector
                self.assertEqual({"fd_all3_timeout_ms", "fd_all3_interval_ms"},
                                 {k for k in set(ps) | set(pr) if ps.get(k, {}).get("valor") != pr.get(k, {}).get("valor")})
                self.assertEqual((10000, 2000), (ps["fd_all3_timeout_ms"]["valor"], ps["fd_all3_interval_ms"]["valor"]))
                self.assertEqual((15000, 1000), (ps["regravar_logout_ms"]["valor"], ps["sonda_persistencia_ms"]["valor"]))
                rc, out, err = conferir("parametros", *EXTRA, "--sonda-replay", "--arquivo",
                                        str(FDENX / ("campanha-fd10enxuta-N%d.json" % n)))
                self.assertEqual(0, rc, err)
                info = o["escala"]["matriz"]
                self.assertEqual((900000 + 1000 * n, 20261116), (info["s0"], info["ordem_seed"]))
                mt = FDENX / ("matriz-fd10enxuta-N%d.tsv" % n)
                self.assertEqual(hashlib.sha256(mt.read_bytes()).hexdigest(), info["sha256"])
                _cab, ls = ler_tsv(mt)
                self.assertEqual(12, len(ls))
                self.assertEqual({"AD": 3, "AF": 3, "AL": 3, "AE": 3},
                                 {b: sum(1 for x in ls if x["braco"] == b) for b in ("AD", "AF", "AL", "AE")})
                # as sementes da regravacao (e da escala) nos mesmos blocos
                _c, lr = ler_tsv(REGRAVACAO / ("matriz-regravacao-N%d.tsv" % n))
                self.assertEqual({(x["bloco"], x["seed"]) for x in lr}, {(x["bloco"], x["seed"]) for x in ls})
                self.assertEqual({"a1"}, {x["fusao"] for x in ls})
                self.assertEqual({"ASYNC-F2"}, {x["celula"] for x in ls})
                total += len(ls)
        self.assertEqual(24, total)

    def test_controladores_iguais_aos_da_regravacao(self):
        for n in NS:
            self.assertEqual((REGRAVACAO / ("controlador-regravacao-N%d.json" % n)).read_bytes(),
                             (FDENX / ("controlador-fd10enxuta-N%d.json" % n)).read_bytes())
        self.assertEqual(sums(REGRAVACAO)["controlador-regravacao-N3.json"],
                         sums(FDENX)["controlador-fd10enxuta-N3.json"])

    def test_agenda(self):
        linhas = [l.split("\t") for l in (FDENX / "agenda-fd10enxuta.tsv").read_text(encoding="ascii").splitlines()
                  if l and not l.startswith("#")]
        self.assertEqual([["r0-N3", "3", "0-0"], ["r0-N4", "4", "0-0"], ["r1-N4", "4", "1-1"], ["r1-N3", "3", "1-1"],
                          ["r2-N3", "3", "2-2"], ["r2-N4", "4", "2-2"], ["rep-N3", "3", "repor:0-2"],
                          ["rep-N4", "4", "repor:0-2"]], linhas)

    @unittest.skipIf(BASH is None, "sem bash")
    def test_receita_deterministica(self):
        with tempfile.TemporaryDirectory() as t:
            d = Path(t)
            copia_minima(d)
            r = subprocess.run([BASH, str(d / "cluster" / "fd10enxuta" / "gera-campanhas.sh")], capture_output=True,
                               text=True, env=dict(os.environ))
            self.assertEqual(0, r.returncode, r.stderr)
            novo = d / "cluster" / "fd10enxuta"
            self.assertEqual((FDENX / "SHA256SUMS").read_bytes(), (novo / "SHA256SUMS").read_bytes())
            for nome in sums(FDENX):
                self.assertEqual((FDENX / nome).read_bytes(), (novo / nome).read_bytes(), nome)


if __name__ == "__main__":
    unittest.main()
