package br.unipampa.tcc.session;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Regravacao do logout, modo enxuto: gatilho (so logouts confirmados pelo suspeito, mais os dos
 * {@code retroativa_ms} antes da abertura), janela (so com CONSERVADOR e suspeito identificado), alvo (todos os nos
 * menos o suspeito), fim da particao ({@code FIM_PARTICAO} na fila e em curso) e o modo completo inalterado
 * (contadores e linha do stdout). Armazens falsos de {@link RegravacaoLogoutTest}.
 */
class RegravacaoLogoutEnxutaTest {

    static final long MS = 1_000_000L;
    static final long S = 1_000_000_000L;
    static final List<String> ROT = RegravacaoLogoutTest.ROT;           // h:1, h:2, h:3 (Hot Rod)
    static final List<String> ROT_REST = RegravacaoLogoutTest.ROT_REST; // r:1, r:2, r:3 (sonda de defasagem)
    static final Instant PAREDE = Instant.parse("2026-11-16T12:00:00Z");

    /** Contadores do modo completo, na ordem do {@code fim} do decisoes 1.5. */
    static final List<String> CONTADORES_COMPLETA = List.of("logouts_confirmados", "logouts_alerta",
            "logouts_retroativa", "itens", "ja_invalida", "regravada", "ausente", "recusada", "prazo", "transbordo",
            "retroativa_descartadas", "transicoes_conservador", "tentativas", "leituras", "escritas", "escritas_aceitas",
            "logouts_apos_encerramento", "erros_laco", "threads");

    final AtomicLong relogio = new AtomicLong(100 * S);
    final List<RegravacaoLogoutTest.ArmazemNo> nos = List.of(new RegravacaoLogoutTest.ArmazemNo(),
            new RegravacaoLogoutTest.ArmazemNo(), new RegravacaoLogoutTest.ArmazemNo());

    RegravacaoLogout nova(RegravacaoLogout.Modo modo) {
        return new RegravacaoLogout(ROT, ROT_REST, new ArrayList<>(nos), 15_000, 1000, 100, relogio::get,
                Clock.fixed(PAREDE, ZoneOffset.UTC), () -> { }, modo);
    }

    RegravacaoLogout enxuta() {
        return nova(RegravacaoLogout.Modo.ENXUTA);
    }

    static List<String> resumo(RegravacaoLogout r) {
        return r.linhas().stream().map(x -> x.sid() + ">" + x.alvo() + ":" + x.motivoAlvo() + ":" + x.origem()).toList();
    }

    // ------------------------------------------------------------------ modo e alvo

    @Test
    @DisplayName("modo: completa e enxuta pelo rotulo; outro valor e recusado; o construtor antigo e o completo")
    void modos() {
        assertSame(RegravacaoLogout.Modo.COMPLETA, RegravacaoLogout.Modo.de("completa"));
        assertSame(RegravacaoLogout.Modo.ENXUTA, RegravacaoLogout.Modo.de("enxuta"));
        assertThrows(IllegalArgumentException.class, () -> RegravacaoLogout.Modo.de("ENXUTA"));
        assertThrows(IllegalArgumentException.class, () -> RegravacaoLogout.Modo.de("lado-oposto"));
        RegravacaoLogout antigo = new RegravacaoLogout(ROT, ROT_REST, new ArrayList<>(nos), 15_000, 1000, 100,
                relogio::get, Clock.fixed(PAREDE, ZoneOffset.UTC), () -> { });
        assertSame(RegravacaoLogout.Modo.COMPLETA, antigo.modo());
    }

