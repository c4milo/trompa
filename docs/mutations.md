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
| C11 | `reader.zig` | `value` takes the length -2 | "a value that is cut or has a negative length fails and takes nothing" |
| C12 | `reader.zig` | `value` gives NULL as an empty value | "a value is its length and its bytes, and NULL is apart from an empty value" |
| C13 | `reader.zig` | a `value` that fails keeps its length | "a value that is cut or has a negative length fails and takes nothing" |
| C14 | `writer.zig` | a `value` with no room leaves its length | "a value has its length before it, and one with no room writes nothing" |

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
| W13 | `core/reader.zig` | the length -2 is taken | "a row whose values are not exactly its bytes is malformed" |
| W14 | `row.zig` | bytes can follow the values of a row | "a row whose values are not exactly its bytes is malformed" |
| W15 | `core/reader.zig` | NULL reads as an empty value | "a row gives each value in order, with NULL apart from an empty value" |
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

## value

Run on 2026-12-22, with `zig build test-value`, and V38, V39 and V48 with
`zig build test-refused-statements`. V23 was not caught at first, and its test was then added. Each one is
caught now.

| Id | File | Change | What fails |
| --- | --- | --- | --- |
| V1 | `scalar.zig` | each byte but 0 is true | "a value of the wrong size or the wrong bytes is malformed" |
| V2 | `scalar.zig` | bytes can follow a number | "a value of the wrong size or the wrong bytes is malformed" |
| V3 | `scalar.zig` | a text that is not UTF-8 is read | "a text and a jsonb are UTF-8 in both directions" |
| V4 | `scalar.zig` | bytes can follow a UUID | "a value of the wrong size or the wrong bytes is malformed" |
| V5 | `scalar.zig` | each version of a `jsonb` but 0 is read | "a value of the wrong size or the wrong bytes is malformed" |
| V6 | `scalar.zig` | a `jsonb` that is not UTF-8 is read | "a text and a jsonb are UTF-8 in both directions" |
| V7 | `scalar.zig` | a number is written with its least significant byte first | "each number has the bytes that PostgreSQL gives it" |
| V8 | `scalar.zig` | a text that is not UTF-8 is written | "a text and a jsonb are UTF-8 in both directions" |
| V9 | `scalar.zig` | a `jsonb` that is not UTF-8 is written | "a text and a jsonb are UTF-8 in both directions" |
| V10 | `scalar.zig` | a `jsonb` with no room leaves its length | "each value of bytes has the bytes that PostgreSQL gives it" |
| V11 | `scalar.zig` | the length of a `jsonb` does not count its version | "each value of bytes has the bytes that PostgreSQL gives it" |
| V12 | `timestamp.zig` | a moment is read as `infinity` | "a moment that only one of the two counts can hold is refused" |
| V13 | `timestamp.zig` | a moment is written as `-infinity` | "a moment that only one of the two counts can hold is refused" |
| V14 | `timestamp.zig` | `infinity` is read as a time | "a moment counts from 1970, and PostgreSQL's number counts from 2000" |
| V15 | `timestamp.zig` | `infinity` is written as a time | "a moment counts from 1970, and PostgreSQL's number counts from 2000" |
| V16 | `constants.zig` | PostgreSQL's count starts one day later | "a moment counts from 1970, and PostgreSQL's number counts from 2000" |
| V17 | `timestamp.zig` | `infinity` is finite | "the infinities are no times" |
| V18 | `uuid.zig` | a UUID needs no hyphens in their places | "a text that is no UUID is refused" |
| V19 | `uuid.zig` | a text can follow a UUID | "a text that is no UUID is refused" |
| V20 | `uuid.zig` | a UUID is written in uppercase | "a UUID reads from its text and writes it in lowercase" |
| V21 | `array.zig` | an array can have any flags | "a broken array is malformed" |
| V22 | `array.zig` | an array can have two dimensions | "an array that this library does not hold is refused by name" |
| V23 | `array.zig` | an array can hold elements of any type | "an array whose elements have another type is malformed, even where their bytes could be read" |
| V24 | `array.zig` | bytes can follow the elements | "a broken array is malformed" |
| V25 | `array.zig` | NULL is read as an empty value | "an array that this library does not hold is refused by name" |
| V26 | `array.zig` | an array with no room leaves its start | "an array writes the bytes that PostgreSQL gives it" |
| V27 | `array.zig` | an array with NULL does not say so | "an array writes the bytes that PostgreSQL gives it" |
| V28 | `array.zig` | an empty array has a dimension | "an array writes the bytes that PostgreSQL gives it" |
| V29 | `array.zig` | `parse` does not read the elements | "a broken array is malformed" |
| V30 | `field.zig` | an array of texts goes to a `varchar[]` | "a type has the ids of its parameter and of its column" |
| V31 | `field.zig` | an array that is NULL is malformed | "a column that is NULL reads into an optional field alone" |
| V32 | `field.zig` | a slice that can change is an array | "a type that is not in the list has no id" |
| V33 | `field.zig` | a struct with a declaration `Element` is an array | "a type that is not in the list has no id" |
| V34 | `statement.zig` | a row can have more columns | "a statement reads each column of a row, and no other count of them" |
| V35 | `statement.zig` | a statement with no room leaves its first parameters | "a statement writes its parameters in order, or none of them" |
| V36 | `scalar.zig` | a text is no `varchar` | "a type has the ids of its parameter and of its column" |
| V37 | `type_id.zig` | one id is wrong | "each id is the one that the catalog of PostgreSQL holds" |
| V38 | `statement.zig` | a statement can have one parameter more | the statement `too_many_parameters` of build/refused_statements.zig |
| V39 | `statement.zig` | the SQL can hold a zero byte | the statement `zero_byte_in_sql` of build/refused_statements.zig |
| V40 | `dynamic_value.zig` | NULL has the type `text` | "each field of a value has the type of its name" |
| V41 | `scalar.zig` | an `i16` is an `int4` | "each field of a value has the type of its name" |
| V42 | `transaction_control.zig` | `PREPARE TRANSACTION` is no such command | "a command that starts or ends a transaction is found, whatever comes before it" |
| V43 | `transaction_control.zig` | a semicolon is no blank | "a command that starts or ends a transaction is found, whatever comes before it" |
| V44 | `transaction_control.zig` | a comment ends where a comment in it ends | "a command that starts or ends a transaction is found, whatever comes before it" |
| V45 | `transaction_control.zig` | `ROLLBACK TO` a savepoint ends a transaction | "other SQL is left alone" |
| V46 | `transaction_control.zig` | `WORK` is no word of `ROLLBACK` | "other SQL is left alone" |
| V47 | `transaction_control.zig` | a carriage return does not end a comment | "a command that starts or ends a transaction is found, whatever comes before it" |
| V48 | `statement.zig` | a statement can end a transaction | the statement `transaction_control` of build/refused_statements.zig |
| V49 | `transaction_control.zig` | a letter outside ASCII ends a word | "other SQL is left alone" |
| V50 | `transaction_control.zig` | an underscore ends a word | "other SQL is left alone" |

