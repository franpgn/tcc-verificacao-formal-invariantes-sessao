---------------------------- MODULE MCSession ----------------------------

EXTENDS SessionStore, TLC

CONSTANT MaxCanal,
         MaxRelogio,
         MaxEventosFalha

LimiteCanal        == \A r \in REPLICAS: Len(canal[r]) =< MaxCanal
LimiteRelogio      == \A r \in REPLICAS: relogio[r] =< MaxRelogio
LimiteEventosFalha == quedas + particoes =< MaxEventosFalha

Simetria == Permutations(IDS) \cup Permutations(SIDS) \cup Permutations(REPLICAS)

CorpoI1F ==
  \A r \in REPLICAS, s \in SIDS :
     sessoes[r][s].estado = "INVALID" => sessoes'[r][s].estado = "INVALID"
I1F == [][CorpoI1F]_vars

CorpoI4F ==
  \A r \in REPLICAS, s \in SIDS :
     sessoes[r][s].estado = "INVALID" => sessoes'[r][s].motivo = sessoes[r][s].motivo
I4F == [][CorpoI4F]_vars

CorpoI2Fa ==
  Mesclar => \A r \in REPLICAS, id \in IDS :
               identidades[r][id].status = "BLOCKED" => identidades'[r][id].status = "BLOCKED"
I2Fa == [][CorpoI2Fa]_vars

I2Fb ==
  \A r \in REPLICAS, id \in IDS :
     identidades[r][id].status = "BLOCKED" =>
       \A s \in SIDS : sessoes[r][s].identidade = id => sessoes[r][s].estado # "VALID"

I1M == [][Mesclar => CorpoI1F]_vars
I4M == [][Mesclar => CorpoI4F]_vars

CorpoI4Fp ==
  \A r \in REPLICAS, s \in SIDS :
     (sessoes[r][s].estado = "INVALID" /\ sessoes'[r][s].estado = "INVALID")
        => sessoes'[r][s].motivo = sessoes[r][s].motivo
I4Fp == [][CorpoI4Fp]_vars
I4Mp == [][Mesclar => CorpoI4Fp]_vars

I1P == [][\A r \in REPLICAS, s \in SIDS : Logout(r, s) => sessoes'[r][s].estado = "INVALID"]_vars

MesclarPerdeChave ==
  [][Mesclar => \A r \in REPLICAS, s \in SIDS :
        sessoes[r][s].estado # "NONE" => sessoes'[r][s].estado # "NONE"]_vars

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

SemFalha   == quedas + particoes = 0
SoQueda    == particoes = 0
SoParticao == quedas = 0

==========================================================================
