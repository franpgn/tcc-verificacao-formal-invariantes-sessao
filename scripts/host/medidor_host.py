"""Medidor de energia e CPU do hospedeiro Windows para as campanhas da VM Hyper-V (campanha de escala).

O que mede (uma linha por periodo, padrao 1 s):
  - energia acumulada do pacote do processador e dos nucleos (RAPL), nos contadores "Energy Meter" do Windows
    (\\Energy Meter(rapl_package0_pkg)\\Energy e \\Energy Meter(rapl_package0_pp0)\\Energy, em picowatt-hora; a
    potencia de cada linha e a diferenca dividida pelo intervalo) e a potencia instantanea que o proprio contador
    informa (\\Energy Meter(...)\\Power, em mW; so conferencia);
  - CPU da VM vista pelo hipervisor: soma de \\Hyper-V Hypervisor Virtual Processor(<vm>:hv vp N)\\% Total Run Time
    sobre os processadores virtuais da VM, em vCPUs ocupadas (100 % de um VP = 1 vCPU);
  - CPU da particao raiz (o Windows do hospedeiro) vista pelo hipervisor: media dos VPs da raiz
    (\\Hyper-V Hypervisor Root Virtual Processor(_Total)\\% Total Run Time) e o numero de VPs da raiz;
  - CPU total do hospedeiro pelo psutil (percentual medio de todos os processadores logicos).
  Nada disso exige administrador (contadores de desempenho do Windows).

Como usar (no hospedeiro, PowerShell, Python 3.12 com psutil e pywin32):
  1. Antes da campanha, deixar a VM parada ou ociosa e medir a linha de base, por exemplo 5 min:
       python -X utf8 scripts\\host\\medidor_host.py --saida C:\\...\\host-base.csv --vm tcc-f3 --duracao-s 300
  2. Durante a campanha, em outra janela (o arquivo e aberto em acrescimo; nunca apaga linhas):
       python -X utf8 scripts\\host\\medidor_host.py --saida C:\\...\\host-campanha.csv --vm tcc-f3
           --parar-se-existir C:\\...\\PARAR-MEDIDOR
  3. Parar com Ctrl-C ou criando o arquivo-sentinela (o medidor confere a cada linha). Ao parar, grava
     <saida>.meta.json com os contadores achados, os VPs da VM e o motivo do fim.
  4. Anotar o deslocamento de relogio VM - hospedeiro (por exemplo, `date +%s.%N` na VM e
     `[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()` no hospedeiro, ao mesmo tempo, ou o chrony/w32tm) e
     passar a analysis/energia_rapl_host.py, com as pastas das execucoes e o intervalo da linha de base.
  Teste sem Windows: --simular (leitor sintetico, so para os testes; nao serve como medida).

CSV (UTF-8, LF, cabecalho fixo CABECALHO; flush a cada linha; campo vazio = leitura indisponivel):
  ts_utc            instante UTC ISO 8601 com ms do fim do intervalo da linha
  t_epoch_ns        o mesmo instante em ns desde a epoca Unix (time.time_ns do hospedeiro)
  t_mono_s          relogio monotonico de alta resolucao do medidor (time.perf_counter), s
  dt_s              duracao do intervalo da linha (desde a linha anterior), s
  e_pkg_pwh         energia acumulada do pacote (contador bruto, pWh)
  e_pp0_pwh         energia acumulada dos nucleos (contador bruto, pWh)
  de_pkg_j          energia do pacote no intervalo, J (vazio se o contador voltou ou faltou)
  de_pp0_j          energia dos nucleos no intervalo, J
  p_pkg_w, p_pp0_w  potencia media do intervalo, W
  p_pkg_contador_w  potencia instantanea informada pelo contador Power do pacote, W (conferencia)
  vm_vcpu           vCPUs da VM ocupadas no intervalo (soma do % Total Run Time dos VPs / 100)
  vm_vps            numero de VPs da VM achados
  root_cpu_pct      media do % Total Run Time dos VPs da particao raiz
  root_vps          numero de VPs da particao raiz achados
  host_cpu_pct      CPU total do hospedeiro (psutil, media dos processadores logicos)
  host_ncpu         processadores logicos do hospedeiro

Exit: 0 fim normal (Ctrl-C, sentinela, --duracao-s ou --max-amostras); 2 uso invalido ou sem nenhum contador.
"""
import argparse
import csv
import datetime as dt
import json
import os
import sys
import time

