---------------------------- MODULE MCSession ----------------------------
(***************************************************************************)
(* Harness de model checking sobre SessionStore.tla. Nao altera a          *)
(* especificacao: so a estende para tornar a verificacao exaustiva         *)
(* tratavel.                                                               *)
(*                                                                         *)
(*  - LimiteCanal: canal[r], para cada replica r, e uma sequencia nao      *)
(*    limitada. Operacoes como ResetFailures/IncrementFailure podem ciclar *)
(*    e faze-la crescer sem limite, tornando o espaco de estados infinito. *)
(*    LimiteCanal impoe Len(canal[r]) =< MaxCanal para toda r (state       *)
(*    constraint), o que finitiza o modelo. E parametro do experimento.    *)
(*                                                                         *)
(*  - LimiteRelogio: relogio[r], para cada replica r, e um Nat sem teto,   *)
(*    analogo ao campo `versao` de SessionState.java/IdentityState.java.   *)
(*    Cada acao local o incrementa em 1, tornando o espaco de estados      *)
(*    infinito tambem por essa via. LimiteRelogio impoe relogio[r] =<      *)
(*    MaxRelogio para toda r (state constraint).                           *)
(*                                                                         *)
(*  - Simetria: sessoes e identidades sao registros unicos por chave, e o  *)
(*    gate de EntregaMensagem nao tem termo que dependa de qual replica    *)
(*    originou a escrita. Permutar REPLICAS leva comportamento valido em   *)
(*    comportamento valido. SIDS tambem e intercambiavel. Cair/Reviver     *)
(*    tratam toda replica igualmente. IDS fica fora da simetria por causa  *)
(*    do desempate de `ts` (ver Simetria abaixo).                          *)
(*                                                                         *)
(*  - LimiteEventosFalha: quedas e particoes sao Nat sem teto,             *)
(*    incrementados a cada Cair e a cada Particionar e nunca               *)
(*    decrementados. particaoAtiva e ladoDe tem dominio finito, mas nada   *)
(*    limita quantos ciclos queda->recuperacao ou Particionar->Mesclar o   *)
(*    TLC explora por comportamento, e cada ciclo pode levar               *)
(*    sessoes/identidades/relogio a uma combinacao nova. Sem `particoes`   *)
(*    no limite, TypeOK/I3/I4 nao fecham exaustivo em tiny/small/medium    *)
(*    sob F2. LimiteEventosFalha impoe quedas + particoes =<               *)
(*    MaxEventosFalha (state constraint). Com MaxEventosFalha = 1, cada    *)
(*    comportamento tem um unico evento de falha.                          *)
(*                                                                         *)
(*  - Simetria sob F2: Particionar explora todos os subconjuntos nao       *)
(*    triviais de REPLICAS, e Vencedor/Mesclar dependem so da              *)
(*    cardinalidade dos lados, nunca da identidade da replica.             *)
(*                                                                         *)
(* Uso (a partir de spec/):                                                *)
(*   java -cp tla2tools.jar tlc2.TLC -config <arquivo>.cfg \               *)
(*        -workers auto -cleanup MCSession.tla                             *)
(***************************************************************************)
EXTENDS SessionStore, TLC

CONSTANT MaxCanal,         \* teto do comprimento de cada fila canal[r]
         MaxRelogio,       \* teto de cada contador de versao relogio[r]
         MaxEventosFalha   \* teto do total de eventos de queda e particao (F1 e F2)

LimiteCanal        == \A r \in REPLICAS: Len(canal[r]) =< MaxCanal
LimiteRelogio      == \A r \in REPLICAS: relogio[r] =< MaxRelogio
LimiteEventosFalha == quedas + particoes =< MaxEventosFalha

\* O desempate de `ts` pelo conteudo do registro (VenceSessao em SessionStore.tla) ordena o
\* campo `identidade` por uma bijecao fixa PosId : IDS -> 1..|IDS|. Permutar IDS deixa de levar
\* comportamento valido em comportamento valido (dois Login concorrentes na mesma sid, com ids
\* diferentes e o mesmo ts, tem vencedor fixo por PosId), entao Permutations(IDS) fica fora da
\* simetria. SIDS e REPLICAS continuam simetricos: a ordem nao usa sid nem replica. Com
\* |IDS| = 1 (tiny e todo o cenario semeado), tirar Permutations(IDS) nao muda o grupo.
Simetria == Permutations(SIDS) \cup Permutations(REPLICAS)

