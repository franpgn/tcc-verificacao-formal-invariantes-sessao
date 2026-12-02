package br.unipampa.tcc.controle;

import java.util.Objects;

/**
 * Janela fechada pelo {@link AgregadorDeJanela} com os contadores que nao decidem, mas vao para o
 * {@code observaveis-rep-NNN.jsonl}.
 *
 * @param janela                       entrada do {@link Controlador#avaliar}
 * @param atrasados                    eventos de operacao descartados por atraso desde a emissao
 *                                     anterior. Nao pertencem a {@code janela}
 * @param violacoesAtrasadas           violacoes fora do gatilho (I2 esperada, I2 fora do gatilho,
 *                                     I3/I5/I6) descartadas por atraso desde a emissao anterior
 * @param violacoesSegurancaPromovidas violacoes de seguranca atrasadas promovidas a esta janela. Ja
 *                                     estao somadas em {@code janela.violacoesSeguranca()}
 * @param violacoesI2ForaDoGatilho     I2 incerta, inexplicada, sem login ou sem rastro, na janela
 * @param violacoesForaDoGatilho       I3, I5, I6 e outros invariantes, na janela
 */
public record JanelaObservada(Janela janela, long atrasados, long violacoesAtrasadas,
                              long violacoesSegurancaPromovidas,
                              long violacoesI2ForaDoGatilho, long violacoesForaDoGatilho) {

    public JanelaObservada {
        Objects.requireNonNull(janela, "janela");
        naoNegativo("atrasados", atrasados);
        naoNegativo("violacoesAtrasadas", violacoesAtrasadas);
        naoNegativo("violacoesSegurancaPromovidas", violacoesSegurancaPromovidas);
        naoNegativo("violacoesI2ForaDoGatilho", violacoesI2ForaDoGatilho);
        naoNegativo("violacoesForaDoGatilho", violacoesForaDoGatilho);
        if (violacoesSegurancaPromovidas > janela.violacoesSeguranca()) {
            throw new IllegalArgumentException("violacoesSegurancaPromovidas > violacoesSeguranca: "
                    + violacoesSegurancaPromovidas + " > " + janela.violacoesSeguranca());
        }
    }

    private static void naoNegativo(String nome, long v) {
        if (v < 0) {
            throw new IllegalArgumentException(nome + " negativo: " + v);
        }
    }
}
