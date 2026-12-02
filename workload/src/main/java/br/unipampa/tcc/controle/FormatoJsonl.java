package br.unipampa.tcc.controle;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;

/**
 * Formato das linhas dos dois JSONL do controlador. Contrato em
 * {@code docs/contrato-jsonl-controlador-v1.md}. Todo campo e {@code snake_case}. Instantes em ns no
 * relogio dos {@code end_ns} do CSV de eventos. Ausencia de valor e {@code null}, nunca campo omitido.
 *
 * <p>O p99 por janela nao vai ao JSONL ao vivo, so contagens.</p>
 */
public final class FormatoJsonl {

    /**
     * v1.1: {@code linhas_perdidas} na linha {@code fim}. v1.2: {@code parametros_defasagem} na {@code meta}, linha
     * {@code defasagem} por rodada do S_lag e contadores {@code defasagem_*} no {@code fim}. v1.3 (so registro,
     * aditivo): {@code rtt_ns} em cada item de {@code por_no}, {@code t_inicio_ns} e {@code duracao_ns} no fim da
     * linha {@code topologia}, linha nova {@code custo} (uma por janela, depois da {@code decisao}), e
     * {@code custo_registros} e {@code custo_erros} no {@code fim}.
     */
    public static final String ESQUEMA_OBSERVAVEIS = "observaveis-controlador/1.3";
    /** Esquema anterior de {@code observaveis} (leitores que aceitam as duas versoes). */
    public static final String ESQUEMA_OBSERVAVEIS_1_2 = "observaveis-controlador/1.2";
    /**
     * v1.1: {@code t_decisao_ns} na linha {@code decisao} e linha {@code fim} com prazos e perdas. v1.2:
     * {@code reversao} em toda linha {@code acao}, linha {@code politica}, tipos AC-2 e AC-5. v1.3: tipo AC-7, origem
     * GUARDA (sem regra e sem janela), {@code acao_p1} em {@code parametros_politica}, {@code usadas_p1} na linha
     * {@code politica} e os motivos de desfazer do AC-7. v1.4 (so registro, aditivo): {@code custo_avaliar_ns} e
     * {@code custo_resumos_ns} no fim da linha {@code decisao}, depois de {@code param_sha256}. Os campos de antes saem
     * com os mesmos bytes.
     */
    public static final String ESQUEMA_DECISOES = "decisoes-controlador/1.4";
    /** Esquema anterior de {@code decisoes} (o da avaliacao oficial; leitores que aceitam as duas versoes). */
    public static final String ESQUEMA_DECISOES_1_3 = "decisoes-controlador/1.3";
    /**
     * v1.5 (regravacao do logout, aditivo): {@code regravacao} na {@code meta} ({@code habilitada},
     * {@code retroativa_ms}, {@code periodo_ms}) e o objeto {@code regravacao} no {@code fim} (contadores por desfecho e
     * transbordo). Com {@code --controller-regravar-modo enxuta}, tambem {@code modo} = "enxuta" no fim do objeto da
     * meta e quatro contadores no fim do objeto do {@code fim} ({@code fim_particao},
     * {@code logouts_fora_do_suspeito}, {@code aberturas_janela}, {@code fechamentos_janela}). No modo completo, nada
     * muda. <b>So com {@code --controller-regravar-logout}</b>: sem a opcao a trilha continua
     * {@link #ESQUEMA_DECISOES} (1.4) byte a byte ({@link #esquemaDecisoes}).
     */
    public static final String ESQUEMA_DECISOES_1_5 = "decisoes-controlador/1.5";

    private static final ObjectMapper JSON = new ObjectMapper();

    private FormatoJsonl() { /* utilitario */ }

    /** Linha vazia com o campo {@code tipo}. */
    public static ObjectNode linha(String tipo) {
        ObjectNode o = JSON.createObjectNode();
        o.put("tipo", tipo);
        return o;
    }

    /**
     * Esquema do {@code decisoes} da execucao: {@link #ESQUEMA_DECISOES_1_5} com a regravacao do logout
     * ({@link MetaExecucao#regravacao()} nao nulo), {@link #ESQUEMA_DECISOES} (1.4) sem ela.
     */
    public static String esquemaDecisoes(MetaExecucao m) {
        return m.regravacao() == null ? ESQUEMA_DECISOES : ESQUEMA_DECISOES_1_5;
    }

