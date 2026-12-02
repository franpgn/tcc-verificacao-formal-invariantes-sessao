package br.unipampa.tcc.session;

import br.unipampa.tcc.controle.MedidorDeCustoJvm;
import org.HdrHistogram.Histogram;
import org.infinispan.client.hotrod.exceptions.HotRodClientException;
import org.infinispan.client.hotrod.exceptions.TransportException;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Regravacao do logout: escolha de alvos, janela retroativa, fila com repeticao e desfechos sobre armazens
 * falsos (um por no, o "lado" de cada no), I4 (nunca troca o motivo de uma sessao INVALID), encerramento (PRAZO), a
 * thread propria e o isolamento em relacao a {@link SessionOps} (nenhum evento, latencia, auditor nem aviso ao
 * controlador).
 */
class RegravacaoLogoutTest {

    static final long MS = 1_000_000L;
    static final long S = 1_000_000_000L;
    static final List<String> ROT = List.of("h:1", "h:2", "h:3");
    /** Rotulos da sonda de defasagem (REST), de proposito diferentes dos do Hot Rod. */
    static final List<String> ROT_REST = List.of("r:1", "r:2", "r:3");
    static final Instant CRIADA = Instant.parse("2026-11-15T10:00:00Z");
    static final Instant PAREDE = Instant.parse("2026-11-15T12:00:00Z");
    static final String U = "u-reg";

    @TempDir
    Path dir;

    final AtomicLong relogio = new AtomicLong(100 * S);
    final AtomicInteger fechamentos = new AtomicInteger();

    /** Um armazem falso por no (o estado que cada lado do corte ve). */
    final List<ArmazemNo> nos = List.of(new ArmazemNo(), new ArmazemNo(), new ArmazemNo());

    RegravacaoLogout nova(long retroativaMs, int capacidade) {
        return new RegravacaoLogout(ROT, ROT_REST, new ArrayList<>(nos), retroativaMs, 1000, capacidade, relogio::get,
                Clock.fixed(PAREDE, ZoneOffset.UTC), fechamentos::incrementAndGet);
    }

    RegravacaoLogout nova() {
        return nova(15_000, RegravacaoLogout.CAPACIDADE_PADRAO);
    }

    static SessionState valida(String sid) {
        return SessionState.criar(sid, U, CRIADA);
    }

    /**
     * Armazem falso de um no: mapa com versao por escrita, falhas programaveis por operacao e o modo "escrita perdida"
     * (a substituicao responde aceita e nao aplica, como uma escrita assincrona que nao chegou ao dono).
     */
    static final class ArmazemNo implements ArmazemVersionado<SessionState> {
        final Map<String, Versionado<SessionState>> dados = new HashMap<>();
        long proxima = 10;
        final List<RuntimeException> falhasLeitura = new ArrayList<>();
        final List<RuntimeException> falhasEscrita = new ArrayList<>();
        boolean perdeEscrita;
        /** Chamado depois de cada leitura versionada (escrita concorrente injetada). */
        Runnable depoisDaLeitura = () -> { };
        /** Chamado no inicio de cada leitura versionada e de cada escrita condicional (avanca o relogio falso). */
        Runnable aoChamar = () -> { };
        int leituras;
        int escritas;

        synchronized void semear(String sid, SessionState s) {
            dados.put(sid, new Versionado<>(s, proxima++));
        }

        synchronized SessionState valor(String sid) {
            Versionado<SessionState> v = dados.get(sid);
            return v == null ? null : v.valor();
        }

        synchronized long versao(String sid) {
            return dados.get(sid).versao();
        }

        @Override
        public SessionState get(String chave) {
            return valor(chave);
        }

        @Override
        public synchronized SessionState put(String chave, SessionState valor) {
            Versionado<SessionState> a = dados.put(chave, new Versionado<>(valor, proxima++));
            return a == null ? null : a.valor();
        }

        @Override
        public java.util.Set<Map.Entry<String, SessionState>> entrySet() {
            throw new UnsupportedOperationException("a regravacao nunca varre o cache");
        }

        @Override
        public Versionado<SessionState> lerComVersao(String chave) {
            aoChamar.run();
            Versionado<SessionState> v;
            synchronized (this) {
                leituras++;
                if (!falhasLeitura.isEmpty()) {
                    throw falhasLeitura.remove(0);
                }
                v = dados.get(chave);
            }
            depoisDaLeitura.run();
            return v;
        }

