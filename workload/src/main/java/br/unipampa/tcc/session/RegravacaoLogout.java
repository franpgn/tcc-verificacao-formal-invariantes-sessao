package br.unipampa.tcc.session;

import org.infinispan.client.hotrod.RemoteCache;
import org.infinispan.client.hotrod.RemoteCacheManager;
import org.infinispan.client.hotrod.configuration.Configuration;

import java.io.BufferedWriter;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Instant;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.PriorityQueue;
import java.util.concurrent.TimeUnit;
import java.util.function.LongSupplier;

/**
 * Regravacao do logout, so com {@code --controller active} e {@code --controller-regravar-logout <retroativa_ms>}.
 * Acao do controlador no <i>cluster</i>: com o perfil em CONSERVADOR, cada logout confirmado e regravado
 * (INVALID/LOGOUT) pelo "outro lado do corte", para que a copia VALID que ficou do outro lado nao seja aceita ate a
 * vista mudar.
 *
 * <ul>
 *   <li><b>Fonte.</b> Todo logout confirmado pela aplicacao ({@link SessionOps.OuvinteDeLogout}: a escrita
 *       INVALID/LOGOUT aplicada, a mesma "invalidacao confirmada (LOGOUT)" do auditor), com a sid, o no que confirmou
 *       e o {@code end_ns} do evento. Em NORMAL o logout so vai a um <i>buffer</i> dos ultimos {@code retroativa_ms}
 *       (limitado a {@link #CAPACIDADE_PADRAO}; o mais antigo sai e e contado).</li>
 *   <li><b>Gatilho.</b> Em CONSERVADOR, cada logout confirmado entra na fila na hora (por evento, nao no tique do
 *       laco). Na transicao NORMAL para CONSERVADOR ({@link #aoDecidir}), entram tambem os do <i>buffer</i> com
 *       {@code t_logout >= agora - retroativa_ms} ({@code agora} = instante em que o laco processou a janela da
 *       transicao), e o <i>buffer</i> e esvaziado. Em CONSERVADOR nada vai ao <i>buffer</i>, entao um logout nunca
 *       entra duas vezes; depois de um R4 o <i>buffer</i> volta a encher.</li>
 *   <li><b>Alvos</b> ({@link #alvos}), resolvidos na hora de enfileirar e gravados: com suspeito S no teto da
 *       defasagem ({@code lag_max_ms >= teto} da ultima decisao), se o no X que confirmou e S, um alvo, o menor indice
 *       diferente de S ({@code lado-oposto}); se X nao e S, os outros nos saudaveis, todos os diferentes de X e de S
 *       ({@code saudaveis}; o suspeito isolado pelo atuador de {@code ignored-caches} recusa o cache, entao escrever
 *       nele nao alcanca ninguem), ou S se nao houver outro ({@code suspeito}, so com 2 nos). Sem suspeito no teto,
 *       todos os nos diferentes de X ({@code todos}).</li>
 *   <li><b>Tentativa</b> por (sid, alvo), por um cliente Hot Rod preso ao alvo ({@link #abrirClientes}: BASIC, um
 *       servidor, o mesmo prazo dos servidores de aplicacao e {@value #RETENTATIVAS_HOTROD} retentativas Hot Rod, para
 *       uma chamada presa custar um prazo so; a repeticao e da propria regravacao), sem passar por {@link SessionOps}:
 *       nenhum evento de usuario, {@link LatencyRegistry}, auditor ou CSV de eventos. Le com versao; VALID: substituicao
 *       condicional pela versao lida por {@code invalidar(LOGOUT, agora)}, a mesma forma que o logout grava (mesmo id,
 *       identidade e {@code criadaEm}, {@code versao + 1}); depois rele pelo mesmo alvo. Nunca escreve sobre INVALID
 *       (I4: o motivo de uma sessao invalida nunca muda), e a escrita condicional nao se aplica se a sessao mudou
 *       entre a leitura e a escrita.</li>
 *   <li><b>{@code atualizadaEm}</b> da sessao regravada: o instante da escrita (relogio de parede), como o
 *       {@code SessionOps.invalidarCondicional}. A copia regravada so difere da original no {@code atualizadaEm}; numa
 *       fusao A1 entre duas INVALID/LOGOUT de mesma versao fica a mais recente (a regravada, que se reconhece num despejo
 *       final por {@code atualizadaEm} depois de {@code t_logout}); I1, I4 e I5 nao olham esse campo.</li>
 *   <li><b>Desfechos</b> ({@link Desfecho}): {@code JA_INVALIDA} (INVALID lida sem escrita nossa aceita antes);
 *       {@code REGRAVADA} (INVALID lida depois de uma escrita nossa aceita, na releitura ou numa tentativa seguinte);
 *       {@code AUSENTE} (a chave nao existe no alvo); {@code RECUSADA} (o alvo recusa o cache:
 *       {@code ignored-caches}, {@code DENY_READ_WRITES}/{@code AvailabilityException}, pelo
 *       {@link ClassificadorDeErro#indisponivel}); {@code PRAZO} (nao terminal no fim da carga). Releitura VALID,
 *       versao mudada ou falha de transporte: nova tentativa {@code periodo_ms} depois do fim desta.</li>
 *   <li><b>Execucao.</b> Um conjunto fixo de {@value #THREADS} threads ({@value #PREFIXO_THREAD}{@code <k>}; contam no
 *       custo do controlador pelo prefixo {@code controlador-} do {@code MedidorDeCustoJvm} e do coletor de recursos),
 *       chamadas sincronas. Uma fila unica por instante devido, sob a trava: a thread tira o item da fila antes da
 *       tentativa e so o devolve depois dela, entao um item nunca roda em duas threads ao mesmo tempo; a nova tentativa
 *       e {@code periodo_ms} depois do fim da anterior daquele item. Ate {@value #THREADS} chamadas presas (o primario
 *       do outro lado do corte) nao seguram os demais itens. Itens vivos limitados a {@code capacidade}; o que passa e
 *       contado em {@code transbordo} e nao tem linha. O laco de decisao so guarda o perfil e o suspeito e enfileira,
 *       sob uma trava curta.</li>
 *   <li><b>Encerramento</b> ({@link #close()}, quando a {@link LigacaoControlador} fecha): todo item nao terminal vira
 *       {@code PRAZO} no instante do encerramento; uma tentativa em curso tem o resultado descartado (e o tempo dela
 *       nao entra em {@code ms_em_chamadas}); os clientes sao fechados e a espera pelas threads e limitada a
 *       {@value #ESPERA_FIM_MS} ms no total. Logouts depois disso so sao contados.</li>
 * </ul>
 *
 * <p>Saida: {@code regravacoes-rep-NNN.csv} ({@link #CABECALHO}, uma linha por (sid, alvo), na ordem de
 * enfileiramento), contadores no {@code fim} do {@code decisoes} 1.5 ({@link #contadores()}) e a linha
 * {@code Regravacao:} do stdout.</p>
 *
 * <p><b>Modo enxuto</b> ({@link Modo#ENXUTA}, {@code --controller-regravar-modo enxuta}). O modo descrito acima e o
 * {@link Modo#COMPLETA} (padrao). No enxuto:</p>
 * <ul>
 *   <li><b>Janela</b> ("so durante a particao"): aberta enquanto o perfil e CONSERVADOR <i>e</i> ha suspeito no teto
 *       da defasagem (o mesmo {@code no_suspeito} com {@code lag_max_ms >= teto} do modo completo). A abertura e a
 *       passagem de fechada para aberta; quando o alarme (a entrada em CONSERVADOR) vem da defasagem no teto, as duas
 *       coincidem. Fecha quando o suspeito deixa de ser identificado (ou quando o perfil sai de CONSERVADOR).</li>
 *   <li><b>Gatilho</b>: so logouts confirmados pelo proprio suspeito. Com a janela aberta, o logout do suspeito entra
 *       na hora (origem {@code alerta}); na abertura entram os do <i>buffer</i> confirmados pelo suspeito nos ultimos
 *       {@code retroativa_ms} (origem {@code retroativa}). Logout de outro no nunca entra (com a janela aberta ele e
 *       contado em {@code logouts_fora_do_suspeito}); o que nao entra vai ao <i>buffer</i>.</li>
 *   <li><b>Alvo</b>: todos os nos diferentes do suspeito (os saudaveis), motivo {@code lado-oposto}
 *       ({@link #alvosEnxuta}).</li>
 *   <li><b>Fim da particao</b>: quando o suspeito que motivou um item deixa de ser o suspeito identificado (some ou
 *       troca), o item ainda nao terminal sai com {@link Desfecho#FIM_PARTICAO}: na fila, no instante da decisao; em
 *       curso numa thread, no fim da tentativa (se ela nao terminou o item antes). A tentativa e as regras de desfecho
 *       sao as do modo completo (tenta de novo ate ler INVALID no alvo).</li>
 * </ul>
 */
