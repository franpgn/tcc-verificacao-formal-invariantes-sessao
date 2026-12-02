package br.unipampa.tcc.session;

import org.infinispan.client.hotrod.configuration.ClientIntelligence;
import org.infinispan.client.hotrod.configuration.Configuration;
import org.infinispan.client.hotrod.exceptions.TransportException;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import picocli.CommandLine;

import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Regravacao do logout com o conjunto de threads: itens presos numa chamada Hot Rod nao seguram os outros; um item
 * nunca roda em duas threads; a nova tentativa conta do fim da anterior; encerramento com chamada presa; clientes da
 * regravacao com 0 retentativas Hot Rod (os da carga nao mudam); colunas de diagnostico do CSV.
 */
class RegravacaoLogoutConcorrenciaTest {

    static final long MS = 1_000_000L;
    static final long S = 1_000_000_000L;
    static final List<String> ROT = RegravacaoLogoutTest.ROT;
    static final List<String> ROT_REST = RegravacaoLogoutTest.ROT_REST;
    static final Instant CRIADA = RegravacaoLogoutTest.CRIADA;

    /**
     * Armazem falso seguro sob concorrencia, sem trava em volta das chamadas: as sids de {@link #presas} esperam o
     * {@link #solta} dentro da leitura (uma chamada presa ate o prazo do cliente), e cada leitura registra quantas
     * chamadas da mesma sid estao em curso.
     */
    static final class ArmazemConcorrente implements ArmazemVersionado<SessionState> {
        final Map<String, Versionado<SessionState>> dados = new ConcurrentHashMap<>();
        final AtomicLong versoes = new AtomicLong(100);
        final Set<String> presas = ConcurrentHashMap.newKeySet();
        final CountDownLatch solta = new CountDownLatch(1);
        final Set<String> sempreErro = ConcurrentHashMap.newKeySet();
        final Map<String, AtomicInteger> emCurso = new ConcurrentHashMap<>();
        final Map<String, AtomicInteger> maximo = new ConcurrentHashMap<>();
        /** Inicio e fim de cada leitura por sid, em System.nanoTime. */
        final Map<String, List<long[]>> chamadas = new ConcurrentHashMap<>();
        volatile long duracaoErroMs = 2;

        void semear(String sid, SessionState s) {
            dados.put(sid, new Versionado<>(s, versoes.incrementAndGet()));
        }

        @Override
        public SessionState get(String chave) {
            Versionado<SessionState> v = dados.get(chave);
            return v == null ? null : v.valor();
        }

        @Override
        public SessionState put(String chave, SessionState valor) {
            Versionado<SessionState> a = dados.put(chave, new Versionado<>(valor, versoes.incrementAndGet()));
            return a == null ? null : a.valor();
        }

        @Override
        public Set<Map.Entry<String, SessionState>> entrySet() {
            throw new UnsupportedOperationException();
        }

        @Override
        public Versionado<SessionState> lerComVersao(String chave) {
            long ini = System.nanoTime();
            int n = emCurso.computeIfAbsent(chave, k -> new AtomicInteger()).incrementAndGet();
            maximo.computeIfAbsent(chave, k -> new AtomicInteger()).accumulateAndGet(n, Math::max);
            try {
                if (presas.contains(chave)) {
                    try {
                        solta.await(30, TimeUnit.SECONDS);
                    } catch (InterruptedException e) {
                        Thread.currentThread().interrupt();
                    }
                    throw new TransportException("java.net.SocketTimeoutException: timed out after 2000 ms", null);
                }
                if (sempreErro.contains(chave)) {
                    try {
                        Thread.sleep(duracaoErroMs);
                    } catch (InterruptedException e) {
                        Thread.currentThread().interrupt();
                    }
                    throw new TransportException("java.net.SocketTimeoutException: timed out after 2000 ms", null);
                }
                return dados.get(chave);
            } finally {
                emCurso.get(chave).decrementAndGet();
                chamadas.computeIfAbsent(chave, k -> Collections.synchronizedList(new ArrayList<>()))
                        .add(new long[] {ini, System.nanoTime()});
            }
        }

