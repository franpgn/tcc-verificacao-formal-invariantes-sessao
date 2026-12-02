package br.unipampa.tcc.session;

import br.unipampa.tcc.controle.AtuadorFalso;
import br.unipampa.tcc.controle.EstadoDefasagem;
import br.unipampa.tcc.controle.FormatoJsonl;
import com.fasterxml.jackson.databind.JsonNode;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Regravacao do logout na ligacao do controlador: opcoes da linha de comando, {@code --dry-run}, trilha
 * {@code decisoes} 1.5 (campo {@code regravacao} na {@code meta} e no {@code fim}), {@code regravacoes-rep-001.csv}
 * e o caminho ponta a ponta (violacao, R1, transicao para CONSERVADOR, logouts da janela retroativa e por evento
 * regravados por armazens falsos). Sem as opcoes a trilha fica na 1.4, sem o campo e sem arquivo novo.
 */
class LigacaoControladorRegravacaoTest {

    static final long MS = 1_000_000L;
    static final String SERV = ControladorCliTest.SERVIDORES;
    static final List<String> ROT = List.of("127.0.0.1:11222", "127.0.0.1:11223", "127.0.0.1:11224");

    @TempDir
    Path dir;

    final AtomicInteger fechamentos = new AtomicInteger();
    final List<RegravacaoLogoutTest.ArmazemNo> armazens = List.of(new RegravacaoLogoutTest.ArmazemNo(),
            new RegravacaoLogoutTest.ArmazemNo(), new RegravacaoLogoutTest.ArmazemNo());

    String[] argsS3(String modo, String... extras) throws IOException {
        // W = 100 ms; holdViol de 60 s: depois do R1 o perfil fica em CONSERVADOR ate o fim (como na campanha)
        Path p = Files.writeString(dir.resolve("controlador-reg.json"), LigacaoControladorTest.PARAMS_RAPIDOS
                .replace("\"holdViolNs\":0", "\"holdViolNs\":60000000000"), StandardCharsets.UTF_8);
        Path ref = Files.writeString(dir.resolve("ref.json"), ControladorCliTest.referencia("S3", "async"));
        List<String> a = new ArrayList<>(List.of("--scenario", "S3", "--marker", dir.resolve("m.log").toString(),
                "--controller", modo, "--controller-config", p.toString(), "--controller-reference", ref.toString(),
                "--controller-admin", SERV, "--servers", SERV, "--csv-dir", dir.toString(), "--replication",
                "async"));
        a.addAll(List.of(extras));
        return a.toArray(String[]::new);
    }

    static Cli parse(String... args) {
        Cli c = new Cli();
        new CommandLine(c).parseArgs(args);
        return c;
    }

    static Cli valido(String... args) {
        Cli c = parse(args);
        c.validar();
        return c;
    }

    static String erro(String... args) {
        Cli c = parse(args);
        return assertThrows(IllegalArgumentException.class, c::validar).getMessage();
    }

    RegravacaoLogout.Clientes clientes() {
        return new RegravacaoLogout.Clientes(ROT, new ArrayList<>(armazens), fechamentos::incrementAndGet);
    }

    // ------------------------------------------------------------------ linha de comando

    @Test
    @DisplayName("--controller-regravar-logout so com active, S3 e cliente pinned; >= 0; sem a opcao, campo nulo")
    void opcaoRegravacao() throws IOException {
        assertNull(valido(argsS3("active")).regravarLogoutMs);
        assertEquals(15_000L, valido(argsS3("active", "--controller-regravar-logout", "15000")).regravarLogoutMs);
        assertEquals(0L, valido(argsS3("active", "--controller-regravar-logout", "0")).regravarLogoutMs);
        assertTrue(erro(argsS3("shadow", "--controller-regravar-logout", "15000")).contains("so vale com --controller active"));
        assertTrue(erro("--scenario", "S3", "--controller-regravar-logout", "15000")
                .contains("so vale com --controller active"), "off tambem e recusado");
        assertTrue(erro(argsS3("active", "--controller-regravar-logout", "-1")).contains(">= 0"));
        assertTrue(erro(argsS3("active", "--controller-regravar-logout", "1", "--client-mode", "topology"))
                .contains("--client-mode pinned"));
        Path p = Files.writeString(dir.resolve("c.json"), LigacaoControladorTest.PARAMS_RAPIDOS, StandardCharsets.UTF_8);
        Path ref = Files.writeString(dir.resolve("r1.json"), ControladorCliTest.referencia("S1", "async"));
        assertTrue(erro("--controller", "active", "--controller-config", p.toString(), "--controller-reference",
                ref.toString(), "--controller-admin", SERV, "--servers", SERV, "--csv-dir", dir.toString(),
                "--controller-regravar-logout", "1").contains("--scenario S3"));
    }

