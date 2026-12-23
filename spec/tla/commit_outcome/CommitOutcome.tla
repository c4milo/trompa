--------------------------- MODULE CommitOutcome ---------------------------
(* What a pool with one connection says of each transaction, and what the server committed (docs/design.md §7 *)
(* and §8). The model holds what one process cannot see: the client, the server, the messages between them, a *)
(* cancel on a connection of its own, and a connection that is lost at any moment.                            *)
(*                                                                                                            *)
(* A request is one statement, or a transaction of two statements and its end. The program chooses, and it    *)
(* can stop a request at any time. The server can refuse BEGIN, a statement or a commit.                      *)
(*                                                                                                            *)
(* A session is one connection and the server's process for it. When the client loses a session it opens the *)
(* next one, while the process of the old one can still run and commit.                                       *)
EXTENDS Integers, Sequences, FiniteSets

CONSTANTS
    Requests,    (* the count of requests, which the program submits in order *)
    Sessions,    (* the count of sessions that the client opens at most *)
    LossesMax,   (* the connections that the network breaks *)
    StopsMax     (* the requests that the program cancels, or whose deadline passes *)

VARIABLES
    (* The client. *)
    live,        (* the session that the client uses *)
    submitted,   (* the count of requests that the program submitted *)
    todo,        (* the parts of the request that are not written yet *)
    pending,     (* the parts that are written and have no answer *)
    outbox,      (* the messages that the socket has not taken *)
    seen,        (* what the server said of the oldest part since the last "ready" *)
    spoiled,     (* whether a statement of the transaction did not run, or found no transaction *)
    stopped,     (* whether the program stopped the request *)
    claim,       (* what the final event of each part says *)
    (* A cancel for each session, on a connection of its own. *)
    cancel,      (* what the client knows of it *)
    signal,      (* the request that a CancelRequest names, while the server has not acted on it *)
    (* The network. *)
    link,        (* whether the connection of a session is up *)
    to_server,
    to_client,
    (* The server. *)
    server,
    committed,   (* the parts whose changes are durable *)
    hits,        (* for each cancel that ended something: the request that it names, and the one that it met *)
    losses,
    stops

vars == <<live, submitted, todo, pending, outbox, seen, spoiled, stopped, claim, cancel, signal, link, to_server, to_client,
          server, committed, hits, losses, stops>>
client == <<live, submitted, todo, pending, outbox, seen, spoiled, stopped, claim, cancel>>

(* Part 0 is the end of a transaction. *)
Parts == 0..2
Ends == (1..Requests) \X Parts
Nobody == 0

Statement(r) == [request |-> r, part |-> 1, kind |-> "single"]
InTransaction(r, p) == [request |-> r, part |-> p, kind |-> "statement"]
End(r, kind) == [request |-> r, part |-> 0, kind |-> kind]
Transaction(r, kind) == <<InTransaction(r, 1), InTransaction(r, 2), End(r, kind)>>

Message(type, item) == [type |-> type, request |-> item.request, part |-> item.part]
Nothing == [result |-> FALSE, error |-> FALSE, tag |-> "none"]
Reading == [state |-> "reading", request |-> Nobody, part |-> 0, block |-> "none", skips |-> FALSE, work |-> {}, tag |-> "none"]

Init ==
    /\ live = 1
    /\ submitted = 0
    /\ todo = <<>> /\ pending = <<>> /\ outbox = <<>>
    /\ seen = Nothing
    /\ spoiled = FALSE /\ stopped = FALSE
    /\ claim = [end \in Ends |-> "none"]
    /\ cancel = [s \in 1..Sessions |-> "none"]
    /\ signal = [s \in 1..Sessions |-> Nobody]
    /\ link = [s \in 1..Sessions |-> TRUE]
    /\ to_server = [s \in 1..Sessions |-> <<>>]
    /\ to_client = [s \in 1..Sessions |-> <<>>]
    /\ server = [s \in 1..Sessions |-> Reading]
    /\ committed = {}
    /\ hits = {}
    /\ losses = 0 /\ stops = 0

-----------------------------------------------------------------------------
(* The rules of the client. Each configuration of mutants/ replaces one of them. *)

(* A cancel that can still act could hit the next request. So the connection waits for the end of the cancel. *)
IsCancelOver(s) == cancel[s] \in {"none", "ended"}

(* When the connection of a cancel failed, nobody knows whether the server has it. The session then ends. *)
IsSessionSpent(s) == cancel[s] = "failed"

(* A statement behind a BEGIN that fails would commit by itself. So it waits for the answer to BEGIN. *)
WaitsForBegin(item) == item.part = 2 /\ pending /= <<>>

(* When a statement did not run, its transaction must not commit. *)
KindOfEnd(item) == IF spoiled \/ stopped THEN "rollback" ELSE item.kind

(* No cancel goes out for a commit: it could end only the wait for a standby. *)
IsCommitWritten == \E i \in 1..Len(pending) : pending[i].kind = "commit"

IsGiven(item) == \A i \in 1..Len(outbox) : ~(outbox[i].request = item.request /\ outbox[i].part = item.part)
IsCommitGiven == \E i \in 1..Len(pending) : pending[i].kind = "commit" /\ IsGiven(pending[i])

(* The outcome of a part when "ready" came, for `block`, the server's own word for its state. *)
OutcomeOfAnswer(item) ==
    CASE item.kind = "single" -> IF seen.error THEN "not_committed" ELSE "committed"
      [] item.kind = "statement" -> IF seen.error THEN "not_committed" ELSE "in_transaction"
      [] item.kind = "commit" -> IF ~seen.error /\ seen.tag = "COMMIT" THEN "committed" ELSE "not_committed"
      [] item.kind = "rollback" -> "not_committed"
OutcomeAtReady(item) == OutcomeOfAnswer(item)

(* The outcome of a part that is written when its connection is lost. `heard` is what the server said of it. A  *)
(* result is no evidence: it comes before the commit.                                                         *)
OutcomeOfEvidence(item, heard) ==
    CASE heard.error -> "not_committed"
      [] item.kind = "single" -> IF IsGiven(item) THEN "unknown" ELSE "not_committed"
      [] item.kind = "statement" -> IF IsCommitGiven THEN "unknown" ELSE "not_committed"
      [] item.kind = "commit" -> IF heard.tag = "COMMIT" THEN "committed"
                                 ELSE IF heard.tag = "ROLLBACK" \/ ~IsGiven(item) THEN "not_committed" ELSE "unknown"
      [] item.kind = "rollback" -> "not_committed"
OutcomeAtLoss(item, heard) == OutcomeOfEvidence(item, heard)

-----------------------------------------------------------------------------
(* The client. *)

IsIdle == todo = <<>> /\ pending = <<>>

Submit ==
    /\ submitted < Requests
    /\ IsIdle /\ IsCancelOver(live) /\ ~IsSessionSpent(live)
    /\ submitted' = submitted + 1
    /\ \/ todo' = <<Statement(submitted')>>
       \/ \E kind \in {"commit", "rollback"} : todo' = Transaction(submitted', kind)
    /\ spoiled' = FALSE /\ stopped' = FALSE
    /\ cancel' = [cancel EXCEPT ![live] = "none"]
    /\ UNCHANGED <<live, pending, outbox, seen, claim, signal, link, to_server, to_client, server, committed, hits, losses, stops>>

