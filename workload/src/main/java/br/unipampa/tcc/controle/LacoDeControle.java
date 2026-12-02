package br.unipampa.tcc.controle;

import com.fasterxml.jackson.databind.node.ObjectNode;

import java.util.List;
import java.util.Objects;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Consumer;

/**
 * Laco de controle do <i>cluster</i>, numa thread do processo da carga.
 *
 * <p>A cada <b>tick</b> ({@link #tick()}, de uma thread propria a cada {@code periodoNs}, ou chamado
 * direto nos testes): drena as violacoes pendentes para o {@link AgregadorDeJanela}, avanca o relogio do
 * agregador ate o agora da {@link FonteDeTempo} (janelas fecham mesmo sem eventos) e processa, em
 * ordem, toda janela fechada, inclusive as que os eventos das threads de carga
 * fecharam. Para cada janela: le S_top e S_lag ate o fim dela, chama
 * {@link Controlador#avaliar(Janela, EstadoTopologia, EstadoDefasagem)} (o tempo do nucleo e sempre o fim
 * da janela), grava a linha {@code janela} em {@code observaveis} e a linha {@code decisao} em
 * {@code decisoes}, e entrega a decisao ao {@link ExecutorDeAcoes}: na saida para NORMAL (R4), desfaz
 * tudo; nas demais janelas, aplica o {@link PlanoDeAcao} da {@link PoliticaDeAcao}.</p>
 *
 * <p><b>Origem.</b> Eventos e violacoes com instante anterior a origem do agregador (o inicio da
 * medicao; antes dele esta o <i>warm-up</i>) sao descartados e contados. Com isso uma violacao do
 * <i>warm-up</i> nao vira promovida da janela 0.</p>
 *
 * <p><b>Concorrencia.</b> {@link #registrarEvento} vem das threads de carga: so registra no agregador e
 * enfileira as janelas que fechou, sob uma trava que preserva a ordem; nunca avalia nem grava. Tudo o
 * mais roda numa thread por vez ({@code tick} e {@code encerrar} sao serializados).</p>
 */
public final class LacoDeControle implements AutoCloseable {

    public static final String NOME_THREAD = "controlador-laco";

    /**
     * Regravacao do logout (decisoes 1.5): ouvinte de cada decisao processada, chamado pela thread do laco
     * depois de entregar as acoes da janela ao executor e antes da linha {@code custo}. Recebe o instante do
     * processamento ({@link FonteDeTempo#agoraNs()}). Deve ser rapido, sem E/S e sem bloquear (so guarda o perfil e o
     * suspeito e enfileira); nunca decide nada do laco. Uma excecao dele e engolida.
     */
    @FunctionalInterface
    public interface OuvinteDeDecisao {
        void decidida(Decisao decisao, long agoraNs);
    }

