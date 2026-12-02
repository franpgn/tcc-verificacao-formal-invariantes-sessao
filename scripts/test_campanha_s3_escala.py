"""Testes da campanha de escala no conferidor, na matriz e nas entradas.

- campanha_s3_conferir.py parametros: campo opcional "nos" (inteiro >= 2 com origem; ausente, vale 3 e nao sai),
  nos-alvo isnK com K <= nos, "usuarios" (o s3_users com o nome da campanha, exclusivo com ele); subcomando nos;
  pareamento da matriz de escala (par = (celula, bloco), PD e ao menos um de PO e PL); fusao-vista --nos.
- campanha_s3_matriz.py gerar --modo escala: bracos por celula (PD e PL nas cinco; PO so na sem falha),
  semente s0 + 100 * bloco igual nos bracos e nas celulas do bloco, ordem por rodada, --blocos A-B como
  subconjunto exato da matriz inteira (mesmo i, mesma semente, levas sem execucao repetida); repor de escala por
  (celula, bloco), com --blocos.
- Esquemas das metricas de escala: a meta decisoes-controlador/1.4 passa junto da 1.3 (a 1.2
  e recusada, com a mensagem das duas aceitas); a trilha de observaveis nao tem esquema conferido (o fusao-trilha
  so le nos_esperados da meta e as amostras), entao a 1.3 passa junto da 1.2. Rotulo da carga: campo de topo "carga"
  do JSON da campanha, conferido e impresso por ultimo pelo subcomando parametros.
- cluster/escala: entradas oficiais copiadas com SHA256SUMS, os cinco JSON derivados (so nos, nos-alvo e a carga da
  escala fraca: 13 n + 1 usuarios, administrador 15 / n s, 10 n / 3 contas de bloqueio; a N3 com a carga da oficial)
  e as cinco matrizes reproduzidas pelo comando registrado; contagem da primeira leva, 33 por N e 165 no total; a
  campanha de reciprocidade (N3, F2, PD e PL, blocos 0-2 com as sementes da N3, so --s3-users 20 e --s3-think-ms
  1000), 6 execucoes.

Uso: python -I scripts/test_campanha_s3_escala.py
"""
import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

AQUI = Path(__file__).resolve().parent
RAIZ = AQUI.parent
ESCALA = RAIZ / "cluster" / "escala"
sys.path.insert(0, str(AQUI))
import campanha_s3_conferir as cc  # noqa: E402
import campanha_s3_matriz as cm  # noqa: E402

EXTRA = ("--t-enc-pior-s", "21")
SPEC = ("ASYNC-none:descritiva:5:PD+PO+PL,ASYNC-F1:descritiva:5:PD+PL,ASYNC-F2:teste:5:PD+PL,"
        "ASYNC-F3:descritiva:5:PD+PL,ASYNC-F4:descritiva:5:PD+PL")
NS = (2, 3, 4, 8, 10)
# escala fraca: (usuarios, administrador s, contas de bloqueio; None = padrao do programa, nao passado)
CARGA = {2: (27, 7.5, 7), 3: (40, 5, None), 4: (53, 3.75, 13), 8: (105, 1.875, 27), 10: (131, 1.5, 33)}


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


def gerar(d, nome="m.tsv", spec=SPEC, s0=902000, ordem=20261113, blocos=None):
    saida = Path(d) / nome
    args = ["gerar", "--modo", "escala", "--nucleo", spec, "--ordem-seed", str(ordem), "--s0", str(s0),
            "--passo-semente", "100", "--i0", "0", "--b0", "0", "--saida", str(saida)]
    if blocos:
        args += ["--blocos", blocos]
    rc, out, err = matriz(*args)
    assert rc == 0, err
    return saida


def checagem(saida, x, veredito):
    d = Path(saida) / ("exec-%04d-%s-%s" % (int(x["i"]), x["celula"], x["braco"]))
    d.mkdir(parents=True, exist_ok=True)
    (d / "checagem.json").write_text(json.dumps({"i": int(x["i"]), "veredito": veredito, "motivos": []}),
                                     encoding="utf-8")