PWH_PARA_J = 3600e-12          # 1 pWh = 1e-12 W x 3600 s = 3,6e-9 J
CONTADOR_PKG = r"\Energy Meter(rapl_package0_pkg)\Energy"
CONTADOR_PP0 = r"\Energy Meter(rapl_package0_pp0)\Energy"
CONTADOR_PKG_POTENCIA = r"\Energy Meter(rapl_package0_pkg)\Power"
CONTADOR_RAIZ = r"\Hyper-V Hypervisor Root Virtual Processor(_Total)\% Total Run Time"
OBJETO_VP = "Hyper-V Hypervisor Virtual Processor"
OBJETO_VP_RAIZ = "Hyper-V Hypervisor Root Virtual Processor"
CABECALHO = ["ts_utc", "t_epoch_ns", "t_mono_s", "dt_s", "e_pkg_pwh", "e_pp0_pwh", "de_pkg_j", "de_pp0_j", "p_pkg_w",
             "p_pp0_w", "p_pkg_contador_w", "vm_vcpu", "vm_vps", "root_cpu_pct", "root_vps", "host_cpu_pct",
             "host_ncpu"]
ESQUEMA = "medidor-host/1"


class LeitorWindows:
    """Contadores de desempenho do Windows (pywin32) e psutil; contador ausente vira None."""

    def __init__(self, vm):
        import psutil  # noqa: PLC0415  (so no Windows)
        import win32pdh  # noqa: PLC0415
        self.psutil, self.pdh = psutil, win32pdh
        self.q = win32pdh.OpenQuery()
        self.avisos = []
        self.c_pkg = self._abre(CONTADOR_PKG)
        self.c_pp0 = self._abre(CONTADOR_PP0)
        self.c_pkg_p = self._abre(CONTADOR_PKG_POTENCIA)
        self.c_raiz = self._abre(CONTADOR_RAIZ)
        self.vps = sorted(i for i in self._instancias(OBJETO_VP) if i.lower().startswith(vm.lower() + ":"))
        self.c_vps = [self._abre("\\%s(%s)\\%% Total Run Time" % (OBJETO_VP, i)) for i in self.vps]
        self.vps_raiz = [i for i in self._instancias(OBJETO_VP_RAIZ) if i != "_Total"]
        self.ncpu = psutil.cpu_count(logical=True) or 0
        self.contadores = {"pkg": self.c_pkg is not None, "pp0": self.c_pp0 is not None,
                           "pkg_potencia": self.c_pkg_p is not None, "raiz": self.c_raiz is not None,
                           "vm_vps": self.vps}
        psutil.cpu_percent(None)

    def _abre(self, caminho):
        try:
            return self.pdh.AddCounter(self.q, caminho)
        except Exception as e:  # noqa: BLE001  (contador ausente: coluna vazia)
            self.avisos.append("contador indisponivel: %s (%s)" % (caminho, e))
            return None

    def _instancias(self, objeto):
        try:
            _, insts = self.pdh.EnumObjectItems(None, None, objeto, self.pdh.PERF_DETAIL_WIZARD)
            return list(insts)
        except Exception:  # noqa: BLE001
            return []

    def _le(self, c, fmt):
        if c is None:
            return None
        try:
            return self.pdh.GetFormattedCounterValue(c, fmt)[1]
        except Exception:  # noqa: BLE001
            return None

    def coletar(self):
        """{"e_pkg_pwh", "e_pp0_pwh", "p_pkg_mw", "vm_pcts", "root_pct", "host_pct"} agora."""
        self.pdh.CollectQueryData(self.q)
        larga, dupla = self.pdh.PDH_FMT_LARGE, self.pdh.PDH_FMT_DOUBLE
        return {"e_pkg_pwh": self._le(self.c_pkg, larga), "e_pp0_pwh": self._le(self.c_pp0, larga),
                "p_pkg_mw": self._le(self.c_pkg_p, dupla),
                "vm_pcts": [self._le(c, dupla) for c in self.c_vps], "root_pct": self._le(self.c_raiz, dupla),
                "host_pct": self.psutil.cpu_percent(None)}


