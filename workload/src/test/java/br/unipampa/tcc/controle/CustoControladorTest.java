package br.unipampa.tcc.controle;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Campos e registros aditivos de custo (observaveis-controlador/1.3, decisoes-controlador/1.4). So
 * registro: os testes conferem o formato, a medida e que a linha {@code custo} nao muda nenhuma decisao.
 */
class CustoControladorTest {

    static final long S = 1_000_000_000L;
    static final long MS = 1_000_000L;
    static final ObjectMapper JSON = new ObjectMapper();

    @TempDir
    Path dir;

    static AmostraCusto amostra(long cpu) {
        return new AmostraCusto(5, cpu, 4096L, 2, 77L, 9_000L, 3, 12, 1_000_000L, 10L, 2L, null, 25L, 30L, 60L, 4_321L);
    }

    // ------------------------------------------------------------------ formato

    @Test
    @DisplayName("versoes: observaveis 1.3 e decisoes 1.4; as anteriores ficam nas constantes _1_2 e _1_3")
    void versoes() {
        assertEquals("observaveis-controlador/1.3", FormatoJsonl.ESQUEMA_OBSERVAVEIS);
        assertEquals("decisoes-controlador/1.4", FormatoJsonl.ESQUEMA_DECISOES);
        assertEquals("observaveis-controlador/1.2", FormatoJsonl.ESQUEMA_OBSERVAVEIS_1_2);
        assertEquals("decisoes-controlador/1.3", FormatoJsonl.ESQUEMA_DECISOES_1_3);
    }

    @Test
    @DisplayName("linha custo: campos em ordem fixa, null mantido (nunca omitido)")
    void linhaCusto() {
        ObjectNode n = FormatoJsonl.custo(10 * S, 11 * S, amostra(123L));
        assertEquals(List.of("tipo", "t_fim_janela_ns", "t_ns", "threads_controle", "cpu_ns_controle",
                "alocado_bytes_controle", "threads_http", "cpu_ns_http", "cpu_ns_processo", "gc_coletas", "gc_tempo_ms",
                "heap_usado_bytes", "rest_saude_pedidos", "rest_atuador_pedidos", "rest_guarda_pedidos",
                "rest_envios_http", "hotrod_sonda_escritas", "hotrod_sonda_leituras", "custo_amostra_ns"),
                LacoDeControleTest.campos(n));
        assertEquals("custo", n.get("tipo").asText());
        assertEquals(10 * S, n.get("t_fim_janela_ns").asLong());
        assertEquals(123L, n.get("cpu_ns_controle").asLong());
        assertTrue(n.get("rest_guarda_pedidos").isNull());
        assertEquals(60L, n.get("hotrod_sonda_leituras").asLong());
    }

    @Test
    @DisplayName("decisoes 1.4: os campos da 1.3, na mesma ordem, e custo_avaliar_ns, custo_resumos_ns no fim")
    void decisao14() throws Exception {
        Decisao d = new Controlador(ParametrosControlador.padrao()).avaliar(
                new Janela(0, 5 * S, 100, 1, 0, 100, 2, 0, 0), new EstadoTopologia(true, 2, 0, 3));
        ObjectNode v13 = FormatoJsonl.decisao(d, ModoAtuacao.SHADOW, 6 * S);
        ObjectNode v14 = FormatoJsonl.decisao(d, ModoAtuacao.SHADOW, 6 * S, 1500L, 300L);
        List<String> esperado = new ArrayList<>(LacoDeControleTest.campos(v13));
        esperado.add("custo_avaliar_ns");
        esperado.add("custo_resumos_ns");
        assertEquals(esperado, LacoDeControleTest.campos(v14));
        String s13 = JSON.writeValueAsString(v13);
        assertEquals(s13.substring(0, s13.length() - 1) + ",\"custo_avaliar_ns\":1500,\"custo_resumos_ns\":300}",
                JSON.writeValueAsString(v14));
    }