class Parametros(unittest.TestCase):
    def rodar(self, obj, *extra):
        with tempfile.TemporaryDirectory() as d:
            return conferir("parametros", *EXTRA, *extra, "--arquivo", str(escrever(d, "p.json", obj)))

    def test_sem_nos_saida_de_antes(self):
        rc, out, err = self.rodar(base())
        self.assertEqual(0, rc, err)
        self.assertNotIn("nos", dict(saida_dict(out)))
        self.assertEqual(set(cc.PARAMETROS), {k for k, _v in saida_dict(out)})

    def test_nos_presente_sai_por_ultimo(self):
        obj = base(f2_no="isn2", f4_no="isn2")
        obj["parametros"]["nos"] = {"valor": 2, "origem": "escala"}
        rc, out, err = self.rodar(obj)
        self.assertEqual(0, rc, err)
        self.assertEqual(("nos", "2"), saida_dict(out)[-1])

    def test_nos_alvo_contra_n(self):
        casos = {(2, "isn2"): 0, (2, "isn3"): 2, (10, "isn10"): 0, (10, "isn11"): 2, (3, "isn4"): 2, (4, "isn4"): 0,
                 (2, "isn0"): 2, (2, "isn02"): 2}
        for (n, no), esperado in casos.items():
            with self.subTest(n=n, no=no):
                obj = base(f2_no=no, f4_no="isn2", f1_no="isn2")
                obj["parametros"]["nos"] = {"valor": n, "origem": "escala"}
                rc, _out, err = self.rodar(obj)
                self.assertEqual(esperado, rc, err)
                if rc:
                    self.assertIn("isn1..isn%d" % n, err)

    def test_nos_invalido(self):
        for valor, origem in ((1, "x"), (0, "x"), ("2", "x"), (True, "x"), (2.0, "x"), (2, ""), (2, None)):
            with self.subTest(valor=valor, origem=origem):
                obj = base()
                obj["parametros"]["nos"] = {"valor": valor, "origem": origem}
                rc, _out, err = self.rodar(obj)
                self.assertEqual(2, rc, err)

    def test_usuarios_vai_como_s3_users(self):
        obj = base()
        obj["parametros"]["usuarios"] = {"valor": 40, "origem": "PROVISORIO"}
        rc, out, err = self.rodar(obj)
        self.assertEqual(0, rc, err)
        self.assertIn(("s3_users", "40"), saida_dict(out))
        self.assertNotIn("usuarios", dict(saida_dict(out)))
        # mesma saida que com s3_users
        obj2 = base()
        obj2["parametros"]["s3_users"] = {"valor": 40, "origem": "PROVISORIO"}
        rc2, out2, _ = self.rodar(obj2)
        self.assertEqual((0, out), (rc2, out2))

    def test_usuarios_recusas(self):
        casos = {"com s3_users": {"usuarios": {"valor": 40, "origem": "x"}, "s3_users": {"valor": 40, "origem": "x"}},
                 "sem origem": {"usuarios": {"valor": 40, "origem": ""}},
                 "negativo": {"usuarios": {"valor": -1, "origem": "x"}},
                 "real": {"usuarios": {"valor": 4.5, "origem": "x"}}}
        for nome, extra in casos.items():
            with self.subTest(caso=nome):
                obj = base()
                obj["parametros"].update(extra)
                rc, _out, err = self.rodar(obj)
                self.assertEqual(2, rc, err)

    def test_subcomando_nos(self):
        with tempfile.TemporaryDirectory() as d:
            obj = base()
            self.assertEqual((0, "nos\t3\tpadrao\n"), conferir("nos", "--arquivo", str(escrever(d, "a.json", obj)))[:2])
            obj["parametros"]["nos"] = {"valor": 8, "origem": "x"}
            self.assertEqual((0, "nos\t8\tparametros\n"),
                             conferir("nos", "--arquivo", str(escrever(d, "b.json", obj)))[:2])
            obj["parametros"]["nos"] = {"valor": 1, "origem": "x"}
            self.assertEqual(2, conferir("nos", "--arquivo", str(escrever(d, "c.json", obj)))[0])
            self.assertEqual(4, conferir("nos", "--arquivo", str(Path(d) / "nao.json"))[0])


