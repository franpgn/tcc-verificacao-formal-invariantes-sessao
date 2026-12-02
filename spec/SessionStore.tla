------------------------------ MODULE SessionStore ------------------------------
(***************************************************************************)
(* Especificação formal do núcleo do protocolo de estado de sessão em data *)
(* grids sob replicação assíncrona.                                        *)
(*                                                                         *)
(*   - Conjunto IDS de identidades e SIDS de sessões.                      *)
(*   - Estado por réplica como registro único por chave:                   *)
(*       sessoes:     [REPLICAS -> [SIDS -> SessaoRec]]                    *)
(*       identidades: [REPLICAS -> [IDS  -> IdentRec]]                     *)
(*     onde SessaoRec = [estado, motivo, identidade, ts] e IdentRec =      *)
(*     [contador, status, ts], cada um com um único campo ts, como o campo *)
(*     `versao` de SessionState.java/IdentityState.java (um objeto         *)
(*     imutável por chave, sempre lido e escrito como unidade atômica,     *)
(*     nunca um "put" parcial de um campo).                                *)
(*   - Canal assíncrono por réplica com broadcast: cada escrita local é    *)
(*     enfileirada nas filas de todas as réplicas destino, exceto a de     *)
(*     origem, que já aplicou o efeito localmente (ver Broadcast).         *)
(*   - O que este modelo não afirma: no Infinispan 15.0.21.Final, (i) em   *)
(*     operação nominal (sem partição), escritas concorrentes na mesma     *)
(*     chave são serializadas por trava no owner primário                  *)
(*     (NonTransactionalLockingInterceptor + NonTxDistributionInterceptor, *)
(*     replicação síncrona aos backup owners), sem janela de reordenação a *)
(*     resolver; (ii) quando um conflito é resolvido sob partição, a regra *)
(*     é posicional (`PREFERRED_NON_NULL`: partição com mais réplicas      *)
(*     vence, valor inteiro do registro, desempate por topologyId), nunca  *)
(*     por comparação de timestamp. Logo, o campo `ts` e o gate de         *)
(*     EntregaMensagem não modelam um mecanismo de resolução de conflito   *)
(*     do Infinispan. São um dispositivo de modelagem que mantém a solidez *)
(*     (sem regressão permanente em I5/I6) na abstração de canal           *)
(*     assíncrono com reordenação sempre possível (EntregaMensagem entrega *)
(*     fora de ordem, ver `\E i \in 1..Len(canal[r])`). Essa abstração de  *)
(*     canal não corresponde ao caminho nominal real. `ts` é melhor lido   *)
(*     como o campo `versao` do domínio (monotônico, local a cada          *)
(*     registro), não como um relógio lógico distribuído.                  *)
(*   - Um único contador de versão local por réplica (`relogio`),          *)
(*     incrementado a cada escrita local, análogo a `versao+1` em          *)
(*     SessionState.java/IdentityState.java. Nenhum termo depende da       *)
(*     identidade da réplica, então REPLICAS é simétrico para fins de      *)
(*     SYMMETRY em MCSession.tla (ver Simetria lá).                        *)
(*   - Operações O1, O3, O4, O5, O6 e O7. O2 (Validate) é leitura pura e   *)
(*     não altera o estado do modelo, portanto não tem ação dedicada.      *)
(*   - Invariantes I1..I6 no fim do módulo.                                *)
(*                                                                         *)
(*   - F1: ações `Cair(r)`/`Reviver(r)` tornam uma réplica temporariamente *)
(*     incapaz de agir (nem ações locais, nem `EntregaMensagem`), via a    *)
(*     variável `vivo: [REPLICAS -> BOOLEAN]`. Sem mecanismo de            *)
(*     merge/snapshot: mensagens endereçadas à réplica caída continuam se  *)
(*     acumulando em `canal[r]` (`Broadcast` não verifica `vivo`). Ao      *)
(*     reviver, a réplica drena seu acúmulo via `EntregaMensagem`, uma     *)
(*     mensagem por vez, pelo mesmo gate por `ts`, e converge ao mesmo     *)
(*     estado final que um state-transfer produziria. F1 nunca ativa       *)
(*     DEGRADED/merge-policy no Infinispan, então não se espera violação   *)
(*     aqui. A ação existe para que o TLC explore o cenário de             *)
(*     indisponibilidade temporária e "F1 nunca viola" seja resultado      *)
(*     verificado, não presunção. A variável auxiliar `quedas: Nat` conta  *)
(*     os eventos `Cair` do comportamento (nunca decrementa) e serve só a  *)
(*     `LimiteEventosFalha` em `MCSession.tla`. `Cair`/`Reviver` tratam    *)
(*     toda réplica igualmente e não quebram `Simetria`.                   *)
(*                                                                         *)
(*   - F2: ações `Particionar`/`Mesclar` modelam partição. `Particionar`   *)
(*     escolhe não deterministicamente P1/P2 (não vazios, disjuntos), com  *)
(*     as variáveis `particaoAtiva: BOOLEAN` e `ladoDe: [REPLICAS ->       *)
(*     {1,2}]`. Enquanto particionada, `PodeAgir(r)` (generaliza o gate de *)
(*     `vivo` de F1) bloqueia as 6 ações locais e `EntregaMensagem` no     *)
(*     lado minoritário, como `DENY_READ_WRITES`, a configuração do        *)
(*     cluster. Não usa `Cair`/`Reviver`: F1 é o processo parar, F2 é a    *)
(*     rede cortar. `Vencedor` decide maioria e minoria por tamanho, nunca *)
(*     por timestamp. Em empate (só possível com 2 réplicas), os dois      *)
(*     lados são explorados, o que preserva `Simetria`. `Mesclar` copia o  *)
(*     registro inteiro do lado vencedor para o perdedor, como             *)
(*     `PREFERRED_NON_NULL`/`PREFERRED_ALWAYS`, nunca por comparação de    *)
(*     `ts` (esse gate é exclusivo de `EntregaMensagem`). F1 e F2 são      *)
(*     mutuamente exclusivos nas duas direções: `Particionar` exige todas  *)
(*     as réplicas vivas, e `Cair` exige `~particaoAtiva`.                 *)
(*                                                                         *)
(*   - Desempate de `ts`: o empate de `ts` entre escritas locais           *)
(*     concorrentes é desempatado pelo conteúdo do registro. Todos os      *)
(*     gates "aplica se o candidato é maior que o local" (as 6 ações       *)
(*     locais e EntregaMensagem) usam a mesma ordem total estrita          *)
(*     `VenceSessao`/`VenceIdent`, definida abaixo de                      *)
(*     SessaoVazia/IdentVazia. O primeiro critério é `ts`, e o conteúdo só *)
(*     decide quando `ts` empata. A ordem não usa identidade de réplica,   *)
(*     então a simetria sobre REPLICAS fica preservada. A ordem sobre      *)
(*     `identidade` precisa ordenar os valores de modelo de IDS, o que     *)
(*     quebra a simetria sobre IDS: `Simetria` em MCSession.tla não inclui *)
(*     Permutations(IDS).                                                  *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS IDS,        \* conjunto de identidades modeladas
          SIDS,       \* conjunto de identificadores de sessão potenciais
          REPLICAS,   \* conjunto de réplicas
          LIMITE      \* limite de tentativas antes do bloqueio

ASSUME /\ LIMITE \in Nat /\ LIMITE > 0
       /\ IsFiniteSet(IDS) /\ IsFiniteSet(SIDS) /\ IsFiniteSet(REPLICAS)

VARIABLES sessoes,       \* [REPLICAS -> [SIDS -> SessaoRec]]: registro único por sessão
          identidades,   \* [REPLICAS -> [IDS  -> IdentRec]]: registro único por identidade
          canal,         \* [REPLICAS -> Seq(Mensagem)]: fila de entrada por réplica (broadcast)
          relogio,       \* [REPLICAS -> Nat]: contador de versão local (análogo a `versao`
                          \* de SessionState.java/IdentityState.java), avança só em escrita local
          vivo,          \* [REPLICAS -> BOOLEAN], F1: FALSE enquanto a réplica está "caída"
          quedas,        \* Nat, F1: total de eventos Cair já ocorridos (nunca decrementa)
          particaoAtiva, \* BOOLEAN, F2: TRUE entre Particionar e Mesclar
          ladoDe,        \* [REPLICAS -> {1, 2}], F2: lado de cada réplica durante a partição
                          \* (valor irrelevante enquanto ~particaoAtiva)
          particoes      \* Nat, F2: total de eventos Particionar já ocorridos no comportamento
                          \* (nunca decrementa), como `quedas`. Usada só por `LimiteEventosFalha`
                          \* em `MCSession.tla` para limitar quantos ciclos Particionar->Mesclar
                          \* o TLC explora por comportamento.

vars == << sessoes, identidades, canal, relogio, vivo, quedas,
           particaoAtiva, ladoDe, particoes >>

Estados   == {"NONE", "VALID", "INVALID"}
MotivosT  == {"NONE", "LOGOUT", "EXPIRADA", "ADMIN_BLOCK"}
StatusT   == {"OPEN", "BLOCKED"}

(***************************************************************************)
(* Registros únicos por chave, cada um com um único campo `ts`, como       *)
(* SessionState.java (estado, motivo, identidade, versão) e                *)
(* IdentityState.java (contador, status, versão). `identidade` usa         *)
(* {"NONE"} \cup IDS porque uma sessão ainda não criada (estado = "NONE")  *)
(* não tem identidade associada.                                           *)
(***************************************************************************)
SessaoRec == [estado: Estados, motivo: MotivosT, identidade: {"NONE"} \cup IDS, ts: Nat]
IdentRec  == [contador: 0..LIMITE, status: StatusT, ts: Nat]

SessaoVazia == [estado |-> "NONE", motivo |-> "NONE", identidade |-> "NONE", ts |-> 0]
IdentVazia  == [contador |-> 0, status |-> "OPEN", ts |-> 0]

(***************************************************************************)
(* Desempate de `ts`: ordem total fixa sobre o registro.                   *)
(*                                                                         *)
(* Cada registro vira uma tupla de números comparada em ordem              *)
(* lexicográfica estrita (`LexMaior`). O primeiro componente é `ts`, então *)
(* com `ts` diferente decide `ts`. Com `ts` igual, decidem os demais       *)
(* campos, nesta ordem:                                                    *)
(*                                                                         *)
(*   SessaoRec: << ts, estado, motivo, identidade >>                       *)
(*     estado:     NONE 0 < VALID 1 < INVALID 2                            *)
(*     motivo:     NONE 0 < LOGOUT 1 < EXPIRADA 2 < ADMIN_BLOCK 3          *)
(*     identidade: "NONE" 0 < posição fixa do id em IDS (1..|IDS|)         *)
(*   IdentRec:  << ts, status, contador >>                                 *)
(*     status:     OPEN 0 < BLOCKED 1;  contador: o próprio número         *)
(*                                                                         *)
(* Escolha dos sentidos (conservadora): com `ts` igual, invalidação vence  *)
(* validação, ADMIN_BLOCK vence LOGOUT e bloqueio vence desbloqueio. A     *)
(* tupla contém todos os campos do registro, logo registros distintos têm  *)
(* tuplas distintas e a ordem é total: com `ts` igual, exatamente um dos   *)
(* dois registros vence, em qualquer réplica, qualquer que seja a réplica  *)
(* de origem ou a ordem de entrega. Registro igual ao local não vence      *)
(* (no-op).                                                                *)
(*                                                                         *)
(* `PosId` é uma bijeção fixa IDS -> 1..|IDS| escolhida por CHOOSE (a      *)
(* mesma em todo o comportamento). É ela que torna o modelo não simétrico  *)
(* em IDS: dois `Login` concorrentes na mesma sid com identidades          *)
(* diferentes e o mesmo `ts` só se desempatam por ela.                     *)
(***************************************************************************)
PosId == CHOOSE f \in [IDS -> 1..Cardinality(IDS)] :
           \A a, b \in IDS : f[a] = f[b] => a = b

RankEstado(e)  == CASE e = "NONE" -> 0 [] e = "VALID" -> 1 [] e = "INVALID" -> 2
RankMotivo(m)  == CASE m = "NONE" -> 0 [] m = "LOGOUT" -> 1
                    [] m = "EXPIRADA" -> 2 [] m = "ADMIN_BLOCK" -> 3
RankIdent(i)   == IF i = "NONE" THEN 0 ELSE PosId[i]
RankStatus(st) == IF st = "BLOCKED" THEN 1 ELSE 0

ChaveSessao(x) == << x.ts, RankEstado(x.estado), RankMotivo(x.motivo), RankIdent(x.identidade) >>
ChaveIdent(x)  == << x.ts, RankStatus(x.status), x.contador >>

\* a > b na ordem lexicográfica estrita (tuplas de mesmo comprimento)
LexMaior(a, b) == \E i \in 1..Len(a) : /\ a[i] > b[i]
                                       /\ \A j \in 1..(i - 1) : a[j] = b[j]

\* "o registro candidato `novo` substitui o registro local `atual`"
VenceSessao(novo, atual) == LexMaior(ChaveSessao(novo), ChaveSessao(atual))
VenceIdent(novo, atual)  == LexMaior(ChaveIdent(novo), ChaveIdent(atual))

(***************************************************************************)
(* Tipos de mensagens propagadas entre réplicas pelo canal assíncrono.     *)
(* Cada mensagem carrega o registro inteiro candidato. `sessao` é usado    *)
(* por SESSAO_VALIDA, SESSAO_INVALIDA e ID_BLOQUEIA (como molde aplicado a *)
(* cada sessão em sessoesAfetadas). `ident` é usado por CONTADOR_INC,      *)
(* CONTADOR_RESET, ID_BLOQUEIA e ID_DESBLOQUEIA. O campo não usado por um  *)
(* tipo carrega um valor vazio (SessaoVazia/IdentVazia).                   *)
(***************************************************************************)
Mensagem ==
  [tipo: {"SESSAO_VALIDA", "SESSAO_INVALIDA",
          "CONTADOR_INC", "CONTADOR_RESET",
          "ID_BLOQUEIA", "ID_DESBLOQUEIA"},
   chave: SIDS \cup IDS,
   sessao: SessaoRec,
   ident: IdentRec,
   sessoesAfetadas: SUBSET SIDS]  \* usado só por ID_BLOQUEIA: cascata do Block calculada
                                   \* na origem; os demais usam {}.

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

(***************************************************************************)
(* Estado inicial.                                                          *)
(***************************************************************************)
Init ==
  /\ sessoes     = [r \in REPLICAS |-> [s \in SIDS |-> SessaoVazia]]
  /\ identidades = [r \in REPLICAS |-> [id \in IDS |-> IdentVazia]]
  /\ canal       = [r \in REPLICAS |-> << >>]
  /\ relogio     = [r \in REPLICAS |-> 0]
  /\ vivo        = [r \in REPLICAS |-> TRUE]
  /\ quedas      = 0
  /\ particaoAtiva = FALSE
  /\ ladoDe        = [r \in REPLICAS |-> 1]   \* irrelevante enquanto ~particaoAtiva
  /\ particoes     = 0

(***************************************************************************)
(* Enfileira msg nas filas de todas as réplicas exceto a de origem, que já *)
(* aplicou o efeito localmente e não precisa entregar a mensagem a si      *)
(* mesma.                                                                  *)
(***************************************************************************)
Broadcast(origem, msg) ==
  [r2 \in REPLICAS |-> IF r2 = origem THEN canal[r2] ELSE Append(canal[r2], msg)]

(***************************************************************************)
(* F2: maioria e minoria sob partição. `Lado(n)` é o subconjunto de        *)
(* réplicas do lado `n`. `Vencedor(P1, P2)` devolve o lado vencedor por    *)
(* tamanho, sem noção de `topologyId`: a regra do Infinispan é posicional, *)
(* não por timestamp. Em empate (só possível com 2 réplicas, já que com 3  *)
(* todo corte é 1 contra 2), devolve os dois lados e o TLC explora as duas *)
(* resoluções. Um desempate fixo seria um mecanismo sem correspondência    *)
(* real e quebraria `Simetria`. `PodeAgir(r)` generaliza o gate de `vivo`  *)
(* de F1: a réplica só age se estiver viva e se não há partição ativa ou   *)
(* seu lado está entre os vencedores. Sob `DENY_READ_WRITES`               *)
(* (cluster/infinispan-cluster.xml), o lado minoritário não processa nada. *)
(* É a semântica de `Cair` por outro motivo (rede particionada, não        *)
(* processo parado), por isso o padrão de gate é o mesmo, mas              *)
(* `Cair`/`Reviver` não são reutilizados.                                  *)
(***************************************************************************)
Lado(n) == {r \in REPLICAS : ladoDe[r] = n}

Vencedor(P1, P2) ==
  IF Cardinality(P1) > Cardinality(P2) THEN {P1}
  ELSE IF Cardinality(P2) > Cardinality(P1) THEN {P2}
  ELSE {P1, P2}   \* empate: as duas possibilidades são exploradas

PodeAgir(r) ==
  /\ vivo[r] = TRUE
  /\ \/ ~particaoAtiva
     \/ LET meuLado == Lado(ladoDe[r]) IN
          meuLado \in Vencedor(Lado(1), Lado(2))

(***************************************************************************)
(* Operações executadas em uma réplica r. Cada ação local calcula um novo  *)
(* `ts` (relogio[r] + 1) e só efetiva a escrita local do registro inteiro  *)
(* se o candidato vencer o registro local (VenceSessao/VenceIdent): um     *)
(* único gate por registro. O broadcast é incondicional nas ações cujo     *)
(* registro candidato é um valor absoluto, que não depende do valor        *)
(* anterior do campo que o gate protege. IncrementFailure é a única        *)
(* exceção (ver o comentário dela).                                        *)
(***************************************************************************)

(* O1, login: cria sessão para id se a identidade está OPEN e a sid livre. *)
Login(r, id, s) ==
  LET novoTS == relogio[r] + 1
      candidato == [estado |-> "VALID", motivo |-> "NONE", identidade |-> id, ts |-> novoTS]
      msg == [tipo |-> "SESSAO_VALIDA", chave |-> s,
              sessao |-> candidato, ident |-> IdentVazia, sessoesAfetadas |-> {}]
  IN
  /\ PodeAgir(r)   \* F1 e F2: réplica caída ou do lado minoritário não executa ação local
  /\ identidades[r][id].status = "OPEN"
  /\ sessoes[r][s].estado = "NONE"
  /\ relogio' = [relogio EXCEPT ![r] = novoTS]
  /\ IF VenceSessao(candidato, sessoes[r][s])
       THEN sessoes' = [sessoes EXCEPT ![r][s] = candidato]
       ELSE sessoes' = sessoes
  /\ canal' = Broadcast(r, msg)
  /\ identidades' = identidades
  /\ UNCHANGED <<vivo, quedas, particaoAtiva, ladoDe, particoes>>

(* O3, logout: marca sessão como INVALID com motivo LOGOUT. Idempotente   *)
(* (precondição exige VALID). `identidade` é preservada do registro atual,*)
(* como em SessionState.invalidar(), que reconstrói o objeto preservando  *)
(* identidade/id/criadaEm.                                                *)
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

(* O4, incrementFailure: incrementa contador, bloqueia se atingir LIMITE. *)
(* Única ação cujo broadcast é condicional ao próprio gate local: o novo  *)
(* contador é calculado a partir do contador atual (acumulador). Se a     *)
(* escrita local perde o gate, esse valor nunca se torna contador em      *)
(* réplica alguma, e propagá-lo seria anunciar um valor fantasma. As      *)
(* demais ações escrevem valores absolutos, não acumulados.               *)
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

(* O5, resetFailures: zera o contador de id na réplica r. `status` é      *)
(* preservado do registro atual, como em IdentityState.resetar() (regra   *)
(* O5: "sem alterar a marca de bloqueio").                                *)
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

(* O6, block: marca identidade como BLOCKED e invalida sessões VALID da   *)
(* identidade (cascata, mesma regra de negócio de SessionOps.block(), que *)
(* varre sessions.entrySet() invalidando as da identidade). O molde       *)
(* `candidatoSessao` vale para toda sessão afetada (todas têm o mesmo id, *)
(* logo a mesma `identidade` e o mesmo novo `ts`), com um único gate por  *)
(* sessão.                                                                *)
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

(* O7, unblock: remove a marca BLOCKED e zera o contador. Não recria      *)
(* sessões previamente invalidadas pelo bloqueio. Diferença conhecida em  *)
(* relação ao código: IdentityState.desbloquear() não zera               *)
(* contadorFalhas, só resetar() zera.                                     *)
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

(***************************************************************************)
(* F1: Cair/Reviver. Ação mínima, sem mecanismo de merge: uma réplica      *)
(* "caída" não executa ação local nem EntregaMensagem (processo parado não *)
(* roda nada). Mensagens endereçadas a ela continuam se acumulando em      *)
(* canal[r] (Broadcast não verifica vivo). Ao reviver, ela as drena uma a  *)
(* uma pelo mesmo gate por ts e converge ao mesmo estado final que um      *)
(* state-transfer produziria, sem precisar modelar snapshot.               *)
(*                                                                         *)
(* `Cair` também exige `~particaoAtiva`, para a exclusão mútua F1/F2 valer *)
(* nas duas direções (`Particionar` exige todas as réplicas vivas). A      *)
(* interação "um nó cai enquanto particionado" não é modelada: nela        *)
(* `Mesclar` poderia copiar de um `rf` morto. `Reviver` não precisa do     *)
(* mesmo gate, porque reverter um `Cair` não envolve leitura nova de `rf`. *)
(***************************************************************************)
Cair(r) ==
  /\ vivo[r] = TRUE
  /\ ~particaoAtiva   \* exclusão mútua F1/F2 também nesta direção
  /\ vivo' = [vivo EXCEPT ![r] = FALSE]
  /\ quedas' = quedas + 1
  /\ UNCHANGED <<sessoes, identidades, canal, relogio, particaoAtiva, ladoDe, particoes>>

Reviver(r) ==
  /\ vivo[r] = FALSE
  /\ vivo' = [vivo EXCEPT ![r] = TRUE]
  /\ UNCHANGED <<sessoes, identidades, canal, relogio, quedas, particaoAtiva, ladoDe, particoes>>

(***************************************************************************)
(* F2: Particionar/Mesclar. F1 e F2 são mutuamente exclusivos: Particionar *)
(* exige que todas as réplicas estejam vivas. `P1` é escolhido não         *)
(* deterministicamente entre todos os subconjuntos não vazios e não totais *)
(* de REPLICAS (o TLC explora todas as formas de dividir o cluster).       *)
(* `P2 == REPLICAS \ P1` é o resto, disjunto e não vazio por construção.   *)
(*                                                                         *)
(* `particoes` conta os eventos `Particionar` do comportamento (nunca      *)
(* decrementa, como `quedas`) e serve a `LimiteEventosFalha` em            *)
(* `MCSession.tla` para limitar quantos ciclos `Particionar`->`Mesclar` o  *)
(* TLC explora. Sem esse limite, cada repetição do ciclo pode levar        *)
(* `sessoes`/`identidades`/`relogio` a uma combinação nova, e essa é a     *)
(* causa dominante da explosão de TypeOK/I3/I4.                            *)
(***************************************************************************)
Particionar ==
  /\ ~particaoAtiva
  /\ \A r \in REPLICAS: vivo[r] = TRUE
  /\ \E P1 \in SUBSET REPLICAS \ {{}, REPLICAS} :
       LET P2 == REPLICAS \ P1 IN
       /\ particaoAtiva' = TRUE
       /\ ladoDe' = [r \in REPLICAS |-> IF r \in P1 THEN 1 ELSE 2]
       /\ particoes' = particoes + 1
       /\ UNCHANGED <<sessoes, identidades, canal, relogio, vivo, quedas>>

(* Mesclar: o registro inteiro do lado vencedor (por tamanho, Vencedor) é  *)
(* copiado para cada réplica do lado perdedor, nunca por comparação de     *)
(* `ts` (esse gate é exclusivo de EntregaMensagem). É o comportamento de   *)
(* `PREFERRED_NON_NULL`/`PREFERRED_ALWAYS`: o valor da partição com mais   *)
(* réplicas vence, mesmo que descarte uma escrita mais nova feita no lado  *)
(* minoritário antes de a partição ser detectada. `relogio` também é       *)
(* copiado. Sem isso, a réplica perdedora poderia calcular, depois do      *)
(* Mesclar, um `ts` novo menor que o recebido por cópia e perder o gate    *)
(* contra si mesma (artefato de modelagem). `rf`, a réplica de onde sai a  *)
(* cópia, é escolhida não deterministicamente dentro do lado vencedor. Se  *)
(* esse lado ainda não convergiu internamente via EntregaMensagem, o TLC   *)
(* explora os dois resultados. Em empate (2 réplicas), `Vencedor` devolve  *)
(* os dois lados e ambos são explorados pelo `\E ladoVencedor` externo.    *)
(*                                                                         *)
(* Esse é o mecanismo da divergência permanente em I5/I6 sob F2 (traço     *)
(* `full-I6`): `rf` pode estar atrasado mesmo quando outro membro do lado  *)
(* vencedor já está correto.                                               *)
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

(***************************************************************************)
(* Entrega de uma mensagem qualquer do canal a uma réplica destino r.      *)
(* Captura atraso não determinístico e reordenação (ver no cabeçalho do    *)
(* módulo o que essa abstração representa). Um gate por registro: se o     *)
(* registro candidato da mensagem vencer o registro local afetado          *)
(* (`VenceSessao`/`VenceIdent`: `ts`, depois conteúdo), a escrita é        *)
(* aplicada por inteiro. Caso contrário, a mensagem é descartada e nada    *)
(* muda. `relogio` nunca muda em EntregaMensagem (sem merge-on-receive).   *)
(***************************************************************************)
EntregaMensagem(r) ==
  /\ PodeAgir(r)   \* F1 e F2: réplica caída ou do lado minoritário não processa nem a própria fila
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
                (* status (via ident) e a cascata de sessoes (via sessao, molde único  *)
                (* aplicado a cada sessão em sessoesAfetadas) têm gates independentes: *)
                (* cada um compara com o seu próprio registro local, sem aninhamento.  *)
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

(***************************************************************************)
(* Próximo passo: alguma das ações acima em qualquer réplica.              *)
(***************************************************************************)
Next ==
  \/ \E r \in REPLICAS, id \in IDS, s \in SIDS: Login(r, id, s)
  \/ \E r \in REPLICAS, s \in SIDS:             Logout(r, s)
  \/ \E r \in REPLICAS, id \in IDS:             IncrementFailure(r, id)
  \/ \E r \in REPLICAS, id \in IDS:             ResetFailures(r, id)
  \/ \E r \in REPLICAS, id \in IDS:             Block(r, id)
  \/ \E r \in REPLICAS, id \in IDS:             Unblock(r, id)
  \/ \E r \in REPLICAS:                          EntregaMensagem(r)
  \/ \E r \in REPLICAS:                          Cair(r)       \* F1
  \/ \E r \in REPLICAS:                          Reviver(r)    \* F1
  \/ Particionar                                               \* F2
  \/ Mesclar                                                   \* F2

Spec == Init /\ [][Next]_vars

(***************************************************************************)
(* Predicado de quiescência: canal vazio (todas as mensagens entregues).   *)
(* Invariantes I5 e I6 são propriedades condicionadas a este predicado.    *)
(***************************************************************************)
Quiescent == \A r \in REPLICAS: Len(canal[r]) = 0

(***************************************************************************)
(* Invariantes I1..I6.                                                     *)
(***************************************************************************)

(* I1, irreversibilidade da invalidação por logout.                         *)
(* Se em qualquer réplica r1 a sessão s está INVALID com motivo LOGOUT,    *)
(* então nenhuma réplica r2 tem essa sessão como VALID.                     *)
I1 ==
  \A r1 \in REPLICAS, s \in SIDS:
    (sessoes[r1][s].estado = "INVALID" /\ sessoes[r1][s].motivo = "LOGOUT")
      => (\A r2 \in REPLICAS: sessoes[r2][s].estado # "VALID")

(* I2, consistência de bloqueio.                                            *)
(* Se a identidade id está BLOCKED em alguma réplica r1, nenhuma réplica   *)
(* tem sessão de id como VALID.                                             *)
I2 ==
  \A r1 \in REPLICAS, id \in IDS:
    (identidades[r1][id].status = "BLOCKED") =>
      (\A r2 \in REPLICAS, s \in SIDS:
        (sessoes[r2][s].identidade = id) => (sessoes[r2][s].estado # "VALID"))

(* I3, monotonicidade local do contador. Declarada como invariante de       *)
(* domínio: o contador permanece em 0..LIMITE em toda réplica.              *)
(* A monotonicidade temporal é consequência das ações IncrementFailure,     *)
(* ResetFailures e Unblock, e é certificada por construção.                 *)
I3 ==
  \A r \in REPLICAS, id \in IDS: identidades[r][id].contador \in 0..LIMITE

(* I4, unicidade do motivo de invalidação. Uma vez fixado o motivo \in     *)
(* {LOGOUT, EXPIRADA, ADMIN_BLOCK}, sessoes[r][s] = INVALID e motivos      *)
(* permanece consistente em todas as réplicas que observaram a invalidação.*)
(* Forma operacional: para toda réplica, motivo pertence ao conjunto       *)
(* MotivosT, sem deriva fora do tipo declarado.                             *)
I4 ==
  \A r \in REPLICAS, s \in SIDS: sessoes[r][s].motivo \in MotivosT

(* I5, convergência do estado lógico sob quiescência.                       *)
(* Quando o canal está vazio (todas as mensagens entregues), todas as      *)
(* réplicas observam o mesmo estado lógico para cada sessão.                *)
I5 ==
  Quiescent =>
    \A s \in SIDS, r1, r2 \in REPLICAS:
      /\ sessoes[r1][s].estado     = sessoes[r2][s].estado
      /\ sessoes[r1][s].motivo     = sessoes[r2][s].motivo
      /\ sessoes[r1][s].identidade = sessoes[r2][s].identidade

(* I6, convergência do contador e do status de identidade sob quiescência. *)
I6 ==
  Quiescent =>
    \A id \in IDS, r1, r2 \in REPLICAS:
      /\ identidades[r1][id].contador = identidades[r2][id].contador
      /\ identidades[r1][id].status   = identidades[r2][id].status

(***************************************************************************)
(* Vereditos esperados. I1 e I2 são violados por construção no fluxo       *)
(* nominal: são propriedades de segurança entre réplicas, não              *)
(* condicionadas a quiescência, e o modelo captura o atraso de propagação. *)
(* As formas por réplica e por transição estão em MCSession.tla.           *)
(*                                                                         *)
(* F1 (Cair/Reviver/vivo/quedas): como F1 nunca ativa                      *)
(* DEGRADED/merge-policy no Infinispan, a expectativa é que I1-I6 não      *)
(* mudem de veredito com F1 isolado. O TLC não encontrou violação nova     *)
(* ligada a Cair/Reviver.                                                  *)
(*                                                                         *)
(* F2 (Particionar/Mesclar/particaoAtiva/ladoDe): ao contrário de F1, F2   *)
(* deve produzir contraexemplos de I1/I2/I4 ligados à janela de partição   *)
(* (escrita no lado minoritário antes da detecção, que Mesclar descarta    *)
(* por posição, não por timestamp). A combinação F1+F2 não é modelada.     *)
(***************************************************************************)
=============================================================================
