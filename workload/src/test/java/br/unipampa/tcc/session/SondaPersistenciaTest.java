package br.unipampa.tcc.session;

import org.HdrHistogram.Histogram;
import org.infinispan.client.hotrod.exceptions.TransportException;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Sonda de persistencia: cada I1 (auditor ou sonda de replay) abre um rastreio da sid no no cuja leitura deu
 * VALID; releituras a cada periodo ate INVALID ou NOT_FOUND; censura no fim da observacao (AINDA_VALIDA ou ERRO). As
 * releituras nao passam por {@link SessionOps}: nenhum evento, latencia, violacao nem aviso ao controlador.
 */
class SondaPersistenciaTest {

    static final long MS = 1_000_000L;
    static final long S = 1_000_000_000L;
    static final Instant T = Instant.parse("2026-11-15T10:00:00Z");
    static final String U = "u-per";

    @TempDir
    Path dir;

    final AtomicLong relogio = new AtomicLong(100 * S);
    final FakeCaches.Cache<SessionState> no1 = new FakeCaches.Cache<>();
    final FakeCaches.Cache<SessionState> no2 = new FakeCaches.Cache<>();

    SondaPersistencia nova() {
        Map<String, Armazem<SessionState>> m = new LinkedHashMap<>();
        m.put("h:1", no1);
        m.put("h:2", no2);
        return new SondaPersistencia(m, 500, relogio::get);
    }

    static SessionState valida(String sid) {
        return SessionState.criar(sid, U, T);
    }

    static SessionState.Motivo logout() {
        return SessionState.Motivo.LOGOUT;
    }

    static SondaPersistencia.Linha unica(SondaPersistencia p) {
        List<SondaPersistencia.Linha> l = p.linhas();
        assertEquals(1, l.size(), "linhas: " + l);
        return l.get(0);
    }

    /** Avanca o relogio um periodo (500 ms) e roda uma rodada. */
    int periodo(SondaPersistencia p) {
        relogio.addAndGet(500 * MS);
        return p.rodada();
    }

    @Test
    @DisplayName("fim por INVALID: releitura a cada periodo pelo mesmo no ate a sessao deixar de ser VALID")
    void fimPorInvalid() {
        no1.dados.put("s", valida("s"));
        no2.dados.put("s", valida("s").invalidar(logout(), T)); // o outro no ja ve INVALID: nao e lido
        SondaPersistencia p = nova();
        p.violacaoI1("s", "h:1", null);
        assertEquals(0, p.rodada(), "a primeira leitura e um periodo depois da I1");
        assertEquals(1, periodo(p));
        long tValida = relogio.get();
        assertEquals(1, periodo(p));
        long tValida2 = relogio.get();
        no1.dados.put("s", valida("s").invalidar(logout(), T));
        assertEquals(1, periodo(p));
        long tInvalida = relogio.get();
        assertEquals(0, periodo(p), "terminado: nenhuma leitura a mais");

        SondaPersistencia.Linha x = unica(p);
        assertEquals("s", x.sid());
        assertEquals("h:1", x.no());
        assertEquals(100 * S, x.tPrimeiraViolacaoNs());
        assertEquals("auditor", x.origemDeteccao());
        assertEquals(3, x.leituras());
        assertTrue(tValida < tValida2);
        assertEquals(tValida2, x.tUltimaValidaNs());
        assertEquals(tInvalida, x.tPrimeiraNaoValidaNs());
        assertEquals(SondaPersistencia.Desfecho.INVALID, x.desfechoFinal());
        assertEquals(0, x.erros());
    }

    @Test
    @DisplayName("fim por NOT_FOUND: a chave sumiu do no")
    void fimPorNotFound() {
        no2.dados.put("s", valida("s"));
        SondaPersistencia p = nova();
        p.violacaoI1("s", "h:2", InvariantAuditor.ORIGEM_SONDA);
        periodo(p);
        no2.dados.remove("s");
        periodo(p);
        SondaPersistencia.Linha x = unica(p);
        assertEquals(SondaPersistencia.Desfecho.NOT_FOUND, x.desfechoFinal());
        assertEquals("sonda", x.origemDeteccao());
        assertEquals(2, x.leituras());
        assertEquals(relogio.get(), x.tPrimeiraNaoValidaNs());
    }