    @Test
    @DisplayName("--sonda-persistencia-ms vale com qualquer --controller (inclusive off), so em S3 pinned; > 0")
    void opcaoSondaPersistencia() throws IOException {
        assertNull(valido("--scenario", "S3").sondaPersistenciaMs);
        assertEquals(500L, valido("--scenario", "S3", "--sonda-persistencia-ms", "500").sondaPersistenciaMs);
        assertEquals(500L, valido(argsS3("shadow", "--sonda-persistencia-ms", "500")).sondaPersistenciaMs);
        assertEquals(500L, valido(argsS3("active", "--sonda-persistencia-ms", "500")).sondaPersistenciaMs);
        assertTrue(erro("--scenario", "S3", "--sonda-persistencia-ms", "0").contains("> 0"));
        assertTrue(erro("--sonda-persistencia-ms", "500").contains("--scenario S3"));
        assertTrue(erro("--scenario", "S3", "--client-mode", "topology", "--sonda-persistencia-ms", "500")
                .contains("--client-mode pinned"));
    }

    @Test
    @DisplayName("--dry-run: a linha da regravacao so aparece com a opcao")
    void dryRun() throws IOException {
        String sem = LigacaoControlador.textoDryRun(LigacaoControlador.carregar(valido(argsS3("active"))));
        assertFalse(sem.contains("regravacao"), sem);
        LigacaoControlador.Configuracao c = LigacaoControlador.carregar(
                valido(argsS3("active", "--controller-regravar-logout", "15000")));
        assertEquals(15_000L, c.regravarLogoutMs());
        String com = LigacaoControlador.textoDryRun(c);
        assertTrue(com.contains("dry-run, regravacao retroativa_ms=15000 periodo_ms=1000 capacidade=10000 "
                + "teto_suspeito_ms=2000 threads=8 prefixo_thread=controlador-regravacao- hotrod_retries=0 "
                + "esquema_decisoes=decisoes-controlador/1.5"), com);
    }

    @Test
    @DisplayName("suspeito no teto: so com no_suspeito e lag_max_ms >= teto")
    void suspeitoNoTeto() {
        assertNull(LigacaoControlador.suspeitoNoTeto(EstadoDefasagem.indeterminada(), 2000));
        assertNull(LigacaoControlador.suspeitoNoTeto(
                new EstadoDefasagem(EstadoDefasagem.Nivel.ALTA, "n3", 1999.0, 3), 2000));
        assertNull(LigacaoControlador.suspeitoNoTeto(
                new EstadoDefasagem(EstadoDefasagem.Nivel.ALTA, null, 2000.0, 3), 2000));
        assertEquals("n3", LigacaoControlador.suspeitoNoTeto(
                new EstadoDefasagem(EstadoDefasagem.Nivel.ALTA, "n3", 2000.0, 3), 2000));
    }

    // ------------------------------------------------------------------ trilha e arquivo