        @Override
        public synchronized boolean substituirSeVersao(String chave, SessionState novo, long versao) {
            aoChamar.run();
            escritas++;
            if (!falhasEscrita.isEmpty()) {
                throw falhasEscrita.remove(0);
            }
            Versionado<SessionState> a = dados.get(chave);
            if (a == null || a.versao() != versao) {
                return false;
            }
            if (!perdeEscrita) {
                dados.put(chave, new Versionado<>(novo, proxima++));
            }
            return true;
        }
    }

    static RuntimeException indisponivel() {
        return new HotRodClientException("org.infinispan.partitionhandling.AvailabilityException: ISPN000306: Key "
                + "'x' is not available. Not all owners are in this partition");
    }

    static RuntimeException ignorado() {
        return new HotRodClientException("org.infinispan.server.hotrod.CacheUnavailableException");
    }

    static RuntimeException transporte() {
        return new TransportException("java.net.SocketTimeoutException: ReplaceIfUnmodifiedOperation timed out after "
                + "2000 ms", null);
    }

    static RegravacaoLogout.Linha unica(RegravacaoLogout r) {
        List<RegravacaoLogout.Linha> l = r.linhas();
        assertEquals(1, l.size(), "linhas: " + l);
        return l.get(0);
    }

    // ------------------------------------------------------------------ alvos

    @Test
    @DisplayName("alvos com suspeito no teto: X = S vai a um no do outro lado (menor indice); X != S vai aos outros "
            + "saudaveis (o suspeito so com 2 nos)")
    void alvosComSuspeito() {
        assertEquals(new RegravacaoLogout.Alvos(List.of(0), RegravacaoLogout.MotivoAlvo.LADO_OPOSTO),
                RegravacaoLogout.alvos(2, 2, 3));
        assertEquals(new RegravacaoLogout.Alvos(List.of(1), RegravacaoLogout.MotivoAlvo.LADO_OPOSTO),
                RegravacaoLogout.alvos(0, 0, 3));
        assertEquals(new RegravacaoLogout.Alvos(List.of(0), RegravacaoLogout.MotivoAlvo.SAUDAVEIS),
                RegravacaoLogout.alvos(1, 2, 3));
        assertEquals(new RegravacaoLogout.Alvos(List.of(1, 3, 4), RegravacaoLogout.MotivoAlvo.SAUDAVEIS),
                RegravacaoLogout.alvos(0, 2, 5));
        assertEquals(new RegravacaoLogout.Alvos(List.of(0, 1), RegravacaoLogout.MotivoAlvo.SAUDAVEIS),
                RegravacaoLogout.alvos(-1, 2, 3), "no do logout desconhecido: todos menos o suspeito");
        assertEquals(new RegravacaoLogout.Alvos(List.of(1), RegravacaoLogout.MotivoAlvo.SUSPEITO),
                RegravacaoLogout.alvos(0, 1, 2), "2 nos: sem outro saudavel, o suspeito");
        assertEquals(new RegravacaoLogout.Alvos(List.of(0), RegravacaoLogout.MotivoAlvo.LADO_OPOSTO),
                RegravacaoLogout.alvos(1, 1, 2), "2 nos, logout pelo suspeito: o outro no");
    }

    @Test
    @DisplayName("alvos sem suspeito no teto: todos os nos diferentes do que confirmou")
    void alvosSemSuspeito() {
        assertEquals(new RegravacaoLogout.Alvos(List.of(0, 2), RegravacaoLogout.MotivoAlvo.TODOS),
                RegravacaoLogout.alvos(1, -1, 3));
        assertEquals(new RegravacaoLogout.Alvos(List.of(1, 2, 3), RegravacaoLogout.MotivoAlvo.TODOS),
                RegravacaoLogout.alvos(0, -1, 4));
        assertEquals(new RegravacaoLogout.Alvos(List.of(0, 1, 2), RegravacaoLogout.MotivoAlvo.TODOS),
                RegravacaoLogout.alvos(-1, -1, 3), "no do logout desconhecido: todos");
        assertEquals(new RegravacaoLogout.Alvos(List.of(0, 2), RegravacaoLogout.MotivoAlvo.TODOS),
                RegravacaoLogout.alvos(1, 7, 3), "suspeito fora dos nos vale como sem suspeito");
    }