        @Override
        public boolean substituirSeVersao(String chave, SessionState novo, long versao) {
            Versionado<SessionState> a = dados.get(chave);
            if (a == null || a.versao() != versao) {
                return false;
            }
            return dados.replace(chave, a, new Versionado<>(novo, versoes.incrementAndGet()));
        }
    }

    static RegravacaoLogout.Linha linha(RegravacaoLogout r, String sid) {
        return r.linhas().stream().filter(l -> l.sid().equals(sid)).findFirst().orElseThrow();
    }

    @Test
    @DisplayName("dois itens presos numa chamada nao seguram um terceiro rapido; o encerramento os deixa PRAZO sem esperar")
    void doisPresosNaoSeguramUmRapido() throws Exception {
        ArmazemConcorrente lento = new ArmazemConcorrente();
        ArmazemConcorrente rapido = new ArmazemConcorrente();
        lento.presas.addAll(List.of("p1", "p2"));
        rapido.semear("r", SessionState.criar("r", "u", CRIADA));
        List<ArmazemVersionado<SessionState>> armazens = List.of(new ArmazemConcorrente(), lento, rapido);
        AtomicInteger fechados = new AtomicInteger();
        RegravacaoLogout reg = new RegravacaoLogout(ROT, ROT_REST, armazens, 15_000, 1000, 100, System::nanoTime,
                Clock.systemUTC(), () -> {
                    fechados.incrementAndGet();
                    lento.solta.countDown(); // fechar os clientes faz a chamada presa falhar
                });
        reg.iniciar();
        try {
            reg.aoDecidir(true, "r:3", System.nanoTime()); // suspeito = no 2; alvo saudavel = no 1 (lento)
            reg.logoutConfirmado("p1", 0, "h:1", System.nanoTime());
            reg.logoutConfirmado("p2", 0, "h:1", System.nanoTime());
            long limite = System.nanoTime() + 10 * S;
            while (lento.emCurso.getOrDefault("p2", new AtomicInteger()).get() == 0 && System.nanoTime() < limite) {
                Thread.sleep(2);
            }
            assertEquals(1, lento.emCurso.get("p1").get(), "p1 preso numa thread");
            assertEquals(1, lento.emCurso.get("p2").get(), "p2 preso noutra");
            reg.aoDecidir(true, "r:2", System.nanoTime()); // suspeito = no 1; alvo saudavel = no 2 (rapido)
            reg.logoutConfirmado("r", 0, "h:1", System.nanoTime());
            while (linha(reg, "r").desfecho() == null && System.nanoTime() < limite) {
                Thread.sleep(2);
            }
            assertEquals(RegravacaoLogout.Desfecho.REGRAVADA, linha(reg, "r").desfecho());
            assertNull(linha(reg, "p1").desfecho(), "ainda preso");
            assertNull(linha(reg, "p2").desfecho(), "ainda preso");
        } finally {
            long t0 = System.nanoTime();
            reg.close();
            assertTrue(System.nanoTime() - t0 < 3 * S, "encerramento com espera limitada");
        }
        assertEquals(RegravacaoLogout.Desfecho.PRAZO, linha(reg, "p1").desfecho());
        assertEquals(RegravacaoLogout.Desfecho.PRAZO, linha(reg, "p2").desfecho());
        assertEquals(0, linha(reg, "p1").tentativas(), "a tentativa em curso no encerramento e descartada");
        assertEquals(1, fechados.get());
        for (Thread t : reg.threads()) {
            t.join(2000);
            assertTrue(!t.isAlive(), t.getName());
        }
    }

