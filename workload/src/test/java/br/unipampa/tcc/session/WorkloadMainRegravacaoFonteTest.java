package br.unipampa.tcc.session;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.atomic.AtomicLong;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Regravacao do logout e sonda de persistencia na fonte de {@code WorkloadMain.executarS3}, no estilo de
 * {@link WorkloadMainReligamentoFonteTest} (a carga S3 precisa de <i>cluster</i>):
 *
 * <ol>
 *   <li>o ouvinte de logout confirmado vem do controlador, por servidor de aplicacao (o rotulo da {@code replica}),
 *       ao lado do ouvinte de eventos;</li>
 *   <li>a sonda de persistencia so com {@code --sonda-persistencia-ms}, com o ouvinte de I1 em todas as instancias do
 *       S3, iniciada antes da carga e encerrada no {@code finally} depois do replay tardio (o horizonte da sonda
 *       tardia), antes de fechar os clientes do S3; o CSV vai a {@code persistencia-rep-NNN.csv};</li>
 *   <li>a linha {@code Regravacao:} sai depois da linha {@code Controlador:}, so quando existe.</li>
 * </ol>
 */
class WorkloadMainRegravacaoFonteTest {

    @Test
    @DisplayName("executarS3: ouvinte de logout do controlador por replica; sonda de persistencia ate o fim do replay tardio")
    void ligacaoNaFonte() throws Exception {
        String s = WorkloadMainReligamentoFonteTest.fonte("WorkloadMain.java");
        int metodo = s.indexOf("private static Supplier<Map<String, SessionState.Motivo>> executarS3(");
        int clientes = s.indexOf("try (S3Clientes clientes = S3Clientes.abrir(", metodo);
        int evento = s.indexOf("o.definirOuvinteDeEvento(controle.ouvinteDeEvento(o.replica()));", metodo);
        int logout = s.indexOf("o.definirOuvinteDeLogout(controle.ouvinteDeLogout(o.replica()));", metodo);
        int nova = s.indexOf("cli.sondaPersistenciaMs == null ? null : new SondaPersistencia("
                + "clientes.sessoesPorNo(cli.replicacao), cli.sondaPersistenciaMs,", metodo);
        int i1 = s.indexOf("for (SessionOps o : clientes.instancias()) { o.definirOuvinteDeI1(persistencia::violacaoI1); }",
                metodo);
        int iniciar = s.indexOf("persistencia.iniciar();", metodo);
        int carga = s.indexOf("sim.rodarEmThreads(fimNs, parar);", metodo);
        int tardio = s.indexOf("sonda.replayTardio(lerMarcadores(cli), relogio::paraEpochNanos);", metodo);
        int fecha = s.indexOf("} finally { if (persistencia != null) {", metodo);
        int close = s.indexOf("persistencia.close();", metodo);
        int csv = s.indexOf("persistencia-rep-%03d.csv", metodo);
        int fimMetodo = s.indexOf("return clientes::invalidacoesSnapshot;", metodo);
        assertTrue(metodo > 0 && clientes > metodo, "executarS3 e os clientes do S3");
        assertTrue(evento > clientes && logout > evento, "ouvinte de logout ao lado do de eventos");
        assertTrue(nova > logout && i1 > nova && iniciar > i1 && carga > iniciar, "sonda iniciada antes da carga");
        assertTrue(tardio > carga && fecha > tardio && close > fecha, "encerrada no finally depois do replay tardio");
        assertTrue(csv > close && fimMetodo > csv, "CSV depois do encerramento, dentro dos clientes do S3");
    }

    @Test
    @DisplayName("linha Regravacao: depois de Controlador:, so quando o controlador a tem")
    void linhaDoStdout() throws Exception {
        PrintStream antes = System.out;
        ByteArrayOutputStream com = new ByteArrayOutputStream();
        ByteArrayOutputStream sem = new ByteArrayOutputStream();
        try {
            System.setOut(new PrintStream(com, true, StandardCharsets.UTF_8));
            WorkloadMain.executarCargaComControle(() -> 1, new AtomicLong()::get, controle("Regravacao: x=1"), () -> { });
            System.setOut(new PrintStream(sem, true, StandardCharsets.UTF_8));
            WorkloadMain.executarCargaComControle(() -> 1, new AtomicLong()::get, controle(null), () -> { });
        } finally {
            System.setOut(antes);
        }
        String c = com.toString(StandardCharsets.UTF_8).replace("\r\n", "\n");
        String s = sem.toString(StandardCharsets.UTF_8).replace("\r\n", "\n");
        assertTrue(c.equals("Controlador: falso\nRegravacao: x=1\n"), c);
        assertTrue(s.equals("Controlador: falso\n"), s);
        assertFalse(s.contains("Regravacao"));
    }

    static WorkloadMain.ControleDaCarga controle(String linha) {
        return new WorkloadMain.ControleDaCarga() {
            @Override
            public void close() {
            }

            @Override
            public String linhaResumo() {
                return "Controlador: falso";
            }

            @Override
            public String linhaRegravacao() {
                return linha;
            }
        };
    }
}
