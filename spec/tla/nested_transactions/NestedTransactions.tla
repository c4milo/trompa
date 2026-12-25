------------------------ MODULE NestedTransactions ------------------------
(* How a pool runs transactions inside a transaction (docs/design.md §7, "Nested transactions"). Transaction 0 is   *)
(* the outer one, which BEGIN starts and COMMIT ends. Each other one has a parent, and a savepoint marks its start. *)
(* The program gives its statements to the innermost one that is open, and it does not wait for an answer.          *)
(*                                                                                                                  *)
(* The pool sends the statements of one transaction together, before one Sync. When one of them fails, the server   *)
(* drops the others up to that Sync, and then refuses all but a rollback. So the pool must know which transaction a *)
(* failure ends, and the ones around it must go on.                                                                 *)
(*                                                                                                                  *)
(* No connection is lost here: nothing commits before the COMMIT is out, and spec/tla/commit_outcome covers a loss. *)
(* A cancel is a signal. As in that model, the pool sends nothing new until the server took it or let it go.        *)
EXTENDS Integers, Sequences, FiniteSets

CONSTANTS
    StatementsMax,  (* the statements that the program gives *)
    NestedMax,      (* the transactions that it starts inside the outer one *)
    CancelsMax      (* the statements that it cancels *)

VARIABLES
    (* The program and what it knows. *)
    made,           (* the count of transactions inside the outer one *)
    parent,
    phase,          (* of each transaction: "new", "open", "ending" or "ended" *)
    wish,           (* how the program ends it: "commit" or "rollback" *)
    given,          (* the count of statements *)
    owner,          (* the transaction of each statement *)
    claim,          (* what the pool says of each transaction: "none", "kept" or "undone" *)
    said,           (* what it says of each statement: "none", "ran" or "undone" *)
    cancels,
    (* The pool. *)
    waiting,        (* the statements and the ends that no connection has *)
    begun,          (* the transactions whose BEGIN or SAVEPOINT is out *)
    spoiled,        (* the transactions that lost a statement *)
    flight,         (* what the connection runs *)
    is_end_out,     (* whether the COMMIT or the ROLLBACK is out *)
    (* The messages, and the cancel. *)
    to_server,
    to_client,
    target,         (* the statement whose cancel is on its way, or 0 *)
    (* The server. *)
    state,          (* "none", "open" or "aborted" *)
    running,        (* the command that it runs *)
    failed,         (* the first command that failed since the last Sync *)
    stack,          (* the savepoints, each with the statements that ran since then *)
    durable,        (* the statements that committed *)
    (* What happened, for the properties. *)
    hurt,           (* the transactions that an error of the server or a cancel ended *)
    is_astray,      (* whether a cancel ended a statement of another transaction *)
    is_broken       (* whether a command named a savepoint that the server does not have *)

program == <<made, parent, phase, wish, given, owner, cancels>>
claims == <<claim, said>>
pool == <<waiting, begun, spoiled, flight, is_end_out>>
wire == <<to_server, to_client, target>>
server == <<state, running, failed, stack, durable>>
history == <<hurt, is_astray, is_broken>>
vars == <<program, claims, pool, wire, server, history>>

All == 0..NestedMax
Inner == 1..NestedMax
Statements == 1..StatementsMax
Nothing == [type |-> "nothing", of |-> 0]
NoFlight == [kind |-> "none", in |-> 0, items |-> <<>>]

(* The transactions around this one, and itself. No parent has a higher number. *)
RECURSIVE Path(_)
Path(t) == IF t = 0 THEN {0} ELSE {t} \cup Path(parent[t])
Around(t) == Path(t) \ {t}
Inside(t) == {u \in All : u <= made /\ t \in Path(u)}
IsInnermost(t) == phase[t] = "open" /\ \A u \in Inside(t) \ {t} : phase[u] /= "open"

