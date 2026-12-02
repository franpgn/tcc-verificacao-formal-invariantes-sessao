"""Testes da campanha "regravacao do logout" no conferidor, na matriz e nas entradas.

- campanha_s3_conferir.py parametros: regravar_logout_ms e sonda_persistencia_ms opcionais (inteiros > 0 com origem),
  impressos depois do nos e antes do rotulo da carga; ausentes, nao saem. meta --regravacao off|<ms>
  (contrato do programa): no AR, trilha decisoes-controlador/1.5 com regravacao.habilitada = true
  e regravacao.retroativa_ms = <ms>; no AL, a 1.3/1.4 sem o campo; sem a opcao, a 1.5 e recusada e o campo
  nao sai. pareamento: familia A1 (AD, AL, AR) na matriz de escala, uma familia por (celula, bloco), AD e AR so na
  de escala.
- campanha_s3_matriz.py gerar --modo escala com AD+AL+AR (controlador e fusao do braco, semente do bloco, mistura de
  familias recusada) e repor do (celula, bloco) da familia A1.
- gera_campanha_escala.py: opcoes --campanha, --data, --nos-origem e --parametro, e a saida da escala igual com
  elas ausentes (os sete JSON e as sete matrizes da escala refeitos numa copia e comparados byte a byte).
- cluster/regravacao: seis JSON (os da escala do mesmo N mais os dois numeros da regravacao e a origem do nos), seis matrizes
  (ASYNC-F2, AD/AL/AR, blocos 0-2, sementes da F2 da escala nos mesmos blocos; 54 execucoes), seis controladores (o
  oficial com so lagInMs, a origem dele e a versao mudados), a agenda em quadrado latino e o SHA256SUMS; o
  gera-campanhas.sh refeito numa copia sai igual, byte a byte.

Uso: python -I scripts/test_campanha_s3_regravacao.py
"""
import hashlib
import json
import os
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
sys.path.insert(0, str(AQUI))
import campanha_s3_conferir as cc  # noqa: E402

EXTRA = ("--t-enc-pior-s", "21")
NS = (2, 3, 4, 6, 8, 10)
LAG_IN = {2: 24.714973, 3: 6.709748, 4: 7.394445, 6: 8.441397, 8: 14.081851, 10: 13.721595}   # limiar por N
SPEC = "ASYNC-F2:teste:3:AD+AL+AR"
BASH = shutil.which("bash")


def py(script, *args):
    r = subprocess.run([sys.executable, "-I", str(AQUI / script)] + list(args), capture_output=True, text=True)
    return r.returncode, r.stdout, r.stderr


def conferir(*a):
    return py("campanha_s3_conferir.py", *a)


def matriz(*a):
    return py("campanha_s3_matriz.py", *a)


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


def gerar(d, nome="m.tsv", spec=SPEC, s0=903000, ordem=20261115):
    saida = Path(d) / nome
    rc, out, err = matriz("gerar", "--modo", "escala", "--nucleo", spec, "--ordem-seed", str(ordem), "--s0", str(s0),
                          "--passo-semente", "100", "--i0", "0", "--b0", "0", "--saida", str(saida))
    assert rc == 0, err
    return saida


def sums(d):
    out = {}
    for l in (d / "SHA256SUMS").read_text(encoding="ascii").splitlines():
        h, nome = l.split("  ", 1)
        out[nome] = h
    return out


