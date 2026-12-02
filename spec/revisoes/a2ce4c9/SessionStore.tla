------------------------------ MODULE SessionStore ------------------------------

EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS IDS,
          SIDS,
          REPLICAS,
          LIMITE

ASSUME /\ LIMITE \in Nat /\ LIMITE > 0
       /\ IsFiniteSet(IDS) /\ IsFiniteSet(SIDS) /\ IsFiniteSet(REPLICAS)

VARIABLES sessoes,
          identidades,
          canal,
          relogio,

          vivo,
          quedas,
          particaoAtiva,
          ladoDe,

          particoes

vars == << sessoes, identidades, canal, relogio, vivo, quedas,
           particaoAtiva, ladoDe, particoes >>

Estados   == {"NONE", "VALID", "INVALID"}
MotivosT  == {"NONE", "LOGOUT", "EXPIRADA", "ADMIN_BLOCK"}
StatusT   == {"OPEN", "BLOCKED"}

SessaoRec == [estado: Estados, motivo: MotivosT, identidade: {"NONE"} \cup IDS, ts: Nat]
IdentRec  == [contador: 0..LIMITE, status: StatusT, ts: Nat]

SessaoVazia == [estado |-> "NONE", motivo |-> "NONE", identidade |-> "NONE", ts |-> 0]
IdentVazia  == [contador |-> 0, status |-> "OPEN", ts |-> 0]

PosId == CHOOSE f \in [IDS -> 1..Cardinality(IDS)] :
           \A a, b \in IDS : f[a] = f[b] => a = b

RankEstado(e)  == CASE e = "NONE" -> 0 [] e = "VALID" -> 1 [] e = "INVALID" -> 2
RankMotivo(m)  == CASE m = "NONE" -> 0 [] m = "LOGOUT" -> 1
                    [] m = "EXPIRADA" -> 2 [] m = "ADMIN_BLOCK" -> 3
RankIdent(i)   == IF i = "NONE" THEN 0 ELSE PosId[i]
RankStatus(st) == IF st = "BLOCKED" THEN 1 ELSE 0

ChaveSessao(x) == << x.ts, RankEstado(x.estado), RankMotivo(x.motivo), RankIdent(x.identidade) >>
ChaveIdent(x)  == << x.ts, RankStatus(x.status), x.contador >>

LexMaior(a, b) == \E i \in 1..Len(a) : /\ a[i] > b[i]
                                       /\ \A j \in 1..(i - 1) : a[j] = b[j]

VenceSessao(novo, atual) == LexMaior(ChaveSessao(novo), ChaveSessao(atual))
VenceIdent(novo, atual)  == LexMaior(ChaveIdent(novo), ChaveIdent(atual))

Mensagem ==
  [tipo: {"SESSAO_VALIDA", "SESSAO_INVALIDA",
          "CONTADOR_INC", "CONTADOR_RESET",
          "ID_BLOQUEIA", "ID_DESBLOQUEIA"},
   chave: SIDS \cup IDS,
   sessao: SessaoRec,
   ident: IdentRec,
   sessoesAfetadas: SUBSET SIDS]

TypeOK ==
  /\ sessoes     \in [REPLICAS -> [SIDS -> SessaoRec]]
  /\ identidades \in [REPLICAS -> [IDS -> IdentRec]]
  /\ canal       \in [REPLICAS -> Seq(Mensagem)]
  /\ relogio     \in [REPLICAS -> Nat]
  /\ vivo        \in [REPLICAS -> BOOLEAN]
  /\ quedas      \in Nat
  /\ particaoAtiva \in BOOLEAN
  /\ ladoDe        \in [REPLICAS -> {1, 2}]
  /\ particoes     \in Nat

Init ==
  /\ sessoes     = [r \in REPLICAS |-> [s \in SIDS |-> SessaoVazia]]
  /\ identidades = [r \in REPLICAS |-> [id \in IDS |-> IdentVazia]]
  /\ canal       = [r \in REPLICAS |-> << >>]
  /\ relogio     = [r \in REPLICAS |-> 0]
  /\ vivo        = [r \in REPLICAS |-> TRUE]
  /\ quedas      = 0
  /\ particaoAtiva = FALSE
  /\ ladoDe        = [r \in REPLICAS |-> 1]
  /\ particoes     = 0

Broadcast(origem, msg) ==
  [r2 \in REPLICAS |-> IF r2 = origem THEN canal[r2] ELSE Append(canal[r2], msg)]

Lado(n) == {r \in REPLICAS : ladoDe[r] = n}