InOf(item) == IF item.type = "end" THEN item.of ELSE owner[item.of]
Items(sequence) == {sequence[i] : i \in 1..Len(sequence)}
Ends(set) == {item.of : item \in {i \in set : i.type = "end"}}
Texts(set) == {item.of : item \in {i \in set : i.type = "statement"}}
Without(sequence, set) == SelectSeq(sequence, LAMBDA item : item \notin set)

Init ==
    /\ made = 0 /\ parent = [t \in All |-> 0] /\ phase = [t \in All |-> IF t = 0 THEN "open" ELSE "new"]
    /\ wish = [t \in All |-> "none"] /\ given = 0 /\ owner = [s \in Statements |-> 0] /\ cancels = 0
    /\ claim = [t \in All |-> "none"] /\ said = [s \in Statements |-> "none"]
    /\ waiting = <<>> /\ begun = {} /\ spoiled = {} /\ flight = NoFlight /\ is_end_out = FALSE
    /\ to_server = <<>> /\ to_client = <<>> /\ target = 0
    /\ state = "none" /\ running = Nothing /\ failed = Nothing /\ stack = <<>> /\ durable = {}
    /\ hurt = {} /\ is_astray = FALSE /\ is_broken = FALSE

-----------------------------------------------------------------------------
(* The rules of the pool. Each configuration of mutants/ breaks one of them. *)

(* The statements that go out together are all of one transaction. *)
GoTogether(first, next) == InOf(first) = InOf(next)

(* COMMIT goes out behind the statements of the outer transaction, and never behind those of an inner one. *)
CanEndFollow == flight.kind = "none" \/ (flight.kind = "bundle" /\ flight.in = 0)

(* While a cancel is on its way, nothing else goes out. *)
CanSend == target = 0

(* A transaction that lost a statement goes back to its savepoint, also when the program commits it. *)
GoesBack(t) == wish[t] = "rollback" \/ t \in spoiled

(* The transaction that an error ends. A SAVEPOINT that fails is an error of the transaction around the new one. *)
EndedBy(command) ==
    CASE command.type = "begin" -> 0
      [] command.type = "savepoint" -> parent[command.of]
      [] OTHER -> flight.in

(* What cannot run any more when `t` lost a statement. The end of `t` still goes out. *)
Lost(t, items) == {item \in items : t \in Path(InOf(item)) /\ item /= [type |-> "end", of |-> t]}

(* The end of `t` is lost too when the server never heard of it: there is no savepoint to go back to. *)
EndIsLost(t) == t /= 0 /\ t \notin begun

(* `t` lost a statement. `queue` is what waits, `ran` holds the statements that ran,
   and `dropped` those that did not. *)
Spoil(t, queue, ran, dropped) ==
    LET items == Items(queue)
        gone == Lost(t, items) \cup (IF EndIsLost(t) THEN {[type |-> "end", of |-> t]} \cap items ELSE {})
    IN /\ spoiled' = spoiled \cup {t}
       /\ waiting' = Without(queue, gone)
       /\ claim' = [u \in All |-> IF u \in Ends(gone) THEN "undone" ELSE claim[u]]
       /\ phase' = [u \in All |-> IF u \in Ends(gone) THEN "ended" ELSE phase[u]]
       /\ said' = [s \in Statements |->
                    IF s \in ran THEN "ran" ELSE IF s \in dropped \cup Texts(gone) THEN "undone" ELSE said[s]]

(* Whether nothing in it can commit, because it or one around it lost a statement. *)
IsLost(t) == Path(t) \cap spoiled /= {}

-----------------------------------------------------------------------------
(* The program. *)

Begin(t) ==
    /\ IsInnermost(t) /\ made < NestedMax
    /\ made' = made + 1
    /\ parent' = [parent EXCEPT ![made'] = t]
    /\ phase' = [phase EXCEPT ![made'] = "open"]
    /\ UNCHANGED <<wish, given, owner, cancels, claims, pool, wire, server, history>>