class Parametros(unittest.TestCase):
    def rodar(self, obj, *extra):
        with tempfile.TemporaryDirectory() as d:
            return conferir("parametros", *EXTRA, *extra, "--arquivo", str(escrever(d, "p.json", obj)))

    def test_ausentes_saida_de_antes(self):
        rc, out, err = self.rodar(base())
        self.assertEqual(0, rc, err)
        self.assertEqual(set(cc.PARAMETROS), {k for k, _v in saida_dict(out)})

    def test_presentes_depois_do_nos_e_antes_do_rotulo(self):
        obj = base()
        obj["parametros"]["nos"] = {"valor": 4, "origem": "x"}
        obj["parametros"]["sonda_persistencia_ms"] = {"valor": 1000, "origem": "teste"}
        obj["parametros"]["regravar_logout_ms"] = {"valor": 15000, "origem": "teste"}
        obj["carga"] = "L+"
        rc, out, err = self.rodar(obj)
        self.assertEqual(0, rc, err)
        self.assertEqual([("nos", "4"), ("regravar_logout_ms", "15000"), ("sonda_persistencia_ms", "1000"),
                          ("carga", "L+")], saida_dict(out)[-4:])

    def test_um_so(self):
        obj = base()
        obj["parametros"]["sonda_persistencia_ms"] = {"valor": 1000, "origem": "teste"}
        rc, out, err = self.rodar(obj)
        self.assertEqual(0, rc, err)
        self.assertEqual(("sonda_persistencia_ms", "1000"), saida_dict(out)[-1])
        self.assertNotIn("regravar_logout_ms", dict(saida_dict(out)))

    def test_recusas(self):
        for nome in ("regravar_logout_ms", "sonda_persistencia_ms"):
            for valor, origem in ((0, "x"), (-1, "x"), (1.5, "x"), (True, "x"), ("15000", "x"), (15000, ""),
                                  (15000, None)):
                with self.subTest(nome=nome, valor=valor, origem=origem):
                    obj = base()
                    obj["parametros"][nome] = {"valor": valor, "origem": origem}
                    self.assertEqual(2, self.rodar(obj)[0])
        obj = base()
        obj["parametros"]["regravar_logout_s"] = {"valor": 15, "origem": "x"}
        rc, _out, err = self.rodar(obj)
        self.assertEqual(2, rc)
        self.assertIn("desconhecidos", err)


class Meta(unittest.TestCase):
    E14, E15 = "decisoes-controlador/1.4", "decisoes-controlador/1.5"
    REG = {"habilitada": True, "retroativa_ms": 15000, "periodo_ms": 1000}   # o do programa

    def meta(self, d, esquema=E14, **campos):
        m = {"tipo": "meta", "esquema": esquema, "modo": "active", "param_sha256": "a" * 64,
             "atuador": "por-tipo", "politica": "por-assinatura",
             "parametros_politica": {"p2_habilitada": False, "acao_p1": "AC-7"}}
        m.update(campos)   # regravacao entra depois de parametros_politica, como no programa
        return escrever(d, "decisoes-rep-001.jsonl", json.dumps(m) + "\n")

    def rodar(self, d, *extra, **campos):
        return conferir("meta", "--decisoes", str(self.meta(d, **campos)), "--braco", "B", "--param-sha256", "a" * 64,
                        "--exigir-p2-desabilitada", "--exigir-acao-p1", "AC-7", *extra)

    def test_sem_a_opcao_saida_de_antes_e_15_recusada(self):
        with tempfile.TemporaryDirectory() as d:
            rc0, out0, _ = self.rodar(d)
            self.assertEqual(0, rc0)
            self.assertNotIn("regravacao", out0)
            rc1, out1, err1 = self.rodar(d, esquema=self.E15, regravacao=self.REG)
            self.assertEqual(5, rc1)
            self.assertIn("decisoes-controlador/1.3 ou decisoes-controlador/1.4", err1)
            self.assertEqual(out0, out1)   # sem a opcao, o campo nao e impresso

    def test_ar(self):
        r = self.REG
        casos = [  # (esquema, campo regravacao ou AUSENTE, exit esperado, trecho do motivo)
            (self.E15, r, 0, None),
            (self.E15, dict(r, periodo_ms=250), 0, None),   # o periodo so e registrado
            (self.E14, r, 5, "esquema 'decisoes-controlador/1.4' no braco AR"),
            ("decisoes-controlador/1.3", r, 5, "no braco AR"),
            (self.E15, dict(r, habilitada=False), 5, "desligada no braco AR"),
            (self.E15, dict(r, retroativa_ms=10000), 5, "retroativa_ms = 10000"),
            (self.E15, dict(r, retroativa_ms=15000.0), 5, "retroativa_ms = 15000.0"),
            (self.E15, {k: v for k, v in r.items() if k != "retroativa_ms"}, 5, "retroativa_ms = None"),
            (self.E15, {k: v for k, v in r.items() if k != "habilitada"}, 5, "habilitada = None"),
            (self.E15, None, 5, "no braco AR (esperado {habilitada"),
            (self.E15, True, 5, "no braco AR (esperado {habilitada"),
            (self.E15, "AUSENTE", 5, "regravacao ausente no braco AR"),
        ]
        with tempfile.TemporaryDirectory() as d:
            for esq, campo, esperado, motivo in casos:
                with self.subTest(esquema=esq, campo=campo):
                    kw = {} if campo == "AUSENTE" else {"regravacao": campo}
                    rc, out, err = self.rodar(d, "--regravacao", "15000", esquema=esq, **kw)
                    self.assertEqual(esperado, rc, out + err)
                    linha = dict(saida_dict(out))["regravacao"]
                    self.assertEqual("-" if campo == "AUSENTE" else json.dumps(campo, separators=(",", ":")), linha)
                    if motivo:
                        self.assertIn(motivo, err)

    def test_al(self):
        casos = [  # (esquema, campo regravacao ou AUSENTE, exit esperado)
            (self.E14, "AUSENTE", 0),
            ("decisoes-controlador/1.3", "AUSENTE", 0),
            (self.E14, dict(self.REG, habilitada=False), 0),
            (self.E15, "AUSENTE", 5),   # a 1.5 so no AR
            (self.E15, self.REG, 5),
            (self.E14, self.REG, 5),
            (self.E14, None, 5),
            (self.E14, 15000, 5),
        ]
        with tempfile.TemporaryDirectory() as d:
            for esq, campo, esperado in casos:
                with self.subTest(esquema=esq, campo=campo):
                    kw = {} if campo == "AUSENTE" else {"regravacao": campo}
                    rc, out, err = self.rodar(d, "--regravacao", "off", esquema=esq, **kw)
                    self.assertEqual(esperado, rc, out + err)

    def test_opcao_invalida(self):
        with tempfile.TemporaryDirectory() as d:
            for v in ("0", "-1", "on", "15s", ""):
                with self.subTest(v=v):
                    self.assertEqual(2, self.rodar(d, "--regravacao", v)[0])

    def test_trilha_15_com_a_regravacao_no_fim(self):
        # o fim da 1.5 traz um objeto regravacao com contadores; a completude continua dada por fim e linhas_perdidas
        with tempfile.TemporaryDirectory() as d:
            linhas = [json.loads(self.meta(d, esquema=self.E15, regravacao=self.REG).read_text(encoding="utf-8")),
                      {"tipo": "fim", "executor_no_prazo": True, "linhas_perdidas": 0,
                       "regravacao": {"confirmados": 3, "regravados": 2}}]
            p = escrever(d, "decisoes-rep-001.jsonl", "".join(json.dumps(x) + "\n" for x in linhas))
            rc, out, err = conferir("trilha", "--decisoes", str(p), "--sinal-alvo", "-")
            self.assertEqual(0, rc, err)
            sd = dict(saida_dict(out))
            self.assertEqual(("sim", "0", "nao"), (sd["fim"], sd["linhas_perdidas"], sd["trilha_incompleta"]))