class EsquemasDoRamoDeMetricas(unittest.TestCase):
    """Esquemas aceitos para as metricas de escala (decisoes 1.4, observaveis 1.3)."""

    def meta(self, d, esquema):
        m = {"tipo": "meta", "esquema": esquema, "modo": "shadow", "param_sha256": "a" * 64, "atuador": "nulo",
             "politica": "nenhuma", "parametros_politica": None}
        return escrever(d, "decisoes-rep-001.jsonl", json.dumps(m) + "\n" + json.dumps({"tipo": "fim"}) + "\n")

    def test_decisoes_14_e_13_aceitas_12_recusada(self):
        self.assertEqual(("decisoes-controlador/1.3", "decisoes-controlador/1.4"), cc.ESQUEMAS_DECISOES)
        with tempfile.TemporaryDirectory() as d:
            for esq, esperado in (("decisoes-controlador/1.4", 0), ("decisoes-controlador/1.3", 0),
                                  ("decisoes-controlador/1.2", 5), ("decisoes-controlador/1.5", 5)):
                with self.subTest(esquema=esq):
                    rc, out, err = conferir("meta", "--decisoes", str(self.meta(d, esq)), "--braco", "A",
                                            "--param-sha256", "a" * 64)
                    self.assertEqual(esperado, rc, out + err)
                    if rc:
                        self.assertIn("decisoes-controlador/1.3 ou decisoes-controlador/1.4", err)

    def test_observaveis_13_e_12_no_fusao_trilha(self):
        end = 1763035200000 * 10**6
        with tempfile.TemporaryDirectory() as d:
            mk = escrever(d, "m.txt", "fault=F2 node=isn3 event=end t_epoch_ns=%d\n" % end)
            res = {}
            for esq in ("observaveis-controlador/1.2", "observaveis-controlador/1.3"):
                linhas = [{"tipo": "meta", "esquema": esq, "nos_esperados": 3}]
                for k in range(3):
                    linhas.append({"tipo": "topologia", "t_ns": end + (k * 2 + 1) * 10**9,
                                   "por_no": [{"respondeu": True, "numero_de_nos": 3 if k else 2}] * 3})
                obs = escrever(d, "o.jsonl", "".join(json.dumps(x) + "\n" for x in linhas))
                rc, out, err = conferir("fusao-trilha", "--observaveis", str(obs), "--marcadores", str(mk))
                self.assertEqual(0, rc, err)
                res[esq] = json.loads(out)["t_fusao_ns"]
            self.assertEqual({end + 3 * 10**9}, set(res.values()))


class RotuloDaCarga(unittest.TestCase):
    def rodar(self, obj):
        with tempfile.TemporaryDirectory() as d:
            return conferir("parametros", *EXTRA, "--arquivo", str(escrever(d, "p.json", obj)))

    def test_rotulo_impresso_por_ultimo(self):
        for rot in ("L+", "reciprocidade"):
            obj = base()
            obj["carga"] = rot
            rc, out, err = self.rodar(obj)
            self.assertEqual(0, rc, err)
            self.assertEqual(("carga", rot), saida_dict(out)[-1])

    def test_sem_rotulo_saida_de_antes(self):
        rc, out, _ = self.rodar(base())
        self.assertNotIn("carga", dict(saida_dict(out)))

    def test_rotulo_invalido(self):
        for rot in ("", "L +", 3, None, "x" * 41, "a/b"):
            with self.subTest(rotulo=rot):
                obj = base()
                obj["carga"] = rot
                self.assertEqual(2, self.rodar(obj)[0])