final class RegravacaoLogout implements AutoCloseable {

    /** Prefixo das threads (prefixo {@code controlador-}: entram na CPU do controlador da linha {@code custo}). */
    static final String PREFIXO_THREAD = "controlador-regravacao-";
    /** Threads da regravacao (constante, nao opcao). */
    static final int THREADS = 8;
    /** {@code max_retries} dos clientes Hot Rod da regravacao (so deles; a carga continua com {@code --hotrod-retries}). */
    static final int RETENTATIVAS_HOTROD = 0;
    /** Itens vivos (nao terminais) e tamanho do <i>buffer</i> da janela retroativa. */
    static final int CAPACIDADE_PADRAO = 10_000;
    /** Intervalo entre tentativas de um mesmo (sid, alvo), do fim de uma ao inicio da outra. */
    static final long PERIODO_PADRAO_MS = 1_000L;
    /** Espera maxima de uma thread sem item devido nem item novo (a chegada de um item novo acorda antes). */
    static final long PASSO_MAX_NS = 100_000_000L;
    /** Espera total pelas threads no encerramento, depois de fechar os clientes. */
    static final long ESPERA_FIM_MS = 1_000L;

    static final String CABECALHO = "sid,no_logout,t_logout_ns,origem,alvo,motivo_alvo,t_enfileirada_ns,tentativas,"
            + "desfecho,t_desfecho_ns,estado_lido_primeiro,estado_lido_final,ms_em_chamadas,t_primeira_escrita_ns,"
            + "escritas_aceitas";

    /** Estados de uma leitura do alvo (colunas {@code estado_lido_*}). */
    static final String LIDO_VALID = "VALID";
    static final String LIDO_INVALID = "INVALID";
    static final String LIDO_AUSENTE = "AUSENTE";
    static final String LIDO_ERRO = "ERRO";
    static final String LIDO_RECUSADA = "RECUSADA";

    /** De onde veio o logout enfileirado. */
    enum Origem {
        /** Confirmado com o perfil ja em CONSERVADOR. */
        ALERTA("alerta"),
        /** Do <i>buffer</i>, na transicao NORMAL para CONSERVADOR. */
        RETROATIVA("retroativa");

        private final String rotulo;

        Origem(String rotulo) {
            this.rotulo = rotulo;
        }

        String rotulo() {
            return rotulo;
        }
    }

    /** Por que o no e alvo. */
    enum MotivoAlvo {
        /** Suspeito no teto, o logout veio de outro no e nao ha terceiro no (2 nos): o alvo e o suspeito. */
        SUSPEITO("suspeito"),
        /** Suspeito no teto e o logout veio de outro no: os nos diferentes do que confirmou e do suspeito. */
        SAUDAVEIS("saudaveis"),
        /** Suspeito no teto e o logout veio dele: o alvo e um no do outro lado (o menor indice diferente dele). */
        LADO_OPOSTO("lado-oposto"),
        /** Sem suspeito no teto: todos os nos diferentes do que confirmou. */
        TODOS("todos");

        private final String rotulo;

        MotivoAlvo(String rotulo) {
            this.rotulo = rotulo;
        }

        String rotulo() {
            return rotulo;
        }
    }

    /**
     * Desfecho de um (sid, alvo). {@code FIM_PARTICAO} so no modo enxuto: o suspeito que motivou o item deixou de ser
     * identificado antes de o alvo ler INVALID.
     */
    enum Desfecho { JA_INVALIDA, REGRAVADA, AUSENTE, RECUSADA, PRAZO, FIM_PARTICAO }

    /** Modo da regravacao ({@code --controller-regravar-modo}). */
    enum Modo {
        /** Padrao: todo logout em CONSERVADOR, pelo outro lado do corte. */
        COMPLETA("completa"),
        /** So logouts do suspeito, so com suspeito identificado, alvo = os saudaveis. */
        ENXUTA("enxuta");

        private final String rotulo;

        Modo(String rotulo) {
            this.rotulo = rotulo;
        }

        String rotulo() {
            return rotulo;
        }