Give(t) ==
    /\ IsInnermost(t) /\ given < StatementsMax
    /\ given' = given + 1
    /\ owner' = [owner EXCEPT ![given'] = t]
    /\ IF IsLost(t) THEN said' = [said EXCEPT ![given'] = "undone"] /\ UNCHANGED waiting
       ELSE waiting' = Append(waiting, [type |-> "statement", of |-> given']) /\ UNCHANGED said
    /\ UNCHANGED <<made, parent, phase, wish, cancels, claim, begun, spoiled, flight, is_end_out, wire, server,
                   history>>

EndHere(t, word) == claim' = [claim EXCEPT ![t] = word] /\ phase' = [phase EXCEPT ![t] = "ended"] /\ UNCHANGED waiting

HasWork(t) == t \in begun \/ \E item \in Items(waiting) : t \in Path(InOf(item))

Commit(t) ==
    /\ IsInnermost(t)
    /\ wish' = [wish EXCEPT ![t] = "commit"]
    /\ IF t = 0 THEN phase' = [phase EXCEPT ![0] = "ending"] /\ UNCHANGED <<claim, waiting>>
       ELSE IF Around(t) \cap spoiled /= {} \/ (t \in spoiled /\ t \notin begun) THEN EndHere(t, "undone")
       ELSE IF ~HasWork(t) THEN EndHere(t, "kept")
       ELSE /\ phase' = [phase EXCEPT ![t] = "ending"]
            /\ waiting' = Append(waiting, [type |-> "end", of |-> t])
            /\ UNCHANGED claim
    /\ UNCHANGED <<made, parent, given, owner, cancels, said, begun, spoiled, flight, is_end_out, wire, server,
                   history>>

(* A rollback also ends the transactions inside that are open. The answers of what is on its way then count for `t`. *)
Rollback(t) ==
    /\ phase[t] = "open"
    /\ LET open == {u \in Inside(t) : phase[u] = "open"}
           gone == {item \in Items(waiting) : t \in Path(InOf(item))}
           rest == Without(waiting, gone)
           over == (open \ {t}) \cup Ends(gone)
           goes_out == t = 0 \/ (t \in begun /\ Around(t) \cap spoiled = {})
       IN /\ wish' = [u \in All |-> IF u \in open THEN "rollback" ELSE wish[u]]
          /\ said' = [s \in Statements |-> IF s \in Texts(gone) THEN "undone" ELSE said[s]]
          /\ phase' = [u \in All |-> IF u \in over THEN "ended"
                             ELSE IF u = t THEN (IF goes_out THEN "ending" ELSE "ended") ELSE phase[u]]
          /\ claim' = [u \in All |-> IF u \in over \/ (u = t /\ ~goes_out) THEN "undone" ELSE claim[u]]
          /\ waiting' = IF t /= 0 /\ goes_out THEN Append(rest, [type |-> "end", of |-> t]) ELSE rest
          /\ flight' = IF flight.in \in open THEN [flight EXCEPT !.in = t] ELSE flight
    /\ UNCHANGED <<made, parent, given, owner, cancels, begun, spoiled, is_end_out, wire, server, history>>

(* The program cancels a statement that waits, or one that the server can run now. *)
Cancel(s) ==
    /\ cancels < CancelsMax /\ s <= given /\ said[s] = "none"
    /\ cancels' = cancels + 1
    /\ LET item == [type |-> "statement", of |-> s]
       IN IF item \in Items(waiting)
          THEN /\ hurt' = hurt \cup {owner[s]}
               /\ Spoil(owner[s], waiting, {}, {})
               /\ UNCHANGED target
          ELSE /\ target = 0 /\ ~is_end_out
               /\ target' = s
               /\ UNCHANGED <<spoiled, waiting, claim, phase, said, hurt>>
    /\ UNCHANGED <<made, parent, wish, given, owner, begun, flight, is_end_out, to_server, to_client, server,
                   is_astray, is_broken>>

-----------------------------------------------------------------------------
(* The connection. *)

