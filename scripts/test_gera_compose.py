"""Testes do scripts/gera_compose.py (campanha de escala).

- N = 3: o compose gerado e semanticamente igual ao cluster/podman-compose-sem-caches.yml, exceto o
  -Djgroups.tcpping.initial_hosts no fim do command de cada no, cujo valor e o padrao do cluster/jgroups-tcp.xml
  (isn1[7800],isn2[7800],isn3[7800]). "Semanticamente" = o documento lido (mapas, listas, escalares) e o mesmo,
  com as origens relativas dos volumes do modelo resolvidas contra cluster/ (o gerado as grava absolutas).
- N = 2 e N = 10: numero de servicos, portas externas unicas (11222 + K - 1) e iguais as do
  -Dinfinispan.hotrod.external-port, lista de initial_hosts completa, depends_on, montagens, driver de log e
  healthcheck do modelo.
- O leitor proprio le o modelo igual ao PyYAML (quando o PyYAML existe; senao o caso e pulado), e o PyYAML le o
  gerado igual ao leitor proprio.
- Modelo fora da regra de copia e N < 2: exit 2.

Uso: python -I scripts/test_gera_compose.py   (ou python -m pytest scripts/test_gera_compose.py)
"""
import copy
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

AQUI = Path(__file__).resolve().parent
sys.path.insert(0, str(AQUI))
import gera_compose as gc  # noqa: E402

MODELO = AQUI.parent / "cluster" / "podman-compose-sem-caches.yml"
JGROUPS = AQUI.parent / "cluster" / "jgroups-tcp.xml"
try:
    import yaml  # noqa: F401
    TEM_YAML = True
except ImportError:  # pragma: no cover - depende do ambiente
    TEM_YAML = False


def rodar(*args):
    r = subprocess.run([sys.executable, "-I", str(AQUI / "gera_compose.py")] + list(args), capture_output=True,
                       text=True)
    return r.returncode, r.stdout, r.stderr


def gerar(n, modelo=MODELO):
    d = tempfile.mkdtemp()
    saida = Path(d) / ("compose-n%d.yml" % n)
    rc, out, err = rodar("--nos", str(n), "--saida", str(saida), "--modelo", str(modelo))
    if rc != 0:
        raise AssertionError("gera_compose.py saiu com %d: %s" % (rc, err))
    return saida, out


def padrao_initial_hosts():
    m = re.search(r"\$\{jgroups\.tcpping\.initial_hosts:([^}]*)\}", JGROUPS.read_text(encoding="utf-8"))
    return m.group(1)


def resolver_volumes(doc, base):
    doc = copy.deepcopy(doc)
    for s in doc["services"].values():
        out = []
        for v in s.get("volumes", []):
            origem, resto = v.split(":", 1)
            if origem.startswith("./") or origem.startswith("../"):
                origem = Path(os.path.normpath(str(Path(base) / origem))).as_posix()
            out.append("%s:%s" % (origem, resto))
        s["volumes"] = out
    return doc


class TesteN3(unittest.TestCase):
    def test_igual_ao_modelo_exceto_initial_hosts(self):
        saida, _ = gerar(3)
        original = resolver_volumes(gc.ler_yaml(MODELO.read_text(encoding="utf-8")), MODELO.parent)
        gerado = gc.ler_yaml(saida.read_text(encoding="utf-8"))
        esperado_hosts = gc.PROP_HOSTS + padrao_initial_hosts()
        self.assertEqual("isn1[7800],isn2[7800],isn3[7800]", padrao_initial_hosts())
        for nome, s in gerado["services"].items():
            self.assertEqual(esperado_hosts, s["command"][-1], nome)
            s["command"] = s["command"][:-1]
        self.assertEqual(original, gerado)

    def test_volumes_absolutos_apontam_para_os_mesmos_arquivos(self):
        saida, _ = gerar(3)
        gerado = gc.ler_yaml(saida.read_text(encoding="utf-8"))
        for s in gerado["services"].values():
            for v in s["volumes"]:
                origem = v.rsplit(":", 2)[0] if v.endswith(":ro") else v.rsplit(":", 1)[0]
                self.assertTrue(Path(origem).is_absolute(), v)
                # dentro do repositorio (o target/ do JAR da extensao pode nao existir antes do mvn package)
                self.assertTrue(Path(origem).resolve().is_relative_to(AQUI.parent.resolve()), v)

    @unittest.skipUnless(TEM_YAML, "PyYAML ausente")
    def test_leitor_proprio_igual_ao_pyyaml(self):
        import yaml
        self.assertEqual(yaml.safe_load(MODELO.read_text(encoding="utf-8")),
                         gc.ler_yaml(MODELO.read_text(encoding="utf-8")))
        for n in (2, 3, 10):
            saida, _ = gerar(n)
            txt = saida.read_text(encoding="utf-8")
            self.assertEqual(yaml.safe_load(txt), gc.ler_yaml(txt), n)