    /** Primeira linha dos dois arquivos. */
    public static ObjectNode meta(String esquema, MetaExecucao m) {
        ObjectNode o = linha("meta");
        o.put("esquema", esquema);
        o.put("versao_programa", m.versaoPrograma());
        o.put("rep", m.rep());
        o.put("modo", m.modo().rotulo());
        o.put("cenario", m.cenario());
        o.put("replicacao", m.replicacao());
        o.put("nos_esperados", m.nosEsperados());
        ParametrosControlador p = m.parametros();
        o.put("param_versao", p.versao());
        o.put("param_sha256", p.sha256());
        ObjectNode par = o.putObject("parametros");
        par.put("w_ns", p.wNs());
        par.put("n_lat", p.nLat());
        par.put("n_err", p.nErr());
        par.put("theta_lat_in", p.thetaLatIn());
        par.put("theta_lat_out", p.thetaLatOut());
        par.put("theta_err_in", p.thetaErrIn());
        par.put("theta_err_out", p.thetaErrOut());
        par.put("k", p.k());
        par.put("m", p.m());
        par.put("cooldown_ns", p.cooldownNs());
        par.put("estavel_ns", p.estavelNs());
        par.put("hold_viol_ns", p.holdViolNs());
        o.put("referencia_arquivo", m.referenciaArquivo());
        o.put("referencia_sha256", m.referenciaSha256());
        o.put("tolerancia_ns", m.toleranciaNs());
        o.put("tick_ns", m.tickNs());
        o.put("origem_ns", m.origemNs());
        o.put("atuador", m.atuador());
        o.put("politica", m.politica());
        o.put("sonda_topologia", m.sondaTopologia());
        o.put("sonda_defasagem", m.sondaDefasagem());
        if (ESQUEMA_DECISOES.equals(esquema) || ESQUEMA_DECISOES_1_5.equals(esquema)) {
            // decisoes 1.2: parametros da politica de acao, null sem o bloco "politica"
            ParametrosPolitica pp = p.politica();
            if (pp == null) {
                o.putNull("parametros_politica");
            } else {
                ObjectNode q = o.putObject("parametros_politica");
                q.put("k_lag", pp.kLag());
                q.put("teto_lag_ms", pp.tetoLagMs());
                q.put("t_reb_ns", pp.tRebNs());
                q.put("cota_ac5", pp.cotaAc5());
                q.put("p2_habilitada", pp.p2Habilitada()); // aditivo na 1.2
                q.put("acao_p1", pp.acaoP1().rotulo()); // 1.3: AC-7 ou AC-5 (comparacao)
                ObjectNode org = q.putObject("origem");
                pp.origem().forEach(org::put);
            }
        }
        if (ESQUEMA_DECISOES_1_5.equals(esquema)) {
            // decisoes 1.5 (regravacao do logout): depois de parametros_politica; null so se a meta nao a tiver
            MetaExecucao.Regravacao r = m.regravacao();
            if (r == null) {
                o.putNull("regravacao");
            } else {
                ObjectNode g = o.putObject("regravacao")
                        .put("habilitada", r.habilitada())
                        .put("retroativa_ms", r.retroativaMs())
                        .put("periodo_ms", r.periodoMs());
                if (r.modo() != null) {
                    g.put("modo", r.modo()); // aditivo: so no modo enxuto (o completo nao muda)
                }
            }
        }
        if (ESQUEMA_OBSERVAVEIS.equals(esquema)) {
            // observaveis 1.2: parametros do S_lag, null sem o bloco "defasagem". O prazo de leitura (o "nao
            // viu") e o --hotrod-timeout-ms e vai em teto_ms de cada linha defasagem
            ParametrosDefasagem pd = p.defasagem();
            if (pd == null) {
                o.putNull("parametros_defasagem");
            } else {
                ObjectNode q = o.putObject("parametros_defasagem");
                q.put("lag_in_ms", pd.lagInMs());
                q.put("lag_out_ms", pd.lagOutMs());
                q.put("passo_leitura_ms", pd.passoLeituraMs());
                q.put("periodo_ns", p.wNs());
                ObjectNode org = q.putObject("origem");
                pd.origem().forEach(org::put);
            }
        }
        return o;
    }