    /**
     * Pecas do laco.
     *
     * @param meta        primeira linha dos dois JSONL
     * @param observaveis {@code observaveis-rep-NNN.jsonl}
     * @param decisoes    {@code decisoes-rep-NNN.jsonl} (tambem recebe as linhas de acao do executor)
     * @param custo       fonte da linha {@code custo} de cada janela (observaveis 1.3), ou {@code null} sem ela. So
     *                    registro, nunca decide
     * @param ouvinte     ouvinte de cada decisao (regravacao do logout), ou {@code null} sem ele. Sem ouvinte, o
     *                    laco nao le relogio a mais nem muda nenhuma linha
     */
    public record Componentes(MetaExecucao meta, AgregadorDeJanela agregador, Controlador controlador,
                              FonteDeTopologia topologia, FonteDeDefasagem defasagem, FonteDeViolacoes violacoes,
                              PoliticaDeAcao politica, ExecutorDeAcoes executor, FonteDeTempo tempo,
                              TrilhaJsonl observaveis, TrilhaJsonl decisoes, FonteDeCusto custo,
                              OuvinteDeDecisao ouvinte) {

        /** Pecas sem a linha {@code custo}. */
        public Componentes(MetaExecucao meta, AgregadorDeJanela agregador, Controlador controlador,
                           FonteDeTopologia topologia, FonteDeDefasagem defasagem, FonteDeViolacoes violacoes,
                           PoliticaDeAcao politica, ExecutorDeAcoes executor, FonteDeTempo tempo,
                           TrilhaJsonl observaveis, TrilhaJsonl decisoes) {
            this(meta, agregador, controlador, topologia, defasagem, violacoes, politica, executor, tempo, observaveis,
                    decisoes, null, null);
        }

        /** Pecas sem ouvinte de decisao. */
        public Componentes(MetaExecucao meta, AgregadorDeJanela agregador, Controlador controlador,
                           FonteDeTopologia topologia, FonteDeDefasagem defasagem, FonteDeViolacoes violacoes,
                           PoliticaDeAcao politica, ExecutorDeAcoes executor, FonteDeTempo tempo,
                           TrilhaJsonl observaveis, TrilhaJsonl decisoes, FonteDeCusto custo) {
            this(meta, agregador, controlador, topologia, defasagem, violacoes, politica, executor, tempo, observaveis,
                    decisoes, custo, null);
        }

        public Componentes {
            Objects.requireNonNull(meta, "meta");
            Objects.requireNonNull(agregador, "agregador");
            Objects.requireNonNull(controlador, "controlador");
            Objects.requireNonNull(topologia, "topologia");
            Objects.requireNonNull(defasagem, "defasagem");
            Objects.requireNonNull(violacoes, "violacoes");
            Objects.requireNonNull(politica, "politica");
            Objects.requireNonNull(executor, "executor");
            Objects.requireNonNull(tempo, "tempo");
            Objects.requireNonNull(observaveis, "observaveis");
            Objects.requireNonNull(decisoes, "decisoes");
            if (executor.modo() != meta.modo()) {
                throw new IllegalArgumentException("modo do executor (" + executor.modo() + ") difere do meta ("
                        + meta.modo() + ")");
            }
        }
    }

    /** Contadores do encerramento (tambem nas linhas {@code fim}). */
    public record Resumo(long janelas, long transicoes, long ticks, long errosTick, long errosPolitica,
                         long eventosAntesDaOrigem, long violacoesAntesDaOrigem, long eventosAposEncerramento,
                         long atrasadosTotal, long violacoesAtrasadasTotal, long promovidasTotal,
                         long descartadosNoEncerramento, long violacoesDescartadasNoEncerramento,
                         boolean executorNoPrazo, ExecutorDeAcoes.Contadores acoes) {
    }

    private final Componentes c;
    private final ModoAtuacao modo;
    private final long origemNs;

    private final Object travaAgregador = new Object();
    private final ConcurrentLinkedQueue<JanelaObservada> fechadas = new ConcurrentLinkedQueue<>();
    private final Object travaTick = new Object();
    private final Object travaEncerramento = new Object();

    private final AtomicLong eventosAntes = new AtomicLong();
    private final AtomicLong eventosApos = new AtomicLong();
    private final AtomicLong ticks = new AtomicLong();
    private final AtomicLong errosTick = new AtomicLong();
    private long violacoesAntes;
    private long errosPolitica;
    private long janelas;
    private long transicoes;
    /** Linhas custo gravadas e amostras que lancaram (observaveis 1.3, so registro). */
    private long custoRegistros;
    private long custoErros;
    private volatile Decisao ultima;

    private volatile boolean parar;
    private Thread thread;
    private boolean encerrado;
    private Resumo resumo;

    /** Grava a linha de metadados nos dois JSONL e inicia o executor de acoes. */
    public LacoDeControle(Componentes componentes) {
        this.c = Objects.requireNonNull(componentes, "componentes");
        this.modo = c.meta().modo();
        this.origemNs = c.agregador().origemNs();
        c.observaveis().escrever(FormatoJsonl.meta(FormatoJsonl.ESQUEMA_OBSERVAVEIS, c.meta()));
        // decisoes 1.5 so com a regravacao do logout (MetaExecucao.regravacao); sem ela, 1.4
        c.decisoes().escrever(FormatoJsonl.meta(FormatoJsonl.esquemaDecisoes(c.meta()), c.meta()));
        c.executor().iniciar();
    }

    /** Evento de operacao, chamado pelas threads de carga. Nunca lanca por causa do controlador. */
    public void registrarEvento(EventoOperacao e) {
        if (e.fimNs() < origemNs) {
            eventosAntes.incrementAndGet();
            return;
        }
        synchronized (travaAgregador) {
            try {
                fechadas.addAll(c.agregador().registrar(e));
            } catch (IllegalStateException fechado) {
                eventosApos.incrementAndGet();
            }
        }
    }

