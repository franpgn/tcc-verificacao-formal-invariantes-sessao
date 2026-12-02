package br.unipampa.tcc.session;

import br.unipampa.tcc.controle.AcaoCluster;
import br.unipampa.tcc.controle.AgregadorDeJanela;
import br.unipampa.tcc.controle.AmostraCusto;
import br.unipampa.tcc.controle.ArquivoReferencia;
import br.unipampa.tcc.controle.AtuadorCluster;
import br.unipampa.tcc.controle.AtuadorNulo;
import br.unipampa.tcc.controle.AtuadorPorTipo;
import br.unipampa.tcc.controle.CanalCanario;
import br.unipampa.tcc.controle.ClasseViolacao;
import br.unipampa.tcc.controle.Controlador;
import br.unipampa.tcc.controle.Decisao;
import br.unipampa.tcc.controle.EstadoDefasagem;
import br.unipampa.tcc.controle.EventoOperacao;
import br.unipampa.tcc.controle.ExecutorDeAcoes;
import br.unipampa.tcc.controle.FonteDeCusto;
import br.unipampa.tcc.controle.FonteDeDefasagem;
import br.unipampa.tcc.controle.FonteDeSaude;
import br.unipampa.tcc.controle.FonteDeTempo;
import br.unipampa.tcc.controle.FonteDeTopologia;
import br.unipampa.tcc.controle.FonteDeViolacoes;
import br.unipampa.tcc.controle.FormatoJsonl;
import br.unipampa.tcc.controle.LacoDeControle;
import br.unipampa.tcc.controle.MedidorDeCustoJvm;
import br.unipampa.tcc.controle.MetaExecucao;
import br.unipampa.tcc.controle.ModoAtuacao;
import br.unipampa.tcc.controle.ParametrosControlador;
import br.unipampa.tcc.controle.ParametrosDefasagem;
import br.unipampa.tcc.controle.ParametrosPolitica;
import br.unipampa.tcc.controle.Perfil;
import br.unipampa.tcc.controle.PoliticaDeAcao;
import br.unipampa.tcc.controle.PoliticaPorAssinatura;
import br.unipampa.tcc.controle.Referencia;
import br.unipampa.tcc.controle.SondaDefasagem;
import br.unipampa.tcc.controle.SondaTopologia;
import br.unipampa.tcc.controle.TrilhaJsonl;
import br.unipampa.tcc.controle.ViolacaoObservada;

import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.LongPredicate;
import java.util.function.LongSupplier;
import java.util.function.Supplier;

/**
 * Liga o laco de controle do <i>cluster</i> ({@link LacoDeControle}) ao programa de carga.
 * E a unica classe de {@code session} que usa os tipos do laco ({@code ArquiteturaSemAcaoNoClienteTest}).
 *
 * <ul>
 *   <li>{@link #carregar(Cli)}: le e confere {@code --controller-config} e {@code --controller-reference},
 *       e normaliza {@code --controller-admin}. Erro de conteudo = {@link IllegalArgumentException} (exit 2).</li>
 *   <li>{@link #abrir}: monta o agregador (origem = inicio da medicao), o nucleo, a sonda de topologia
 *       (REST, {@code --controller-admin}, caches do perfil, nos esperados = itens de {@code --servers}),
 *       o executor de acoes e os dois JSONL em
 *       {@code --csv-dir}; inicia a sonda e a thread do laco.</li>
 *   <li>{@link #ouvinteDeEvento()} e {@link #ouvinteDeViolacao()}: os ganchos de {@link SessionOps} e
 *       {@link InvariantAuditor}. As violacoes sao enfileiradas com o instante em que foram vistas e so
 *       classificadas na thread do laco ({@link #fonteDeViolacoes()}), com o {@link RastroCliente}.</li>
 *   <li>{@link #close()}: no fim da carga, antes da convergencia; desfaz toda acao.</li>
 * </ul>
 *
 * <p><b>Politica.</b> Sem o bloco {@code "politica"} no {@code controlador-*.json}: atuador nulo e politica
 * {@code nenhuma}. Com o bloco: {@link PoliticaPorAssinatura} com esses parametros e os caches do modo, e
 * {@link AtuadorPorTipo#bracoB} sobre o {@link AtuadorRestInfinispan} (Digest, {@code --controller-admin}). Os
 * "nos que responderam na ultima janela" do atuador sao os da ultima amostra da sonda de topologia. Em shadow o
 * atuador nunca e chamado.</p>
 *
 * <p><b>Defasagem.</b> Com o bloco {@code "defasagem"} (so em S3): {@link SondaDefasagem} sobre o
 * {@link CanalCanarioHotRod} (um cliente Hot Rod fixado por no, no cache canario do perfil), prazo de leitura =
 * {@code --hotrod-timeout-ms} (o "nao viu", igual a {@code politica.tetoLagMs}, ver {@link #conferirTetoDaSonda}),
 * periodo = W, alinhada a origem das janelas. O laco le o S_lag dela, cada rodada vai a uma linha {@code defasagem}
 * de {@code observaveis} e o custo vai aos contadores {@code defasagem_*} do {@code fim}. Sem o bloco, o S_lag fica
 * indeterminado.</p>
 *
 * <p><b>Ignorar o cache.</b> Com o bloco {@code politica}, o atuador ganha o adaptador {@link AtuadorIgnorarCache}
 * (o suspeito passa a ignorar o cache de sessoes), que e a acao do P1, salvo {@code acaoP1 = AC-5} no bloco, para
 * comparacao. O sensor desconta os erros vindos do no sob essa acao ({@link DescontoSobAcao}, so em active). O
 * rotulo do alvo e o da REST, e o da carga e o do Hot Rod, ligados pela posicao em {@code --controller-admin} e
 * {@code --servers} ({@link #servidorPorAdmin}).</p>
 *
 * <p><b>Gravacao.</b> Os dois JSONL gravam por uma thread propria ({@link TrilhaJsonl}), com fila de
 * {@link TrilhaJsonl#capacidadePara 4 x} as linhas esperadas na execucao de {@code --duration}
 * ({@link #linhasEsperadasObservaveis}, {@link #linhasEsperadasDecisoes}). O gancho de desligamento da JVM do
 * executor vai envolto ({@link #ganchoComDreno}): depois de desfazer a pilha, espera a gravadora do
 * {@code decisoes} no que sobra do {@code T_enc}.</p>
 *
 * <p><b>Regravacao do logout.</b> Com {@code --controller-regravar-logout <retroativa_ms>} (so em active):
 * {@link RegravacaoLogout} sobre um cliente Hot Rod proprio preso a cada no ({@link Pecas#regravacao()}). O laco lhe
 * entrega cada decisao ({@link LacoDeControle.OuvinteDeDecisao}: perfil e suspeito no teto, {@link #suspeitoNoTeto}) e
 * os servidores de aplicacao, cada logout confirmado ({@link #ouvinteDeLogout}). Com ela, o {@code decisoes} usa o
 * esquema 1.5 ({@code regravacao} na {@code meta} e no {@code fim}). No {@link #close()}, antes do encerramento do
 * laco, os pendentes viram PRAZO e sai {@code regravacoes-rep-NNN.csv}. Sem a opcao, nada disso existe e a trilha e a
 * 1.4.</p>
 */
final class LigacaoControlador implements AutoCloseable, WorkloadMain.ControleDaCarga {

    /** Versao do programa gravada nos metadados (a mesma do {@code @Command} de {@link Cli}). */
    static final String VERSAO_PROGRAMA = "session-workload 0.1.0-SNAPSHOT";