(* A part goes to the output. A statement whose types are wrong does not, and the server never hears of it. *)
Write ==
    /\ todo /= <<>>
    /\ LET item == Head(todo)
           name == <<item.request, item.part>>
           Messages(kind) == CASE kind = "single" -> <<Message("run", item), Message("sync", item)>>
                               [] kind = "statement" -> (IF item.part = 1 THEN <<Message("begin", item)>> ELSE <<>>)
                                                        \o <<Message("run", item), Message("sync", item)>>
                               [] OTHER -> <<Message(kind, item)>>
           Put(kind) == /\ outbox' = outbox \o Messages(kind)
                        /\ pending' = Append(pending, [item EXCEPT !.kind = kind])
                        /\ UNCHANGED <<claim, spoiled>>
           Drop == /\ claim' = [claim EXCEPT ![name] = "not_committed"]
                   /\ spoiled' = TRUE
                   /\ UNCHANGED <<outbox, pending>>
       IN /\ ~WaitsForBegin(item)
          /\ todo' = Tail(todo)
          /\ IF item.part = 0 THEN Put(KindOfEnd(item))
             ELSE IF spoiled \/ stopped THEN Drop
             ELSE Put(item.kind) \/ Drop
    /\ UNCHANGED <<live, submitted, seen, stopped, cancel, signal, link, to_server, to_client, server, committed, hits, losses, stops>>