class Pareamento(unittest.TestCase):
    def mudar(self, d, f, spec=SPEC):
        p = gerar(d, spec=spec)
        cab, ls = ler_tsv(p)
        f(ls)
        q = Path(d) / "x.tsv"
        q.write_text("\t".join(cab) + "\n" + "".join("\t".join(x[c] for c in cab) + "\n" for x in ls),
                     encoding="ascii")
        return conferir("pareamento", "--matriz", str(q))

    def test_aceita(self):
        with tempfile.TemporaryDirectory() as d:
            rc, out, err = conferir("pareamento", "--matriz", str(gerar(d)))
            self.assertEqual(0, rc, err)
            r = dict(saida_dict(out))
            self.assertEqual(("escala (14 colunas, com AD)", "9", "3", "a1"),
                             (r["formato"], r["linhas"], r["blocos_escala"], r["fusao"]))
            # AD e AL so (sem AR) tambem e um par da familia A1
            rc, _out, err = conferir("pareamento", "--matriz", str(gerar(d, "b.tsv", spec="ASYNC-F2:teste:2:AD+AL")))
            self.assertEqual(0, rc, err)

    def test_recusas(self):
        def troca(braco, campo, valor):
            def f(ls):
                next(x for x in ls if x["braco"] == braco)[campo] = valor
            return f

        def sem_ad(ls):
            ls[:] = [x for x in ls if not (x["braco"] == "AD" and x["bloco"] == "1")]

        def ar_vira_pl(ls):
            x = next(x for x in ls if x["braco"] == "AR")
            x["braco"], x["fusao"] = "PL", "pnn"

        def ad_vira_pd(ls):
            x = next(x for x in ls if x["braco"] == "AD" and x["bloco"] == "0")
            x["braco"], x["fusao"] = "PD", "pnn"

        casos = {"AR shadow": troca("AR", "controlador", "shadow"), "AR pnn": troca("AR", "fusao", "pnn"),
                 "AD active": troca("AD", "controlador", "active"), "AD pnn": troca("AD", "fusao", "pnn"),
                 "sem AD": sem_ad, "PL no bloco A1": ar_vira_pl, "PD com AL e AR": ad_vira_pd,
                 "semente": troca("AL", "seed", "1")}
        for nome, f in casos.items():
            with self.subTest(caso=nome), tempfile.TemporaryDirectory() as d:
                self.assertEqual(5, self.mudar(d, f)[0], nome)

    def test_ad_e_ar_so_na_de_escala(self):
        with tempfile.TemporaryDirectory() as d:
            m = Path(d) / "f.tsv"
            self.assertEqual(0, matriz("gerar", "--modo", "fatorial", "--nucleo", "ASYNC-F2:teste:1", "--ordem-seed",
                                       "1", "--s0", "800000", "--passo-semente", "100", "--i0", "0", "--b0", "0",
                                       "--saida", str(m))[0])
            cab, ls = ler_tsv(m)
            x = next(x for x in ls if x["braco"] == "AL")
            x["braco"] = "AR"
            m.write_text("\t".join(cab) + "\n" + "".join("\t".join(y[c] for c in cab) + "\n" for y in ls),
                         encoding="ascii")
            rc, _out, err = conferir("pareamento", "--matriz", str(m))
            self.assertEqual(5, rc)
            self.assertIn("braco AR so na matriz de escala", err)