    /** Periodo e prazo da sonda de topologia. */
    static final long PERIODO_SONDA_NS = 2_000_000_000L;
    static final long PRAZO_SONDA_NS = 1_500_000_000L;
    /** Prazo de cada chamada ao atuador: 2 s. */
    static final long PRAZO_CHAMADA_NS = 2_000_000_000L;
    /** Intervalo entre as consultas de saude do alvo da parada. */
    static final long PASSO_SAUDE_AC5_NS = 100_000_000L;
    /**
     * Periodo da guarda continua de ignored-caches: 1 s, porque num corte curto a lista da maioria pode ganhar o cache
     * 7 a 9 s depois da cura, e o cluster fica sem o cache de sessoes ate o desfazer. Carencia de 2 s, porque a guarda
     * do adaptador olha o primeiro segundo e o dobro cobre a chamada inteira de aplicar. Prazo de cada GET de 500 ms.
     */
    static final long PERIODO_GUARDA_NS = 1_000_000_000L;
    static final long CARENCIA_GUARDA_NS = 2_000_000_000L;
    static final long PRAZO_LEITURA_GUARDA_NS = 500_000_000L;
    /** Divisor de W no tick (1 s com W = 5 s). */
    static final int DIVISOR_TICK = 5;

    /**
     * Regra do tick (contrato v1.1): {@code Δ = min(W/5, P_sonda/2)}. Com {@code P_sonda/2}, o tick nunca e o
     * termo dominante do atraso de leitura de S_top. Com W = 5 s e P_sonda = 2 s, da 1 s.
     */
    static long periodoTick(long wNs, long periodoSondaNs) {
        return Math.min(wNs / DIVISOR_TICK, periodoSondaNs / 2);
    }

    /**
     * Linhas esperadas no {@code observaveis} numa execucao de {@code duracaoNs} ({@code --duration}, com o
     * <i>warm-up</i>, o que so superestima): {@code meta} e {@code fim}; por janela W uma {@code janela} e no maximo
     * um {@code tick} (so sai o que fecha janela); uma {@code topologia} por rodada da sonda ({@code P_sonda}), com
     * ela; uma {@code defasagem} por W, com a sonda S_lag (contrato 1.2). Arredonda para cima.
     */
    static long linhasEsperadasObservaveis(long duracaoNs, long wNs, long periodoSondaNs, boolean sondaTopologia,
                                           boolean sondaDefasagem) {
        return linhasEsperadasObservaveis(duracaoNs, wNs, periodoSondaNs, sondaTopologia, sondaDefasagem, false);
    }

    /**
     * Escala (observaveis 1.3): o mesmo, mais uma linha {@code custo} por janela W quando {@code custo} e verdadeiro.
     * So muda a capacidade da fila da trilha (4 x isto), nunca uma decisao.
     */
    static long linhasEsperadasObservaveis(long duracaoNs, long wNs, long periodoSondaNs, boolean sondaTopologia,
                                           boolean sondaDefasagem, boolean custo) {
        long janelas = teto(duracaoNs, wNs);
        return 2 + 2 * janelas + (sondaTopologia ? teto(duracaoNs, periodoSondaNs) : 0)
                + (sondaDefasagem ? janelas : 0) + (custo ? janelas : 0);
    }

    /**
     * Linhas esperadas no {@code decisoes}: {@code meta} e {@code fim}, e por janela W uma {@code decisao}, no
     * maximo uma {@code politica} (so sai com plano da politica, contrato 1.2) e, em media, no maximo uma
     * {@code acao}. A politica tem uma unica chave de rebalanceamento e cota de uma parada, e aplicar e reverter o
     * rebalanceamento pedem janelas diferentes. Arredonda para cima.
     */
    static long linhasEsperadasDecisoes(long duracaoNs, long wNs) {
        return 2 + 3 * teto(duracaoNs, wNs);
    }

    private static long teto(long a, long b) {
        if (a <= 0 || b <= 0) {
            throw new IllegalArgumentException("duracao e periodo precisam ser > 0: " + a + ", " + b);
        }
        return (a + b - 1) / b;
    }

    /**
     * Envolve o gancho de desligamento do {@link ExecutorDeAcoes}. A thread registrada em {@code base} tem o
     * mesmo nome. Roda o gancho do executor (que desfaz a pilha e poe as linhas {@code acao} na fila da trilha) e
     * depois espera a gravadora ({@code aguardarGravacao}) pelo que sobra de {@code prazoNs} (o {@code T_enc} usado
     * pelo executor). Sem sobra, nao espera, e o gancho nunca passa do {@code T_enc}.
     */
    static ExecutorDeAcoes.Gancho ganchoComDreno(ExecutorDeAcoes.Gancho base, LongSupplier prazoNs,
                                                 LongPredicate aguardarGravacao) {
        Objects.requireNonNull(base, "base");
        Objects.requireNonNull(prazoNs, "prazoNs");
        Objects.requireNonNull(aguardarGravacao, "aguardarGravacao");
        Map<Thread, Thread> envoltos = new ConcurrentHashMap<>();
        return new ExecutorDeAcoes.Gancho() {
            @Override
            public void registrar(Thread t) {
                Thread w = new Thread(() -> {
                    long t0 = System.nanoTime();
                    t.run();
                    long resta = prazoNs.getAsLong() - (System.nanoTime() - t0);
                    if (resta > 0) {
                        aguardarGravacao.test(resta);
                    }
                }, t.getName());
                envoltos.put(t, w);
                base.registrar(w);
            }

            @Override
            public void remover(Thread t) {
                Thread w = envoltos.remove(t);
                if (w != null) {
                    base.remover(w);
                }
            }
        };
    }

    /**
     * Arquivos e opcoes do controlador, ja conferidos.
     *
     * @param referencia    {@code null} sem {@code --controller-reference} (shadow): latencia indeterminada
     * @param prazoHotRodMs {@code --hotrod-timeout-ms}, o prazo de leitura da sonda de defasagem (o "nao viu")
     * @param regravarLogoutMs regravacao do logout: {@code --controller-regravar-logout} (janela retroativa em
     *                      ms), ou {@code null} sem a opcao
     * @param regravarModo  {@code --controller-regravar-modo} ({@link RegravacaoLogout.Modo#COMPLETA} sem a
     *                      opcao)
     */
    record Configuracao(ModoAtuacao modo, Path arquivoParametros, ParametrosControlador parametros,
                        Path arquivoReferencia, ArquivoReferencia referencia, List<String> urlsAdmin,
                        int nosEsperados, long prazoHotRodMs, String servidores, Long regravarLogoutMs,
                        RegravacaoLogout.Modo regravarModo) {
        Configuracao {
            regravarModo = regravarModo == null ? RegravacaoLogout.Modo.COMPLETA : regravarModo;
        }

        /** Sem o modo: completa. */
        Configuracao(ModoAtuacao modo, Path arquivoParametros, ParametrosControlador parametros,
                     Path arquivoReferencia, ArquivoReferencia referencia, List<String> urlsAdmin,
                     int nosEsperados, long prazoHotRodMs, String servidores, Long regravarLogoutMs) {
            this(modo, arquivoParametros, parametros, arquivoReferencia, referencia, urlsAdmin, nosEsperados,
                    prazoHotRodMs, servidores, regravarLogoutMs, RegravacaoLogout.Modo.COMPLETA);
        }
    }