    @Test
    @DisplayName("alvo do enxuto: todos os nos menos o suspeito (os saudaveis), motivo lado-oposto; sem suspeito, nenhum")
    void alvosEnxuta() {
        assertEquals(new RegravacaoLogout.Alvos(List.of(0, 1), RegravacaoLogout.MotivoAlvo.LADO_OPOSTO),
                RegravacaoLogout.alvosEnxuta(2, 3));
        assertEquals(new RegravacaoLogout.Alvos(List.of(1, 2, 3), RegravacaoLogout.MotivoAlvo.LADO_OPOSTO),
                RegravacaoLogout.alvosEnxuta(0, 4));
        assertEquals(new RegravacaoLogout.Alvos(List.of(0), RegravacaoLogout.MotivoAlvo.LADO_OPOSTO),
                RegravacaoLogout.alvosEnxuta(1, 2));
        assertEquals(List.of(), RegravacaoLogout.alvosEnxuta(-1, 3).indices());
        assertEquals(List.of(), RegravacaoLogout.alvosEnxuta(3, 3).indices(), "suspeito fora dos nos: nenhum alvo");
    }

    // ------------------------------------------------------------------ gatilho

    @Test
    @DisplayName("gatilho: com a janela aberta so o logout do suspeito entra (na hora, nos dois saudaveis); o de outro "
            + "no e so contado")
    void soLogoutDoSuspeito() {
        RegravacaoLogout r = enxuta();
        r.aoDecidir(true, "r:3", relogio.get()); // alarme com o suspeito h:3 (indice 2)
        r.logoutConfirmado("de-h1", 0, "h:1", relogio.get());
        r.logoutConfirmado("de-h2", 1, "h:2", relogio.get());
        relogio.addAndGet(MS);
        r.logoutConfirmado("de-h3", 2, "h:3", relogio.get());
        assertEquals(List.of("de-h3>h:1:lado-oposto:alerta", "de-h3>h:2:lado-oposto:alerta"), resumo(r));
        assertEquals(relogio.get(), r.linhas().get(0).tEnfileiradaNs(), "por evento, na hora");
        Map<String, Long> c = r.contadores();
        assertEquals(3, c.get("logouts_confirmados"));
        assertEquals(1, c.get("logouts_alerta"));
        assertEquals(2, c.get("logouts_fora_do_suspeito"));
        assertEquals(2, c.get("itens"));
        assertEquals(1, c.get("aberturas_janela"));
    }

    @Test
    @DisplayName("retroativa: na abertura entram so os logouts do suspeito dos ultimos 15 s antes do alarme; o resto "
            + "nao, e nada entra antes do alarme")
    void retroativaSoDoSuspeito() {
        RegravacaoLogout r = enxuta();
        relogio.set(1 * S);
        r.logoutConfirmado("velho", 2, "h:3", 1 * S);
        relogio.set(10 * S);
        r.logoutConfirmado("limite", 2, "h:3", 10 * S);
        relogio.set(12 * S);
        r.logoutConfirmado("outro-no", 0, "h:1", 12 * S);
        relogio.set(20 * S);
        r.logoutConfirmado("novo", 2, "h:3", 20 * S);
        r.aoDecidir(false, "r:3", 21 * S); // suspeito no teto, mas ainda NORMAL (antes do alarme)
        relogio.set(22 * S);
        r.logoutConfirmado("pre-alarme", 2, "h:3", 22 * S);
        assertEquals(List.of(), r.linhas(), "sem o alarme nada e disparado");

        relogio.set(25 * S);
        r.aoDecidir(true, "r:3", 25 * S); // alarme: corte = 10 s
        assertEquals(List.of("limite>h:1:lado-oposto:retroativa", "limite>h:2:lado-oposto:retroativa",
                "novo>h:1:lado-oposto:retroativa", "novo>h:2:lado-oposto:retroativa",
                "pre-alarme>h:1:lado-oposto:retroativa", "pre-alarme>h:2:lado-oposto:retroativa"), resumo(r));
        for (RegravacaoLogout.Linha x : r.linhas()) {
            assertEquals(25 * S, x.tEnfileiradaNs());
            assertEquals("h:3", x.noLogout());
        }
        Map<String, Long> c = r.contadores();
        assertEquals(3, c.get("logouts_retroativa"));
        assertEquals(1, c.get("transicoes_conservador"));
        assertEquals(1, c.get("aberturas_janela"));
        r.aoDecidir(true, "r:3", 26 * S); // janela continua aberta: nada se repete
        assertEquals(6, r.linhas().size());
    }

