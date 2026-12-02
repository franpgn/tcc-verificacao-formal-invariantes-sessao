# Revisões da especificação usadas nas rodadas do TLC

Os roteiros `spec/run-tlc-b45.sh` e `spec/test-mcsessionjoin.sh` usam revisões anteriores da especificação. Cada
pasta guarda os arquivos de uma revisão, identificada pelo código curto do commit em que ela foi usada no
desenvolvimento.

| Pasta | Revisão | Uso |
|---|---|---|
| `20805b0` | especificação antes do desempate de `ts` | linhas `ANTES` de `spec/b45-plano.tsv`; especificação da avaliação do controlador |
| `a2ce4c9` | especificação com o desempate de `ts` | linhas `DEPOIS` |
| `8f25803` | revisão que introduziu `MCFifo.tla` | linhas `FIFO` |
| `09b9c49` | versão final, igual a `spec/` | base do teste T1 de `spec/test-mcsessionjoin.sh` |

As cópias de `20805b0`, `a2ce4c9` e `8f25803` estão sem comentários, e as definições são as mesmas das revisões
originais. O SANY analisa os módulos sem erro, e as execuções `a-inv1-tiny-I1`, `d-inv1-tiny-I1` e
`f-inv1-tiny-I5`, refeitas a partir destas cópias, repetiram o veredito, o número de estados distintos e o tamanho
do traço registrados em `runs/tlc/`. Por isso o sha256 destas cópias difere do registrado em
`runs/tlc/b45-snapshots.tsv`, que corresponde aos arquivos com comentários.