class LeitorSimulado:
    """Leitor sintetico para os testes: pacote a 20 W, nucleos a 8 W, VM com 2 vCPUs ocupadas."""

    def __init__(self, vm, vps=4):
        self.vps = ["%s:hv vp %d" % (vm, i) for i in range(vps)]
        self.vps_raiz = ["Root VP %d" % i for i in range(8)]
        self.ncpu = 20
        self.avisos = []
        self.contadores = {"pkg": True, "pp0": True, "pkg_potencia": True, "raiz": True, "vm_vps": self.vps}
        self.e_pkg = 10 ** 15
        self.e_pp0 = 5 * 10 ** 14
        self.t = None

    def coletar(self):
        agora = time.perf_counter()
        d = 0.0 if self.t is None else agora - self.t
        self.t = agora
        self.e_pkg += int(round(20.0 * d / PWH_PARA_J))
        self.e_pp0 += int(round(8.0 * d / PWH_PARA_J))
        return {"e_pkg_pwh": self.e_pkg, "e_pp0_pwh": self.e_pp0, "p_pkg_mw": 20000.0,
                "vm_pcts": [50.0] * len(self.vps), "root_pct": 10.0, "host_pct": 12.5}


def _delta_j(atual, anterior):
    """Energia (J) entre duas leituras do contador acumulado (pWh); None se faltou ou o contador voltou."""
    if atual is None or anterior is None or atual < anterior:
        return None
    return (atual - anterior) * PWH_PARA_J


def _f(x, casas):
    return "" if x is None else ("%." + str(casas) + "f") % x


def linha(leitura, anterior, t_mono, t_mono_ant, t_epoch_ns, nvps, nvps_raiz, ncpu):
    """Linha do CSV (lista de textos) a partir de duas leituras consecutivas (funcao pura, testada)."""
    d = t_mono - t_mono_ant
    de_pkg = _delta_j(leitura["e_pkg_pwh"], anterior["e_pkg_pwh"])
    de_pp0 = _delta_j(leitura["e_pp0_pwh"], anterior["e_pp0_pwh"])
    vals = [v for v in leitura["vm_pcts"] if v is not None]
    vm_vcpu = sum(vals) / 100.0 if vals else None
    ts = dt.datetime.fromtimestamp(t_epoch_ns / 1e9, dt.timezone.utc).isoformat(timespec="milliseconds")
    return [ts.replace("+00:00", "Z"), str(t_epoch_ns), "%.6f" % t_mono, "%.6f" % d,
            "" if leitura["e_pkg_pwh"] is None else str(int(leitura["e_pkg_pwh"])),
            "" if leitura["e_pp0_pwh"] is None else str(int(leitura["e_pp0_pwh"])),
            _f(de_pkg, 6), _f(de_pp0, 6),
            _f(None if de_pkg is None or d <= 0 else de_pkg / d, 4), _f(None if de_pp0 is None or d <= 0 else de_pp0 / d, 4),
            _f(None if leitura["p_pkg_mw"] is None else leitura["p_pkg_mw"] / 1000.0, 4),
            _f(vm_vcpu, 5), str(nvps), _f(leitura["root_pct"], 4), str(nvps_raiz), _f(leitura["host_pct"], 3),
            str(ncpu)]