    @Test
    @DisplayName("um item nunca roda em duas threads; a nova tentativa so comeca o periodo depois do fim da anterior")
    void mesmoItemNuncaEmParalelo() throws Exception {
        ArmazemConcorrente a = new ArmazemConcorrente();
        a.sempreErro.addAll(List.of("x", "y"));
        List<ArmazemVersionado<SessionState>> armazens = List.of(new ArmazemConcorrente(), a, a);
        long periodoMs = 3;
        RegravacaoLogout reg = new RegravacaoLogout(ROT, ROT_REST, armazens, 15_000, periodoMs, 100,
                System::nanoTime, Clock.systemUTC(), () -> { });
        reg.iniciar();
        try {
            reg.aoDecidir(true, null, System.nanoTime());
            reg.logoutConfirmado("x", 0, "h:1", System.nanoTime()); // alvos 1 e 2: dois itens da sid x, mesmo armazem
            reg.logoutConfirmado("y", 0, "h:1", System.nanoTime());
            Thread.sleep(400);
        } finally {
            reg.close();
        }
        // os dois itens de x usam o mesmo armazem falso: no maximo 2 chamadas de x ao mesmo tempo (uma por item)
        assertTrue(a.maximo.get("x").get() <= 2, "x em curso ao mesmo tempo: " + a.maximo.get("x").get());
        for (RegravacaoLogout.Linha l : reg.linhas()) {
            assertTrue(l.tentativas() >= 10, l.toString());
        }
        // y tambem tem dois itens; a conferencia por item usa um armazem por alvo
        ArmazemConcorrente b1 = new ArmazemConcorrente();
        ArmazemConcorrente b2 = new ArmazemConcorrente();
        b1.sempreErro.add("z");
        b2.sempreErro.add("z");
        RegravacaoLogout reg2 = new RegravacaoLogout(ROT, ROT_REST, List.of(new ArmazemConcorrente(), b1, b2), 15_000,
                periodoMs, 100, System::nanoTime, Clock.systemUTC(), () -> { });
        reg2.iniciar();
        try {
            reg2.aoDecidir(true, null, System.nanoTime());
            reg2.logoutConfirmado("z", 0, "h:1", System.nanoTime());
            Thread.sleep(400);
        } finally {
            reg2.close();
        }
        for (ArmazemConcorrente b : List.of(b1, b2)) {
            assertEquals(1, b.maximo.get("z").get(), "o mesmo item nunca em duas threads");
            List<long[]> cs = new ArrayList<>(b.chamadas.get("z"));
            cs.sort((p, q) -> Long.compare(p[0], q[0]));
            assertTrue(cs.size() >= 10, "tentativas: " + cs.size());
            for (int i = 1; i < cs.size(); i++) {
                assertTrue(cs.get(i)[0] - cs.get(i - 1)[1] >= periodoMs * MS,
                        "tentativa " + i + " comecou " + (cs.get(i)[0] - cs.get(i - 1)[1]) + " ns depois do fim da anterior");
            }
        }
    }

    @Test
    @DisplayName("clientes da regravacao: 0 retentativas Hot Rod, o mesmo prazo da carga; os da carga nao mudam")
    void clientesSemRetentativas() {
        Cli cli = new Cli();
        new CommandLine(cli).parseArgs("--scenario", "S3", "--hotrod-timeout-ms", "2000", "--hotrod-retries", "3");
        S3Clientes.HostPort no = new S3Clientes.HostPort("127.0.0.1", 11222);
        Configuration reg = RegravacaoLogout.configuracaoCliente(no, cli);
        assertEquals(0, reg.maxRetries());
        assertEquals(2000, reg.socketTimeout());
        assertEquals(2000, reg.connectionTimeout());
        assertEquals(ClientIntelligence.BASIC, reg.clientIntelligence());
        assertEquals(1, reg.servers().size());
        assertEquals(11222, reg.servers().get(0).port());
        Configuration carga = S3Clientes.configuracaoPinned(no, cli.usuario, cli.senha, cli.s3);
        assertEquals(3, carga.maxRetries(), "a carga continua com --hotrod-retries");
        assertEquals(2000, carga.socketTimeout());
        assertEquals(ClientIntelligence.BASIC, carga.clientIntelligence());
    }

