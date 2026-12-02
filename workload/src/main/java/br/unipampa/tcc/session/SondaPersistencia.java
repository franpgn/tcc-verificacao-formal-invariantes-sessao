package br.unipampa.tcc.session;

import java.io.BufferedWriter;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.PriorityQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.function.LongSupplier;

/**
 * Sonda de persistencia (instrumento, nao carga nem controlador). Vale em qualquer {@code --controller},
 * inclusive {@code off}, com {@code --scenario S3} no modo {@code pinned} e {@code --sonda-persistencia-ms <periodo>}
 * (desligada por padrao). Mede quanto tempo a copia VALID que revelou uma I1 continua sendo aceita pelo mesmo no.
 *
 * <ul>
 *   <li><b>Inicio.</b> Uma I1 registrada pelo auditor ou pela sonda de replay ({@link SessionOps.OuvinteDeI1}) abre
 *       um rastreio da sid, uma vez so (uma segunda I1 da mesma sid nao abre outro), no no cuja leitura deu VALID (o
 *       {@code replica} do servidor de aplicacao que leu). As I1 da varredura final e da convergencia nao entram: sao
 *       depois da carga.</li>
 *   <li><b>Leituras.</b> A cada {@code periodo} (do fim de uma leitura ao inicio da seguinte; a primeira um periodo
 *       depois da I1), um {@code get} da sid pelo cliente preso aquele no (o mesmo {@code RemoteCacheManager} do
 *       servidor de aplicacao, sem passar por {@link SessionOps}: nenhum evento no CSV, nenhuma latencia, nenhum
 *       auditor, nenhum aviso ao controlador). Termina na primeira leitura que nao der VALID: {@code INVALID} ou
 *       {@code NOT_FOUND}. Uma leitura que lanca conta em {@code erros} e o rastreio segue.</li>
 *   <li><b>Horizonte.</b> O mesmo da sonda tardia de replay: o rastreio acaba no fim do replay tardio (ou no fim da
 *       carga, sem a sonda de replay), antes de fechar os clientes do S3 ({@link #close()} em
 *       {@code WorkloadMain.executarS3}). O que ainda estiver aberto sai censurado: {@code AINDA_VALIDA} se a ultima
 *       leitura deu VALID (ou se nao houve leitura, como numa I1 vista no proprio replay tardio) e {@code ERRO} se a
 *       ultima leitura lancou. Uma leitura em curso no encerramento tem o resultado descartado.</li>
 * </ul>
 *
 * <p>Uma thread propria ({@value #NOME_THREAD}, fora dos prefixos do custo do controlador), leituras sincronas, uma por
 * vez. Saida: {@code persistencia-rep-NNN.csv} ({@link #CABECALHO}, uma linha por sid, na ordem das I1) e a linha
 * {@code Sonda persistencia:} do stdout.</p>
 */
final class SondaPersistencia implements AutoCloseable {

    static final String NOME_THREAD = "sonda-persistencia";
    /** Origem da deteccao (coluna {@code origem_deteccao}). */
    static final String ORIGEM_AUDITOR = "auditor";
    static final String ORIGEM_SONDA = InvariantAuditor.ORIGEM_SONDA;
    /** Teto de rastreios por execucao (seguranca de memoria; o que passa e contado). */
    static final int CAPACIDADE_PADRAO = 10_000;
    /** Espera maxima da thread sem leitura devida nem rastreio novo. */
    static final long PASSO_MAX_NS = 100_000_000L;
    /** Espera pela thread no encerramento. */
    static final long ESPERA_FIM_MS = 1_000L;

    static final String CABECALHO = "sid,no,t_primeira_violacao_ns,origem_deteccao,leituras,t_ultima_valida_ns,"
            + "t_primeira_nao_valida_ns,desfecho_final,erros";

    /** Desfecho de um rastreio (coluna {@code desfecho_final}). */
    enum Desfecho { INVALID, NOT_FOUND, AINDA_VALIDA, ERRO }

    private static final class Rastreio {
        final long seq;
        final String sid;
        final String no;
        final long tViolacaoNs;
        final String origem;
        int leituras;
        int erros;
        long tUltimaValidaNs;
        Long tPrimeiraNaoValidaNs;
        Desfecho desfecho;
        boolean ultimaComErro;
        long proximaNs;

        Rastreio(long seq, String sid, String no, long tViolacaoNs, String origem, long periodoNs) {
            this.seq = seq;
            this.sid = sid;
            this.no = no;
            this.tViolacaoNs = tViolacaoNs;
            this.origem = origem;
            this.tUltimaValidaNs = tViolacaoNs; // a leitura que revelou a I1 deu VALID
            this.proximaNs = tViolacaoNs + periodoNs;
        }
    }