    @Test
    @DisplayName("sem a opcao: decisoes 1.4 sem o campo regravacao, nenhum ouvinte de logout, nenhum CSV novo")
    void semOpcaoNadaMuda() throws Exception {
        Cli cli = valido(argsS3("active"));
        EpochClock relogio = EpochClock.capturarAgora();
        LigacaoControlador lig = LigacaoControlador.abrir(LigacaoControlador.carregar(cli), cli, 1, relogio,
                relogio.paraEpochNanos(System.nanoTime()), null,
                LigacaoControladorTest.pecasDeTeste(AtuadorFalso.proibido(), 10 * MS));
        assertNull(lig.ouvinteDeLogout(ROT.get(0)));
        assertNull(lig.regravacao());
        Thread.sleep(250);
        lig.close();
        assertNull(lig.linhaRegravacao());
        List<JsonNode> dec = LigacaoControladorTest.ler(dir.resolve("decisoes-rep-001.jsonl"));
        assertEquals(FormatoJsonl.ESQUEMA_DECISOES, dec.get(0).get("esquema").asText());
        assertFalse(dec.get(0).has("regravacao"));
        assertFalse(dec.get(dec.size() - 1).has("regravacao"));
        assertFalse(Files.exists(dir.resolve("regravacoes-rep-001.csv")));
        // as pecas da regravacao sem a opcao sao recusadas
        LigacaoControlador.Pecas comClientes = LigacaoControlador.comRegravacao(
                LigacaoControladorTest.pecasDeTeste(AtuadorFalso.proibido(), 10 * MS), clientes());
        assertThrows(IllegalArgumentException.class, () -> LigacaoControlador.abrir(LigacaoControlador.carregar(cli),
                cli, 2, relogio, relogio.paraEpochNanos(System.nanoTime()), null, comClientes));
        assertEquals(1, fechamentos.get(), "na abertura recusada os clientes sao fechados");
    }

    @Test
    @DisplayName("ponta a ponta: R1 leva a CONSERVADOR, entram os logouts da janela retroativa e os novos, por evento; "
            + "decisoes 1.5 com regravacao na meta e no fim; regravacoes-rep-001.csv")
    void pontaAPonta() throws Exception {
        Instant criada = Instant.parse("2026-11-15T10:00:00Z");
        for (String sid : List.of("antes", "depois")) {
            armazens.get(1).semear(sid, SessionState.criar(sid, "u", criada));
            armazens.get(2).semear(sid, SessionState.criar(sid, "u", criada));
        }
        Cli cli = valido(argsS3("active", "--controller-regravar-logout", "15000"));
        EpochClock relogio = EpochClock.capturarAgora();
        LigacaoControlador lig = LigacaoControlador.abrir(LigacaoControlador.carregar(cli), cli, 1, relogio,
                relogio.paraEpochNanos(System.nanoTime()), null, LigacaoControlador.comRegravacao(
                        LigacaoControladorTest.pecasDeTeste(AtuadorFalso.proibido(), 10 * MS), clientes()));
        SessionOps.OuvinteDeLogout no1 = lig.ouvinteDeLogout(ROT.get(0));
        // em NORMAL: so o buffer
        no1.logoutConfirmado("antes", relogio.paraEpochNanos(System.nanoTime()));
        Thread.sleep(150);
        assertEquals(List.of(), lig.regravacao().linhas());
        // violacao de seguranca: R1 na proxima janela
        lig.ouvinteDeViolacao().violacao("I1", "x");
        long limite = System.nanoTime() + 10_000 * MS;
        while (lig.regravacao().linhas().isEmpty() && System.nanoTime() < limite) {
            Thread.sleep(5);
        }
        no1.logoutConfirmado("depois", relogio.paraEpochNanos(System.nanoTime()));
        while (lig.regravacao().linhas().stream().anyMatch(l -> l.desfecho() == null) && System.nanoTime() < limite) {
            Thread.sleep(5);
        }
        lig.close();

        List<String> csv = Files.readAllLines(dir.resolve("regravacoes-rep-001.csv"), StandardCharsets.UTF_8);
        assertEquals(RegravacaoLogout.CABECALHO, csv.get(0));
        assertEquals(5, csv.size(), String.join("\n", csv));
        for (String linha : csv) {
            assertEquals(15, linha.split(",", -1).length, linha);
        }
        List<String> resumo = new ArrayList<>();
        for (String linha : csv.subList(1, csv.size())) {
            String[] c = linha.split(",", -1);
            resumo.add(c[0] + "|" + c[1] + "|" + c[3] + "|" + c[4] + "|" + c[5] + "|" + c[8]);
        }
        assertEquals(List.of(
                "antes|127.0.0.1:11222|retroativa|127.0.0.1:11223|todos|REGRAVADA",
                "antes|127.0.0.1:11222|retroativa|127.0.0.1:11224|todos|REGRAVADA",
                "depois|127.0.0.1:11222|alerta|127.0.0.1:11223|todos|REGRAVADA",
                "depois|127.0.0.1:11222|alerta|127.0.0.1:11224|todos|REGRAVADA"), resumo);
        assertEquals(SessionState.Motivo.LOGOUT, armazens.get(1).valor("antes").motivo());
        assertEquals(0, armazens.get(0).escritas, "o no que confirmou nao e alvo");
        assertEquals(1, fechamentos.get(), "os clientes da regravacao fecham com o controlador");

        List<JsonNode> dec = LigacaoControladorTest.ler(dir.resolve("decisoes-rep-001.jsonl"));
        JsonNode meta = dec.get(0);
        assertEquals(FormatoJsonl.ESQUEMA_DECISOES_1_5, meta.get("esquema").asText());
        assertEquals(true, meta.get("regravacao").get("habilitada").asBoolean());
        assertEquals(15_000, meta.get("regravacao").get("retroativa_ms").asLong());
        assertEquals(1000, meta.get("regravacao").get("periodo_ms").asLong());
        JsonNode fim = dec.get(dec.size() - 1);
        assertEquals("fim", fim.get("tipo").asText());
        JsonNode r = fim.get("regravacao");
        assertEquals(2, r.get("logouts_confirmados").asLong());
        assertEquals(1, r.get("logouts_retroativa").asLong());
        assertEquals(1, r.get("logouts_alerta").asLong());
        assertEquals(4, r.get("itens").asLong());
        assertEquals(4, r.get("regravada").asLong());
        assertEquals(0, r.get("transbordo").asLong());
        assertEquals(8, r.get("threads").asLong());
        assertTrue(r.get("ms_em_chamadas_total").isNumber());
        assertTrue(r.get("csv_gravado").asBoolean());
        List<String> campos = new ArrayList<>();
        fim.fieldNames().forEachRemaining(campos::add);
        assertEquals("linhas_perdidas", campos.get(campos.size() - 1), "linhas_perdidas continua o ultimo campo");
        assertEquals("regravacao", campos.get(campos.size() - 2));
        assertTrue(dec.stream().anyMatch(n -> "decisao".equals(n.get("tipo").asText())
                && "CONSERVADOR".equals(n.get("perfil").asText()) && n.get("transicao").asBoolean()));
        JsonNode metaObs = LigacaoControladorTest.ler(dir.resolve("observaveis-rep-001.jsonl")).get(0);
        assertEquals(FormatoJsonl.ESQUEMA_OBSERVAVEIS, metaObs.get("esquema").asText());
        assertFalse(metaObs.has("regravacao"), "o observaveis nao muda");
        assertTrue(lig.linhaRegravacao().startsWith("Regravacao: retroativa_ms=15000"), lig.linhaRegravacao());
        // depois do fechamento o ouvinte ignora
        no1.logoutConfirmado("tarde", relogio.paraEpochNanos(System.nanoTime()));
        assertEquals(4, lig.regravacao().linhas().size());
        // o modo completo nao ganha o campo modo na meta nem os contadores do enxuto no fim
        assertFalse(meta.get("regravacao").has("modo"));
        assertFalse(r.has("fim_particao"));
        assertEquals(RegravacaoLogout.Modo.COMPLETA, lig.regravacao().modo());
    }

