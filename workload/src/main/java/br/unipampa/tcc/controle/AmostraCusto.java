package br.unipampa.tcc.controle;

/**
 * Uma amostra do custo do controlador, gravada como linha {@code custo} uma vez por janela, depois da linha
 * {@code decisao}. So registro: nada aqui entra em {@link Controlador#avaliar}, na politica ou no executor. Os
 * contadores acumulam desde a abertura, e a diferenca entre duas linhas da o custo do intervalo. {@code null} indica
 * medida indisponivel nesta JVM ou peca ausente (por exemplo, sem sonda de defasagem).
 *
 * @param threadsControle      threads vivas do controlador (nome com um prefixo de {@link MedidorDeCustoJvm#PREFIXOS_CONTROLE})
 * @param cpuNsControle        CPU acumulada dessas threads ({@code ThreadMXBean#getThreadCpuTime}), ns
 * @param alocadoBytesControle bytes alocados acumulados dessas threads ({@code com.sun.management.ThreadMXBean})
 * @param threadsHttp          threads vivas do {@code java.net.http.HttpClient} ({@code HttpClient-...}); durante a
 *                             carga so os clientes REST do controlador existem, mas o nome nao prova de quem sao
 * @param cpuNsHttp            CPU acumulada dessas threads, ns
 * @param cpuNsProcesso        CPU acumulada do processo inteiro ({@code OperatingSystemMXBean#getProcessCpuTime}), ns
 * @param gcColetas            coletas acumuladas de todos os coletores da JVM
 * @param gcTempoMs            tempo acumulado de coleta, ms
 * @param heapUsadoBytes       heap usado no instante da amostra
 * @param restSaudePedidos     GET de saude da sonda de topologia ({@code ConsultaSaudeRest#pedidos})
 * @param restAtuadorPedidos   pedidos REST dos atuadores (parada do no e ignored-caches)
 * @param restGuardaPedidos    pedidos REST da guarda continua do ignored-caches (GET ignored-caches)
 * @param restEnviosHttp       envios HTTP de todos esses clientes, inclusive a segunda ida do desafio Digest
 * @param hotrodSondaEscritas  escritas Hot Rod da sonda de defasagem ({@link SondaDefasagem#escritas})
 * @param hotrodSondaLeituras  tentativas de leitura Hot Rod da sonda de defasagem ({@link SondaDefasagem#leituras})
 * @param custoAmostraNs       tempo gasto para montar esta amostra (o proprio custo de medir), ns
 */
public record AmostraCusto(int threadsControle, Long cpuNsControle, Long alocadoBytesControle, int threadsHttp,
                           Long cpuNsHttp, Long cpuNsProcesso, long gcColetas, long gcTempoMs, long heapUsadoBytes,
                           Long restSaudePedidos, Long restAtuadorPedidos, Long restGuardaPedidos, Long restEnviosHttp,
                           Long hotrodSondaEscritas, Long hotrodSondaLeituras, long custoAmostraNs) {
}