    // ------------------------------------------------------------------ janela

    @Test
    @DisplayName("janela: CONSERVADOR sem suspeito nao dispara; com o suspeito abre (retroativa); sem ele fecha e nada "
            + "novo entra")
    void soComSuspeitoIdentificado() {
        RegravacaoLogout r = enxuta();
        relogio.set(30 * S);
        r.aoDecidir(true, null, 30 * S); // alarme sem suspeito no teto (latencia, por exemplo)
        relogio.set(31 * S);
        r.logoutConfirmado("a", 2, "h:3", 31 * S);
        assertEquals(List.of(), r.linhas(), "sem suspeito identificado, nada");
        relogio.set(34 * S);
        r.aoDecidir(true, "h:3", 34 * S); // o suspeito aparece (rotulo do Hot Rod tambem acha o no)
        assertEquals(List.of("a>h:1:lado-oposto:retroativa", "a>h:2:lado-oposto:retroativa"), resumo(r));
        relogio.set(38 * S);
        r.aoDecidir(true, null, 38 * S); // fim da particao: o suspeito deixa de ser identificado
        relogio.set(39 * S);
        r.logoutConfirmado("b", 2, "h:3", 39 * S);
        assertEquals(2, r.linhas().size(), "com a janela fechada nada novo entra");
        Map<String, Long> c = r.contadores();
        assertEquals(1, c.get("aberturas_janela"));
        assertEquals(1, c.get("fechamentos_janela"));
        assertEquals(0, c.get("logouts_fora_do_suspeito"), "com a janela fechada nao e contado como fora do suspeito");
    }

    @Test
    @DisplayName("janela: R4 (saida de CONSERVADOR) tambem fecha; a reabertura com o mesmo suspeito pega o buffer "
            + "do intervalo, sem repetir o que ja entrou")
    void fechaNoR4EReabre() {
        RegravacaoLogout r = enxuta();
        relogio.set(40 * S);
        r.aoDecidir(true, "r:3", 40 * S);
        r.logoutConfirmado("a", 2, "h:3", 40 * S);
        r.aoDecidir(false, "r:3", 41 * S); // R4
        relogio.set(42 * S);
        r.logoutConfirmado("b", 2, "h:3", 42 * S);
        assertEquals(List.of("a", "a"), r.linhas().stream().map(RegravacaoLogout.Linha::sid).toList());
        r.aoDecidir(true, "r:3", 43 * S);
        assertEquals(List.of("a:alerta", "a:alerta", "b:retroativa", "b:retroativa"),
                r.linhas().stream().map(x -> x.sid() + ":" + x.origem()).toList());
        assertEquals(2, r.contadores().get("aberturas_janela"));
        assertEquals(1, r.contadores().get("fechamentos_janela"));
    }

    // ------------------------------------------------------------------ fim da particao