(* The socket takes a message. On a broken connection it takes it too, and nobody gets it. *)
Give ==
    /\ outbox /= <<>>
    /\ outbox' = Tail(outbox)
    /\ to_server' = IF link[live] THEN [to_server EXCEPT ![live] = Append(@, Head(outbox))] ELSE to_server
    /\ UNCHANGED <<live, submitted, todo, pending, seen, spoiled, stopped, claim, cancel, signal, link, to_client, server, committed, hits, losses, stops>>

Receive ==
    /\ to_client[live] /= <<>>
    /\ to_client' = [to_client EXCEPT ![live] = Tail(@)]
    /\ LET message == Head(to_client[live])
       IN CASE message.type = "error" -> seen' = [seen EXCEPT !.error = TRUE] /\ UNCHANGED <<pending, claim, spoiled>>
            [] message.type = "tag" -> seen' = [seen EXCEPT !.tag = message.value] /\ UNCHANGED <<pending, claim, spoiled>>
            [] message.type = "done" -> seen' = [seen EXCEPT !.result = TRUE] /\ UNCHANGED <<pending, claim, spoiled>>
            [] message.type = "ready" ->
                 LET item == Head(pending)
                 IN /\ claim' = [claim EXCEPT ![<<item.request, item.part>>] = OutcomeAtReady(item)]
                    /\ pending' = Tail(pending)
                    /\ spoiled' = (spoiled \/ (item.kind = "statement" /\ message.value = "idle"))
                    /\ seen' = Nothing
    /\ UNCHANGED <<live, submitted, todo, outbox, stopped, cancel, signal, link, to_server, server, committed, hits, losses, stops>>

(* The session ends. Each part that has no end gets one, and the client opens the next session. *)
EndSession ==
    /\ LET Heard(i) == IF i = 1 THEN seen ELSE Nothing
           Written(r, p) == {i \in 1..Len(pending) : pending[i].request = r /\ pending[i].part = p}
           Waiting(r, p) == \E i \in 1..Len(todo) : todo[i].request = r /\ todo[i].part = p
       IN claim' = [end \in Ends |->
            IF Written(end[1], end[2]) /= {}
              THEN LET i == CHOOSE j \in Written(end[1], end[2]) : TRUE IN OutcomeAtLoss(pending[i], Heard(i))
              ELSE IF Waiting(end[1], end[2]) THEN "not_committed" ELSE claim[end]]
    /\ todo' = <<>> /\ pending' = <<>> /\ outbox' = <<>>
    /\ seen' = Nothing
    /\ spoiled' = FALSE /\ stopped' = FALSE
    /\ live' = live + 1

HasNextSession == live < Sessions

(* The client reads what came before the end of the stream. *)
IsEndOfStream == ~link[live] /\ to_client[live] = <<>>
Lose ==
    /\ HasNextSession
    /\ IsEndOfStream
    /\ EndSession
    /\ UNCHANGED <<submitted, cancel, signal, link, to_server, to_client, server, committed, hits, losses, stops>>