## sim

Run on 2026-12-22, with `zig build test-sim`. Each one was caught.

| Id | File | Change | What fails |
| --- | --- | --- | --- |
| S1 | `server_run.zig` | an error does not drop the messages up to the Sync | "the simulated server answers as PostgreSQL does" |
| S2 | `server_run.zig` | a commit that fails at a Sync drops messages up to the next one | "the simulated server answers as PostgreSQL does" |
| S3 | `server_run.zig` | an error ends the transaction block | "the simulated server answers as PostgreSQL does" |
| S4 | `server_run.zig` | a Sync commits nothing | "the simulated server answers as PostgreSQL does" |
| S5 | `server_run.zig` | a COMMIT of a failed transaction says `COMMIT` | "the simulated server answers as PostgreSQL does" |
| S6 | `server_run.zig` | a commit whose deferred check fails keeps the changes | "the simulated server answers as PostgreSQL does" |
| S7 | `server_run.zig` | the last command of a query says that it is complete before the commit | "the simulated server answers as PostgreSQL does" |
| S8 | `server_run.zig` | a cancel of the wait for a standby gives no warning | "the simulated server answers as PostgreSQL does" |
| S9 | `server_run.zig` | a statement that takes too long succeeds | "the simulated server answers as PostgreSQL does" |
| S10 | `server_run.zig` | a second BEGIN gives no warning | "the simulated server answers as PostgreSQL does" |
| S11 | `server_run.zig` | a COMMIT outside a transaction gives no warning | "the simulated server answers as PostgreSQL does" |
| S12 | `server.zig` | a Parse with no name does not replace the statement | "the simulated server answers as PostgreSQL does" |
| S13 | `server.zig` | a failed transaction refuses its ROLLBACK | "the simulated server answers as PostgreSQL does" |
| S14 | `server.zig` | a failed transaction describes no statement at all | "the simulated server answers as PostgreSQL does" |
| S15 | `server.zig` | a COPY from the client answers a Sync | "the simulated server answers as PostgreSQL does" |
| S16 | `server.zig` | a Sync does not end the skipping | "the simulated server answers as PostgreSQL does" |
| S17 | `server.zig` | a session whose client is gone never ends | "a statement whose client is gone still commits, and one that the server's end cuts does not" |
| S18 | `server.zig` | a statement stops when its client is gone | "a statement whose client is gone still commits, and one that the server's end cuts does not" |
| S19 | `server.zig` | a Bind takes any count of parameters | "the simulated server answers as PostgreSQL does" |
| S20 | `server.zig` | a cancel names no session | "a cancel names the session that it is for, and ends its connection" |
| S21 | `server_run.zig` | the server does not end the session after the commit | "the server can end a session after the commit, and before it says so" |
| S22 | `stream.zig` | a stream is cut one byte too late | "a stream is cut and ended at each byte" |
| S23 | `stream.zig` | a seed cuts nothing | "one seed cuts a stream at the same bytes each time" |
| S24 | `server.zig` | the server does not say that it speaks an older version | "a session starts after the server refuses TLS" |
| S25 | `server.zig` | a message that is not about the COPY does not end the session | "the simulated server answers as PostgreSQL does" |
| S26 | `server_run.zig` | a query goes on after its COPY from the client | "the simulated server answers as PostgreSQL does" |
| S27 | `server.zig` | the refusal of a COPY makes a query wait for a Sync | "the simulated server answers as PostgreSQL does" |
| S28 | `server.zig` | the server sends nothing between its messages | "a server that changes its encoding loses the session" |