    /**
     * Uma rodada da sonda de defasagem (observaveis 1.2), com os pares, as escritas e o custo.
     * {@code lag_por_no} e o menor lag dos pares de cada no. {@code lag_max_ms} e {@code no_suspeito} saem dele.
     */
    public static ObjectNode defasagem(RodadaDefasagem r) {
        ObjectNode o = linha("defasagem");
        o.put("rodada", r.rodada());
        o.put("t_inicio_ns", r.tInicioNs());
        o.put("t_ns", r.tNs());
        o.put("teto_ms", r.tetoMs());
        o.put("lag_max_ms", r.lagMaxMs());
        o.put("no_suspeito", r.noSuspeito());
        o.put("lag_max_par_ms", r.lagMaxParMs());
        ArrayNode porNo = o.putArray("lag_por_no");
        r.lagPorNo().forEach((no, lag) -> porNo.addObject().put("no", no).put("lag_ms", lag));
        ArrayNode pares = o.putArray("pares");
        for (RodadaDefasagem.Par p : r.pares()) {
            pares.addObject()
                    .put("escritor", p.escritor())
                    .put("leitor", p.leitor())
                    .put("visto", p.visto())
                    .put("lag_ms", p.lagMs())
                    .put("leituras", p.leituras())
                    .put("erros_leitura", p.errosLeitura());
        }
        ArrayNode es = o.putArray("escritas");
        for (RodadaDefasagem.Escrita e : r.escritas()) {
            es.addObject()
                    .put("no", e.no())
                    .put("ok", e.ok())
                    .put("duracao_ms", e.duracaoMs())
                    .put("erro", e.erro());
        }
        ObjectNode c = o.putObject("custo");
        c.put("escritas", r.escritas().size());
        c.put("leituras", r.leituras());
        c.put("erros_escrita", r.errosEscrita());
        c.put("erros_leitura", r.errosLeitura());
        return o;
    }

    /** Uma janela fechada, com S_top e S_lag (observaveis). */
    public static ObjectNode janela(JanelaObservada obs, EstadoTopologia top, EstadoDefasagem lag) {
        Janela j = obs.janela();
        ObjectNode o = linha("janela");
        o.put("t_ini_ns", j.inicioNs());
        o.put("t_fim_ns", j.fimNs());
        o.put("total", j.total());
        o.put("erros", j.erros());
        o.put("unavailable", j.indisponiveis());
        o.put("n_lat", j.elegiveisLat());
        o.put("exced", j.excedencias());
        o.put("atrasados", obs.atrasados());
        ObjectNode v = o.putObject("viol");
        v.put("seguranca", j.violacoesSeguranca());
        v.put("seguranca_promovidas", obs.violacoesSegurancaPromovidas());
        v.put("i2_esperada", j.violacoesI2Esperadas());
        v.put("i2_fora_do_gatilho", obs.violacoesI2ForaDoGatilho());
        v.put("fora_do_gatilho", obs.violacoesForaDoGatilho());
        v.put("atrasadas_fora_do_gatilho", obs.violacoesAtrasadas());
        ObjectNode t = o.putObject("top");
        t.put("disponivel", top.disponivel());
        t.put("amostras", top.amostras());
        t.put("anomalas", top.anomalas());
        t.put("nos_min", top.nosMinimo());
        ObjectNode l = o.putObject("lag");
        l.put("nivel", lag.nivel().name());
        l.put("no_suspeito", lag.noSuspeito());
        l.put("lag_max_ms", lag.lagMaxMs());
        l.put("amostras", lag.amostras());
        return o;
    }

    /** Tick que fechou ao menos uma janela (reinjecao no replay). */
    public static ObjectNode tick(long seqRegistro, long agoraNs, int janelasFechadas) {
        ObjectNode o = linha("tick");
        o.put("seq", seqRegistro);
        o.put("agora_ns", agoraNs);
        o.put("janelas", janelasFechadas);
        return o;
    }