    @Test
    @DisplayName("os alvos sao resolvidos ao enfileirar, com o suspeito da ultima decisao (rotulo REST ou Hot Rod)")
    void alvosResolvidosAoEnfileirar() {
        RegravacaoLogout r = nova();
        r.aoDecidir(true, "r:3", relogio.get());
        r.logoutConfirmado("s1", 0, "h:1", relogio.get());
        r.logoutConfirmado("s2", 2, "h:3", relogio.get());
        r.aoDecidir(true, null, relogio.get());
        r.logoutConfirmado("s3", 1, "h:2", relogio.get());
        r.aoDecidir(true, "h:1", relogio.get()); // rotulo do Hot Rod tambem acha o no
        r.logoutConfirmado("s4", 1, "h:2", relogio.get());
        List<String> l = r.linhas().stream().map(x -> x.sid() + ">" + x.alvo() + ":" + x.motivoAlvo()).toList();
        assertEquals(List.of("s1>h:2:saudaveis", "s2>h:1:lado-oposto", "s3>h:1:todos", "s3>h:3:todos",
                "s4>h:3:saudaveis"), l);
    }

    // ------------------------------------------------------------------ gatilho e janela retroativa

    @Test
    @DisplayName("NORMAL guarda no buffer; a transicao enfileira os dos ultimos retroativa_ms; em CONSERVADOR, na hora")
    void retroativaNaTransicao() {
        RegravacaoLogout r = nova(15_000, 100);
        relogio.set(1 * S);
        r.logoutConfirmado("velho", 0, "h:1", 1 * S);
        relogio.set(10 * S);
        r.logoutConfirmado("limite", 0, "h:1", 10 * S);
        relogio.set(20 * S);
        r.logoutConfirmado("novo", 1, "h:2", 20 * S);
        r.aoDecidir(false, "r:3", 24 * S);
        assertEquals(List.of(), r.linhas(), "em NORMAL nada e enfileirado");

        relogio.set(25 * S);
        r.aoDecidir(true, "r:3", 25 * S); // corte = 10 s
        List<RegravacaoLogout.Linha> l = r.linhas();
        assertEquals(List.of("limite", "novo"), l.stream().map(RegravacaoLogout.Linha::sid).toList());
        for (RegravacaoLogout.Linha x : l) {
            assertEquals("retroativa", x.origem());
            assertEquals(25 * S, x.tEnfileiradaNs());
        }
        // S = h:3: "limite" (X = h:1) vai ao outro saudavel h:2; "novo" (X = h:2) vai a h:1
        assertEquals(List.of("h:2:saudaveis", "h:1:saudaveis"),
                l.stream().map(x -> x.alvo() + ":" + x.motivoAlvo()).toList());
        assertEquals(10 * S, l.get(0).tLogoutNs());

        r.aoDecidir(true, "r:3", 26 * S); // sem transicao: o buffer ja foi esvaziado
        assertEquals(2, r.linhas().size());
        relogio.set(27 * S);
        r.logoutConfirmado("alerta", 0, "h:1", 27 * S);
        List<RegravacaoLogout.Linha> l2 = r.linhas();
        assertEquals(3, l2.size(), "por evento: enfileirado na hora, sem rodada nem tique");
        assertEquals("alerta", l2.get(2).origem());
        assertEquals(27 * S, l2.get(2).tEnfileiradaNs());
        Map<String, Long> c = r.contadores();
        assertEquals(4, c.get("logouts_confirmados"));
        assertEquals(2, c.get("logouts_retroativa"));
        assertEquals(1, c.get("logouts_alerta"));
        assertEquals(1, c.get("transicoes_conservador"));
    }