## scram

Run on 2026-12-22, with `zig build test-scram`, and from L21 on with `zig build test-connection_test`. Each
one was caught.

| Id | File | Change | The test that fails |
| --- | --- | --- | --- |
| L1 | `exchange.zig` | any signature of the server is taken | "a server without the keys of the password is refused, and its keys are not kept" |
| L2 | `exchange.zig` | the nonce of another login is taken | "the server's first message must answer this client, within the limits of the program" |
| L3 | `exchange.zig` | a server that adds nothing to the nonce is taken | "the server's first message must answer this client, within the limits of the program" |
| L4 | `exchange.zig` | any low count of iterations is taken | "the server's first message must answer this client, within the limits of the program" |
| L5 | `exchange.zig` | a server chooses how long the client works | "the server's first message must answer this client, within the limits of the program" |
| L6 | `exchange.zig` | the client does not say that it could bind the login | "the login is bound when both sides can, and says so when the server does not offer it" |
| L7 | `exchange.zig` | a program that needs the binding logs in without it | "the login is bound when both sides can, and says so when the server does not offer it" |
| L8 | `exchange.zig` | the hash of the certificate is not in the proof | "trompa sends what a server of PostgreSQL accepted, and takes the server's proof" |
| L9 | `exchange.zig` | the keys stay in memory after the login | "no secret is left after a login" |
| L10 | `exchange.zig` | a refusal of the server is read as a signature | "a server without the keys of the password is refused, and its keys are not kept" |
| L11 | `exchange.zig` | the next login derives its keys again | "trompa sends what a server of PostgreSQL accepted, and takes the server's proof" |
| L12 | `exchange.zig` | a password with a control character is taken | "a password is printable ASCII, up to its limit" |
| L13 | `keys.zig` | one step runs each iteration | "trompa sends what a server of PostgreSQL accepted, and takes the server's proof" |
| L14 | `keys.zig` | one iteration too many | "trompa sends what a server of PostgreSQL accepted, and takes the server's proof" |
| L15 | `keys.zig` | the cache gives keys of another count | "the cache gives its keys for the same salt and count alone" |
| L16 | `keys.zig` | the cache keeps its keys after the password changes | "the cache gives its keys for the same salt and count alone" |
| L17 | `hmac.zig` | a key of one block is hashed | "a signature is that of stdx, for a key of any length and a message in any parts" |
| L18 | `server_message.zig` | a nonce holds any byte | "a first message that breaks its form is refused" |
| L19 | `server_message.zig` | an attribute has no value | "a first message that breaks its form is refused" |
| L20 | `server_message.zig` | a count starts with a zero | "a first message that breaks its form is refused" |
| L21 | `session_start.zig` | AuthenticationOk ends the login before the server's proof | "a server that proves nothing starts no session, and gets no request" |
| L22 | `session_start.zig` | the server sends the messages of the login in any order | "a login whose bytes changed on their way starts no session" |
| L23 | `session_start.zig` | a program with no password takes any question as a login | "a server that proves nothing starts no session, and gets no request" |
| L24 | `session_start.zig` | a message during the work on the keys is dropped | "a login takes each message in its place alone" |
| L25 | `connection.zig` | a message of the login that has no room is lost | "a login is bound over TLS, and an output with little room changes nothing" |
| L26 | `session_start.zig` | a server that asks for the password in cleartext gets no answer | "a server that proves nothing starts no session, and gets no request" |