        /** O modo do rotulo ({@code completa} ou {@code enxuta}). */
        static Modo de(String rotulo) {
            for (Modo m : values()) {
                if (m.rotulo.equals(rotulo)) {
                    return m;
                }
            }
            throw new IllegalArgumentException("modo da regravacao desconhecido: " + rotulo
                    + " (use completa ou enxuta)");
        }
    }

    /** Alvos de um logout e o motivo. */
    record Alvos(List<Integer> indices, MotivoAlvo motivo) {
        Alvos {
            indices = List.copyOf(indices);
        }
    }

    /**
     * Alvos do logout confirmado pelo no {@code noLogout} (funcao pura).
     *
     * @param noLogout indice do no que confirmou, ou -1 se desconhecido (rotulo fora de {@code --servers})
     * @param suspeito indice do suspeito com a defasagem no teto, ou -1 sem ele
     * @param nos      numero de nos
     */
    static Alvos alvos(int noLogout, int suspeito, int nos) {
        if (suspeito >= 0 && suspeito < nos) {
            if (noLogout == suspeito) {
                for (int i = 0; i < nos; i++) {
                    if (i != suspeito) {
                        return new Alvos(List.of(i), MotivoAlvo.LADO_OPOSTO);
                    }
                }
                return new Alvos(List.of(), MotivoAlvo.LADO_OPOSTO);
            }
            List<Integer> s = new ArrayList<>(nos);
            for (int i = 0; i < nos; i++) {
                if (i != noLogout && i != suspeito) {
                    s.add(i);
                }
            }
            return s.isEmpty() ? new Alvos(List.of(suspeito), MotivoAlvo.SUSPEITO) : new Alvos(s, MotivoAlvo.SAUDAVEIS);
        }
        List<Integer> l = new ArrayList<>(nos);
        for (int i = 0; i < nos; i++) {
            if (i != noLogout) {
                l.add(i);
            }
        }
        return new Alvos(l, MotivoAlvo.TODOS);
    }

    /**
     * Alvos do modo enxuto (funcao pura): todos os nos diferentes do suspeito, motivo {@code lado-oposto} (o
     * logout veio do suspeito). Sem suspeito valido, nenhum alvo.
     *
     * @param suspeito indice do suspeito identificado (o no que confirmou o logout)
     * @param nos      numero de nos
     */
    static Alvos alvosEnxuta(int suspeito, int nos) {
        List<Integer> l = new ArrayList<>(nos);
        if (suspeito >= 0 && suspeito < nos) {
            for (int i = 0; i < nos; i++) {
                if (i != suspeito) {
                    l.add(i);
                }
            }
        }
        return new Alvos(l, MotivoAlvo.LADO_OPOSTO);
    }

    /**
     * Clientes presos a cada no, na ordem de {@code --servers}.
     *
     * @param rotulos  {@code host:porta} de cada no ({@code --servers}, o mesmo rotulo da coluna {@code replica})
     * @param armazens cache de sessoes do perfil, um por no
     * @param fechar   fecha os clientes (idempotente o bastante para o encerramento)
     */
    record Clientes(List<String> rotulos, List<ArmazemVersionado<SessionState>> armazens, Runnable fechar) {
        Clientes {
            rotulos = List.copyOf(rotulos);
            armazens = List.copyOf(armazens);
            Objects.requireNonNull(fechar, "fechar");
            if (rotulos.size() != armazens.size() || rotulos.isEmpty()) {
                throw new IllegalArgumentException("um armazem por rotulo: " + rotulos.size() + " rotulos, "
                        + armazens.size() + " armazens");
            }
        }
    }

    /**
     * Configuracao do cliente da regravacao preso ao no {@code no}: a dos servidores de aplicacao fixados do S3 (BASIC,
     * um servidor, {@code --hotrod-timeout-ms} de socket e de conexao), com {@code max_retries} =
     * {@value #RETENTATIVAS_HOTROD}. Assim uma chamada presa custa um prazo so, e nao
     * {@code (1 + --hotrod-retries)} prazos.
     */
    static Configuration configuracaoCliente(S3Clientes.HostPort no, Cli cli) {
        return S3Clientes.configuracaoPinned(no, cli.usuario, cli.senha, cli.s3, RETENTATIVAS_HOTROD);
    }

    /**
     * Clientes de producao: um {@link RemoteCacheManager} por no de {@code --servers} ({@link #configuracaoCliente}),
     * sobre o cache de sessoes do perfil. Clientes proprios, como os do canal canario: abrem e fecham com o
     * controlador, que abre antes dos clientes do S3 e fecha depois deles, e nao disputam a fila de conexoes dos
     * servidores de aplicacao.
     *
     * @throws IllegalStateException o cache nao existe num no (os ja abertos sao fechados)
     */
    static Clientes abrirClientes(Cli cli) {
        List<S3Clientes.HostPort> nos = S3Clientes.servidores(cli.servidores);
        List<RemoteCacheManager> rcms = new ArrayList<>();
        List<ArmazemVersionado<SessionState>> armazens = new ArrayList<>();
        List<String> rotulos = new ArrayList<>();
        try {
            for (S3Clientes.HostPort no : nos) {
                RemoteCacheManager rcm = new RemoteCacheManager(configuracaoCliente(no, cli));
                rcms.add(rcm);
                RemoteCache<String, SessionState> cache = rcm.getCache(cli.replicacao.cacheSessoes());
                if (cache == null) {
                    throw new IllegalStateException("regravacao do logout: cache " + cli.replicacao.cacheSessoes()
                            + " inexistente em " + no);
                }
                armazens.add(ArmazemVersionado.de(cache));
                rotulos.add(no.toString());
            }
        } catch (RuntimeException e) {
            fecharTodos(rcms);
            throw e;
        }
        return new Clientes(rotulos, armazens, () -> fecharTodos(rcms));
    }

    private static void fecharTodos(List<RemoteCacheManager> rcms) {
        for (RemoteCacheManager r : rcms) {
            try {
                r.stop();
            } catch (RuntimeException ignorada) {
                // encerramento: melhor esforco
            }
        }
    }

    // ------------------------------------------------------------------ estado

    private record Logout(String sid, int no, String rotuloNo, long tNs) {
    }