    @Test
    @DisplayName("depois do R4 o buffer recomeca: a nova transicao nao repete logout ja enfileirado")
    void semDuplicarDepoisDoR4() {
        RegravacaoLogout r = nova(15_000, 100);
        r.aoDecidir(true, "r:2", 100 * S);
        r.logoutConfirmado("a", 0, "h:1", 101 * S);
        r.aoDecidir(false, null, 102 * S); // R4
        relogio.set(103 * S);
        r.logoutConfirmado("b", 0, "h:1", 103 * S);
        r.aoDecidir(true, "r:2", 104 * S);
        assertEquals(List.of("a:alerta", "b:retroativa"),
                r.linhas().stream().map(x -> x.sid() + ":" + x.origem()).toList());
        assertEquals(2, r.contadores().get("transicoes_conservador"));
    }

    @Test
    @DisplayName("retroativa_ms = 0: nada vai ao buffer e a transicao nao enfileira nada")
    void retroativaZero() {
        RegravacaoLogout r = nova(0, 100);
        r.logoutConfirmado("a", 0, "h:1", relogio.get());
        r.aoDecidir(true, "r:2", relogio.get());
        assertEquals(List.of(), r.linhas());
        assertEquals(0, r.contadores().get("logouts_retroativa"));
    }

    @Test
    @DisplayName("o buffer e limitado a capacidade: o mais antigo sai e e contado")
    void bufferLimitado() {
        RegravacaoLogout r = nova(15_000, 2);
        r.logoutConfirmado("a", 0, "h:1", relogio.get());
        r.logoutConfirmado("b", 0, "h:1", relogio.get());
        r.logoutConfirmado("c", 0, "h:1", relogio.get());
        r.aoDecidir(true, "r:2", relogio.get());
        assertEquals(List.of("b", "c"), r.linhas().stream().map(RegravacaoLogout.Linha::sid).toList());
        assertEquals(1, r.contadores().get("retroativa_descartadas"));
    }

    // ------------------------------------------------------------------ tentativas e desfechos

    @Test
    @DisplayName("VALID no alvo: substituicao condicional por INVALID/LOGOUT na forma do logout e releitura INVALID = REGRAVADA")
    void regravaValidPeloAlvo() {
        nos.get(2).semear("s", valida("s"));
        long v0 = nos.get(2).versao("s");
        RegravacaoLogout r = nova();
        r.aoDecidir(true, "r:2", relogio.get());
        r.logoutConfirmado("s", 0, "h:1", 99 * S);
        relogio.addAndGet(5 * MS);
        assertEquals(1, r.rodada());

        RegravacaoLogout.Linha x = unica(r);
        assertEquals(RegravacaoLogout.Desfecho.REGRAVADA, x.desfecho());
        assertEquals(1, x.tentativas());
        assertEquals("VALID", x.lidoPrimeiro());
        assertEquals("INVALID", x.lidoFinal());
        assertEquals(relogio.get(), x.tDesfechoNs());
        SessionState s = nos.get(2).valor("s");
        assertEquals(SessionState.Estado.INVALID, s.estado());
        assertEquals(SessionState.Motivo.LOGOUT, s.motivo());
        assertEquals("s", s.id());
        assertEquals(U, s.identidade());
        assertEquals(2L, s.versao(), "versao do conteudo + 1, como o logout");
        assertEquals(CRIADA, s.criadaEm());
        assertEquals(PAREDE, s.atualizadaEm(), "atualizadaEm = instante da escrita (relogio de parede)");
        assertTrue(nos.get(2).versao("s") > v0);
        assertEquals(0, nos.get(0).escritas + nos.get(1).escritas, "so o alvo e tocado");
        Map<String, Long> c = r.contadores();
        assertEquals(1, c.get("regravada"));
        assertEquals(2, c.get("leituras"));
        assertEquals(1, c.get("escritas"));
        assertEquals(1, c.get("escritas_aceitas"));
    }

    @Test
    @DisplayName("I4: sessao ja INVALID (qualquer motivo) = JA_INVALIDA, sem escrita; o motivo nunca muda")
    void jaInvalidaNuncaTrocaMotivo() {
        SessionState bloqueada = valida("s").invalidar(SessionState.Motivo.ADMIN_BLOCK, CRIADA);
        nos.get(2).semear("s", bloqueada);
        RegravacaoLogout r = nova();
        r.aoDecidir(true, "r:2", relogio.get());
        r.logoutConfirmado("s", 0, "h:1", relogio.get());
        r.rodada();
        RegravacaoLogout.Linha x = unica(r);
        assertEquals(RegravacaoLogout.Desfecho.JA_INVALIDA, x.desfecho());
        assertEquals("INVALID", x.lidoPrimeiro());
        assertEquals(0, nos.get(2).escritas, "nenhuma escrita sobre INVALID");
        assertSame(bloqueada, nos.get(2).valor("s"));
        assertEquals(SessionState.Motivo.ADMIN_BLOCK, nos.get(2).valor("s").motivo());
    }

