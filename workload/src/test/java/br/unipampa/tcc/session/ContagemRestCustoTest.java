package br.unipampa.tcc.session;

import br.unipampa.tcc.controle.AmostraCusto;
import br.unipampa.tcc.controle.FonteDeCusto;
import br.unipampa.tcc.controle.MedidorDeCustoJvm;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.net.URI;
import java.util.ArrayList;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Contagem de pedidos e envios HTTP do {@link ClienteAdminRest} e a fonte da linha {@code custo} montada pela
 * {@link LigacaoControlador} (observaveis 1.3, so registro). Usa o servidor falso do
 * {@link ConsultaSaudeRestTest} (Digest MD5, so 127.0.0.1).
 */
class ContagemRestCustoTest {

    final List<AutoCloseable> fechar = new ArrayList<>();

    @AfterEach
    void fecharTudo() throws Exception {
        for (AutoCloseable c : fechar) {
            c.close();
        }
    }

    ServidorAdminFalso servidor() throws IOException {
        ServidorAdminFalso s = new ServidorAdminFalso(ConsultaSaudeRestTest.saudeComDigest(ConsultaSaudeRestTest.USUARIO,
                ConsultaSaudeRestTest.SENHA, ServidorAdminFalso.Resp.de(200,
                        ConsultaSaudeRestTest.capturaReal("rep3-isn3-healthy-3nos.json")), new ArrayList<>()));
        fechar.add(s);
        return s;
    }

    @Test
    @DisplayName("pedidos conta uma vez por pedido; envios conta tambem a segunda ida do desafio Digest")
    void pedidosEEnvios() throws Exception {
        ServidorAdminFalso s = servidor();
        ClienteAdminRest c = new ClienteAdminRest(ConsultaSaudeRestTest.USUARIO, ConsultaSaudeRestTest.SENHA);
        assertEquals(0, c.pedidos());
        assertEquals(0, c.envios());
        URI u = URI.create(s.url() + ConsultaSaudeRestTest.ENDPOINT);
        assertTrue(c.pedir("GET", u, 2_000_000_000L).sucesso());
        assertEquals(1, c.pedidos());
        assertEquals(2, c.envios(), "o primeiro pedido recebe o desafio (401) e vai de novo");
        assertTrue(c.pedir("GET", u, 2_000_000_000L).sucesso());
        assertEquals(2, c.pedidos());
        assertEquals(3, c.envios(), "com o desafio guardado, uma ida so");
        assertEquals(c.envios(), s.pedidos().size(), "cada envio chegou ao servidor");
    }

    @Test
    @DisplayName("ConsultaSaudeRest: pedidos (consultas) e envios (do cliente dela)")
    void saude() throws Exception {
        ServidorAdminFalso s = servidor();
        ConsultaSaudeRest r = new ConsultaSaudeRest(List.of(s.url()), ConsultaSaudeRestTest.USUARIO,
                ConsultaSaudeRestTest.SENHA);
        r.consultar(0, 2_000_000_000L);
        r.consultar(0, 2_000_000_000L);
        assertEquals(2, r.pedidos());
        assertEquals(3, r.envios());
    }

    @Test
    @DisplayName("fonte de custo: pecas ausentes saem null; REST e JVM contados; custo da amostra >= 0")
    void fonteDeCusto() throws Exception {
        FonteDeCusto vazia = LigacaoControlador.fonteDeCusto(new MedidorDeCustoJvm(), null, List.of(), () -> null, null);
        AmostraCusto a = vazia.amostrar();
        assertNull(a.restSaudePedidos());
        assertNull(a.restAtuadorPedidos());
        assertNull(a.restGuardaPedidos());
        assertNull(a.restEnviosHttp(), "sem nenhum cliente REST, envios null");
        assertNull(a.hotrodSondaEscritas());
        assertNull(a.hotrodSondaLeituras());
        assertTrue(a.custoAmostraNs() >= 0);
        assertTrue(a.heapUsadoBytes() > 0);

        ServidorAdminFalso s = servidor();
        ConsultaSaudeRest saude = new ConsultaSaudeRest(List.of(s.url()), ConsultaSaudeRestTest.USUARIO,
                ConsultaSaudeRestTest.SENHA);
        ClienteAdminRest atu = new ClienteAdminRest(ConsultaSaudeRestTest.USUARIO, ConsultaSaudeRestTest.SENHA);
        ClienteAdminRest guarda = new ClienteAdminRest(ConsultaSaudeRestTest.USUARIO, ConsultaSaudeRestTest.SENHA);
        URI u = URI.create(s.url() + ConsultaSaudeRestTest.ENDPOINT);
        saude.consultar(0, 2_000_000_000L);           // 1 pedido, 2 envios
        atu.pedir("GET", u, 2_000_000_000L);           // 1 pedido, 2 envios
        atu.pedir("GET", u, 2_000_000_000L);           // 1 pedido, 1 envio
        guarda.pedir("GET", u, 2_000_000_000L);        // 1 pedido, 2 envios
        FonteDeCusto f = LigacaoControlador.fonteDeCusto(new MedidorDeCustoJvm(), saude, List.of(atu), () -> guarda,
                null);
        AmostraCusto b = f.amostrar();
        assertEquals(1L, b.restSaudePedidos());
        assertEquals(2L, b.restAtuadorPedidos());
        assertEquals(1L, b.restGuardaPedidos());
        assertEquals(7L, b.restEnviosHttp());
        assertNotNull(b.cpuNsProcesso(), "HotSpot expoe a CPU do processo");
    }
}
