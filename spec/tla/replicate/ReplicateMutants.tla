------------------------- MODULE ReplicateMutants -------------------------
(* Each rule of the client and of the program, broken. A configuration of mutants/ puts one of these in the place of *)
(* the rule, and TLC must then find a violation.                                                                     *)
EXTENDS Replicate

No == FALSE

TellsWhatCame == Later(given, seen)

TellsEachPosition == Later(confirmed, seen)

TellsCommitsAlone == confirmed

StartsAfterWhatCame == Later(given, seen)

TakesAnySlot == slot >= 0

LooksAtTheLengthAlone == given <= Len(log)

CountsWhatTheOldPrimarySaid == seen

(* A mistake of the program, and trompa can not see it. *)
ConfirmsAny(at) == TRUE

(* A commit can come after the client said how far it is, and then it would say less. *)
ComparesWithWhatItWouldSay == slot >= 0 /\ (is_first \/ slot <= FlushPosition)

ForgetsTheSlotOfTheStart == reported
=============================================================================
