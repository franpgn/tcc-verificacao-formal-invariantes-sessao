"""Conferencias do orquestrador das campanhas S3 (scripts/run-campanha-s3.sh).

So biblioteca padrao; roda com python3 -I. Cada subcomando imprime linhas "nome<TAB>valor" e sai com:
0 ok; 2 uso ou arquivo invalido; 4 arquivo ausente ou ilegivel; 5 recusa (a execucao nao pode seguir).

  parametros  --arquivo <campanha.json> --t-enc-pior-s N [--sonda-replay]
      Arquivo dos numeros da campanha, esquema "campanha-s3/1":
        {"esquema": "campanha-s3/1", "versao": "...",
         "parametros": {"<nome>": {"valor": <v>, "origem": "<texto nao vazio>"}, ...}}
      Todos os nomes de PARAMETROS sao obrigatorios, nenhum tem valor padrao, nenhum nome a mais e aceito, e cada
      um traz a sua origem (limiar sem origem fica obrigatorio e sem padrao; os valores vem do pre-registro).
      Coerencia: cada falha acaba antes do fim da carga (inj_offset_s + f*_dur_s <= duracao_s) e
      exec_teto_s >= duracao_s + t_enc_pior_s + religamento_prazo_s + convergencia_teto_s + convergencia_periodo_s.
      O teto do processo cobre a carga, o encerramento do controlador antes da linha de fim, a espera do religamento
      e o laco de convergencia, que dorme um periodo antes de olhar o teto. O T_enc vem do orquestrador
      (--t-enc-pior-s = T_ENC_PIOR_S, contrato JSONL 1.2). O tempo do lancamento ate a ancora (t_pre <= 2,4 s) e o
      fechamento depois da convergencia (t_pos = 13,5 s) sao medidos, nao constantes. O pre-registro os soma com
      folga acima deste minimo (300 + 21 + 60 + 600 + 1,5 x (2,4 + 13,5) -> 1005 s, minimo daqui 986 s).
      O esquema "campanha-s3/2" e o /1 mais os cinco numeros do F3 (PARAMETROS_F3: f3_no, f3_delay_ms,
      f3_jitter_ms, f3_distribuicao, f3_dur_s; valores do rebaseline: isn2, 20, 13, normal, 251), com a mesma regra
      (todos obrigatorios, com origem) e a mesma coerencia (inj_offset_s + f3_dur_s <= duracao_s). O /1 continua
      aceito (a calibracao nao roda F3). O orquestrador recusa F3 na fila sem o /2.
      Carga S3 parametrizada: nos dois esquemas, os campos de PARAMETROS_CARGA sao opcionais, um por opcao
      --s3-* do programa (S3Parametros; nome = a opcao sem "--" e com "_" no lugar de "-", p.ex. s3_users ->
      --s3-users), menos os --s3-replay-* da sonda de replay. Presente, o campo segue a mesma forma ({"valor",
      "origem"}, origem obrigatoria) e o tipo e a faixa de S3Parametros.validar (inteiro ou numero finito; > 0, >= 0
      ou em [0, 1]). A coerencia s3_users + s3_limit_accounts > 0 e s3_back_max_sec >= s3_back_min_sec usa o padrao
      do programa para o campo ausente (20, 10, 3 s e 1 s). O orquestrador passa cada um como --<opcao> <valor>.
      Ausente, o programa usa o proprio padrao e a linha do jar nao muda.
      Sonda de replay: os campos de PARAMETROS_SONDA
      (s3_replay_min_sec, s3_replay_max_sec, s3_replay_late_max, um por opcao --s3-replay-* com valor) sao
      opcionais, na mesma forma e com a faixa de S3Parametros.validar (min > 0, max >= min com o padrao do programa
      para o ausente, 1 s e 3 s; late_max inteiro >= 0), e so valem com --sonda-replay (o orquestrador o repassa
      quando roda com a sonda). Sem ele, o campo presente e recusado (2): o programa so le os --s3-replay-* com
      --s3-replay-probe, e o arquivo nao pode registrar um valor que nao valeu.
      fusao_teto_s (PARAMETROS_VARREDURA) e o teto da espera pela fusao antes da varredura final, contado do
      marcador end. Vai ao programa como --sweep-merge-timeout-sec. Opcional, so com --sonda-replay (a varredura so
      roda com ela), inteiro > 0 com origem, e a espera vence antes do fim da carga: inj_offset_s + f2_dur_s +
      fusao_teto_s <= duracao_s. Com isso, quando a varredura comeca o prazo ja passou (ou falta pouco), e a espera
      nao soma ao exec_teto_s mais que uma leitura.
      Campanha de escala: "nos" (PARAMETROS_ESCALA) e opcional, inteiro >= 2 com origem. Ausente, o cluster tem
      3 nos e o campo nao sai. Os nos-alvo (f1_no..f4_no) sao isnK com 1 <= K <= nos. "usuarios" e opcional e e o
      numero de usuarios da carga, que vai ao programa como --s3-users: sai como s3_users (mesma posicao, mesma
      conferencia) e nao pode vir junto com s3_users.
      Rotulo da carga: campo de topo opcional "carga" (texto curto, [A-Za-z0-9+._-], por exemplo "L+" ou
      "reciprocidade"), que o orquestrador grava no execucao.json para a analise. Nao e numero, entao vai fora do
      bloco parametros e sem origem.
      Regravacao do logout: regravar_logout_ms e sonda_persistencia_ms (PARAMETROS_REGRAVACAO) sao opcionais,
      inteiros > 0 com origem. O primeiro vai ao programa como --controller-regravar-logout so no braco AR (o
      orquestrador o exige com AR na fila). O segundo vai como --sonda-persistencia-ms, em todos os bracos da fila.
      Ausentes, nao saem.
      Detector ajustado: fd_all3_timeout_ms e fd_all3_interval_ms (PARAMETROS_DETECTOR) sao opcionais, inteiros > 0
      com origem, os dois ou nenhum, com interval < timeout. Vao aos nos do braco AF, na partida, como
      -Djgroups.fd_all3.timeout e -Djgroups.fd_all3.interval (compose proprio do braco). Nos outros bracos valem os
      padroes do cluster/jgroups-tcp.xml (40000 e 8000, os do JGroups 5.3.16). O regravar_logout_ms tambem vai ao
      braco AE (com --controller-regravar-modo enxuta). Ausentes, nao saem.
      Imprime "nome<TAB>valor" de cada parametro (os de carga presentes depois dos obrigatorios, na ordem de
      PARAMETROS_CARGA, os da sonda depois deles, na ordem de PARAMETROS_SONDA, o fusao_teto_s, o nos, quando
      presente, os da regravacao, quando presentes, e por ultimo a linha "carga<TAB>rotulo", quando o rotulo existe).

  controlador --arquivo <controlador-*.json> --hotrod-timeout-ms N [--exigir-politica] [--exigir-p2-desabilitada]
              [--exigir-acao-p1 AC-5|AC-7]
      Le o --controller-config. Com --exigir-politica (braco B na avaliacao), recusa (5) sem o bloco "politica"
      (sem o bloco, o braco B roda sem aviso com o atuador nulo e a politica "nenhuma"). Com o bloco, recusa se
      tetoLagMs != --hotrod-timeout-ms. Com --exigir-p2-desabilitada (calibracao e avaliacao, contrato JSONL 1.2),
      recusa sem o bloco ou com politica.p2Habilitada diferente de false. Com --exigir-acao-p1 X (braco B na
      avaliacao: o acaoP1 e opcional no programa, com padrao AC-7, mas o arquivo da avaliacao o traz explicito),
      recusa sem o bloco, sem politica.acaoP1, com outro valor ou sem politica.origem.acaoP1 (origem obrigatoria,
      como os demais numeros). Imprime sha256, politica (sim/nao), p2_habilitada (true/false/-), acao_p1 (o valor do
      arquivo ou "-": o programa usa o padrao AC-7) e defasagem (sim/nao).

  meta --decisoes <decisoes-rep-NNN.jsonl> --braco A|B --param-sha256 <hex> [--exigir-p2-desabilitada]
       [--exigir-acao-p1 AC-5|AC-7] [--regravacao off|<ms>]
      Primeira linha da trilha (contrato decisoes-controlador/1.3: traz o AC-7, a origem GUARDA, acao_p1 e
      usadas_p1; a 1.2 e recusada e a 1.4, das metricas da escala, tambem passa). Braco A: modo shadow. Braco B:
      modo active, atuador != "nulo", politica != "nenhuma", parametros_politica nao nulo. Nos dois: param_sha256
      igual ao dado (o SHA-256 do --controller-config, o mesmo arquivo nos dois bracos do bloco). Com
      --exigir-p2-desabilitada, nos dois bracos, parametros_politica.p2_habilitada tem de ser false. Com
      --exigir-acao-p1 X, nos dois bracos (o arquivo e o mesmo no bloco), parametros_politica.acao_p1 tem de ser X.
      Imprime modo, atuador, politica, param_sha256 e acao_p1.
      Regravacao do logout: com --controller-regravar-logout a trilha e a decisoes-controlador/1.5 e a meta traz,
      depois de parametros_politica, regravacao = {habilitada, retroativa_ms, periodo_ms}. Sem a opcao, a trilha e
      a 1.4, sem o campo. Com --regravacao, o campo e conferido e impresso (regravacao<TAB><JSON compacto, ou "-" se
      ausente>). --regravacao <ms> (braco AR): esquema 1.5 (aceito so aqui), regravacao.habilitada = true e
      regravacao.retroativa_ms = <ms>; o periodo_ms so e registrado. --regravacao off (o braco active sem a
      regravacao, numa fila com AR): esquema 1.3 ou 1.4, como sem a opcao, e o campo ausente (ou habilitada = false).
      Sem --regravacao, a 1.5 continua recusada.
      Modo enxuto: --regravacao-modo enxuta|completa (so com --regravacao <ms>) confere regravacao.modo: "enxuta"
      no braco AE; ausente (ou "completa") no AR. Sem a opcao, o campo modo nao e olhado.

  trilha --decisoes <decisoes-rep-NNN.jsonl> --sinal-alvo <host:porta|->
      Alvo do AC-5 APLICADA na trilha (a regra de ac5_aplicada do comparar_bracos.py: APLICAR, AC-5, APLICADA) e o
      da linha "Fim da carga:" do programa tem de ser o mesmo; "-" = nenhum. Um AC-5 FALHOU executado tambem
      recusa quando o sinal o da como aplicado. Imprime trilha_ac5, ac5_falhou_executada, ac5_falhou_alvos (um
      FALHOU pode ter parado o no mesmo assim; o orquestrador confere os nos pela REST) e trilha_completa. Imprime
      tambem fim (sim/nao), linhas_perdidas (o valor da linha fim de decisoes, contrato 1.1+, ou "-"),
      trilha_incompleta (sim se faltar o fim ou se linhas_perdidas nao for 0) e trilha_incompleta_motivo. So marca:
      o exit nao muda e o veredito e do orquestrador (--exigir-trilha-completa).
      P1-IC (o AC-5 continua conferido, para a comparacao): imprime tambem trilha_ac7
      (alvos do AC-7 APLICADA executado, ou "-"), ac7_falhou_executada, ac7_falhou_erros, ac7_desfazer
      (origem:resultado de cada REVERTER executado do AC-7, na ordem, ou "-") e ac7_ativa_no_fim (sim se uma
      aplicacao executada, APLICADA ou FALHOU, ficou sem REVERTER executado com sucesso depois dela no mesmo alvo:
      o alvo pode ter terminado a carga ignorando o cache de sessoes). PREVISTA e nao executada nao contam. O AC-7
      nao muda o exit nem o sinal (ele nao para no nenhum: a linha de fim da carga continua com ac5_alvo).

  pareamento --matriz <tsv>
      Pareamento da matriz ou do reposicoes.tsv. Aceita o cabecalho de 13 colunas (calibracao e avaliacao; regra de
      fusao atual implicita) e o de 14 (coluna fusao no fim: pnn ou a1). Cada bloco tem os bracos A e B (shadow x
      active, regra atual) ou PO, PL, AO e AL (fatorial 2x2: P = pnn, A = a1; O = shadow, L = active), cada um uma
      vez, com a mesma celula, o mesmo papel e a mesma semente; o controlador e a fusao de cada linha sao os do
      braco; os quatro bracos so na matriz de 14 colunas; linha sem bloco so como braco A (calibracao). Recusa (5)
      com a lista do que quebrou. Imprime formato, linhas, blocos_ab, blocos_fatorial, sem_bloco e fusao (variantes
      presentes, na ordem pnn, a1).
      Campanha de escala: o braco PD (pnn, controlador desligado: --controller off) so na matriz de 14
      colunas. Matriz com PD e de escala: todos os bracos em PD, PO e PL, e o par e (celula, bloco), porque o
      bloco e o indice da repeticao, o mesmo nas celulas (semente s0 + passo * bloco). Cada par tem o PD e ao
      menos um outro braco, cada um uma vez, com o mesmo papel e a mesma semente. Imprime tambem blocos_escala.
      Regravacao do logout: a matriz de escala aceita tambem a familia A1, AD (a1, off), AL (a1, active), AR (a1,
      active, com a regravacao do logout), AF (a1, off, com o FD_ALL3 do --parametros na partida dos nos) e AE (a1,
      active, regravacao enxuta). Cada par (celula, bloco) e de uma familia so, com o braco desligado dela (PD ou
      AD) e ao menos um outro.

  vista-particao --logs <arquivo> --marcadores <marcadores.txt> --nos isn1,...,isnN
      So registro: troca de vista da particao, pelo log do servidor. --logs tem uma linha por linha de
      log, "<isnN><TAB><linha>" com as ISPN000094 (vista nova) de podman logs de cada no. Para cada no, a primeira
      vista com menos de N membros com carimbo em ou depois do marcador start da falha (o primeiro start do
      marcadores.txt); a vista da particao do cluster e a primeira entre os nos. Imprime um objeto JSON numa linha
      (start_ns, n, por_no {isnK: {desde_start_s, membros}}, primeira_desde_start_s, no, motivo). Exit 0.

  fusao-trilha --observaveis <observaveis-rep-NNN.jsonl> --marcadores <marcadores.txt>
      O instante da fusao (t_fusao_ns do execucao.json) e a primeira amostra
      "topologia" da trilha de observaveis do controlador (sonda de topologia, ~2 s, nos dois modos) em ou depois do
      marcador end em que os nos esperados (meta.nos_esperados, 3) respondem todos com numero_de_nos = 3. A trilha nao
      traz node_names; num cluster de 3, cada no ver 3 e a mesma vista de 3 membros. Resolucao = periodo da sonda
      (periodo_amostras_s, mediana). Sem end, sem amostra ou sem fusao ate o fim da trilha, t_fusao_ns e nulo e o
      motivo diz por que. Imprime um objeto JSON numa linha. So registra: exit 0.

  fusao-vista --logs <arquivo> --marcadores <marcadores.txt> [--log-driver <driver>]
      Instante da fusao = primeira vista de fusao (ISPN000093) depois do marcador end, em qualquer no.
      --logs tem uma linha por linha de log do servidor, "<isnN><TAB><linha>" (o orquestrador grava as ISPN000093 de
      podman logs de cada no). O carimbo e o do servidor ("AAAA-MM-DD HH:MM:SS,mmm", UTC), com o codigo de cor do log
      removido. Imprime um objeto JSON numa linha (fonte, log_driver, end_ns, primeira_apos_end_ms,
      primeira_apos_end_ns, desde_end_s, no, por_no {isnN: linhas, primeira_apos_end_ms} e motivo, nulo quando ha o
      instante). Sem end ou sem linha depois dele, o instante e nulo e o motivo diz por que (com o driver de log: no
      journald do Podman as recusas Hot Rod suprimem linhas). So registra: exit 0.
      --nos isn1,...,isnN: os nos do por_no (padrao isn1, isn2, isn3).

  nos --arquivo <campanha.json>
      Campanha de escala: o numero de nos do cluster, campo opcional "nos" do bloco parametros
      ({"valor": N, "origem": "..."}, inteiro >= 2); ausente, 3 (a avaliacao oficial). Imprime "nos<TAB>N<TAB>fonte"
      (fonte = parametros ou padrao). So le esse campo (o orquestrador o le cedo, para as listas de --servers e
      --admin); a conferencia inteira e a do subcomando parametros.

  referencia --arquivo <referencia.json> --perfil sync|async
      Referencia de p99 do controlador (esquema referencia-p99/1, controle/ArquivoReferencia.java). O programa
      recusa referencia de outro perfil (LigacaoControlador), entao o orquestrador recebe uma por modo de
      replicacao e confere cada uma no pre-voo e no --dry-run. Recusa (5) se cenario != S3 ou perfil !=
      --perfil; 2 se o esquema nao for referencia-p99/1 ou faltar p99_ns. Imprime sha256, cenario e perfil.
"""
import argparse
import datetime
import hashlib
import json
import math
import re
import sys
from pathlib import Path

