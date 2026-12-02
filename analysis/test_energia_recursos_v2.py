"""Testes do contrato recursos/2 no energia_proxy.py (docs/contrato-recursos-v2.md).

O recursos/2 e o /1 com tres colunas no fim (rx_bytes_acum, tx_bytes_acum, n_threads) e as fontes thr:controle,
thr:resto e net:<conteiner>. Exigencias: (1) um CSV /2 com as mesmas fontes de um /1 da os mesmos agregados e o
mesmo cpu_s das fontes comuns; (2) as linhas net: ficam fora da CPU; (3) as regras de ok/erro valem nas colunas novas.

Roda com unittest (python -m unittest discover -s analysis -p "test_*.py") e com pytest.
"""
import json
import sys
import tempfile
import unittest
from pathlib import Path

AQUI = Path(__file__).resolve().parent
sys.path.insert(0, str(AQUI))
import energia_proxy as ep  # noqa: E402
from test_energia_proxy import (CAB_REC, S, T0, escrever_eventos, escrever_recursos, escrever_s3,  # noqa: E402
                                linear)

CAB_V2 = CAB_REC + ",rx_bytes_acum,tx_bytes_acum,n_threads"


def para_v2(d_v1, d_v2, rep=1, extras=True):
    """Copia um CSV /1 para o formato /2 (tres colunas vazias) e, com extras, acrescenta thr: e net: por instante."""
    d_v2 = Path(d_v2)
    d_v2.mkdir(parents=True, exist_ok=True)
    nnn = "%03d" % rep
    linhas = (Path(d_v1) / ("recursos-rep-%s.csv" % nnn)).read_text(encoding="utf-8").splitlines()
    out = [CAB_V2]
    instantes = []
    for x in linhas[1:]:
        out.append(x + ",,,")
        t = int(x.split(",")[0])
        if t not in instantes:
            instantes.append(t)
    if extras:
        for k, t in enumerate(instantes):
            out.append("%d,thr:controle,%d,,,ok,,,12" % (t, 1000 * k))
            out.append("%d,thr:resto,%d,,,ok,,,80" % (t, 9000 * k))
            out.append("%d,net:isn1,,,,ok,%d,%d," % (t, 100 * k, 200 * k))
            out.append("%d,net:isn2,,,,erro:pid-ausente,,," % t)
    (d_v2 / ("recursos-rep-%s.csv" % nnn)).write_bytes(("\n".join(out) + "\n").encode("utf-8"))
    meta = json.loads((Path(d_v1) / ("recursos-meta-rep-%s.json" % nnn)).read_text(encoding="utf-8"))
    meta["contrato"] = "recursos/2"
    (d_v2 / ("recursos-meta-rep-%s.json" % nnn)).write_text(json.dumps(meta), encoding="utf-8")


class Base(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()


class RecursosV2(Base):

    def montar(self):
        v1, v2 = self.d / "v1", self.d / "v2"
        escrever_recursos(v1, 1, {"cg:isn1": linear(500_000), "cg:isn2": linear(250_000),
                                  "pid:workload": linear(300_000), "vm": linear(2_000_000, 1000)})
        acoes = [(T0 + S + i * S // 4, T0 + S + i * S // 4 + 1000, 0, 1, i % 7 == 0) for i in range(30)]
        for d in (v1,):
            escrever_s3(d, 1, acoes)
        para_v2(v1, v2)
        escrever_s3(v2, 1, acoes)
        return v1, v2

    def test_mesmos_agregados_e_cpu_por_fonte(self):
        v1, v2 = self.montar()
        a = ep.analisar_execucao(v1, 1, "S3", p_max_w=181)
        b = ep.analisar_execucao(v2, 1, "S3", p_max_w=181)
        self.assertEqual(a["agregados"], b["agregados"])
        self.assertEqual(a["energia"], b["energia"])
        self.assertEqual(a["steal"], b["steal"])
        self.assertEqual(a["uteis"], b["uteis"])
        for fonte in a["cpu_s"]:
            self.assertEqual(a["cpu_s"][fonte], b["cpu_s"][fonte], fonte)
        # o /2 so acrescenta as thr: (as net: nao tem CPU e ficam fora)
        self.assertEqual(set(b["cpu_s"]) - set(a["cpu_s"]), {"thr:controle", "thr:resto"})
        self.assertNotIn("net:isn1", b["cpu_s"])

    def test_ler_rede_e_threads(self):
        _, v2 = self.montar()
        rede = ep.ler_rede(v2 / "recursos-rep-001.csv")
        self.assertEqual(sorted(rede), ["net:isn1", "net:isn2"])
        self.assertEqual((T0 + 2 * S, 200, 400, True), rede["net:isn1"][2])
        self.assertEqual((T0, None, None, False), rede["net:isn2"][0])
        thr = ep.ler_threads(v2 / "recursos-rep-001.csv")
        self.assertEqual((T0 + 3 * S, 3000, 12, True), thr["thr:controle"][3])
        # CSV /1: nenhuma fonte nova
        v1 = self.d / "v1"
        self.assertEqual({}, ep.ler_rede(v1 / "recursos-rep-001.csv"))
        self.assertEqual({}, ep.ler_threads(v1 / "recursos-rep-001.csv"))

    def test_net_ok_sem_rx(self):
        d = self.d / "x"
        d.mkdir()
        (d / "recursos-rep-001.csv").write_text(CAB_V2 + "\n%d,net:isn1,,,,ok,,5,\n" % T0, encoding="utf-8")
        with self.assertRaises(ep.ErroUso):
            ep.ler_recursos(d / "recursos-rep-001.csv")

    def test_erro_com_coluna_nova_preenchida(self):
        d = self.d / "x"
        d.mkdir()
        (d / "recursos-rep-001.csv").write_text(CAB_V2 + "\n%d,thr:controle,,,,erro:pid-ausente,,,7\n" % T0,
                                                encoding="utf-8")
        with self.assertRaises(ep.ErroUso):
            ep.ler_recursos(d / "recursos-rep-001.csv")

    def test_colunas_trocadas(self):
        d = self.d / "x"
        d.mkdir()
        (d / "recursos-rep-001.csv").write_text(CAB_V2 + "\n%d,vm,1,2,0,ok\n" % T0, encoding="utf-8")
        with self.assertRaises(ep.ErroUso):
            ep.ler_recursos(d / "recursos-rep-001.csv")

    def test_cli_com_v2(self):
        _, v2 = self.montar()
        from test_energia_proxy import rodar_cli
        rc, _, err = rodar_cli("--execucao", v2, "--rep", 1, "--cenario", "S3", "--saida", v2 / "energia-rep-001.json")
        self.assertEqual(0, rc, err)
        j = json.loads((v2 / "energia-rep-001.json").read_text(encoding="utf-8"))
        self.assertIn("thr:controle", j["cpu_s"])


if __name__ == "__main__":
    unittest.main()