    /**
     * Uma rodada da sonda de topologia (mesmos campos de {@code SondaTopologiaCli}). Observaveis 1.3 (so registro):
     * {@code rtt_ns} no fim de cada item de {@code por_no} (ida e volta da consulta, {@code null} em timeout,
     * cancelamento ou sem a medida) e {@code t_inicio_ns} e {@code duracao_ns} no fim da linha ({@code null} sem a
     * medida). {@code t_inicio_ns = t_ns - duracao_ns}.
     */
    public static ObjectNode topologia(AmostraTopologia a) {
        ObjectNode o = linha("topologia");
        o.put("t_ns", a.tNs());
        o.put("anomala", a.anomala());
        o.put("nos_min", a.nosMinimo());
        ArrayNode porNo = o.putArray("por_no");
        for (int i = 0; i < a.porNo().size(); i++) {
            ResultadoNo r = a.porNo().get(i);
            porNo.addObject()
                    .put("no", r.no())
                    .put("respondeu", r.respondeu())
                    .put("numero_de_nos", r.numeroDeNos())
                    .put("motivo", r.motivo())
                    .put("anomalo", r.anomalo())
                    .put("rtt_ns", a.rttNs(i));
        }
        o.put("t_inicio_ns", a.tInicioNs());
        o.put("duracao_ns", a.duracaoNs());
        return o;
    }

    /**
     * Observaveis 1.3: custo do controlador, uma linha por janela, depois da linha {@code decisao} (so registro).
     * Contadores acumulados. {@code null} indica medida indisponivel ou peca ausente.
     *
     * @param tFimJanelaNs fim da janela cuja decisao acabou de sair (liga a linha a {@code decisao})
     * @param tNs          instante da amostra, no relogio dos {@code end_ns}
     */
    public static ObjectNode custo(long tFimJanelaNs, long tNs, AmostraCusto c) {
        ObjectNode o = linha("custo");
        o.put("t_fim_janela_ns", tFimJanelaNs);
        o.put("t_ns", tNs);
        o.put("threads_controle", c.threadsControle());
        o.put("cpu_ns_controle", c.cpuNsControle());
        o.put("alocado_bytes_controle", c.alocadoBytesControle());
        o.put("threads_http", c.threadsHttp());
        o.put("cpu_ns_http", c.cpuNsHttp());
        o.put("cpu_ns_processo", c.cpuNsProcesso());
        o.put("gc_coletas", c.gcColetas());
        o.put("gc_tempo_ms", c.gcTempoMs());
        o.put("heap_usado_bytes", c.heapUsadoBytes());
        o.put("rest_saude_pedidos", c.restSaudePedidos());
        o.put("rest_atuador_pedidos", c.restAtuadorPedidos());
        o.put("rest_guarda_pedidos", c.restGuardaPedidos());
        o.put("rest_envios_http", c.restEnviosHttp());
        o.put("hotrod_sonda_escritas", c.hotrodSondaEscritas());
        o.put("hotrod_sonda_leituras", c.hotrodSondaLeituras());
        o.put("custo_amostra_ns", c.custoAmostraNs());
        return o;
    }

    /**
     * Uma decisao do nucleo (uma por janela).
     *
     * @param tDecisaoNs instante em que o laco processou a janela (v1.1): {@code t_decisao_ns -
     *                   t_fim_ns} mede o atraso do fechamento, esperado em {@code [L, L + tick]}
     */
    public static ObjectNode decisao(Decisao d, ModoAtuacao modo, long tDecisaoNs) {
        ObjectNode o = linha("decisao");
        o.put("t_fim_ns", d.fimNs());
        o.put("t_decisao_ns", tDecisaoNs);
        o.put("modo", modo.rotulo());
        o.put("perfil", d.perfil().name());
        o.put("transicao", d.transicao());
        o.put("regra", d.regra().name());
        ArrayNode mot = o.putArray("motivos");
        d.motivos().forEach(m -> mot.add(m.name()));
        o.put("severidade", d.severidade().name());
        Decisao.Sinais s = d.sinais();
        ObjectNode n = o.putObject("sinais");
        n.put("taxa_latencia", s.taxaLatencia());
        n.put("taxa_erro", s.taxaErro());
        n.put("fracao_indisponivel", s.fracaoIndisponivel());
        n.put("latencia_alta", s.latenciaAlta());
        n.put("erro_alto", s.erroAlto());
        n.put("topologia_anomala", s.topologiaAnomala());
        n.put("topologia_disponivel", s.topologiaDisponivel());
        n.put("topologia_amostras", s.topologiaAmostras());
        n.put("topologia_anomalas", s.topologiaAnomalas());
        n.put("nos_minimo", s.nosMinimo());
        n.put("violacoes_seguranca", s.violacoesSeguranca());
        n.put("violacoes_i2_esperadas", s.violacoesI2Esperadas());
        n.put("persistencia_latencia", s.persistenciaLatencia());
        n.put("persistencia_erro", s.persistenciaErro());
        n.put("janelas_calmas", s.janelasCalmas());
        n.put("cooldown_expirado", s.cooldownExpirado());
        n.put("defasagem", s.defasagem().nivel().name());
        n.put("defasagem_alta", s.defasagemAlta());
        n.put("persistencia_defasagem", s.persistenciaDefasagem());
        n.put("no_suspeito", s.defasagem().noSuspeito());
        n.put("lag_max_ms", s.defasagem().lagMaxMs());
        n.put("defasagem_amostras", s.defasagem().amostras());
        o.put("param_sha256", d.parametros().sha256());
        return o;
    }