ESQUEMA_PARAMETROS = "campanha-s3/1"
ESQUEMA_PARAMETROS_F3 = "campanha-s3/2"   # o /1 mais os numeros do F3
NO_RE = re.compile(r"^isn([1-9][0-9]*)$")   # isnK, 1 <= K <= nos
INT_POS = ("int", 1)
INT_NAO_NEG = ("int", 0)
# nome -> (tipo, minimo) ou ("enum", conjunto) ou ("no", None)
PARAMETROS = {
    "duracao_s": INT_POS,
    "warmup_min_s": INT_NAO_NEG,
    "inj_offset_s": INT_POS,
    "f1_no": ("no", None),
    "f1_dur_s": INT_POS,
    "f2_no": ("no", None),
    "f2_dur_s": INT_POS,
    "f4_no": ("no", None),
    "f4_severidade": ("enum", ("N1", "N2", "N3", "N4", "N5")),
    "f4_direcao": ("enum", ("out", "in", "both")),
    "f4_dur_s": INT_POS,
    "hotrod_timeout_ms": INT_POS,
    "convergencia_teto_s": INT_POS,
    "convergencia_periodo_s": INT_POS,
    "w_recovery_s": INT_NAO_NEG,
    "religamento_prazo_s": INT_POS,
    "exec_teto_s": INT_POS,
    "encerramento_folga_s": INT_POS,
    "volume_exec_mb": INT_POS,
}
# F3 pelo inject-jitter.sh, que recebe --delay/--jitter <n>ms e --distribution destas quatro
DISTRIBUICOES_NETEM = ("normal", "lognormal", "pareto", "paretonormal")
PARAMETROS_F3 = {
    "f3_no": ("no", None),
    "f3_delay_ms": INT_POS,
    "f3_jitter_ms": INT_NAO_NEG,
    "f3_distribuicao": ("enum", DISTRIBUICOES_NETEM),
    "f3_dur_s": INT_POS,
}
# Carga S3 parametrizada: opcionais, um por opcao --s3-* de S3Parametros (menos --s3-replay-*, da sonda de replay).
# nome -> (tipo, minimo, minimo_exclusivo, maximo): "int" = inteiro; "num" = inteiro ou real finito. As faixas
# sao as de S3Parametros.validar.
NUM_POS = ("num", 0, True, None)          # > 0
NUM_NAO_NEG = ("num", 0, False, None)     # >= 0
NUM_PROB = ("num", 0, False, 1)           # em [0, 1]
INT_NAO_NEG_CARGA = ("int", 0, False, None)
PARAMETROS_CARGA = {
    "s3_users": INT_NAO_NEG_CARGA,
    "s3_limit_accounts": INT_NAO_NEG_CARGA,
    "s3_think_ms": NUM_POS,
    "s3_session_median_sec": NUM_POS,
    "s3_session_sigma": NUM_NAO_NEG,
    "s3_logout_prob": NUM_PROB,
    "s3_idle_timeout_sec": NUM_POS,
    "s3_back_window_sec": NUM_NAO_NEG,
    "s3_back_min_sec": NUM_POS,
    "s3_back_max_sec": NUM_POS,
    "s3_visit_pause_sec": NUM_POS,
    "s3_blocked_wait_sec": NUM_POS,
    "s3_admin_mean_sec": NUM_POS,
    "s3_admin_hold_min_sec": NUM_NAO_NEG,
    "s3_admin_hold_extra_sec": NUM_NAO_NEG,
    "s3_admin_block_retries": INT_NAO_NEG_CARGA,
    "s3_l_spacing_ms": NUM_POS,
    "s3_l_reset_prob": NUM_PROB,
    "s3_l_support_delay_sec": NUM_NAO_NEG,
    "s3_l_pause_sec": NUM_POS,
    "s3_app_retries": INT_NAO_NEG_CARGA,
    "s3_backoff_ms": NUM_NAO_NEG,
}
# padroes do programa (S3Parametros), so para a coerencia quando um dos dois campos falta
PADROES_CARGA_PROGRAMA = {"s3_users": 20, "s3_limit_accounts": 10, "s3_back_min_sec": 1, "s3_back_max_sec": 3}
# Sonda de replay: opcionais, so com --sonda-replay, um por opcao --s3-replay-* com valor de S3Parametros
# (o --s3-replay-probe, sem valor, e o --sonda-replay do orquestrador).
PARAMETROS_SONDA = {
    "s3_replay_min_sec": NUM_POS,
    "s3_replay_max_sec": NUM_POS,
    "s3_replay_late_max": INT_NAO_NEG_CARGA,
}
PADROES_SONDA_PROGRAMA = {"s3_replay_min_sec": 1, "s3_replay_max_sec": 3}
# Teto da espera pela fusao antes da varredura (s, contado do end); so com --sonda-replay
INT_POS_OPC = ("int", 1, False, None)
PARAMETROS_VARREDURA = {"fusao_teto_s": INT_POS_OPC}
# Campanha de escala: numero de nos do cluster (opcional; ausente = 3, a avaliacao oficial) e o numero de usuarios
# da carga com o nome da campanha ("usuarios", que sai como s3_users e vai ao programa como --s3-users)
NOS_PADRAO = 3
ROTULO_CARGA_RE = re.compile(r"^[A-Za-z0-9+._-]{1,40}$")   # campo de topo "carga"
PARAMETROS_ESCALA = {"nos": INT_POS}   # inteiro >= 2 (conferir_escala)
ALIAS_CARGA = {"usuarios": "s3_users"}
# Regravacao do logout: prazo da regravacao do braco AR (--controller-regravar-logout) e periodo da sonda
# de persistencia (--sonda-persistencia-ms, todos os bracos); opcionais, inteiros > 0 com origem
PARAMETROS_REGRAVACAO = {"regravar_logout_ms": INT_POS_OPC, "sonda_persistencia_ms": INT_POS_OPC}
# FD_ALL3 do braco AF (-Djgroups.fd_all3.timeout/interval na partida dos nos); os dois ou nenhum
PARAMETROS_DETECTOR = {"fd_all3_timeout_ms": INT_POS_OPC, "fd_all3_interval_ms": INT_POS_OPC}
# Bracos, controlador e variante da regra de fusao do sessions-async
COLUNAS_MATRIZ = ("i", "fase", "rodada", "posicao", "celula", "modo", "falha", "papel", "bloco", "braco",
                  "controlador", "seed", "repoe")