(* BEGIN and each SAVEPOINT that `t` needs, the outer one first. *)
RECURSIVE Openers(_)
Openers(t) ==
    IF t \in begun THEN <<>>
    ELSE IF t = 0 THEN <<[type |-> "begin", of |-> 0]>>
    ELSE Append(Openers(parent[t]), [type |-> "savepoint", of |-> t])

(* The items at the front of the queue that go out together. The end of a transaction is the last one of them. *)
RECURSIVE Count(_)
Count(n) ==
    IF n = Len(waiting) \/ ~GoTogether(waiting[1], waiting[n + 1]) \/ waiting[n].type = "end" THEN n
    ELSE IF waiting[n + 1].type = "end" /\ GoesBack(waiting[n + 1].of) THEN n
    ELSE Count(n + 1)

Command(item) == IF item.type = "end" THEN [type |-> "release", of |-> item.of] ELSE item

Send ==
    /\ flight.kind = "none" /\ CanSend /\ waiting /= <<>> /\ ~is_end_out
    /\ LET first == waiting[1]
           t == InOf(first)
           n == Count(1)
           items == SubSeq(waiting, 1, n)
       IN IF first.type = "end" /\ GoesBack(first.of)
          THEN /\ to_server' = Append(to_server, [type |-> "back", of |-> t])
               /\ flight' = [kind |-> "back", in |-> t, items |-> <<first>>]
               /\ waiting' = Tail(waiting)
               /\ UNCHANGED begun
          ELSE /\ to_server' = to_server \o Openers(t) \o [i \in 1..n |-> Command(items[i])]
                    \o <<[type |-> "sync", of |-> t]>>
               /\ flight' = [kind |-> "bundle", in |-> t, items |-> items]
               /\ waiting' = SubSeq(waiting, n + 1, Len(waiting))
               /\ begun' = begun \cup Path(t)
    /\ UNCHANGED <<program, claims, spoiled, is_end_out, to_client, target, server, history>>

(* The end of the outer transaction. The server never heard of one without a statement. *)
SendEnd ==
    /\ phase[0] = "ending" /\ ~is_end_out /\ waiting = <<>> /\ CanSend /\ CanEndFollow
    /\ IF 0 \notin begun
       THEN /\ phase' = [phase EXCEPT ![0] = "ended"]
            /\ claim' = [claim EXCEPT ![0] = IF GoesBack(0) THEN "undone" ELSE "kept"]
            /\ UNCHANGED <<is_end_out, to_server>>
       ELSE /\ is_end_out' = TRUE
            /\ to_server' = Append(to_server, [type |-> IF GoesBack(0) THEN "rollback" ELSE "commit", of |-> 0])
            /\ UNCHANGED <<phase, claim>>
    /\ UNCHANGED <<made, parent, wish, given, owner, cancels, said, waiting, begun, spoiled, flight, to_client,
                   target, server, history>>

(* The answer to a bundle. `failure` is the command that failed, or nothing. All behind it did not run. *)
HearBundle(failure) ==
    LET items == flight.items
        Failed(i) == Command(items[i]) = failure
        first == IF failure.type = "nothing" THEN Len(items) + 1
                 ELSE IF \E i \in 1..Len(items) : Failed(i) THEN CHOOSE i \in 1..Len(items) : Failed(i)
                 ELSE 1
        ran == Items(SubSeq(items, 1, first - 1))
        rest == SubSeq(items, first, Len(items))
        (* An end that did not run goes out again, and it is then a rollback. *)
        again == SelectSeq(rest, LAMBDA item : item.type = "end")
    IN IF failure.type = "nothing"
       THEN /\ said' = [s \in Statements |-> IF s \in Texts(ran) THEN "ran" ELSE said[s]]
            /\ claim' = [t \in All |-> IF t \in Ends(ran) THEN "kept" ELSE claim[t]]
            /\ phase' = [t \in All |-> IF t \in Ends(ran) THEN "ended" ELSE phase[t]]
            /\ UNCHANGED <<waiting, spoiled>>
       ELSE Spoil(EndedBy(failure), again \o waiting, Texts(ran), Texts(Items(rest)))

