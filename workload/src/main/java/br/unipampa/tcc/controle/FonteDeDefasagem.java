package br.unipampa.tcc.controle;

/**
 * S_lag por janela. Ao vivo e a {@link SondaDefasagem}. Sem sonda, {@link #INDETERMINADA}.
 */
@FunctionalInterface
public interface FonteDeDefasagem {

    EstadoDefasagem resumirAte(long fimNs);

    /** Sem sonda de defasagem. */
    FonteDeDefasagem INDETERMINADA = fim -> EstadoDefasagem.indeterminada();
}
