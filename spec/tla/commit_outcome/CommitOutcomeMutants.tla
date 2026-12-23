------------------------ MODULE CommitOutcomeMutants ------------------------
(* Each rule of the client, broken. A configuration of mutants/ puts one of these in the place of the rule, and TLC *)
(* must then find a violation.                                                                                    *)
EXTENDS CommitOutcome

(* The connection takes the next request while a cancel can still act. *)
IsCancelNeverAwaited(s) == cancel[s] /= "failed"

(* A cancel whose connection failed counts as one that ended, and the session goes on. *)
IsFailedCancelOver(s) == cancel[s] \in {"none", "ended", "failed"}
IsSessionKept(s) == FALSE

(* The client does not see that its session ended. *)
IsEndUnseen == FALSE

(* Each statement goes out at once, also behind a BEGIN that can fail. *)
WaitsForNothing(item) == FALSE

(* The commit goes out as the program asked, whatever happened to the statements. *)
KindAsAsked(item) == item.kind

(* What went to the socket does not count. *)
IsNeverGiven(item) == FALSE
IsCommitNeverGiven == FALSE

(* The answer to COMMIT counts as a commit, also when it says ROLLBACK. *)
OutcomeWithoutTag(item) == IF item.kind = "commit" /\ ~seen.error THEN "committed" ELSE OutcomeOfAnswer(item)

(* The result of a statement counts as its commit. *)
OutcomeFromResult(item, heard) == IF item.kind = "single" /\ heard.result /\ ~heard.error THEN "committed" ELSE OutcomeOfEvidence(item, heard)

(* A request that the program stopped counts as one that did not commit. *)
OutcomeFromStop(item, heard) == IF stopped THEN "not_committed" ELSE OutcomeOfEvidence(item, heard)
=============================================================================