    @Test
    @DisplayName("censura no fim da observacao: AINDA_VALIDA (ultima leitura VALID ou nenhuma) e ERRO (ultima leitura lancou)")
    void censura() {
        no1.dados.put("v", valida("v"));
        no1.dados.put("e", valida("e"));
        SondaPersistencia p = nova();
        p.violacaoI1("v", "h:1", null);
        p.violacaoI1("e", "h:1", null);
        periodo(p); // as duas VALID
        AtomicInteger n = new AtomicInteger();
        no1.antes = (op, chave) -> {
            if ("e".equals(chave)) {
                n.incrementAndGet();
                throw new TransportException("java.net.SocketTimeoutException: GetOperation timed out after 2000 ms",
                        null);
            }
        };
        periodo(p);
        p.violacaoI1("tardia", "h:2", InvariantAuditor.ORIGEM_SONDA); // vista no replay tardio, sem leitura
        relogio.addAndGet(100 * MS);
        p.close();
        p.close();
        Map<String, SondaPersistencia.Linha> l = new HashMap<>();
        p.linhas().forEach(x -> l.put(x.sid(), x));
        assertEquals(SondaPersistencia.Desfecho.AINDA_VALIDA, l.get("v").desfechoFinal());
        assertNull(l.get("v").tPrimeiraNaoValidaNs());
        assertEquals(2, l.get("v").leituras());
        assertEquals(SondaPersistencia.Desfecho.ERRO, l.get("e").desfechoFinal());
        assertEquals(1, l.get("e").erros());
        assertEquals(2, l.get("e").leituras(), "a leitura com erro conta em leituras e em erros");
        assertEquals(SondaPersistencia.Desfecho.AINDA_VALIDA, l.get("tardia").desfechoFinal());
        assertEquals(0, l.get("tardia").leituras());
        assertEquals(l.get("tardia").tPrimeiraViolacaoNs(), l.get("tardia").tUltimaValidaNs());
        assertEquals(1, n.get());
        relogio.addAndGet(5 * S);
        assertEquals(0, p.rodada(), "encerrada: nenhuma leitura");
        p.violacaoI1("depois", "h:1", null);
        assertEquals(3, p.linhas().size(), "depois do fim nada abre");
    }

    @Test
    @DisplayName("erro de leitura conta e o rastreio segue; um rastreio por sid; no sem cliente sai ERRO")
    void errosRepetidasESemLeitor() {
        no1.dados.put("s", valida("s"));
        AtomicInteger falhas = new AtomicInteger(1);
        no1.antes = (op, chave) -> {
            if (falhas.getAndDecrement() > 0) {
                throw new RuntimeException("falha qualquer");
            }
        };
        SondaPersistencia p = nova();
        p.violacaoI1("s", "h:1", null);
        p.violacaoI1("s", "h:2", InvariantAuditor.ORIGEM_SONDA); // a mesma sid: nao abre outro
        p.violacaoI1("x", "h:9", null); // no sem cliente
        periodo(p);
        no1.dados.put("s", valida("s").invalidar(logout(), T));
        periodo(p);
        Map<String, SondaPersistencia.Linha> l = new HashMap<>();
        p.linhas().forEach(x -> l.put(x.sid(), x));
        assertEquals(2, l.size());
        assertEquals(SondaPersistencia.Desfecho.INVALID, l.get("s").desfechoFinal());
        assertEquals("h:1", l.get("s").no());
        assertEquals(1, l.get("s").erros());
        assertEquals(SondaPersistencia.Desfecho.ERRO, l.get("x").desfechoFinal());
        assertEquals(0, l.get("x").leituras());
        Map<String, Long> c = p.contadores();
        assertEquals(3, c.get("violacoes_i1"));
        assertEquals(1, c.get("repetidas"));
        assertEquals(1, c.get("sem_leitor"));
        assertEquals(1, c.get("erros_leitura"));
    }

    @Test
    @DisplayName("CSV: cabecalho do contrato e uma linha por sid")
    void csv() throws IOException {
        no1.dados.put("s", valida("s"));
        SondaPersistencia p = nova();
        p.violacaoI1("s", "h:1", null);
        periodo(p);
        no1.dados.remove("s");
        periodo(p);
        p.violacaoI1("t", "h:1", InvariantAuditor.ORIGEM_SONDA);
        p.close();
        Path f = dir.resolve("persistencia-rep-001.csv");
        p.gravarCsv(f);
        List<String> linhas = Files.readAllLines(f, StandardCharsets.UTF_8);
        assertEquals("sid,no,t_primeira_violacao_ns,origem_deteccao,leituras,t_ultima_valida_ns,"
                + "t_primeira_nao_valida_ns,desfecho_final,erros", linhas.get(0));
        assertEquals("s,h:1," + (100 * S) + ",auditor,2," + (100 * S + 500 * MS) + "," + (101 * S) + ",NOT_FOUND,0",
                linhas.get(1));
        assertEquals("t,h:1," + (101 * S) + ",sonda,0," + (101 * S) + ",,AINDA_VALIDA,0", linhas.get(2));
        assertTrue(p.linhaResumo().startsWith("Sonda persistencia: periodo_ms=500 violacoes_i1=2 rastreios=2"),
                p.linhaResumo());
    }

