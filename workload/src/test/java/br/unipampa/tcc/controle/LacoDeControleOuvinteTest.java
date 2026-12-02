package br.unipampa.tcc.controle;

import com.fasterxml.jackson.databind.JsonNode;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.atomic.AtomicLong;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Regravacao do logout: o ouvinte de decisao do laco (uma chamada por decisao, com o instante do
 * processamento, depois de entregar as acoes; uma excecao dele nao muda nada), o {@code decisoes} 1.5 so com a
 * regravacao na {@link MetaExecucao} e os campos extras do {@code fim} antes de {@code linhas_perdidas}.
 */
class LacoDeControleOuvinteTest {

    static final long S = 1_000_000_000L;

    @TempDir
    Path dir;

    record Chamada(long fimNs, Perfil perfil, boolean transicao, long agoraNs) {
    }

    final AtomicLong relogio = new AtomicLong();
    final ConcurrentLinkedQueue<ViolacaoObservada> violacoes = new ConcurrentLinkedQueue<>();
    final List<Chamada> chamadas = Collections.synchronizedList(new ArrayList<>());

    LacoDeControle montar(LacoDeControle.OuvinteDeDecisao ouvinte, MetaExecucao.Regravacao regravacao, String nome)
            throws IOException {
        ParametrosControlador p = ParametrosControlador.padrao();
        TrilhaJsonl obs = TrilhaJsonl.abrir(dir.resolve("observaveis-" + nome + ".jsonl"));
        TrilhaJsonl dec = TrilhaJsonl.abrir(dir.resolve("decisoes-" + nome + ".jsonl"));
        ExecutorDeAcoes ex = new ExecutorDeAcoes(ModoAtuacao.SHADOW, AtuadorFalso.proibido(), 2 * S, relogio::get,
                r -> dec.escrever(FormatoJsonl.acao(r)), new ExecutorDeAcoesTest.GanchoFalso());
        MetaExecucao meta = new MetaExecucao("teste-0", 1, ModoAtuacao.SHADOW, "S3", "async", 3, p, null, null,
                AgregadorDeJanela.TOLERANCIA_PADRAO_NS, S, 0L, "nulo", PoliticaDeAcao.NENHUMA.nome(), true, false,
                regravacao);
        return new LacoDeControle(new LacoDeControle.Componentes(meta,
                new AgregadorDeJanela(0L, p, Referencia.vazia()), new Controlador(p), fim -> LacoDeControleTest.OK,
                fim -> EstadoDefasagem.indeterminada(), () -> LacoDeControleTest.drenar(violacoes),
                PoliticaDeAcao.NENHUMA, ex, relogio::get, obs, dec, null, ouvinte));
    }

    void ticks(LacoDeControle l, int de, int ate) {
        for (int s = de; s <= ate; s++) {
            relogio.set(s * S);
            l.tick();
        }
    }

    @Test
    @DisplayName("uma chamada por decisao, com o perfil, a transicao e o instante do processamento")
    void umaPorDecisao() throws IOException {
        LacoDeControle l = montar((d, agora) -> chamadas.add(new Chamada(d.fimNs(), d.perfil(), d.transicao(), agora)),
                null, "a");
        violacoes.add(new ViolacaoObservada(ClasseViolacao.SEGURANCA, 9 * S));
        ticks(l, 0, 12);
        LacoDeControle.Resumo r = l.encerrar();
        assertEquals(r.janelas(), chamadas.size());
        assertEquals(List.of(5 * S, 10 * S), chamadas.stream().map(Chamada::fimNs).toList());
        assertEquals(new Chamada(10 * S, Perfil.CONSERVADOR, true, 11 * S), chamadas.get(1),
                "R1 na janela [5, 10), processada no tick de 11 s");
        assertEquals(Perfil.NORMAL, chamadas.get(0).perfil());
    }

    @Test
    @DisplayName("excecao do ouvinte e engolida: as mesmas decisoes, nenhum erro de tick")
    void excecaoEngolida() throws IOException {
        LacoDeControle l = montar((d, agora) -> {
            throw new IllegalStateException("ouvinte quebrado");
        }, null, "b");
        violacoes.add(new ViolacaoObservada(ClasseViolacao.SEGURANCA, 9 * S));
        ticks(l, 0, 12);
        LacoDeControle.Resumo r = l.encerrar();
        assertEquals(2, r.janelas());
        assertEquals(1, r.transicoes());
        assertEquals(0, r.errosTick());
    }

    @Test
    @DisplayName("decisoes 1.5 so com a regravacao na meta (campo regravacao); sem ela, 1.4 sem o campo; observaveis igual")
    void esquemaDaMeta() throws IOException {
        LacoDeControle com = montar(null, new MetaExecucao.Regravacao(true, 15_000, 1000), "c");
        com.encerrar(o -> { }, fd -> fd.put("extra_teste", 7));
        List<JsonNode> dec = LacoDeControleTest.ler(dir.resolve("decisoes-c.jsonl"));
        assertEquals("decisoes-controlador/1.5", dec.get(0).get("esquema").asText());
        JsonNode reg = dec.get(0).get("regravacao");
        assertTrue(reg.get("habilitada").asBoolean());
        assertEquals(15_000, reg.get("retroativa_ms").asLong());
        assertEquals(1000, reg.get("periodo_ms").asLong());
        assertTrue(dec.get(0).has("parametros_politica"), "a 1.5 mantem os campos da 1.4");
        JsonNode fim = dec.get(dec.size() - 1);
        List<String> campos = new ArrayList<>();
        fim.fieldNames().forEachRemaining(campos::add);
        assertEquals(List.of("extra_teste", "linhas_perdidas"), campos.subList(campos.size() - 2, campos.size()));
        JsonNode metaObs = LacoDeControleTest.ler(dir.resolve("observaveis-c.jsonl")).get(0);
        assertEquals(FormatoJsonl.ESQUEMA_OBSERVAVEIS, metaObs.get("esquema").asText());
        assertFalse(metaObs.has("regravacao"));

        LacoDeControle sem = montar(null, null, "d");
        sem.encerrar();
        List<JsonNode> dec2 = LacoDeControleTest.ler(dir.resolve("decisoes-d.jsonl"));
        assertEquals(FormatoJsonl.ESQUEMA_DECISOES, dec2.get(0).get("esquema").asText());
        assertFalse(dec2.get(0).has("regravacao"));
        assertFalse(dec2.get(dec2.size() - 1).has("extra_teste"));
        assertEquals("decisoes-controlador/1.5", FormatoJsonl.ESQUEMA_DECISOES_1_5);
    }
}