class MatrizRegravacao(unittest.TestCase):
    def test_desenho(self):
        with tempfile.TemporaryDirectory() as d:
            cab, ls = ler_tsv(gerar(d))
            self.assertEqual(9, len(ls))
            for x in ls:
                self.assertEqual({"AD": "off", "AL": "active", "AR": "active"}[x["braco"]], x["controlador"])
                self.assertEqual(("a1", "ASYNC-F2", "teste", "F2"), (x["fusao"], x["celula"], x["papel"], x["falha"]))
                self.assertEqual(903000 + 100 * int(x["bloco"]), int(x["seed"]))
            for b in "012":
                self.assertEqual(["AD", "AL", "AR"], sorted(x["braco"] for x in ls if x["bloco"] == b))
            self.assertEqual(sorted(int(x["bloco"]) for x in ls), [int(x["bloco"]) for x in ls])

    def test_recusas(self):
        with tempfile.TemporaryDirectory() as d:
            s = str(Path(d) / "x.tsv")
            comum = ["--ordem-seed", "1", "--s0", "903000", "--passo-semente", "100", "--i0", "0", "--b0", "0",
                     "--saida", s]
            for spec in ("ASYNC-F2:teste:3:PD+AL", "ASYNC-F2:teste:3:AD+PL", "ASYNC-F2:teste:3:AL+AR",
                         "ASYNC-F2:teste:3:AD", "ASYNC-F2:teste:3:AD+AD", "ASYNC-F2:teste:3:AD+AO",
                         "ASYNC-F2:teste:3:AD+AL+AR+PD"):
                with self.subTest(spec=spec):
                    rc, _out, err = matriz("gerar", "--modo", "escala", "--nucleo", spec, *comum)
                    self.assertEqual(2, rc)
                    self.assertIn("sem misturar as familias", err)
            self.assertFalse(Path(s).exists())

    def test_repor_refaz_o_bloco_com_os_tres(self):
        with tempfile.TemporaryDirectory() as d:
            m = gerar(d)
            for x in ler_tsv(m)[1]:
                ex = Path(d) / ("exec-%04d-%s-%s" % (int(x["i"]), x["celula"], x["braco"]))
                ex.mkdir()
                v = "RECUSADA" if (x["bloco"], x["braco"]) == ("1", "AR") else "ACEITA"
                (ex / "checagem.json").write_text(json.dumps({"veredito": v, "motivos": []}), encoding="utf-8")
            rc, out, err = matriz("repor", "--matriz", str(m), "--saida", d, "--ordem-seed", "20261115", "--s0",
                                  "903000", "--passo-semente", "100", "--teto-h4", "20", "--blocos", "0-2")
            self.assertEqual(0, rc, err)
            novas = ler_tsv(Path(d) / "reposicoes" / "reposicoes.tsv")[1]
            self.assertEqual(["AD", "AL", "AR"], sorted(x["braco"] for x in novas))
            self.assertEqual({("ASYNC-F2", "3", "903300", "1", "a1")},
                             {(x["celula"], x["bloco"], x["seed"], x["repoe"], x["fusao"]) for x in novas})
            self.assertEqual({"AD": "off", "AL": "active", "AR": "active"},
                             {x["braco"]: x["controlador"] for x in novas})
            self.assertEqual(0, conferir("pareamento", "--matriz", str(Path(d) / "reposicoes" / "reposicoes.tsv"))[0])