def medir(saida, leitor, periodo_s=1.0, parar_se_existir="", duracao_s=None, max_amostras=None, relogio=None):
    """Laco principal; devolve o meta gravado. relogio: (monotonic, time_ns), para os testes."""
    # perf_counter: no Windows o time.monotonic anda em passos de ~15,6 ms, o que erraria a potencia em ~1,5 %
    mono, epoch = relogio or (time.perf_counter, time.time_ns)
    novo = not os.path.exists(saida)
    fh = open(saida, "a", newline="", encoding="utf-8")
    w = csv.writer(fh, lineterminator="\n")
    if novo:
        w.writerow(CABECALHO)
        fh.flush()
    inicio_ns = epoch()
    anterior, t_ant = leitor.coletar(), mono()
    t0 = t_ant
    prox = t_ant + periodo_s
    n, motivo = 0, None
    try:
        while True:
            espera = prox - mono()
            if espera > 0:
                time.sleep(espera)
            prox += periodo_s
            atual = leitor.coletar()
            t, t_ns = mono(), epoch()
            w.writerow(linha(atual, anterior, t, t_ant, t_ns, len(leitor.vps), len(leitor.vps_raiz), leitor.ncpu))
            fh.flush()
            n += 1
            anterior, t_ant = atual, t
            if parar_se_existir and os.path.exists(parar_se_existir):
                motivo = "sentinela"
                break
            if max_amostras is not None and n >= max_amostras:
                motivo = "max-amostras"
                break
            if duracao_s is not None and t - t0 >= duracao_s:
                motivo = "duracao"
                break
    except KeyboardInterrupt:
        motivo = "ctrl-c"
    finally:
        fh.close()
    meta = {"esquema": ESQUEMA, "csv": os.path.basename(saida), "periodo_s": periodo_s, "linhas": n,
            "motivo_fim": motivo, "inicio_epoch_ns": inicio_ns, "fim_epoch_ns": epoch(),
            "contadores": leitor.contadores, "vps_raiz": len(leitor.vps_raiz), "host_ncpu": leitor.ncpu,
            "avisos": leitor.avisos, "unidades": {"energia": "pWh (contador Energy Meter)", "potencia": "W",
                                                   "vm_vcpu": "vCPUs ocupadas (soma do % Total Run Time / 100)"}}
    with open(saida + ".meta.json", "w", encoding="utf-8", newline="\n") as m:
        json.dump(meta, m, indent=1, ensure_ascii=False)
        m.write("\n")
    return meta


def main(argv=None):
    ap = argparse.ArgumentParser(description="Medidor de energia (RAPL) e CPU do hospedeiro Windows.")
    ap.add_argument("--saida", required=True, help="CSV de saida (acrescenta se existir)")
    ap.add_argument("--vm", default="tcc-f3", help="nome da VM no Hyper-V (instancias '<vm>:hv vp N')")
    ap.add_argument("--periodo", type=float, default=1.0, help="periodo em s (padrao 1)")
    ap.add_argument("--parar-se-existir", default="", help="arquivo-sentinela: o medidor para quando ele existir")
    ap.add_argument("--duracao-s", type=float, default=None)
    ap.add_argument("--max-amostras", type=int, default=None)
    ap.add_argument("--simular", action="store_true", help="leitor sintetico (so testes)")
    a = ap.parse_args(argv)
    if a.periodo <= 0:
        print("ERRO: --periodo deve ser > 0", file=sys.stderr)
        return 2
    leitor = LeitorSimulado(a.vm) if a.simular else LeitorWindows(a.vm)
    if not any(v for k, v in leitor.contadores.items() if k != "vm_vps") and not leitor.vps:
        print("ERRO: nenhum contador disponivel (%s)" % "; ".join(leitor.avisos), file=sys.stderr)
        return 2
    for x in leitor.avisos:
        print("aviso: " + x, file=sys.stderr)
    print("medidor: %d VPs da VM %s, %d da raiz; gravando em %s" % (len(leitor.vps), a.vm, len(leitor.vps_raiz),
                                                                    a.saida), file=sys.stderr)
    meta = medir(a.saida, leitor, a.periodo, a.parar_se_existir, a.duracao_s, a.max_amostras)
    print("medidor: %d linhas, fim por %s" % (meta["linhas"], meta["motivo_fim"]), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
