package br.unipampa.tcc.controle;

import java.util.EnumMap;
import java.util.Map;
import java.util.Objects;
import java.util.StringJoiner;

/**
 * Encaminha cada acao ao atuador do seu tipo. A suspensao do rebalanceamento e a parada do no vao ao mesmo
 * adaptador REST ({@code session.AtuadorRestInfinispan}). Um tipo novo entra como mais uma entrada deste mapa,
 * com o adaptador dele, sem mudar o executor nem o adaptador REST.
 *
 * <p>Tipo sem atuador: {@link ResultadoAtuacao.Estado#FALHOU}, sem chamada.</p>
 */
public final class AtuadorPorTipo implements AtuadorCluster {

    static final String SEM_ATUADOR = "tipo-sem-atuador";

    private final Map<AcaoCluster.Tipo, AtuadorCluster> porTipo;
    private final String nome;

    public AtuadorPorTipo(Map<AcaoCluster.Tipo, AtuadorCluster> porTipo) {
        Objects.requireNonNull(porTipo, "porTipo");
        if (porTipo.isEmpty()) {
            throw new IllegalArgumentException("nenhum atuador");
        }
        EnumMap<AcaoCluster.Tipo, AtuadorCluster> m = new EnumMap<>(AcaoCluster.Tipo.class);
        porTipo.forEach((t, a) -> m.put(Objects.requireNonNull(t, "tipo"), Objects.requireNonNull(a, "atuador")));
        this.porTipo = m;
        StringJoiner j = new StringJoiner(",", "por-tipo(", ")");
        m.forEach((t, a) -> j.add(t.rotulo() + "=" + a.nome()));
        this.nome = j.toString();
    }

    /**
     * Braco B: suspensao do rebalanceamento e parada do no no mesmo adaptador (o REST).
     */
    public static AtuadorPorTipo bracoB(AtuadorCluster rest) {
        Map<AcaoCluster.Tipo, AtuadorCluster> m = new EnumMap<>(AcaoCluster.Tipo.class);
        m.put(AcaoCluster.Tipo.AC_2, rest);
        m.put(AcaoCluster.Tipo.AC_5, rest);
        return new AtuadorPorTipo(m);
    }

    /**
     * Pior caso do {@code T_enc} do {@link ExecutorDeAcoes} com o braco B: a suspensao do rebalanceamento na pilha, a
     * acao de P1 em curso e um {@code T_cham}. So ha uma chave de suspensao, e a cota do P1 e 1. A parada do no e o
     * ignored-caches tem o mesmo prazo ({@code T_cham + 15 s}), entao a conta vale com qualquer das duas acoes de P1.
     * Com {@code T_cham} = 2 s, 2 + 17 + 2 = 21 s. Sem a P2 (modo de avaliacao), a suspensao nunca entra na pilha e o
     * pior caso e 17 + 2 = 19 s.
     *
     * @param p2Habilitada a politica pode pedir o AC-2 ({@link ParametrosPolitica#p2Habilitada()})
     */
    public static long piorCasoEncerramentoBracoBNs(long tChamNs, boolean p2Habilitada) {
        return (p2Habilitada ? AcaoCluster.Tipo.AC_2.prazoNs(tChamNs) : 0L) + AcaoCluster.Tipo.AC_5.prazoNs(tChamNs)
                + tChamNs;
    }

    /**
     * Braco B com o ignored-caches (ignorar o cache de sessoes no suspeito) no seu adaptador
     * ({@code session.AtuadorIgnorarCache}). A suspensao do rebalanceamento e a parada do no continuam no REST, e a
     * parada so e pedida com {@code acaoP1 = AC-5}, para comparacao.
     */
    public static AtuadorPorTipo bracoB(AtuadorCluster rest, AtuadorCluster ignorarCache) {
        Map<AcaoCluster.Tipo, AtuadorCluster> m = new EnumMap<>(AcaoCluster.Tipo.class);
        m.put(AcaoCluster.Tipo.AC_2, rest);
        m.put(AcaoCluster.Tipo.AC_5, rest);
        m.put(AcaoCluster.Tipo.AC_7, ignorarCache);
        return new AtuadorPorTipo(m);
    }

    /** Nome de {@link #bracoB(AtuadorCluster, AtuadorCluster)} sem criar os adaptadores (o {@code --dry-run}). */
    public static String nomeBracoB(String nomeRest, String nomeIgnorarCache) {
        return "por-tipo(AC-2=" + nomeRest + ",AC-5=" + nomeRest + ",AC-7=" + nomeIgnorarCache + ")";
    }

    /** Nome de {@link #bracoB} para um adaptador com este nome (o {@code --dry-run} usa sem criar o adaptador). */
    public static String nomeBracoB(String nomeDoAdaptador) {
        return "por-tipo(AC-2=" + nomeDoAdaptador + ",AC-5=" + nomeDoAdaptador + ")";
    }

    @Override
    public String nome() {
        return nome;
    }

    @Override
    public ResultadoAtuacao aplicar(AcaoCluster acao, long prazoNs) throws Exception {
        AtuadorCluster a = porTipo.get(acao.tipo());
        return a == null ? ResultadoAtuacao.falhou(null, null, SEM_ATUADOR + ":" + acao.tipo().rotulo())
                : a.aplicar(acao, prazoNs);
    }

    @Override
    public ResultadoAtuacao reverter(AcaoCluster acao, long prazoNs) throws Exception {
        AtuadorCluster a = porTipo.get(acao.tipo());
        return a == null ? ResultadoAtuacao.falhou(null, null, SEM_ATUADOR + ":" + acao.tipo().rotulo())
                : a.reverter(acao, prazoNs);
    }
}
