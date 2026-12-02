package br.unipampa.tcc.session;

import java.util.concurrent.atomic.LongAdder;

/**
 * Contador, so em memoria, dos desfechos reais de Validate na janela de medicao (a
 * mesma {@link WarmupPolicy} do {@link LatencyRegistry} e do CSV de eventos).
 *
 * <p>O contador separa os quatro casos e e impresso no fim da repeticao ({@link #linha()}). O
 * contrato CSV v2 grava o estado real ({@code VALID}/{@code INVALID}) e {@code NOT_FOUND}, e este
 * contador deve coincidir com o CSV (valid = Validate VALID, invalid = Validate INVALID), a menos do
 * efeito de fronteira abaixo.</p>
 *
 * <p>A janela e avaliada no momento do registro, como no CSV; na fronteira da janela pode haver
 * diferenca de alguns eventos em relacao ao CSV, porque as duas consultas ao relogio nao sao
 * atomicas.</p>
 */
final class DesfechosValidate {

    private final WarmupPolicy politica;
    private final LongAdder valid = new LongAdder();
    private final LongAdder invalid = new LongAdder();
    private final LongAdder notFound = new LongAdder();
    private final LongAdder erro = new LongAdder();

    DesfechosValidate(WarmupPolicy politica) {
        this.politica = politica != null ? politica : WarmupPolicy.always();
    }

    /** Conta o desfecho de um Validate, se estiver na janela de medicao. */
    void registrar(OpResult r) {
        if (!politica.deveRegistrar()) {
            return;
        }
        switch (r.code()) {
            case OK_VALIDATE -> {
                if (r.estado() == SessionState.Estado.VALID) {
                    valid.increment();
                } else {
                    invalid.increment();
                }
            }
            case NOT_FOUND -> notFound.increment();
            case ERROR_TRANSPORT, ERROR_UNAVAILABLE -> erro.increment();
            default -> { /* Validate nao produz outros codigos */ }
        }
    }

    long valid() { return valid.sum(); }

    long invalid() { return invalid.sum(); }

    long notFound() { return notFound.sum(); }

    long erro() { return erro.sum(); }

    /** Linha do stdout no fim da repeticao. */
    String linha() {
        return String.format("Desfechos Validate: valid=%d invalid=%d not_found=%d erro=%d",
                valid(), invalid(), notFound(), erro());
    }
}