    @Test
    @DisplayName("fim da particao: item na fila sai FIM_PARTICAO no instante da decisao; terminal fica como esta; "
            + "nenhuma tentativa depois")
    void fimDaParticaoNaFila() {
        nos.get(0).semear("s", RegravacaoLogoutTest.valida("s"));
        nos.get(1).semear("s", RegravacaoLogoutTest.valida("s"));
        nos.get(1).falhasEscrita.add(RegravacaoLogoutTest.transporte()); // h:2: a escrita fica presa (outro lado)
        RegravacaoLogout r = enxuta();
        r.aoDecidir(true, "r:3", relogio.get());
        r.logoutConfirmado("s", 2, "h:3", relogio.get());
        assertEquals(2, r.rodada());
        Map<String, RegravacaoLogout.Desfecho> d = new java.util.HashMap<>();
        r.linhas().forEach(x -> d.put(x.alvo(), x.desfecho()));
        assertEquals(RegravacaoLogout.Desfecho.REGRAVADA, d.get("h:1"));
        assertNull(d.get("h:2"), "h:2 tenta de novo");

        relogio.addAndGet(5 * S);
        long fim = relogio.get();
        r.aoDecidir(true, null, fim);
        RegravacaoLogout.Linha h2 = r.linhas().stream().filter(x -> x.alvo().equals("h:2")).findFirst().orElseThrow();
        assertEquals(RegravacaoLogout.Desfecho.FIM_PARTICAO, h2.desfecho());
        assertEquals(fim, h2.tDesfechoNs());
        assertEquals("VALID", h2.lidoPrimeiro());
        assertEquals(1, h2.tentativas());
        relogio.addAndGet(5 * S);
        int escritas = nos.get(1).escritas;
        assertEquals(0, r.rodada(), "nada devido depois do fim da particao");
        assertEquals(escritas, nos.get(1).escritas);
        Map<String, Long> c = r.contadores();
        assertEquals(1, c.get("fim_particao"));
        assertEquals(1, c.get("regravada"));
        assertEquals(2, c.get("itens"));
        r.close();
        assertEquals(0, r.contadores().get("prazo"), "o encerramento nao mexe no que ja terminou");
    }

    @Test
    @DisplayName("fim da particao com a tentativa em curso: sai FIM_PARTICAO no fim dela, salvo se ela terminou o item")
    void fimDaParticaoEmCurso() {
        RegravacaoLogout r = enxuta();
        AtomicBoolean decidiu = new AtomicBoolean();
        // h:1 da erro de transporte (nao terminal); durante a chamada o laco decide sem suspeito
        nos.get(0).falhasLeitura.add(RegravacaoLogoutTest.transporte());
        nos.get(0).aoChamar = () -> {
            if (decidiu.compareAndSet(false, true)) {
                r.aoDecidir(true, null, relogio.get());
            }
            relogio.addAndGet(2 * MS);
        };
        // h:2 le INVALID: terminal na mesma tentativa, mesmo com a decisao no meio
        nos.get(1).semear("s", RegravacaoLogoutTest.valida("s").invalidar(SessionState.Motivo.LOGOUT, PAREDE));
        r.aoDecidir(true, "r:3", relogio.get());
        r.logoutConfirmado("s", 2, "h:3", relogio.get());
        assertEquals(1, r.rodada(), "a decisao no meio da primeira tentativa tira o segundo item da fila");
        Map<String, RegravacaoLogout.Desfecho> d = new java.util.HashMap<>();
        r.linhas().forEach(x -> d.put(x.alvo(), x.desfecho()));
        assertEquals(RegravacaoLogout.Desfecho.FIM_PARTICAO, d.get("h:1"), "em curso: sai no fim da tentativa");
        assertEquals(RegravacaoLogout.Desfecho.FIM_PARTICAO, d.get("h:2"), "na fila: sai na decisao");
        RegravacaoLogout.Linha h1 = r.linhas().get(0);
        assertEquals(1, h1.tentativas(), "a tentativa em curso conta");
        assertEquals("ERRO", h1.lidoPrimeiro());
        assertEquals(0, r.contadores().get("prazo"));
    }

    @Test
    @DisplayName("fim da particao com a tentativa em curso que le INVALID: o desfecho e o da tentativa")
    void tentativaTerminalVence() {
        RegravacaoLogout r = enxuta();
        AtomicBoolean decidiu = new AtomicBoolean();
        nos.get(0).semear("s", RegravacaoLogoutTest.valida("s").invalidar(SessionState.Motivo.LOGOUT, PAREDE));
        nos.get(0).aoChamar = () -> {
            if (decidiu.compareAndSet(false, true)) {
                r.aoDecidir(true, null, relogio.get());
            }
        };
        r.aoDecidir(true, "r:3", relogio.get());
        r.logoutConfirmado("s", 2, "h:3", relogio.get());
        r.rodada();
        assertEquals(RegravacaoLogout.Desfecho.JA_INVALIDA, r.linhas().get(0).desfecho());
        assertEquals(RegravacaoLogout.Desfecho.FIM_PARTICAO, r.linhas().get(1).desfecho());
    }