    /**
     * Pecas substituiveis (testes e producao).
     *
     * @param saude       {@code null} = sem sonda de topologia (topologia indisponivel, sinal neutro)
     * @param respondidos onde {@link #abrir} pendura a ultima amostra da sonda para o atuador REST, ou
     *                    {@code null} (atuador que nao precisa dela)
     * @param canario     canal da sonda de defasagem, ou {@code null} sem o bloco {@code defasagem} (S_lag
     *                    indeterminado). A ligacao fecha o canal no {@link #close()}
     * @param clientesAtuador escala (so registro): clientes REST dos atuadores, para a contagem de pedidos da linha
     *                    {@code custo}; vazio sem o bloco {@code politica}
     * @param regravacao  regravacao do logout: um cliente preso a cada no, ou {@code null} sem
     *                    {@code --controller-regravar-logout}. A ligacao fecha os clientes no {@link #close()}
     */
    record Pecas(FonteDeSaude saude, AtuadorCluster atuador, PoliticaDeAcao politica, ExecutorDeAcoes.Gancho gancho,
                 long tickNs, long periodoSondaNs, long prazoSondaNs,
                 AtomicReference<Supplier<Set<String>>> respondidos, CanalCanario canario,
                 List<ClienteAdminRest> clientesAtuador, RegravacaoLogout.Clientes regravacao) {
        Pecas {
            Objects.requireNonNull(atuador, "atuador");
            Objects.requireNonNull(politica, "politica");
            Objects.requireNonNull(gancho, "gancho");
            clientesAtuador = clientesAtuador == null ? List.of() : List.copyOf(clientesAtuador);
        }

        /** Pecas da escala (sem os clientes da regravacao do logout). */
        Pecas(FonteDeSaude saude, AtuadorCluster atuador, PoliticaDeAcao politica, ExecutorDeAcoes.Gancho gancho,
              long tickNs, long periodoSondaNs, long prazoSondaNs,
              AtomicReference<Supplier<Set<String>>> respondidos, CanalCanario canario,
              List<ClienteAdminRest> clientesAtuador) {
            this(saude, atuador, politica, gancho, tickNs, periodoSondaNs, prazoSondaNs, respondidos, canario,
                    clientesAtuador, null);
        }

        /** Pecas sem os clientes REST dos atuadores na contagem de custo. */
        Pecas(FonteDeSaude saude, AtuadorCluster atuador, PoliticaDeAcao politica, ExecutorDeAcoes.Gancho gancho,
              long tickNs, long periodoSondaNs, long prazoSondaNs,
              AtomicReference<Supplier<Set<String>>> respondidos, CanalCanario canario) {
            this(saude, atuador, politica, gancho, tickNs, periodoSondaNs, prazoSondaNs, respondidos, canario, List.of());
        }

        /** Pecas sem fornecedor da ultima amostra e sem sonda de defasagem. */
        Pecas(FonteDeSaude saude, AtuadorCluster atuador, PoliticaDeAcao politica, ExecutorDeAcoes.Gancho gancho,
              long tickNs, long periodoSondaNs, long prazoSondaNs) {
            this(saude, atuador, politica, gancho, tickNs, periodoSondaNs, prazoSondaNs, null, null);
        }

        /** Pecas sem sonda de defasagem. */
        Pecas(FonteDeSaude saude, AtuadorCluster atuador, PoliticaDeAcao politica, ExecutorDeAcoes.Gancho gancho,
              long tickNs, long periodoSondaNs, long prazoSondaNs,
              AtomicReference<Supplier<Set<String>>> respondidos) {
            this(saude, atuador, politica, gancho, tickNs, periodoSondaNs, prazoSondaNs, respondidos, null);
        }
    }

    private record Bruta(String invariante, String chave, long tNs) {
    }

    private final Configuracao cfg;
    private final LacoDeControle laco;
    private final SondaTopologia sonda;
    private final ConsultaSaudeRest rest;
    private final FonteDeTempo tempo;
    private final RastroCliente rastro;
    private final SondaDefasagem defasagem;
    private final CanalCanario canario;
    private final TrilhaJsonl trilhaObs;
    private final TrilhaJsonl trilhaDec;
    /** O executor guarda o alvo da parada aplicada (linha de fim da carga). */
    private final ExecutorDeAcoes executor;
    private final ConcurrentLinkedQueue<Bruta> violacoes = new ConcurrentLinkedQueue<>();
    private final AtomicLong eventosForaDoContrato = new AtomicLong();
    /** Erros do no sob a acao de ignorar o cache, fora do sensor (so em active). */
    private final DescontoSobAcao desconto;
    /** Guarda continua de ignored-caches (so em active com o bloco politica); {@code null} sem ela. */
    private GuardaContinuaIgnorados guarda;
    /** Regravacao do logout: so com {@code --controller-regravar-logout}; {@code null} sem ela. */
    private volatile RegravacaoLogout regravacao;
    /** Onde vai o {@code regravacoes-rep-NNN.csv} ({@code --csv-dir}) e o numero da repeticao. */
    private Path dirCsv;
    private int rep;
    /** Regravacao do logout: o CSV foi gravado no encerramento. */
    private boolean regravacoesGravadas;
    private volatile boolean fechada;
    private LacoDeControle.Resumo resumo;

    private LigacaoControlador(Configuracao cfg, LacoDeControle laco, SondaTopologia sonda, ConsultaSaudeRest rest,
                               FonteDeTempo tempo, RastroCliente rastro, SondaDefasagem defasagem,
                               CanalCanario canario, TrilhaJsonl trilhaObs, TrilhaJsonl trilhaDec,
                               ExecutorDeAcoes executor) {
        this.cfg = cfg;
        this.trilhaObs = trilhaObs;
        this.trilhaDec = trilhaDec;
        this.laco = laco;
        this.sonda = sonda;
        this.rest = rest;
        this.tempo = tempo;
        this.rastro = rastro;
        this.defasagem = defasagem;
        this.canario = canario;
        this.executor = executor;
        this.desconto = new DescontoSobAcao(cfg.modo(), servidorPorAdmin(cfg.urlsAdmin(), servidoresDe(cfg)),
                executor::ativas);
    }

    /** {@code --servers} guardado na configuracao (os nos esperados vem dele). */
    private static String servidoresDe(Configuracao c) {
        return c.servidores();
    }

    /**
     * Rotulo do Hot Rod ({@code --servers}) de cada rotulo da REST ({@code --controller-admin}), pela
     * posicao. O {@code carregar} ja exige o mesmo numero de itens nas duas opcoes.
     *
     * @throws IllegalArgumentException numeros de itens diferentes
     */
    static Map<String, String> servidorPorAdmin(List<String> urlsAdmin, String servidores) {
        String[] s = servidores.split(",");
        if (s.length != urlsAdmin.size()) {
            throw new IllegalArgumentException("--controller-admin tem " + urlsAdmin.size() + " URLs e --servers tem "
                    + s.length);
        }
        Map<String, String> m = new LinkedHashMap<>();
        for (int i = 0; i < s.length; i++) {
            m.put(AtuadorRestInfinispan.rotulo(urlsAdmin.get(i)), s[i].trim());
        }
        return Map.copyOf(m);
    }

    /**
     * O sensor desconta os erros vindos do no sob a acao de ignorar o cache. Com o cache de sessoes ignorado, o
     * servidor de aplicacao fixado no alvo erra quase toda operacao, e isso e efeito da propria acao, nao sinal do
     * <i>cluster</i>. "Sob acao" = uma acao {@code AC_7} em {@code ExecutorDeAcoes#ativas()} com esse alvo (do pedido
     * ate o pedido de reversao). So em active, porque em shadow nada e aplicado. Os sucessos do alvo continuam
     * contando.
     */
    static final class DescontoSobAcao {
        private final ModoAtuacao modo;
        private final Map<String, String> servidorPorAdmin;
        private final Supplier<List<AcaoCluster>> ativas;
        private final AtomicLong descontados = new AtomicLong();

        DescontoSobAcao(ModoAtuacao modo, Map<String, String> servidorPorAdmin, Supplier<List<AcaoCluster>> ativas) {
            this.modo = Objects.requireNonNull(modo, "modo");
            this.servidorPorAdmin = Map.copyOf(servidorPorAdmin);
            this.ativas = Objects.requireNonNull(ativas, "ativas");
        }

        /** {@code true}: o evento e erro do servidor de um no sob ignored-caches e nao vai ao laco (e contado). */
        boolean descontar(String replica, String codigoRetorno) {
            if (modo != ModoAtuacao.ACTIVE || replica == null
                    || !(EventoOperacao.ERROR_TRANSPORT.equals(codigoRetorno)
                    || EventoOperacao.ERROR_UNAVAILABLE.equals(codigoRetorno))) {
                return false;
            }
            for (AcaoCluster a : ativas.get()) {
                if (a.tipo() == AcaoCluster.Tipo.AC_7 && replica.equals(servidorPorAdmin.get(a.alvo()))) {
                    descontados.incrementAndGet();
                    return true;
                }
            }
            return false;
        }

