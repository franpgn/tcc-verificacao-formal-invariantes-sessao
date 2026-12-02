"""Testes do analysis/escala.py e do analysis/energia_rapl_host.py com dados sinteticos.

Roda com unittest (python -E -P -m unittest discover -s analysis -p "test_escala*.py") e com pytest. Campanha
sintetica no formato da avaliacao oficial: N em {3, 4}, celulas F2 e sem falha, bracos PD e PL nas duas e PO so na
sem falha (como na campanha de escala), 3 ou 5 blocos, e uma carga de reciprocidade (N = 3, F2, PD e PL, outro
tempo de pensar).
"""
import csv
import json
import sys
import tempfile
import unittest
from pathlib import Path

AQUI = Path(__file__).resolve().parent
sys.path.insert(0, str(AQUI))
import calibracao_s3  # noqa: E402
import escala  # noqa: E402
import energia_rapl_host as rapl  # noqa: E402
from test_comparar_bracos import escrever_exec, iso  # noqa: E402

S = 1_000_000_000
MS = 1_000_000
T0 = 1_761_566_400 * S
DUR = 30                      # s de carga
INI_F, FIM_F = T0 + 10 * S, T0 + 20 * S   # janela da falha (fase durante)
CAB_V2 = ("t_epoch_ns,fonte,cpu_usec_acum,mem_bytes,steal_usec_acum,estado,rx_bytes_acum,tx_bytes_acum,n_threads")