class GeraCampanhaOpcoes(unittest.TestCase):
    ARGS = ["--base", str(ESCALA / "entradas" / "campanha-s3-avaliacao.json"), "--base-sha256",
            "5959a3495ca8398667135f60d968f992c382354c7ce4b79829d720ee078c1e8d", "--nos", "4", "--celulas", SPEC,
            "--ordem-seed", "20261115", "--rotulo-carga", "L+", "--levas", "0-2", "--campanha", "regravacao"]

    def rodar(self, d, *extra):
        return py("gera_campanha_escala.py", *self.ARGS, "--saida-dir", d, *extra)

    def test_parametro_novo(self):
        with tempfile.TemporaryDirectory() as d:
            rc, out, err = self.rodar(d, "--parametro", "regravar_logout_ms=15000", "--parametro-origem",
                                      "regravar_logout_ms=teste", "--data", "15/11/2026", "--nos-origem", "teste N")
            self.assertEqual(0, rc, err)
            o = json.loads((Path(d) / "campanha-regravacao-N4.json").read_text(encoding="utf-8"))
            self.assertEqual({"valor": 15000, "origem": "teste"}, o["parametros"]["regravar_logout_ms"])
            self.assertEqual("regravar_logout_ms", list(o["parametros"])[-1])
            self.assertEqual({"regravar_logout_ms": 15000}, o["escala"]["parametros"])
            self.assertTrue(o["versao"].startswith("regravacao-N4 (") and o["versao"].endswith("; 15/11/2026)"))
            self.assertEqual("teste N; compose gerado por scripts/gera_compose.py --nos 4", o["parametros"]["nos"]["origem"])
            self.assertIn("--saida cluster/regravacao/matriz-regravacao-N4.tsv", o["escala"]["matriz"]["comando"])
            self.assertTrue((Path(d) / "matriz-regravacao-N4.tsv").is_file())

    def test_recusas(self):
        casos = {"sem origem": ["--parametro", "regravar_logout_ms=15000"],
                 "origem sem valor": ["--parametro-origem", "regravar_logout_ms=x"],
                 "nome da base": ["--parametro", "duracao_s=10", "--parametro-origem", "duracao_s=x"],
                 "nome da carga": ["--parametro", "s3_users=10", "--parametro-origem", "s3_users=x"],
                 "nome desconhecido": ["--parametro", "xpto_ms=10", "--parametro-origem", "xpto_ms=x"],
                 "campanha": ["--campanha", "Regr/x"], "data": ["--data", "2026-11-15"]}
        for nome, extra in casos.items():
            with self.subTest(caso=nome), tempfile.TemporaryDirectory() as d:
                rc, _out, _err = self.rodar(d, *extra)
                self.assertEqual(2, rc, nome)
                self.assertFalse((Path(d) / "campanha-regravacao-N4.json").exists())


def copia_minima(d):
    """Arvore minima (scripts e entradas) para refazer as receitas numa copia, sem tocar o repositorio."""
    for f in ("gera_campanha_escala.py", "campanha_s3_matriz.py", "campanha_s3_conferir.py"):
        (d / "scripts").mkdir(parents=True, exist_ok=True)
        shutil.copy2(AQUI / f, d / "scripts" / f)
    shutil.copytree(ESCALA / "entradas", d / "cluster" / "escala" / "entradas")
    for sub in ("escala", "regravacao"):
        (d / "cluster" / sub).mkdir(parents=True, exist_ok=True)
        shutil.copy2(RAIZ / "cluster" / sub / "gera-campanhas.sh", d / "cluster" / sub / "gera-campanhas.sh")