        long descontados() {
            return descontados.get();
        }
    }

    // ------------------------------------------------------------------ configuracao

    static ModoAtuacao modoDe(ModoControlador m) {
        return switch (m) {
            case SHADOW -> ModoAtuacao.SHADOW;
            case ACTIVE -> ModoAtuacao.ACTIVE;
            case OFF -> throw new IllegalArgumentException("--controller off nao abre controlador");
        };
    }

    /**
     * Le os arquivos do controlador. Supoe {@link Cli#validar()} ja chamado.
     *
     * @throws IOException              falha de leitura
     * @throws IllegalArgumentException conteudo invalido ou incoerente com {@code --scenario}/{@code --replication}
     */
    static Configuracao carregar(Cli cli) throws IOException {
        ModoAtuacao modo = modoDe(cli.controlador);
        Path par = Path.of(cli.controladorConfig);
        ParametrosControlador p = ParametrosControlador.deJson(par);
        conferirTetoDaSonda(p, cli);
        Path refPath = null;
        ArquivoReferencia ref = null;
        if (cli.controladorReferencia != null && !cli.controladorReferencia.isBlank()) {
            refPath = Path.of(cli.controladorReferencia);
            ref = ArquivoReferencia.ler(refPath);
            String cenario = cli.scenarioS3 ? "S3" : cli.scenario.name();
            if (!cenario.equals(ref.cenario())) {
                throw new IllegalArgumentException("referencia " + refPath + " e do cenario " + ref.cenario()
                        + ", mas --scenario e " + cenario);
            }
            if (!cli.replicacao.rotulo().equals(ref.perfil())) {
                throw new IllegalArgumentException("referencia " + refPath + " e do perfil " + ref.perfil()
                        + ", mas --replication e " + cli.replicacao.rotulo());
            }
        }
        List<String> urls = urlsAdmin(cli.controladorAdmin);
        int nos = ConsultaSaudeRest.urlsDe(cli.servidores).size();
        if (urls.size() != nos) {
            throw new IllegalArgumentException("--controller-admin tem " + urls.size() + " URLs e --servers tem " + nos);
        }
        conferirSondaDefasagem(p, cli, urls);
        return new Configuracao(modo, par, p, refPath, ref, urls, nos, cli.s3.hotrodTimeoutMs, cli.servidores,
                cli.regravarLogoutMs,
                cli.regravarModo == null ? RegravacaoLogout.Modo.COMPLETA : RegravacaoLogout.Modo.de(cli.regravarModo));
    }

    /**
     * Com o bloco {@code defasagem}, confere tres coisas: (1) so vale em S3, porque a sonda usa os parametros Hot Rod
     * do S3 e a checagem de {@link #conferirTetoDaSonda} so existe em S3; (2) os parametros cabem no prazo de leitura
     * ({@code --hotrod-timeout-ms}, o "nao viu") e na janela W ({@link ParametrosDefasagem#validarContra});
     * (3) o no {@code i} de {@code --servers} e o de {@code --controller-admin} sao o mesmo {@code host:porta}
     * ({@link CanalCanarioHotRod#conferirCorrespondencia}). A igualdade {@code politica.tetoLagMs} =
     * {@code --hotrod-timeout-ms} e conferida por {@link #conferirTetoDaSonda}.
     *
     * @throws IllegalArgumentException com o motivo
     */
    static void conferirSondaDefasagem(ParametrosControlador p, Cli cli, List<String> urlsAdmin) {
        if (p.defasagem() == null) {
            return;
        }
        if (!cli.scenarioS3) {
            throw new IllegalArgumentException("o bloco defasagem (sonda S_lag, W-4) so vale com --scenario S3");
        }
        p.defasagem().validarContra(cli.s3.hotrodTimeoutMs, p.wNs());
        CanalCanarioHotRod.conferirCorrespondencia(urlsAdmin, cli.servidores);
    }

    /**
     * O "nao viu" do S_lag e o prazo de leitura da sonda, o {@code hotrod_timeout_ms} da campanha, gravado como
     * {@code lagMaxMs}. O P1 so dispara com {@code lagMaxMs >= tetoLagMs}: um
     * {@code tetoLagMs} maior desliga o P1 sem aviso, e um menor dispara antes de a leitura desistir. Por isso, em S3
     * com o bloco {@code politica}, os dois tem de ser iguais, e o arquivo e recusado se nao forem.
     *
     * @throws IllegalArgumentException {@code tetoLagMs} diferente de {@code --hotrod-timeout-ms}
     */
    static void conferirTetoDaSonda(ParametrosControlador p, Cli cli) {
        if (p.politica() == null || !cli.scenarioS3) {
            return; // sem politica nao ha P1; fora do S3 nao ha sonda S_lag (ela usa os clientes do S3)
        }
        long teto = p.politica().tetoLagMs();
        if (teto != cli.s3.hotrodTimeoutMs) {
            throw new IllegalArgumentException("politica.tetoLagMs (" + teto + ") difere de --hotrod-timeout-ms ("
                    + cli.s3.hotrodTimeoutMs + "): o \"nao viu\" do S_lag e o prazo Hot Rod da sonda e tem de ser o"
                    + " mesmo valor (V-W2a R7)");
        }
    }

    /** {@code http://h:p} ou {@code h:p}, separados por virgula; devolve sempre {@code http://h:p}. */
    static List<String> urlsAdmin(String valor) {
        List<String> semEsquema = new ArrayList<>();
        for (String item : valor.split(",", -1)) {
            String t = item.trim();
            if (t.startsWith("http://")) {
                t = t.substring("http://".length());
            } else if (t.contains("://")) {
                throw new IllegalArgumentException("--controller-admin aceita so http: '" + item.trim() + "'");
            }
            if (t.endsWith("/")) {
                t = t.substring(0, t.length() - 1);
            }
            semEsquema.add(t);
        }
        return ConsultaSaudeRest.urlsDe(String.join(",", semEsquema));
    }

    /** Linhas acrescentadas ao {@code --dry-run}: parametros, SHA-256 dos arquivos, URLs e pecas. */
    static String textoDryRun(Configuracao c) {
        ParametrosControlador p = c.parametros();
        String n = System.lineSeparator();
        return "dry-run, controller=" + c.modo().rotulo() + " nos_esperados=" + c.nosEsperados()
                + " admin=" + String.join(",", c.urlsAdmin()) + n
                + "dry-run, controller-config=" + c.arquivoParametros() + " sha256=" + p.sha256()
                + " versao=" + p.versao() + n
                + "dry-run, parametros wNs=" + p.wNs() + " nLat=" + p.nLat() + " nErr=" + p.nErr()
                + " thetaLatIn=" + p.thetaLatIn() + " thetaLatOut=" + p.thetaLatOut()
                + " thetaErrIn=" + p.thetaErrIn() + " thetaErrOut=" + p.thetaErrOut()
                + " k=" + p.k() + " m=" + p.m() + " cooldownNs=" + p.cooldownNs() + " estavelNs=" + p.estavelNs()
                + " holdViolNs=" + p.holdViolNs() + n
                + "dry-run, controller-reference="
                + (c.referencia() == null ? "nenhuma (latencia indeterminada)"
                        : c.arquivoReferencia() + " sha256=" + c.referencia().sha256()
                        + " operacoes=" + c.referencia().referencia().p99PorOperacao().keySet()) + n
                + "dry-run, atuador=" + (p.politica() == null ? new AtuadorNulo().nome()
                        : AtuadorPorTipo.nomeBracoB(AtuadorRestInfinispan.NOME, AtuadorIgnorarCache.NOME))
                + " politica=" + (p.politica() == null ? PoliticaDeAcao.NENHUMA.nome() : "por-assinatura")
                + " tick_ns=" + periodoTick(p.wNs(), PERIODO_SONDA_NS) + " sonda_periodo_ns=" + PERIODO_SONDA_NS
                + " prazo_chamada_ns=" + PRAZO_CHAMADA_NS + " prazo_encerramento=em_curso+pilha+T_cham pior_caso_ns="
                + piorCasoEncerramentoNs(p.politica())
                + (p.politica() == null ? "" : n + "dry-run, " + textoPolitica(p.politica()))
                + (p.defasagem() == null ? "" : n + "dry-run, " + textoDefasagem(c))
                + (c.regravarLogoutMs() == null ? "" : n + "dry-run, " + textoRegravacao(c));
    }