def acoes(passo_ms=10, p_erro=0.0, lat_ms=2):
    out = []
    for i in range(DUR * 1000 // passo_ms):
        t = T0 + i * passo_ms * MS
        falha = p_erro > 0 and i % int(1 / p_erro) == 0
        out.append((t, t + lat_ms * MS + (1000 * MS if falha else 0), 0, 1, falha))
    return out


def recursos_v2(d, n_nos, com_controle, cpu_vm_por_s=2_000_000, rx_por_s=1000):
    """recursos-rep-001.csv (recursos/2) amostrado a cada 1 s de T0 - 1 s a T0 + DUR + 1 s; o net:isn1 reinicia no
    meio (no religado: o acumulado volta a zero)."""
    linhas = [CAB_V2]
    for k in range(DUR + 3):
        t = T0 + (k - 1) * S
        for i in range(1, n_nos + 1):
            linhas.append("%d,cg:isn%d,%d,1000,,ok,,," % (t, i, 300_000 * k))
        linhas.append("%d,pid:workload,%d,1000,,ok,,," % (t, 500_000 * k))
        linhas.append("%d,thr:controle,%d,,,ok,,,%d" % (t, (20_000 * k) if com_controle else 0, 9 if com_controle else 0))
        linhas.append("%d,thr:resto,%d,,,ok,,,80" % (t, 480_000 * k))
        for i in range(1, n_nos + 1):
            v = rx_por_s * k if not (i == 1 and k >= 16) else rx_por_s * (k - 16)
            linhas.append("%d,net:isn%d,,,,ok,%d,%d," % (t, i, v, 2 * v))
        linhas.append("%d,vm,%d,1000,0,ok,,," % (t, cpu_vm_por_s * k))
    # linha final do coletor: 50 000 us de CPU por s desde a primeira amostra (T0 - 1 s)
    linhas.append("%d,coletor,%d,5000000,,ok,,," % (t, 50_000 * (DUR + 2)))
    (Path(d) / "recursos-rep-001.csv").write_text("\n".join(linhas) + "\n", encoding="utf-8")
    meta = {"contrato": "recursos/2", "clk_tck": 100, "nproc": 4, "intervalo_ms": 1000}
    (Path(d) / "recursos-meta-rep-001.json").write_text(json.dumps(meta), encoding="utf-8")


def trilhas(d, braco, n_janelas=6):
    """decisoes 1.4 e observaveis 1.3 minimos, com custo_avaliar_ns e linhas custo (CPU 2 ms por janela, 40
    leituras e 3 escritas por janela de 5 s, 10 pedidos REST por janela)."""
    modo = "shadow" if braco == "PO" else "active"
    meta = {"tipo": "meta", "esquema": "decisoes-controlador/1.4", "rep": 1, "modo": modo,
            "parametros": {"w_ns": 5 * S}, "param_sha256": "a" * 64, "atuador": "x", "politica": "por-assinatura"}
    dec = [meta]
    obs = [{"tipo": "meta", "esquema": "observaveis-controlador/1.3", "nos_esperados": 3, "modo": modo}]
    for j in range(n_janelas):
        fim = T0 + (j + 1) * 5 * S
        dec.append({"tipo": "decisao", "t_fim_ns": fim, "t_decisao_ns": fim + 200 * MS, "modo": modo,
                    "perfil": "NORMAL", "transicao": False, "regra": "NENHUMA", "motivos": ["ESTAVEL"],
                    "severidade": "NENHUMA", "sinais": {}, "param_sha256": "a" * 64,
                    "custo_avaliar_ns": 1000 * (j + 1), "custo_resumos_ns": 50})
        obs.append({"tipo": "topologia", "t_ns": fim - S, "anomala": False, "nos_min": 3,
                    "por_no": [{"no": "a", "respondeu": True, "numero_de_nos": 3, "motivo": "ok", "anomalo": False,
                                "rtt_ns": 3 * MS}], "t_inicio_ns": fim - S - 4 * MS, "duracao_ns": 4 * MS})
        obs.append({"tipo": "defasagem", "t_inicio_ns": fim - 5 * S, "t_ns": fim - 5 * S + 20 * MS,
                    "custo": {"escritas": 3, "leituras": 40}})
        obs.append({"tipo": "custo", "t_fim_janela_ns": fim, "t_ns": fim + 200 * MS, "threads_controle": 9,
                    "cpu_ns_controle": 2 * MS * (j + 1), "alocado_bytes_controle": 1024 * (j + 1), "threads_http": 2,
                    "cpu_ns_http": MS * (j + 1), "rest_saude_pedidos": 10 * (j + 1), "rest_atuador_pedidos": 0,
                    "rest_guarda_pedidos": None, "hotrod_sonda_escritas": 3 * (j + 1),
                    "hotrod_sonda_leituras": 40 * (j + 1)})
    if braco == "PL":
        dec.append({"tipo": "politica", "t_fim_janela_ns": T0 + 15 * S, "politica": "P1", "no": "isn3"})
    dec.append({"tipo": "fim", "decisoes": n_janelas, "linhas_perdidas": 0})
    obs.append({"tipo": "fim", "linhas_perdidas": 0})
    (Path(d) / "decisoes-rep-001.jsonl").write_text("".join(json.dumps(o) + "\n" for o in dec), encoding="utf-8")
    (Path(d) / "observaveis-rep-001.jsonl").write_text("".join(json.dumps(o) + "\n" for o in obs), encoding="utf-8")


def execucao(raiz, i, n_nos, falha, braco, bloco, think_ms=500, n_viol=0, usuarios=None, carga=None):
    celula = "ASYNC-%s" % falha
    d = Path(raiz) / ("exec-%04d-%s-n%d-%s" % (i, celula, n_nos, braco))
    marc = (INI_F, FIM_F) if falha != "none" else None
    viol = [(INI_F + (k + 1) * 100 * MS, "I1", "") for k in range(n_viol)]
    escrever_exec(d, acoes=acoes(p_erro=0.02 if falha != "none" else 0.0), marcadores=marc, violacoes=viol)
    if marc is None and (d / "marcadores.txt").exists():
        (d / "marcadores.txt").unlink()
    servidores = ",".join("127.0.0.1:%d" % (11222 + k) for k in range(n_nos))
    usuarios = usuarios if usuarios is not None else 13 * n_nos
    ej = {"i": i, "celula": celula, "falha": falha, "braco": braco, "bloco": str(bloco), "seed": 800000 + bloco,
          "controller": {"PD": "off", "PO": "shadow", "PL": "active"}[braco],
          "comando": ["java", "-jar", "x.jar", "--scenario", "S3", "--duration", "300", "--servers", servidores,
                      "--s3-users", str(usuarios), "--s3-think-ms", str(think_ms), "--s3-admin-mean-sec",
                      "%g" % (5 * 3 / n_nos), "--s3-limit-accounts", str(10 * n_nos // 3)],
          "ancora_ms": T0 // MS, "sinal_fim_carga": {"recebido_ms": (T0 + DUR * S) // MS}}
    if carga:
        ej["carga"] = carga
    (d / "execucao.json").write_text(json.dumps(ej), encoding="utf-8")
    (d / "checagem.json").write_text(json.dumps({"veredito": "ACEITA"}), encoding="utf-8")
    recursos_v2(d, n_nos, braco != "PD", cpu_vm_por_s=2_000_000 + (100_000 if braco == "PL" else 0))
    if braco != "PD":
        trilhas(d, braco)
    return d


def campanha(raiz, blocos=3, ns=(3, 4)):
    i = 0
    for n in ns:
        for falha in ("F2", "none"):
            for b in range(blocos):
                bracos = ("PD", "PL", "PO") if falha == "none" else ("PD", "PL")
                for br in bracos:
                    n_viol = 0 if falha == "none" else (6 + b if br == "PD" else b % 2)
                    execucao(raiz, i, n, falha, br, b, n_viol=n_viol)
                    i += 1


class Base(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def tsv(self, nome):
        with open(self.d / "saida" / nome, encoding="utf-8") as fh:
            return list(csv.DictReader(fh, delimiter="\t"))


class Unidades(Base):

    def test_clopper_pearson_igual_ao_oficial(self):
        for x, n in ((0, 10), (1, 10), (3, 50), (7, 200), (10, 10), (0, 3000)):
            a = escala.clopper_pearson(x, n)
            b = calibracao_s3.clopper_pearson(x, n)
            self.assertAlmostEqual(a[0], b[0], places=9, msg=(x, n))
            self.assertAlmostEqual(a[1], b[1], places=9, msg=(x, n))
        lo, hi = escala.clopper_pearson(300, 4000)   # o oficial transborda aqui; a forma beta nao
        self.assertTrue(0.06 < lo < 0.075 < hi < 0.09)

    def test_parametros_carga(self):
        d = execucao(self.d / "c", 0, 8, "F2", "PD", 0)
        ej = json.loads((d / "execucao.json").read_text(encoding="utf-8"))
        p = escala.parametros_carga(ej)
        self.assertEqual(104, p["s3_users"])
        self.assertEqual(500, p["s3_think_ms"])
        self.assertAlmostEqual(1.875, p["s3_admin_mean_sec"])
        self.assertEqual(26, p["s3_limit_accounts"])
        self.assertEqual("p500", escala.rotulo_carga(ej, p))
        self.assertEqual(8, rapl.n_nos(ej))
        ej["carga"] = "L+"
        self.assertEqual("L+", escala.rotulo_carga(ej, p))

    def test_delta_contador_com_reinicio(self):
        soma, dur = escala._delta_contador([(0, 0), (S, 100), (2 * S, 200), (3 * S, 30), (4 * S, 130)], 0, 4 * S)
        self.assertEqual(200 + 30 + 100, soma)
        self.assertEqual(4.0, dur)

    def test_exposicao(self):
        d = execucao(self.d / "c", 0, 3, "F2", "PD", 0, n_viol=4)
        e = escala.exposicao(d, 60 * S, "marcadores.txt")
        # acoes a cada 10 ms com inicio em [INI_F, FIM_F] (fechado nas duas pontas, como em fases.fase_de)
        self.assertEqual(1001, e["exp_n_acoes"])
        self.assertEqual(4, e["exp_v"])
        self.assertAlmostEqual(4 / 1001, e["exp_p"])
        lo, hi = calibracao_s3.clopper_pearson(4, 1001)
        self.assertAlmostEqual(lo, e["exp_cp_lo"], places=9)
        self.assertAlmostEqual(hi, e["exp_cp_hi"], places=9)
        self.assertIsNone(e["exp_regra_tres_3n"])
        z = escala.exposicao(execucao(self.d / "c", 1, 3, "F2", "PL", 0, n_viol=0), 60 * S, "marcadores.txt")
        self.assertEqual(0, z["exp_v"])
        self.assertAlmostEqual(3 / 1001, z["exp_regra_tres_3n"])
        sem = escala.exposicao(execucao(self.d / "c", 2, 3, "none", "PD", 0), 60 * S, "marcadores.txt")
        self.assertIsNone(sem["exp_p"])
        self.assertIn("sem falha", sem["exp_motivo"])


class Campanha(Base):

    def rodar(self, blocos=3, **kw):
        campanha(self.d / "camp", blocos=blocos)
        return escala.analisar([self.d / "camp"], 60, self.d / "saida", n_boot=500, **kw)

    def test_por_execucao(self):
        r = self.rodar(com_figuras=False)
        linhas = {x["execucao"]: x for x in r["por_execucao"]}
        self.assertEqual(2 * 3 * (2 + 3), len(linhas))
        pd = next(x for x in r["por_execucao"] if x["braco"] == "PD" and x["falha"] == "F2" and x["n_nos"] == 3)
        pl = next(x for x in r["por_execucao"] if x["braco"] == "PL" and x["falha"] == "F2" and x["n_nos"] == 3)
        self.assertEqual(3000, pd["acoes"])
        self.assertEqual(3000 - 60, pd["acoes_uteis"])
        self.assertAlmostEqual(20.0, pd["erros_por_1000_acoes"])       # ERROR_TRANSPORT nas acoes com falha
        self.assertAlmostEqual(20.0, pd["falhas_percebidas_por_1000"])
        self.assertEqual(6, pd["v"])
        self.assertAlmostEqual(20.0, pd["violacoes_por_10000"])
        self.assertAlmostEqual(2.0, pd["p99_sucesso_ms"])
        self.assertAlmostEqual(1002.0, pd["p99_ms"])
        # CPU da VM: 2 CPU-s por s na janela das acoes [T0, fim da ultima + 1 ns), 2940 uteis
        dur = (max(tf for _, tf, _, _, _ in acoes(p_erro=0.02)) + 1 - T0) / 1e9   # a ultima falha termina em 30,502 s
        self.assertAlmostEqual(dur, pd["janela_recursos_s"], places=9)
        self.assertAlmostEqual(2.0 * dur * 1000 / 2940, pd["cpu_vm_s_por_1000_uteis"], places=6)
        # coletor: 0,05 CPU-s por s, uniforme; a CPU da VM sem ele e (2 - 0,05) CPU-s por s
        self.assertAlmostEqual(0.05 * dur * 1000 / 2940, pd["cpu_coletor_s_por_1000_uteis"], places=6)
        self.assertAlmostEqual(1.95 * dur * 1000 / 2940, pd["cpu_vm_sem_coletor_s_por_1000_uteis"], places=6)
        self.assertAlmostEqual(0.0, pd["cpu_thr_controle_s_por_1000_uteis"])
        self.assertAlmostEqual(0.02 * dur * 1000 / 2940, pl["cpu_thr_controle_s_por_1000_uteis"], places=6)
        self.assertAlmostEqual(3 * 0.3 * dur * 1000 / 2940, pd["cpu_nos_s_por_1000_uteis"], places=6)
        # rede: 1000 B/s de rx e 2000 de tx por no; o isn1 reinicia o contador (o incremento do intervalo do
        # reinicio e o valor novo, 0, e o anterior se perde): 30 s entre a primeira e a ultima amostra da janela
        self.assertAlmostEqual(((1000 + 2000) * 30 * 2 + (1000 + 2000) * 29) / 30 / 3, pd["rede_bytes_por_no_s"],
                               places=6)
        self.assertIsNone(pd["cpu_controle_ms_por_janela"], "PD sem trilha do controlador")
        self.assertIsNone(pd["custo_avaliar_ns_p50"])
        self.assertEqual(104 if pd["n_nos"] == 8 else 39, pd["s3_users"])
        self.assertEqual(500, pd["s3_think_ms"])
        # custo do controlador pelas linhas custo e decisoes 1.4
        self.assertAlmostEqual(2.0, pl["cpu_controle_ms_por_janela"])
        self.assertAlmostEqual(1.0, pl["cpu_http_ms_por_janela"])
        self.assertAlmostEqual(40 / 5, pl["sonda_leituras_por_s"])
        self.assertAlmostEqual(3 / 5, pl["sonda_escritas_por_s"])
        self.assertAlmostEqual(10 / 5, pl["rest_por_s"])
        self.assertEqual(3000.0, pl["custo_avaliar_ns_p50"])
        self.assertEqual(6000.0, pl["custo_avaliar_ns_p99"])
        self.assertEqual(6000.0, pl["custo_avaliar_ns_max"])
        self.assertEqual(200.0 * MS, pl["atraso_decisao_ns_p50"])
        self.assertEqual(4.0 * MS, pl["topologia_duracao_ns_p50"])
        self.assertEqual(3.0 * MS, pl["topologia_rtt_ns_p99"])
        self.assertEqual(20.0 * MS, pl["defasagem_duracao_ns_p50"])
        self.assertEqual(1, pl["p1_escolhas"])
        self.assertIsNone(pl["alarme_falso_p1"], "P1 na F2 nao e alarme falso")
        po = next(x for x in r["por_execucao"] if x["braco"] == "PO")
        self.assertFalse(po["alarme_falso_conservador"])
        self.assertIsNone(po["exp_p"])

    def test_comparacoes_dentro_de_n_e_bloco(self):
        r = self.rodar(com_figuras=False)
        comps = r["comparacoes"]
        chaves = {(c["n_nos"], c["celula"], c["comparacao"]) for c in comps}
        for n in (3, 4):
            self.assertIn((n, "ASYNC-F2", "PL_vs_PD"), chaves)
            self.assertIn((n, "ASYNC-none", "PL_vs_PD"), chaves)
            self.assertIn((n, "ASYNC-none", "PO_vs_PD"), chaves)
            self.assertIn((n, "ASYNC-none", "PL_vs_PO"), chaves)
            self.assertNotIn((n, "ASYNC-F2", "PO_vs_PD"), chaves, "sem PO na celula com falha")
            self.assertNotIn((n, "ASYNC-F2", "PL_vs_PO"), chaves)
        v = next(c for c in comps if c["n_nos"] == 3 and c["celula"] == "ASYNC-F2" and c["comparacao"] == "PL_vs_PD"
                 and c["metrica"] == "violacoes_por_10000")
        self.assertEqual(3, v["blocos"])
        # PD: 6, 7, 8 violacoes em 3000 acoes; PL: 0, 1, 0 => diferenca media por 10000 acoes
        self.assertAlmostEqual(((0 - 6) + (1 - 7) + (0 - 8)) / 3 * 10000 / 3000, v["diferenca"])
        self.assertIsNone(v["razao"], "zero violacoes em PL: razao indefinida")
        self.assertIn("zero", v["razao_motivo"])
        cpu = next(c for c in comps if c["n_nos"] == 4 and c["celula"] == "ASYNC-F2" and c["comparacao"] == "PL_vs_PD"
                   and c["metrica"] == "cpu_vm_s_por_1000_uteis")
        self.assertAlmostEqual(2.1 / 2.0, cpu["razao"], places=6)
        self.assertIsNotNone(cpu["razao_ic_t"])
        exp = next(c for c in comps if c["n_nos"] == 3 and c["celula"] == "ASYNC-F2" and c["metrica"] == "exp_p")
        self.assertLess(exp["diferenca"], 0)

    def test_cinco_blocos_e_resumo(self):
        r = self.rodar(blocos=5, com_figuras=False)
        v = next(c for c in r["comparacoes"] if c["metrica"] == "acoes" and c["comparacao"] == "PL_vs_PD")
        self.assertEqual(5, v["blocos"])
        res = {(x["n_nos"], x["celula"], x["braco"]): x for x in r["resumo"]}
        g = res[(3, "ASYNC-F2", "PD")]
        self.assertEqual(5, g["execucoes"])
        self.assertEqual(sum(6 + b for b in range(5)), g["exp_agregado_v"])
        self.assertEqual(5 * 1001, g["exp_agregado_n"])
        self.assertEqual(0, res[(3, "ASYNC-none", "PL")]["alarme_falso_conservador:execucoes"])

    def test_tendencia_e_arquivos(self):
        r = self.rodar(com_figuras=True)
        t = {(x["braco"], x["metrica"]): x for x in r["tendencia"]}
        x = t[("PL", "cpu_controle_ms_por_janela")]
        self.assertEqual(1, x["grau"], "dois valores de N: ajuste linear")
        self.assertAlmostEqual(2.0, x["a"] + x["b"] * 3, places=6)
        for nome in ("escala-por-execucao.tsv", "escala-resumo.tsv", "escala-comparacoes.tsv", "escala-tendencia.tsv",
                     "escala-cargas.tsv", "escala.json"):
            self.assertTrue((self.d / "saida" / nome).is_file(), nome)
        self.assertTrue(r["figuras"], "matplotlib gerou figuras")
        cab = self.tsv("escala-por-execucao.tsv")[0]
        for c in ("s3_users", "s3_think_ms", "s3_admin_mean_sec", "s3_limit_accounts", "carga", "n_nos", "exp_cp_hi"):
            self.assertIn(c, cab)
        with self.assertRaises(escala.ErroUso):
            escala.analisar([self.d / "camp"], 60, self.d / "saida", n_boot=500)

    def test_tendencia_quadratica(self):
        lin = []
        for n in (2, 3, 4, 8, 10):
            for b in range(3):
                lin.append({"braco": "PL", "n_nos": n, "cpu_controle_ms_por_janela": 1 + 0.5 * n + 0.1 * n * n})
        t = {(x["braco"], x["metrica"]): x for x in escala.tendencia(lin)}
        x = t[("PL", "cpu_controle_ms_por_janela")]
        self.assertEqual(2, x["grau"])
        self.assertAlmostEqual(1.0, x["a"], places=6)
        self.assertAlmostEqual(0.5, x["b"], places=6)
        self.assertAlmostEqual(0.1, x["c"], places=6)
        self.assertAlmostEqual(1.0, x["r2"], places=9)

    def test_carga_de_reciprocidade(self):
        campanha(self.d / "camp", blocos=3, ns=(3,))
        for b in range(3):
            for br in ("PD", "PL"):
                execucao(self.d / "recip", 100 + 2 * b + (br == "PL"), 3, "F2", br, b, think_ms=1000, usuarios=20,
                         n_viol=(2 if br == "PD" else 0))
        r = escala.analisar([self.d / "camp", self.d / "recip"], 60, self.d / "saida", n_boot=500, com_figuras=False)
        cg = {(x["braco"], x["carga_1"], x["carga_2"]): x for x in r["cargas"]}
        x = cg[("PD", "p1000", "p500")]
        self.assertEqual("0,1,2", x["blocos"])
        self.assertEqual(6, x["v_1"])
        self.assertEqual(sum(6 + b for b in range(3)), x["v_2"])
        self.assertGreater(x["diferenca_p"], 0)
        z = cg[("PL", "p1000", "p500")]
        self.assertEqual(0, z["v_1"])
        self.assertAlmostEqual(3 / z["n_1"], z["regra_tres_3n_1"])
        # as comparacoes entre bracos nao misturam as duas cargas
        chaves = {(c["carga"], c["comparacao"]) for c in r["comparacoes"] if c["celula"] == "ASYNC-F2"}
        self.assertEqual({("p500", "PL_vs_PD"), ("p1000", "PL_vs_PD")}, chaves)


class RaplHost(Base):
    """CSV sintetico do medidor: pacote a 30 W e nucleos a 12 W na carga, 10 W e 4 W na linha de base."""

    def host(self, nome="host.csv"):
        linhas = [",".join(rapl.CABECALHO_HOST)]
        # relogio do hospedeiro = relogio da VM - 2 s (deslocamento VM - hospedeiro = +2 s)
        h0 = T0 - 2 * S - 100 * S
        for k in range(1, 200):
            t = h0 + k * S
            carga = (T0 - 2 * S) <= t - S and t <= T0 - 2 * S + DUR * S
            pkg, pp0, vcpu = (30.0, 12.0, 2.0) if carga else (10.0, 4.0, 0.1)
            linhas.append(",".join([iso(t), str(t), "%.6f" % k, "1.000000", "", "", "%.6f" % pkg, "%.6f" % pp0,
                                    "%.4f" % pkg, "%.4f" % pp0, "", "%.5f" % vcpu, "4", "5.0", "20", "10.0", "20"]))
        (self.d / nome).write_text("\n".join(linhas) + "\n", encoding="utf-8")
        return self.d / nome

    def test_energia_por_execucao(self):
        h = self.host()
        d = execucao(self.d / "c", 0, 3, "F2", "PL", 0)
        r = rapl.analisar([h], [d], 2.0, T0 - 2 * S - 90 * S, T0 - 2 * S - 30 * S)
        self.assertAlmostEqual(10.0, r["linha_de_base"]["p_pkg_w"], places=6)
        e = r["execucoes"][0]
        self.assertEqual("ancora_ms..sinal_fim_carga.recebido_ms", e["origem_janela"])
        self.assertAlmostEqual(30.0, e["duracao_s"])
        self.assertAlmostEqual(30.0 * 30, e["e_pkg_j"], places=6)
        self.assertAlmostEqual(12.0 * 30, e["e_pp0_j"], places=6)
        self.assertAlmostEqual(30.0, e["p_pkg_w"], places=6)
        self.assertAlmostEqual((30.0 - 10.0) * 30, e["e_pkg_acima_base_j"], places=6)
        self.assertAlmostEqual(2.0 * 30, e["vm_vcpu_s"], places=6)
        self.assertAlmostEqual(0.10 * 20 * 30, e["host_cpu_s"], places=6)
        self.assertAlmostEqual(0.05 * 20 * 30, e["raiz_cpu_s"], places=6)
        self.assertEqual(1.0, e["cobertura"])
        self.assertEqual(3, e["n_nos"])

    def test_janela_parcial_e_acoes(self):
        h = self.host()
        d = execucao(self.d / "c", 0, 3, "F2", "PL", 0)
        # deslocamento errado de proposito: a janela cai em parte fora do medidor
        r = rapl.analisar([h], [d], -500.0, T0 - 2 * S - 90 * S, T0 - 2 * S - 30 * S)
        e = r["execucoes"][0]
        self.assertIsNone(e["e_pkg_j"])
        self.assertIn("cobertura", e["motivo"])
        r2 = rapl.analisar([h], [d], 2.0, T0 - 2 * S - 90 * S, T0 - 2 * S - 30 * S, janela="acoes")
        e2 = r2["execucoes"][0]
        self.assertEqual("acoes-s3", e2["origem_janela"])
        self.assertGreater(e2["e_pkg_j"], 0)

    def test_proporcional_dentro_da_linha(self):
        linhas = [{"t_ini_ns": 0, "t_fim_ns": S, "de_pkg_j": 10.0, "de_pp0_j": 4.0, "vm_vcpu": 1.0,
                   "root_cpu_pct": 0.0, "root_vps": 1.0, "host_cpu_pct": 50.0, "host_ncpu": 2.0}]
        r = rapl.integrar(linhas, S // 4, 3 * S // 4)
        self.assertAlmostEqual(5.0, r["e_pkg_j"])
        self.assertAlmostEqual(0.5, r["vm_vcpu_s"])
        self.assertAlmostEqual(0.5, r["host_cpu_s"])

    def test_cobertura_tolera_ruido_e_recusa_lacuna(self):
        # folga de +-1 ms entre linhas vizinhas (relogio de parede x monotonico): cobertura aceita, energia ~ 25 W
        def linha(ini, fim):
            return {"t_ini_ns": ini, "t_fim_ns": fim, "de_pkg_j": 25.0 * (fim - ini) / S, "de_pp0_j": 10.0,
                    "vm_vcpu": 1.0, "root_cpu_pct": 0.0, "root_vps": 1.0, "host_cpu_pct": 10.0, "host_ncpu": 2.0}
        linhas, fim = [], 0
        for k in range(1, 601):
            folga = 1_000_000 if k % 2 else -1_000_000
            ini = fim + folga
            fim = k * S
            linhas.append(linha(ini, fim))
        r = rapl.integrar(linhas, 10 * S, 590 * S)
        self.assertIsNone(r["motivo"])
        self.assertAlmostEqual(25.0 * 580, r["e_pkg_j"], delta=0.1)
        # sem uma linha de 1 s numa janela de 300 s: lacuna
        sem = [x for x in linhas if x["t_fim_ns"] != 150 * S]
        r2 = rapl.integrar(sem, 10 * S, 310 * S)
        self.assertIsNone(r2["e_pkg_j"])
        self.assertIn("lacuna", r2["motivo"])

    def test_cli_e_escala_com_rapl(self):
        h = self.host()
        campanha(self.d / "camp", blocos=3, ns=(3,))
        saida = self.d / "rapl.json"
        rc = rapl.main(["--host", str(h), "--execucoes", str(self.d / "camp"), "--deslocamento-s", "2",
                        "--base-inicio", iso(T0 - 2 * S - 90 * S), "--base-fim", str(T0 - 2 * S - 30 * S),
                        "--saida", str(saida), "--tsv", str(self.d / "rapl.tsv")])
        self.assertEqual(0, rc)
        self.assertEqual(2, rapl.main(["--host", str(h), "--execucoes", str(self.d / "camp"), "--deslocamento-s",
                                       "2", "--base-inicio", "0", "--base-fim", "1", "--saida", str(saida)]))
        r = escala.analisar([self.d / "camp"], 60, self.d / "saida", rapl_json=saida, n_boot=200, com_figuras=False)
        pl = next(x for x in r["por_execucao"] if x["braco"] == "PL")
        self.assertAlmostEqual(900.0 * 1000 / pl["acoes_uteis"], pl["rapl_pkg_j_por_1000_uteis"], places=4)
        self.assertAlmostEqual(600.0 * 1000 / pl["acoes_uteis"], pl["rapl_pkg_acima_base_j_por_1000_uteis"], places=4)
        j = json.loads(saida.read_text(encoding="utf-8"))
        self.assertEqual({"camp"}, {e["campanha"] for e in j["execucoes"]})
        self.assertEqual({"fixo"}, {e["origem_deslocamento"] for e in j["execucoes"]})

    def test_mesmo_nome_em_campanhas_diferentes(self):
        """Na campanha real, cada N comeca em exec-0000: a energia tem de ir para a execucao da propria campanha."""
        campanha(self.d / "campA", blocos=3, ns=(3,))
        campanha(self.d / "campB", blocos=3, ns=(4,))
        for x in sorted((self.d / "campB").glob("exec-*")):
            x.rename(x.with_name(x.name.replace("-n4-", "-n3-")))
        nomes_a = sorted(x.name for x in (self.d / "campA").glob("exec-*"))
        self.assertEqual(nomes_a, sorted(x.name for x in (self.d / "campB").glob("exec-*")))
        itens = [{"campanha": c, "execucao": n, "e_pkg_j": e, "e_pkg_acima_base_j": e / 2, "vm_vcpu_s": 1.0}
                 for c, e in (("campA", 100.0), ("campB", 200.0)) for n in nomes_a]
        rj = self.d / "rapl-ab.json"
        rj.write_text(json.dumps({"esquema": rapl.ESQUEMA, "execucoes": itens}), encoding="utf-8")
        r = escala.analisar([self.d / "campA", self.d / "campB"], 60, self.d / "saida", rapl_json=rj, n_boot=200,
                            com_figuras=False)
        for x in r["por_execucao"]:
            esperado = {3: 100.0, 4: 200.0}[x["n_nos"]]
            self.assertAlmostEqual(esperado * 1000 / x["acoes_uteis"], x["rapl_pkg_j_por_1000_uteis"], places=6)
        # JSON antigo (sem campanha) com nomes repetidos: recusa em vez de misturar as campanhas
        velho = [{k: v for k, v in e.items() if k != "campanha"} for e in itens]
        rv = self.d / "rapl-velho.json"
        rv.write_text(json.dumps({"esquema": rapl.ESQUEMA, "execucoes": velho}), encoding="utf-8")
        with self.assertRaises(escala.ErroUso):
            escala.analisar([self.d / "campA", self.d / "campB"], 60, self.d / "saida2", rapl_json=rv, n_boot=200,
                            com_figuras=False)

    def test_deslocamento_em(self):
        pontos = [(0, 1.0), (10 * S, 1.1), (20 * S, 0.1), (30 * S, 0.12)]
        self.assertEqual((1.0, "ponta"), rapl.deslocamento_em(pontos, -S))
        self.assertEqual((0.12, "ponta"), rapl.deslocamento_em(pontos, 40 * S))
        d, o = rapl.deslocamento_em(pontos, 5 * S)
        self.assertAlmostEqual(1.05, d)
        self.assertEqual("interpolado", o)
        # degrau (1,1 -> 0,1 s) entre 10 e 20 s: a medida mais proxima
        self.assertEqual((1.1, "degrau-vizinho"), rapl.deslocamento_em(pontos, 12 * S))
        self.assertEqual((0.1, "degrau-vizinho"), rapl.deslocamento_em(pontos, 18 * S))
        # instante da VM: procura de novo no relogio do hospedeiro (t_vm - deslocamento)
        d2, _o = rapl.deslocamento_execucao(pontos, int(6.05 * S))
        self.assertAlmostEqual(1.0 + 0.01 * (6.05 - 1.0605), d2, places=6)

    def test_deslocamento_jsonl(self):
        h = self.host()
        d = execucao(self.d / "c", 0, 3, "F2", "PL", 0)
        fixo = rapl.analisar([h], [d], 2.0, T0 - 2 * S - 90 * S, T0 - 2 * S - 30 * S)["execucoes"][0]
        j = self.d / "deslocamento.jsonl"
        j.write_text("".join(json.dumps({"t_host_epoch_ns": t, "deslocamento_s": 2.0}) + "\n"
                             for t in (T0 - 200 * S, T0 + 200 * S)), encoding="utf-8")
        pontos = rapl.ler_deslocamentos(j)
        r = rapl.analisar([h], [d], None, T0 - 2 * S - 90 * S, T0 - 2 * S - 30 * S, deslocamentos=pontos)
        e = r["execucoes"][0]
        self.assertEqual("interpolado", e["origem_deslocamento"])
        self.assertAlmostEqual(fixo["e_pkg_j"], e["e_pkg_j"], places=6)
        self.assertIsNone(r["deslocamento_vm_menos_host_s"])
        self.assertEqual(2, r["deslocamento_medidas"]["n"])
        with self.assertRaises(rapl.ErroUso):
            rapl.analisar([h], [d], 2.0, T0 - 2 * S - 90 * S, T0 - 2 * S - 30 * S, deslocamentos=pontos)
        saida = self.d / "rapl-j.json"
        self.assertEqual(0, rapl.main(["--host", str(h), "--execucoes", str(d), "--deslocamento-jsonl", str(j),
                                       "--base-inicio", str(T0 - 2 * S - 90 * S), "--base-fim",
                                       str(T0 - 2 * S - 30 * S), "--saida", str(saida)]))
        self.assertAlmostEqual(fixo["e_pkg_j"], json.loads(saida.read_text(encoding="utf-8"))["execucoes"][0]["e_pkg_j"])

    def test_medidor_host_linha(self):
        sys.path.insert(0, str(AQUI.parent / "scripts" / "host"))
        import medidor_host  # noqa: PLC0415
        self.assertEqual(medidor_host.CABECALHO, rapl.CABECALHO_HOST)
        ant = {"e_pkg_pwh": 10 ** 12, "e_pp0_pwh": 10 ** 12, "p_pkg_mw": None, "vm_pcts": [], "root_pct": None,
               "host_pct": None}
        atual = {"e_pkg_pwh": 10 ** 12 + int(25.0 / medidor_host.PWH_PARA_J), "e_pp0_pwh": 10 ** 12 - 5,
                 "p_pkg_mw": 25000.0, "vm_pcts": [50.0, 25.0, None], "root_pct": 3.0, "host_pct": 7.5}
        lin = dict(zip(medidor_host.CABECALHO, medidor_host.linha(atual, ant, 2.0, 1.0, T0, 3, 20, 20)))
        self.assertAlmostEqual(25.0, float(lin["de_pkg_j"]), places=4)
        self.assertEqual("", lin["de_pp0_j"], "contador que voltou: vazio")
        self.assertAlmostEqual(0.75, float(lin["vm_vcpu"]))
        self.assertAlmostEqual(25.0, float(lin["p_pkg_contador_w"]))
        self.assertTrue(lin["ts_utc"].endswith("Z"))
        # medidor simulado de ponta a ponta, com sentinela
        saida = self.d / "m.csv"
        sentinela = self.d / "PARAR"
        sentinela.write_text("", encoding="utf-8")
        rc = medidor_host.main(["--saida", str(saida), "--simular", "--periodo", "0.05", "--parar-se-existir",
                                str(sentinela)])
        self.assertEqual(0, rc)
        meta = json.loads((self.d / "m.csv.meta.json").read_text(encoding="utf-8"))
        self.assertEqual("sentinela", meta["motivo_fim"])
        self.assertEqual(1, meta["linhas"])
        linhas = rapl.ler_host([saida])
        self.assertEqual(1, len(linhas))
        self.assertAlmostEqual(20.0, linhas[0]["de_pkg_j"] / ((linhas[0]["t_fim_ns"] - linhas[0]["t_ini_ns"]) / 1e9),
                               delta=2.0)


if __name__ == "__main__":
    unittest.main()