    @Test
    @DisplayName("troca de suspeito: os itens do anterior saem FIM_PARTICAO; a janela reabre para o novo (retroativa)")
    void trocaDeSuspeito() {
        nos.get(0).falhasLeitura.add(RegravacaoLogoutTest.transporte());
        nos.get(1).falhasLeitura.add(RegravacaoLogoutTest.transporte());
        RegravacaoLogout r = enxuta();
        relogio.set(50 * S);
        r.aoDecidir(true, "r:3", 50 * S);
        r.logoutConfirmado("de-h3", 2, "h:3", 50 * S);
        relogio.set(51 * S);
        r.logoutConfirmado("de-h2", 1, "h:2", 51 * S); // fora do suspeito: so contado e guardado
        assertEquals(2, r.rodada());
        relogio.set(54 * S);
        r.aoDecidir(true, "r:2", 54 * S);
        List<RegravacaoLogout.Linha> l = r.linhas();
        assertEquals(List.of("de-h3>h:1:lado-oposto:alerta", "de-h3>h:2:lado-oposto:alerta",
                "de-h2>h:1:lado-oposto:retroativa", "de-h2>h:3:lado-oposto:retroativa"), resumo(r));
        assertEquals(RegravacaoLogout.Desfecho.FIM_PARTICAO, l.get(0).desfecho());
        assertEquals(RegravacaoLogout.Desfecho.FIM_PARTICAO, l.get(1).desfecho());
        assertNull(l.get(2).desfecho());
        assertEquals(2, r.contadores().get("aberturas_janela"));
        assertEquals(1, r.contadores().get("fechamentos_janela"));
    }

    // ------------------------------------------------------------------ saida

    @Test
    @DisplayName("contadores: o completo sai com as chaves de 15/11; o enxuto acrescenta quatro no fim")
    void contadores() {
        assertEquals(CONTADORES_COMPLETA, new ArrayList<>(nova(RegravacaoLogout.Modo.COMPLETA).contadores().keySet()));
        List<String> enx = new ArrayList<>(CONTADORES_COMPLETA);
        enx.addAll(List.of("fim_particao", "logouts_fora_do_suspeito", "aberturas_janela", "fechamentos_janela"));
        assertEquals(enx, new ArrayList<>(enxuta().contadores().keySet()));
    }

    @Test
    @DisplayName("linha do stdout: modo=enxuta so no enxuto; o completo sai como em 15/11")
    void linhaResumo() {
        String c = nova(RegravacaoLogout.Modo.COMPLETA).linhaResumo();
        assertTrue(c.startsWith("Regravacao: retroativa_ms=15000 periodo_ms=1000 logouts_confirmados=0"), c);
        assertFalse(c.contains("modo="), c);
        String e = enxuta().linhaResumo();
        assertTrue(e.startsWith("Regravacao: retroativa_ms=15000 periodo_ms=1000 modo=enxuta logouts_confirmados=0"), e);
        assertTrue(e.contains(" fim_particao=0 "), e);
    }

    @Test
    @DisplayName("modo completo nao muda: logout de outro no em CONSERVADOR continua entrando (todos/saudaveis)")
    void completoSemMudanca() {
        RegravacaoLogout r = nova(RegravacaoLogout.Modo.COMPLETA);
        r.aoDecidir(true, "r:3", relogio.get());
        r.logoutConfirmado("x", 0, "h:1", relogio.get());
        r.aoDecidir(true, null, relogio.get());
        r.logoutConfirmado("y", 1, "h:2", relogio.get());
        assertEquals(List.of("x>h:2:saudaveis:alerta", "y>h:1:todos:alerta", "y>h:3:todos:alerta"), resumo(r));
        assertTrue(r.linhas().stream().noneMatch(x -> x.desfecho() == RegravacaoLogout.Desfecho.FIM_PARTICAO));
        assertFalse(r.contadores().containsKey("fim_particao"));
    }
}
