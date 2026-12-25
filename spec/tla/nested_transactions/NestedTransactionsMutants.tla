--------------------- MODULE NestedTransactionsMutants ---------------------
(* Each rule of the pool, broken. A configuration of mutants/ puts one of these in the place of the rule, and TLC   *)
(* must then find a violation.                                                                                      *)
EXTENDS NestedTransactions

(* The statements of two transactions go out together, so the second one has no savepoint. *)
TwoGoTogether(first, next) == TRUE

(* COMMIT goes out behind the statements of an inner transaction, and one of them can still fail. *)
EndFollowsAll == TRUE

(* The next statements go out while a cancel is on its way. *)
SendAlways == TRUE

(* RELEASE goes out for a transaction that lost a statement. *)
GoesBackOnlyByWish(t) == wish[t] = "rollback"

(* A SAVEPOINT that failed counts as an error of the transaction that it would start. *)
EndedByAnyCommand(command) == IF command.type = "begin" THEN 0 ELSE flight.in

(* The end of a transaction that lost a statement never goes out, and the server still refuses all statements. *)
LostWithItsEnd(t, items) == {item \in items : t \in Path(InOf(item))}

(* The pool goes back to a savepoint that the server never heard of. *)
EndIsNeverLost(t) == FALSE
=============================================================================