## tls

Run on 2026-12-23, with `zig build test-tls`, `zig build test-connection` and
`zig build test-connection_test`. Each one was caught. Where several tests fail, the table names the first.

| Id | File | Change | The test that fails |
| --- | --- | --- | --- |
| T1 | `session.zig` | a server can ask for records of any length | "a server that asks for short records, or takes TLS with no protocol, is refused" |
| T2 | `session.zig` | direct TLS goes on with a server that does not say what it speaks | "a session starts with each kind of server, and direct TLS needs the name of the protocol" |
| T3 | `session.zig` | the login is not bound to the certificate | "a login over TLS is bound to the certificate" |
| T4 | `session.zig` | the certificate is checked for a name that is not the program's | "a certificate starts a session only when it is right in each way" |
| T5 | `session.zig` | a certificate that is not valid yet is taken | "a certificate starts a session only when it is right in each way" |
| T6 | `session.zig` | a certificate that is no longer valid is taken | "a certificate starts a session only when it is right in each way" |
| T7 | `session.zig` | a pin beside the anchors is not checked | "a pinned key is enough, or it comes on top of the other checks" |
| T8 | `anchors.zig` | a public root takes a certificate with the rules for a private one | "a certificate starts a session only when it is right in each way" |
| T9 | `session.zig` | the record with new keys overwrites those behind it | "the record with new keys goes before the records that need them" |
| T10 | `session.zig` | the keys stay in memory after a handshake that did not end | "a certificate starts a session only when it is right in each way" |
| T11 | `session.zig` | the server does not hear why its certificate is refused | "a certificate starts a session only when it is right in each way" |
| T12 | `session.zig` | the server's last record does not end the stream | "the server's last record ends the session while the stream is open" |
| T13 | `connection_tls.zig` | bytes behind the answer to the request for TLS are read as messages | "a server that does not take TLS gets nothing more, and its text stays unknown" |
| T14 | `connection_tls.zig` | the client goes on in cleartext when the server has no TLS | "a server that does not take TLS gets nothing more, and its text stays unknown" |
| T15 | `connection_tls.zig` | the login does not know that it goes over TLS | "a login over TLS is bound to the certificate" |
| T16 | `connection_tls.zig` | the client answers a server with no room for the answer | "a session starts with each kind of server, and direct TLS needs the name of the protocol" |
| T17 | `connection_tls.zig` | the program does not hear why the server was refused | "a certificate starts a session only when it is right in each way" |
| T18 | `connection_tls.zig` | the rest of a request goes out after the close | "an output that holds one statement at a time changes nothing" |
| T19 | `connection_tls.zig` | the server does not hear that the client goes | "a connection that closes says so to the server" |
| T20 | `connection_tls.zig` | the messages that wait go out after the close | "a request that did not go out does not follow the close" |
| T21 | `connection_tls.zig` | a record that was changed counts as the end of the stream | "a byte over TLS that changed on its way ends the session, and gives the program nothing false" |
| T22 | `input.zig` | more than one byte is read as the answer to the request for TLS | "one byte answers the request for TLS" |
| T23 | `input.zig` | a record has no room behind the part of a message | "the records follow the messages, and what is left moves to the start" |
| T24 | `input.zig` | the part of a record is lost when the messages move | "the records follow the messages, and what is left moves to the start" |
| T25 | `output.zig` | dropped messages count as written | "the output counts what it gave, and starts again when it is empty" |
| T26 | `output.zig` | messages that wait move without their bytes | "the output counts what it gave, and starts again when it is empty" |
| T27 | `output.zig` | a byte counts as given before it is | "the output counts what it gave, and starts again when it is empty" |
| T28 | `connection.zig` | bytes that come after the server's last record stop the program | "the server's last record ends the session while the stream is open" |
| T29 | `connection.zig` | a request goes out after the close | "nothing follows bytes that the socket has not taken" |
| T30 | `connection_receive.zig` | a row that is too long is kept when it came in one record | "each scenario comes to the same end over TLS as in cleartext" |
| T31 | `connection.zig` | a request says that the server broke the protocol when the TLS session failed | "a byte over TLS that changed on its way ends the session, and gives the program nothing false" |
| T32 | `session_start.zig` | the startup message goes out twice | "each scenario comes to the same end over TLS as in cleartext" |
| T33 | `connection_tls.zig` | an output that has no room for a handshake is taken | "TLS needs an output with room for its first message, and texts that hold no zero byte" |
| T34 | `connection.zig` | the client says goodbye in the middle of a request | "a request that did not go out does not follow the close" |
| T35 | `connection_tls.zig` | a stream that ends during the handshake keeps the connection open | "a session over TLS that is cut or ended at each byte comes to the same end or says nothing false" |