    @Test
    @DisplayName("I4: a sessao vira INVALID entre a leitura e a escrita: a escrita condicional nao se aplica e o motivo fica")
    void versaoMudaEntreLeituraEEscrita() {
        ArmazemNo a = nos.get(2);
        a.semear("s", valida("s"));
        a.depoisDaLeitura = () -> {
            a.depoisDaLeitura = () -> { };
            a.put("s", valida("s").invalidar(SessionState.Motivo.ADMIN_BLOCK, CRIADA)); // outra invalidacao venceu
        };
        RegravacaoLogout r = nova();
        r.aoDecidir(true, "r:2", relogio.get());
        r.logoutConfirmado("s", 0, "h:1", relogio.get());
        r.rodada();
        assertNull(unica(r).desfecho(), "versao mudou: tentar de novo");
        relogio.addAndGet(1000 * MS);
        r.rodada();
        RegravacaoLogout.Linha x = unica(r);
        assertEquals(RegravacaoLogout.Desfecho.JA_INVALIDA, x.desfecho(), "nenhuma escrita nossa foi aceita");
        assertEquals(2, x.tentativas());
        assertEquals(SessionState.Motivo.ADMIN_BLOCK, a.valor("s").motivo());
    }

    @Test
    @DisplayName("chave ausente no alvo = AUSENTE")
    void ausente() {
        RegravacaoLogout r = nova();
        r.aoDecidir(true, "r:2", relogio.get());
        r.logoutConfirmado("s", 0, "h:1", relogio.get());
        r.rodada();
        RegravacaoLogout.Linha x = unica(r);
        assertEquals(RegravacaoLogout.Desfecho.AUSENTE, x.desfecho());
        assertEquals("AUSENTE", x.lidoPrimeiro());
        assertEquals("AUSENTE", x.lidoFinal());
    }

    @Test
    @DisplayName("RECUSADA e terminal: AvailabilityException e cache ignorado (AC-7) na leitura, e recusa na escrita")
    void recusada() {
        nos.get(0).falhasLeitura.add(indisponivel());
        nos.get(1).falhasLeitura.add(ignorado());
        nos.get(2).semear("s", valida("s"));
        nos.get(2).falhasEscrita.add(indisponivel());
        RegravacaoLogout r = nova();
        r.aoDecidir(true, null, relogio.get());
        r.logoutConfirmado("s", -1, "fora:9", relogio.get()); // no desconhecido, sem suspeito: os tres
        r.rodada();
        List<RegravacaoLogout.Linha> l = r.linhas();
        assertEquals(3, l.size());
        for (RegravacaoLogout.Linha x : l) {
            assertEquals(RegravacaoLogout.Desfecho.RECUSADA, x.desfecho(), x.toString());
            assertEquals(1, x.tentativas());
            assertEquals("fora:9", x.noLogout());
        }
        assertEquals("RECUSADA", l.get(0).lidoPrimeiro());
        assertEquals("RECUSADA", l.get(1).lidoPrimeiro());
        assertEquals("VALID", l.get(2).lidoPrimeiro(), "leu VALID e a escrita foi recusada");
        assertEquals(SessionState.Estado.VALID, nos.get(2).valor("s").estado());
        relogio.addAndGet(5 * S);
        assertEquals(0, r.rodada(), "terminal: nenhuma tentativa a mais");
    }