Vencedor(P1, P2) ==
  IF Cardinality(P1) > Cardinality(P2) THEN {P1}
  ELSE IF Cardinality(P2) > Cardinality(P1) THEN {P2}
  ELSE {P1, P2}

PodeAgir(r) ==
  /\ vivo[r] = TRUE
  /\ \/ ~particaoAtiva
     \/ LET meuLado == Lado(ladoDe[r]) IN
          meuLado \in Vencedor(Lado(1), Lado(2))

Login(r, id, s) ==
  LET novoTS == relogio[r] + 1
      candidato == [estado |-> "VALID", motivo |-> "NONE", identidade |-> id, ts |-> novoTS]
      msg == [tipo |-> "SESSAO_VALIDA", chave |-> s,
              sessao |-> candidato, ident |-> IdentVazia, sessoesAfetadas |-> {}]
  IN
  /\ PodeAgir(r)
  /\ identidades[r][id].status = "OPEN"
  /\ sessoes[r][s].estado = "NONE"
  /\ relogio' = [relogio EXCEPT ![r] = novoTS]
  /\ IF VenceSessao(candidato, sessoes[r][s])
       THEN sessoes' = [sessoes EXCEPT ![r][s] = candidato]
       ELSE sessoes' = sessoes
  /\ canal' = Broadcast(r, msg)
  /\ identidades' = identidades
  /\ UNCHANGED <<vivo, quedas, particaoAtiva, ladoDe, particoes>>

Logout(r, s) ==
  LET novoTS == relogio[r] + 1
      candidato == [estado |-> "INVALID", motivo |-> "LOGOUT",
                    identidade |-> sessoes[r][s].identidade, ts |-> novoTS]
      msg == [tipo |-> "SESSAO_INVALIDA", chave |-> s,
              sessao |-> candidato, ident |-> IdentVazia, sessoesAfetadas |-> {}]
  IN
  /\ PodeAgir(r)
  /\ sessoes[r][s].estado = "VALID"
  /\ relogio' = [relogio EXCEPT ![r] = novoTS]
  /\ IF VenceSessao(candidato, sessoes[r][s])
       THEN sessoes' = [sessoes EXCEPT ![r][s] = candidato]
       ELSE sessoes' = sessoes
  /\ canal' = Broadcast(r, msg)
  /\ identidades' = identidades
  /\ UNCHANGED <<vivo, quedas, particaoAtiva, ladoDe, particoes>>

IncrementFailure(r, id) ==
  LET novoTS == relogio[r] + 1
      novoContador == identidades[r][id].contador + 1
      novoStatus == IF novoContador >= LIMITE THEN "BLOCKED" ELSE identidades[r][id].status
      candidato == [contador |-> novoContador, status |-> novoStatus, ts |-> novoTS]
      msg == [tipo |-> "CONTADOR_INC", chave |-> id,
              sessao |-> SessaoVazia, ident |-> candidato, sessoesAfetadas |-> {}]
  IN
  /\ PodeAgir(r)
  /\ identidades[r][id].contador < LIMITE
  /\ relogio' = [relogio EXCEPT ![r] = novoTS]
  /\ IF VenceIdent(candidato, identidades[r][id])
       THEN /\ identidades' = [identidades EXCEPT ![r][id] = candidato]
            /\ canal' = Broadcast(r, msg)
       ELSE /\ identidades' = identidades
            /\ canal' = canal
  /\ sessoes' = sessoes
  /\ UNCHANGED <<vivo, quedas, particaoAtiva, ladoDe, particoes>>

ResetFailures(r, id) ==
  LET novoTS == relogio[r] + 1
      candidato == [contador |-> 0, status |-> identidades[r][id].status, ts |-> novoTS]
      msg == [tipo |-> "CONTADOR_RESET", chave |-> id,
              sessao |-> SessaoVazia, ident |-> candidato, sessoesAfetadas |-> {}]
  IN
  /\ PodeAgir(r)
  /\ identidades[r][id].contador # 0
  /\ relogio' = [relogio EXCEPT ![r] = novoTS]
  /\ IF VenceIdent(candidato, identidades[r][id])
       THEN identidades' = [identidades EXCEPT ![r][id] = candidato]
       ELSE identidades' = identidades
  /\ canal' = Broadcast(r, msg)
  /\ sessoes' = sessoes
  /\ UNCHANGED <<vivo, quedas, particaoAtiva, ladoDe, particoes>>

