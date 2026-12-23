--------------------------- MODULE ListenMutants ---------------------------
(* Each rule of the client, broken. A configuration of mutants/ puts one of these in the place of the rule, and TLC *)
(* must then find a violation.                                                                                    *)
EXTENDS Listen

Yes == TRUE
No == FALSE

(* The next session gets no LISTEN. *)
ForgetsTheChannel(state) == IF state = "stops" THEN "ended" ELSE state

(* The connection drops a notification that comes after `listening`. *)
HearsNothing(state) == FALSE

(* The program thinks that `listening` says nothing new. *)
ReadsAtNotification(kind) == kind = "notification"
=============================================================================