    @Test
    @DisplayName("falha de transporte: nova tentativa so depois do periodo (1000 ms), contado do fim da anterior")
    void transporteRepeteNoPeriodo() {
        nos.get(2).semear("s", valida("s"));
        nos.get(2).falhasLeitura.add(transporte());
        RegravacaoLogout r = nova();
        r.aoDecidir(true, "r:2", relogio.get());
        r.logoutConfirmado("s", 0, "h:1", relogio.get());
        assertEquals(1, r.rodada());
        RegravacaoLogout.Linha x = unica(r);
        assertNull(x.desfecho());
        assertEquals("ERRO", x.lidoPrimeiro());
        assertEquals(0, r.rodada(), "ainda nao devido");
        relogio.addAndGet(999 * MS);
        assertEquals(0, r.rodada(), "ainda nao devido");
        relogio.addAndGet(1 * MS);
        assertEquals(1, r.rodada());
        x = unica(r);
        assertEquals(RegravacaoLogout.Desfecho.REGRAVADA, x.desfecho());
        assertEquals(2, x.tentativas());
        assertEquals("ERRO", x.lidoPrimeiro());
        assertEquals("INVALID", x.lidoFinal());
    }

    @Test
    @DisplayName("escrita com erro de transporte nao e terminal; a seguinte regrava")
    void escritaComErroDeTransporte() {
        nos.get(2).semear("s", valida("s"));
        nos.get(2).falhasEscrita.add(transporte());
        RegravacaoLogout r = nova();
        r.aoDecidir(true, "r:2", relogio.get());
        r.logoutConfirmado("s", 0, "h:1", relogio.get());
        r.rodada();
        assertNull(unica(r).desfecho());
        assertEquals("VALID", unica(r).lidoFinal());
        relogio.addAndGet(1000 * MS);
        r.rodada();
        assertEquals(RegravacaoLogout.Desfecho.REGRAVADA, unica(r).desfecho());
    }

    @Test
    @DisplayName("escrita aceita mas a releitura ainda VALID: repete; INVALID depois de uma escrita aceita = REGRAVADA")
    void escritaAceitaMasReleituraValid() {
        ArmazemNo a = nos.get(2);
        a.semear("s", valida("s"));
        a.perdeEscrita = true;
        RegravacaoLogout r = nova();
        r.aoDecidir(true, "r:2", relogio.get());
        r.logoutConfirmado("s", 0, "h:1", relogio.get());
        r.rodada();
        RegravacaoLogout.Linha x = unica(r);
        assertNull(x.desfecho());
        assertEquals("VALID", x.lidoFinal());
        relogio.addAndGet(1000 * MS);
        r.rodada();
        assertNull(unica(r).desfecho(), "continua VALID");
        a.put("s", valida("s").invalidar(SessionState.Motivo.LOGOUT, CRIADA)); // a escrita aparece (vista nova)
        relogio.addAndGet(1000 * MS);
        r.rodada();
        x = unica(r);
        assertEquals(RegravacaoLogout.Desfecho.REGRAVADA, x.desfecho());
        assertEquals(3, x.tentativas());
        assertEquals(2, r.contadores().get("escritas_aceitas"));
    }

    @Test
    @DisplayName("fila limitada: acima da capacidade o (sid, alvo) e contado em transbordo e nao tem linha")
    void transbordo() {
        RegravacaoLogout r = nova(15_000, 2);
        r.aoDecidir(true, null, relogio.get());
        r.logoutConfirmado("a", 0, "h:1", relogio.get()); // alvos 1 e 2
        r.logoutConfirmado("b", 0, "h:1", relogio.get());
        assertEquals(2, r.linhas().size());
        assertEquals(2, r.contadores().get("transbordo"));
        r.rodada(); // os dois terminam AUSENTE e liberam a fila
        r.logoutConfirmado("c", 0, "h:1", relogio.get());
        assertEquals(4, r.linhas().size());
        assertEquals(2, r.contadores().get("transbordo"));
    }

    // ------------------------------------------------------------------ encerramento e saida

    @Test
    @DisplayName("encerramento: pendentes viram PRAZO no instante do fim, os clientes fecham; depois so conta")
    void encerramentoViraPrazo() {
        nos.get(2).semear("s", valida("s"));
        for (int i = 0; i < 5; i++) {
            nos.get(2).falhasLeitura.add(transporte());
        }
        RegravacaoLogout r = nova();
        r.aoDecidir(true, "r:2", relogio.get());
        r.logoutConfirmado("s", 0, "h:1", relogio.get());
        r.logoutConfirmado("t", 0, "h:1", relogio.get());
        r.rodada();
        relogio.set(200 * S);
        r.close();
        r.close();
        assertEquals(1, fechamentos.get(), "clientes fechados uma vez");
        for (RegravacaoLogout.Linha x : r.linhas()) {
            assertEquals(RegravacaoLogout.Desfecho.PRAZO, x.desfecho());
            assertEquals(200 * S, x.tDesfechoNs());
        }
        r.logoutConfirmado("u", 0, "h:1", relogio.get());
        r.aoDecidir(false, null, relogio.get());
        assertEquals(2, r.linhas().size());
        assertEquals(0, r.rodada());
        Map<String, Long> c = r.contadores();
        assertEquals(2, c.get("prazo"));
        assertEquals(1, c.get("logouts_apos_encerramento"));
        assertEquals(c.get("itens"), c.get("ja_invalida") + c.get("regravada") + c.get("ausente")
                + c.get("recusada") + c.get("prazo"), "conservacao dos itens");
    }