(* The client closes the session itself: no answer came in time to a request that it stopped, or a cancel can still *)
(* act. The server gets a part of what is on the way.                                                            *)
Close ==
    /\ HasNextSession
    /\ (stopped /\ ~IsIdle) \/ (IsSessionSpent(live) /\ IsIdle)
    /\ EndSession
    /\ link' = [link EXCEPT ![live] = FALSE]
    /\ \E count \in 0..Len(to_server[live]) : to_server' = [to_server EXCEPT ![live] = SubSeq(@, 1, count)]
    /\ to_client' = [to_client EXCEPT ![live] = <<>>]
    /\ UNCHANGED <<submitted, cancel, signal, server, committed, hits, losses, stops>>

-----------------------------------------------------------------------------
(* A stop, and its cancel. *)

Stop ==
    /\ stops < StopsMax
    /\ ~stopped /\ ~IsIdle
    /\ stops' = stops + 1
    /\ stopped' = TRUE
    /\ UNCHANGED <<live, submitted, todo, pending, outbox, seen, spoiled, claim, cancel, signal, link, to_server, to_client, server, committed, hits, losses>>

(* The CancelRequest goes out for the request that runs. The server can have it from now on. *)
SendCancel ==
    /\ stopped /\ cancel[live] = "none"
    /\ pending /= <<>> /\ ~IsCommitWritten
    /\ cancel' = [cancel EXCEPT ![live] = "sent"]
    /\ signal' = [signal EXCEPT ![live] = submitted]
    /\ UNCHANGED <<live, submitted, todo, pending, outbox, seen, spoiled, stopped, claim, link, to_server, to_client, server, committed, hits, losses, stops>>

(* The server ends the connection of the cancel after it has sent the signal. *)
EndCancel ==
    /\ cancel[live] = "sent" /\ signal[live] = Nobody
    /\ cancel' = [cancel EXCEPT ![live] = "ended"]
    /\ UNCHANGED <<live, submitted, todo, pending, outbox, seen, spoiled, stopped, claim, signal, link, to_server, to_client, server, committed, hits, losses, stops>>

(* The connection of the cancel breaks. The server can have the CancelRequest or not. *)
BreakCancel ==
    /\ losses < LossesMax
    /\ losses' = losses + 1
    /\ cancel[live] = "sent"
    /\ cancel' = [cancel EXCEPT ![live] = "failed"]
    /\ signal' \in {signal, [signal EXCEPT ![live] = Nobody]}
    /\ UNCHANGED <<live, submitted, todo, pending, outbox, seen, spoiled, stopped, claim, link, to_server, to_client, server, committed, hits, stops>>

-----------------------------------------------------------------------------
(* The network breaks a connection. A part of what is on the way still arrives. *)

Break ==
    /\ losses < LossesMax
    /\ losses' = losses + 1
    /\ link[live]
    /\ link' = [link EXCEPT ![live] = FALSE]
    /\ \E count \in 0..Len(to_server[live]) : to_server' = [to_server EXCEPT ![live] = SubSeq(@, 1, count)]
    /\ \E count \in 0..Len(to_client[live]) : to_client' = [to_client EXCEPT ![live] = SubSeq(@, 1, count)]
    /\ UNCHANGED <<client, signal, server, committed, hits, stops>>

-----------------------------------------------------------------------------
(* The server's process of a session. It goes on when the connection is lost, until it has read all. *)

Error == [type |-> "error", value |-> "none"]
Done == [type |-> "done", value |-> "none"]
Tag(value) == [type |-> "tag", value |-> value]
Ready(value) == [type |-> "ready", value |-> value]

Answer(s, messages) == to_client' = IF link[s] THEN [to_client EXCEPT ![s] = @ \o messages] ELSE to_client

(* An error ends what the transaction did, and the server drops each message up to the Sync. *)
Fail(s) ==
    /\ server' = [server EXCEPT ![s] = [@ EXCEPT !.state = "reading", !.request = Nobody, !.part = 0, !.skips = TRUE, !.work = {},
                                                 !.block = IF @ = "open" \/ @ = "failed" THEN "failed" ELSE "none"]]
    /\ Answer(s, <<Error>>)
    /\ UNCHANGED committed