Receive ==
    /\ to_client /= <<>>
    /\ to_client' = Tail(to_client)
    /\ LET answer == Head(to_client)
       IN CASE answer.to = "sync" -> HearBundle(answer.failure) /\ flight' = NoFlight
            [] answer.to = "back" ->
                 LET t == flight.in
                 IN /\ claim' = [claim EXCEPT ![t] = "undone"]
                    /\ phase' = [phase EXCEPT ![t] = "ended"]
                    /\ flight' = NoFlight
                    /\ UNCHANGED <<said, waiting, spoiled>>
            [] OTHER ->
                 /\ claim' = [claim EXCEPT ![0] = IF answer.to = "commit" THEN "kept" ELSE "undone"]
                 /\ phase' = [phase EXCEPT ![0] = "ended"]
                 /\ UNCHANGED <<said, waiting, spoiled, flight>>
    /\ UNCHANGED <<made, parent, wish, given, owner, cancels, begun, is_end_out, to_server, target, server, history>>

-----------------------------------------------------------------------------
(* The server. It runs one command at a time, and it drops each one behind an error up to the Sync. *)

Say(to) == to_client' = Append(to_client, [to |-> to, failure |-> failed])
Kept == UNION {stack[i].ran : i \in 1..Len(stack)}
Has(t) == \E i \in 1..Len(stack) : stack[i].of = t
Place(t) == CHOOSE i \in 1..Len(stack) : stack[i].of = t

Fail(command) ==
    /\ failed' = command
    /\ state' = IF command.type = "begin" THEN "none" ELSE "aborted"
    /\ hurt' = hurt \cup {IF command.type = "savepoint" THEN parent[command.of]
                          ELSE IF command.type = "statement" THEN owner[command.of] ELSE command.of}

(* What a command does when it does not fail. *)
Run(command) ==
    CASE command.type = "begin" -> state' = "open" /\ stack' = <<[of |-> 0, ran |-> {}]>>
      [] command.type = "savepoint" -> stack' = Append(stack, [of |-> command.of, ran |-> {}]) /\ UNCHANGED state
      [] command.type = "statement" -> stack' = [stack EXCEPT ![Len(stack)].ran = @ \cup {command.of}]
                                          /\ UNCHANGED state
      [] command.type = "release" ->
           LET i == Place(command.of)
               ran == UNION {stack[j].ran : j \in i..Len(stack)}
           IN stack' = [SubSeq(stack, 1, i - 1) EXCEPT ![i - 1].ran = @ \cup ran] /\ UNCHANGED state

Take ==
    /\ running = Nothing /\ to_server /= <<>>
    /\ to_server' = Tail(to_server)
    /\ LET command == Head(to_server)
       IN CASE command.type = "sync" ->
                 Say("sync") /\ failed' = Nothing /\ UNCHANGED <<state, running, stack, durable, is_broken>>
            [] command.type = "commit" ->
                 /\ durable' = IF state = "open" THEN Kept ELSE {}
                 /\ Say(IF state = "open" THEN "commit" ELSE "rollback")
                 /\ state' = "none" /\ stack' = <<>> /\ UNCHANGED <<running, failed, is_broken>>
            [] command.type = "rollback" ->
                 Say("rollback") /\ state' = "none" /\ stack' = <<>>
                 /\ UNCHANGED <<running, failed, durable, is_broken>>
            [] command.type = "back" ->
                 /\ is_broken' = (is_broken \/ ~Has(command.of))
                 /\ Say("back")
                 /\ IF Has(command.of) THEN stack' = SubSeq(stack, 1, Place(command.of) - 1) /\ state' = "open"
                    ELSE UNCHANGED stack /\ state' = "aborted"
                 /\ UNCHANGED <<running, failed, durable>>
            [] OTHER ->
                 IF failed /= Nothing THEN UNCHANGED <<to_client, server, is_broken>>
                 ELSE /\ is_broken' = (is_broken \/ state = "aborted" \/ (command.type = "release" /\ ~Has(command.of)))
                      /\ running' = command
                      /\ UNCHANGED <<to_client, state, failed, stack, durable>>
    /\ UNCHANGED <<program, claims, pool, target, hurt, is_astray>>