    /**
     * Um (sid, alvo). Campos mutaveis so sob {@link #trava}. Fora da fila enquanto uma thread faz a tentativa dele (so
     * ela o devolve), entao nunca ha duas tentativas do mesmo item ao mesmo tempo.
     */
    private static final class Item {
        final long seq;
        final String sid;
        final int noLogout;
        final String rotuloNoLogout;
        final long tLogoutNs;
        final Origem origem;
        final int alvo;
        final MotivoAlvo motivo;
        final long tEnfileiradaNs;
        int tentativas;
        Desfecho desfecho;
        long tDesfechoNs;
        String lidoPrimeiro;
        String lidoFinal;
        boolean escritaAceita;
        long proximaNs;
        /** Diagnostico: ns dentro das chamadas Hot Rod, inicio da primeira escrita, escritas aceitas. */
        long nsEmChamadas;
        Long tPrimeiraEscritaNs;
        int escritasAceitas;
        /** Modo enxuto: o suspeito deixou de ser identificado com o item em curso numa thread (sai no fim dela). */
        boolean fimParticaoPendente;

        Item(long seq, Logout l, Origem origem, int alvo, MotivoAlvo motivo, long tEnfileiradaNs) {
            this.seq = seq;
            this.sid = l.sid();
            this.noLogout = l.no();
            this.rotuloNoLogout = l.rotuloNo();
            this.tLogoutNs = l.tNs();
            this.origem = origem;
            this.alvo = alvo;
            this.motivo = motivo;
            this.tEnfileiradaNs = tEnfileiradaNs;
            this.proximaNs = tEnfileiradaNs;
        }
    }

    /**
     * Uma linha do CSV (copia imutavel, para os testes e a gravacao).
     *
     * @param nsEmChamadas       soma do tempo dentro das chamadas Hot Rod do item (sai em ms, 3 casas)
     * @param tPrimeiraEscritaNs inicio da primeira substituicao condicional tentada, ou {@code null} se nunca escreveu
     * @param escritasAceitas    substituicoes condicionais aceitas deste item
     */
    record Linha(String sid, String noLogout, long tLogoutNs, String origem, String alvo, String motivoAlvo,
                 long tEnfileiradaNs, int tentativas, Desfecho desfecho, Long tDesfechoNs, String lidoPrimeiro,
                 String lidoFinal, long nsEmChamadas, Long tPrimeiraEscritaNs, int escritasAceitas) {

        String paraCsv() {
            return String.join(",", campo(sid), campo(noLogout), Long.toString(tLogoutNs), origem, campo(alvo),
                    motivoAlvo, Long.toString(tEnfileiradaNs), Integer.toString(tentativas),
                    desfecho == null ? "" : desfecho.name(), tDesfechoNs == null ? "" : Long.toString(tDesfechoNs),
                    lidoPrimeiro == null ? "" : lidoPrimeiro, lidoFinal == null ? "" : lidoFinal, ms(nsEmChamadas),
                    tPrimeiraEscritaNs == null ? "" : Long.toString(tPrimeiraEscritaNs),
                    Integer.toString(escritasAceitas));
        }
    }

    /** ns em ms com 3 casas (ponto decimal). */
    static String ms(long ns) {
        return String.format(Locale.ROOT, "%.3f", ns / 1e6);
    }

    private static final Comparator<Item> ORDEM = Comparator.comparingLong((Item i) -> i.proximaNs)
            .thenComparingLong(i -> i.seq);

    private final List<String> rotulos;
    private final List<String> rotulosSuspeito;
    private final List<ArmazemVersionado<SessionState>> armazens;
    private final long retroativaMs;
    private final long retroativaNs;
    private final long periodoMs;
    private final long periodoNs;
    private final int capacidade;
    private final LongSupplier tempo;
    private final Clock parede;
    private final Runnable fecharClientes;
    private final Modo modo;

    private final Object trava = new Object();
    // sob trava
    private boolean conservador;
    private int suspeito = -1;
    private boolean encerrada;
    private final ArrayDeque<Logout> buffer = new ArrayDeque<>();
    private final List<Item> todas = new ArrayList<>();
    private long seq;
    private int vivos;
    private long logoutsConfirmados;
    private long logoutsAlerta;
    private long logoutsRetroativa;
    private long logoutsAposEncerramento;
    private long retroativaDescartadas;
    private long transbordo;
    private long transicoesConservador;
    private long tentativas;
    private long leituras;
    private long escritas;
    private long escritasAceitas;
    private long errosLaco;
    private long nsEmChamadasTotal;
    /**
     * Modo enxuto: janela aberta (CONSERVADOR e suspeito identificado), aberturas, fechamentos e logouts de outro no
     * com a janela aberta.
     */
    private boolean janelaAberta;
    private long aberturasJanela;
    private long fechamentosJanela;
    private long logoutsForaDoSuspeito;
    /** Itens esperando a proxima tentativa, por instante devido (sob {@link #trava}; o item em curso fica fora). */
    private final PriorityQueue<Item> fila = new PriorityQueue<>(ORDEM);
    private final List<Thread> threads = new ArrayList<>();

    /**
     * @param rotulos         {@code host:porta} de cada no, na ordem de {@code --servers} (rotulo do no que confirmou e
     *                        do alvo, o mesmo da coluna {@code replica} do CSV de eventos)
     * @param rotulosSuspeito rotulo de cada no na sonda de defasagem ({@code --controller-admin}, mesma ordem), para
     *                        achar o indice do {@code no_suspeito}
     * @param armazens        cache de sessoes de cada no, por um cliente preso a ele (mesma ordem)
     * @param retroativaMs    janela retroativa (&gt;= 0; 0 = sem <i>buffer</i>)
     * @param periodoMs       intervalo entre tentativas (&gt; 0)
     * @param capacidade      itens vivos e tamanho do <i>buffer</i> (&gt; 0)
     * @param tempo           relogio dos {@code end_ns} (epoch-ns)
     * @param parede          relogio do {@code atualizadaEm} da sessao regravada
     * @param fecharClientes  fecha os clientes no encerramento
     */
    RegravacaoLogout(List<String> rotulos, List<String> rotulosSuspeito, List<ArmazemVersionado<SessionState>> armazens,
                     long retroativaMs, long periodoMs, int capacidade, LongSupplier tempo, Clock parede,
                     Runnable fecharClientes) {
        this(rotulos, rotulosSuspeito, armazens, retroativaMs, periodoMs, capacidade, tempo, parede, fecharClientes,
                Modo.COMPLETA);
    }

