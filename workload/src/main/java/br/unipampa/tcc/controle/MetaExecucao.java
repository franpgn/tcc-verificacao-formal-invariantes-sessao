package br.unipampa.tcc.controle;

import java.util.Objects;

/**
 * Conteudo da primeira linha ({@code {"tipo":"meta",...}}) dos dois JSONL do controlador.
 *
 * @param versaoPrograma    versao do programa de carga
 * @param rep               numero da repeticao
 * @param modo              shadow ou active
 * @param cenario           S1, S2 ou S3
 * @param replicacao        sync ou async
 * @param nosEsperados      itens de {@code --servers}
 * @param parametros        parametros do nucleo (versao e SHA-256 do arquivo)
 * @param referenciaArquivo arquivo da referencia de p99, ou {@code null}
 * @param referenciaSha256  SHA-256 da referencia, ou {@code null}
 * @param toleranciaNs      L do agregador
 * @param tickNs            periodo do tick
 * @param origemNs          inicio da primeira janela (inicio da medicao)
 * @param atuador           {@link AtuadorCluster#nome()}
 * @param politica          {@link PoliticaDeAcao#nome()}
 * @param sondaTopologia    ha sonda de topologia
 * @param sondaDefasagem    ha sonda de defasagem
 * @param regravacao        regravacao do logout: parametros com {@code --controller-regravar-logout}, ou
 *                          {@code null} sem a opcao. Com ela o {@code decisoes} passa a
 *                          {@link FormatoJsonl#ESQUEMA_DECISOES_1_5} e a {@code meta} ganha o campo
 *                          {@code regravacao}. Sem ela, nada muda
 */
public record MetaExecucao(String versaoPrograma, int rep, ModoAtuacao modo, String cenario, String replicacao,
                           int nosEsperados, ParametrosControlador parametros, String referenciaArquivo,
                           String referenciaSha256, long toleranciaNs, long tickNs, long origemNs,
                           String atuador, String politica, boolean sondaTopologia, boolean sondaDefasagem,
                           Regravacao regravacao) {

    /**
     * Regravacao do logout (decisoes 1.5): o campo {@code regravacao} da {@code meta}.
     *
     * @param habilitada  sempre {@code true} quando o campo existe (a opcao so vale com {@code --controller active})
     * @param retroativaMs janela retroativa da transicao NORMAL para CONSERVADOR, em ms
     * @param periodoMs   intervalo entre tentativas de um mesmo (sid, alvo), em ms
     * @param modo        {@code "enxuta"} com {@code --controller-regravar-modo enxuta}, ou {@code null} no modo
     *                    completo (e entao o campo {@code modo} nao sai na meta)
     */
    public record Regravacao(boolean habilitada, long retroativaMs, long periodoMs, String modo) {
        /** O modo completo: sem o campo {@code modo}. */
        public Regravacao(boolean habilitada, long retroativaMs, long periodoMs) {
            this(habilitada, retroativaMs, periodoMs, null);
        }

        public Regravacao {
            if (retroativaMs < 0) {
                throw new IllegalArgumentException("retroativaMs negativo: " + retroativaMs);
            }
            if (periodoMs <= 0) {
                throw new IllegalArgumentException("periodoMs deve ser > 0: " + periodoMs);
            }
        }
    }

    /** Sem a regravacao do logout. */
    public MetaExecucao(String versaoPrograma, int rep, ModoAtuacao modo, String cenario, String replicacao,
                        int nosEsperados, ParametrosControlador parametros, String referenciaArquivo,
                        String referenciaSha256, long toleranciaNs, long tickNs, long origemNs,
                        String atuador, String politica, boolean sondaTopologia, boolean sondaDefasagem) {
        this(versaoPrograma, rep, modo, cenario, replicacao, nosEsperados, parametros, referenciaArquivo,
                referenciaSha256, toleranciaNs, tickNs, origemNs, atuador, politica, sondaTopologia, sondaDefasagem,
                null);
    }

    public MetaExecucao {
        Objects.requireNonNull(versaoPrograma, "versaoPrograma");
        Objects.requireNonNull(modo, "modo");
        Objects.requireNonNull(parametros, "parametros");
        Objects.requireNonNull(atuador, "atuador");
        Objects.requireNonNull(politica, "politica");
        if (nosEsperados < 1) {
            throw new IllegalArgumentException("nosEsperados < 1: " + nosEsperados);
        }
    }
}
