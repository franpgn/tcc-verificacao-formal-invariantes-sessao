package br.unipampa.tcc.session;

import org.junit.jupiter.api.Test;

import java.time.Instant;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Cobertura direta de {@link IdentityState} (POJO de domínio, O4-O7).
 *
 * <p>Em particular, {@link IdentityState#desbloquear} zera {@code contadorFalhas}
 * ("β'(u).counter = 0"), como a ação {@code Unblock} de
 * {@code spec/SessionStore.tla}.</p>
 */
class IdentityStateTest {

    @Test
    void criarComecaAbertaComContadorZeroEVersaoUm() {
        Instant t = Instant.now();
        IdentityState s = IdentityState.criar("alice", t);
        assertEquals("alice", s.identidade());
        assertEquals(0L, s.contadorFalhas());
        assertEquals(IdentityState.Status.OPEN, s.status());
        assertEquals(1L, s.versao());
        assertEquals(t, s.atualizadaEm());
    }

    @Test
    void incrementarAumentaContadorEPreservaStatusAbaixoDoLimite() {
        Instant t = Instant.now();
        IdentityState s = IdentityState.criar("alice", t).incrementar(5, t);
        assertEquals(1L, s.contadorFalhas());
        assertEquals(IdentityState.Status.OPEN, s.status());
        assertEquals(2L, s.versao());
    }

    @Test
    void incrementarBloqueiaAoAtingirOLimite() {
        Instant t = Instant.now();
        IdentityState s = IdentityState.criar("alice", t);
        for (int i = 0; i < 5; i++) {
            s = s.incrementar(5, t);
        }
        assertEquals(5L, s.contadorFalhas());
        assertEquals(IdentityState.Status.BLOCKED, s.status());
    }

    @Test
    void resetarZeraContadorEPreservaStatus() {
        Instant t = Instant.now();
        IdentityState bloqueada = IdentityState.criar("alice", t).bloquear(t);
        IdentityState resetada = bloqueada.resetar(t);
        assertEquals(0L, resetada.contadorFalhas());
        // O5 nao altera a marca de bloqueio.
        assertEquals(IdentityState.Status.BLOCKED, resetada.status());
        assertEquals(bloqueada.versao() + 1, resetada.versao());
    }

    @Test
    void bloquearMarcaBlockedEPreservaContador() {
        Instant t = Instant.now();
        IdentityState comFalhas = IdentityState.criar("alice", t).incrementar(5, t);
        IdentityState bloqueada = comFalhas.bloquear(t);
        assertEquals(IdentityState.Status.BLOCKED, bloqueada.status());
        assertEquals(comFalhas.contadorFalhas(), bloqueada.contadorFalhas());
    }

    /**
     * O7: desbloquear() zera contadorFalhas em vez de preservá-lo,
     * como a ação Unblock de spec/SessionStore.tla.
     */
    @Test
    void desbloquearZeraContadorFalhas() {
        Instant t = Instant.now();
        IdentityState bloqueadaComFalhas = IdentityState.criar("alice", t)
                .incrementar(5, t)
                .incrementar(5, t)
                .incrementar(5, t)
                .incrementar(5, t)
                .incrementar(5, t); // 5 falhas, BLOCKED
        assertEquals(IdentityState.Status.BLOCKED, bloqueadaComFalhas.status());
        assertTrue(bloqueadaComFalhas.contadorFalhas() > 0);

        IdentityState desbloqueada = bloqueadaComFalhas.desbloquear(t);

        assertEquals(0L, desbloqueada.contadorFalhas(),
                "O7 deve zerar contadorFalhas (Metodologia.tex linha 78 / spec Unblock)");
        assertEquals(IdentityState.Status.OPEN, desbloqueada.status());
        assertEquals("alice", desbloqueada.identidade());
        assertEquals(bloqueadaComFalhas.versao() + 1, desbloqueada.versao());
    }
}