    @Test
    @DisplayName("ponta a ponta com SessionOps: a I1 do auditor e a da sonda de replay abrem rastreio pelo no que leu; "
            + "as releituras nao geram evento, latencia, violacao nem aviso ao controlador")
    void comSessionOps() {
        // lado do no 1: o logout ficou INVALID; lado do no 2: a copia VALID que o outro lado nao viu
        FakeCaches.Cache<IdentityState> ids = new FakeCaches.Cache<>();
        ConcurrentHashMap<String, SessionState.Motivo> mapa = new ConcurrentHashMap<>();
        mapa.put("s", SessionState.Motivo.LOGOUT);
        mapa.put("r", SessionState.Motivo.LOGOUT);
        no2.dados.put("s", valida("s"));
        no2.dados.put("r", valida("r"));
        InvariantAuditor auditor = new InvariantAuditor();
        AtomicInteger avisosControlador = new AtomicInteger();
        auditor.definirOuvinte((inv, chave) -> avisosControlador.incrementAndGet());
        LatencyRegistry lat = new LatencyRegistry();
        EventCsvWriter eventos = new EventCsvWriter(WarmupPolicy.always());
        SessionOps x2 = new SessionOps(no2, ids, lat, auditor, eventos, EpochClock.de(0, 0), "h:2", null, mapa);
        SondaPersistencia p = nova();
        x2.definirOuvinteDeI1(p::violacaoI1);

        assertEquals(SessionState.Estado.VALID, x2.validate("s").estado()); // I1 do auditor
        x2.validarSonda("r", false); // I1 da sonda de replay (sem aviso ao controlador)
        assertEquals(2, auditor.total());
        assertEquals(1, avisosControlador.get(), "so a I1 do auditor avisa o controlador");
        int eventosAntes = eventos.totalRegistrados();

        for (int i = 0; i < 4; i++) {
            periodo(p); // continua VALID: quatro releituras de cada
        }
        no2.dados.put("s", valida("s").invalidar(logout(), T));
        periodo(p);
        p.close();

        Map<String, SondaPersistencia.Linha> l = new HashMap<>();
        p.linhas().forEach(y -> l.put(y.sid(), y));
        assertEquals("auditor", l.get("s").origemDeteccao());
        assertEquals("h:2", l.get("s").no());
        assertEquals(SondaPersistencia.Desfecho.INVALID, l.get("s").desfechoFinal());
        assertEquals(5, l.get("s").leituras());
        assertEquals("sonda", l.get("r").origemDeteccao());
        assertEquals(SondaPersistencia.Desfecho.AINDA_VALIDA, l.get("r").desfechoFinal());
        assertEquals(5, l.get("r").leituras());

        assertEquals(2, auditor.total(), "as releituras nao registram violacao");
        assertEquals(1, avisosControlador.get(), "as releituras nao avisam o controlador");
        assertEquals(eventosAntes, eventos.totalRegistrados(), "as releituras nao vao ao CSV de eventos");
        Map<String, Long> cont = new HashMap<>();
        for (Map.Entry<String, Histogram> e : lat.snapshot().entrySet()) {
            cont.put(e.getKey(), e.getValue().getTotalCount());
        }
        assertEquals(Map.of("validate", 1L), cont, "so a latencia do Validate do usuario");
    }

    @Test
    @DisplayName("thread propria sonda-persistencia (fora do custo do controlador) relê no periodo")
    void threadPropria() throws Exception {
        Map<String, SessionState> dados = new ConcurrentHashMap<>();
        dados.put("s", valida("s"));
        Armazem<SessionState> no = new Armazem<>() {
            @Override
            public SessionState get(String chave) {
                return dados.get(chave);
            }

            @Override
            public SessionState put(String chave, SessionState valor) {
                return dados.put(chave, valor);
            }

            @Override
            public java.util.Set<Map.Entry<String, SessionState>> entrySet() {
                return dados.entrySet();
            }
        };
        SondaPersistencia p = new SondaPersistencia(Map.of("h:1", no), 20, System::nanoTime);
        assertTrue(!br.unipampa.tcc.controle.MedidorDeCustoJvm.doControlador(SondaPersistencia.NOME_THREAD));
        p.iniciar();
        try {
            assertTrue(Thread.getAllStackTraces().keySet().stream()
                    .anyMatch(t -> SondaPersistencia.NOME_THREAD.equals(t.getName()) && t.isDaemon()));
            p.violacaoI1("s", "h:1", null);
            long limite = System.nanoTime() + 5 * S;
            while (unica(p).leituras() < 2 && System.nanoTime() < limite) {
                Thread.sleep(5);
            }
            dados.put("s", valida("s").invalidar(logout(), T));
            while (unica(p).desfechoFinal() == null && System.nanoTime() < limite) {
                Thread.sleep(5);
            }
            assertEquals(SondaPersistencia.Desfecho.INVALID, unica(p).desfechoFinal());
            assertTrue(unica(p).leituras() >= 3);
        } finally {
            p.close();
        }
    }
}
