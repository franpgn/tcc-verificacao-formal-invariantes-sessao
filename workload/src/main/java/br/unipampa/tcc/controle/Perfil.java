package br.unipampa.tcc.controle;

/**
 * Perfil de operacao do cliente decidido pelo controlador.
 * A severidade nao vira um terceiro perfil: vira {@link Motivo} e tempo de retencao.
 */
public enum Perfil {
    NORMAL,
    CONSERVADOR
}