    /**
     * Como o construtor de cima, com o modo dado.
     *
     * @param modo {@link Modo#COMPLETA} ou {@link Modo#ENXUTA}
     */
    RegravacaoLogout(List<String> rotulos, List<String> rotulosSuspeito, List<ArmazemVersionado<SessionState>> armazens,
                     long retroativaMs, long periodoMs, int capacidade, LongSupplier tempo, Clock parede,
                     Runnable fecharClientes, Modo modo) {
        this.modo = Objects.requireNonNull(modo, "modo");
        this.rotulos = List.copyOf(rotulos);
        this.rotulosSuspeito = List.copyOf(rotulosSuspeito);
        this.armazens = List.copyOf(armazens);
        if (this.rotulos.isEmpty() || this.rotulos.size() != this.armazens.size()
                || this.rotulos.size() != this.rotulosSuspeito.size()) {
            throw new IllegalArgumentException("um rotulo, um rotulo da sonda e um armazem por no: " + rotulos.size()
                    + ", " + rotulosSuspeito.size() + ", " + armazens.size());
        }
        if (retroativaMs < 0) {
            throw new IllegalArgumentException("retroativa_ms deve ser >= 0: " + retroativaMs);
        }
        if (periodoMs <= 0) {
            throw new IllegalArgumentException("periodo_ms deve ser > 0: " + periodoMs);
        }
        if (capacidade <= 0) {
            throw new IllegalArgumentException("capacidade deve ser > 0: " + capacidade);
        }
        this.retroativaMs = retroativaMs;
        this.retroativaNs = TimeUnit.MILLISECONDS.toNanos(retroativaMs);
        this.periodoMs = periodoMs;
        this.periodoNs = TimeUnit.MILLISECONDS.toNanos(periodoMs);
        this.capacidade = capacidade;
        this.tempo = Objects.requireNonNull(tempo, "tempo");
        this.parede = Objects.requireNonNull(parede, "parede");
        this.fecharClientes = Objects.requireNonNull(fecharClientes, "fecharClientes");
    }

    /** Com os clientes dados, a capacidade e o periodo padrao e o relogio de parede do sistema. */
    RegravacaoLogout(Clientes clientes, List<String> rotulosSuspeito, long retroativaMs, LongSupplier tempo) {
        this(clientes, rotulosSuspeito, retroativaMs, tempo, Modo.COMPLETA);
    }

    /** Com os clientes dados e o modo, a capacidade e o periodo padrao e o relogio de parede do sistema. */
    RegravacaoLogout(Clientes clientes, List<String> rotulosSuspeito, long retroativaMs, LongSupplier tempo, Modo modo) {
        this(clientes.rotulos(), rotulosSuspeito, clientes.armazens(), retroativaMs, PERIODO_PADRAO_MS,
                CAPACIDADE_PADRAO, tempo, Clock.systemUTC(), clientes.fechar(), modo);
    }

    Modo modo() {
        return modo;
    }

    long retroativaMs() {
        return retroativaMs;
    }

    long periodoMs() {
        return periodoMs;
    }

    /** Indice do no de rotulo {@code replica} ({@code --servers}), ou -1. */
    int indiceDo(String replica) {
        return replica == null ? -1 : rotulos.indexOf(replica);
    }

    private int indiceDoSuspeito(String rotulo) {
        int i = rotulosSuspeito.indexOf(rotulo);
        return i >= 0 ? i : rotulos.indexOf(rotulo);
    }

    // ------------------------------------------------------------------ entradas

    /**
     * Decisao processada pelo laco (thread do laco). Guarda o suspeito no teto e o perfil; na transicao NORMAL para
     * CONSERVADOR enfileira os logouts do <i>buffer</i> com {@code t_logout >= agoraNs - retroativa_ms} (origem
     * {@code retroativa}) e esvazia o <i>buffer</i>; na volta a NORMAL (R4) o <i>buffer</i> recomeca.
     *
     * @param conservadorAgora perfil da decisao e CONSERVADOR
     * @param suspeitoNoTeto   rotulo do {@code no_suspeito} da janela se {@code lag_max_ms >= teto}, senao {@code null}
     * @param agoraNs          instante do processamento da janela (relogio dos {@code end_ns})
     */
    void aoDecidir(boolean conservadorAgora, String suspeitoNoTeto, long agoraNs) {
        synchronized (trava) {
            if (encerrada) {
                return;
            }
            if (modo == Modo.ENXUTA) {
                aoDecidirEnxuta(conservadorAgora, suspeitoNoTeto == null ? -1 : indiceDoSuspeito(suspeitoNoTeto),
                        agoraNs);
                return;
            }
            suspeito = suspeitoNoTeto == null ? -1 : indiceDoSuspeito(suspeitoNoTeto);
            if (conservadorAgora && !conservador) {
                conservador = true;
                transicoesConservador++;
                long corte = agoraNs - retroativaNs;
                for (Logout l : buffer) {
                    if (l.tNs() >= corte) {
                        logoutsRetroativa++;
                        enfileirar(l, Origem.RETROATIVA, agoraNs);
                    }
                }
                buffer.clear();
            } else if (!conservadorAgora && conservador) {
                conservador = false;
            }
        }
    }

    /**
     * Modo enxuto, sob {@link #trava}: troca de suspeito encerra os itens do anterior ({@code FIM_PARTICAO}); a
     * abertura da janela (CONSERVADOR e suspeito identificado) enfileira os logouts do <i>buffer</i> confirmados pelo
     * suspeito nos ultimos {@code retroativa_ms} e esvazia o <i>buffer</i>.
     *
     * @param novoSuspeito indice do suspeito no teto desta decisao, ou -1
     */
    private void aoDecidirEnxuta(boolean conservadorAgora, int novoSuspeito, long agoraNs) {
        if (conservadorAgora && !conservador) {
            transicoesConservador++;
        }
        conservador = conservadorAgora;
        boolean trocou = novoSuspeito != suspeito;
        if (trocou) {
            encerrarItensForaDo(novoSuspeito, agoraNs);
            suspeito = novoSuspeito;
        }
        boolean aberta = conservador && suspeito >= 0 && suspeito < rotulos.size();
        if (janelaAberta && (!aberta || trocou)) {
            fechamentosJanela++; // a janela do suspeito anterior fecha (some, troca, ou o perfil sai de CONSERVADOR)
        }
        if (aberta && (!janelaAberta || trocou)) {
            aberturasJanela++;
            long corte = agoraNs - retroativaNs;
            for (Logout l : buffer) {
                if (l.no() == suspeito && l.tNs() >= corte) {
                    logoutsRetroativa++;
                    enfileirar(l, Origem.RETROATIVA, agoraNs);
                }
            }
            buffer.clear();
        }
        janelaAberta = aberta;
    }