    /** Regravacao do logout: linha do {@code --dry-run}, so com {@code --controller-regravar-logout}. */
    static String textoRegravacao(Configuracao c) {
        return "regravacao retroativa_ms=" + c.regravarLogoutMs() + " periodo_ms=" + RegravacaoLogout.PERIODO_PADRAO_MS
                + " capacidade=" + RegravacaoLogout.CAPACIDADE_PADRAO + " teto_suspeito_ms=" + tetoSuspeitoMs(c)
                + " threads=" + RegravacaoLogout.THREADS + " prefixo_thread=" + RegravacaoLogout.PREFIXO_THREAD
                + " hotrod_retries=" + RegravacaoLogout.RETENTATIVAS_HOTROD + " esquema_decisoes="
                + FormatoJsonl.ESQUEMA_DECISOES_1_5
                + (c.regravarModo() == RegravacaoLogout.Modo.COMPLETA ? "" : " modo=" + c.regravarModo().rotulo());
    }

    /**
     * Regravacao do logout: o "no teto" do suspeito, o mesmo do P1. Com o bloco {@code politica}, o {@code tetoLagMs};
     * sem ele, o {@code --hotrod-timeout-ms} (o prazo de leitura da sonda de defasagem, o "nao viu"). Em S3 os dois sao
     * iguais quando ha politica ({@link #conferirTetoDaSonda}).
     */
    static long tetoSuspeitoMs(Configuracao c) {
        ParametrosPolitica q = c.parametros().politica();
        return q != null ? q.tetoLagMs() : c.prazoHotRodMs();
    }

    /**
     * Regravacao do logout: o {@code no_suspeito} da janela quando a defasagem esta no teto ({@code lag_max_ms >=
     * teto}), ou {@code null} (sem suspeito, sem medida ou abaixo do teto). Funcao pura.
     */
    static String suspeitoNoTeto(EstadoDefasagem lag, long tetoMs) {
        if (lag == null || lag.noSuspeito() == null || lag.lagMaxMs() == null || lag.lagMaxMs() < tetoMs) {
            return null;
        }
        return lag.noSuspeito();
    }

    /**
     * Pior caso de {@code T_enc} (contrato 1.2). Sem politica, nenhuma acao e pedida: {@code T_cham}. Com a
     * {@link PoliticaPorAssinatura}: rebalanceamento na pilha ({@code T_cham}) + parada em curso
     * ({@code T_cham + 15 s}) + {@code T_cham} = 21 s, porque so ha uma chave de rebalanceamento e a cota da parada e
     * 1. Sem a P2 (modo de avaliacao), o rebalanceamento nunca entra na pilha: 19 s.
     *
     * @param politica parametros do bloco {@code politica}; {@code null} sem o bloco
     */
    static long piorCasoEncerramentoNs(ParametrosPolitica politica) {
        if (politica == null) {
            return PRAZO_CHAMADA_NS;
        }
        return AtuadorPorTipo.piorCasoEncerramentoBracoBNs(PRAZO_CHAMADA_NS, politica.p2Habilitada());
    }

    /** Parametros da politica, com a origem declarada de cada um. */
    static String textoPolitica(ParametrosPolitica q) {
        return "politica kLag=" + q.kLag() + " tetoLagMs=" + q.tetoLagMs() + " tRebNs=" + q.tRebNs()
                + " cotaAc5=" + q.cotaAc5() + " p2Habilitada=" + q.p2Habilitada() + " acaoP1=" + q.acaoP1().rotulo()
                + " origem=" + q.origem();
    }

    /**
     * Parametros da sonda de defasagem, com a origem declarada; prazo de leitura (o "nao viu") =
     * {@code --hotrod-timeout-ms}, periodo = W.
     */
    static String textoDefasagem(Configuracao c) {
        ParametrosControlador p = c.parametros();
        ParametrosDefasagem d = p.defasagem();
        return "defasagem lagInMs=" + d.lagInMs() + " lagOutMs=" + d.lagOutMs() + " passoLeituraMs="
                + d.passoLeituraMs() + " prazo_leitura_ms=" + c.prazoHotRodMs() + " periodo_ns=" + p.wNs()
                + " origem=" + d.origem();
    }

    /**
     * Pecas de producao: sonda REST, gancho da JVM e, com o bloco {@code politica}, o atuador REST. Regravacao do
     * logout: com {@code --controller-regravar-logout}, um cliente Hot Rod preso a cada no
     * ({@link RegravacaoLogout#abrirClientes}); se a abertura falhar, o canal canario ja aberto e fechado.
     */
    static Pecas pecasPadrao(Configuracao c, Cli cli) {
        Pecas p = pecas(c, cli, new ConsultaSaudeRest(c.urlsAdmin(), cli.usuario, cli.senha),
                ExecutorDeAcoes.Gancho.jvm(), periodoTick(c.parametros().wNs(), PERIODO_SONDA_NS), PERIODO_SONDA_NS,
                PRAZO_SONDA_NS);
        if (c.regravarLogoutMs() == null) {
            return p;
        }
        try {
            return comRegravacao(p, RegravacaoLogout.abrirClientes(cli));
        } catch (RuntimeException e) {
            if (p.canario() != null) {
                p.canario().close();
            }
            throw e;
        }
    }

    /**
     * Monta as pecas para uma fonte de saude dada. Sem o bloco {@code politica}: atuador nulo e
     * politica {@code nenhuma}. Com o bloco: {@link PoliticaPorAssinatura} sobre os caches do modo e
     * {@link AtuadorPorTipo#bracoB} sobre o {@link AtuadorRestInfinispan}, cujos "nos que responderam" vem da
     * ultima amostra da sonda (ligada em {@link #abrir}). Com o bloco {@code defasagem}, abre o
     * {@link CanalCanarioHotRod} (Hot Rod, um cliente por no); sem ele, nenhum canal.
     */
    static Pecas pecas(Configuracao c, Cli cli, FonteDeSaude saude, ExecutorDeAcoes.Gancho gancho, long tickNs,
                       long periodoSondaNs, long prazoSondaNs) {
        Pecas sem = pecas(c, cli, saude, gancho, tickNs, periodoSondaNs, prazoSondaNs, null, false);
        if (c.parametros().defasagem() == null) {
            return sem;
        }
        return comCanario(sem, CanalCanarioHotRod.abrir(cli, c.urlsAdmin()));
    }

    /**
     * Como {@link #pecas(Configuracao, Cli, FonteDeSaude, ExecutorDeAcoes.Gancho, long, long, long)}, com o
     * canal da sonda de defasagem dado (testes). O canal e exigido com o bloco {@code defasagem} e recusado sem ele.
     */
    static Pecas pecas(Configuracao c, Cli cli, FonteDeSaude saude, ExecutorDeAcoes.Gancho gancho, long tickNs,
                       long periodoSondaNs, long prazoSondaNs, CanalCanario canario) {
        return pecas(c, cli, saude, gancho, tickNs, periodoSondaNs, prazoSondaNs, canario, true);
    }