@unittest.skipIf(BASH is None, "sem bash")
class Receitas(unittest.TestCase):
    def rodar(self, d, sub):
        r = subprocess.run([BASH, str(d / "cluster" / sub / "gera-campanhas.sh")], capture_output=True, text=True,
                           env=dict(os.environ))
        self.assertEqual(0, r.returncode, r.stderr)

    def test_escala_igual_com_as_opcoes_ausentes(self):
        with tempfile.TemporaryDirectory() as t:
            d = Path(t)
            copia_minima(d)
            self.rodar(d, "escala")
            s = sums(ESCALA)
            self.assertEqual(14, len(s))
            for nome, h in s.items():
                self.assertEqual(h, hashlib.sha256((d / "cluster" / "escala" / nome).read_bytes()).hexdigest(), nome)

    def test_regravacao_deterministica(self):
        with tempfile.TemporaryDirectory() as t:
            d = Path(t)
            copia_minima(d)
            self.rodar(d, "regravacao")
            novo = d / "cluster" / "regravacao"
            self.assertEqual((REGRAVACAO / "SHA256SUMS").read_bytes(), (novo / "SHA256SUMS").read_bytes())
            for nome in sums(REGRAVACAO):
                self.assertEqual((REGRAVACAO / nome).read_bytes(), (novo / nome).read_bytes(), nome)