## connection

Run on 2026-12-22, with `zig build test-connection` and `zig build test-connection_test`. Each one was
caught. Where several tests fail, the table names the first.

| Id | File | Change | The test that fails |
| --- | --- | --- | --- |
| N1 | `progress.zig` | an error at the end of a statement still says `committed` | "each end that the server states has its outcome" |
| N2 | `progress.zig` | the answer to COMMIT is no proof when the connection then ends | "each end of a connection leaves the outcome that the evidence allows" |
| N3 | `progress.zig` | a statement whose COMMIT went out says `not_committed` at a loss | "each end of a connection leaves the outcome that the evidence allows" |
| N4 | `progress.zig` | a request that went out says `not_committed` at a loss, and one that did not says `unknown` | "each end of a connection leaves the outcome that the evidence allows" |
| N5 | `progress.zig` | a script that rolled back a part of itself says `committed` | "each end that the server states has its outcome" |
| N6 | `progress.zig` | a script that committed a part of itself and then failed says `not_committed` | "each end that the server states has its outcome" |
| N7 | `progress.zig` | a COMMIT that rolled back has no cause | "each end that the server states has its outcome" |
| N8 | `progress.zig` | any tag answers COMMIT | "a message that the state does not allow breaks the protocol" |
| N9 | `progress.zig` | a script ends with no result | "a message that the state does not allow breaks the protocol" |
| N10 | `progress.zig` | a wrong type of a parameter is not seen | "a statement with a wrong type is not prepared, and nothing runs" |
| N11 | `progress.zig` | a script that leaves a transaction open leaves the session in use | "each end that the server states has its outcome" |
| N12 | `progress.zig` | a message is taken in any state | "a message that the state does not allow breaks the protocol" |
| N13 | `output.zig` | the place in the stream does not count the bytes that went out before | "a stream from the server is cut and ended at each byte" |
| N14 | `connection.zig` | a request whose last byte is the last one that went out counts as cut | "each scenario comes to what it expects" |
| N15 | `connection.zig` | a statement does not know that its COMMIT went out behind it | "a stream from the server is cut and ended at each byte" |
| N16 | `connection.zig` | a request that waited is not planned again | "a request that waits for the statements of another does not prepare them again" |
| N17 | `connection.zig` | the input moves while the program reads its rows | "each scenario comes to what it expects" |
| N18 | `connection_receive.zig` | a request stays open when its connection ends | "a stream from the server is cut and ended at each byte" |
| N19 | `connection_receive.zig` | a request that waits for one that failed is never written | "each scenario comes to what it expects" |
| N20 | `connection_receive.zig` | a statement that the server lost is not prepared again | "a statement that the server lost is prepared again, and one that failed is not" |
| N21 | `connection_receive.zig` | a FATAL error counts as an ERROR, so the request says `not_committed` | "each scenario comes to what it expects" |
| N22 | `connection_receive.zig` | a warning is dropped | "each scenario comes to what it expects" |
| N23 | `connection_receive.zig` | a row with another count of columns reaches the program | "each scenario comes to what it expects" |
| N24 | `connection_receive.zig` | the Sync that the server dropped during a COPY is not sent again | "each scenario comes to what it expects" |
| N25 | `connection_receive.zig` | the header of a long row is not dropped | "each scenario comes to what it expects" |
| N26 | `write_cursor.zig` | a name is not freed before it is used again | "each scenario comes to what it expects" |
| N27 | `server_error.zig` | a text is cut inside a character | "a text that is too long is cut between two characters" |
| N28 | `session_start.zig` | the server names an option that trompa did not send | "each wrong start is refused, and says why" |
| N29 | `session_start.zig` | the program's oldest version is not kept | "each wrong start is refused, and says why" |
| N30 | `session_start.zig` | a session starts inside a transaction | "each wrong start is refused, and says why" |
| N31 | `connection_receive.zig` | a session goes on in another encoding than UTF-8 | "a server that changes its encoding loses the session" |
| N32 | `connection.zig` | each request that a lost connection ends has the cause of the first | "the first request that a lost connection ends has the cause, and the others lost their connection" |
| N33 | `connection_receive.zig` | a script that prepares its transaction says `committed` | "each scenario comes to what it expects" |