    @Test
    @DisplayName("CSV: cabecalho do contrato e uma linha por (sid, alvo); contadores na ordem do fim do decisoes 1.5")
    void csvEContadores() throws IOException {
        nos.get(2).semear("s", valida("s"));
        RegravacaoLogout r = nova();
        r.aoDecidir(true, "r:2", relogio.get());
        r.logoutConfirmado("s", 0, "h:1", 90 * S);
        relogio.addAndGet(3 * MS);
        r.rodada();
        r.close();
        Path p = dir.resolve("regravacoes-rep-001.csv");
        r.gravarCsv(p);
        List<String> linhas = Files.readAllLines(p, StandardCharsets.UTF_8);
        assertEquals("sid,no_logout,t_logout_ns,origem,alvo,motivo_alvo,t_enfileirada_ns,tentativas,desfecho,"
                + "t_desfecho_ns,estado_lido_primeiro,estado_lido_final,ms_em_chamadas,t_primeira_escrita_ns,"
                + "escritas_aceitas", linhas.get(0));
        assertEquals(2, linhas.size());
        assertEquals("s,h:1," + (90 * S) + ",alerta,h:3,saudaveis," + (100 * S) + ",1,REGRAVADA," + (100 * S + 3 * MS)
                + ",VALID,INVALID,0.000," + (100 * S + 3 * MS) + ",1", linhas.get(1));
        assertEquals(List.of("logouts_confirmados", "logouts_alerta", "logouts_retroativa", "itens", "ja_invalida",
                "regravada", "ausente", "recusada", "prazo", "transbordo", "retroativa_descartadas",
                "transicoes_conservador", "tentativas", "leituras", "escritas", "escritas_aceitas",
                "logouts_apos_encerramento", "erros_laco", "threads"), new ArrayList<>(r.contadores().keySet()));
        assertEquals(8, r.contadores().get("threads"));
        assertTrue(r.linhaResumo().startsWith("Regravacao: retroativa_ms=15000 periodo_ms=1000 logouts_confirmados=1"),
                r.linhaResumo());
    }

    @Test
    @DisplayName("8 threads controlador-regravacao-<k> (contam no custo do controlador) tratam o logout por evento")
    void threadPropria() throws Exception {
        nos.get(2).semear("s", valida("s"));
        RegravacaoLogout r = new RegravacaoLogout(ROT, ROT_REST, new ArrayList<>(nos), 15_000, 1000, 100,
                System::nanoTime, Clock.systemUTC(), fechamentos::incrementAndGet);
        r.iniciar();
        try {
            List<String> nomes = r.threads().stream().map(Thread::getName).sorted().toList();
            assertEquals(List.of("controlador-regravacao-0", "controlador-regravacao-1", "controlador-regravacao-2",
                    "controlador-regravacao-3", "controlador-regravacao-4", "controlador-regravacao-5",
                    "controlador-regravacao-6", "controlador-regravacao-7"), nomes);
            for (Thread t : r.threads()) {
                assertTrue(t.isDaemon() && t.isAlive(), t.getName());
                assertTrue(MedidorDeCustoJvm.doControlador(t.getName()), t.getName());
            }
            r.aoDecidir(true, "r:2", System.nanoTime());
            r.logoutConfirmado("s", 0, "h:1", System.nanoTime());
            long limite = System.nanoTime() + 5 * S;
            while (unica(r).desfecho() == null && System.nanoTime() < limite) {
                Thread.sleep(5);
            }
            assertEquals(RegravacaoLogout.Desfecho.REGRAVADA, unica(r).desfecho());
        } finally {
            r.close();
        }
        assertEquals(1, fechamentos.get());
        for (Thread t : r.threads()) {
            t.join(2000);
            assertTrue(!t.isAlive(), "a thread termina no encerramento: " + t.getName());
        }
    }

