package br.unipampa.tcc.controle;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.io.InputStream;
import java.net.URISyntaxException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.stream.Stream;
import java.util.zip.GZIPInputStream;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Reproducao offline das decisoes a partir dos registros gravados na avaliacao fatorial oficial.
 * Para cada linha {@code janela} do {@code observaveis} (decisoes 1.3), reconstroi a janela, o
 * S_top e o S_lag que o laco entregou ao nucleo, chama {@link Controlador#avaliar} com o {@code --controller-config}
 * da avaliacao e exige que {@link FormatoJsonl#decisao(Decisao, ModoAtuacao, long)} devolva, byte a byte, a linha
 * {@code decisao} gravada (com o {@code t_decisao_ns} gravado, o unico campo que nao sai do nucleo). Exige tambem que
 * a linha da decisoes 1.4 seja a mesma linha com {@code custo_avaliar_ns} e {@code custo_resumos_ns} acrescentados
 * no fim: os campos de custo nao mudam nenhuma decisao nem nenhum byte dos outros campos.
 *
 * <p>Registros em {@code src/test/resources/reproducao-4b96798} (oito execucoes: F1, F2 nos quatro bracos, F3, F4 e
 * sem falha; ver o LEIA-ME). Com {@code -Dreproducao.dir=<campanha-s3-fatorial>} e
 * {@code -Dreproducao.config=<controlador-avaliacao-s3.json>}, o teste {@link #pastaOficialInteira()} repete a
 * conferencia em toda execucao da pasta com as duas trilhas.</p>
 */
class ReproducaoOfflineDecisoesTest {

    private static final ObjectMapper JSON = new ObjectMapper();

    static Path recursos() throws URISyntaxException {
        return Path.of(ReproducaoOfflineDecisoesTest.class.getResource("/reproducao-4b96798/LEIA-ME.txt").toURI())
                .getParent();
    }

    static List<String> linhas(Path p) throws IOException {
        byte[] b;
        if (p.getFileName().toString().endsWith(".gz")) {
            try (InputStream in = new GZIPInputStream(Files.newInputStream(p))) {
                b = in.readAllBytes();
            }
        } else {
            b = Files.readAllBytes(p);
        }
        List<String> r = new ArrayList<>();
        for (String l : new String(b, StandardCharsets.UTF_8).split("\n")) {
            if (!l.isEmpty()) {
                r.add(l);
            }
        }
        return r;
    }

    static Janela janela(JsonNode n) {
        JsonNode v = n.get("viol");
        return new Janela(n.get("t_ini_ns").asLong(), n.get("t_fim_ns").asLong(), n.get("total").asLong(),
                n.get("erros").asLong(), n.get("unavailable").asLong(), n.get("n_lat").asLong(),
                n.get("exced").asLong(), v.get("seguranca").asLong(), v.get("i2_esperada").asLong());
    }

    static EstadoTopologia topologia(JsonNode n) {
        JsonNode t = n.get("top");
        return new EstadoTopologia(t.get("disponivel").asBoolean(), t.get("amostras").asInt(), t.get("anomalas").asInt(),
                t.get("nos_min").asInt());
    }

    static EstadoDefasagem defasagem(JsonNode n) {
        JsonNode l = n.get("lag");
        return new EstadoDefasagem(EstadoDefasagem.Nivel.valueOf(l.get("nivel").asText()),
                l.get("no_suspeito").isNull() ? null : l.get("no_suspeito").asText(),
                l.get("lag_max_ms").isNull() ? null : l.get("lag_max_ms").asDouble(), l.get("amostras").asInt());
    }

    /** Reproduz uma execucao; devolve o numero de decisoes conferidas. */
    static int reproduzir(String nome, List<String> obs, List<String> dec, ParametrosControlador p) throws IOException {
        JsonNode metaObs = JSON.readTree(obs.get(0));
        JsonNode metaDec = JSON.readTree(dec.get(0));
        assertEquals("meta", metaObs.get("tipo").asText(), nome);
        assertEquals("meta", metaDec.get("tipo").asText(), nome);
        assertEquals(p.sha256(), metaDec.get("param_sha256").asText(), nome + ": --controller-config de outra execucao");
        ModoAtuacao modo = ModoAtuacao.valueOf(metaDec.get("modo").asText().toUpperCase(java.util.Locale.ROOT));
        List<JsonNode> janelas = new ArrayList<>();
        for (String l : obs.subList(1, obs.size())) {
            JsonNode n = JSON.readTree(l);
            if ("janela".equals(n.get("tipo").asText())) {
                janelas.add(n);
            }
        }
        List<String> decisoes = new ArrayList<>();
        for (String l : dec.subList(1, dec.size())) {
            if ("decisao".equals(JSON.readTree(l).get("tipo").asText())) {
                decisoes.add(l);
            }
        }
        assertEquals(janelas.size(), decisoes.size(), nome + ": uma decisao por janela");
        Controlador c = new Controlador(p);
        for (int i = 0; i < janelas.size(); i++) {
            String gravada = decisoes.get(i);
            long tDecisao = JSON.readTree(gravada).get("t_decisao_ns").asLong();
            Decisao d = c.avaliar(janela(janelas.get(i)), topologia(janelas.get(i)), defasagem(janelas.get(i)));
            assertEquals(gravada, JSON.writeValueAsString(FormatoJsonl.decisao(d, modo, tDecisao)),
                    nome + ": decisao " + i + " (t_fim_ns " + d.fimNs() + ") difere do registro gravado");
            String v14 = JSON.writeValueAsString(FormatoJsonl.decisao(d, modo, tDecisao, 1234L, 56L));
            assertEquals(gravada.substring(0, gravada.length() - 1) + ",\"custo_avaliar_ns\":1234,\"custo_resumos_ns\":56}",
                    v14, nome + ": decisoes 1.4 = a linha 1.3 com os dois campos no fim");
        }
        return janelas.size();
    }

    @Test
    @DisplayName("reproducao offline: as decisoes de oito execucoes da avaliacao oficial saem byte a byte iguais")
    void registrosDourados() throws Exception {
        Path base = recursos();
        ParametrosControlador p = ParametrosControlador.deJson(base.resolve("controlador-avaliacao-s3.json"));
        int execs = 0;
        int decisoes = 0;
        try (Stream<Path> s = Files.list(base)) {
            for (Path d : s.filter(Files::isDirectory).sorted().toList()) {
                decisoes += reproduzir(d.getFileName().toString(), linhas(d.resolve("observaveis.jsonl.gz")),
                        linhas(d.resolve("decisoes.jsonl.gz")), p);
                execs++;
            }
        }
        assertEquals(8, execs);
        assertTrue(decisoes >= 8 * 60, "decisoes conferidas: " + decisoes);
    }

    @Test
    @DisplayName("reproducao offline da pasta oficial inteira (so com -Dreproducao.dir e -Dreproducao.config)")
    void pastaOficialInteira() throws Exception {
        String dir = System.getProperty("reproducao.dir");
        String cfg = System.getProperty("reproducao.config");
        Assumptions.assumeTrue(dir != null && cfg != null, "sem -Dreproducao.dir/-Dreproducao.config");
        ParametrosControlador p = ParametrosControlador.deJson(Path.of(cfg));
        int execs = 0;
        int decisoes = 0;
        try (Stream<Path> s = Files.list(Path.of(dir))) {
            for (Path d : s.filter(x -> x.getFileName().toString().startsWith("exec-")).sorted().toList()) {
                Path o = d.resolve("observaveis-rep-001.jsonl");
                Path q = d.resolve("decisoes-rep-001.jsonl");
                if (!Files.isRegularFile(o) || !Files.isRegularFile(q)) {
                    continue;
                }
                decisoes += reproduzir(d.getFileName().toString(), linhas(o), linhas(q), p);
                execs++;
            }
        }
        System.out.println("REPRODUCAO-OFFLINE execucoes=" + execs + " decisoes=" + decisoes);
        assertTrue(execs > 0);
    }
}