    private static Pecas pecas(Configuracao c, Cli cli, FonteDeSaude saude, ExecutorDeAcoes.Gancho gancho,
                               long tickNs, long periodoSondaNs, long prazoSondaNs, CanalCanario canario,
                               boolean conferirCanario) {
        if (conferirCanario && (c.parametros().defasagem() == null) != (canario == null)) {
            throw new IllegalArgumentException(canario == null
                    ? "o bloco defasagem exige o canal da sonda de defasagem"
                    : "canal da sonda de defasagem sem o bloco defasagem no " + c.arquivoParametros());
        }
        ParametrosPolitica q = c.parametros().politica();
        Pecas p;
        if (q == null) {
            p = new Pecas(saude, new AtuadorNulo(), PoliticaDeAcao.NENHUMA, gancho, tickNs, periodoSondaNs,
                    prazoSondaNs);
        } else {
            AtomicReference<Supplier<Set<String>>> respondidos = new AtomicReference<>(Set::of);
            ClienteAdminRest clienteAc5 = new ClienteAdminRest(cli.usuario, cli.senha);
            AtuadorRestInfinispan rest = new AtuadorRestInfinispan(c.urlsAdmin(),
                    clienteAc5, () -> respondidos.get().get(), PASSO_SAUDE_AC5_NS);
            // o adaptador de ignored-caches tem cliente proprio (desafio Digest) e os mesmos "nos que responderam"
            ClienteAdminRest clienteAc7 = new ClienteAdminRest(cli.usuario, cli.senha);
            AtuadorIgnorarCache ignorar = new AtuadorIgnorarCache(c.urlsAdmin(),
                    clienteAc7, () -> respondidos.get().get(),
                    AtuadorIgnorarCache.Parametros.PADRAO);
            // escala (so registro): os dois clientes vao a contagem de pedidos REST da linha custo
            p = new Pecas(saude, AtuadorPorTipo.bracoB(rest, ignorar),
                    new PoliticaPorAssinatura(q, cli.replicacao.caches(), cli.replicacao.cacheSessoes()),
                    gancho, tickNs, periodoSondaNs, prazoSondaNs, respondidos, null, List.of(clienteAc5, clienteAc7));
        }
        return canario == null ? p : comCanario(p, canario);
    }

    private static Pecas comCanario(Pecas p, CanalCanario canario) {
        return new Pecas(p.saude(), p.atuador(), p.politica(), p.gancho(), p.tickNs(), p.periodoSondaNs(),
                p.prazoSondaNs(), p.respondidos(), canario, p.clientesAtuador(), p.regravacao());
    }

    /** Regravacao do logout: as mesmas pecas com os clientes dados (testes e {@link #pecasPadrao}). */
    static Pecas comRegravacao(Pecas p, RegravacaoLogout.Clientes clientes) {
        return new Pecas(p.saude(), p.atuador(), p.politica(), p.gancho(), p.tickNs(), p.periodoSondaNs(),
                p.prazoSondaNs(), p.respondidos(), p.canario(), p.clientesAtuador(), clientes);
    }

    // ------------------------------------------------------------------ abertura

    static LigacaoControlador abrir(Configuracao c, Cli cli, int rep, EpochClock relogio, long origemNs,
                                    RastroCliente rastro) throws IOException {
        return abrir(c, cli, rep, relogio, origemNs, rastro, pecasPadrao(c, cli));
    }

    /**
     * @param origemNs inicio da primeira janela, no relogio dos {@code end_ns} (inicio da medicao)
     * @param rastro   rastro de cliente para classificar I2, ou {@code null} (I2 fica fora do gatilho)
     */
    static LigacaoControlador abrir(Configuracao c, Cli cli, int rep, EpochClock relogio, long origemNs,
                                    RastroCliente rastro, Pecas pecas) throws IOException {
        try {
            return abrirComPecas(c, cli, rep, relogio, origemNs, rastro, pecas);
        } catch (IOException | RuntimeException e) {
            if (pecas.canario() != null) {
                pecas.canario().close(); // os clientes Hot Rod da sonda nao ficam abertos se a abertura falhar
            }
            if (pecas.regravacao() != null) {
                pecas.regravacao().fechar().run(); // regravacao do logout: idem
            }
            throw e;
        }
    }

    private static LigacaoControlador abrirComPecas(Configuracao c, Cli cli, int rep, EpochClock relogio,
                                                    long origemNs, RastroCliente rastro, Pecas pecas)
            throws IOException {
        FonteDeTempo tempo = () -> relogio.paraEpochNanos(System.nanoTime());
        // regravacao do logout: so em active com a opcao, e com os clientes por no (e vice-versa); conferido
        // antes de abrir qualquer arquivo
        if ((c.regravarLogoutMs() == null) != (pecas.regravacao() == null)) {
            throw new IllegalArgumentException(pecas.regravacao() == null
                    ? "--controller-regravar-logout exige os clientes da regravacao (um por no)"
                    : "clientes da regravacao sem --controller-regravar-logout");
        }
        if (c.regravarLogoutMs() != null && c.modo() != ModoAtuacao.ACTIVE) {
            throw new IllegalArgumentException("--controller-regravar-logout so vale com --controller active");
        }
        RegravacaoLogout reg = c.regravarLogoutMs() == null ? null
                : new RegravacaoLogout(pecas.regravacao(), CanalCanarioHotRod.rotulos(c.urlsAdmin()),
                        c.regravarLogoutMs(), tempo::agoraNs, c.regravarModo());
        Path dir = Path.of(cli.csvDir);
        // fila de cada trilha = 4 x as linhas esperadas na execucao de --duration
        long duracaoNs = TimeUnit.SECONDS.toNanos(cli.duracaoSeg);
        long wNs = c.parametros().wNs();
        TrilhaJsonl obs = TrilhaJsonl.abrir(dir.resolve(String.format("observaveis-rep-%03d.jsonl", rep)),
                TrilhaJsonl.capacidadePara(linhasEsperadasObservaveis(duracaoNs, wNs, pecas.periodoSondaNs(),
                        pecas.saude() != null, pecas.canario() != null, true)));
        TrilhaJsonl dec = TrilhaJsonl.abrir(dir.resolve(String.format("decisoes-rep-%03d.jsonl", rep)),
                TrilhaJsonl.capacidadePara(linhasEsperadasDecisoes(duracaoNs, wNs)));
        SondaTopologia sonda = null;
        FonteDeTopologia topologia = FonteDeTopologia.INDISPONIVEL;
        if (pecas.saude() != null) {
            sonda = new SondaTopologia(pecas.saude(), cli.replicacao.caches(), c.nosEsperados(),
                    pecas.periodoSondaNs(), pecas.prazoSondaNs(), tempo,
                    a -> obs.escrever(FormatoJsonl.topologia(a)));
            topologia = sonda; // o laco usa resumirComNosAte (estado por no)
            if (pecas.respondidos() != null) {
                pecas.respondidos().set(sonda::respondidosNaUltimaAmostra);
            }
        }
        // sonda de defasagem: prazo de leitura = --hotrod-timeout-ms (= politica.tetoLagMs), periodo = W
        SondaDefasagem lag = null;
        FonteDeDefasagem defasagem = FonteDeDefasagem.INDETERMINADA;
        if (pecas.canario() != null) {
            ParametrosControlador p = c.parametros();
            lag = new SondaDefasagem(pecas.canario(), p.defasagem(), c.prazoHotRodMs(), p.wNs(), origemNs,
                    tempo, r -> obs.escrever(FormatoJsonl.defasagem(r)));
            defasagem = lag;
        }
        // o gancho da JVM espera a gravadora do decisoes no que sobra do T_enc
        ExecutorDeAcoes[] exec = new ExecutorDeAcoes[1];
        ExecutorDeAcoes.Gancho gancho = ganchoComDreno(pecas.gancho(), () -> {
            Long t = exec[0] == null ? null : exec[0].prazoEncerramentoUsadoNs();
            return t == null ? 0L : t;
        }, dec::aguardarGravacao);
        ExecutorDeAcoes executor = new ExecutorDeAcoes(c.modo(), pecas.atuador(), PRAZO_CHAMADA_NS,
                tempo, r -> dec.escrever(FormatoJsonl.acao(r)), gancho);
        exec[0] = executor;
        Referencia ref = c.referencia() == null ? Referencia.vazia() : c.referencia().referencia();
        MetaExecucao meta = new MetaExecucao(VERSAO_PROGRAMA, rep, c.modo(), cli.scenarioS3 ? "S3" : cli.scenario.name(),
                cli.replicacao.rotulo(), c.nosEsperados(), c.parametros(),
                c.arquivoReferencia() == null ? null : c.arquivoReferencia().toString(),
                c.referencia() == null ? null : c.referencia().sha256(), AgregadorDeJanela.TOLERANCIA_PADRAO_NS,
                pecas.tickNs(), origemNs, pecas.atuador().nome(), pecas.politica().nome(), sonda != null,
                lag != null, reg == null ? null
                        : new MetaExecucao.Regravacao(true, reg.retroativaMs(), reg.periodoMs(),
                                reg.modo() == RegravacaoLogout.Modo.ENXUTA ? reg.modo().rotulo() : null));
        LigacaoControlador[] self = new LigacaoControlador[1];
        FonteDeViolacoes violacoes = () -> self[0].classificarPendentes();
        // escala (observaveis 1.3, so registro): linha custo por janela. O cliente da guarda de ignored-caches entra
        // quando ela e criada, logo abaixo e antes de o laco iniciar
        AtomicReference<ClienteAdminRest> clienteGuarda = new AtomicReference<>();
        FonteDeCusto custo = fonteDeCusto(new MedidorDeCustoJvm(),
                pecas.saude() instanceof ConsultaSaudeRest cs ? cs : null, pecas.clientesAtuador(), clienteGuarda::get,
                lag);
        long teto = tetoSuspeitoMs(c);
        LacoDeControle laco = new LacoDeControle(new LacoDeControle.Componentes(meta,
                new AgregadorDeJanela(origemNs, c.parametros(), ref), new Controlador(c.parametros()),
                topologia, defasagem, violacoes, pecas.politica(), executor, tempo, obs, dec, custo,
                reg == null ? null : (d, agora) -> aoDecidir(reg, d, agora, teto)));
        LigacaoControlador l = new LigacaoControlador(c, laco, sonda,
                pecas.saude() instanceof ConsultaSaudeRest r ? r : null, tempo, rastro, lag, pecas.canario(), obs, dec,
                executor);
        self[0] = l;
        l.regravacao = reg;
        l.dirCsv = dir;
        l.rep = rep;
        if (c.modo() == ModoAtuacao.ACTIVE && c.parametros().politica() != null
                && c.parametros().politica().acaoP1() == AcaoCluster.Tipo.AC_7) {
            // guarda continua de ignored-caches: o desfazer vai pela fila unica do executor (origem GUARDA)
            ClienteAdminRest cg = new ClienteAdminRest(cli.usuario, cli.senha);
            clienteGuarda.set(cg); // escala: contagem de pedidos REST da guarda na linha custo
            l.guarda = new GuardaContinuaIgnorados(c.urlsAdmin(), cg,
                    executor::ativas, executor::reverterPelaGuarda,
                    System::nanoTime, CARENCIA_GUARDA_NS, PRAZO_LEITURA_GUARDA_NS);
            l.guarda.iniciar(PERIODO_GUARDA_NS);
        }
        if (sonda != null) {
            sonda.iniciar();
        }
        if (lag != null) {
            lag.iniciar(); // depois da linha meta, gravada pelo construtor do laco
        }
        if (reg != null) {
            reg.iniciar(); // regravacao do logout: as 8 threads proprias, antes do primeiro tick
        }
        laco.iniciar(pecas.tickNs());
        return l;
    }