(* The changes are durable now. The answer waits for a standby, or it goes out at once. *)
Commit(s, item, tag) ==
    /\ committed' = committed \cup server[s].work
    /\ server' = [server EXCEPT ![s] = [@ EXCEPT !.state = "waiting", !.request = item.request, !.part = item.part, !.work = {},
                                                 !.block = "none", !.tag = tag]]
    /\ UNCHANGED to_client

(* A deferred check fails at the commit. *)
FailCommit(s) ==
    /\ server' = [server EXCEPT ![s] = Reading]
    /\ Answer(s, <<Error, Ready("idle")>>)
    /\ UNCHANGED committed

ReadyOf(block) == CASE block = "open" -> "open" [] block = "failed" -> "failed" [] OTHER -> "idle"

Take(s) ==
    /\ server[s].state = "reading" /\ to_server[s] /= <<>>
    /\ to_server' = [to_server EXCEPT ![s] = Tail(@)]
    /\ LET message == Head(to_server[s])
           Stay == UNCHANGED <<server, committed, to_client>>
       IN CASE message.type = "sync" ->
                 IF server[s].block = "implicit" THEN Commit(s, message, "none") \/ FailCommit(s)
                 ELSE /\ server' = [server EXCEPT ![s].skips = FALSE]
                      /\ Answer(s, <<Ready(ReadyOf(server[s].block))>>)
                      /\ UNCHANGED committed
            [] message.type /= "sync" /\ server[s].skips -> Stay
            [] message.type = "begin" /\ ~server[s].skips ->
                 \/ server' = [server EXCEPT ![s].block = "open"] /\ UNCHANGED <<committed, to_client>>
                 \/ Fail(s)
            [] message.type = "run" /\ ~server[s].skips ->
                 IF server[s].block = "failed" THEN Fail(s)
                 ELSE /\ server' = [server EXCEPT ![s] = [@ EXCEPT !.state = "running", !.request = message.request, !.part = message.part,
                                                                   !.block = IF @ = "none" THEN "implicit" ELSE @]]
                      /\ UNCHANGED <<committed, to_client>>
            [] message.type = "commit" /\ ~server[s].skips ->
                 CASE server[s].block = "open" -> Commit(s, message, "COMMIT") \/ FailCommit(s)
                   [] server[s].block = "failed" -> /\ server' = [server EXCEPT ![s] = Reading]
                                                    /\ Answer(s, <<Tag("ROLLBACK"), Ready("idle")>>)
                                                    /\ UNCHANGED committed
                   (* PostgreSQL warns that there is no transaction, and answers as if there were one. *)
                   [] OTHER -> Answer(s, <<Tag("COMMIT"), Ready("idle")>>) /\ UNCHANGED <<server, committed>>
            [] message.type = "rollback" /\ ~server[s].skips ->
                 /\ server' = [server EXCEPT ![s] = Reading]
                 /\ Answer(s, <<Tag("ROLLBACK"), Ready("idle")>>)
                 /\ UNCHANGED committed
    /\ UNCHANGED <<client, signal, link, hits, losses, stops>>

(* A statement ends. Its result goes out before the commit that follows. *)
Finish(s) ==
    /\ server[s].state = "running"
    /\ \/ /\ server' = [server EXCEPT ![s] = [@ EXCEPT !.state = "reading", !.request = Nobody, !.part = 0,
                                                        !.work = @ \cup {<<server[s].request, server[s].part>>}]]
          /\ Answer(s, <<Done>>)
          /\ UNCHANGED committed
       \/ Fail(s)
    /\ UNCHANGED <<client, signal, link, to_server, hits, losses, stops>>

EndWait(s) ==
    /\ server' = [server EXCEPT ![s] = Reading]
    /\ Answer(s, (IF server[s].tag = "none" THEN <<>> ELSE <<Tag(server[s].tag)>>) \o <<Ready("idle")>>)
    /\ UNCHANGED committed

(* The commit is on a standby, or none is asked for. *)
FinishCommit(s) ==
    /\ server[s].state = "waiting"
    /\ EndWait(s)
    /\ UNCHANGED <<client, signal, link, to_server, hits, losses, stops>>