    @Test
    @DisplayName("colunas de diagnostico: ms_em_chamadas (soma do item), t_primeira_escrita_ns e escritas_aceitas")
    void colunasDeDiagnostico() {
        AtomicLong relogio = new AtomicLong(100 * S);
        RegravacaoLogoutTest.ArmazemNo valida = new RegravacaoLogoutTest.ArmazemNo();
        RegravacaoLogoutTest.ArmazemNo perde = new RegravacaoLogoutTest.ArmazemNo();
        RegravacaoLogoutTest.ArmazemNo invalida = new RegravacaoLogoutTest.ArmazemNo();
        for (RegravacaoLogoutTest.ArmazemNo a : List.of(valida, perde, invalida)) {
            a.aoChamar = () -> relogio.addAndGet(7 * MS); // cada chamada Hot Rod "leva" 7 ms
        }
        valida.semear("s", SessionState.criar("s", "u", CRIADA));
        perde.semear("s", SessionState.criar("s", "u", CRIADA));
        perde.perdeEscrita = true;
        invalida.semear("s", SessionState.criar("s", "u", CRIADA).invalidar(SessionState.Motivo.LOGOUT, CRIADA));
        // alvos 0, 1 e 2 (logout de no desconhecido, sem suspeito): REGRAVADA, escrita perdida, JA_INVALIDA
        RegravacaoLogout r = new RegravacaoLogout(ROT, ROT_REST, List.of(valida, perde, invalida), 15_000, 1000, 100,
                relogio::get, Clock.fixed(CRIADA, ZoneOffset.UTC), () -> { });
        r.aoDecidir(true, null, relogio.get());
        r.logoutConfirmado("s", -1, "fora:1", relogio.get());
        r.rodada(); // os tres na ordem dos alvos
        relogio.addAndGet(1000 * MS);
        r.rodada(); // so o da escrita perdida continua
        r.close();
        List<RegravacaoLogout.Linha> l = r.linhas();
        // alvo 0: leitura, escrita, releitura = 21 ms; a escrita comecou depois da leitura
        assertEquals(21 * MS, l.get(0).nsEmChamadas());
        assertEquals(100 * S + 7 * MS, l.get(0).tPrimeiraEscritaNs());
        assertEquals(1, l.get(0).escritasAceitas());
        assertEquals(RegravacaoLogout.Desfecho.REGRAVADA, l.get(0).desfecho());
        // alvo 1: duas tentativas com escrita aceita e releitura VALID = 42 ms; primeira escrita na primeira tentativa
        assertEquals(42 * MS, l.get(1).nsEmChamadas());
        assertEquals(100 * S + 28 * MS, l.get(1).tPrimeiraEscritaNs());
        assertEquals(2, l.get(1).escritasAceitas());
        assertEquals(RegravacaoLogout.Desfecho.PRAZO, l.get(1).desfecho());
        // alvo 2: so a leitura; nunca escreveu
        assertEquals(7 * MS, l.get(2).nsEmChamadas());
        assertNull(l.get(2).tPrimeiraEscritaNs());
        assertEquals(0, l.get(2).escritasAceitas());
        assertTrue(l.get(2).paraCsv().endsWith(",JA_INVALIDA," + (100 * S + 49 * MS) + ",INVALID,INVALID,7.000,,0"),
                l.get(2).paraCsv());
        assertTrue(l.get(0).paraCsv().endsWith(",21.000," + (100 * S + 7 * MS) + ",1"), l.get(0).paraCsv());
        assertEquals(70.0, r.msEmChamadasTotal(), 1e-9);
        assertEquals("0.001", RegravacaoLogout.ms(1_000L));
        assertEquals("4000.000", RegravacaoLogout.ms(4 * S));
    }
}
