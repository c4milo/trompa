------------------------------ MODULE Listen ------------------------------
(* Why a program that listens to a channel misses no change (docs/design.md §4, "LISTEN and NOTIFY").            *)
(* Writers change a table, and each one notifies in the same transaction. The program reads the table at each    *)
(* event of its channel. A session can end at any time, and then its messages are gone.                          *)
(*                                                                                                              *)
(* The server is as PostgreSQL's src/backend/commands/async.c has it. A NOTIFY goes into one queue just before   *)
(* its transaction commits. A session that starts to listen starts at the first NOTIFY of the queue that has not *)
(* committed. So it hears each transaction that a read after the LISTEN can not see.                             *)
EXTENDS Integers, Sequences

CONSTANTS
    Changes,   (* the count of the changes *)
    LossesMax, (* the sessions that end *)
    StopsMax   (* the times that the program stops the channel. It then listens again. *)

VARIABLES
    (* The writers and the queue of the server. *)
    queue,
    committed,
    (* The session of the client, on the server. *)
    alive,
    hears,
    position,   (* the entries of the queue that it has gone past *)
    owed,       (* the command that it has run and not answered *)
    (* The messages of the session. *)
    to_server,
    to_client,
    (* The client. *)
    linked,     (* whether it believes that its session is there *)
    request,    (* "asks", "listens", "stops", or "ended" *)
    running,    (* the command that has no answer yet *)
    event,      (* the event that waits for the program *)
    (* The program. *)
    known,      (* the changes that it has read *)
    losses,
    stops

writers == <<queue, committed>>
session == <<alive, hears, position, owed>>
client == <<linked, request, running, event>>
vars == <<writers, session, to_server, to_client, client, known, losses, stops>>

Init ==
    /\ queue = <<>> /\ committed = {}
    /\ alive = FALSE /\ hears = FALSE /\ position = 0 /\ owed = "none"
    /\ to_server = <<>> /\ to_client = <<>>
    /\ linked = FALSE /\ request = "asks" /\ running = "none" /\ event = "none"
    /\ known = {} /\ losses = 0 /\ stops = 0

-----------------------------------------------------------------------------
(* The rules of the client. Each configuration of mutants/ replaces one of them. *)

(* The program hears `listening` when the answer to the LISTEN is there. *)
TellsAtSend == FALSE
TellsAtAnswer == TRUE

(* What a request becomes when its session is gone: the next session gets a LISTEN for it. *)
AfterLoss(state) == IF state = "listens" THEN "asks" ELSE IF state = "stops" THEN "ended" ELSE state

(* The client asks a session that says nothing whether it is there. *)
Probes == TRUE

(* A notification goes to the program, or it is dropped. A LISTEN whose answer is not there yet has no reader. *)
Hears(state) == state = "listens"

(* The program reads its table at each event. *)
ReadsAt(kind) == TRUE

-----------------------------------------------------------------------------
(* The writers. *)

Entries == {queue[i] : i \in 1..Len(queue)}

Queue(change) ==
    /\ change \notin Entries
    /\ queue' = Append(queue, change)
    /\ UNCHANGED <<committed, session, to_server, to_client, client, known, losses, stops>>

Commit(change) ==
    /\ change \in Entries \ committed
    /\ committed' = committed \cup {change}
    /\ UNCHANGED <<queue, session, to_server, to_client, client, known, losses, stops>>

-----------------------------------------------------------------------------
(* The server. *)

(* The entries before the first one that has not committed. *)
Settled == CHOOSE n \in 0..Len(queue) :
    /\ \A i \in 1..n : queue[i] \in committed
    /\ n = Len(queue) \/ queue[n + 1] \notin committed

Take ==
    /\ alive /\ to_server /= <<>> /\ owed = "none"
    /\ to_server' = Tail(to_server)
    /\ owed' = Head(to_server)
    /\ CASE Head(to_server) = "listen" -> hears' = TRUE /\ position' = IF hears THEN position ELSE Settled
         [] Head(to_server) = "unlisten" -> hears' = FALSE /\ UNCHANGED position
    /\ UNCHANGED <<writers, alive, to_client, client, known, losses, stops>>

(* The answer is what the client waits for, which is ReadyForQuery. A notification can come before it. *)
Answer ==
    /\ owed /= "none"
    /\ owed' = "none"
    /\ to_client' = Append(to_client, owed)
    /\ UNCHANGED <<writers, alive, hears, position, to_server, client, known, losses, stops>>

(* It sends each notification once its transaction has committed, in the order of the queue. *)
Tell ==
    /\ alive /\ hears /\ position < Settled
    /\ position' = position + 1
    /\ to_client' = Append(to_client, "notice")
    /\ UNCHANGED <<writers, alive, hears, owed, to_server, client, known, losses, stops>>

(* The session ends, and nobody says so to the client. *)
Lose ==
    /\ alive /\ losses < LossesMax
    /\ losses' = losses + 1
    /\ alive' = FALSE /\ hears' = FALSE /\ owed' = "none" /\ to_server' = <<>> /\ to_client' = <<>>
    /\ UNCHANGED <<writers, position, client, known, stops>>

-----------------------------------------------------------------------------
(* The client. *)

Connect ==
    /\ ~linked
    /\ linked' = TRUE /\ alive' = TRUE /\ hears' = FALSE /\ position' = 0 /\ owed' = "none"
    /\ to_server' = <<>> /\ to_client' = <<>>
    /\ UNCHANGED <<writers, request, running, event, known, losses, stops>>

(* A probe has no answer. It goes out only when no command runs, and a command that has no answer says the same. *)
SeeLoss ==
    /\ linked /\ ~alive /\ Probes
    /\ linked' = FALSE /\ running' = "none"
    /\ request' = AfterLoss(request)
    /\ event' = IF request = "stops" THEN "none" ELSE event
    /\ UNCHANGED <<writers, session, to_server, to_client, known, losses, stops>>

(* One command runs at a time. *)
Send ==
    /\ linked /\ running = "none" /\ request \in {"asks", "stops"}
    /\ running' = IF request = "asks" THEN "listen" ELSE "unlisten"
    /\ to_server' = IF alive THEN Append(to_server, running') ELSE to_server
    /\ event' = IF running' = "listen" /\ TellsAtSend THEN "listening" ELSE event
    /\ UNCHANGED <<writers, session, to_client, linked, request, known, losses, stops>>