## The proofs

Run on 2026-12-22, with `zig build verify -- <proof>`. Each one was caught.

| Id | File | Change | The proof that fails |
| --- | --- | --- | --- |
| P1 | `core/reader.zig` | `take` lets a field end one byte past the input | `proof_take_gives_the_next_bytes_or_takes_nothing` |
| P2 | `wire/frame.zig` | `next` gives a frame one byte before its end | `proof_a_frame_lies_in_its_input_and_its_limit` |
| P3 | `wire/command_tag.zig` | the count of rows multiplies with no check | `proof_the_count_of_a_tag_never_overflows` |
| P4 | `core/reader.zig` | a negative length is taken | `proof_a_row_of_any_count_is_read_in_its_body` |
| P5 | `wire/report.zig` | the loop over the fields does not count | `proof_an_error_is_read_in_its_body` |
| P6 | `wire/frame.zig` | `next` takes a length under 4 | `proof_a_cut_changes_no_frame` |
| P7 | `value/array.zig` | the loop over the elements does not count | `proof_an_array_of_any_count_is_read_in_its_value` |
| P8 | `value/array.zig` | `parse` does not read the last element | `proof_each_element_of_an_array_reads_again` |
| P9 | `value/scalar.zig` | a number is written with its least significant byte first | `proof_each_value_of_one_size_reads_back` |
| P10 | `value/timestamp.zig` | a moment is read as `infinity` | `proof_a_moment_keeps_its_count_in_both_directions` |
| P11 | `value/uuid.zig` | a UUID needs no hyphens in their places | `proof_a_uuid_reads_from_any_text` |
| P12 | `connection/progress.zig` | a request with one statement to prepare runs at once | `proof_a_new_request_is_valid` |
| P13 | `connection/progress.zig` | an error does not end what the request waits for | `proof_each_message_keeps_a_request_valid` |
| P14 | `connection/progress.zig` | a script that rolled back a part of itself says `committed` | `proof_an_end_claims_only_what_the_server_showed` |
| P15 | `connection/progress.zig` | a statement whose COMMIT went out says `not_committed` at a loss | `proof_a_lost_connection_claims_only_what_the_server_showed` |
| P16 | `connection/progress.zig` | an empty query is taken after an error | `proof_nothing_but_the_end_follows_an_error` |
| P17 | `scram/server_message.zig` | a value holds the comma after it | `proof_a_value_ends_at_a_comma_or_at_the_end` |
| P18 | `scram/server_message.zig` | the last attribute needs a comma after it | `proof_the_first_message_is_read_in_its_bytes` |
| P19 | `scram/server_message.zig` | an attribute has no value | `proof_the_final_message_is_read_in_its_bytes` |
| P20 | `scram/server_message.zig` | the count multiplies with no check | `proof_a_count_never_overflows` |

Run them in the tree itself. In a copy of the tree with its `.zig-cache`, Zig can find the first tree's
files, and the proof then passes.
