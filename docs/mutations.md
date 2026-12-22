# Mutations

Each row breaks one check on purpose. The last column names a test or a proof that then fails. A check
that no row breaks has no evidence that a test covers it.

To run a row again, make its change, and run `zig build test-<module>`.

## core

Run on 2026-12-22, with `zig build test-core`. Each one was caught.

| Id | File | Change | What fails |
| --- | --- | --- | --- |
| C1 | `reader.zig` | `take` lets a field end one byte past the input | "a read past the end fails and takes nothing" |
| C2 | `reader.zig` | `int` reads the least significant byte first | "a reader takes each field in order and ends at the last byte" |
| C3 | `reader.zig` | `string` does not take the zero byte | "a string can be empty, and its end is the first zero byte" |
| C4 | `reader.zig` | `finish` lets bytes remain | "a reader takes each field in order and ends at the last byte" |
| C5 | `writer.zig` | `reserve` gives one byte past the buffer | "a write with no room fails and writes nothing" |
| C6 | `writer.zig` | `string` writes a text that holds a zero byte | "a text with a zero byte is refused" |
| C7 | `writer.zig` | `string` writes no zero byte at the end | "a writer writes each field in order" |
| C8 | `sql_state.zig` | `from_text` takes any character | "a text that is no code is refused" |
| C9 | `sql_state.zig` | `from_text` takes a text of six characters | "a text that is no code is refused" |
| C10 | `writer.zig` | `int` writes the least significant byte first | "a writer writes each field in order" |

## wire

Run on 2026-12-22, with `zig build test-wire`. Each one was caught.

| Id | File | Change | What fails |
| --- | --- | --- | --- |
| W1 | `frame.zig` | `next` takes a length under 4 | "an unknown tag and a length that is too short break the protocol" |
| W2 | `frame.zig` | `next` gives a frame one byte before its end | "a frame is found when its last byte arrives, and not before" |
| W3 | `frame.zig` | a body at the limit is too long | "a body over the limit is reported as soon as its length is known" |
| W4 | `authentication.zig` | bytes can follow the list of mechanisms | "a list of mechanisms ends with an empty name and holds no byte after it" |
| W5 | `authentication.zig` | the list can hold one mechanism more | "a list of mechanisms has a bound" |
| W6 | `authentication.zig` | bytes can follow "AuthenticationOk" | "a method that is not SASL keeps its number, whatever its body" |
| W7 | `session.zig` | bytes can follow the options of a negotiation | "a negotiation holds each option that it counts" |
| W8 | `session.zig` | a cancel key has no least length | "a cancel key has 4 to 256 bytes" |
| W9 | `session.zig` | a cancel key has no greatest length | "a cancel key has 4 to 256 bytes" |
| W10 | `session.zig` | bytes can follow a setting | "a message with a byte after its fields is malformed" |
| W11 | `session.zig` | bytes can follow a notification | "a message with a byte after its fields is malformed" |
| W12 | `session.zig` | bytes can follow a transaction status | "a message with a byte after its fields is malformed" |
| W13 | `row.zig` | the length -2 is taken | "a row whose values are not exactly its bytes is malformed" |
| W14 | `row.zig` | bytes can follow the values of a row | "a row whose values are not exactly its bytes is malformed" |
| W15 | `row.zig` | NULL reads as an empty value | "a row gives each value in order, with NULL apart from an empty value" |
| W16 | `description.zig` | bytes can follow the parameter types | "a description of parameters gives each type by its index" |
| W17 | `description.zig` | bytes can follow the columns | "a description that is not exactly its columns is malformed" |
| W18 | `description.zig` | an unknown format reads as text | "a description that is not exactly its columns is malformed" |
| W19 | `report.zig` | the translated severity comes first | "a report gives the severity that no language changes" |
| W20 | `report.zig` | an unknown severity is a failure | "a report with no such severity uses the other one, and an unknown word is the worst" |
| W21 | `report.zig` | bytes can follow the fields | "a report without its end or one of its three fields is malformed" |
| W22 | `report.zig` | a report can hold one field more | "a report has a bound on its fields" |
| W23 | `report.zig` | the constraint goes to the data type | "each field goes to its own name, and an unknown field is dropped" |
| W24 | `command_tag.zig` | a space ends the count | "a tag ends with its count of rows, or has none" |
| W25 | `command_tag.zig` | a letter does not end the count | "a tag ends with its count of rows, or has none" |
| W26 | `command_tag.zig` | the last digit wraps | "the largest count is a number, and one more is malformed" |
| W27 | `command_tag.zig` | bytes can follow the tag | "a tag is one string and no more" |
| W28 | `copy.zig` | bytes can follow the formats of a copy | "the start of a copy holds a format for each column" |
| W29 | `message.zig` | a message with no fields can have a body | "a message with no fields has no body" |
| W30 | `client.zig` | a length counts the tag | "the messages of a login" |
| W31 | `client.zig` | `discard` leaves the bytes | "the messages before the session have no tag" |
| W32 | `client.zig` | `begin` leaves a tag with no length | "the messages of a login" |
| W33 | `bind.zig` | NULL is written as an empty value | "a bind holds each parameter, with NULL apart from an empty value" |
| W34 | `bind.zig` | the format of the results is missing | "a bind holds each parameter, with NULL apart from an empty value" |

## The proofs

Run on 2026-12-22, with `zig build verify -- <proof>`. Each one was caught.

| Id | File | Change | The proof that fails |
| --- | --- | --- | --- |
| P1 | `core/reader.zig` | `take` lets a field end one byte past the input | `proof_take_gives_the_next_bytes_or_takes_nothing` |
| P2 | `wire/frame.zig` | `next` gives a frame one byte before its end | `proof_a_frame_lies_in_its_input_and_its_limit` |
| P3 | `wire/command_tag.zig` | the count of rows multiplies with no check | `proof_the_count_of_a_tag_never_overflows` |
| P4 | `wire/row.zig` | a negative length is taken | `proof_a_row_of_any_count_is_read_in_its_body` |
| P5 | `wire/report.zig` | the loop over the fields does not count | `proof_an_error_is_read_in_its_body` |
| P6 | `wire/frame.zig` | `next` takes a length under 4 | `proof_a_cut_changes_no_frame` |

Run them in the tree itself. In a copy of the tree with its `.zig-cache`, Zig can find the first tree's
files, and the proof then passes.