    // ------------------------------------------------------------------ modo enxuto

    @Test
    @DisplayName("--controller-regravar-modo: completa ou enxuta, so com --controller-regravar-logout; sem a opcao, "
            + "completa")
    void opcaoModo() throws IOException {
        assertNull(valido(argsS3("active", "--controller-regravar-logout", "15000")).regravarModo);
        assertEquals("enxuta", valido(argsS3("active", "--controller-regravar-logout", "15000",
                "--controller-regravar-modo", "enxuta")).regravarModo);
        assertEquals("completa", valido(argsS3("active", "--controller-regravar-logout", "15000",
                "--controller-regravar-modo", "completa")).regravarModo);
        assertTrue(erro(argsS3("active", "--controller-regravar-modo", "enxuta"))
                .contains("so vale com --controller-regravar-logout"));
        assertTrue(erro(argsS3("active", "--controller-regravar-logout", "15000", "--controller-regravar-modo",
                "lado-oposto")).contains("use completa ou enxuta"));
        assertEquals(RegravacaoLogout.Modo.COMPLETA, LigacaoControlador.carregar(
                valido(argsS3("active", "--controller-regravar-logout", "15000"))).regravarModo());
        assertEquals(RegravacaoLogout.Modo.ENXUTA, LigacaoControlador.carregar(valido(argsS3("active",
                "--controller-regravar-logout", "15000", "--controller-regravar-modo", "enxuta"))).regravarModo());
    }