    /** Uma linha do CSV (copia imutavel). */
    record Linha(String sid, String no, long tPrimeiraViolacaoNs, String origemDeteccao, int leituras,
                 long tUltimaValidaNs, Long tPrimeiraNaoValidaNs, Desfecho desfechoFinal, int erros) {

        String paraCsv() {
            return String.join(",", sid, no, Long.toString(tPrimeiraViolacaoNs), origemDeteccao,
                    Integer.toString(leituras), Long.toString(tUltimaValidaNs),
                    tPrimeiraNaoValidaNs == null ? "" : Long.toString(tPrimeiraNaoValidaNs),
                    desfechoFinal == null ? "" : desfechoFinal.name(), Integer.toString(erros));
        }
    }

    private static final Comparator<Rastreio> ORDEM = Comparator.comparingLong((Rastreio r) -> r.proximaNs)
            .thenComparingLong(r -> r.seq);

    private final Map<String, Armazem<SessionState>> leitores;
    private final long periodoMs;
    private final long periodoNs;
    private final int capacidade;
    private final LongSupplier tempo;

    private final Object trava = new Object();
    // sob trava
    private final Map<String, Rastreio> porSid = new HashMap<>();
    private final List<Rastreio> todos = new ArrayList<>();
    private boolean encerrada;
    private long seq;
    private long violacoesI1;
    private long repetidas;
    private long descartadas;
    private long semLeitor;
    private long errosLaco;

    private final LinkedBlockingQueue<Rastreio> entrada = new LinkedBlockingQueue<>();
    private final PriorityQueue<Rastreio> fila = new PriorityQueue<>(ORDEM);
    private Thread thread;

    /**
     * @param leitores  cache de sessoes de cada no por um cliente preso a ele, pelo rotulo {@code host:porta} (a
     *                  {@code replica} dos servidores de aplicacao e do admin)
     * @param periodoMs {@code --sonda-persistencia-ms} (&gt; 0)
     * @param tempo     relogio dos {@code end_ns} (epoch-ns)
     */
    SondaPersistencia(Map<String, Armazem<SessionState>> leitores, long periodoMs, int capacidade, LongSupplier tempo) {
        this.leitores = Map.copyOf(leitores);
        if (periodoMs <= 0) {
            throw new IllegalArgumentException("--sonda-persistencia-ms deve ser > 0: " + periodoMs);
        }
        if (capacidade <= 0) {
            throw new IllegalArgumentException("capacidade deve ser > 0: " + capacidade);
        }
        this.periodoMs = periodoMs;
        this.periodoNs = TimeUnit.MILLISECONDS.toNanos(periodoMs);
        this.capacidade = capacidade;
        this.tempo = Objects.requireNonNull(tempo, "tempo");
    }

    SondaPersistencia(Map<String, Armazem<SessionState>> leitores, long periodoMs, LongSupplier tempo) {
        this(leitores, periodoMs, CAPACIDADE_PADRAO, tempo);
    }

    /**
     * {@link SessionOps.OuvinteDeI1}: abre o rastreio da sid no no {@code replica}, se ainda nao houver um.
     *
     * @param origem {@code null} = auditor; {@link InvariantAuditor#ORIGEM_SONDA} = sonda de replay
     */
    void violacaoI1(String sid, String replica, String origem) {
        Objects.requireNonNull(sid, "sid");
        long agora = tempo.getAsLong();
        synchronized (trava) {
            if (encerrada) {
                return;
            }
            violacoesI1++;
            if (porSid.containsKey(sid)) {
                repetidas++;
                return;
            }
            if (todos.size() >= capacidade) {
                descartadas++;
                return;
            }
            String o = InvariantAuditor.ORIGEM_SONDA.equals(origem) ? ORIGEM_SONDA : ORIGEM_AUDITOR;
            Rastreio r = new Rastreio(seq++, sid, replica == null ? "" : replica, agora, o, periodoNs);
            porSid.put(sid, r);
            todos.add(r);
            if (replica == null || !leitores.containsKey(replica)) {
                semLeitor++;
                r.desfecho = Desfecho.ERRO; // sem cliente para o no que leu: nada a reler
                return;
            }
            entrada.add(r);
        }
    }

    /** Inicia a thread daemon {@value #NOME_THREAD}. */
    synchronized void iniciar() {
        if (thread != null) {
            throw new IllegalStateException("sonda de persistencia ja iniciada");
        }
        Thread t = new Thread(this::laco, NOME_THREAD);
        t.setDaemon(true);
        thread = t;
        t.start();
    }

    private void laco() {
        while (!encerrada()) {
            try {
                rodada();
            } catch (RuntimeException e) {
                synchronized (trava) {
                    errosLaco++;
                }
            }
            long espera = PASSO_MAX_NS;
            Rastreio p = fila.peek();
            if (p != null) {
                espera = Math.min(espera, Math.max(0L, p.proximaNs - tempo.getAsLong()));
            }
            if (espera > 0) {
                try {
                    Rastreio chegou = entrada.poll(espera, TimeUnit.NANOSECONDS);
                    if (chegou != null) {
                        fila.add(chegou);
                    }
                } catch (InterruptedException e) {
                    return;
                }
            }
        }
    }

    private boolean encerrada() {
        synchronized (trava) {
            return encerrada;
        }
    }