Block(r, id) ==
  LET novoTS == relogio[r] + 1
      Afetado(s) == sessoes[r][s].identidade = id /\ sessoes[r][s].estado = "VALID"
      afetadas == {s \in SIDS : Afetado(s)}
      candidatoId == [contador |-> identidades[r][id].contador, status |-> "BLOCKED", ts |-> novoTS]
      candidatoSessao == [estado |-> "INVALID", motivo |-> "ADMIN_BLOCK",
                          identidade |-> id, ts |-> novoTS]
      msg == [tipo |-> "ID_BLOQUEIA", chave |-> id,
              sessao |-> candidatoSessao, ident |-> candidatoId, sessoesAfetadas |-> afetadas]
  IN
  /\ PodeAgir(r)
  /\ identidades[r][id].status = "OPEN"
  /\ relogio' = [relogio EXCEPT ![r] = novoTS]
  /\ IF VenceIdent(candidatoId, identidades[r][id])
       THEN identidades' = [identidades EXCEPT ![r][id] = candidatoId]
       ELSE identidades' = identidades
  /\ sessoes' = [sessoes EXCEPT ![r] =
                  [s \in SIDS |-> IF s \in afetadas /\ VenceSessao(candidatoSessao, @[s])
                                  THEN candidatoSessao ELSE @[s]]]
  /\ canal' = Broadcast(r, msg)
  /\ UNCHANGED <<vivo, quedas, particaoAtiva, ladoDe, particoes>>

Unblock(r, id) ==
  LET novoTS == relogio[r] + 1
      candidato == [contador |-> 0, status |-> "OPEN", ts |-> novoTS]
      msg == [tipo |-> "ID_DESBLOQUEIA", chave |-> id,
              sessao |-> SessaoVazia, ident |-> candidato, sessoesAfetadas |-> {}]
  IN
  /\ PodeAgir(r)
  /\ identidades[r][id].status = "BLOCKED"
  /\ relogio' = [relogio EXCEPT ![r] = novoTS]
  /\ IF VenceIdent(candidato, identidades[r][id])
       THEN identidades' = [identidades EXCEPT ![r][id] = candidato]
       ELSE identidades' = identidades
  /\ canal' = Broadcast(r, msg)
  /\ sessoes' = sessoes
  /\ UNCHANGED <<vivo, quedas, particaoAtiva, ladoDe, particoes>>

Cair(r) ==
  /\ vivo[r] = TRUE
  /\ ~particaoAtiva
  /\ vivo' = [vivo EXCEPT ![r] = FALSE]
  /\ quedas' = quedas + 1
  /\ UNCHANGED <<sessoes, identidades, canal, relogio, particaoAtiva, ladoDe, particoes>>

Reviver(r) ==
  /\ vivo[r] = FALSE
  /\ vivo' = [vivo EXCEPT ![r] = TRUE]
  /\ UNCHANGED <<sessoes, identidades, canal, relogio, quedas, particaoAtiva, ladoDe, particoes>>

Particionar ==
  /\ ~particaoAtiva
  /\ \A r \in REPLICAS: vivo[r] = TRUE
  /\ \E P1 \in SUBSET REPLICAS \ {{}, REPLICAS} :
       LET P2 == REPLICAS \ P1 IN
       /\ particaoAtiva' = TRUE
       /\ ladoDe' = [r \in REPLICAS |-> IF r \in P1 THEN 1 ELSE 2]
       /\ particoes' = particoes + 1
       /\ UNCHANGED <<sessoes, identidades, canal, relogio, vivo, quedas>>

Mesclar ==
  /\ particaoAtiva
  /\ \E ladoVencedor \in Vencedor(Lado(1), Lado(2)) :
     \E rf \in ladoVencedor :
       LET perdedores == REPLICAS \ ladoVencedor IN
       /\ sessoes'     = [r \in REPLICAS |-> IF r \in perdedores THEN sessoes[rf]     ELSE sessoes[r]]
       /\ identidades' = [r \in REPLICAS |-> IF r \in perdedores THEN identidades[rf] ELSE identidades[r]]
       /\ relogio'      = [r \in REPLICAS |-> IF r \in perdedores THEN relogio[rf]     ELSE relogio[r]]
       /\ particaoAtiva' = FALSE
       /\ UNCHANGED <<canal, vivo, quedas, ladoDe, particoes>>