COLUNAS_MATRIZ_FATORIAL = COLUNAS_MATRIZ + ("fusao",)
CONTROLADOR_DO_BRACO = {"A": "shadow", "B": "active", "PO": "shadow", "PL": "active", "AO": "shadow",
                        "AL": "active", "PD": "off", "AD": "off", "AR": "active", "AF": "off", "AE": "active"}
FUSAO_DO_BRACO = {"A": "pnn", "B": "pnn", "PO": "pnn", "PL": "pnn", "AO": "a1", "AL": "a1", "PD": "pnn",
                  "AD": "a1", "AR": "a1", "AF": "a1", "AE": "a1"}
VARIANTES_FUSAO = ("pnn", "a1")
BRACOS_AB = ("A", "B")
BRACOS_FATORIAL = ("PO", "PL", "AO", "AL")
# Escala: PD = PREFERRED_NON_NULL com o controlador desligado; PO e PL como no fatorial. AD = a1 com o controlador
# desligado, AL = a1 active, AR = AL com a regravacao do logout, AF = AD com o FD_ALL3 do --parametros (detector de
# 10 s), AE = AL com a regravacao enxuta. Uma familia por par (celula, bloco). O primeiro braco de cada familia e o
# desligado, obrigatorio.
FAMILIAS_ESCALA = (("PD", "PO", "PL"), ("AD", "AL", "AR", "AF", "AE"))
BRACOS_ESCALA = FAMILIAS_ESCALA[0] + FAMILIAS_ESCALA[1]
BRACOS_DESLIGADOS = tuple(f[0] for f in FAMILIAS_ESCALA)
BRACOS_SO_ESCALA = ("PD", "AD", "AR", "AF", "AE")   # nao existem fora da matriz de escala
# A vista de fusao no log do servidor (carimbo UTC com ms; codigo de cor removido)
LOG_FUSAO = "ISPN000093"
# A vista nova (troca de vista da particao) no log do servidor
LOG_VISTA = "ISPN000094"
VISTA_MEMBROS_RE = re.compile(r"ISPN000094: Received new cluster view for channel \S+: \[[^\]]*\] \((\d+)\)")
START_RE = re.compile(r"^fault=\S+ node=\S+ event=start t_epoch_ns=(\d+)\s*$")
NOS = ("isn1", "isn2", "isn3")   # padrao do fusao-vista (--nos muda)
COR_RE = re.compile(r"\x1b\[[0-9;]*m")
CARIMBO_RE = re.compile(r"(\d{4}-\d{2}-\d{2}) (\d{2}):(\d{2}):(\d{2}),(\d{3})")
END_RE = re.compile(r"^fault=\S+ node=\S+ event=end t_epoch_ns=(\d+)\s*$")
# 1.3 = AC-7, GUARDA, acao_p1, usadas_p1. A 1.4, das metricas da campanha de escala, tambem e aceita
ESQUEMAS_DECISOES = ("decisoes-controlador/1.3", "decisoes-controlador/1.4")
# Regravacao do logout: a 1.5 so com --controller-regravar-logout, isto e, so no braco AR
ESQUEMA_DECISOES_REGRAVACAO = "decisoes-controlador/1.5"
ESQUEMA_REFERENCIA = "referencia-p99/1"   # controle/ArquivoReferencia.java (ESQUEMA)
ATUADOR_NULO = "nulo"
POLITICA_NENHUMA = "nenhuma"
TIPO_AC5 = "AC-5"
TIPO_AC7 = "AC-7"   # P1-IC: o no suspeito ignora o cache de sessoes (reversivel)
ACOES_P1 = (TIPO_AC5, TIPO_AC7)   # valores de politica.acaoP1 (ParametrosPolitica.java)


class ErroUso(Exception):
    pass


class ErroArquivo(Exception):
    pass


class Recusa(Exception):
    pass