class EntradasDaRegravacao(unittest.TestCase):
    def test_sha256sums(self):
        s = sums(REGRAVACAO)
        esperados = ({"campanha-regravacao-N%d.json" % n for n in NS} | {"matriz-regravacao-N%d.tsv" % n for n in NS}
                     | {"controlador-regravacao-N%d.json" % n for n in NS} | {"agenda-regravacao.tsv"})
        self.assertEqual(esperados, set(s))
        for nome, h in s.items():
            self.assertEqual(h, hashlib.sha256((REGRAVACAO / nome).read_bytes()).hexdigest(), nome)
        self.assertEqual(sorted(s), list(s))   # ordem C, igual em qualquer locale

    def test_campanhas(self):
        total = 0
        for n in NS:
            with self.subTest(n=n):
                js = REGRAVACAO / ("campanha-regravacao-N%d.json" % n)
                mt = REGRAVACAO / ("matriz-regravacao-N%d.tsv" % n)
                o = json.loads(js.read_text(encoding="utf-8"))
                esc = json.loads((ESCALA / ("campanha-escala-N%d.json" % n)).read_text(encoding="utf-8"))
                ps, pe = o["parametros"], esc["parametros"]
                # os mesmos numeros da escala do mesmo N (carga, falhas, nos-alvo); muda a origem do nos e entram os dois
                diferentes = {k for k in set(ps) | set(pe) if ps.get(k) != pe.get(k)}
                self.assertEqual({"nos", "regravar_logout_ms", "sonda_persistencia_ms"}, diferentes)
                self.assertEqual(pe["nos"]["valor"], ps["nos"]["valor"])
                self.assertEqual((15000, 1000), (ps["regravar_logout_ms"]["valor"], ps["sonda_persistencia_ms"]["valor"]))
                self.assertEqual("L+", o["carga"])
                rc, out, err = conferir("parametros", *EXTRA, "--sonda-replay", "--arquivo", str(js))
                self.assertEqual(0, rc, err)
                sd = saida_dict(out)
                self.assertEqual([("regravar_logout_ms", "15000"), ("sonda_persistencia_ms", "1000"), ("carga", "L+")],
                                 sd[-3:])
                # a linha do programa (os s3_*) e a da escala do mesmo N
                rc_e, out_e, _ = conferir("parametros", *EXTRA, "--sonda-replay", "--arquivo",
                                          str(ESCALA / ("campanha-escala-N%d.json" % n)))
                self.assertEqual(0, rc_e)
                carga = lambda t: [x for x in saida_dict(t) if x[0].startswith("s3_")]
                self.assertEqual(carga(out_e), carga(out))
                # a matriz sai do comando registrado; as sementes sao as da F2 da escala nos blocos 0-2
                info = o["escala"]["matriz"]
                self.assertEqual((900000 + 1000 * n, 20261115), (info["s0"], info["ordem_seed"]))
                self.assertEqual(hashlib.sha256(mt.read_bytes()).hexdigest(), info["sha256"])
                with tempfile.TemporaryDirectory() as d:
                    self.assertEqual(mt.read_bytes(), gerar(d, s0=info["s0"], ordem=info["ordem_seed"]).read_bytes())
                self.assertEqual(0, conferir("pareamento", "--matriz", str(mt))[0])
                ls = ler_tsv(mt)[1]
                self.assertEqual(9, len(ls))
                self.assertEqual({"AD": 3, "AL": 3, "AR": 3}, {b: sum(1 for x in ls if x["braco"] == b)
                                                               for b in ("AD", "AL", "AR")})
                f2 = {(x["bloco"], x["seed"]) for x in ler_tsv(ESCALA / ("matriz-escala-N%d.tsv" % n))[1]
                      if x["celula"] == "ASYNC-F2" and int(x["bloco"]) <= 2}
                self.assertEqual(f2, {(x["bloco"], x["seed"]) for x in ls})
                self.assertEqual({"0-2": 9}, info["execucoes_por_leva"])
                total += len(ls)
        self.assertEqual(54, total)

    def test_controladores(self):
        b = (ESCALA / "entradas" / "controlador-avaliacao-s3.json").read_bytes()
        ob = json.loads(b.decode("utf-8"))
        for n in NS:
            with self.subTest(n=n):
                p = REGRAVACAO / ("controlador-regravacao-N%d.json" % n)
                o = json.loads(p.read_text(encoding="utf-8"))
                self.assertEqual(LAG_IN[n], o["defasagem"]["lagInMs"])
                self.assertIn("escala com %d nos" % n, o["defasagem"]["origem"]["lagInMs"])
                self.assertIn("limiar calibrado por tamanho", o["defasagem"]["origem"]["lagInMs"])
                self.assertTrue(o["versao"].startswith("regravacao-N%d: " % n))
                # so os tres campos mudam; a forma do arquivo e a do oficial
                o2 = json.loads(p.read_text(encoding="utf-8"))
                for x in (o2, ob2 := json.loads(b.decode("utf-8"))):
                    x.pop("versao")
                    x["defasagem"].pop("lagInMs")
                    x["defasagem"]["origem"].pop("lagInMs")
                self.assertEqual(ob2, o2)
                self.assertEqual((0.939831, False, "AC-7"), (o["defasagem"]["lagOutMs"], o["politica"]["p2Habilitada"],
                                                             o["politica"]["acaoP1"]))
                self.assertEqual((json.dumps(o, indent=1, ensure_ascii=False) + "\n").encode("utf-8"), p.read_bytes())
                self.assertEqual(b.count(b"\n"), p.read_bytes().count(b"\n"))
                rc, out, err = conferir("controlador", "--arquivo", str(p), "--hotrod-timeout-ms", "2000",
                                        "--exigir-politica", "--exigir-p2-desabilitada", "--exigir-acao-p1", "AC-7")
                self.assertEqual(0, rc, err)
        self.assertEqual(6.881289, ob["defasagem"]["lagInMs"])

    def test_agenda(self):
        linhas = [l.split("\t") for l in (REGRAVACAO / "agenda-regravacao.tsv").read_text(encoding="ascii")
                  .splitlines() if l and not l.startswith("#")]
        self.assertTrue(all(len(x) == 3 for x in linhas))
        self.assertEqual(len({x[0] for x in linhas}), len(linhas))   # rotulos unicos (feito-<rotulo> no driver)
        rodadas = [[int(x[1]) for x in linhas if x[2] == "%d-%d" % (r, r)] for r in range(3)]
        for r, rd in enumerate(rodadas):
            self.assertEqual(sorted(NS), sorted(rd), r)
            self.assertEqual(["r%d-N%d" % (r, n) for n in rd], [x[0] for x in linhas if x[2] == "%d-%d" % (r, r)])
        for p in range(len(NS)):   # quadrado latino: nenhum N na mesma posicao em duas rodadas
            self.assertEqual(3, len({rd[p] for rd in rodadas}), p)
        vizinhos = [(rd[j], rd[j + 1]) for rd in rodadas for j in range(len(NS) - 1)]
        self.assertEqual(len(vizinhos), len(set(vizinhos)))   # Williams: nenhum par vizinho repetido na mesma ordem
        rep = [x for x in linhas if x[2].startswith("repor:")]
        self.assertEqual([["rep-N%d" % n, str(n), "repor:0-2"] for n in rodadas[2]], rep)
        self.assertEqual(18 + 6, len(linhas))
        # as rodadas do cabecalho sao as das linhas
        cab = (REGRAVACAO / "agenda-regravacao.tsv").read_text(encoding="ascii")
        self.assertIn("; ".join("r%d %s" % (r, " ".join(map(str, rd))) for r, rd in enumerate(rodadas)), cab)


if __name__ == "__main__":
    unittest.main()