EntregaMensagem(r) ==
  /\ PodeAgir(r)
  /\ Len(canal[r]) > 0
  /\ \E i \in 1..Len(canal[r]):
       LET m == canal[r][i] IN
       /\ canal' = [canal EXCEPT ![r] = SubSeq(@, 1, i-1) \o SubSeq(@, i+1, Len(@))]
       /\ UNCHANGED <<relogio, vivo, quedas, particaoAtiva, ladoDe, particoes>>
       /\ CASE m.tipo = "SESSAO_VALIDA" ->
                /\ IF VenceSessao(m.sessao, sessoes[r][m.chave])
                     THEN sessoes' = [sessoes EXCEPT ![r][m.chave] = m.sessao]
                     ELSE sessoes' = sessoes
                /\ UNCHANGED identidades
            [] m.tipo = "SESSAO_INVALIDA" ->
                /\ IF VenceSessao(m.sessao, sessoes[r][m.chave])
                     THEN sessoes' = [sessoes EXCEPT ![r][m.chave] = m.sessao]
                     ELSE sessoes' = sessoes
                /\ UNCHANGED identidades
            [] m.tipo = "CONTADOR_INC" ->
                /\ IF VenceIdent(m.ident, identidades[r][m.chave])
                     THEN identidades' = [identidades EXCEPT ![r][m.chave] = m.ident]
                     ELSE identidades' = identidades
                /\ UNCHANGED sessoes
            [] m.tipo = "CONTADOR_RESET" ->
                /\ IF VenceIdent(m.ident, identidades[r][m.chave])
                     THEN identidades' = [identidades EXCEPT ![r][m.chave] = m.ident]
                     ELSE identidades' = identidades
                /\ UNCHANGED sessoes
            [] m.tipo = "ID_BLOQUEIA" ->

                /\ IF VenceIdent(m.ident, identidades[r][m.chave])
                     THEN identidades' = [identidades EXCEPT ![r][m.chave] = m.ident]
                     ELSE identidades' = identidades
                /\ sessoes' = [sessoes EXCEPT ![r] =
                                [s \in SIDS |-> IF s \in m.sessoesAfetadas /\ VenceSessao(m.sessao, @[s])
                                                THEN m.sessao ELSE @[s]]]
            [] m.tipo = "ID_DESBLOQUEIA" ->
                /\ IF VenceIdent(m.ident, identidades[r][m.chave])
                     THEN identidades' = [identidades EXCEPT ![r][m.chave] = m.ident]
                     ELSE identidades' = identidades
                /\ UNCHANGED sessoes
            [] OTHER -> UNCHANGED << sessoes, identidades >>

Next ==
  \/ \E r \in REPLICAS, id \in IDS, s \in SIDS: Login(r, id, s)
  \/ \E r \in REPLICAS, s \in SIDS:             Logout(r, s)
  \/ \E r \in REPLICAS, id \in IDS:             IncrementFailure(r, id)
  \/ \E r \in REPLICAS, id \in IDS:             ResetFailures(r, id)
  \/ \E r \in REPLICAS, id \in IDS:             Block(r, id)
  \/ \E r \in REPLICAS, id \in IDS:             Unblock(r, id)
  \/ \E r \in REPLICAS:                          EntregaMensagem(r)
  \/ \E r \in REPLICAS:                          Cair(r)
  \/ \E r \in REPLICAS:                          Reviver(r)
  \/ Particionar
  \/ Mesclar

Spec == Init /\ [][Next]_vars

Quiescent == \A r \in REPLICAS: Len(canal[r]) = 0

I1 ==
  \A r1 \in REPLICAS, s \in SIDS:
    (sessoes[r1][s].estado = "INVALID" /\ sessoes[r1][s].motivo = "LOGOUT")
      => (\A r2 \in REPLICAS: sessoes[r2][s].estado # "VALID")

I2 ==
  \A r1 \in REPLICAS, id \in IDS:
    (identidades[r1][id].status = "BLOCKED") =>
      (\A r2 \in REPLICAS, s \in SIDS:
        (sessoes[r2][s].identidade = id) => (sessoes[r2][s].estado # "VALID"))

I3 ==
  \A r \in REPLICAS, id \in IDS: identidades[r][id].contador \in 0..LIMITE

I4 ==
  \A r \in REPLICAS, s \in SIDS: sessoes[r][s].motivo \in MotivosT

I5 ==
  Quiescent =>
    \A s \in SIDS, r1, r2 \in REPLICAS:
      /\ sessoes[r1][s].estado     = sessoes[r2][s].estado
      /\ sessoes[r1][s].motivo     = sessoes[r2][s].motivo
      /\ sessoes[r1][s].identidade = sessoes[r2][s].identidade

I6 ==
  Quiescent =>
    \A id \in IDS, r1, r2 \in REPLICAS:
      /\ identidades[r1][id].contador = identidades[r2][id].contador
      /\ identidades[r1][id].status   = identidades[r2][id].status

=============================================================================