    @Test
    @DisplayName("topologia 1.3: rtt_ns por no e t_inicio_ns/duracao_ns no fim; sem medida, null")
    void topologia13() {
        List<ResultadoNo> porNo = List.of(new ResultadoNo("a", true, 3, "ok", false),
                new ResultadoNo("b", false, -1, "timeout", true));
        List<Long> rtt = new ArrayList<>();
        rtt.add(2 * MS);
        rtt.add(null);
        ObjectNode n = FormatoJsonl.topologia(new AmostraTopologia(10 * S, true, 3, porNo, 40 * MS, rtt));
        assertEquals(List.of("tipo", "t_ns", "anomala", "nos_min", "por_no", "t_inicio_ns", "duracao_ns"),
                LacoDeControleTest.campos(n));
        assertEquals(List.of("no", "respondeu", "numero_de_nos", "motivo", "anomalo", "rtt_ns"),
                LacoDeControleTest.campos(n.get("por_no").get(0)));
        assertEquals(2 * MS, n.get("por_no").get(0).get("rtt_ns").asLong());
        assertTrue(n.get("por_no").get(1).get("rtt_ns").isNull());
        assertEquals(10 * S - 40 * MS, n.get("t_inicio_ns").asLong());
        assertEquals(40 * MS, n.get("duracao_ns").asLong());
        ObjectNode sem = FormatoJsonl.topologia(new AmostraTopologia(10 * S, true, 3, porNo));
        assertTrue(sem.get("t_inicio_ns").isNull());
        assertTrue(sem.get("duracao_ns").isNull());
        assertTrue(sem.get("por_no").get(0).get("rtt_ns").isNull());
        assertThrows(IllegalArgumentException.class, () -> new AmostraTopologia(1, false, 3, porNo, 1L, List.of(1L)));
        assertThrows(IllegalArgumentException.class, () -> new AmostraTopologia(1, false, 3, porNo, -1L, rtt));
    }

    // ------------------------------------------------------------------ sonda de topologia

    @Test
    @DisplayName("sonda de topologia: duracao da rodada e rtt de cada consulta; timeout sem rtt")
    void sondaMedeRttEDuracao() {
        AtomicLong relogio = new AtomicLong(50 * S);
        CountDownLatch nunca = new CountDownLatch(1);
        FonteDeSaude f = SondaTopologiaRodadaTest.fonte(3, (i, p) -> {
            if (i == 2) {
                nunca.await(); // nao responde: timeout da rodada
            }
            TimeUnit.MILLISECONDS.sleep(i == 0 ? 5 : 20);
            return SondaTopologiaRodadaTest.saudavel(3);
        });
        try (SondaTopologia s = new SondaTopologia(f, SondaTopologiaRodadaTest.CACHES, 3, 2 * S, 300 * MS,
                relogio::get, a -> { })) {
            AmostraTopologia a = s.rodada();
            assertEquals(50 * S, a.tNs(), "o fim continua lido uma vez so do relogio da sonda");
            assertNotNull(a.duracaoNs());
            assertTrue(a.duracaoNs() >= 300 * MS, "a rodada esperou o prazo pelo no que nao respondeu");
            assertEquals(a.tNs() - a.duracaoNs(), a.tInicioNs());
            assertTrue(a.rttNs(0) >= 5 * MS && a.rttNs(0) < 300 * MS, "rtt no 0: " + a.rttNs(0));
            assertTrue(a.rttNs(1) >= 20 * MS && a.rttNs(1) < 300 * MS, "rtt no 1: " + a.rttNs(1));
            assertNull(a.rttNs(2), "timeout: sem rtt");
            assertEquals("timeout", a.porNo().get(2).motivo());
        } finally {
            nunca.countDown();
        }
    }

    // ------------------------------------------------------------------ medidor da JVM

