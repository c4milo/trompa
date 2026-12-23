-------------------------- MODULE CopyDataMutants --------------------------
(* Each rule of the client, broken. A configuration of mutants/ puts one of these in the place of the rule, and TLC *)
(* must then find a violation.                                                                                    *)
EXTENDS CopyData

(* The Sync goes out at once, as behind any other statement. The end of the data has one too. *)
SyncBehindExecute == <<"sync">>

(* The connection does not see that the Sync is out. *)
SyncAtEachError(type) == type = "error" \/ (~synced /\ type \in {"data", "result"})

(* The connection waits for the answer to a Sync that it did not send. *)
NoSyncAtError(type) == ~synced /\ type \in {"data", "result"}

NothingBehindExecute == <<>>

(* The server does not see a refusal while it waits for a lock. *)
NoSignal == FALSE

(* The server does not see a cancel while it waits for data. *)
NoRefusal == <<>>

EndInPlaceOfRefusal == EndOfData
=============================================================================