    /**
     * Modo enxuto, sob {@link #trava}: fim da particao para os itens nao terminais de outro suspeito. Na fila, saem
     * agora; em curso numa thread, ficam marcados e saem no fim da tentativa ({@link #processar}).
     */
    private void encerrarItensForaDo(int novoSuspeito, long agoraNs) {
        for (Item it : todas) {
            if (it.desfecho != null || it.noLogout == novoSuspeito) {
                continue;
            }
            if (fila.remove(it)) {
                it.desfecho = Desfecho.FIM_PARTICAO;
                it.tDesfechoNs = agoraNs;
                vivos--;
            } else {
                it.fimParticaoPendente = true;
            }
        }
    }

    /**
     * Logout confirmado (thread do servidor de aplicacao). Em CONSERVADOR enfileira na hora (origem {@code alerta});
     * em NORMAL guarda no <i>buffer</i> da janela retroativa.
     *
     * @param no       indice do no que confirmou ({@link #indiceDo}), ou -1
     * @param rotuloNo rotulo do no que confirmou (a {@code replica} do {@link SessionOps})
     * @param tNs      {@code end_ns} do evento {@code Logout}
     */
    void logoutConfirmado(String sid, int no, String rotuloNo, long tNs) {
        Objects.requireNonNull(sid, "sid");
        synchronized (trava) {
            if (encerrada) {
                logoutsAposEncerramento++;
                return;
            }
            logoutsConfirmados++;
            Logout l = new Logout(sid, no, rotuloNo, tNs);
            long agora = tempo.getAsLong();
            if (modo == Modo.ENXUTA) {
                if (janelaAberta && no == suspeito) {
                    logoutsAlerta++;
                    enfileirar(l, Origem.ALERTA, agora);
                    return;
                }
                if (janelaAberta) {
                    logoutsForaDoSuspeito++;
                }
                guardarNoBuffer(l, agora);
                return;
            }
            if (conservador) {
                logoutsAlerta++;
                enfileirar(l, Origem.ALERTA, agora);
                return;
            }
            guardarNoBuffer(l, agora);
        }
    }

    /** Sob {@link #trava}: o logout vai ao <i>buffer</i> da janela retroativa (o mais antigo sai acima da capacidade). */
    private void guardarNoBuffer(Logout l, long agora) {
        if (retroativaNs == 0) {
            return;
        }
        long corte = agora - retroativaNs;
        while (!buffer.isEmpty() && buffer.peekFirst().tNs() < corte) {
            buffer.pollFirst();
        }
        buffer.addLast(l);
        if (buffer.size() > capacidade) {
            buffer.pollFirst();
            retroativaDescartadas++;
        }
    }

    /** Sob {@link #trava}: um item por alvo, com o suspeito corrente; acima da capacidade, transbordo. */
    private void enfileirar(Logout l, Origem origem, long agoraNs) {
        Alvos a = modo == Modo.ENXUTA ? alvosEnxuta(suspeito, rotulos.size())
                : alvos(l.no(), suspeito, rotulos.size());
        for (int alvo : a.indices()) {
            if (vivos >= capacidade) {
                transbordo++;
                continue;
            }
            Item it = new Item(seq++, l, origem, alvo, a.motivo(), agoraNs);
            todas.add(it);
            vivos++;
            fila.add(it);
        }
        trava.notifyAll(); // as threads que esperam acordam para o item novo
    }

    // ------------------------------------------------------------------ execucao

    /** Inicia as {@value #THREADS} threads daemon {@value #PREFIXO_THREAD}{@code <k>} ({@code k} de 0 a 7). */
    synchronized void iniciar() {
        if (!threads.isEmpty()) {
            throw new IllegalStateException("regravacao ja iniciada");
        }
        for (int k = 0; k < THREADS; k++) {
            Thread t = new Thread(this::laco, PREFIXO_THREAD + k);
            t.setDaemon(true);
            threads.add(t);
        }
        threads.forEach(Thread::start);
    }

    /** Uma thread: tira o item devido mais antigo, faz a tentativa fora da trava e o devolve (ou termina). */
    private void laco() {
        while (true) {
            Item it;
            synchronized (trava) {
                while (true) {
                    if (encerrada) {
                        return;
                    }
                    long agora = tempo.getAsLong();
                    it = tomarDevido(agora);
                    if (it != null) {
                        break;
                    }
                    Item p = fila.peek();
                    long espera = p == null ? PASSO_MAX_NS : Math.min(PASSO_MAX_NS, p.proximaNs - agora);
                    try {
                        TimeUnit.NANOSECONDS.timedWait(trava, Math.max(1L, espera));
                    } catch (InterruptedException e) {
                        return;
                    }
                }
            }
            try {
                processar(it);
            } catch (RuntimeException e) {
                synchronized (trava) {
                    errosLaco++; // a thread nunca morre por uma tentativa; o item fica fora da fila e sai PRAZO
                }
            }
        }
    }

    /** Sob {@link #trava}: tira da fila o item devido ate {@code agoraNs} mais antigo, ou {@code null}. */
    private Item tomarDevido(long agoraNs) {
        Item p = fila.peek();
        if (p == null || p.proximaNs > agoraNs) {
            return null;
        }
        return fila.poll();
    }

    /**
     * Uma rodada na thread de quem chama (os testes chamam direto, sem as threads): uma tentativa de cada item devido
     * ate o instante do inicio da rodada, em ordem de instante devido.
     *
     * @return tentativas feitas
     */
    int rodada() {
        long agora = tempo.getAsLong();
        int feitas = 0;
        while (true) {
            Item it;
            synchronized (trava) {
                if (encerrada) {
                    return feitas;
                }
                it = tomarDevido(agora);
            }
            if (it == null) {
                return feitas;
            }
            processar(it);
            feitas++;
        }
    }

