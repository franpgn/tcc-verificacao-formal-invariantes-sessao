package br.unipampa.tcc.controle;

import java.util.List;
import java.util.Objects;

/**
 * Uma acao do controlador sobre o <i>cluster</i>. Aqui a acao e so um valor. A chamada REST de cada tipo fica no
 * adaptador ({@code session.AtuadorRestInfinispan}).
 *
 * <p>O que muda de um tipo para outro fica no proprio {@link Tipo}: se a acao entra na pilha de reversao
 * ({@link Tipo#reversivel()}), a regra do alvo ({@link Tipo#alvo()}) e o prazo da chamada inteira
 * ({@link Tipo#prazoNs(long)}). O {@link ExecutorDeAcoes} e a {@link PoliticaPorAssinatura} so leem essas
 * propriedades, de modo que um tipo novo entra como uma constante a mais e um adaptador a mais
 * ({@link AtuadorPorTipo}), sem mudar o executor.</p>
 *
 * @param tipo   tipo da acao
 * @param caches caches do modo ativo (nao vazio). Na suspensao do rebalanceamento e na parada do no servem so a
 *               leitura de volta e ao registro. Em {@link Tipo#AC_7}, exatamente um (o cache a ignorar)
 * @param alvo   rotulo do no de destino, ou {@code null} quando a acao vale para o <i>cluster</i>. A regra
 *               de cada tipo esta em {@link Tipo#alvo()}
 * @param valor  valor a aplicar, ou {@code null} (nenhum tipo do braco B usa valor)
 */
public record AcaoCluster(Tipo tipo, List<String> caches, String alvo, String valor) {

    /** Como o tipo trata o {@code alvo}. */
    public enum RegraAlvo {
        /** Acao global: {@code alvo} tem de ser {@code null}. */
        PROIBIDO,
        /** Acao num unico no: {@code alvo} obrigatorio, um rotulo so (sem virgula nem espaco). */
        UM_NO
    }

    /** Tipos de acao. */
    public enum Tipo {
        /**
         * Rebalanceamento suspenso, <b>forma global</b>: {@code POST /rest/v2/container?action=disable-rebalancing}.
         * A forma por cache se perde quando o coordenador cai (o novo coordenador rebalanceou 4,6 s depois), e a
         * global sobrevive. Reversivel ({@code enable-rebalancing}), entra na pilha LIFO. Prazo {@code T_cham}. A
         * chave inclui os caches, entao duas suspensoes com listas diferentes seriam acoes distintas no executor e o
         * mesmo sinalizador no <i>cluster</i>. A {@link PoliticaPorAssinatura} monta uma instancia so, entao isso nao
         * acontece.
         */
        AC_2("AC-2", true, RegraAlvo.PROIBIDO, 0L),
        /**
         * Parada do no suspeito pela REST local: {@code POST /rest/v2/server/?action=stop} mandado ao proprio
         * no. O servidor agenda a propria saida para 3 s depois ({@code SHUTDOWN_DELAY_SECONDS = 3} em
         * {@code Server}), sem falar com o coordenador. <b>Nao reversivel</b> dentro da execucao: religar exige
         * reiniciar o conteiner, o que fica fora do caminho do controlador, e o orquestrador recria o
         * <i>cluster</i> depois da execucao. Prazo {@code T_cham + 15 s}. Sob corte, o servidor anuncia a parada
         * 3 s depois do pedido, mas a saude do no isolado so deixa de responder 13,1 s (SYNC) a 13,3 s (ASYNC)
         * depois dele. Com 3 s o atuador gravaria {@code FALHOU} com o no parando. Sem corte, 3,06 a 3,24 s.
         */
        AC_5("AC-5", false, RegraAlvo.UM_NO, 15_000_000_000L),
        /**
         * O no suspeito passa a ignorar o cache de sessoes: {@code POST /rest/v2/server/ignored-caches/{cache}}
         * mandado a REST dele. O conjunto em memoria do no muda antes da gravacao replicada, e o Hot Rod dele recusa
         * o cache em dezenas de milissegundos (16 a 70 ms, contra 13,1 s da parada sob o mesmo corte). Um no e
         * <b>um cache</b>, porque a lista de ignorados e uma chave so, gravada inteira. <b>Reversivel</b>
         * ({@code DELETE} no mesmo caminho): entra na pilha, e o R4, o encerramento e o gancho a desfazem. Prazo
         * {@code T_cham + 15 s}. A reversao espera a resposta do POST anterior (um pedido por vez), que sob corte so
         * vem com o 500 do {@code remote-timeout} de 15 s do cache de estado. Com esse prazo o pior caso do
         * {@code T_enc} do braco B nao muda.
         */
        AC_7("AC-7", true, RegraAlvo.UM_NO, 15_000_000_000L);

        private final String rotulo;
        private final boolean reversivel;
        private final RegraAlvo alvo;
        private final long acrescimoPrazoNs;

        Tipo(String rotulo, boolean reversivel, RegraAlvo alvo, long acrescimoPrazoNs) {
            this.rotulo = rotulo;
            this.reversivel = reversivel;
            this.alvo = alvo;
            this.acrescimoPrazoNs = acrescimoPrazoNs;
        }

        public String rotulo() {
            return rotulo;
        }

        /**
         * {@code true}: a acao entra na pilha LIFO do {@link ExecutorDeAcoes} e e desfeita no R4, no
         * encerramento e pelo gancho da JVM. {@code false}: fica fora da pilha, nunca e desfeita pelo
         * controlador e a linha {@code acao} sai com {@code "reversao": "orquestrador"}.
         */
        public boolean reversivel() {
            return reversivel;
        }

        public RegraAlvo alvo() {
            return alvo;
        }

        /**
         * Prazo da chamada inteira deste tipo ao atuador (todos os pedidos e a leitura de volta).
         *
         * @param tChamNs {@code T_cham} (2 s)
         */
        public long prazoNs(long tChamNs) {
            return tChamNs + acrescimoPrazoNs;
        }
    }

    public AcaoCluster {
        Objects.requireNonNull(tipo, "tipo");
        Objects.requireNonNull(caches, "caches");
        if (caches.isEmpty()) {
            throw new IllegalArgumentException("acao sem caches");
        }
        for (String c : caches) {
            if (c == null || c.isBlank()) {
                throw new IllegalArgumentException("nome de cache vazio em " + caches);
            }
        }
        caches = List.copyOf(caches);
        if (tipo == Tipo.AC_7 && caches.size() != 1) {
            throw new IllegalArgumentException("AC-7 ignora exatamente um cache (R1 do A4): " + caches);
        }
        switch (tipo.alvo()) {
            case PROIBIDO -> {
                if (alvo != null) {
                    throw new IllegalArgumentException(tipo.rotulo() + " e global e nao aceita alvo: '" + alvo + "'");
                }
            }
            case UM_NO -> {
                if (alvo == null || alvo.isBlank() || alvo.indexOf(',') >= 0 || !alvo.strip().equals(alvo)
                        || alvo.chars().anyMatch(Character::isWhitespace)) {
                    throw new IllegalArgumentException(tipo.rotulo() + " exige exatamente um no como alvo: '"
                            + alvo + "'");
                }
            }
        }
    }

    /**
     * Identidade da acao para a idempotencia e a pilha de reversao: tipo, caches e alvo. O valor nao
     * entra (a mesma acao nao e aplicada duas vezes com valores diferentes).
     */
    public String chave() {
        return tipo.rotulo() + "|" + String.join(",", caches) + "|" + (alvo == null ? "*" : alvo);
    }
}
