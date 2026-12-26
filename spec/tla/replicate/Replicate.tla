---------------------------- MODULE Replicate ----------------------------
(* Why logical replication loses no change, and why a quiet table does not fill the server's disk               *)
(* (docs/design.md §4, "Logical replication"). A server sends each transaction that committed. The program       *)
(* stores it, together with its position in the server's log, and then confirms the position. A session can end  *)
(* at any time, and so can the program.                                                                         *)
(*                                                                                                              *)
(* The server is as PostgreSQL's src/backend/replication/walsender.c and logical/logical.c have it. It starts   *)
(* behind the position that the slot or the client has confirmed, whichever is later. It keeps its log from the *)
(* position that the slot has confirmed.                                                                        *)
EXTENDS Integers, Sequences

CONSTANTS
    Transactions, (* the count of the transactions that change a table of the program *)
    Others,       (* the count of the entries of the log that say nothing to the program *)
    LossesMax,    (* the sessions that end *)
    RestartsMax,  (* the times that the program ends and starts again *)
    LogMax,       (* the entries that the server keeps for a slot, before it drops the slot *)
    FailoversMax  (* the times that a standby becomes the primary *)

VARIABLES
    (* The server. *)
    log,        (* the commits in their order: the number of a transaction, or 0 for another entry *)
    slot,       (* the position that the slot has confirmed, or -1 once the server has dropped it *)
    is_new,     (* a person has made the slot again since the program began *)
    shared,     (* how much of the log of the client's last session is in this one. `Whole`: all of it *)
    gone,       (* the transactions that a failover lost *)
    (* The session, on the server. *)
    alive,
    sent,       (* the entries that it has gone past *)
    begun,      (* whether it has sent the start of the next entry, and not its commit *)
    to_server,
    to_client,
    (* The client. *)
    linked,     (* whether it believes that its session is there *)
    is_first,   (* it has had no session yet *)
    has_failed, (* the replication has ended with an error *)
    confirmed,  (* the last position that the program has confirmed *)
    given,      (* the last commit that came from the server *)
    seen,       (* the last position that the server reported, with nothing to tell *)
    reported,   (* the last position that the slot can have from this client, or from the program before it *)
    event,      (* the event that waits for the program *)
    (* The program. *)
    open,       (* the transaction that it has begun, or 0 *)
    taken,      (* the commits that it has and has not stored *)
    stored,     (* the transactions that it has stored *)
    position,   (* the position that it has stored with them *)
    losses,
    restarts

server == <<log, slot, is_new, shared, gone>>
session == <<alive, sent, begun>>
client == <<linked, is_first, has_failed, confirmed, given, seen, reported, event>>
program == <<open, taken, stored, position>>
vars == <<server, session, to_server, to_client, client, program, losses, restarts>>

Later(a, b) == IF a > b THEN a ELSE b
Earlier(a, b) == IF a < b THEN a ELSE b
Whole == Transactions + Others + 1
Nothing == [kind |-> "none", change |-> 0, position |-> 0]
Event(kind, change, at) == [kind |-> kind, change |-> change, position |-> at]

Init ==
    /\ log = <<>> /\ slot = 0 /\ is_new = FALSE /\ shared = Whole /\ gone = {}
    /\ alive = FALSE /\ sent = 0 /\ begun = FALSE /\ to_server = <<>> /\ to_client = <<>>
    /\ linked = FALSE /\ is_first = TRUE /\ has_failed = FALSE /\ confirmed = 0 /\ given = 0 /\ seen = 0 /\ reported = 0 /\ event = Nothing
    /\ open = 0 /\ taken = <<>> /\ stored = {} /\ position = 0
    /\ losses = 0 /\ restarts = 0

(* A failover lost a commit that came. The client says so at its next session. *)
IsApart == given > shared

-----------------------------------------------------------------------------
(* The rules of the client. Each configuration of mutants/ replaces one of them. *)

(* The position that the client tells the server. A position that the server said with nothing to tell counts    *)
(* once the program has confirmed each commit that came.                                                        *)
FlushPosition == IF given <= confirmed THEN Later(confirmed, seen) ELSE confirmed

(* After a failover, what the old primary said with nothing to tell counts up to the place where the logs part. *)
SeenHere == Earlier(seen, shared)

(* Where the client asks the next session to start. *)
StartsAt == IF given <= confirmed THEN Later(confirmed, SeenHere) ELSE confirmed

(* The slot is there, and since the last session nobody else has confirmed a position that this client has not.  *)
(* The first session of a program can not know: the last run may have told the server more than the program has. *)
(* So the client compares the slot with what it reported, and not with what it would say now: a commit can have come *)
(* since then.                                                                                                  *)
IsTheSameSlot == slot >= 0 /\ (is_first \/ slot <= reported)

(* The program that ran before can have told the server more than this one knows. *)
ReportedBefore == IF is_first THEN Later(reported, slot) ELSE reported

(* The log of the server has each commit that came. The client asks a new primary where its log took another way. *)
HasWhatCame == given <= Len(log) /\ (is_first \/ given <= shared)

CanStart == IsTheSameSlot /\ HasWhatCame

(* The program hears of each new session, before the changes of it. *)
TellsOfTheSession == TRUE

(* The client asks a session that says nothing whether it is there. *)
Probes == TRUE

-----------------------------------------------------------------------------
(* The rules of the program. *)

(* It confirms a commit once it has stored it. *)
CanConfirm(at) == at <= position

-----------------------------------------------------------------------------
(* The server. *)

UpTo(at) == {log[i] : i \in 1..at} \ {0}
Entries == UpTo(Len(log))
CountOfOthers == Len(SelectSeq(log, LAMBDA entry : entry = 0))

Commit(change) ==
    /\ change \notin Entries \cup gone
    /\ log' = Append(log, change)
    /\ UNCHANGED <<slot, is_new, shared, gone, session, to_server, to_client, client, program, losses, restarts>>

Write ==
    /\ CountOfOthers < Others
    /\ log' = Append(log, 0)
    /\ UNCHANGED <<slot, is_new, shared, gone, session, to_server, to_client, client, program, losses, restarts>>

Say(message) == Len(to_client) < 3 /\ to_client' = Append(to_client, message)

SendBegin ==
    /\ alive /\ sent < Len(log) /\ log[sent + 1] /= 0 /\ ~begun
    /\ begun' = TRUE
    /\ Say(Event("begin", log[sent + 1], 0))
    /\ UNCHANGED <<server, alive, sent, to_server, client, program, losses, restarts>>

SendCommit ==
    /\ alive /\ begun
    /\ begun' = FALSE /\ sent' = sent + 1
    /\ Say(Event("commit", log[sent + 1], sent + 1))
    /\ UNCHANGED <<server, alive, to_server, client, program, losses, restarts>>

(* An entry that says nothing to the program. *)
Skip ==
    /\ alive /\ sent < Len(log) /\ log[sent + 1] = 0
    /\ sent' = sent + 1
    /\ UNCHANGED <<server, alive, begun, to_server, to_client, client, program, losses, restarts>>

(* It says how far it is, also between the start of a transaction and its commit. *)
SayPosition ==
    /\ alive
    /\ to_client /= <<>> => to_client[Len(to_client)] /= Event("position", 0, sent)
    /\ Say(Event("position", 0, sent))
    /\ UNCHANGED <<server, session, to_server, client, program, losses, restarts>>

TakeStatus ==
    /\ alive /\ to_server /= <<>>
    /\ to_server' = Tail(to_server)
    /\ slot' = IF slot < 0 THEN slot ELSE Later(slot, Head(to_server))
    /\ UNCHANGED <<log, is_new, shared, gone, session, to_client, client, program, losses, restarts>>

EndSession == alive' = FALSE /\ begun' = FALSE /\ sent' = 0 /\ to_server' = <<>> /\ to_client' = <<>>

(* The session ends, and nobody says so to the client. *)
Lose ==
    /\ alive /\ losses < LossesMax
    /\ losses' = losses + 1
    /\ EndSession
    /\ UNCHANGED <<server, client, program, restarts>>

(* The slot holds back more than the server keeps. A slot that a session uses can go too. *)
DropSlot ==
    /\ slot >= 0 /\ Len(log) - slot > LogMax
    /\ slot' = -1
    /\ EndSession
    /\ UNCHANGED <<log, is_new, shared, gone, client, program, losses, restarts>>

(* A person makes a slot with the same name. It starts at the end of the log. A program that starts for the      *)
(* first time waits for that person.                                                                            *)
MakeSlot ==
    /\ slot = -1 /\ ~is_first
    /\ slot' = Len(log) /\ is_new' = TRUE
    /\ UNCHANGED <<log, shared, gone, session, to_server, to_client, client, program, losses, restarts>>

(* A standby becomes the primary. It can lack the last entries of the log, and its slot can be late. *)
FailOver ==
    \E at \in 0..Len(log), late \in 0..Len(log) :
        /\ slot >= 0 /\ late <= at /\ late <= slot
        /\ losses < FailoversMax
        /\ losses' = losses + 1
        /\ log' = SubSeq(log, 1, at) /\ slot' = late
        /\ shared' = Earlier(shared, at)
        /\ gone' = gone \cup (Entries \ UpTo(at))
        /\ EndSession
        /\ UNCHANGED <<is_new, client, program, restarts>>

-----------------------------------------------------------------------------
(* The client. *)

Connect ==
    /\ ~linked /\ ~alive /\ ~has_failed /\ event = Nothing
    /\ is_first' = FALSE
    /\ IF CanStart
         THEN /\ linked' = TRUE /\ alive' = TRUE /\ sent' = Later(slot, StartsAt) /\ begun' = FALSE
              /\ to_server' = <<>> /\ to_client' = <<>>
              /\ event' = IF TellsOfTheSession THEN Event("replicating", 0, 0) ELSE Nothing
              /\ seen' = SeenHere
              /\ reported' = ReportedBefore
              /\ UNCHANGED has_failed
         ELSE /\ has_failed' = TRUE
              /\ UNCHANGED <<linked, session, to_server, to_client, event, seen, reported>>
    /\ shared' = Whole
    /\ UNCHANGED <<log, slot, is_new, gone, confirmed, given, program, losses, restarts>>

(* An event that the program has not taken stays. *)
SeeLoss ==
    /\ linked /\ ~alive /\ Probes
    /\ linked' = FALSE
    /\ UNCHANGED <<server, session, to_server, to_client, is_first, has_failed, confirmed, given, seen, reported, event, program, losses, restarts>>

Receive ==
    /\ linked /\ to_client /= <<>> /\ event = Nothing
    /\ to_client' = Tail(to_client)
    /\ LET message == Head(to_client)
       IN IF message.kind = "position"
            THEN seen' = Later(seen, message.position) /\ UNCHANGED <<given, event>>
            ELSE /\ event' = message
                 /\ given' = Later(given, message.position)
                 /\ UNCHANGED seen
    /\ UNCHANGED <<server, session, to_server, linked, is_first, has_failed, confirmed, reported, program, losses, restarts>>

(* It does so every few seconds, and does not wait for the program. *)
SendStatus ==
    /\ linked /\ alive /\ to_server = <<>>
    /\ to_server' = <<FlushPosition>> /\ reported' = Later(reported, FlushPosition)
    /\ UNCHANGED <<server, session, to_client, linked, is_first, has_failed, confirmed, given, seen, event, program, losses, restarts>>

-----------------------------------------------------------------------------
(* The program. *)

(* When it hears of a new session, it can drop what it has not stored, because all of that comes again. *)
Take ==
    /\ event /= Nothing
    /\ event' = Nothing
    /\ open' = IF event.kind = "begin" THEN event.change ELSE 0
    /\ CASE event.kind = "commit" -> taken' = Append(taken, event)
         [] event.kind = "replicating" -> taken' \in {taken, <<>>}
         [] OTHER -> UNCHANGED taken
    /\ UNCHANGED <<server, session, to_server, to_client, linked, is_first, has_failed, confirmed, given, seen, reported, stored, position, losses, restarts>>

(* It stores a transaction and its position in one step, and it can do so late. *)
Store ==
    /\ taken /= <<>>
    /\ taken' = Tail(taken)
    /\ stored' = stored \cup {Head(taken).change} /\ position' = Head(taken).position
    /\ UNCHANGED <<server, session, to_server, to_client, client, open, losses, restarts>>

(* A position that is not later than the last one says nothing new. *)
Confirm ==
    \E at \in 1..given :
        /\ CanConfirm(at) /\ at > confirmed
        /\ ~(IsApart \/ has_failed) => log[at] /= 0
        /\ confirmed' = at
        /\ UNCHANGED <<server, session, to_server, to_client, linked, is_first, has_failed, given, seen, reported, event, program, losses, restarts>>

(* The program ends, and what the client knew is gone. It starts again after the position that it stored. A       *)
(* person who made the slot again has the program copy its tables first.                                        *)
Restart ==
    /\ restarts < RestartsMax
    /\ restarts' = restarts + 1
    /\ EndSession
    /\ LET copies == is_new /\ slot >= 0
       IN /\ stored' = IF copies THEN UpTo(slot) ELSE stored
          /\ position' = IF copies THEN slot ELSE position
    /\ is_new' = FALSE
    /\ linked' = FALSE /\ is_first' = TRUE /\ has_failed' = FALSE /\ event' = Nothing
    /\ confirmed' = position' /\ given' = position' /\ seen' = 0 /\ reported' = 0
    /\ open' = 0 /\ taken' = <<>>
    /\ UNCHANGED <<log, slot, shared, gone, losses>>

-----------------------------------------------------------------------------
Next ==
    \/ \E change \in 1..Transactions : Commit(change)
    \/ Write \/ SendBegin \/ SendCommit \/ Skip \/ SayPosition \/ TakeStatus \/ Lose \/ DropSlot \/ MakeSlot \/ FailOver
    \/ Connect \/ SeeLoss \/ Receive \/ SendStatus
    \/ Take \/ Store \/ Confirm \/ Restart

Fairness ==
    /\ WF_vars(SendBegin) /\ WF_vars(SendCommit) /\ WF_vars(Skip) /\ WF_vars(SayPosition) /\ WF_vars(TakeStatus)
    /\ WF_vars(Connect) /\ WF_vars(SeeLoss) /\ WF_vars(Receive) /\ WF_vars(SendStatus)
    /\ WF_vars(Take) /\ WF_vars(Store) /\ WF_vars(Confirm)

Spec == Init /\ [][Next]_vars /\ Fairness

-----------------------------------------------------------------------------
(* What must hold. *)

TypeOK ==
    /\ slot \in -1..Len(log) /\ sent \in 0..Len(log)
    /\ {confirmed, given, seen, reported, position} \subseteq 0..Whole - 1
    /\ stored \subseteq Entries \cup gone /\ open \in 0..Transactions

(* The program has each transaction up to the position that it stored, or it knows that it can not. *)
NoChangeIsMissed == IsApart \/ has_failed \/ UpTo(position) \subseteq stored

(* The server drops its log up to the position of the slot. *)
NothingIsDroppedTooEarly == ~is_new => UpTo(slot) \subseteq stored

(* The replication ends only when changes are missing, or when the client can not know that they are not. *)
FailsForAReason == has_failed => slot < 0 \/ is_new \/ gone /= {}

(* The program gets whole transactions, one at a time. *)
EachOneIsWhole ==
    /\ event.kind = "begin" => open = 0
    /\ event.kind = "commit" => open = event.change

(* The program has each change in the end, or it knows that it can not. *)
EachChangeIsStored == \A change \in 1..Transactions : change \in Entries ~> (change \in stored \/ slot < 0 \/ has_failed)

(* The slot holds back nothing in the end, also when no transaction comes for the program. *)
TheLogIsFree == [](Len(log) = Transactions + Others => <>(slot = Len(log) \/ slot < 0 \/ has_failed))

(* What must be able to happen. Each of these is false in some state, or the model shows nothing. *)

(* The program gets a change that it has stored. *)
NeverSendsAChangeAgain == ~(event.kind = "commit" /\ event.change \in stored)

(* The slot lets go of the log behind the last transaction of the program. *)
NeverFreesAQuietLog == ~(slot > position /\ ~is_new)

(* It also does so while a transaction is on its way. *)
NeverFreesInTheMiddle == ~(open /= 0 /\ slot > confirmed)

(* A session ends between the start of a transaction and its commit. *)
NeverEndsInTheMiddle == ~(open /= 0 /\ event.kind = "replicating")

(* The server drops the slot, a person makes it again, and the client sees that. *)
NeverSeesANewSlot == ~(has_failed /\ slot >= 0)

(* A new primary lacks a commit that came, and the client sees that. *)
NeverSeesALostCommit == ~(has_failed /\ gone /= {})

(* The replication goes on after a failover that lost a part of the log. *)
NeverGoesOnAfterAFailover == ~(linked /\ gone /= {} /\ event.kind = "commit")
=============================================================================