    /**
     * Uma rodada (a thread chama sem parar; os testes chamam direto): uma leitura de cada rastreio devido ate o inicio
     * da rodada. Um rastreio que continua volta a fila para um periodo depois do fim da leitura.
     *
     * @return leituras feitas
     */
    int rodada() {
        Rastreio n;
        while ((n = entrada.poll()) != null) {
            fila.add(n);
        }
        int feitas = 0;
        long agora = tempo.getAsLong();
        while (!fila.isEmpty() && fila.peek().proximaNs <= agora) {
            if (encerrada()) {
                return feitas;
            }
            Rastreio r = fila.poll();
            boolean continua = ler(r);
            feitas++;
            if (continua) {
                r.proximaNs = tempo.getAsLong() + periodoNs;
                fila.add(r);
            }
        }
        return feitas;
    }

    /** Uma leitura; {@code true} = a sessao ainda e VALID (ou a leitura lancou) e o rastreio continua. */
    private boolean ler(Rastreio r) {
        synchronized (trava) {
            if (encerrada || r.desfecho != null) {
                return false;
            }
        }
        SessionState s = null;
        boolean erro = false;
        try {
            s = leitores.get(r.no).get(r.sid);
        } catch (RuntimeException e) {
            erro = true;
        }
        long fim = tempo.getAsLong();
        synchronized (trava) {
            if (encerrada) {
                return false; // o rastreio ja saiu censurado; o resultado desta leitura e descartado
            }
            r.leituras++;
            r.ultimaComErro = erro;
            if (erro) {
                r.erros++;
                return true;
            }
            if (s == null) {
                r.tPrimeiraNaoValidaNs = fim;
                r.desfecho = Desfecho.NOT_FOUND;
                return false;
            }
            if (s.estado() != SessionState.Estado.VALID) {
                r.tPrimeiraNaoValidaNs = fim;
                r.desfecho = Desfecho.INVALID;
                return false;
            }
            r.tUltimaValidaNs = fim;
            return true;
        }
    }

    /**
     * Fim da observacao (horizonte da sonda tardia): o que estiver aberto sai {@code AINDA_VALIDA} ou {@code ERRO}; a
     * thread para. Idempotente.
     */
    @Override
    public void close() {
        Thread t;
        synchronized (trava) {
            if (encerrada) {
                return;
            }
            encerrada = true;
            for (Rastreio r : todos) {
                if (r.desfecho == null) {
                    r.desfecho = r.ultimaComErro ? Desfecho.ERRO : Desfecho.AINDA_VALIDA;
                }
            }
        }
        synchronized (this) {
            t = thread;
        }
        if (t != null && t != Thread.currentThread()) {
            t.interrupt();
            try {
                t.join(ESPERA_FIM_MS);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        }
    }

    /** Copia das linhas, na ordem das I1. */
    List<Linha> linhas() {
        synchronized (trava) {
            List<Linha> l = new ArrayList<>(todos.size());
            for (Rastreio r : todos) {
                l.add(new Linha(r.sid, r.no, r.tViolacaoNs, r.origem, r.leituras, r.tUltimaValidaNs,
                        r.tPrimeiraNaoValidaNs, r.desfecho, r.erros));
            }
            return l;
        }
    }

    /** Contadores da linha do stdout, nesta ordem. */
    Map<String, Long> contadores() {
        synchronized (trava) {
            long[] por = new long[Desfecho.values().length];
            long abertos = 0;
            long leituras = 0;
            long erros = 0;
            for (Rastreio r : todos) {
                if (r.desfecho == null) {
                    abertos++;
                } else {
                    por[r.desfecho.ordinal()]++;
                }
                leituras += r.leituras;
                erros += r.erros;
            }
            Map<String, Long> m = new LinkedHashMap<>();
            m.put("violacoes_i1", violacoesI1);
            m.put("rastreios", (long) todos.size());
            m.put("repetidas", repetidas);
            m.put("invalid", por[Desfecho.INVALID.ordinal()]);
            m.put("not_found", por[Desfecho.NOT_FOUND.ordinal()]);
            m.put("ainda_valida", por[Desfecho.AINDA_VALIDA.ordinal()]);
            m.put("erro", por[Desfecho.ERRO.ordinal()]);
            m.put("abertos", abertos);
            m.put("leituras", leituras);
            m.put("erros_leitura", erros);
            m.put("sem_leitor", semLeitor);
            m.put("descartadas", descartadas);
            m.put("erros_laco", errosLaco);
            return m;
        }
    }

    /** Grava {@code persistencia-rep-NNN.csv}: {@link #CABECALHO} e uma linha por sid. */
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

    /** Linha {@code Sonda persistencia:} do stdout. */
    String linhaResumo() {
        StringBuilder sb = new StringBuilder("Sonda persistencia: periodo_ms=").append(periodoMs);
        contadores().forEach((k, v) -> sb.append(' ').append(k).append('=').append(v));
        return sb.toString();
    }
}