Finish ==
    /\ running /= Nothing /\ ~is_broken
    /\ running' = Nothing
    /\ \/ Run(running) /\ UNCHANGED <<failed, hurt>>
       \/ Fail(running) /\ UNCHANGED stack
    /\ UNCHANGED <<program, claims, pool, wire, durable, is_astray, is_broken>>

(* The cancel arrives. It ends the command that runs, and a process that runs nothing ignores it. *)
Signal ==
    /\ target /= 0 /\ ~is_broken
    /\ target' = 0
    /\ IF running = Nothing THEN UNCHANGED <<server, hurt, is_astray>>
       ELSE /\ Fail(running) /\ running' = Nothing
            /\ is_astray' = (is_astray \/ (running.type = "statement" /\ owner[running.of] /= owner[target]))
            /\ UNCHANGED <<stack, durable>>
    /\ UNCHANGED <<program, claims, pool, to_server, to_client, is_broken>>

-----------------------------------------------------------------------------
Program == \E t \in All : Begin(t) \/ Give(t) \/ Commit(t) \/ Rollback(t)
Next == Program \/ (\E s \in Statements : Cancel(s)) \/ Send \/ SendEnd \/ Receive \/ Take \/ Finish \/ Signal
Spec == Init /\ [][Next]_vars /\ WF_vars(Send) /\ WF_vars(SendEnd)
        /\ WF_vars(Receive) /\ WF_vars(Take) /\ WF_vars(Finish) /\ WF_vars(Signal)

-----------------------------------------------------------------------------
(* What must hold. *)

TypeOK ==
    /\ phase \in [All -> {"new", "open", "ending", "ended"}]
    /\ claim \in [All -> {"none", "kept", "undone"}]
    /\ said \in [Statements -> {"none", "ran", "undone"}]
    /\ flight.kind \in {"none", "bundle", "back"}

(* The statements that commit are those that ran, in transactions that were all kept. *)
Promised == {s \in Statements : said[s] = "ran" /\ \A t \in Path(owner[s]) : claim[t] = "kept"}
ClaimsAreTrue == phase[0] = "ended" => durable = Promised

(* A transaction that the program commits is lost only when one of its own statements failed,
   or when one around it ends. *)
OnlyItsOwnErrorEndsOne ==
    \A t \in All : claim[t] = "undone" /\ wish[t] = "commit" => \E u \in Path(t) : u \in hurt \/ wish[u] = "rollback"

(* A cancel ends no statement of another transaction. *)
CancelsStayInside == ~is_astray

(* Each savepoint that a command names is there, and nothing goes to a transaction that the server refuses. *)
EachSavepointIsThere == ~is_broken

(* Each transaction that the program ends has an end. *)
EachEndComes == \A t \in All : phase[t] = "ending" ~> phase[t] = "ended"

(* What must be able to happen. Each of these is false in some state, or the model shows nothing. *)
NeverCommitsAroundAnError == ~(phase[0] = "ended" /\ claim[0] = "kept"
    /\ (\E t \in Inner : t \in hurt /\ claim[t] = "undone") /\ durable /= {})
NeverKeepsThreeLevels == ~(phase[0] = "ended" /\ (\E s \in durable : Cardinality(Path(owner[s])) = 3))
NeverFailsASavepoint == failed.type /= "savepoint"
NeverRollsBackAnOpenOne == ~(\E t \in Inner : wish[t] = "rollback" /\ phase[t] = "ended"
    /\ parent[t] /= 0 /\ wish[parent[t]] = "rollback" /\ claim[0] = "kept")
=============================================================================
