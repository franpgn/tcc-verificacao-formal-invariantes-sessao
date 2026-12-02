package br.unipampa.tcc.controle;

import java.util.List;

/**
 * Traduz a decisao de uma janela em acoes sobre o <i>cluster</i>. Pura: sem E/S e sem relogio. A
 * politica usada e a {@link PoliticaPorAssinatura}. Aqui ficam so a interface e {@link #NENHUMA}.
 *
 * <p>O laco garante, independente da politica, que a saida para NORMAL (R4) desfaz tudo pela pilha de
 * reversao (camada 1). Nessa janela a politica nao e consultada.</p>
 */
@FunctionalInterface
public interface PoliticaDeAcao {

    /**
     * @param decisao   decisao da janela
     * @param topologia S_top da janela
     * @param defasagem S_lag da janela
     * @param ativas    acoes ativas (pedidas e nao revertidas), em ordem de aplicacao
     */
    PlanoDeAcao planejar(Decisao decisao, EstadoTopologia topologia, EstadoDefasagem defasagem,
                         List<AcaoCluster> ativas);

    /** Nome gravado na linha de metadados do JSONL. */
    default String nome() {
        return getClass().getSimpleName();
    }

    /** Nenhuma acao, em nenhuma situacao. */
    PoliticaDeAcao NENHUMA = new PoliticaDeAcao() {
        @Override
        public PlanoDeAcao planejar(Decisao d, EstadoTopologia t, EstadoDefasagem l, List<AcaoCluster> a) {
            return PlanoDeAcao.VAZIO;
        }

        @Override
        public String nome() {
            return "nenhuma";
        }
    };
}