    /**
     * Decisoes 1.4 (so registro): a linha {@link #decisao(Decisao, ModoAtuacao, long)} com dois campos no fim, depois
     * de {@code param_sha256}. Os campos de antes saem com os mesmos bytes, o que o
     * {@code ReproducaoOfflineDecisoesTest} testa com os registros da avaliacao oficial.
     *
     * @param custoAvaliarNs ns gastos em {@link Controlador#avaliar} ({@link System#nanoTime()} em volta da chamada)
     * @param custoResumosNs ns gastos nos resumos das sondas da janela (S_top e S_lag), antes do {@code avaliar}
     */
    public static ObjectNode decisao(Decisao d, ModoAtuacao modo, long tDecisaoNs, long custoAvaliarNs,
                                     long custoResumosNs) {
        ObjectNode o = decisao(d, modo, tDecisaoNs);
        o.put("custo_avaliar_ns", custoAvaliarNs);
        o.put("custo_resumos_ns", custoResumosNs);
        return o;
    }

    /** Um pedido de aplicacao ou reversao (executado ou nao). */
    public static ObjectNode acao(RegistroAcao r) {
        ObjectNode o = linha("acao");
        o.put("operacao", r.operacao().name());
        o.put("executada", r.executada());
        o.put("modo", r.modo().rotulo());
        o.put("atuador", r.atuador());
        ObjectNode a = o.putObject("acao");
        a.put("tipo", r.acao().tipo().rotulo());
        ArrayNode c = a.putArray("caches");
        r.acao().caches().forEach(c::add);
        a.put("alvo", r.acao().alvo());
        a.put("valor", r.acao().valor());
        o.put("origem", r.origem().name());
        o.put("regra", r.regra() == null ? null : r.regra().name());
        o.put("t_fim_janela_ns", r.fimJanelaNs());
        o.put("t_pedido_ns", r.pedidoNs());
        o.put("t_inicio_ns", r.inicioNs());
        o.put("duracao_ns", r.duracaoNs());
        o.put("resultado", r.resultado());
        o.put("codigo_http", r.codigoHttp());
        o.put("lido", r.lidoDeVolta());
        o.put("erro", r.erro());
        // decisoes 1.2: orquestrador na acao fora da pilha (parada do no); null na reversivel (pilha)
        o.put("reversao", r.acao().tipo().reversivel() ? null : REVERSAO_ORQUESTRADOR);
        return o;
    }

    /** Valor de {@code reversao} na linha {@code acao} de uma acao nao reversivel. */
    public static final String REVERSAO_ORQUESTRADOR = "orquestrador";

    /**
     * Politica de reacao escolhida numa janela ({@code P0}, {@code P1}, {@code P2}) e o
     * motivo, quando a politica de acao registra a escolha ({@link PlanoDeAcao#politica()} nao nulo).
     */
    public static ObjectNode politica(Decisao d, PlanoDeAcao p, ModoAtuacao modo, long tNs) {
        ObjectNode o = linha("politica");
        o.put("t_fim_janela_ns", d.fimNs());
        o.put("t_decisao_ns", tNs);
        o.put("modo", modo.rotulo());
        o.put("perfil", d.perfil().name());
        o.put("regra", d.regra().name());
        o.put("politica", p.politica());
        o.put("motivo", p.motivo());
        o.put("no", p.no()); // aditivo na 1.2: no da escolha, ou null
        ArrayNode rev = o.putArray("reverter");
        p.reverter().forEach(x -> rev.add(x.tipo().rotulo()));
        ArrayNode apl = o.putArray("aplicar");
        p.aplicar().forEach(x -> apl.add(x.tipo().rotulo()));
        // 1.3: acoes de P1 ja pedidas depois desta janela (a cota fica em parametros_politica)
        o.put("usadas_p1", p.usadasP1());
        return o;
    }
}