    @Test
    @DisplayName("--dry-run: modo=enxuta so no enxuto; o completo (dado ou nao) sai como em 15/11")
    void dryRunModo() throws IOException {
        String base = "dry-run, regravacao retroativa_ms=15000 periodo_ms=1000 capacidade=10000 teto_suspeito_ms=2000 "
                + "threads=8 prefixo_thread=controlador-regravacao- hotrod_retries=0 "
                + "esquema_decisoes=decisoes-controlador/1.5";
        String completa = LigacaoControlador.textoDryRun(LigacaoControlador.carregar(valido(argsS3("active",
                "--controller-regravar-logout", "15000", "--controller-regravar-modo", "completa"))));
        assertTrue(completa.contains(base), completa);
        assertFalse(completa.contains("modo=enxuta"), completa);
        String enxuta = LigacaoControlador.textoDryRun(LigacaoControlador.carregar(valido(argsS3("active",
                "--controller-regravar-logout", "15000", "--controller-regravar-modo", "enxuta"))));
        assertTrue(enxuta.contains(base + " modo=enxuta"), enxuta);
    }

    @Test
    @DisplayName("enxuto ponta a ponta: meta 1.5 com modo = enxuta, contadores novos no fim e sem disparo sem suspeito "
            + "no teto (o R1 sozinho nao abre a janela)")
    void pontaAPontaEnxuta() throws Exception {
        Cli cli = valido(argsS3("active", "--controller-regravar-logout", "15000", "--controller-regravar-modo",
                "enxuta"));
        EpochClock relogio = EpochClock.capturarAgora();
        LigacaoControlador lig = LigacaoControlador.abrir(LigacaoControlador.carregar(cli), cli, 1, relogio,
                relogio.paraEpochNanos(System.nanoTime()), null, LigacaoControlador.comRegravacao(
                        LigacaoControladorTest.pecasDeTeste(AtuadorFalso.proibido(), 10 * MS), clientes()));
        assertEquals(RegravacaoLogout.Modo.ENXUTA, lig.regravacao().modo());
        SessionOps.OuvinteDeLogout no1 = lig.ouvinteDeLogout(ROT.get(0));
        lig.ouvinteDeViolacao().violacao("I1", "x");
        Thread.sleep(400); // algumas janelas de 100 ms em CONSERVADOR, sem sonda de defasagem (sem suspeito)
        no1.logoutConfirmado("s", relogio.paraEpochNanos(System.nanoTime()));
        Thread.sleep(150);
        assertEquals(List.of(), lig.regravacao().linhas(), "sem suspeito no teto a janela nao abre");
        lig.close();
        List<String> csv = Files.readAllLines(dir.resolve("regravacoes-rep-001.csv"), StandardCharsets.UTF_8);
        assertEquals(List.of(RegravacaoLogout.CABECALHO), csv);
        List<JsonNode> dec = LigacaoControladorTest.ler(dir.resolve("decisoes-rep-001.jsonl"));
        JsonNode meta = dec.get(0);
        assertEquals(FormatoJsonl.ESQUEMA_DECISOES_1_5, meta.get("esquema").asText());
        assertEquals("enxuta", meta.get("regravacao").get("modo").asText());
        List<String> camposMeta = new ArrayList<>();
        meta.get("regravacao").fieldNames().forEachRemaining(camposMeta::add);
        assertEquals(List.of("habilitada", "retroativa_ms", "periodo_ms", "modo"), camposMeta);
        JsonNode r = dec.get(dec.size() - 1).get("regravacao");
        assertEquals(1, r.get("logouts_confirmados").asLong());
        assertEquals(0, r.get("itens").asLong());
        assertEquals(0, r.get("fim_particao").asLong());
        assertEquals(0, r.get("aberturas_janela").asLong());
        assertTrue(r.get("transicoes_conservador").asLong() >= 1);
        assertTrue(lig.linhaRegravacao().contains(" modo=enxuta "), lig.linhaRegravacao());
    }
}