(***************************************************************************)
(* Propriedades operacionais por transicao e cenario semeado. Tudo abaixo  *)
(* e' harness. I1/I2 do modulo principal sao violados por construcao       *)
(* (atraso do canal) e I4 e' vazio (TypeOK). Estas formulas checam o que o *)
(* auditor de invariantes das execucoes checa: por replica e por           *)
(* transicao.                                                              *)
(***************************************************************************)

\* I1F: irreversibilidade por replica. Replica com a sessao INVALID nunca a volta a ter
\* em outro estado.
CorpoI1F ==
  \A r \in REPLICAS, s \in SIDS :
     sessoes[r][s].estado = "INVALID" => sessoes'[r][s].estado = "INVALID"
I1F == [][CorpoI1F]_vars

\* I4F: motivo unico por replica. Fixado o motivo de uma sessao INVALID, ele nao muda.
CorpoI4F ==
  \A r \in REPLICAS, s \in SIDS :
     sessoes[r][s].estado = "INVALID" => sessoes'[r][s].motivo = sessoes[r][s].motivo
I4F == [][CorpoI4F]_vars

\* I2Fa: bloqueio nao se perde na fusao.
CorpoI2Fa ==
  Mesclar => \A r \in REPLICAS, id \in IDS :
               identidades[r][id].status = "BLOCKED" => identidades'[r][id].status = "BLOCKED"
I2Fa == [][CorpoI2Fa]_vars

\* I2Fb: consistencia local do bloqueio (invariante de estado, por replica).
I2Fb ==
  \A r \in REPLICAS, id \in IDS :
     identidades[r][id].status = "BLOCKED" =>
       \A s \in SIDS : sessoes[r][s].identidade = id => sessoes[r][s].estado # "VALID"

\* Variantes que atribuem a violacao a fusao (so' nos passos Mesclar).
I1M == [][Mesclar => CorpoI1F]_vars
I4M == [][Mesclar => CorpoI4F]_vars

\* I4Fp: variante "pura" de I4F. I4F tambem dispara quando uma sessao INVALID volta a
\* VALID (o motivo vira NONE), ou seja, e' subsumida por I1F nesse caso.
\* I4Fp so' exige estabilidade do motivo enquanto a sessao PERMANECE INVALID, isolando a
\* troca de motivo (ex.: LOGOUT -> ADMIN_BLOCK) da reversao da invalidacao.
CorpoI4Fp ==
  \A r \in REPLICAS, s \in SIDS :
     (sessoes[r][s].estado = "INVALID" /\ sessoes'[r][s].estado = "INVALID")
        => sessoes'[r][s].motivo = sessoes[r][s].motivo
I4Fp == [][CorpoI4Fp]_vars
I4Mp == [][Mesclar => CorpoI4Fp]_vars

\* I1P: logout aceito que nao efetiva. Um passo Logout(r,s) deve deixar a sessao INVALID
\* na propria replica r.
I1P == [][\A r \in REPLICAS, s \in SIDS : Logout(r, s) => sessoes'[r][s].estado = "INVALID"]_vars

\* MesclarPerdeChave: Mesclar descarta chave existente (estado # NONE) do lado perdedor.
\* E' evidencia sobre o modelo, que copia o registro inteiro do vencedor. O comportamento
\* do Infinispan (PREFERRED_NON_NULL) so' se confirma no cluster real.
MesclarPerdeChave ==
  [][Mesclar => \A r \in REPLICAS, s \in SIDS :
        sessoes[r][s].estado # "NONE" => sessoes'[r][s].estado # "NONE"]_vars

\* Cenario semeado: Login ja ocorreu e foi totalmente propagado (todas as replicas com
\* todas as sessoes VALID da identidade semente, ts = 1, relogio = 1, canais vazios).
\* Com IDS = {u1}, Login fica desabilitado (exige estado = NONE local).
IdSemente == CHOOSE id \in IDS : TRUE
InitSemeado ==
  /\ sessoes = [r \in REPLICAS |-> [s \in SIDS |->
        [estado |-> "VALID", motivo |-> "NONE", identidade |-> IdSemente, ts |-> 1]]]
  /\ identidades = [r \in REPLICAS |-> [id \in IDS |->
        [contador |-> 0, status |-> "OPEN", ts |-> 1]]]
  /\ canal = [r \in REPLICAS |-> << >>]
  /\ relogio = [r \in REPLICAS |-> 1]
  /\ vivo = [r \in REPLICAS |-> TRUE]
  /\ quedas = 0
  /\ particaoAtiva = FALSE
  /\ ladoDe = [r \in REPLICAS |-> 1]
  /\ particoes = 0
SpecSemeada == InitSemeado /\ [][Next]_vars

\* Isolamento do efeito de cada falha (state constraints nos .cfg).
SemFalha   == quedas + particoes = 0
SoQueda    == particoes = 0
SoParticao == quedas = 0

==========================================================================
