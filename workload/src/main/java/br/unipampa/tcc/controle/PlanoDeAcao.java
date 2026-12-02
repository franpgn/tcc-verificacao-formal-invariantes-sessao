package br.unipampa.tcc.controle;

import java.util.List;
import java.util.Objects;

/**
 * Saida da {@link PoliticaDeAcao} para uma janela. As reversoes sao entregues ao executor antes das
 * aplicacoes.
 *
 * <p>A politica pode registrar qual politica de reacao escolheu na janela ({@code P0}, {@code P1},
 * {@code P2}) e o motivo. O laco grava isso numa linha {@code {"tipo":"politica",...}} do JSONL de
 * decisoes. Com {@code politica = null} ({@link PoliticaDeAcao#NENHUMA} e {@link #VAZIO}) nenhuma linha e
 * gravada.</p>
 *
 * @param reverter acoes ativas a desfazer
 * @param aplicar  acoes a aplicar
 * @param politica politica de reacao escolhida ({@code P0}, {@code P1}, {@code P2}), ou {@code null}
 * @param motivo   motivo da escolha (sem espaco), ou {@code null}
 * @param no       rotulo do no da escolha (suspeito do P1, ausente do P2, no da suspensao revertida), ou
 *                 {@code null}
 * @param usadasP1 acoes de P1 ja pedidas na execucao depois desta janela (a cota vai a trilha), ou {@code null}
 *                 quando a politica nao informa
 */
public record PlanoDeAcao(List<AcaoCluster> reverter, List<AcaoCluster> aplicar, String politica, String motivo,
                          String no, Integer usadasP1) {

    /** Nada a fazer. */
    public static final PlanoDeAcao VAZIO = new PlanoDeAcao(List.of(), List.of());

    public PlanoDeAcao {
        reverter = List.copyOf(Objects.requireNonNull(reverter, "reverter"));
        aplicar = List.copyOf(Objects.requireNonNull(aplicar, "aplicar"));
        if (politica == null && (motivo != null || no != null)) {
            throw new IllegalArgumentException("motivo ou no sem politica: " + motivo + " " + no);
        }
    }

    /** Plano com politica, motivo e no, sem a cota usada. */
    public PlanoDeAcao(List<AcaoCluster> reverter, List<AcaoCluster> aplicar, String politica, String motivo,
                       String no) {
        this(reverter, aplicar, politica, motivo, no, null);
    }

    /** O mesmo plano com a cota de P1 usada. */
    public PlanoDeAcao comUsadasP1(int usadas) {
        return new PlanoDeAcao(reverter, aplicar, politica, motivo, no, usadas);
    }

    /** Plano com politica e motivo, sem no. */
    public PlanoDeAcao(List<AcaoCluster> reverter, List<AcaoCluster> aplicar, String politica, String motivo) {
        this(reverter, aplicar, politica, motivo, null);
    }

    /** Plano sem registro de politica. */
    public PlanoDeAcao(List<AcaoCluster> reverter, List<AcaoCluster> aplicar) {
        this(reverter, aplicar, null, null, null, null);
    }
}
