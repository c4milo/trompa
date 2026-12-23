----------------------------- MODULE CopyData -----------------------------
(* How a connection and the server's process agree on the end of a COPY (docs/design.md §6, rules 15 and 16). *)
(* The client sends its requests one after the other. Each one is a COPY from the client, a COPY to it, or a    *)
(* COPY that needs neither. The program can stop a request at any time.                                         *)
(*                                                                                                              *)
(* PostgreSQL drops a Sync that it reads while it waits for data. But a trigger can fail after the server has   *)
(* asked for the data and before it has read any. The Sync then has an answer. So the count of the answers      *)
(* depends on the place of the Sync, and the client must know the count.                                        *)
(*                                                                                                              *)
(* The connection is never lost here: spec/tla/commit_outcome covers that. A cancel is a signal, and the client *)
(* sends nothing new before the server has taken it or let it go, as in that model.                             *)
EXTENDS Integers, Sequences

CONSTANTS
    Requests,   (* the count of requests *)
    PiecesMax,  (* the pieces of data that one COPY has at most *)
    StopsMax    (* the requests that the program stops *)

VARIABLES
    (* The client. *)
    submitted,  (* the count of requests that it has sent *)
    loads,      (* those of them that are a COPY from the client *)
    phase,      (* what it waits for: "idle", "asked", "giving" or "ending" *)
    given,      (* the pieces of data that it has sent *)
    synced,     (* whether the Sync of the request is out *)
    stopped,
    heard,      (* what the server said of the request: a result, or an error *)
    finished,   (* the requests whose data the program ended *)
    claim,      (* what the client says of each request *)
    wrong,      (* whether an answer came that belongs to another request *)
    (* The messages, and the cancel. *)
    to_server,
    to_client,
    signal,     (* whether a cancel is on its way *)
    (* The server. *)
    state,      (* "reading", "locked" or "copying" *)
    running,    (* the request that it runs, and its kind *)
    skips,      (* whether it drops each message up to a Sync *)
    held,       (* the answers that it has written and not sent *)
    work,       (* the requests whose changes wait for the commit *)
    committed,
    stops

client == <<submitted, loads, phase, given, synced, stopped, heard, finished, claim, wrong>>
server == <<state, running, skips, held, work, committed>>
vars == <<client, to_server, to_client, signal, server, stops>>

Kinds == {"from_client", "to_client", "neither"}
Nothing == [request |-> 0, kind |-> "none"]
Silence == [result |-> FALSE, error |-> FALSE]

Init ==
    /\ submitted = 0 /\ loads = {} /\ phase = "idle" /\ given = 0 /\ synced = FALSE /\ stopped = FALSE
    /\ heard = Silence
    /\ finished = {} /\ claim = [r \in 1..Requests |-> "none"] /\ wrong = FALSE
    /\ to_server = <<>> /\ to_client = <<>> /\ signal = FALSE
    /\ state = "reading" /\ running = Nothing /\ skips = FALSE /\ held = <<>> /\ work = {} /\ committed = {}
    /\ stops = 0

-----------------------------------------------------------------------------
(* The rules of the client. Each configuration of mutants/ replaces one of them. *)

(* What goes out behind the Execute. A Flush makes the server send its answers, and ends nothing. *)
BehindExecute == <<"flush">>

(* The Sync goes out at the end of the data, and when the server has said that it takes none. *)
EndOfData == <<"done", "sync">>
Refusal == <<"fail", "sync">>
SyncAt(type) == ~synced /\ type \in {"data", "result", "error"}

(* A stop sends a cancel, and refuses the data. *)
SignalOfStop == TRUE
RefusalOfStop == Refusal

Send(types) == to_server' = to_server \o [i \in 1..Len(types) |-> [type |-> types[i], request |-> submitted]]
HasSync(types) == \E i \in 1..Len(types) : types[i] = "sync"

-----------------------------------------------------------------------------
(* The client. *)

Submit(kind) ==
    /\ phase = "idle" /\ ~signal /\ submitted < Requests
    /\ submitted' = submitted + 1
    /\ loads' = IF kind = "from_client" THEN loads \cup {submitted'} ELSE loads
    /\ to_server' = Append(to_server, [type |-> kind, request |-> submitted'])
                    \o [i \in 1..Len(BehindExecute) |-> [type |-> BehindExecute[i], request |-> submitted']]
    /\ phase' = "asked" /\ given' = 0 /\ synced' = FALSE /\ stopped' = FALSE /\ heard' = Silence
    /\ UNCHANGED <<finished, claim, wrong, to_client, signal, server, stops>>

Give ==
    /\ phase = "giving" /\ given < PiecesMax
    /\ given' = given + 1
    /\ Send(<<"data">>)
    /\ UNCHANGED <<submitted, loads, phase, synced, stopped, heard, finished, claim, wrong, to_client, signal, server, stops>>

Finish ==
    /\ phase = "giving"
    /\ finished' = finished \cup {submitted}
    /\ phase' = "ending" /\ synced' = TRUE
    /\ Send(EndOfData)
    /\ UNCHANGED <<submitted, loads, given, stopped, heard, claim, wrong, to_client, signal, server, stops>>

(* The program stops the request. The other model holds a cancel that comes before the server runs it. *)
Stop ==
    /\ stops < StopsMax
    /\ phase /= "idle" /\ ~stopped
    /\ running.request = submitted
    /\ stops' = stops + 1
    /\ stopped' = TRUE
    /\ signal' = SignalOfStop
    /\ IF phase = "giving"
         THEN phase' = "ending" /\ synced' = HasSync(RefusalOfStop) /\ Send(RefusalOfStop)
         ELSE UNCHANGED <<phase, synced, to_server>>
    /\ UNCHANGED <<submitted, loads, given, heard, finished, claim, wrong, to_client, server>>

Receive ==
    /\ to_client /= <<>>
    /\ to_client' = Tail(to_client)
    /\ LET message == Head(to_client)
           type == message.type
       IN /\ wrong' = (wrong \/ phase = "idle" \/ message.request /= submitted)
          /\ heard' = [result |-> heard.result \/ type = "result", error |-> heard.error \/ type = "error"]
          /\ CASE type = "ask" ->
                    IF stopped THEN phase' = "ending" /\ synced' = HasSync(RefusalOfStop) /\ Send(RefusalOfStop) /\ UNCHANGED claim
                    ELSE phase' = "giving" /\ UNCHANGED <<synced, to_server, claim>>
               [] type = "ready" ->
                    /\ phase' = "idle"
                    /\ claim' = IF phase = "idle" THEN claim
                                ELSE [claim EXCEPT ![submitted] = IF heard.error THEN "not_committed" ELSE "committed"]
                    /\ UNCHANGED <<synced, to_server>>
               [] OTHER ->
                    /\ phase' = IF phase = "idle" THEN phase ELSE "ending"
                    /\ IF phase /= "idle" /\ SyncAt(type) THEN synced' = TRUE /\ Send(<<"sync">>) ELSE UNCHANGED <<synced, to_server>>
                    /\ UNCHANGED claim
    /\ UNCHANGED <<submitted, loads, given, stopped, finished, signal, server, stops>>

-----------------------------------------------------------------------------
(* The server. `Answer` writes answers, and `Flushed` also sends all that it has written. *)

Of(type) == [type |-> type, request |-> running.request]
Answer(answers) == held' = held \o answers /\ UNCHANGED to_client
Flushed(answers) == to_client' = to_client \o held \o answers /\ held' = <<>>

(* The transaction ends without a commit, and the server drops each message up to the Sync. *)
Fail(answers) ==
    /\ Flushed(answers)
    /\ state' = "reading" /\ running' = Nothing /\ skips' = TRUE /\ work' = {}
    /\ UNCHANGED committed

(* The statement has a result. The Sync commits it. *)
Complete(answers) ==
    /\ Answer(answers)
    /\ state' = "reading" /\ running' = Nothing /\ work' = work \cup {running.request}
    /\ UNCHANGED <<skips, committed>>

(* The statement starts, and it can meet a lock that nobody lets go of. *)
Start(message) ==
    /\ running' = [request |-> message.request, kind |-> message.type]
    /\ state' = "locked"
    /\ UNCHANGED <<skips, held, to_client, work, committed>>

(* The lock is free. A COPY from the client asks for its data, and then a trigger can fail. *)
Unlock ==
    /\ state = "locked"
    /\ \/ Fail(<<Of("error")>>)
       \/ /\ running.kind = "from_client"
          /\ \/ Fail(<<Of("ask"), Of("error")>>)
             \/ /\ Flushed(<<Of("ask")>>)
                /\ state' = "copying"
                /\ UNCHANGED <<running, skips, work, committed>>
       \/ running.kind = "to_client" /\ Complete(<<Of("data"), Of("result")>>)
       \/ running.kind = "neither" /\ Complete(<<Of("result")>>)
    /\ UNCHANGED <<client, to_server, signal, stops>>

Sync(message) ==
    /\ skips' = FALSE /\ work' = {}
    /\ LET ready == [type |-> "ready", request |-> message.request]
           error == [type |-> "error", request |-> message.request]
       IN \/ Flushed(<<ready>>) /\ committed' = committed \cup work
          \/ work /= {} /\ Flushed(<<error, ready>>) /\ UNCHANGED committed
    /\ UNCHANGED <<state, running>>

(* The server reads a message while it runs nothing. It drops the data of a COPY that has failed. *)
Read(message) ==
    CASE message.type = "sync" -> Sync(message)
      [] message.type /= "sync" /\ skips -> UNCHANGED <<server, to_client>>
      [] message.type \in Kinds /\ ~skips -> Start(message)
      [] message.type = "flush" /\ ~skips -> Flushed(<<>>) /\ UNCHANGED <<state, running, skips, work, committed>>
      [] OTHER -> UNCHANGED <<server, to_client>>

(* The server reads a message while it waits for data. It sees a cancel only now. *)
Copy(message) ==
    CASE message.type \in {"sync", "flush"} -> UNCHANGED <<server, to_client, signal>>
      [] message.type = "data" ->
           \/ signal /\ Fail(<<Of("error")>>) /\ signal' = FALSE
           \/ ~signal /\ (Fail(<<Of("error")>>) \/ UNCHANGED <<server, to_client>>) /\ UNCHANGED signal
      [] message.type = "done" -> (Complete(<<Of("result")>>) \/ Fail(<<Of("error")>>)) /\ UNCHANGED signal
      [] OTHER -> Fail(<<Of("error")>>) /\ UNCHANGED signal

Take ==
    /\ state /= "locked" /\ to_server /= <<>>
    /\ to_server' = Tail(to_server)
    /\ IF state = "copying" THEN Copy(Head(to_server)) ELSE Read(Head(to_server)) /\ UNCHANGED signal
    /\ UNCHANGED <<client, stops>>

(* The cancel arrives. It ends the wait for a lock, and a process that runs nothing ignores it. *)
Signal ==
    /\ signal /\ state /= "copying"
    /\ signal' = FALSE
    /\ IF state = "locked" THEN Fail(<<Of("error")>>) ELSE UNCHANGED <<server, to_client>>
    /\ UNCHANGED <<client, to_server, stops>>

-----------------------------------------------------------------------------
Program == (\E kind \in Kinds : Submit(kind)) \/ Give \/ Finish
Next == Program \/ Stop \/ Receive \/ Take \/ Unlock \/ Signal

(* The program can wait forever before it gives or ends its data, and a lock can stay. A stop must end both. *)
Spec == Init /\ [][Next]_vars /\ WF_vars(Receive) /\ WF_vars(Take) /\ WF_vars(Signal)

-----------------------------------------------------------------------------
(* What must hold. *)

TypeOK ==
    /\ phase \in {"idle", "asked", "giving", "ending"}
    /\ state \in {"reading", "locked", "copying"}
    /\ claim \in [1..Requests -> {"none", "committed", "not_committed"}]

(* Each answer that the client gets is one to the request that it waits for. *)
EachAnswerHasItsRequest == ~wrong

(* The rows of a COPY are in the table only when the program ended its data. *)
NoPartOfTheData == committed \cap loads \subseteq finished

(* What the client says is true. *)
ClaimsAreTrue == \A r \in 1..Requests : (claim[r] = "committed" => r \in committed) /\ (claim[r] = "not_committed" => r \notin committed)

(* A request that the program stopped ends, also when the server waits for data or for a lock. *)
EachStopEnds == stopped ~> phase = "idle"

(* The server never keeps an answer that the client waits for. *)
EachAnswerGoesOut == held /= <<>> ~> held = <<>>

(* What must be able to happen. Each of these is false in some state, or the model shows nothing. *)
NeverFailsBeforeData == ~(skips /\ phase = "giving" /\ given = 0)
NeverCommitsALoad == committed \cap loads = {}
NeverStopsInTheMiddle == ~(stopped /\ phase = "idle" /\ given > 0 /\ claim[submitted] = "not_committed")
NeverCommitsAStoppedRequest == ~(stopped /\ phase = "idle" /\ claim[submitted] = "committed")
=============================================================================