    /**
     * Regravacao do logout: o que o laco entrega a cada decisao (thread do laco). So o perfil e o suspeito no
     * teto ({@link #suspeitoNoTeto}); nada aqui decide.
     */
    static void aoDecidir(RegravacaoLogout reg, Decisao d, long agoraNs, long tetoMs) {
        reg.aoDecidir(d.perfil() == Perfil.CONSERVADOR, suspeitoNoTeto(d.sinais().defasagem(), tetoMs), agoraNs);
    }

    /**
     * Escala (observaveis 1.3, so registro): fonte da linha {@code custo}. Junta a parte da JVM
     * ({@link MedidorDeCustoJvm}), os pedidos REST da sonda de saude, dos atuadores e da guarda de ignored-caches e as
     * operacoes Hot Rod da sonda de defasagem. Peca ausente sai {@code null}; {@code custo_amostra_ns} e o tempo da propria
     * amostra.
     *
     * @param saude          sonda REST de topologia, ou {@code null} (sem sonda ou fonte de teste)
     * @param clientesAtuador clientes REST dos atuadores (vazio sem o bloco {@code politica})
     * @param clienteGuarda  cliente da guarda de ignored-caches no momento da amostra, ou {@code null} sem ela
     * @param defasagem      sonda de defasagem, ou {@code null} sem o bloco {@code defasagem}
     */
    static FonteDeCusto fonteDeCusto(MedidorDeCustoJvm jvm, ConsultaSaudeRest saude,
                                     List<ClienteAdminRest> clientesAtuador, Supplier<ClienteAdminRest> clienteGuarda,
                                     SondaDefasagem defasagem) {
        Objects.requireNonNull(jvm, "jvm");
        List<ClienteAdminRest> atuadores = List.copyOf(clientesAtuador);
        return () -> {
            long t0 = System.nanoTime();
            MedidorDeCustoJvm.Jvm j = jvm.medir();
            ClienteAdminRest g = clienteGuarda == null ? null : clienteGuarda.get();
            Long pedAtu = null;
            long envios = 0;
            boolean algumRest = false;
            if (!atuadores.isEmpty()) {
                long s = 0;
                for (ClienteAdminRest x : atuadores) {
                    s += x.pedidos();
                    envios += x.envios();
                }
                pedAtu = s;
                algumRest = true;
            }
            if (saude != null) {
                envios += saude.envios();
                algumRest = true;
            }
            if (g != null) {
                envios += g.envios();
                algumRest = true;
            }
            return new AmostraCusto(j.threadsControle(), j.cpuNsControle(), j.alocadoBytesControle(), j.threadsHttp(),
                    j.cpuNsHttp(), j.cpuNsProcesso(), j.gcColetas(), j.gcTempoMs(), j.heapUsadoBytes(),
                    saude == null ? null : saude.pedidos(), pedAtu, g == null ? null : g.pedidos(),
                    algumRest ? envios : null,
                    defasagem == null ? null : defasagem.escritas(), defasagem == null ? null : defasagem.leituras(),
                    System.nanoTime() - t0);
        };
    }

    // ------------------------------------------------------------------ ganchos

    /** Para {@link SessionOps#definirOuvinteDeEvento}; depois do {@link #close()}, ignora. Sem rotulo de servidor. */
    SessionOps.OuvinteDeEvento ouvinteDeEvento() {
        return ouvinteDeEvento(null);
    }

    /**
     * Ouvinte de um servidor de aplicacao ({@code replica} = rotulo {@code host:porta} de {@code --servers}, a
     * coluna {@code replica} do CSV). Os erros dele enquanto o no estiver sob a acao de ignorar o cache nao vao ao
     * laco ({@link DescontoSobAcao}).
     */
    SessionOps.OuvinteDeEvento ouvinteDeEvento(String replica) {
        return (op, ini, fim, rc) -> {
            if (fechada) {
                return;
            }
            if (desconto.descontar(replica, rc)) {
                return;
            }
            try {
                laco.registrarEvento(new EventoOperacao(op, ini, fim, rc));
            } catch (IllegalArgumentException e) {
                eventosForaDoContrato.incrementAndGet();
            }
        };
    }