class Pareamento(unittest.TestCase):
    def test_matriz_de_escala_aceita(self):
        with tempfile.TemporaryDirectory() as d:
            rc, out, err = conferir("pareamento", "--matriz", str(gerar(d)))
            self.assertEqual(0, rc, err)
            r = dict(saida_dict(out))
            self.assertEqual("25", r["blocos_escala"])
            self.assertEqual("55", r["linhas"])
            self.assertTrue(r["formato"].startswith("escala"))

    def mudar(self, d, f):
        p = gerar(d)
        cab, ls = ler_tsv(p)
        f(ls)
        q = Path(d) / "x.tsv"
        q.write_text("\t".join(cab) + "\n" + "".join("\t".join(x[c] for c in cab) + "\n" for x in ls),
                     encoding="ascii")
        return conferir("pareamento", "--matriz", str(q))

    def test_recusas(self):
        def sem_pd(ls):
            ls[:] = [x for x in ls if not (x["braco"] == "PD" and x["celula"] == "ASYNC-F2" and x["bloco"] == "1")]

        def pd_duas_vezes(ls):
            x = next(x for x in ls if x["braco"] == "PL" and x["celula"] == "ASYNC-F1" and x["bloco"] == "0")
            x["braco"], x["controlador"] = "PD", "off"

        def controlador_errado(ls):
            next(x for x in ls if x["braco"] == "PD")["controlador"] = "shadow"

        def semente_diferente(ls):
            next(x for x in ls if x["braco"] == "PL" and x["celula"] == "ASYNC-F3")["seed"] = "1"

        def braco_fatorial(ls):
            x = next(x for x in ls if x["braco"] == "PL")
            x["braco"], x["fusao"] = "AL", "a1"

        for nome, f in (("sem PD", sem_pd), ("PD duas vezes", pd_duas_vezes), ("controlador", controlador_errado),
                        ("semente", semente_diferente), ("AL na escala", braco_fatorial)):
            with self.subTest(caso=nome), tempfile.TemporaryDirectory() as d:
                rc, _out, err = self.mudar(d, f)
                self.assertEqual(5, rc, nome)

    def test_pd_so_na_de_14_colunas(self):
        with tempfile.TemporaryDirectory() as d:
            cab, ls = ler_tsv(gerar(d))
            cab = cab[:-1]
            q = Path(d) / "x.tsv"
            q.write_text("\t".join(cab) + "\n" + "".join("\t".join(x[c] for c in cab) + "\n" for x in ls),
                         encoding="ascii")
            rc, _out, err = conferir("pareamento", "--matriz", str(q))
            self.assertEqual(5, rc)
            self.assertIn("so na matriz fatorial", err)

    def test_fusao_vista_nos(self):
        with tempfile.TemporaryDirectory() as d:
            logs = escrever(d, "l.txt", "isn2\t2026-11-13 12:00:01,000 ISPN000093 x\n")
            mk = escrever(d, "m.txt", "fault=F2 node=isn2 event=end t_epoch_ns=%d\n" % (1763035200000 * 10**6))
            rc, out, err = conferir("fusao-vista", "--logs", str(logs), "--marcadores", str(mk), "--nos", "isn1,isn2")
            self.assertEqual(0, rc, err)
            self.assertEqual(["isn1", "isn2"], sorted(json.loads(out)["por_no"]))
            rc, out, _ = conferir("fusao-vista", "--logs", str(logs), "--marcadores", str(mk))
            self.assertEqual(["isn1", "isn2", "isn3"], sorted(json.loads(out)["por_no"]))
            self.assertEqual(2, conferir("fusao-vista", "--logs", str(logs), "--marcadores", str(mk), "--nos",
                                         "a,b")[0])