class TesteNDiferente(unittest.TestCase):
    def conferir(self, n):
        saida, out = gerar(n)
        self.assertTrue(out.split()[0] and len(out.split()[0]) == 64)
        doc = gc.ler_yaml(saida.read_text(encoding="utf-8"))
        modelo = gc.ler_yaml(MODELO.read_text(encoding="utf-8"))["services"]
        sv = doc["services"]
        self.assertEqual(["isn%d" % k for k in range(1, n + 1)], list(sv))
        externas = [int(s["ports"][0].split(":")[0]) for s in sv.values()]
        self.assertEqual(list(range(11222, 11222 + n)), externas)
        self.assertEqual(n, len(set(externas)))
        hosts = ",".join("isn%d[7800]" % k for k in range(1, n + 1))
        for k, (nome, s) in enumerate(sv.items(), start=1):
            self.assertEqual(nome, s["container_name"])
            self.assertEqual(nome, s["hostname"])
            self.assertEqual("%d:11222" % (11221 + k), s["ports"][0])
            self.assertIn("-Dinfinispan.hotrod.external-port=%d" % (11221 + k), s["command"])
            self.assertEqual(gc.PROP_HOSTS + hosts, s["command"][-1])
            self.assertEqual(1, sum(1 for c in s["command"] if c.startswith(gc.PROP_HOSTS)))
            base = modelo["isn1" if k == 1 else "isn2"]
            for campo in ("image", "environment", "networks", "logging", "healthcheck"):
                self.assertEqual(base[campo], s[campo], (nome, campo))
            # mesmos destinos e modos do modelo, na mesma ordem (a origem vira absoluta)
            self.assertEqual([v.split(":", 1)[1] for v in base["volumes"]],
                             [v[v.index(":/opt/") + 1:] for v in s["volumes"]])
            if k == 1:
                self.assertNotIn("depends_on", s)
            else:
                self.assertEqual(["isn1"], s["depends_on"])
        destinos = {tuple(v[v.index(":/opt/"):] for v in s["volumes"]) for s in sv.values()}
        self.assertEqual(1, len(destinos), "as mesmas montagens em todos os nos")
        self.assertIn(":/opt/infinispan/server/lib/tcc-extensao-servidor.jar:ro", list(destinos)[0])

    def test_n2(self):
        self.conferir(2)

    def test_n10(self):
        self.conferir(10)

    def test_n4_e_n8(self):
        self.conferir(4)
        self.conferir(8)


class TesteRecusas(unittest.TestCase):
    def test_n_menor_que_2(self):
        with tempfile.TemporaryDirectory() as d:
            for n in ("1", "0", "-3"):
                rc, _, err = rodar("--nos", n, "--saida", str(Path(d) / "x.yml"))
                self.assertEqual(2, rc, n)
                self.assertFalse((Path(d) / "x.yml").exists())

    def test_modelo_fora_da_regra(self):
        txt = MODELO.read_text(encoding="utf-8")
        casos = {
            # o isn3 do modelo com uma montagem a mais: a copia do isn2 nao o reproduz
            "isn3 diferente": txt.replace("      - ../extensao-servidor/target/tcc-extensao-servidor.jar:/opt/infinispan/server/lib/tcc-extensao-servidor.jar:ro\n    ports:\n      - \"11224:11222\"",
                                          "      - ../extensao-servidor/target/tcc-extensao-servidor.jar:/opt/infinispan/server/lib/tcc-extensao-servidor.jar:ro\n      - ./outro.xml:/tmp/outro.xml:ro\n    ports:\n      - \"11224:11222\""),
            "porta fora da regra": txt.replace("\"11223:11222\"", "\"11299:11222\""),
            "initial_hosts ja no modelo": txt.replace("-Dinfinispan.hotrod.external-port=11222\"]",
                                                      "-Dinfinispan.hotrod.external-port=11222\", \"-Djgroups.tcpping.initial_hosts=x\"]"),
            "tabulacao": txt.replace("    driver: bridge", "\tdriver: bridge"),
        }
        for nome, t in casos.items():
            self.assertNotEqual(txt, t, nome)
            with self.subTest(caso=nome), tempfile.TemporaryDirectory() as d:
                m = Path(d) / "modelo.yml"
                m.write_text(t, encoding="utf-8")
                rc, _, err = rodar("--nos", "4", "--saida", str(Path(d) / "x.yml"), "--modelo", str(m))
                self.assertEqual(2, rc, err)
                self.assertFalse((Path(d) / "x.yml").exists())

    def test_modelo_ausente(self):
        with tempfile.TemporaryDirectory() as d:
            rc, _, err = rodar("--nos", "3", "--saida", str(Path(d) / "x.yml"), "--modelo", str(Path(d) / "nao"))
            self.assertEqual(2, rc)


if __name__ == "__main__":
    unittest.main()