def ler_json(p):
    p = Path(p)
    if not p.is_file():
        raise ErroArquivo("arquivo ausente: %s" % p)
    try:
        return json.loads(p.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        raise ErroUso("JSON invalido em %s: %s" % (p, e))


def sha256(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def conferir_parametros(obj, t_enc_pior_s, sonda_replay=False):
    """{nome: valor} ou ErroUso. t_enc_pior_s e a parcela do teto que vem do orquestrador."""
    if isinstance(t_enc_pior_s, bool) or not isinstance(t_enc_pior_s, int) or t_enc_pior_s < 0:
        raise ErroUso("--t-enc-pior-s deve ser inteiro >= 0: %r" % (t_enc_pior_s,))
    esquema = obj.get("esquema") if isinstance(obj, dict) else None
    if esquema == ESQUEMA_PARAMETROS:
        nomes = dict(PARAMETROS)
    elif esquema == ESQUEMA_PARAMETROS_F3:
        nomes = dict(PARAMETROS, **PARAMETROS_F3)
    else:
        raise ErroUso("esquema deve ser %r ou %r (com F3)" % (ESQUEMA_PARAMETROS, ESQUEMA_PARAMETROS_F3))
    if not isinstance(obj.get("versao"), str) or not obj["versao"].strip():
        raise ErroUso("versao ausente")
    ps = obj.get("parametros")
    if not isinstance(ps, dict):
        raise ErroUso("bloco parametros ausente")
    # "usuarios" e o s3_users com o nome da campanha; os dois juntos seriam dois valores para uma opcao
    for alias, nome in ALIAS_CARGA.items():
        if alias in ps:
            if nome in ps:
                raise ErroUso("%s e %s no mesmo arquivo: os dois vao ao programa como --%s; use um so"
                              % (alias, nome, nome.replace("_", "-")))
            ps = {(nome if k == alias else k): x for k, x in ps.items()}
    faltam = sorted(set(nomes) - set(ps))
    sobram = sorted(set(ps) - set(nomes) - set(PARAMETROS_CARGA) - set(PARAMETROS_SONDA)
                    - set(PARAMETROS_VARREDURA) - set(PARAMETROS_ESCALA) - set(PARAMETROS_REGRAVACAO)
                    - set(PARAMETROS_DETECTOR))
    if faltam:
        raise ErroUso("parametros ausentes (obrigatorios, sem padrao): %s" % ", ".join(faltam))
    if sobram:
        raise ErroUso("parametros desconhecidos: %s" % ", ".join(sobram))
    escala = conferir_escala(ps)
    n_nos = escala.get("nos", NOS_PADRAO)
    v = {}
    for nome, (tipo, arg) in nomes.items():
        p = ps[nome]
        if not isinstance(p, dict) or set(p) != {"valor", "origem"}:
            raise ErroUso("%s: use {\"valor\": ..., \"origem\": \"...\"}" % nome)
        origem = p["origem"]
        if not isinstance(origem, str) or not origem.strip():
            raise ErroUso("%s sem origem (numero sem origem nao entra)" % nome)
        x = p["valor"]
        if tipo == "int":
            if isinstance(x, bool) or not isinstance(x, int) or x < arg:
                raise ErroUso("%s deve ser inteiro >= %d: %r" % (nome, arg, x))
        elif tipo == "enum":
            if x not in arg:
                raise ErroUso("%s deve ser um de %s: %r" % (nome, ", ".join(arg), x))
        elif tipo == "no":
            m = NO_RE.match(x) if isinstance(x, str) else None
            if not m or int(m.group(1)) > n_nos:
                raise ErroUso("%s deve ser isn1..isn%d (nos = %d): %r" % (nome, n_nos, n_nos, x))
        v[nome] = x
    v.update(conferir_carga(ps))
    v.update(conferir_sonda(ps, sonda_replay))
    v.update(conferir_varredura(ps, sonda_replay, v))
    v.update(escala)   # o nos por ultimo, so quando presente
    v.update(conferir_opcionais(ps, PARAMETROS_REGRAVACAO))   # regravacao do logout, so quando presentes
    v.update(conferir_detector(ps))   # FD_ALL3 do braco AF, so quando presentes
    for f in ("f1", "f2", "f3", "f4"):
        if f + "_dur_s" not in v:
            continue
        if v["inj_offset_s"] + v[f + "_dur_s"] > v["duracao_s"]:
            raise ErroUso("%s acaba depois do fim da carga: inj_offset_s + %s_dur_s = %d > duracao_s = %d"
                          % (f.upper(), f, v["inj_offset_s"] + v[f + "_dur_s"], v["duracao_s"]))
    minimo = (v["duracao_s"] + t_enc_pior_s + v["religamento_prazo_s"] + v["convergencia_teto_s"]
              + v["convergencia_periodo_s"])
    if v["exec_teto_s"] < minimo:
        raise ErroUso("exec_teto_s = %d < duracao_s (%d) + t_enc_pior_s (%d) + religamento_prazo_s (%d) + "
                      "convergencia_teto_s (%d) + convergencia_periodo_s (%d) = %d (o pre-registro soma ainda o tempo "
                      "ate a ancora e o fechamento, com folga)"
                      % (v["exec_teto_s"], v["duracao_s"], t_enc_pior_s, v["religamento_prazo_s"],
                         v["convergencia_teto_s"], v["convergencia_periodo_s"], minimo))
    return v


def conferir_opcionais(ps, tabela):
    """{nome: valor} dos campos de tabela presentes em ps (na ordem da tabela), com forma, origem, tipo e faixa."""
    v = {}
    for nome, (tipo, minimo, exclusivo, maximo) in tabela.items():
        if nome not in ps:
            continue
        p = ps[nome]
        if not isinstance(p, dict) or set(p) != {"valor", "origem"}:
            raise ErroUso("%s: use {\"valor\": ..., \"origem\": \"...\"}" % nome)
        origem = p["origem"]
        if not isinstance(origem, str) or not origem.strip():
            raise ErroUso("%s sem origem (numero sem origem nao entra)" % nome)
        x = p["valor"]
        if tipo == "int":
            ok = not isinstance(x, bool) and isinstance(x, int)
            desc = "inteiro"
        else:
            ok = not isinstance(x, bool) and isinstance(x, (int, float)) and math.isfinite(x)
            desc = "numero"
        if ok:
            ok = (x > minimo if exclusivo else x >= minimo) and (maximo is None or x <= maximo)
        if not ok:
            faixa = ("> %s" if exclusivo else ">= %s") % minimo
            if maximo is not None:
                faixa = "em [%s, %s]" % (minimo, maximo)
            raise ErroUso("%s deve ser %s %s (S3Parametros.validar): %r" % (nome, desc, faixa, x))
        v[nome] = x
    return v


def conferir_detector(ps):
    """fd_all3_timeout_ms e fd_all3_interval_ms (os dois ou nenhum; interval < timeout)."""
    v = conferir_opcionais(ps, PARAMETROS_DETECTOR)
    if not v:
        return v
    if len(v) != len(PARAMETROS_DETECTOR):
        raise ErroUso("fd_all3_timeout_ms e fd_all3_interval_ms vao juntos (os dois ou nenhum): so %s"
                      % ", ".join(sorted(v)))
    if v["fd_all3_interval_ms"] >= v["fd_all3_timeout_ms"]:
        raise ErroUso("fd_all3_interval_ms (%d) deve ser menor que fd_all3_timeout_ms (%d)"
                      % (v["fd_all3_interval_ms"], v["fd_all3_timeout_ms"]))
    return v


def conferir_escala(ps):
    """{nos: N} se presente: {"valor": inteiro >= 2, "origem": texto}; ErroUso fora disso."""
    if "nos" not in ps:
        return {}
    p = ps["nos"]
    if not isinstance(p, dict) or set(p) != {"valor", "origem"}:
        raise ErroUso("nos: use {\"valor\": ..., \"origem\": \"...\"}")
    if not isinstance(p["origem"], str) or not p["origem"].strip():
        raise ErroUso("nos sem origem (numero sem origem nao entra)")
    x = p["valor"]
    if isinstance(x, bool) or not isinstance(x, int) or x < 2:
        raise ErroUso("nos deve ser inteiro >= 2 (um cluster de 1 no nao tem F2): %r" % (x,))
    return {"nos": x}


def conferir_carga(ps):
    """{nome: valor} dos campos de PARAMETROS_CARGA presentes em ps (na ordem da tabela) ou ErroUso."""
    v = conferir_opcionais(ps, PARAMETROS_CARGA)
    ef = dict(PADROES_CARGA_PROGRAMA, **{k: x for k, x in v.items() if k in PADROES_CARGA_PROGRAMA})
    if ef["s3_users"] + ef["s3_limit_accounts"] <= 0:
        raise ErroUso("s3_users + s3_limit_accounts = 0 (S3 sem nenhuma identidade; o ausente vale o padrao do "
                      "programa: s3_users 20, s3_limit_accounts 10)")
    if ef["s3_back_max_sec"] < ef["s3_back_min_sec"]:
        raise ErroUso("s3_back_max_sec (%s) < s3_back_min_sec (%s) (o ausente vale o padrao do programa: 3 s e 1 s)"
                      % (ef["s3_back_max_sec"], ef["s3_back_min_sec"]))
    return v


def conferir_sonda(ps, sonda_replay):
    """{nome: valor} dos campos de PARAMETROS_SONDA presentes em ps ou ErroUso; sem a sonda, presente e recusa."""
    presentes = [k for k in PARAMETROS_SONDA if k in ps]
    if presentes and not sonda_replay:
        raise ErroUso("%s so vale com a sonda de replay (--sonda-replay do orquestrador): sem ela o programa nao le "
                      "os --s3-replay-*, e o arquivo de parametros nao pode registrar um valor que nao valeu"
                      % ", ".join(presentes))
    v = conferir_opcionais(ps, PARAMETROS_SONDA)
    ef = dict(PADROES_SONDA_PROGRAMA, **{k: x for k, x in v.items() if k in PADROES_SONDA_PROGRAMA})
    if ef["s3_replay_max_sec"] < ef["s3_replay_min_sec"]:
        raise ErroUso("s3_replay_max_sec (%s) < s3_replay_min_sec (%s) (o ausente vale o padrao do programa: 3 s e "
                      "1 s)" % (ef["s3_replay_max_sec"], ef["s3_replay_min_sec"]))
    return v


def conferir_varredura(ps, sonda_replay, v):
    """{fusao_teto_s: n} se presente; so com a sonda; a espera vence antes do fim da carga."""
    if "fusao_teto_s" in ps and not sonda_replay:
        raise ErroUso("fusao_teto_s so vale com a sonda de replay (--sonda-replay do orquestrador): a varredura, que a "
                      "espera pela fusao antecede, so roda com ela")
    out = conferir_opcionais(ps, PARAMETROS_VARREDURA)
    if out:
        fim = v["inj_offset_s"] + v["f2_dur_s"] + out["fusao_teto_s"]
        if fim > v["duracao_s"]:
            raise ErroUso("fusao_teto_s: inj_offset_s + f2_dur_s + fusao_teto_s = %d > duracao_s = %d (a espera pela "
                          "fusao tem de vencer antes do fim da carga, para nao somar ao exec_teto_s)"
                          % (fim, v["duracao_s"]))
    return out


def ler_nos(obj):
    """(N, fonte) do campo opcional parametros.nos: inteiro >= 2 com origem; ausente, (3, padrao)."""
    ps = obj.get("parametros") if isinstance(obj, dict) else None
    if not isinstance(ps, dict):
        raise ErroUso("bloco parametros ausente")
    v = conferir_escala(ps)
    return (v["nos"], "parametros") if "nos" in v else (NOS_PADRAO, "padrao")


def cmd_nos(a):
    n, fonte = ler_nos(ler_json(a.arquivo))
    print("nos\t%d\t%s" % (n, fonte))


def rotulo_carga(obj):
    """O campo de topo opcional "carga" ou None; ErroUso se nao for um rotulo curto."""
    if "carga" not in obj:
        return None
    r = obj["carga"]
    if not isinstance(r, str) or not ROTULO_CARGA_RE.match(r):
        raise ErroUso("carga (rotulo da carga, campo de topo) deve ser texto curto em [A-Za-z0-9+._-]: %r" % (r,))
    return r


def cmd_parametros(a):
    obj = ler_json(a.arquivo)
    v = conferir_parametros(obj, a.t_enc_pior_s, sonda_replay=a.sonda_replay)
    rot = rotulo_carga(obj)
    for nome, x in v.items():
        print("%s\t%s" % (nome, x))
    if rot is not None:
        print("carga\t%s" % rot)


def cmd_controlador(a):
    obj = ler_json(a.arquivo)
    if not isinstance(obj, dict):
        raise ErroUso("controlador nao e objeto JSON")
    pol = obj.get("politica")
    tem_pol = isinstance(pol, dict)
    if a.exigir_politica and not tem_pol:
        raise Recusa("braco B sem o bloco politica no --controller-config (A-3 da V-W5, O10 da V-W2a): o atuador "
                     "seria o nulo e a politica 'nenhuma'")
    if tem_pol and pol.get("tetoLagMs") != a.hotrod_timeout_ms:
        raise Recusa("politica.tetoLagMs = %r difere de --hotrod-timeout-ms = %d (R7 da V-W2a)"
                     % (pol.get("tetoLagMs"), a.hotrod_timeout_ms))
    p2 = pol.get("p2Habilitada", "ausente") if tem_pol else "sem bloco politica"
    if a.exigir_p2_desabilitada and p2 is not False:
        raise Recusa("politica.p2Habilitada = %r: na calibracao e na avaliacao tem de ser false (a P2/AC-2 e "
                     "exploratoria e fica fora do braco B)" % (p2,))
    ap1 = pol.get("acaoP1") if tem_pol else None
    if a.exigir_acao_p1:
        if not tem_pol or ap1 is None:
            raise Recusa("politica.acaoP1 ausente: na avaliacao o --controller-config traz %s "
                         "explicito" % a.exigir_acao_p1)
        if ap1 != a.exigir_acao_p1:
            raise Recusa("politica.acaoP1 = %r difere de %s (V-3: o P1 da avaliacao e o %s)"
                         % (ap1, a.exigir_acao_p1, a.exigir_acao_p1))
        org = pol.get("origem")
        o_ap1 = org.get("acaoP1") if isinstance(org, dict) else None
        if not isinstance(o_ap1, str) or not o_ap1.strip():
            raise Recusa("politica.origem.acaoP1 ausente ou vazio (origem obrigatoria, como a dos demais numeros)")
    print("sha256\t%s" % sha256(a.arquivo))
    print("politica\t%s" % ("sim" if tem_pol else "nao"))
    print("p2_habilitada\t%s" % (("true" if p2 else "false") if isinstance(p2, bool) else "-"))
    print("acao_p1\t%s" % (ap1 if isinstance(ap1, str) else "-"))
    print("defasagem\t%s" % ("sim" if isinstance(obj.get("defasagem"), dict) else "nao"))


def primeira_linha(p):
    p = Path(p)
    if not p.is_file():
        raise ErroArquivo("trilha ausente: %s" % p)
    try:
        prim = p.read_bytes().decode("utf-8", errors="replace").split("\n", 1)[0]
        o = json.loads(prim)
    except (OSError, ValueError):
        raise ErroArquivo("primeira linha ilegivel em %s" % p)
    if not isinstance(o, dict) or o.get("tipo") != "meta":
        raise ErroArquivo("primeira linha de %s nao e meta" % p)
    return o


def cmd_meta(a):
    m = primeira_linha(a.decisoes)
    problemas = []
    if a.regravacao not in (None, "off"):   # braco AR: a trilha da regravacao
        if m.get("esquema") != ESQUEMA_DECISOES_REGRAVACAO:
            problemas.append("esquema %r no braco AR (esperado %s: com --controller-regravar-logout a trilha e a 1.5)"
                             % (m.get("esquema"), ESQUEMA_DECISOES_REGRAVACAO))
    elif m.get("esquema") not in ESQUEMAS_DECISOES:
        problemas.append("esquema %r (esperado %s)" % (m.get("esquema"), " ou ".join(ESQUEMAS_DECISOES)))
    modo = "shadow" if a.braco == "A" else "active"
    if m.get("modo") != modo:
        problemas.append("modo %r no braco %s (esperado %s: braco trocado)" % (m.get("modo"), a.braco, modo))
    if m.get("param_sha256") != a.param_sha256:
        problemas.append("param_sha256 %r difere do --controller-config da campanha (%s)"
                         % (m.get("param_sha256"), a.param_sha256))
    if a.braco == "B":
        if not m.get("atuador") or m.get("atuador") == ATUADOR_NULO:
            problemas.append("atuador %r (braco B com atuador nulo nao atua)" % m.get("atuador"))
        if not m.get("politica") or m.get("politica") == POLITICA_NENHUMA:
            problemas.append("politica %r (braco B sem politica nao atua)" % m.get("politica"))
        if m.get("parametros_politica") is None:
            problemas.append("parametros_politica nulo (sem o bloco politica)")
    pp = m.get("parametros_politica")
    p2 = pp.get("p2_habilitada", "ausente") if isinstance(pp, dict) else "sem parametros_politica"
    if a.exigir_p2_desabilitada and p2 is not False:
        problemas.append("parametros_politica.p2_habilitada = %r (D-B: false na calibracao e na avaliacao)" % (p2,))
    ap1 = pp.get("acao_p1", "ausente") if isinstance(pp, dict) else "sem parametros_politica"
    if a.exigir_acao_p1 and ap1 != a.exigir_acao_p1:
        problemas.append("parametros_politica.acao_p1 = %r (V-3: %s na avaliacao)" % (ap1, a.exigir_acao_p1))
    if a.regravacao is not None:
        problemas += problemas_regravacao(m, a.regravacao)
    if a.regravacao_modo is not None:   # so com --regravacao <ms> (conferido no main)
        problemas += problemas_regravacao_modo(m, a.regravacao_modo)
    print("modo\t%s" % m.get("modo"))
    print("atuador\t%s" % m.get("atuador"))
    print("politica\t%s" % m.get("politica"))
    print("param_sha256\t%s" % m.get("param_sha256"))
    print("acao_p1\t%s" % (ap1 if isinstance(pp, dict) and isinstance(pp.get("acao_p1"), str) else "-"))
    if a.regravacao is not None:   # regravacao do logout: so com a opcao
        print("regravacao\t%s" % (json.dumps(m["regravacao"], ensure_ascii=True, separators=(",", ":"))
                                   if "regravacao" in m else "-"))
    if problemas:
        raise Recusa("meta do braco %s: %s" % (a.braco, "; ".join(problemas)))


def problemas_regravacao(m, esperado):
    """Problemas do campo regravacao da meta contra --regravacao: off (sem o campo, ou habilitada = false) ou o
    prazo em ms do braco AR (habilitada = true e retroativa_ms = prazo)."""
    presente, r = "regravacao" in m, m.get("regravacao")
    bruto = json.dumps(r, ensure_ascii=True) if presente else "ausente"
    if esperado == "off":
        if not presente or (isinstance(r, dict) and r.get("habilitada") is False):
            return []
        return ["regravacao %s num braco sem --controller-regravar-logout (esperado sem o campo, trilha 1.4)" % bruto]
    if not isinstance(r, dict):
        return ["regravacao %s no braco AR (esperado {habilitada, retroativa_ms, periodo_ms}: o programa nao aplicou "
                "--controller-regravar-logout %s?)" % (bruto, esperado)]
    prob = []
    if r.get("habilitada") is not True:
        prob.append("regravacao.habilitada = %r: desligada no braco AR (o programa nao aplicou "
                    "--controller-regravar-logout %s?)" % (r.get("habilitada"), esperado))
    rt = r.get("retroativa_ms")
    if isinstance(rt, bool) or not isinstance(rt, int) or rt != int(esperado):
        prob.append("regravacao.retroativa_ms = %r, e o --controller-regravar-logout foi %s" % (rt, esperado))
    return prob


def problemas_regravacao_modo(m, esperado):
    """regravacao.modo da meta contra --regravacao-modo: enxuta (braco AE) exige "enxuta"; completa (AR)
    aceita o campo ausente (o programa so o grava no enxuto) ou "completa"."""
    r = m.get("regravacao")
    modo = r.get("modo") if isinstance(r, dict) else None
    if esperado == "enxuta" and modo != "enxuta":
        return ["regravacao.modo = %r no braco AE (esperado 'enxuta': o programa nao aplicou "
                "--controller-regravar-modo enxuta?)" % (modo,)]
    if esperado == "completa" and modo not in (None, "completa"):
        return ["regravacao.modo = %r num braco com a regravacao completa (esperado ausente ou 'completa')" % (modo,)]
    return []


def ler_trilha(p):
    """(linhas, completa); ultima linha truncada e descartada (contrato, regra 1)."""
    p = Path(p)
    if not p.is_file():
        raise ErroArquivo("trilha ausente: %s" % p)
    partes = p.read_bytes().decode("utf-8", errors="replace").split("\n")
    sem_quebra = partes[-1] != ""
    if not sem_quebra:
        partes = partes[:-1]
    linhas, completa = [], True
    for i, bruta in enumerate(partes):
        if not bruta.strip():
            continue
        try:
            o = json.loads(bruta)
        except ValueError:
            if i == len(partes) - 1 and sem_quebra:
                completa = False
                break
            raise ErroArquivo("linha %d ilegivel em %s" % (i + 1, p))
        if isinstance(o, dict):
            linhas.append(o)
    if not linhas or linhas[0].get("tipo") != "meta":
        raise ErroArquivo("trilha sem meta: %s" % p)
    if linhas[-1].get("tipo") != "fim":
        completa = False
    return linhas, completa


def completude(linhas, completa):
    """(fim, linhas_perdidas, motivo ou None) da trilha de decisoes. Completa so com a linha fim no final (regra
    geral 2 do contrato: sem fim = execucao interrompida) e linhas_perdidas = 0 nela (campo do fim de decisoes desde
    a v1.1: erros de escrita mais linhas recebidas com a trilha fechada)."""
    if not completa:
        return "nao", "-", "sem a linha fim (execucao interrompida; contrato JSONL, regra geral 2)"
    fim = linhas[-1]
    if "linhas_perdidas" not in fim:
        return "sim", "-", "fim sem linhas_perdidas (campo do contrato 1.1+)"
    lp = fim["linhas_perdidas"]
    if isinstance(lp, bool) or not isinstance(lp, int) or lp < 0:
        return "sim", "-", "linhas_perdidas invalido no fim: %r" % (lp,)
    if lp > 0:
        return "sim", str(lp), "linhas_perdidas = %d no fim" % lp
    return "sim", "0", None


def _campo(x):
    return " ".join(str(x).split()) or "-"


def resumo_ac7(linhas):
    """(alvos APLICADA, erros dos FALHOU executados, desfazeres "origem:resultado", ativa no fim) do AC-7 executado.
    Mesma regra do resumo_ac7 do comparar_bracos.py: aplicacao executada (APLICADA ou FALHOU) sem REVERTER executado
    com sucesso depois dela, no mesmo alvo, fica ativa no fim."""
    alvos, erros, desfazer, ativa = [], [], [], {}
    for o in linhas:
        ac = o.get("acao") if isinstance(o.get("acao"), dict) else {}
        if o.get("tipo") != "acao" or ac.get("tipo") != TIPO_AC7 or o.get("executada") is not True:
            continue
        alvo, res = ac.get("alvo"), o.get("resultado")
        if o.get("operacao") == "APLICAR":
            if res == "APLICADA":
                if str(alvo) not in alvos:
                    alvos.append(str(alvo))
                ativa[alvo] = True
            elif res == "FALHOU":
                erros.append(_campo(o.get("erro")))
                ativa[alvo] = True
        elif o.get("operacao") == "REVERTER":
            desfazer.append("%s:%s" % (_campo(o.get("origem")), _campo(res)))
            if res != "FALHOU":
                ativa[alvo] = False
    return alvos, erros, desfazer, any(ativa.values())


def cmd_trilha(a):
    linhas, completa = ler_trilha(a.decisoes)
    fim, perdidas, motivo = completude(linhas, completa)
    aplicada, falhou = None, []
    for o in linhas:
        ac = o.get("acao") if isinstance(o.get("acao"), dict) else {}
        if o.get("tipo") != "acao" or o.get("operacao") != "APLICAR" or ac.get("tipo") != TIPO_AC5:
            continue
        if o.get("resultado") == "APLICADA" and aplicada is None:
            aplicada = ac.get("alvo")
        elif o.get("resultado") == "FALHOU" and o.get("executada") is True:
            falhou.append(str(ac.get("alvo")))
    print("trilha_ac5\t%s" % (aplicada or "-"))
    print("ac5_falhou_executada\t%d" % len(falhou))
    print("ac5_falhou_alvos\t%s" % (",".join(falhou) or "-"))
    print("trilha_completa\t%s" % ("sim" if completa else "nao"))
    print("fim\t%s" % fim)
    print("linhas_perdidas\t%s" % perdidas)
    print("trilha_incompleta\t%s" % ("sim" if motivo else "nao"))
    print("trilha_incompleta_motivo\t%s" % (motivo or "-"))
    alvos7, erros7, desf7, ativa7 = resumo_ac7(linhas)
    print("trilha_ac7\t%s" % (",".join(alvos7) or "-"))
    print("ac7_falhou_executada\t%d" % len(erros7))
    print("ac7_falhou_erros\t%s" % (",".join(erros7) or "-"))
    print("ac7_desfazer\t%s" % (",".join(desf7) or "-"))
    print("ac7_ativa_no_fim\t%s" % ("sim" if ativa7 else "nao"))
    if (aplicada or "-") != a.sinal_alvo:
        raise Recusa("AC-5 APLICADA na trilha = %s, na linha de fim da carga = %s" % (aplicada or "-", a.sinal_alvo))


def ler_matriz(p):
    """(colunas, linhas) de uma matriz de campanha_s3_matriz.py, de 13 ou 14 colunas; ErroUso/ErroArquivo."""
    p = Path(p)
    if not p.is_file():
        raise ErroArquivo("matriz ausente: %s" % p)
    try:
        txt = p.read_bytes().decode("ascii")
    except (OSError, UnicodeDecodeError) as e:
        raise ErroUso("matriz ilegivel %s: %s" % (p, e))
    linhas = txt.replace("\r", "").split("\n")
    cab = tuple(linhas[0].split("\t"))
    if cab not in (COLUNAS_MATRIZ, COLUNAS_MATRIZ_FATORIAL):
        raise ErroUso("cabecalho de %s nao e o de campanha_s3_matriz.py (13 colunas, ou 14 com fusao no fim)" % p)
    out = []
    for n, l in enumerate(linhas[1:], start=2):
        if not l:
            continue
        campos = l.split("\t")
        if len(campos) != len(cab):
            raise ErroUso("%s:%d com %d campos (esperado %d)" % (p, n, len(campos), len(cab)))
        x = dict(zip(cab, campos))
        x["_linha"] = n
        out.append(x)
    return cab, out


def problemas_de_pareamento(cab, linhas):
    """Lista de problemas da matriz (vazia = pareamento ok) e o resumo {nome: valor}."""
    fatorial = cab == COLUNAS_MATRIZ_FATORIAL
    # escala: matriz com PD ou AD; o par e (celula, bloco), porque o bloco e o indice da repeticao nas celulas
    escala = any(x["braco"] in BRACOS_DESLIGADOS for x in linhas)
    prob, blocos = [], {}
    for x in linhas:
        br, n = x["braco"], x["_linha"]
        fus = x.get("fusao", "pnn")
        if br not in CONTROLADOR_DO_BRACO:
            prob.append("linha %d: braco %s desconhecido (A, B; no fatorial, PO, PL, AO, AL; na escala, PD, PO, PL, "
                        "AD, AL, AR, AF, AE)" % (n, br))
            continue
        if (br in BRACOS_FATORIAL or br in BRACOS_SO_ESCALA) and not fatorial:
            prob.append("linha %d: braco %s so na matriz fatorial (14 colunas, com fusao)" % (n, br))
        if escala and br not in BRACOS_ESCALA:
            prob.append("linha %d: braco %s numa matriz de escala (com PD ou AD: so PD, PO e PL, ou AD, AL, AR, AF e AE)"
                        % (n, br))
        elif not escala and br in BRACOS_SO_ESCALA:
            prob.append("linha %d: braco %s so na matriz de escala (com PD ou AD)" % (n, br))
        if fus not in VARIANTES_FUSAO:
            prob.append("linha %d: fusao %s desconhecida (pnn ou a1)" % (n, fus))
        elif fus != FUSAO_DO_BRACO[br]:
            prob.append("linha %d: fusao %s no braco %s (esperado %s)" % (n, fus, br, FUSAO_DO_BRACO[br]))
        if x["controlador"] != CONTROLADOR_DO_BRACO[br]:
            prob.append("linha %d: controlador %s no braco %s (esperado %s)"
                        % (n, x["controlador"], br, CONTROLADOR_DO_BRACO[br]))
        if x["bloco"] == "-":
            if br != "A":
                prob.append("linha %d: braco %s sem bloco (so o A da calibracao vem sem bloco)" % (n, br))
            continue
        blocos.setdefault((x["bloco"], x["celula"]) if escala else x["bloco"], []).append(x)
    n_ab = n_fat = n_esc = 0
    for chave, xs in sorted(blocos.items(), key=lambda kv: kv[0]):
        b = "%s (%s)" % chave if escala else chave
        bracos = sorted(x["braco"] for x in xs)
        if escala:
            fam = next((f for f in FAMILIAS_ESCALA if f[0] in bracos), ())
            if fam and set(bracos) <= set(fam) and len(bracos) >= 2 and len(set(bracos)) == len(bracos):
                n_esc += 1
            else:
                prob.append("bloco %s: bracos %s (escala: o PD e ao menos um de PO e PL, ou o AD e ao menos um de AL, "
                            "AR, AF e AE; cada um uma vez, sem misturar as familias)" % (b, ",".join(x["braco"] for x in xs)))
        elif bracos == sorted(BRACOS_AB):
            n_ab += 1
        elif bracos == sorted(BRACOS_FATORIAL):
            n_fat += 1
        else:
            prob.append("bloco %s: bracos %s (esperado A e B, ou PO, PL, AO e AL, cada um uma vez)"
                        % (b, ",".join(x["braco"] for x in xs)))
        for campo, nome in (("celula", "celula"), ("papel", "papel"), ("seed", "semente")):
            vals = sorted({x[campo] for x in xs})
            if len(vals) > 1:
                prob.append("bloco %s: %s diferente entre os bracos (%s)" % (b, nome, ", ".join(vals)))
    presentes = {x.get("fusao", "pnn") for x in linhas}
    desl = "/".join(d for d in BRACOS_DESLIGADOS if any(x["braco"] == d for x in linhas))
    resumo = {"formato": ("escala (14 colunas, com %s)" % desl if escala else "fatorial (14 colunas)") if fatorial
              else "campanha-s3 (13 colunas)",
              "linhas": len(linhas), "blocos_ab": n_ab, "blocos_fatorial": n_fat, "blocos_escala": n_esc,
              "sem_bloco": sum(1 for x in linhas if x["bloco"] == "-"),
              "fusao": ",".join(v for v in VARIANTES_FUSAO if v in presentes) or "-"}
    return prob, resumo


def cmd_pareamento(a):
    cab, linhas = ler_matriz(a.matriz)
    prob, resumo = problemas_de_pareamento(cab, linhas)
    for k, v in resumo.items():
        print("%s\t%s" % (k, v))
    if prob:
        raise Recusa("pareamento quebrado em %s (plano 5.2; DT-027 secoes 1 e 5): %s" % (a.matriz, "; ".join(prob)))


def carimbo_ms(linha):
    """Epoch ms do carimbo do servidor ("AAAA-MM-DD HH:MM:SS,mmm", UTC) na linha, ou None."""
    m = CARIMBO_RE.search(COR_RE.sub("", linha))
    if not m:
        return None
    d = datetime.datetime.strptime("%s %s:%s:%s" % m.group(1, 2, 3, 4), "%Y-%m-%d %H:%M:%S")
    return int(d.replace(tzinfo=datetime.timezone.utc).timestamp()) * 1000 + int(m.group(5))


def ler_end_ns(p):
    p = Path(p)
    if not p.is_file():
        return None
    for l in p.read_text(encoding="utf-8", errors="replace").splitlines():
        m = END_RE.match(l.strip())
        if m:
            return int(m.group(1))
    return None


def vista_de_fusao(linhas_log, end_ns, log_driver=None, nos=NOS):
    """Primeira vista de fusao depois do end em qualquer no. linhas_log: [(no, linha)]."""
    por_no = {n: {"linhas": 0, "primeira_apos_end_ms": None} for n in nos}
    for no, l in linhas_log:
        if LOG_FUSAO not in l:
            continue
        pn = por_no.setdefault(no, {"linhas": 0, "primeira_apos_end_ms": None})
        pn["linhas"] += 1
        t = carimbo_ms(l)
        if end_ns is None or t is None or t * 10**6 < end_ns:
            continue
        if pn["primeira_apos_end_ms"] is None or t < pn["primeira_apos_end_ms"]:
            pn["primeira_apos_end_ms"] = t
    cand = [(v["primeira_apos_end_ms"], n) for n, v in sorted(por_no.items()) if v["primeira_apos_end_ms"] is not None]
    out = {"fonte": "%s (log do servidor por podman logs; carimbo UTC com ms; DT-027 secao 2.2)" % LOG_FUSAO,
           "log_driver": log_driver, "end_ns": end_ns, "primeira_apos_end_ms": None, "primeira_apos_end_ns": None,
           "desde_end_s": None, "no": None, "por_no": por_no, "motivo": None}
    if end_ns is None:
        out["motivo"] = "sem marcador end (sem falha, ou falha sem o fim): nada a separar"
    elif not cand:
        out["motivo"] = ("nenhuma linha %s depois do end em nenhum no (log do Podman: %s; com o journald, as recusas "
                         "Hot Rod podem suprimir linhas, P-A4.2)" % (LOG_FUSAO, log_driver or "desconhecido"))
    else:
        t, no = min(cand)
        out.update({"primeira_apos_end_ms": t, "primeira_apos_end_ns": t * 10**6,
                    "desde_end_s": round((t * 10**6 - end_ns) / 1e9, 3), "no": no})
    return out


def fusao_pela_trilha(linhas_obs, end_ns):
    """t_fusao_ns = primeira amostra "topologia" da trilha de observaveis do
    controlador em ou depois do end em que todos os nos esperados respondem com numero_de_nos = nos esperados (a
    trilha nao traz node_names: num cluster de 3, cada no ver 3 e a mesma vista de 3 membros). linhas_obs: as linhas
    do observaveis-rep-NNN.jsonl (a ultima, truncada, e as que nao sao JSON ficam fora)."""
    esperados, amostras = 3, []
    for l in linhas_obs:
        try:
            o = json.loads(l)
        except ValueError:
            continue
        if not isinstance(o, dict):
            continue
        if o.get("tipo") == "meta" and isinstance(o.get("nos_esperados"), int) and o["nos_esperados"] > 0:
            esperados = o["nos_esperados"]
        elif o.get("tipo") == "topologia" and isinstance(o.get("t_ns"), int) and isinstance(o.get("por_no"), list):
            amostras.append(o)
    amostras.sort(key=lambda o: o["t_ns"])
    passos = sorted((b["t_ns"] - a["t_ns"]) / 1e9 for a, b in zip(amostras, amostras[1:]))
    out = {"fonte": "observaveis-rep-NNN.jsonl (sonda de topologia do controlador, shadow e active; P-65)",
           "criterio": "primeira amostra em ou depois do end com os %d nos respondendo e numero_de_nos = %d em todos "
                       "(a trilha nao traz node_names)" % (esperados, esperados),
           "nos_esperados": esperados, "end_ns": end_ns, "t_fusao_ns": None, "desde_end_s": None,
           "amostras_apos_end": 0, "periodo_amostras_s": round(passos[len(passos) // 2], 3) if passos else None,
           "motivo": None}
    if end_ns is None:
        out["motivo"] = "sem marcador end (sem falha, ou falha sem o fim): sem instante da fusao"
        return out
    if not amostras:
        out["motivo"] = "trilha de observaveis sem amostra de topologia (arquivo ausente ou vazio)"
        return out
    for o in amostras:
        if o["t_ns"] < end_ns:
            continue
        out["amostras_apos_end"] += 1
        pn = o["por_no"]
        if len(pn) == esperados and all(isinstance(x, dict) and x.get("respondeu") is True
                                         and x.get("numero_de_nos") == esperados for x in pn):
            out["t_fusao_ns"] = o["t_ns"]
            out["desde_end_s"] = round((o["t_ns"] - end_ns) / 1e9, 3)
            return out
    out["motivo"] = ("nenhuma amostra depois do end com os %d nos em %d ate o fim da trilha (%d amostra(s) depois do "
                     "end)" % (esperados, esperados, out["amostras_apos_end"]))
    return out


def cmd_fusao_trilha(a):
    p = Path(a.observaveis)
    linhas = p.read_bytes().decode("utf-8", errors="replace").splitlines() if p.is_file() else []
    print(json.dumps(fusao_pela_trilha(linhas, ler_end_ns(a.marcadores)), ensure_ascii=True))


def cmd_fusao_vista(a):
    linhas = []
    p = Path(a.logs)
    if p.is_file():
        for l in p.read_bytes().decode("utf-8", errors="replace").splitlines():
            if "\t" in l:
                no, resto = l.split("\t", 1)
                linhas.append((no.strip(), resto))
    nos = tuple(a.nos.split(",")) if a.nos else NOS
    if not all(NO_RE.match(n) for n in nos):
        raise ErroUso("--nos deve ser isn1,...,isnN: %r" % a.nos)
    print(json.dumps(vista_de_fusao(linhas, ler_end_ns(a.marcadores), a.log_driver, nos), ensure_ascii=True,
                     sort_keys=False))


def cmd_referencia(a):
    obj = ler_json(a.arquivo)
    if not isinstance(obj, dict) or obj.get("esquema") != ESQUEMA_REFERENCIA:
        raise ErroUso("referencia %s: esquema deve ser %r" % (a.arquivo, ESQUEMA_REFERENCIA))
    if not isinstance(obj.get("p99_ns"), dict):
        raise ErroUso("referencia %s sem o objeto p99_ns" % a.arquivo)
    cenario, perfil = obj.get("cenario"), obj.get("perfil")
    print("sha256\t%s" % sha256(a.arquivo))
    print("cenario\t%s" % cenario)
    print("perfil\t%s" % perfil)
    if cenario != "S3":
        raise Recusa("referencia %s e do cenario %r, e as campanhas sao S3" % (a.arquivo, cenario))
    if perfil != a.perfil:
        raise Recusa("referencia %s e do perfil %r, mas foi dada como --referencia-%s (B2 da V-W6: o programa a "
                     "recusaria, LigacaoControlador.java:204)" % (a.arquivo, perfil, a.perfil))


def cmd_vista_particao(a):
    """So registro: primeira vista com menos de N membros depois do start, por no e no cluster."""
    nos = [x for x in (a.nos or "").split(",") if x]
    if not nos or any(not NO_RE.match(x) for x in nos):
        raise ErroUso("--nos deve ser isn1,...,isnN: %r" % a.nos)
    n = len(nos)
    start = None
    mp = Path(a.marcadores)
    if mp.is_file():
        for l in mp.read_text(encoding="utf-8", errors="replace").splitlines():
            mm = START_RE.match(l)
            if mm:
                start = int(mm.group(1))
                break
    por_no, motivo = {}, None
    lp = Path(a.logs)
    if start is None:
        motivo = "sem marcador start em %s" % a.marcadores
    elif not lp.is_file():
        motivo = "sem o arquivo de logs %s" % a.logs
    else:
        for bruta in lp.read_text(encoding="utf-8", errors="replace").splitlines():
            no, _, linha = bruta.partition("\t")
            if no not in nos or no in por_no:
                continue
            linha = COR_RE.sub("", linha)
            mv, ms = VISTA_MEMBROS_RE.search(linha), carimbo_ms(linha)
            if not mv or ms is None:
                continue
            membros = int(mv.group(1))
            t = ms * 1_000_000
            if t >= start and membros < n:
                por_no[no] = {"desde_start_s": round((t - start) / 1e9, 3), "membros": membros, "t_ns": t}
        if not por_no:
            motivo = "nenhuma vista com menos de %d membros depois do start" % n
    prim = min(por_no.items(), key=lambda kv: kv[1]["t_ns"]) if por_no else None
    print(json.dumps({"fonte": "%s (log do servidor por podman logs; carimbo UTC com ms)" % LOG_VISTA,
                      "start_ns": start, "n": n, "por_no": por_no,
                      "primeira_desde_start_s": prim[1]["desde_start_s"] if prim else None,
                      "no": prim[0] if prim else None, "motivo": motivo}, ensure_ascii=True, sort_keys=False))


def valor_regravacao(txt):
    """--regravacao off ou inteiro > 0 (o prazo em ms do --controller-regravar-logout do braco AR)."""
    if txt == "off" or (txt.isdigit() and int(txt) > 0):
        return txt
    raise argparse.ArgumentTypeError("use off ou o prazo em ms (inteiro > 0): %r" % txt)


def main(argv):
    ap = argparse.ArgumentParser(prog="campanha_s3_conferir.py")
    sub = ap.add_subparsers(dest="cmd")
    p = sub.add_parser("parametros")
    p.add_argument("--arquivo", required=True)
    p.add_argument("--t-enc-pior-s", type=int, required=True)
    p.add_argument("--sonda-replay", action="store_true")
    c = sub.add_parser("controlador")
    c.add_argument("--arquivo", required=True)
    c.add_argument("--hotrod-timeout-ms", type=int, required=True)
    c.add_argument("--exigir-politica", action="store_true")
    c.add_argument("--exigir-p2-desabilitada", action="store_true")
    c.add_argument("--exigir-acao-p1", choices=ACOES_P1)
    m = sub.add_parser("meta")
    m.add_argument("--decisoes", required=True)
    m.add_argument("--braco", required=True, choices=("A", "B"))
    m.add_argument("--param-sha256", required=True)
    m.add_argument("--exigir-p2-desabilitada", action="store_true")
    m.add_argument("--exigir-acao-p1", choices=ACOES_P1)
    m.add_argument("--regravacao", type=valor_regravacao)   # regravacao do logout: off ou o prazo em ms
    m.add_argument("--regravacao-modo", choices=("completa", "enxuta"))   # so com --regravacao <ms>
    t = sub.add_parser("trilha")
    t.add_argument("--decisoes", required=True)
    t.add_argument("--sinal-alvo", required=True)
    r = sub.add_parser("referencia")
    r.add_argument("--arquivo", required=True)
    r.add_argument("--perfil", required=True, choices=("sync", "async"))
    pa = sub.add_parser("pareamento")
    pa.add_argument("--matriz", required=True)
    ft = sub.add_parser("fusao-trilha")
    ft.add_argument("--observaveis", required=True)
    ft.add_argument("--marcadores", required=True)
    fv = sub.add_parser("fusao-vista")
    fv.add_argument("--logs", required=True)
    fv.add_argument("--marcadores", required=True)
    fv.add_argument("--log-driver")
    fv.add_argument("--nos")   # isn1,...,isnN do por_no (padrao isn1, isn2, isn3)
    ns = sub.add_parser("nos")
    ns.add_argument("--arquivo", required=True)
    vp = sub.add_parser("vista-particao")   # so registro
    vp.add_argument("--logs", required=True)
    vp.add_argument("--marcadores", required=True)
    vp.add_argument("--nos", required=True)
    try:
        a = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    cmds = {"parametros": cmd_parametros, "controlador": cmd_controlador, "meta": cmd_meta, "trilha": cmd_trilha,
            "referencia": cmd_referencia, "pareamento": cmd_pareamento, "fusao-vista": cmd_fusao_vista,
            "fusao-trilha": cmd_fusao_trilha, "nos": cmd_nos, "vista-particao": cmd_vista_particao}
    if a.cmd not in cmds:
        ap.print_usage(sys.stderr)
        return 2
    if a.cmd == "meta" and a.regravacao_modo is not None and a.regravacao in (None, "off"):
        print("Erro: --regravacao-modo so vale com --regravacao <ms>", file=sys.stderr)
        return 2
    try:
        cmds[a.cmd](a)
        return 0
    except ErroUso as e:
        print("Erro: %s" % e, file=sys.stderr)
        return 2
    except ErroArquivo as e:
        print("Erro: %s" % e, file=sys.stderr)
        return 4
    except Recusa as e:
        print("Recusa: %s" % e, file=sys.stderr)
        return 5


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