class MatrizEscala(unittest.TestCase):
    def test_desenho_da_campanha(self):
        with tempfile.TemporaryDirectory() as d:
            cab, ls = ler_tsv(gerar(d))
            self.assertEqual(list(cm.COLUNAS_FATORIAL), cab)
            self.assertEqual(55, len(ls))
            self.assertEqual(list(range(55)), [int(x["i"]) for x in ls])
            por = {}
            for x in ls:
                por.setdefault((x["celula"], x["bloco"]), []).append(x)
                self.assertEqual({"PD": "off", "PO": "shadow", "PL": "active"}[x["braco"]], x["controlador"])
                self.assertEqual("pnn", x["fusao"])
                self.assertEqual(902000 + 100 * int(x["bloco"]), int(x["seed"]))
                self.assertEqual(int(x["bloco"]) + 1, int(x["rodada"]))
            self.assertEqual(25, len(por))
            for (cel, _b), xs in por.items():
                esperado = ["PD", "PL", "PO"] if cel == "ASYNC-none" else ["PD", "PL"]
                self.assertEqual(esperado, sorted(x["braco"] for x in xs), cel)
            # a rodada k tem o bloco k - 1 de cada celula, contiguo, antes da rodada seguinte
            self.assertEqual(sorted(int(x["bloco"]) for x in ls), [int(x["bloco"]) for x in ls])

    def test_levas_subconjunto_exato(self):
        with tempfile.TemporaryDirectory() as d:
            inteira = ler_tsv(gerar(d))[1]
            l1 = ler_tsv(gerar(d, "a.tsv", blocos="0-2"))[1]
            l2 = ler_tsv(gerar(d, "b.tsv", blocos="3-4"))[1]
            self.assertEqual(33, len(l1))
            self.assertEqual(22, len(l2))
            self.assertEqual(inteira, l1 + l2)
            self.assertFalse({x["i"] for x in l1} & {x["i"] for x in l2})
            self.assertEqual(inteira[:11], ler_tsv(gerar(d, "c.tsv", blocos="0"))[1])

    def test_recusas(self):
        with tempfile.TemporaryDirectory() as d:
            s = str(Path(d) / "x.tsv")
            comum = ["--ordem-seed", "1", "--s0", "902000", "--passo-semente", "100", "--i0", "0", "--b0", "0",
                     "--saida", s]
            for spec in ("ASYNC-none:descritiva:3:PO+PL", "ASYNC-none:descritiva:3:PD", "ASYNC-none:descritiva:3",
                         "ASYNC-none:descritiva:3:PD+PD", "ASYNC-none:descritiva:3:PD+AL",
                         "ASYNC-none:descritiva:0:PD+PL", "ASYNC-none:x:3:PD+PL",
                         "ASYNC-none:descritiva:3:PD+PL,ASYNC-none:descritiva:3:PD+PO"):
                with self.subTest(spec=spec):
                    self.assertEqual(2, matriz("gerar", "--modo", "escala", "--nucleo", spec, *comum)[0])
            self.assertEqual(2, matriz("gerar", "--modo", "escala", "--nucleo", SPEC, "--blocos", "3-2", *comum)[0])
            self.assertEqual(2, matriz("gerar", "--modo", "escala", "--nucleo", SPEC, "--blocos", "7-9", *comum)[0])
            self.assertEqual(2, matriz("gerar", "--modo", "fatorial", "--nucleo", "ASYNC-F2:teste:1", "--blocos",
                                       "0-0", *comum)[0])
            self.assertFalse(Path(s).exists())

    def test_repor_por_celula_e_bloco_com_levas(self):
        with tempfile.TemporaryDirectory() as d:
            m = gerar(d)
            ls = ler_tsv(m)[1]
            for x in ls:
                if int(x["bloco"]) <= 2:
                    perdida = x["celula"] == "ASYNC-F2" and x["bloco"] == "1" and x["braco"] == "PL"
                    checagem(d, x, "DESCARTADA-INFRA" if perdida else "ACEITA")
            rep = ["repor", "--matriz", str(m), "--saida", d, "--ordem-seed", "20261113", "--s0", "902000",
                   "--passo-semente", "100", "--teto-h4", "3"]
            # sem --blocos, os blocos 3 e 4 (segunda leva) estao pendentes
            self.assertEqual(3, matriz(*rep)[0])
            rc, out, err = matriz(*rep, "--blocos", "0-2")
            self.assertEqual(0, rc, err)
            novas = ler_tsv(Path(d) / "reposicoes" / "reposicoes.tsv")[1]
            self.assertEqual(["PD", "PL"], sorted(x["braco"] for x in novas))
            self.assertEqual({("ASYNC-F2", "5", "902500", "1")},
                             {(x["celula"], x["bloco"], x["seed"], x["repoe"]) for x in novas})
            self.assertEqual({"55", "56"}, {x["i"] for x in novas})
            # de novo: nada a repor
            rc, out, err = matriz(*rep, "--blocos", "0-2")
            self.assertEqual(0, rc, err)
            self.assertIn("0 linha(s) nova(s)", out)
            # a segunda leva, depois de rodar, perde o bloco 3 do none: o proximo bloco livre e o 6
            for x in ls:
                if int(x["bloco"]) >= 3:
                    checagem(d, x, "RECUSADA" if (x["celula"], x["bloco"], x["braco"]) == ("ASYNC-none", "3", "PO")
                             else "ACEITA")
            for x in novas:
                checagem(d, x, "ACEITA")
            rc, out, err = matriz(*rep, "--blocos", "3-4")
            self.assertEqual(0, rc, err)
            todas = ler_tsv(Path(d) / "reposicoes" / "reposicoes.tsv")[1]
            ult = [x for x in todas if x["bloco"] == "6"]
            self.assertEqual(["PD", "PL", "PO"], sorted(x["braco"] for x in ult))
            self.assertEqual({"ASYNC-none"}, {x["celula"] for x in ult})
            self.assertEqual({"902600"}, {x["seed"] for x in ult})

    def test_repor_blocos_so_na_escala(self):
        with tempfile.TemporaryDirectory() as d:
            m = Path(d) / "f.tsv"
            self.assertEqual(0, matriz("gerar", "--modo", "fatorial", "--nucleo", "ASYNC-F2:teste:1", "--ordem-seed",
                                       "1", "--s0", "800000", "--passo-semente", "100", "--i0", "0", "--b0", "0",
                                       "--saida", str(m))[0])
            self.assertEqual(2, matriz("repor", "--matriz", str(m), "--saida", d, "--ordem-seed", "1", "--s0",
                                       "800000", "--passo-semente", "100", "--teto-h4", "1", "--blocos", "0-0")[0])