    /** Um tick: violacoes pendentes, relogio do agregador, janelas fechadas. Sem efeito depois de encerrar. */
    public void tick() {
        synchronized (travaTick) {
            if (encerrado) {
                return;
            }
            ticks.incrementAndGet();
            drenarViolacoes();
            long agora = c.tempo().agoraNs();
            long seq;
            List<JanelaObservada> l;
            synchronized (travaAgregador) {
                seq = c.agregador().seqRegistro();
                l = c.agregador().avancarRelogio(agora);
                fechadas.addAll(l);
            }
            if (!l.isEmpty()) {
                c.observaveis().escrever(FormatoJsonl.tick(seq, agora, l.size()));
            }
            processarFechadas();
        }
    }

    /** Inicia a thread daemon {@value #NOME_THREAD}, que chama {@link #tick()} a taxa fixa. */
    public void iniciar(long periodoNs) {
        if (periodoNs <= 0) {
            throw new IllegalArgumentException("periodo do tick deve ser > 0: " + periodoNs);
        }
        synchronized (travaEncerramento) {
            if (thread != null || encerrado) {
                throw new IllegalStateException("laco ja iniciado ou encerrado");
            }
            Thread t = new Thread(() -> laco(periodoNs), NOME_THREAD);
            t.setDaemon(true);
            thread = t;
            t.start();
        }
    }

    private void laco(long periodoNs) {
        long proximo = System.nanoTime() + periodoNs;
        while (!parar) {
            long espera = proximo - System.nanoTime();
            if (espera > 0) {
                try {
                    TimeUnit.NANOSECONDS.sleep(espera);
                } catch (InterruptedException e) {
                    return;
                }
                continue;
            }
            try {
                tick();
            } catch (RuntimeException e) {
                errosTick.incrementAndGet(); // o laco nunca morre por um tick
            }
            proximo += periodoNs;
            long agora = System.nanoTime();
            while (proximo <= agora) {
                proximo += periodoNs;
            }
        }
    }

    /** {@link #encerrar(Consumer)} sem campos extras. */
    public Resumo encerrar() {
        return encerrar(o -> { });
    }

    /**
     * Fim da carga: para a thread, processa as violacoes pendentes e as janelas completas
     * ({@link AgregadorDeJanela#encerrar()}), encerra o executor (desfaz tudo), grava as linhas {@code fim}
     * e fecha os arquivos. Idempotente. O {@code fim} vai por {@link TrilhaJsonl#escreverFim} (nunca se
     * perde por fila cheia, nenhuma linha passa dele) e o fechamento espera a gravadora de cada arquivo por no
     * maximo o que sobra do {@code T_enc} usado pelo executor, contado do inicio do encerramento dele
     * ({@link TrilhaJsonl#fechar(long)}; com o executor fora do prazo, sobra o minimo do {@code join}, 1 ms);
     * estourado, as linhas nao gravadas vao a {@link #linhasPerdidas()}.
     *
     * @param extrasObservaveis acrescenta campos a linha {@code fim} de {@code observaveis} (ex.: custo da sonda)
     */
    public Resumo encerrar(Consumer<ObjectNode> extrasObservaveis) {
        return encerrar(extrasObservaveis, o -> { });
    }