    @Test
    @DisplayName("medidor da JVM: so as threads do controlador (pelo nome) entram; CPU e alocacao acumuladas")
    void medidorJvm() throws Exception {
        assertTrue(MedidorDeCustoJvm.doControlador("controlador-laco"));
        assertTrue(MedidorDeCustoJvm.doControlador("sonda-topologia-no-2"));
        assertTrue(MedidorDeCustoJvm.doControlador("sonda-defasagem-tarefa-8"));
        assertTrue(MedidorDeCustoJvm.doControlador("trilha-jsonl-observaveis-rep-001.jsonl"));
        assertFalse(MedidorDeCustoJvm.doControlador("HttpClient-1-Worker-0"));
        assertFalse(MedidorDeCustoJvm.doControlador("sonda-replay"));
        assertFalse(MedidorDeCustoJvm.doControlador(null));
        assertTrue(MedidorDeCustoJvm.doHttp("HttpClient-3-SelectorManager"));

        MedidorDeCustoJvm m = new MedidorDeCustoJvm();
        MedidorDeCustoJvm.Jvm antes = m.medir();
        CountDownLatch pronto = new CountDownLatch(1);
        CountDownLatch soltar = new CountDownLatch(1);
        Thread t = new Thread(() -> {
            long fim = System.nanoTime() + 150 * MS;
            long x = 0;
            List<byte[]> lixo = new ArrayList<>();
            while (System.nanoTime() < fim) {
                x += System.nanoTime() % 7;
                if (lixo.size() < 64) {
                    lixo.add(new byte[16 * 1024]);
                }
            }
            if (x == 42) {
                System.out.print("");
            }
            pronto.countDown();
            try {
                soltar.await();
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        }, "controlador-teste-custo");
        t.setDaemon(true);
        t.start();
        assertTrue(pronto.await(5, TimeUnit.SECONDS));
        MedidorDeCustoJvm.Jvm depois = m.medir();
        soltar.countDown();
        t.join(5000);
        assertEquals(antes.threadsControle() + 1, depois.threadsControle());
        if (depois.cpuNsControle() != null) {
            assertTrue(depois.cpuNsControle() - (antes.cpuNsControle() == null ? 0 : antes.cpuNsControle()) >= 50 * MS,
                    "CPU da thread que girou ~150 ms: " + depois.cpuNsControle());
        }
        if (depois.alocadoBytesControle() != null) {
            assertTrue(depois.alocadoBytesControle() >= 64 * 16 * 1024, "alocacao: " + depois.alocadoBytesControle());
        }
        assertTrue(depois.heapUsadoBytes() > 0);
        assertTrue(depois.gcColetas() >= antes.gcColetas());
    }

    // ------------------------------------------------------------------ laco

    /** Laco com relogio falso e uma fonte de custo opcional (mesmas pecas da Montagem do LacoDeControleTest). */
    LacoDeControle laco(AtomicLong relogio, Path obs, Path dec, FonteDeCusto custo) throws IOException {
        ParametrosControlador p = ParametrosControlador.padrao();
        TrilhaJsonl tObs = TrilhaJsonl.abrir(obs);
        TrilhaJsonl tDec = TrilhaJsonl.abrir(dec);
        ExecutorDeAcoes ex = new ExecutorDeAcoes(ModoAtuacao.SHADOW, AtuadorFalso.proibido(), 2 * S, relogio::get,
                r -> tDec.escrever(FormatoJsonl.acao(r)), new ExecutorDeAcoesTest.GanchoFalso());
        MetaExecucao meta = new MetaExecucao("teste-0", 1, ModoAtuacao.SHADOW, "S3", "async", 3, p, null, null,
                AgregadorDeJanela.TOLERANCIA_PADRAO_NS, S, 0L, "falso", PoliticaDeAcao.NENHUMA.nome(), true, false);
        return new LacoDeControle(new LacoDeControle.Componentes(meta, new AgregadorDeJanela(0L, p, Referencia.vazia()),
                new Controlador(p), fim -> fim == 10 * S ? LacoDeControleTest.ANOMALA : LacoDeControleTest.OK,
                fim -> EstadoDefasagem.indeterminada(), List::of, PoliticaDeAcao.NENHUMA, ex, relogio::get, tObs, tDec,
                custo));
    }

    static void carga(LacoDeControle l) {
        for (int i = 0; i < 120; i++) {
            long fim = i * 250 * MS + 10 * MS;
            l.registrarEvento(new EventoOperacao("Validate", fim - 3 * MS, fim, i % 9 == 0 ? "ERROR_TRANSPORT" : "VALID"));
        }
    }

    static List<JsonNode> semCusto(List<JsonNode> decisoes) {
        List<JsonNode> r = new ArrayList<>();
        for (JsonNode d : decisoes) {
            ObjectNode c = d.deepCopy();
            assertTrue(c.get("custo_avaliar_ns").asLong() >= 0);
            assertTrue(c.get("custo_resumos_ns").asLong() >= 0);
            c.remove("custo_avaliar_ns");
            c.remove("custo_resumos_ns");
            r.add(c);
        }
        return r;
    }

    @Test
    @DisplayName("laco: uma linha custo por janela, depois da decisao; as decisoes sao as mesmas sem a fonte de custo")
    void lacoComCusto() throws Exception {
        AtomicInteger chamadas = new AtomicInteger();
        AtomicLong r1 = new AtomicLong();
        LacoDeControle com = laco(r1, dir.resolve("o1.jsonl"), dir.resolve("d1.jsonl"),
                () -> amostra(chamadas.incrementAndGet() * 1000L));
        carga(com);
        for (int s = 1; s <= 36; s++) {
            r1.set(s * S);
            com.tick();
        }
        com.encerrar();
        AtomicLong r2 = new AtomicLong();
        LacoDeControle sem = laco(r2, dir.resolve("o2.jsonl"), dir.resolve("d2.jsonl"), null);
        carga(sem);
        for (int s = 1; s <= 36; s++) {
            r2.set(s * S);
            sem.tick();
        }
        sem.encerrar();

        List<JsonNode> obs = LacoDeControleTest.ler(dir.resolve("o1.jsonl"));
        List<JsonNode> custos = LacoDeControleTest.doTipo(obs, "custo");
        List<JsonNode> janelas = LacoDeControleTest.doTipo(obs, "janela");
        assertEquals(janelas.size(), custos.size(), "uma linha custo por janela");
        assertEquals(janelas.size(), chamadas.get());
        for (int i = 0; i < janelas.size(); i++) {
            assertEquals(janelas.get(i).get("t_fim_ns"), custos.get(i).get("t_fim_janela_ns"));
            assertEquals((i + 1) * 1000L, custos.get(i).get("cpu_ns_controle").asLong());
        }
        // a linha custo vem logo depois da janela correspondente no observaveis
        for (int i = 0; i < obs.size(); i++) {
            if ("custo".equals(obs.get(i).get("tipo").asText())) {
                assertEquals("janela", obs.get(i - 1).get("tipo").asText());
            }
        }
        JsonNode fim = obs.get(obs.size() - 1);
        assertEquals(janelas.size(), fim.get("custo_registros").asLong());
        assertEquals(0, fim.get("custo_erros").asLong());
        List<JsonNode> obsSem = LacoDeControleTest.ler(dir.resolve("o2.jsonl"));
        JsonNode fimSem = obsSem.get(obsSem.size() - 1);
        assertTrue(fimSem.get("custo_registros").isNull(), "sem fonte de custo: null");
        assertTrue(LacoDeControleTest.doTipo(obsSem, "custo").isEmpty());

        List<JsonNode> d1 = LacoDeControleTest.doTipo(LacoDeControleTest.ler(dir.resolve("d1.jsonl")), "decisao");
        List<JsonNode> d2 = LacoDeControleTest.doTipo(LacoDeControleTest.ler(dir.resolve("d2.jsonl")), "decisao");
        assertEquals(semCusto(d2), semCusto(d1), "a fonte de custo nao muda nenhuma decisao (nem o t_decisao_ns)");
        assertTrue(d1.stream().anyMatch(d -> d.get("transicao").asBoolean()), "o cenario tem transicao");
    }

    @Test
    @DisplayName("laco: fonte de custo que lanca e so contada; decisoes e janelas seguem")
    void custoQueFalha() throws Exception {
        AtomicLong r = new AtomicLong();
        LacoDeControle l = laco(r, dir.resolve("o.jsonl"), dir.resolve("d.jsonl"), () -> {
            throw new IllegalStateException("medida indisponivel");
        });
        carga(l);
        for (int s = 1; s <= 22; s++) {
            r.set(s * S);
            l.tick();
        }
        LacoDeControle.Resumo res = l.encerrar();
        assertEquals(0, res.errosTick());
        List<JsonNode> obs = LacoDeControleTest.ler(dir.resolve("o.jsonl"));
        assertTrue(LacoDeControleTest.doTipo(obs, "custo").isEmpty());
        long janelas = LacoDeControleTest.doTipo(obs, "janela").size();
        assertEquals(res.janelas(), janelas);
        assertEquals(janelas, obs.get(obs.size() - 1).get("custo_erros").asLong());
        assertEquals(0, obs.get(obs.size() - 1).get("custo_registros").asLong());
    }
}