class EntradasDaEscala(unittest.TestCase):
    def sums(self, d):
        out = {}
        for l in (d / "SHA256SUMS").read_text(encoding="ascii").splitlines():
            h, nome = l.split("  ", 1)
            out[nome] = h
        return out

    def test_entradas_oficiais(self):
        d = ESCALA / "entradas"
        s = self.sums(d)
        prefixos = {"controlador-avaliacao-s3.json": "163b88b0", "referencia-S3-async.json": "dec07fb7",
                    "campanha-s3-avaliacao.json": "5959a349", "matriz-fatorial.tsv": "406a845c"}
        self.assertEqual(set(prefixos), set(s))
        for nome, pre in prefixos.items():
            h = hashlib.sha256((d / nome).read_bytes()).hexdigest()
            self.assertEqual(s[nome], h, nome)
            self.assertTrue(h.startswith(pre), nome)

    def test_campanhas_derivadas(self):
        s = self.sums(ESCALA)
        b = json.loads((ESCALA / "entradas" / "campanha-s3-avaliacao.json").read_text(encoding="utf-8"))
        total = 0
        for n in NS:
            js, mt = ESCALA / ("campanha-escala-N%d.json" % n), ESCALA / ("matriz-escala-N%d.tsv" % n)
            with self.subTest(n=n):
                for f in (js, mt):
                    self.assertEqual(s[f.name], hashlib.sha256(f.read_bytes()).hexdigest())
                o = json.loads(js.read_text(encoding="utf-8"))
                ps, bs = o["parametros"], b["parametros"]
                self.assertEqual(n, ps["nos"]["valor"])
                # escala fraca: 13 n + 1 usuarios, administrador 15 / n s, 10 n / 3 contas de bloqueio
                usu, adm, lim = CARGA[n]
                self.assertEqual(13 * n + 1, usu)
                self.assertEqual((usu, adm), (ps["usuarios"]["valor"], ps["s3_admin_mean_sec"]["valor"]))
                self.assertAlmostEqual(15 / n, adm)
                self.assertEqual(lim, ps["s3_limit_accounts"]["valor"] if "s3_limit_accounts" in ps else None)
                self.assertNotIn("s3_users", ps)
                rede = "isn3" if n >= 3 else "isn2"
                self.assertEqual({"f1_no": "isn2", "f3_no": "isn2", "f2_no": rede, "f4_no": rede},
                                 {k: ps[k]["valor"] for k in ("f1_no", "f2_no", "f3_no", "f4_no")})
                # so nos, a carga da escala fraca e os nos-alvo mudam (valor e origem); o resto da carga L+ e o mesmo
                outros = {k for k in set(ps) | set(bs) if ps.get(k) != bs.get(k)}
                self.assertEqual({"nos", "usuarios", "s3_users", "s3_admin_mean_sec", "f1_no", "f2_no", "f3_no",
                                  "f4_no"} | ({"s3_limit_accounts"} if lim is not None else set()), outros)
                rc, out, err = conferir("parametros", *EXTRA, "--sonda-replay", "--arquivo", str(js))
                self.assertEqual(0, rc, err)
                sd = saida_dict(out)
                self.assertIn(("nos", str(n)), sd)
                self.assertIn(("s3_users", str(usu)), sd)
                self.assertIn(("s3_admin_mean_sec", str(adm)), sd)
                self.assertEqual("L+", o["carga"])
                self.assertEqual(("carga", "L+"), sd[-1])
                if n == 3:   # a carga da N3 e a da avaliacao oficial, byte a byte na saida do conferidor
                    rc0, out0, _ = conferir("parametros", *EXTRA, "--sonda-replay", "--arquivo",
                                            str(ESCALA / "entradas" / "campanha-s3-avaliacao.json"))
                    self.assertEqual(0, rc0)
                    carga = lambda t: [x for x in saida_dict(t) if x[0].startswith("s3_")]
                    self.assertEqual(carga(out0), carga(out))
                # a matriz sai do comando registrado, com s0 = 900000 + 1000 n
                info = o["escala"]["matriz"]
                self.assertEqual(900000 + 1000 * n, info["s0"])
                self.assertEqual(hashlib.sha256(mt.read_bytes()).hexdigest(), info["sha256"])
                with tempfile.TemporaryDirectory() as d:
                    self.assertEqual(mt.read_bytes(), gerar(d, s0=info["s0"], ordem=info["ordem_seed"]).read_bytes())
                self.assertEqual(0, conferir("pareamento", "--matriz", str(mt))[0])
                ls = ler_tsv(mt)[1]
                leva1 = [x for x in ls if int(x["bloco"]) <= 2]
                self.assertEqual(33, len(leva1))
                self.assertEqual({"PD": 15, "PL": 15, "PO": 3},
                                 {br: sum(1 for x in leva1 if x["braco"] == br) for br in ("PD", "PL", "PO")})
                self.assertEqual({"0-2": 33, "3-4": 22}, info["execucoes_por_leva"])
                self.assertTrue(all(900000 + 1000 * n <= int(x["seed"]) < 900000 + 1000 * (n + 1) for x in ls))
                total += len(leva1)
        self.assertEqual(165, total)

    def test_reciprocidade(self):
        s = self.sums(ESCALA)
        js, mt = ESCALA / "campanha-escala-N3-reciprocidade.json", ESCALA / "matriz-escala-N3-reciprocidade.tsv"
        for f in (js, mt):
            self.assertEqual(s[f.name], hashlib.sha256(f.read_bytes()).hexdigest())
        b = json.loads((ESCALA / "entradas" / "campanha-s3-avaliacao.json").read_text(encoding="utf-8"))["parametros"]
        o = json.loads(js.read_text(encoding="utf-8"))
        ps = o["parametros"]
        self.assertEqual("reciprocidade", o["carga"])
        self.assertEqual((3, 20, 1000), (ps["nos"]["valor"], ps["usuarios"]["valor"], ps["s3_think_ms"]["valor"]))
        # so duas mudancas na carga L+ (usuarios e pensar); o resto, inclusive o administrador, e o da oficial
        outros = {k for k in set(ps) | set(b) if ps.get(k) != b.get(k)}
        self.assertEqual({"nos", "usuarios", "s3_users", "s3_think_ms", "f1_no", "f2_no", "f3_no", "f4_no"}, outros)
        self.assertEqual(0, conferir("parametros", *EXTRA, "--sonda-replay", "--arquivo", str(js))[0])
        ls = ler_tsv(mt)[1]
        self.assertEqual(6, len(ls))
        self.assertEqual({"ASYNC-F2"}, {x["celula"] for x in ls})
        self.assertEqual({"PD": 3, "PL": 3}, {br: sum(1 for x in ls if x["braco"] == br) for br in ("PD", "PL")})
        # os blocos 0-2 com as sementes da campanha N3
        n3 = {(x["bloco"], x["seed"]) for x in ler_tsv(ESCALA / "matriz-escala-N3.tsv")[1] if int(x["bloco"]) <= 2}
        self.assertEqual(n3, {(x["bloco"], x["seed"]) for x in ls})
        self.assertEqual({"903000", "903100", "903200"}, {x["seed"] for x in ls})


if __name__ == "__main__":
    unittest.main()