    /**
     * Uma tentativa do item ja fora da fila; depois, sob a trava, aplica o resultado e devolve o item a fila para
     * {@code periodo_ms} depois do fim desta tentativa (ou o deixa terminal). Depois do encerramento, o resultado e
     * descartado.
     */
    private void processar(Item it) {
        boolean escritaAntes;
        synchronized (trava) {
            if (encerrada || it.desfecho != null) {
                return;
            }
            if (it.fimParticaoPendente) {
                // modo enxuto: o suspeito deixou de ser identificado entre a retirada da fila e esta tentativa
                it.desfecho = Desfecho.FIM_PARTICAO;
                it.tDesfechoNs = tempo.getAsLong();
                vivos--;
                return;
            }
            escritaAntes = it.escritaAceita;
        }
        Tentativa t = tentativa(armazens.get(it.alvo), it.sid, escritaAntes, parede, tempo);
        long fim = tempo.getAsLong();
        synchronized (trava) {
            if (encerrada) {
                return; // a linha ja saiu como PRAZO; o resultado desta tentativa e descartado
            }
            it.tentativas++;
            tentativas++;
            leituras += t.leituras();
            escritas += t.escritas();
            it.nsEmChamadas += t.nsEmChamadas();
            nsEmChamadasTotal += t.nsEmChamadas();
            if (it.tPrimeiraEscritaNs == null && t.tInicioEscritaNs() != null) {
                it.tPrimeiraEscritaNs = t.tInicioEscritaNs();
            }
            if (t.escritaAceita()) {
                escritasAceitas++;
                it.escritasAceitas++;
                it.escritaAceita = true;
            }
            if (it.lidoPrimeiro == null) {
                it.lidoPrimeiro = t.lidoPrimeiro();
            }
            it.lidoFinal = t.lidoFinal();
            if (t.desfecho() != null) {
                it.desfecho = t.desfecho();
                it.tDesfechoNs = fim;
                vivos--;
                return;
            }
            if (it.fimParticaoPendente) {
                // modo enxuto: o suspeito deixou de ser identificado durante esta tentativa, que nao terminou o item
                it.desfecho = Desfecho.FIM_PARTICAO;
                it.tDesfechoNs = fim;
                vivos--;
                return;
            }
            it.proximaNs = fim + periodoNs;
            fila.add(it);
            trava.notifyAll();
        }
    }

    /**
     * Resultado de uma tentativa.
     *
     * @param desfecho      terminal, ou {@code null} = tentar de novo
     * @param lidoPrimeiro  estado da primeira leitura desta tentativa
     * @param lidoFinal     estado da ultima leitura desta tentativa
     * @param escritaAceita a substituicao condicional desta tentativa foi aceita
     * @param nsEmChamadas  ns dentro das chamadas Hot Rod desta tentativa (leitura, escrita e releitura)
     * @param tInicioEscritaNs inicio da substituicao condicional desta tentativa, ou {@code null} sem escrita
     */
    record Tentativa(Desfecho desfecho, String lidoPrimeiro, String lidoFinal, boolean escritaAceita, int leituras,
                     int escritas, long nsEmChamadas, Long tInicioEscritaNs) {
    }

    private record Leitura(String estado, ArmazemVersionado.Versionado<SessionState> versionado) {
    }

    private static Leitura ler(ArmazemVersionado<SessionState> a, String sid) {
        try {
            ArmazemVersionado.Versionado<SessionState> v = a.lerComVersao(sid);
            if (v == null) {
                return new Leitura(LIDO_AUSENTE, null);
            }
            return new Leitura(v.valor().estado() == SessionState.Estado.VALID ? LIDO_VALID : LIDO_INVALID, v);
        } catch (RuntimeException e) {
            return new Leitura(ClassificadorDeErro.indisponivel(e) ? LIDO_RECUSADA : LIDO_ERRO, null);
        }
    }

    /**
     * Uma tentativa sobre o armazem do alvo (sem estado; testada com armazem falso). So escreve depois de ler VALID, e
     * so pela versao lida. O tempo de cada chamada Hot Rod e medido em {@code tempo}.
     *
     * @param escritaAntes uma escrita anterior deste (sid, alvo) foi aceita (INVALID agora conta como REGRAVADA)
     */
    static Tentativa tentativa(ArmazemVersionado<SessionState> a, String sid, boolean escritaAntes, Clock parede,
                               LongSupplier tempo) {
        long t0 = tempo.getAsLong();
        Leitura l1 = ler(a, sid);
        long ns = tempo.getAsLong() - t0;
        switch (l1.estado()) {
            case LIDO_RECUSADA:
                return new Tentativa(Desfecho.RECUSADA, LIDO_RECUSADA, LIDO_RECUSADA, false, 1, 0, ns, null);
            case LIDO_ERRO:
                return new Tentativa(null, LIDO_ERRO, LIDO_ERRO, false, 1, 0, ns, null);
            case LIDO_AUSENTE:
                return new Tentativa(Desfecho.AUSENTE, LIDO_AUSENTE, LIDO_AUSENTE, false, 1, 0, ns, null);
            case LIDO_INVALID:
                // I4: o motivo de uma sessao INVALID nunca e trocado; nada e escrito
                return new Tentativa(escritaAntes ? Desfecho.REGRAVADA : Desfecho.JA_INVALIDA, LIDO_INVALID,
                        LIDO_INVALID, false, 1, 0, ns, null);
            default:
                break;
        }
        ArmazemVersionado.Versionado<SessionState> v = l1.versionado();
        // a mesma forma do logout (SessionOps.invalidarCondicional): mesmo id, identidade e criadaEm, versao + 1
        SessionState nova = v.valor().invalidar(SessionState.Motivo.LOGOUT, Instant.now(parede));
        boolean aceita;
        long tEscrita = tempo.getAsLong();
        try {
            aceita = a.substituirSeVersao(sid, nova, v.versao());
        } catch (RuntimeException e) {
            ns += tempo.getAsLong() - tEscrita;
            if (ClassificadorDeErro.indisponivel(e)) {
                return new Tentativa(Desfecho.RECUSADA, LIDO_VALID, LIDO_VALID, false, 1, 1, ns, tEscrita);
            }
            return new Tentativa(null, LIDO_VALID, LIDO_VALID, false, 1, 1, ns, tEscrita);
        }
        ns += tempo.getAsLong() - tEscrita;
        if (!aceita) {
            // a versao mudou: a proxima tentativa rele
            return new Tentativa(null, LIDO_VALID, LIDO_VALID, false, 1, 1, ns, tEscrita);
        }
        long t2 = tempo.getAsLong();
        Leitura l2 = ler(a, sid);
        ns += tempo.getAsLong() - t2;
        Desfecho d = switch (l2.estado()) {
            case LIDO_INVALID -> Desfecho.REGRAVADA;
            case LIDO_RECUSADA -> Desfecho.RECUSADA;
            case LIDO_AUSENTE -> Desfecho.AUSENTE;
            default -> null; // VALID (a escrita ainda nao aparece no alvo) ou ERRO: tentar de novo
        };
        return new Tentativa(d, LIDO_VALID, l2.estado(), true, 2, 1, ns, tEscrita);
    }

    // ------------------------------------------------------------------ encerramento e saida

