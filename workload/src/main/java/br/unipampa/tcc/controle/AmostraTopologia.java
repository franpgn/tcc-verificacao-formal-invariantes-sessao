package br.unipampa.tcc.controle;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * Resultado de uma rodada da sonda de topologia.
 *
 * <p><b>Custo (so registro).</b> {@code duracaoNs} e {@code rttNs} medem o custo da rodada e nunca entram em
 * {@link EstadoTopologia} nem em decisao. Sao a duracao da rodada (do inicio do envio das consultas ao fim da
 * classificacao, em {@link System#nanoTime()}) e o tempo de ida e volta de cada consulta ({@code null} quando a
 * consulta nao terminou no prazo, foi cancelada ou nem chegou a ser submetida). O inicio da rodada no relogio da
 * sonda e {@code tNs - duracaoNs} ({@link #tInicioNs()}). A sonda nao le o relogio uma segunda vez, para nao mudar a
 * sequencia de leituras de um relogio falso nos testes.</p>
 *
 * @param tNs       instante em que a rodada terminou, na {@link FonteDeTempo} da sonda (o mesmo
 *                  relogio dos {@code end_ns}). A informacao so existe a partir dai
 * @param anomala   algum no anomalo
 * @param nosMinimo menor {@code numeroDeNos} entre os nos que responderam; 0 se nenhum respondeu
 * @param porNo     resultado de cada no, na ordem da fonte (copia imutavel)
 * @param duracaoNs duracao da rodada em ns, ou {@code null} (amostra montada sem a medida)
 * @param rttNs     ida e volta de cada consulta, na ordem de {@code porNo}, elementos {@code null} sem a medida; lista
 *                  vazia quando a amostra foi montada sem a medida
 */
public record AmostraTopologia(long tNs, boolean anomala, int nosMinimo, List<ResultadoNo> porNo, Long duracaoNs,
                               List<Long> rttNs) {

    public AmostraTopologia {
        if (nosMinimo < 0) {
            throw new IllegalArgumentException("nosMinimo negativo: " + nosMinimo);
        }
        porNo = List.copyOf(porNo);
        if (duracaoNs != null && duracaoNs < 0) {
            throw new IllegalArgumentException("duracaoNs negativa: " + duracaoNs);
        }
        if (rttNs == null || rttNs.isEmpty()) {
            rttNs = List.of();
        } else {
            if (rttNs.size() != porNo.size()) {
                throw new IllegalArgumentException("rttNs com " + rttNs.size() + " itens e porNo com " + porNo.size());
            }
            rttNs = Collections.unmodifiableList(new ArrayList<>(rttNs)); // aceita null (consulta sem medida)
        }
    }

    /** Amostra sem a medida de custo. */
    public AmostraTopologia(long tNs, boolean anomala, int nosMinimo, List<ResultadoNo> porNo) {
        this(tNs, anomala, nosMinimo, porNo, null, List.of());
    }

    /** Inicio da rodada no relogio da sonda ({@code tNs - duracaoNs}), ou {@code null} sem a medida. */
    public Long tInicioNs() {
        return duracaoNs == null ? null : tNs - duracaoNs;
    }

    /** Ida e volta da consulta ao no {@code i}, ou {@code null} sem a medida. */
    public Long rttNs(int i) {
        return rttNs.isEmpty() ? null : rttNs.get(i);
    }
}