    /**
     * Como {@link #encerrar(Consumer)}, com campos acrescentados tambem a linha {@code fim} de {@code decisoes}, depois
     * de {@code prazo_encerramento_ns} e antes de {@code linhas_perdidas} (regravacao do logout, decisoes 1.5).
     *
     * @param extrasDecisoes acrescenta campos a linha {@code fim} de {@code decisoes}
     */
    public Resumo encerrar(Consumer<ObjectNode> extrasObservaveis, Consumer<ObjectNode> extrasDecisoes) {
        synchronized (travaEncerramento) {
            if (resumo != null) {
                return resumo;
            }
            parar = true;
            Thread t = thread;
            if (t != null) {
                t.interrupt();
                try {
                    // o join nao decide nada; logo abaixo o encerramento toma travaTick e espera
                    // o tick em curso de qualquer forma. Os 5 s so evitam esperar para sempre um tick preso.
                    t.join(TimeUnit.SECONDS.toMillis(5));
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                }
            }
            synchronized (travaTick) {
                drenarViolacoes();
                synchronized (travaAgregador) {
                    fechadas.addAll(c.agregador().encerrar());
                }
                processarFechadas();
                encerrado = true;
            }
            // o encerramento inteiro cabe no T_enc usado pelo executor; as gravadoras esperam so o que sobra dele
            // depois do executor (como o gancho da JVM)
            long inicioEncNs = System.nanoTime();
            boolean noPrazo = c.executor().encerrar();
            Long tEnc = c.executor().prazoEncerramentoUsadoNs();
            long limite = inicioEncNs + (tEnc == null ? c.executor().prazoChamadaNs() : tEnc);
            AgregadorDeJanela a = c.agregador();
            Resumo r;
            synchronized (travaTick) {
                r = new Resumo(janelas, transicoes, ticks.get(), errosTick.get(), errosPolitica, eventosAntes.get(),
                        violacoesAntes, eventosApos.get(), a.atrasadosTotal(), a.violacoesAtrasadasTotal(),
                        a.violacoesSegurancaPromovidasTotal(), a.descartadosNoEncerramento(),
                        a.violacoesDescartadasNoEncerramento(), noPrazo, c.executor().contadores());
            }
            ObjectNode fo = FormatoJsonl.linha("fim");
            fo.put("janelas", r.janelas());
            fo.put("ticks", r.ticks());
            fo.put("erros_tick", r.errosTick());
            fo.put("eventos_antes_da_origem", r.eventosAntesDaOrigem());
            fo.put("violacoes_antes_da_origem", r.violacoesAntesDaOrigem());
            fo.put("eventos_apos_encerramento", r.eventosAposEncerramento());
            fo.put("atrasados_total", r.atrasadosTotal());
            fo.put("violacoes_atrasadas_total", r.violacoesAtrasadasTotal());
            fo.put("promovidas_total", r.promovidasTotal());
            fo.put("descartados_no_encerramento", r.descartadosNoEncerramento());
            fo.put("violacoes_descartadas_no_encerramento", r.violacoesDescartadasNoEncerramento());
            // observaveis 1.3: linhas custo gravadas e amostras que falharam; null sem a fonte de custo
            synchronized (travaTick) {
                fo.put("custo_registros", c.custo() == null ? null : custoRegistros);
                fo.put("custo_erros", c.custo() == null ? null : custoErros);
            }
            extrasObservaveis.accept(fo);
            // linhas_perdidas e preenchido pela gravadora na hora de gravar o fim (ultimo campo)
            c.observaveis().escreverFim(fo, "linhas_perdidas");
            ExecutorDeAcoes.Contadores k = r.acoes();
            ObjectNode fd = FormatoJsonl.linha("fim");
            fd.put("decisoes", r.janelas());
            fd.put("transicoes", r.transicoes());
            fd.put("perfil_final", ultima == null ? null : ultima.perfil().name());
            fd.put("erros_politica", r.errosPolitica());
            fd.put("acoes_pedidas", k.pedidas());
            fd.put("acoes_ignoradas", k.ignoradas());
            fd.put("acoes_executadas", k.executadas());
            fd.put("acoes_falhas", k.falhas());
            fd.put("reversoes", k.reversoes());
            fd.put("reversoes_falhas", k.reversoesFalhas());
            fd.put("acoes_descartadas", k.descartadas());
            fd.put("acoes_ja_ativas", k.jaAtivas());
            fd.put("executor_no_prazo", r.executorNoPrazo());
            fd.put("prazo_chamada_ns", c.executor().prazoChamadaNs());
            fd.put("prazo_encerramento_ns", c.executor().prazoEncerramentoUsadoNs());
            extrasDecisoes.accept(fd);
            c.decisoes().escreverFim(fd, "linhas_perdidas");
            // as duas gravadoras correm juntas: o mesmo limite para as duas; o que nao foi gravado no limite vai a
            // linhasPerdidas() (linha Controlador: do stdout), porque o fim pode nao ter saido
            c.observaveis().fechar(limite - System.nanoTime());
            c.decisoes().fechar(limite - System.nanoTime());
            resumo = r;
            return r;
        }
    }

    @Override
    public void close() {
        encerrar();
    }

    private void drenarViolacoes() {
        for (ViolacaoObservada v : c.violacoes().drenar()) {
            if (v.fimNs() < origemNs) {
                violacoesAntes++;
                continue;
            }
            synchronized (travaAgregador) {
                fechadas.addAll(c.agregador().registrarViolacao(v.classe(), v.fimNs()));
            }
        }
    }