    /**
     * Fim da carga: todo item nao terminal (na fila ou em curso) vira {@code PRAZO} agora; as threads param (o resultado
     * de uma tentativa em curso e descartado) e os clientes fecham; a espera pelas threads e de no maximo
     * {@value #ESPERA_FIM_MS} ms no total. Idempotente.
     */
    @Override
    public void close() {
        List<Thread> ts;
        synchronized (trava) {
            if (encerrada) {
                return;
            }
            encerrada = true;
            long agora = tempo.getAsLong();
            for (Item it : todas) {
                if (it.desfecho == null) {
                    it.desfecho = Desfecho.PRAZO;
                    it.tDesfechoNs = agora;
                }
            }
            vivos = 0;
            fila.clear();
            buffer.clear();
            trava.notifyAll();
        }
        synchronized (this) {
            ts = List.copyOf(threads);
        }
        ts.forEach(Thread::interrupt);
        try {
            fecharClientes.run(); // uma chamada Hot Rod em curso falha e a thread sai
        } catch (RuntimeException ignorada) {
            // encerramento: melhor esforco
        }
        long limite = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(ESPERA_FIM_MS);
        for (Thread t : ts) {
            long resta = limite - System.nanoTime();
            if (t == Thread.currentThread() || resta <= 0) {
                continue;
            }
            try {
                TimeUnit.NANOSECONDS.timedJoin(t, resta);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                return;
            }
        }
    }

    /** Threads da regravacao iniciadas (testes). */
    List<Thread> threads() {
        synchronized (this) {
            return List.copyOf(threads);
        }
    }

    /** Copia das linhas, na ordem de enfileiramento. */
    List<Linha> linhas() {
        synchronized (trava) {
            List<Linha> l = new ArrayList<>(todas.size());
            for (Item it : todas) {
                l.add(new Linha(it.sid, it.noLogout >= 0 ? rotulos.get(it.noLogout) : it.rotuloNoLogout,
                        it.tLogoutNs, it.origem.rotulo(), rotulos.get(it.alvo), it.motivo.rotulo(), it.tEnfileiradaNs,
                        it.tentativas, it.desfecho, it.desfecho == null ? null : it.tDesfechoNs, it.lidoPrimeiro,
                        it.lidoFinal, it.nsEmChamadas, it.tPrimeiraEscritaNs, it.escritasAceitas));
            }
            return l;
        }
    }

    /**
     * Contadores do objeto {@code regravacao} do {@code fim} do {@code decisoes} 1.5, nesta ordem. Por desfecho, os
     * itens com cada desfecho ate agora (depois do {@link #close()}, todos terminais: {@code itens} = soma dos cinco).
     * No modo enxuto entram no fim {@code fim_particao} (e {@code itens} = soma dos seis),
     * {@code logouts_fora_do_suspeito}, {@code aberturas_janela} e {@code fechamentos_janela}.
     */
    Map<String, Long> contadores() {
        synchronized (trava) {
            long[] por = new long[Desfecho.values().length];
            for (Item it : todas) {
                if (it.desfecho != null) {
                    por[it.desfecho.ordinal()]++;
                }
            }
            Map<String, Long> m = new LinkedHashMap<>();
            m.put("logouts_confirmados", logoutsConfirmados);
            m.put("logouts_alerta", logoutsAlerta);
            m.put("logouts_retroativa", logoutsRetroativa);
            m.put("itens", (long) todas.size());
            m.put("ja_invalida", por[Desfecho.JA_INVALIDA.ordinal()]);
            m.put("regravada", por[Desfecho.REGRAVADA.ordinal()]);
            m.put("ausente", por[Desfecho.AUSENTE.ordinal()]);
            m.put("recusada", por[Desfecho.RECUSADA.ordinal()]);
            m.put("prazo", por[Desfecho.PRAZO.ordinal()]);
            m.put("transbordo", transbordo);
            m.put("retroativa_descartadas", retroativaDescartadas);
            m.put("transicoes_conservador", transicoesConservador);
            m.put("tentativas", tentativas);
            m.put("leituras", leituras);
            m.put("escritas", escritas);
            m.put("escritas_aceitas", escritasAceitas);
            m.put("logouts_apos_encerramento", logoutsAposEncerramento);
            m.put("erros_laco", errosLaco);
            m.put("threads", (long) THREADS);
            if (modo == Modo.ENXUTA) {
                // modo enxuto, aditivo no fim: sem ele o objeto e o do modo completo, byte a byte
                m.put("fim_particao", por[Desfecho.FIM_PARTICAO.ordinal()]);
                m.put("logouts_fora_do_suspeito", logoutsForaDoSuspeito);
                m.put("aberturas_janela", aberturasJanela);
                m.put("fechamentos_janela", fechamentosJanela);
            }
            return m;
        }
    }

    /**
     * Soma de {@code ms_em_chamadas} de todos os itens (3 casas), o {@code ms_em_chamadas_total} do {@code fim}. Sem as
     * tentativas descartadas no encerramento.
     */
    double msEmChamadasTotal() {
        synchronized (trava) {
            return Math.round(nsEmChamadasTotal / 1_000.0) / 1_000.0;
        }
    }

    /** Grava {@code regravacoes-rep-NNN.csv}: {@link #CABECALHO} e uma linha por (sid, alvo). */
    void gravarCsv(Path destino) throws IOException {
        Path pai = destino.getParent();
        if (pai != null) {
            Files.createDirectories(pai);
        }
        List<Linha> ls = linhas();
        try (BufferedWriter w = Files.newBufferedWriter(destino, StandardCharsets.UTF_8)) {
            w.write(CABECALHO);
            w.newLine();
            for (Linha l : ls) {
                w.write(l.paraCsv());
                w.newLine();
            }
        }
    }

    /** Linha {@code Regravacao:} do stdout. */
    String linhaResumo() {
        Map<String, Long> c = contadores();
        StringBuilder sb = new StringBuilder("Regravacao: retroativa_ms=").append(retroativaMs)
                .append(" periodo_ms=").append(periodoMs);
        if (modo == Modo.ENXUTA) {
            sb.append(" modo=").append(modo.rotulo()); // so no modo enxuto
        }
        c.forEach((k, v) -> sb.append(' ').append(k).append('=').append(v));
        sb.append(" ms_em_chamadas_total=").append(String.format(Locale.ROOT, "%.3f", msEmChamadasTotal()));
        return sb.toString();
    }

    private static String campo(String s) {
        if (s == null) {
            return "";
        }
        if (s.indexOf(',') < 0 && s.indexOf('"') < 0 && s.indexOf('\n') < 0) {
            return s;
        }
        return "\"" + s.replace("\"", "\"\"") + "\"";
    }
}