(* The client reads nothing while an event waits for the program. *)
Receive ==
    /\ linked /\ to_client /= <<>> /\ event = "none"
    /\ to_client' = Tail(to_client)
    /\ LET message == Head(to_client)
       IN IF message = "notice"
            THEN /\ event' = IF Hears(request) THEN "notification" ELSE "none"
                 /\ UNCHANGED <<request, running>>
            ELSE /\ running' = "none"
                 /\ CASE message = "listen" /\ request = "asks" ->
                           request' = "listens" /\ event' = IF TellsAtAnswer THEN "listening" ELSE "none"
                      [] message = "unlisten" /\ request = "stops" -> request' = "ended" /\ UNCHANGED event
                      [] OTHER -> UNCHANGED <<request, event>>
    /\ UNCHANGED <<writers, session, to_server, linked, known, losses, stops>>

-----------------------------------------------------------------------------
(* The program. A read of the table sees each change that has committed. *)

Read ==
    /\ event /= "none"
    /\ event' = "none"
    /\ known' = IF ReadsAt(event) THEN committed ELSE known
    /\ UNCHANGED <<writers, session, to_server, to_client, linked, request, running, losses, stops>>

(* An event that the program has not taken is dropped. A request that no session has ends at once. *)
Stop ==
    /\ stops < StopsMax /\ request \in {"asks", "listens"}
    /\ stops' = stops + 1
    /\ request' = IF request = "asks" /\ running = "none" THEN "ended" ELSE "stops"
    /\ event' = "none"
    /\ UNCHANGED <<writers, session, to_server, to_client, linked, running, known, losses>>

(* It can listen to the channel again once the final event is made. *)
ListenAgain ==
    /\ request = "ended"
    /\ request' = "asks"
    /\ UNCHANGED <<writers, session, to_server, to_client, linked, running, event, known, losses, stops>>

-----------------------------------------------------------------------------
Next ==
    \/ \E change \in 1..Changes : Queue(change) \/ Commit(change)
    \/ Take \/ Answer \/ Tell \/ Lose
    \/ Connect \/ SeeLoss \/ Send \/ Receive
    \/ Read \/ Stop \/ ListenAgain

(* A writer can stop before its commit, but one that has queued its NOTIFY goes on. *)
Fairness ==
    /\ \A change \in 1..Changes : WF_vars(Commit(change))
    /\ WF_vars(Take) /\ WF_vars(Answer) /\ WF_vars(Tell)
    /\ WF_vars(Connect) /\ WF_vars(SeeLoss) /\ WF_vars(Send) /\ WF_vars(Receive)
    /\ WF_vars(Read) /\ WF_vars(ListenAgain)

Spec == Init /\ [][Next]_vars /\ Fairness

-----------------------------------------------------------------------------
(* What must hold. *)

TypeOK ==
    /\ committed \subseteq Entries /\ known \subseteq committed
    /\ request \in {"asks", "listens", "stops", "ended"}
    /\ {running, owed} \subseteq {"none", "listen", "unlisten"}
    /\ event \in {"none", "listening", "notification"}
    /\ position \in 0..Changes

(* Nothing is on its way to the program. Then it knows each change. *)
IsQuiet == request = "listens" /\ event = "none" /\ linked /\ alive /\ to_client = <<>> /\ position = Len(queue)
NoChangeIsMissed == IsQuiet => known = Entries

(* The program knows each change in the end, also when sessions end. *)
EachChangeIsKnown == \A change \in 1..Changes : change \in committed ~> change \in known

EachStopEnds == request = "stops" ~> request /= "stops"

(* What must be able to happen. Each of these is false in some state, or the model shows nothing. *)

(* A change commits while no session listens, and `listening` tells of it. *)
NeverMissesANotification == ~(losses > 0 /\ event = "listening" /\ known /= committed)

(* A notification comes before the program hears `listening`. *)
NeverDropsANotification == ~(to_client /= <<>> /\ Head(to_client) = "notice" /\ request = "asks")

(* A session starts to listen while a transaction has queued its NOTIFY and has not committed. *)
NeverStartsBeforeACommit == ~(hears /\ request = "asks" /\ position < Len(queue) /\ queue[position + 1] \notin committed)

NeverListensAgain == ~(stops > 0 /\ request = "listens" /\ event = "notification")
=============================================================================