    /** Para {@link InvariantAuditor#definirOuvinte}; carimba no relogio dos {@code end_ns}. */
    InvariantAuditor.OuvinteDeViolacao ouvinteDeViolacao() {
        return (inv, chave) -> {
            if (!fechada) {
                violacoes.add(new Bruta(inv, chave, tempo.agoraNs()));
            }
        };
    }

    /**
     * Regravacao do logout: para {@link SessionOps#definirOuvinteDeLogout} do servidor de aplicacao de rotulo
     * {@code replica} ({@code host:porta} de {@code --servers}); {@code null} sem a regravacao. Depois do
     * {@link #close()}, ignora.
     */
    SessionOps.OuvinteDeLogout ouvinteDeLogout(String replica) {
        RegravacaoLogout r = regravacao;
        if (r == null) {
            return null;
        }
        int no = r.indiceDo(replica);
        return (sid, fimNs) -> {
            if (!fechada) {
                r.logoutConfirmado(sid, no, replica, fimNs);
            }
        };
    }

    /** Regravacao do logout: a instancia (testes); {@code null} sem ela. */
    RegravacaoLogout regravacao() {
        return regravacao;
    }

    /** A fonte que o laco drena a cada tick (exposta para os testes). */
    FonteDeViolacoes fonteDeViolacoes() {
        return this::classificarPendentes;
    }

    /**
     * Classifica as violacoes pendentes por {@link ClasseViolacao#de}: I1, I4 e I2
     * {@code REAL} sao seguranca. A classe de I2 vem do {@link RastroCliente} no instante em que foi vista
     * ({@code null} sem rastro). Os rotulos {@code I2_JANELA_CASCATA}/{@code I2_CASCATA_INCOMPLETA} e
     * I3/I5/I6 ficam fora do gatilho.
     */
    private List<ViolacaoObservada> classificarPendentes() {
        List<ViolacaoObservada> l = new ArrayList<>();
        Bruta b;
        while ((b = violacoes.poll()) != null) {
            String classeI2 = "I2".equals(b.invariante()) && rastro != null
                    ? rastro.classificarViolacaoI2(b.chave(), b.tNs()) : null;
            l.add(new ViolacaoObservada(ClasseViolacao.de(b.invariante(), classeI2), b.tNs()));
        }
        return l;
    }

    // ------------------------------------------------------------------ encerramento

    /** Fim da carga: para a sonda, encerra o laco (desfaz toda acao) e fecha os JSONL. Idempotente. */
    @Override
    public synchronized void close() {
        if (resumo != null) {
            return;
        }
        fechada = true;
        if (guarda != null) {
            guarda.close(); // antes do encerramento do executor: nenhum pedido novo de desfazer depois dele
        }
        if (sonda != null) {
            sonda.close();
        }
        if (defasagem != null) {
            defasagem.close(); // a gravadora termina as linhas na fila antes de o laco fechar o observaveis
        }
        if (canario != null) {
            canario.close();
        }
        RegravacaoLogout reg = regravacao;
        if (reg != null) {
            // regravacao do logout: pendentes viram PRAZO e os clientes fecham antes do encerramento do laco (fora do
            // T_enc). O CSV sai aqui e os contadores vao ao fim do decisoes 1.5
            reg.close();
            regravacoesGravadas = gravarRegravacoes(reg);
        }
        resumo = laco.encerrar(o -> {
            o.put("eventos_fora_do_contrato", eventosForaDoContrato.get());
            // aditivo no observaveis 1.2: erros do no sob a acao de ignorar o cache, descontados do sensor
            o.put("eventos_descontados_sob_acao", desconto.descontados());
            // aditivo no observaveis 1.2: desfazeres pedidos pela guarda continua de ignored-caches, null sem ela
            o.put("guarda_ac7_desfazeres", guarda == null ? null : guarda.desfazeres());
            o.put("sonda_rodadas", sonda == null ? null : sonda.rodadas());
            o.put("sonda_rodadas_puladas", sonda == null ? null : sonda.rodadasPuladas());
            o.put("sonda_amostras_atrasadas", sonda == null ? null : sonda.amostrasAtrasadas());
            o.put("sonda_erros_ouvinte", sonda == null ? null : sonda.errosOuvinte());
            // a sonda REST nao cria processo: o campo fica no esquema e vale 0 com ela
            o.put("curl_lancados", rest == null ? null : rest.lancamentos());
            // observaveis 1.2: custo do S_lag, contado a parte da carga util; null sem a sonda
            if (defasagem == null) {
                SondaDefasagem.nomesDosContadores().forEach(o::putNull);
            } else {
                defasagem.contadores().forEach(o::put);
            }
            // a chave de cada no e se ela tinha o proprio no como dono primario na abertura
            if (canario == null) {
                o.putNull("defasagem_chaves");
            } else {
                var chaves = o.putArray("defasagem_chaves");
                for (int i = 0; i < canario.nos(); i++) {
                    chaves.addObject().put("no", canario.rotulo(i)).put("chave", canario.chave(i))
                            .put("primario", canario.chaveNoPrimario(i)).put("motivo", canario.motivoDaChave(i));
                }
            }
        }, fd -> {
            if (reg != null) {
                // decisoes 1.5 (regravacao do logout): contadores por desfecho, transbordo e se o CSV saiu
                var r = fd.putObject("regravacao");
                reg.contadores().forEach(r::put);
                r.put("ms_em_chamadas_total", reg.msEmChamadasTotal());
                r.put("csv_gravado", regravacoesGravadas);
            }
        });
    }

    /**
     * Regravacao do logout: grava {@code regravacoes-rep-NNN.csv} em {@code --csv-dir}. Uma falha de disco vai ao
     * stderr e ao campo {@code csv_gravado} do {@code fim}; nunca impede o encerramento do laco.
     */
    private boolean gravarRegravacoes(RegravacaoLogout reg) {
        if (dirCsv == null) {
            return false;
        }
        Path destino = dirCsv.resolve(String.format("regravacoes-rep-%03d.csv", rep));
        try {
            reg.gravarCsv(destino);
            return true;
        } catch (IOException | RuntimeException e) {
            System.err.println("Regravacao: falha ao gravar " + destino + ": " + e);
            return false;
        }
    }

    /** Regravacao do logout: linha {@code Regravacao:} do stdout depois do {@link #close()}; {@code null} sem ela. */
    @Override
    public String linhaRegravacao() {
        RegravacaoLogout reg = regravacao;
        return reg == null ? null : reg.linhaResumo();
    }

    /** Trilha do {@code observaveis} (testes). */
    TrilhaJsonl trilhaObservaveis() {
        return trilhaObs;
    }

    /** Trilha do {@code decisoes} (testes). */
    TrilhaJsonl trilhaDecisoes() {
        return trilhaDec;
    }

    /**
     * Alvo ({@code host:porta}) da parada ({@code AC_5}) que ficou APLICADA nesta execucao, ou {@code null}. Vem
     * do executor, em memoria (a trilha no disco nao e lida). Chamado depois do {@link #close()}.
     */
    @Override
    public String ac5AplicadaAlvo() {
        return executor.alvoDoAc5Aplicado();
    }

    /** Linha de stdout depois do {@link #close()}. */
    @Override
    public synchronized String linhaResumo() {
        LacoDeControle.Resumo r = resumo;
        if (r == null) {
            return "Controlador: modo=" + cfg.modo().rotulo() + " (aberto)";
        }
        return "Controlador: modo=" + cfg.modo().rotulo() + " janelas=" + r.janelas() + " transicoes="
                + r.transicoes() + " acoes_pedidas=" + r.acoes().pedidas() + " acoes_executadas="
                + r.acoes().executadas() + " reversoes=" + r.acoes().reversoes() + " reversoes_falhas="
                + r.acoes().reversoesFalhas() + " executor_no_prazo=" + r.executorNoPrazo()
                + " eventos_antes_da_origem=" + r.eventosAntesDaOrigem()
                + " linhas_jsonl_perdidas=" + laco.linhasPerdidas();
    }
}