(* The signal of a cancel. It ends a statement, or the wait for a standby. A process that reads ignores it. *)
Signal(s) ==
    /\ signal[s] /= Nobody
    /\ signal' = [signal EXCEPT ![s] = Nobody]
    /\ CASE server[s].state = "running" -> Fail(s) /\ hits' = hits \cup {<<signal[s], server[s].request>>}
         [] server[s].state = "waiting" -> EndWait(s) /\ hits' = hits \cup {<<signal[s], server[s].request>>}
         [] server[s].state = "reading" -> UNCHANGED <<server, to_client, committed, hits>>
    /\ UNCHANGED <<client, link, to_server, losses, stops>>

-----------------------------------------------------------------------------
Client == Submit \/ Write \/ Give \/ Receive \/ Lose \/ Close \/ SendCancel \/ EndCancel
Server(s) == Take(s) \/ Finish(s) \/ FinishCommit(s) \/ Signal(s)
Next == Client \/ Stop \/ BreakCancel \/ Break \/ (\E s \in 1..Sessions : Server(s))

Spec == Init /\ [][Next]_vars /\ WF_vars(Client) /\ \A s \in 1..Sessions : WF_vars(Server(s))

-----------------------------------------------------------------------------
(* What must hold. *)

Claims == {"none", "in_transaction", "committed", "not_committed", "unknown"}
TypeOK ==
    /\ live \in 1..Sessions
    /\ claim \in [Ends -> Claims]
    /\ committed \subseteq Ends
    /\ cancel \in [1..Sessions -> {"none", "sent", "ended", "failed"}]
    /\ \A s \in 1..Sessions : server[s].state \in {"reading", "running", "waiting"}

(* What was reported as not committed never commits, also not later. *)
NoFalseLoss ==
    \A end \in Ends : claim[end] = "not_committed" =>
        IF end[2] = 0 THEN {<<end[1], 1>>, <<end[1], 2>>} \cap committed = {} ELSE end \notin committed

(* What was reported as committed is durable. A transaction commits with both of its statements. *)
NoFalseCommit ==
    \A end \in Ends : claim[end] = "committed" =>
        IF end[2] = 0 THEN {<<end[1], 1>>, <<end[1], 2>>} \subseteq committed ELSE end \in committed

(* A cancel ends its own request alone. *)
CancelHitsItsOwn == \A hit \in hits : hit[1] = hit[2]

(* An end is told once. *)
OneEnd == [][\A end \in Ends : claim[end] /= "none" => claim'[end] = claim[end]]_claim

(* Each request ends, when the client has a session left for it. *)
HasEnd(r) == claim[<<r, 1>>] \notin {"none"} /\ (claim[<<r, 1>>] /= "in_transaction" \/ claim[<<r, 0>>] /= "none")
EachRequestEnds == \A r \in 1..Requests : (submitted = r /\ live < Sessions) ~> (HasEnd(r) \/ live = Sessions)

(* The client never waits for ever: it comes to its last request, or it uses all its sessions. *)
EachRequestStarts == <>(submitted = Requests \/ live = Sessions)

(* What must be able to happen. Each of these is false in some state, or the model shows nothing. *)
NeverUnknownAndCommitted == \A end \in Ends : ~(claim[end] = "unknown" /\ end \in committed)
IsServerAtRest == \A s \in 1..Sessions : to_server[s] = <<>> /\ server[s].state = "reading"
NeverUnknownAndLost == \A end \in Ends : ~(claim[end] = "unknown" /\ committed = {} /\ IsServerAtRest)
NeverHit == hits = {}
NeverLateSignal == \A s \in 1..Sessions : ~(signal[s] /= Nobody /\ claim[<<signal[s], 1>>] = "committed")
NeverCommitAfterLoss == \A s \in 1..Sessions : ~(s < live /\ server[s].state = "waiting")
NeverTransactionCommitted == \A r \in 1..Requests : claim[<<r, 0>>] /= "committed"
=============================================================================