    private void processarFechadas() {
        JanelaObservada o;
        while ((o = fechadas.poll()) != null) {
            processar(o);
        }
    }

    private void processar(JanelaObservada o) {
        Janela j = o.janela();
        // decisoes 1.4 (so registro): System.nanoTime em volta dos resumos e do avaliar; nada disso decide
        long r0 = System.nanoTime();
        EstadoTopologia top = c.topologia().resumirComNosAte(j.fimNs());
        EstadoDefasagem lag = c.defasagem().resumirAte(j.fimNs());
        long a0 = System.nanoTime();
        Decisao d = c.controlador().avaliar(j, top, lag);
        long a1 = System.nanoTime();
        janelas++;
        if (d.transicao()) {
            transicoes++;
        }
        ultima = d;
        c.observaveis().escrever(FormatoJsonl.janela(o, top, lag));
        c.decisoes().escrever(FormatoJsonl.decisao(d, modo, c.tempo().agoraNs(), a1 - a0, a0 - r0));
        // a amostra de custo vem depois de planejar e entregar as acoes ao executor, para nao atrasar a acao
        try {
            agir(d, top, lag);
        } finally {
            avisarOuvinte(d);
            registrarCusto(j.fimNs());
        }
    }

    /**
     * Regravacao do logout: entrega a decisao ao ouvinte, se houver. Sem ouvinte, nada (nem leitura de
     * relogio). Uma excecao do ouvinte e engolida: o laco, a politica e o executor seguem como sem ele.
     */
    private void avisarOuvinte(Decisao d) {
        OuvinteDeDecisao o = c.ouvinte();
        if (o == null) {
            return;
        }
        try {
            o.decidida(d, c.tempo().agoraNs());
        } catch (RuntimeException e) {
            // o ouvinte nunca derruba o laco
        }
    }

    private void agir(Decisao d, EstadoTopologia top, EstadoDefasagem lag) {
        if (d.transicao() && d.regra() == Decisao.Regra.R4) {
            c.executor().reverterTudo(RegistroAcao.Origem.R4, d.regra(), d.fimNs());
            return;
        }
        PlanoDeAcao plano;
        try {
            plano = c.politica().planejar(d, top, lag, c.executor().ativas());
        } catch (RuntimeException e) {
            errosPolitica++;
            return;
        }
        if (plano.politica() != null) {
            c.decisoes().escrever(FormatoJsonl.politica(d, plano, modo, c.tempo().agoraNs()));
        }
        for (AcaoCluster a : plano.reverter()) {
            c.executor().reverter(a, RegistroAcao.Origem.POLITICA, d.regra(), d.fimNs());
        }
        for (AcaoCluster a : plano.aplicar()) {
            c.executor().aplicar(a, d.regra(), d.fimNs());
        }
    }

    /**
     * Linha {@code custo} (observaveis 1.3) da janela que acabou de ser decidida, depois da linha
     * {@code decisao} (o {@code t_decisao_ns} nao inclui a amostra). Sem fonte de custo, nada (nem leitura de relogio).
     * Uma amostra que lanca e so contada: o laco, a politica e o executor seguem como sem ela.
     */
    private void registrarCusto(long fimJanelaNs) {
        FonteDeCusto f = c.custo();
        if (f == null) {
            return;
        }
        try {
            AmostraCusto a = f.amostrar();
            c.observaveis().escrever(FormatoJsonl.custo(fimJanelaNs, c.tempo().agoraNs(), a));
            custoRegistros++;
        } catch (RuntimeException e) {
            custoErros++;
        }
    }

    /** Ultima decisao processada, ou {@code null}. */
    public Decisao ultimaDecisao() {
        return ultima;
    }

    /** Decisoes processadas ate agora. */
    public long decisoes() {
        synchronized (travaTick) {
            return janelas;
        }
    }

    /** Ticks executados. */
    public long ticks() {
        return ticks.get();
    }

    /**
     * Linhas dos dois JSONL que nao chegaram ao arquivo ate agora. Inclui as que chegam depois
     * da linha {@code fim} (executor fora do prazo), que por isso nao podem estar nela.
     */
    public long linhasPerdidas() {
        return c.observaveis().linhasPerdidas() + c.decisoes().linhasPerdidas();
    }
}
