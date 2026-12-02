package br.unipampa.tcc.controle;

import java.lang.management.GarbageCollectorMXBean;
import java.lang.management.ManagementFactory;
import java.lang.management.MemoryMXBean;
import java.lang.management.OperatingSystemMXBean;
import java.lang.management.ThreadInfo;
import java.lang.management.ThreadMXBean;
import java.util.List;
import java.util.Objects;

/**
 * Parte da JVM da linha {@code custo}. Soma a CPU e os bytes alocados das threads vivas do controlador,
 * identificadas pelo nome ({@link #PREFIXOS_CONTROLE}), e le GC, heap e a CPU do processo. So registro, nunca
 * decide.
 *
 * <p><b>Atribuicao.</b> Threads do controlador: {@code controlador-laco} ({@link LacoDeControle}),
 * {@code controlador-atuador} e {@code controlador-gancho} ({@link ExecutorDeAcoes}), {@code controlador-guarda-ac7}
 * (guarda continua do ignored-caches), {@code sonda-topologia} e {@code sonda-topologia-no-<i>}
 * ({@link SondaTopologia}), {@code sonda-defasagem}, {@code sonda-defasagem-tarefa-<i>} e
 * {@code sonda-defasagem-gravador} ({@link SondaDefasagem}), {@code trilha-jsonl-<arquivo>} ({@link TrilhaJsonl}).
 * As threads do Netty do cliente Hot Rod sao da carga e do controlador ao mesmo tempo e nao entram. As do
 * {@code java.net.http.HttpClient} ({@value #PREFIXO_HTTP}) vao a parte ({@code threads_http}, {@code cpu_ns_http}).
 * O custo total de observar sai da comparacao entre a configuracao de teste com o controlador desligado e a que so
 * observa.</p>
 *
 * <p><b>Limites.</b> {@code getThreadCpuTime} so existe para threads vivas, entao a CPU de uma thread do controlador
 * que terminou sai da soma. As do controlador vivem a execucao inteira, e a do gancho so roda no desligamento da
 * JVM. Sem suporte da JVM a CPU por thread ou a alocacao por thread, o campo sai {@code null}.</p>
 */
public final class MedidorDeCustoJvm {

    /** Prefixos dos nomes de thread do controlador (os mesmos grupos do {@code thr:controle} do coletor de recursos). */
    public static final List<String> PREFIXOS_CONTROLE = List.of("controlador-", "sonda-topologia", "sonda-defasagem",
            TrilhaJsonl.PREFIXO_THREAD);
    /** Prefixo das threads do {@code java.net.http.HttpClient} (seletor e trabalhadoras). */
    public static final String PREFIXO_HTTP = "HttpClient-";

    /** Parte da JVM de uma amostra. */
    public record Jvm(int threadsControle, Long cpuNsControle, Long alocadoBytesControle, int threadsHttp,
                      Long cpuNsHttp, Long cpuNsProcesso, long gcColetas, long gcTempoMs, long heapUsadoBytes) {
    }

    private final ThreadMXBean threads;
    private final List<GarbageCollectorMXBean> gcs;
    private final MemoryMXBean memoria;
    private final OperatingSystemMXBean so;

    public MedidorDeCustoJvm() {
        this(ManagementFactory.getThreadMXBean(), ManagementFactory.getGarbageCollectorMXBeans(),
                ManagementFactory.getMemoryMXBean(), ManagementFactory.getOperatingSystemMXBean());
    }

    MedidorDeCustoJvm(ThreadMXBean threads, List<GarbageCollectorMXBean> gcs, MemoryMXBean memoria,
                      OperatingSystemMXBean so) {
        this.threads = Objects.requireNonNull(threads, "threads");
        this.gcs = List.copyOf(gcs);
        this.memoria = Objects.requireNonNull(memoria, "memoria");
        this.so = Objects.requireNonNull(so, "so");
    }

    /** {@code true} se o nome de thread e do controlador. */
    public static boolean doControlador(String nome) {
        if (nome == null) {
            return false;
        }
        for (String p : PREFIXOS_CONTROLE) {
            if (nome.startsWith(p)) {
                return true;
            }
        }
        return false;
    }

    /** {@code true} se o nome de thread e do {@code java.net.http.HttpClient}. */
    public static boolean doHttp(String nome) {
        return nome != null && nome.startsWith(PREFIXO_HTTP);
    }

    /** Le os contadores agora. Nunca lanca por thread que termina durante a leitura. */
    public Jvm medir() {
        boolean cpu = threads.isThreadCpuTimeSupported() && threads.isThreadCpuTimeEnabled();
        com.sun.management.ThreadMXBean ext = threads instanceof com.sun.management.ThreadMXBean t ? t : null;
        boolean aloc = ext != null && ext.isThreadAllocatedMemorySupported() && ext.isThreadAllocatedMemoryEnabled();
        long[] ids = threads.getAllThreadIds();
        ThreadInfo[] infos = threads.getThreadInfo(ids); // sem pilha (profundidade 0)
        int nCtl = 0;
        int nHttp = 0;
        long cpuCtl = 0;
        long cpuHttp = 0;
        long[] idsCtl = new long[ids.length];
        for (int i = 0; i < ids.length; i++) {
            ThreadInfo ti = infos[i];
            if (ti == null) {
                continue; // terminou entre as duas leituras
            }
            boolean ctl = doControlador(ti.getThreadName());
            boolean http = !ctl && doHttp(ti.getThreadName());
            if (!ctl && !http) {
                continue;
            }
            long c = cpu ? threads.getThreadCpuTime(ids[i]) : -1L;
            if (ctl) {
                idsCtl[nCtl++] = ids[i];
                if (c > 0) {
                    cpuCtl += c;
                }
            } else {
                nHttp++;
                if (c > 0) {
                    cpuHttp += c;
                }
            }
        }
        Long alocado = null;
        if (aloc) {
            long soma = 0;
            long[] b = ext.getThreadAllocatedBytes(java.util.Arrays.copyOf(idsCtl, nCtl));
            for (long x : b) {
                if (x > 0) {
                    soma += x;
                }
            }
            alocado = soma;
        }
        long coletas = 0;
        long tempo = 0;
        for (GarbageCollectorMXBean g : gcs) {
            long n = g.getCollectionCount();
            long t = g.getCollectionTime();
            if (n > 0) {
                coletas += n;
            }
            if (t > 0) {
                tempo += t;
            }
        }
        Long cpuProc = null;
        if (so instanceof com.sun.management.OperatingSystemMXBean s) {
            long v = s.getProcessCpuTime();
            cpuProc = v < 0 ? null : v;
        }
        return new Jvm(nCtl, cpu ? cpuCtl : null, alocado, nHttp, cpu ? cpuHttp : null, cpuProc, coletas, tempo,
                memoria.getHeapMemoryUsage().getUsed());
    }
}