    // ------------------------------------------------------------------ isolamento

    @Test
    @DisplayName("a regravacao nao passa por SessionOps: nenhum evento, latencia, violacao nem aviso ao controlador")
    void naoPassaPorSessionOps() {
        // o logout confirmado vem de um SessionOps de verdade (no 0), sobre o armazem do lado dele
        FakeVersionado<SessionState> ladoX = new FakeVersionado<>();
        ladoX.semear("s", valida("s"));
        nos.get(1).semear("s", valida("s"));
        nos.get(2).semear("s", valida("s"));
        InvariantAuditor auditor = new InvariantAuditor();
        AtomicInteger avisos = new AtomicInteger();
        auditor.definirOuvinte((inv, chave) -> avisos.incrementAndGet());
        LatencyRegistry lat = new LatencyRegistry();
        EventCsvWriter eventos = new EventCsvWriter(WarmupPolicy.always());
        EpochClock ec = EpochClock.de(0, 0);
        SessionOps x = new SessionOps(ladoX, new FakeCaches.Cache<>(), lat, auditor, eventos, ec, "h:1", null,
                new ConcurrentHashMap<>());
        RegravacaoLogout r = nova();
        r.aoDecidir(true, null, relogio.get());
        int no = r.indiceDo("h:1");
        x.definirOuvinteDeLogout((sid, fimNs) -> r.logoutConfirmado(sid, no, "h:1", fimNs));

        assertEquals(OpResult.Code.OK_NOOP, x.logout("s").code());
        int eventosAntes = eventos.totalRegistrados();
        assertEquals(2, r.linhas().size(), "alvos h:2 e h:3");
        r.rodada();

        for (RegravacaoLogout.Linha l : r.linhas()) {
            assertEquals(RegravacaoLogout.Desfecho.REGRAVADA, l.desfecho());
        }
        assertEquals(0, auditor.total(), "nenhuma violacao registrada");
        assertEquals(0, avisos.get(), "o ouvinte de violacao do controlador nunca e chamado");
        assertEquals(eventosAntes, eventos.totalRegistrados(), "nenhum evento no CSV de eventos");
        Map<String, Long> cont = new HashMap<>();
        for (Map.Entry<String, Histogram> e : lat.snapshot().entrySet()) {
            cont.put(e.getKey(), e.getValue().getTotalCount());
        }
        assertEquals(Map.of("logout_ok", 1L), cont, "so a latencia do logout do usuario");
    }

    @Test
    @DisplayName("SessionOps so avisa o logout confirmado (logout_ok), com o end_ns do evento; nao o no-op nem o ausente")
    void soLogoutConfirmado() {
        FakeVersionado<SessionState> s = new FakeVersionado<>();
        s.semear("v", valida("v"));
        s.semear("i", valida("i").invalidar(SessionState.Motivo.LOGOUT, CRIADA));
        EventCsvWriter eventos = new EventCsvWriter(WarmupPolicy.always());
        SessionOps o = new SessionOps(s, new FakeCaches.Cache<>(), new LatencyRegistry(), new InvariantAuditor(),
                eventos, EpochClock.de(5_000, 0), "h:1", null, new ConcurrentHashMap<>());
        List<String> avisados = new ArrayList<>();
        List<Long> instantes = new ArrayList<>();
        o.definirOuvinteDeLogout((sid, fimNs) -> {
            avisados.add(sid);
            instantes.add(fimNs);
        });
        List<Long> fimDosEventos = new ArrayList<>();
        o.definirOuvinteDeEvento((op, ini, fim, rc) -> fimDosEventos.add(fim)); // o mesmo end_ns do CSV
        o.logout("v");
        o.logout("i");
        o.logout("ausente");
        assertEquals(List.of("v"), avisados);
        assertEquals(3, eventos.totalRegistrados());
        assertEquals(fimDosEventos.get(0), instantes.get(0), "o mesmo end_ns do evento Logout");
    }
}
