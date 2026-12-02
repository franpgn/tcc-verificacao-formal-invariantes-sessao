package br.unipampa.tcc.controle;

/**
 * Fonte da linha {@code custo}, chamada pelo {@link LacoDeControle} uma vez por janela, na thread do laco, depois
 * da linha {@code decisao}. So registro: uma excecao aqui e contada em {@code custo_erros} do {@code fim} e nunca
 * interrompe o laco nem muda decisao.
 */
@FunctionalInterface
public interface FonteDeCusto {

    /** Amostra dos contadores acumulados agora. */
    AmostraCusto amostrar();
}
