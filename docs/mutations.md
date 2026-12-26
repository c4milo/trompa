# Mutations

Each row breaks one check on purpose. The last column names a test or a proof that then fails. A check
that no row breaks has no evidence that a test covers it.

To run a row again, make its change, and run `zig build test-<module>`.

## core

Run on 2026-12-22, with `zig build test-core`, C11 to C24 on 2026-12-23, and C25 to C30 on
2026-12-24. Each one was caught.

| Id | File | Change | What fails |
| --- | --- | --- | --- |
| C1 | `reader.zig` | `take` lets a field end one byte past the input | "a read past the end fails and takes nothing" |
| C2 | `reader.zig` | `int` reads the least significant byte first | "a reader takes each field in order and ends at the last byte" |
| C3 | `reader.zig` | `string` does not take the zero byte | "a string can be empty, and its end is the first zero byte" |
| C4 | `reader.zig` | `finish` lets bytes remain | "a reader takes each field in order and ends at the last byte" |
| C5 | `writer.zig` | `reserve` gives one byte past the buffer | "a write with no space fails and writes nothing" |
| C6 | `writer.zig` | `string` writes a text that holds a zero byte | "a text with a zero byte is refused" |
| C7 | `writer.zig` | `string` writes no zero byte at the end | "a writer writes each field in order" |
| C8 | `sql_state.zig` | `from_text` takes any character | "a text that is no code is refused" |
| C9 | `sql_state.zig` | `from_text` takes a text of six characters | "a text that is no code is refused" |
| C10 | `writer.zig` | `int` writes the least significant byte first | "a writer writes each field in order" |
| C11 | `reader.zig` | `value` takes the length -2 | "a value that is cut or has a negative length fails and takes nothing" |
| C12 | `reader.zig` | `value` gives NULL as an empty value | "a value is its length and its bytes, and NULL is apart from an empty value" |
| C13 | `reader.zig` | a `value` that fails keeps its length | "a value that is cut or has a negative length fails and takes nothing" |
| C14 | `writer.zig` | a `value` with no space leaves its length | "a value has its length before it, and one with no space writes nothing" |
| C15 | `reader.zig` | `value` takes a value that goes past the end | "a value that is cut or has a negative length fails and takes nothing" |
| C16 | `writer.zig` | a `value` can go one byte past the buffer | "a value has its length before it, and one with no space writes nothing" |
| C17 | `writer.zig` | an empty `value` needs no space for its length | "a value has its length before it, and one with no space writes nothing" |
| C18 | `writer.zig` | a `value` can be longer than its length can count | "a value whose length no Int32 counts does not fit" |
| C19 | `writer.zig` | an integer needs no space for its length | "an integer as a value is the same as its bytes as one" |
| C20 | `writer.zig` | each integer has the length 4 | "an integer as a value is the same as its bytes as one" |
| C21 | `reader.zig` | `sized_value` takes a value whose last byte is not there | "a value of one size is the next value, or it takes nothing" |
| C22 | `reader.zig` | `sized_value` takes a longer value | "a value of one size is the next value, or it takes nothing" |
| C23 | `reader.zig` | `sized_value` takes a shorter value | "a value of one size is the next value, or it takes nothing" |
| C24 | `reader.zig` | `sized_value` leaves the length behind it | "a value of one size is the next value, or it takes nothing" |
| C25 | `position.zig` | a half of a position can have nine digits | "a position reads from the text of a server, and from no other" |
| C26 | `position.zig` | a character that is no digit is read as one | "a position reads from the text of a server, and from no other" |
| C27 | `position.zig` | the two halves of a position change places | "a position reads from the text of a server, and from no other" |
| C28 | `writer.zig` | a value that ends too late is written | "a value that ends too late does not fit" |
| C29 | `writer.zig` | the length of a value counts its own four bytes | "a value that ends has its length before it, and one inside it has its own" |
| C30 | `reader.zig` | a floating-point number has its least significant byte first | "a reader takes a floating-point number of each size" |

## wire

Run on 2026-12-22, with `zig build test-wire`, W24 to W26 and W42 to W56 on 2026-12-23, and
W57 to W88 on 2026-12-24. Each one was caught.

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
| W24 | `command_tag.zig` | a space does not end the count | "a tag ends with its count of rows, or has none" |
| W25 | `command_tag.zig` | a letter in front of the count ends it | "a tag ends with its count of rows, or has none" |
| W26 | `command_tag.zig` | the place of a digit wraps | "the largest count is a number, and one more is malformed" |
| W27 | `command_tag.zig` | bytes can follow the tag | "a tag is one string and no more" |
| W28 | `copy.zig` | bytes can follow the formats of a copy | "the start of a copy holds a format for each column" |
| W29 | `message.zig` | a message with no fields can have a body | "a message with no fields has no body" |
| W30 | `client.zig` | a length counts the tag | "the messages of a login" |
| W31 | `client.zig` | `discard` leaves the bytes | "the messages before the session have no tag" |
| W32 | `client.zig` | `begin` leaves a tag with no length | "the messages of a login" |
| W33 | `bind.zig` | NULL is written as an empty value | "a bind holds each parameter, with NULL apart from an empty value" |
| W34 | `bind.zig` | the format of the results is missing | "a bind holds each parameter, with NULL apart from an empty value" |
| W35 | `client.zig` | a Flush has another tag | "the messages of a copy" |
| W36 | `client.zig` | the last byte of a part of the data is missing | "the messages of a copy" |
| W37 | `client.zig` | the end of the data has another tag | "the messages of a copy" |
| W38 | `authentication.zig` | a request for the password can have bytes after it | "a server that asks for the password itself says nothing more" |
| W39 | `authentication.zig` | a name that only starts as OAUTHBEARER does is that mechanism | "a list of mechanisms ends with an empty name and holds no byte after it" |
| W40 | `client.zig` | the count of a login's first message is that of its first part | "the messages of a login" |
| W41 | `client.zig` | a password has no zero byte at its end | "the messages of a login" |
| W42 | `command_tag.zig` | a zero far in front of the count is a digit too many | "the largest count is a number, and one more is malformed" |
| W43 | `row.zig` | `whole_len` takes a message with another tag | "a row that is whole has its length, and each other start of a stream has none" |
| W44 | `row.zig` | `whole_len` takes a row that is not there to its end | "a row that is whole has its length, and each other start of a stream has none" |
| W45 | `row.zig` | `whole_len` takes a row over the limit | "a row that is whole has its length, and each other start of a stream has none" |
| W46 | `row.zig` | `whole_len` takes a length with no place for the count of columns | "a row that is whole has its length, and each other start of a stream has none" |
| W49 | `row.zig` | a value of the length -2 is NULL | "a row that is whole has its length, and each other start of a stream has none" |
| W50 | `row.zig` | a value can go past the end of its row | "a row whose values are not exactly its bytes is malformed" |
| W51 | `frame.zig` | the table of tags lacks one | "a message with no fields has no body" |
| W52 | `row.zig` | `take` gives a row one byte too long | "a row that is taken has its values and no more, and says whether they are right" |
| W53 | `bind.zig` | the name of the statement can hold a zero byte | "a bind of parameters that are in their form on the wire is the same, or it writes nothing" |
| W54 | `bind.zig` | the message counts its length without the format of the results | "a bind of parameters that are in their form on the wire is the same, or it writes nothing" |
| W55 | `bind.zig` | the count of the parameters has its least significant byte first | "a bind of parameters that are in their form on the wire is the same, or it writes nothing" |
| W56 | `client.zig` | "Execute" lacks its last byte | "the messages of a statement" |
| W57 | `replication.zig` | a keepalive can have bytes after it | "a message that is too short, too long or of another kind is refused" |
| W58 | `replication.zig` | the byte that asks for a reply can have any value | "a message that is too short, too long or of another kind is refused" |
| W59 | `replication.zig` | a change starts eight bytes too early | "a transaction says where it begins and where it ends" |
| W60 | `replication.zig` | a message of another kind is a keepalive | "a message that is too short, too long or of another kind is refused" |
| W61 | `replication.zig` | the client does not say what it has flushed | "the client says what it has stored" |
| W62 | `replication.zig` | a status with no space leaves a part of it | "the client says what it has stored" |
| W63 | `change.zig` | a transaction can end before its commit | "a transaction says where it begins and where it ends" |
| W64 | `change.zig` | a commit can have a flag | "a transaction says where it begins and where it ends" |
| W65 | `change.zig` | a table can have bytes behind its columns | "a change that is cut anywhere, or that has a byte more, is refused" |
| W66 | `change.zig` | a column can have any flag | "a message that trompa does not ask for, or one that breaks its format, is refused" |
| W67 | `change.zig` | no column is one of the key | "a table has a name and its columns" |
| W68 | `change.zig` | an insert can have a row that is no new one | "a message that trompa does not ask for, or one that breaks its format, is refused" |
| W69 | `change.zig` | a delete can have a row that is no old one | "a message that trompa does not ask for, or one that breaks its format, is refused" |
| W70 | `change.zig` | each old row is a key alone | "a change has the row as it is, and what is left of the row as it was" |
| W71 | `change.zig` | an update can have two old rows | "a message that trompa does not ask for, or one that breaks its format, is refused" |
| W72 | `change.zig` | a delete can have bytes after it | "a change that is cut anywhere, or that has a byte more, is refused" |
| W73 | `change.zig` | a truncate can have any option | "a truncate names each table" |
| W74 | `change.zig` | a truncate can have fewer tables than it says | "a truncate names each table" |
| W75 | `change.zig` | a truncate can end in the middle of a table | "a change that is cut anywhere, or that has a byte more, is refused" |
| W76 | `change.zig` | a value that did not change is NULL | "a change has the row as it is, and what is left of the row as it was" |
| W77 | `change.zig` | a value that comes as text is a binary one | "a value can come as text" |
| W78 | `change.zig` | a negative length is an empty value | "a message that trompa does not ask for, or one that breaks its format, is refused" |
| W79 | `change.zig` | an origin can have bytes after it | "a change that is cut anywhere, or that has a byte more, is refused" |
| W80 | `change.zig` | a message that trompa does not know is read past | "a message that trompa does not ask for, or one that breaks its format, is refused" |
| W81 | `change.zig` | a table can have any replica identity | "a message that trompa does not ask for, or one that breaks its format, is refused" |
| W82 | `change.zig` | a begin can have bytes after it | "a change that is cut anywhere, or that has a byte more, is refused" |
| W83 | `change.zig` | an update can have bytes after it | "a change that is cut anywhere, or that has a byte more, is refused" |
| W84 | `frame.zig` | `whole_len` takes a length that is shorter than itself | "a message that is whole has its length, and each other start of a stream has none" |
| W85 | `frame.zig` | `whole_len` takes a message of which a part is missing | "a message that is whole has its length, and each other start of a stream has none" |
| W86 | `frame.zig` | `whole_len` takes a body one byte over the limit | "a message that is whole has its length, and each other start of a stream has none" |
| W87 | `client.zig` | the Sync goes out before the Execute | "the messages of a statement" |
| W88 | `row.zig` | `whole_rows_len` counts what is behind the last whole row | "the rows that are whole end before a part of one, and before another message" |
| W89 | `change.zig` | a column has no modifier of its type | "a column of a table has the length that its type names" |

## value

Run on 2026-12-22, with `zig build test-value`, and V38, V39 and V48 with
`zig build test-refused-statements`. V51 to V120 ran on 2026-12-23, and the later ones on 2026-12-24. V23, V54, V59, V100
and V104 were not caught at first, and their tests were then added. Each one is caught now.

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
| V10 | `scalar.zig` | a `jsonb` with no space leaves its length | "each value of bytes has the bytes that PostgreSQL gives it" |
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
| V26 | `array.zig` | an array with no space leaves its start | "an array writes the bytes that PostgreSQL gives it" |
| V27 | `array.zig` | an array with NULL does not say so | "an array writes the bytes that PostgreSQL gives it" |
| V28 | `array.zig` | an empty array has a dimension | "an array writes the bytes that PostgreSQL gives it" |
| V29 | `array.zig` | `parse` does not read the elements | "a broken array is malformed" |
| V30 | `field.zig` | an array of texts goes to a `varchar[]` | "a type has the ids of its parameter and of its column" |
| V31 | `field.zig` | an array that is NULL is malformed | "a column that is NULL reads into an optional field alone" |
| V32 | `field.zig` | a slice that can change is an array | "a type that is not in the list has no id" |
| V33 | `field.zig` | a struct with a declaration `Element` is an array | "a type that is not in the list has no id" |
| V34 | `statement.zig` | a row can have more columns | "a statement reads each column of a row, and no other count of them" |
| V35 | `statement.zig` | a statement with no space leaves its first parameters | "a statement writes its parameters in order, or none of them" |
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
| V51 | `numeric.zig` | a digit of a `numeric` can be 10,000 or more | "a number that breaks its form is malformed" |
| V52 | `numeric.zig` | a digit after the scale is dropped | "a number that breaks its form is malformed" |
| V53 | `numeric.zig` | the scale has no limit | "a number that breaks its form is malformed" |
| V54 | `numeric.zig` | digits after the count are taken | "a number that breaks its form is malformed" |
| V55 | `numeric.zig` | a sign that has no meaning is a plus | "a number that breaks its form is malformed" |
| V56 | `numeric.zig` | a number with too many zeros at its end loses them | "a number that is too large is refused, and it is not cut" |
| V57 | `numeric.zig` | the zeros that PostgreSQL leaves out stay out | "a number has the text and the bytes that PostgreSQL gives it" |
| V58 | `numeric.zig` | the zeros at the end are sent | "a number has the text and the bytes that PostgreSQL gives it" |
| V59 | `numeric.zig` | a `NaN` sends the digits of its coefficient | "the values that are no number have a sign of their own" |
| V60 | `numeric.zig` | a scale over the limit is written | "a number that is too large is refused, and it is not cut" |
| V61 | `numeric.zig` | a write with no space leaves a part of the number | "each number has the bytes that PostgreSQL gives it" |
| V62 | `numeric.zig` | a text can have hexadecimal digits | "a text that is no number is refused" |
| V63 | `numeric.zig` | a text with no digit is zero | "a text that is no number is refused" |
| V64 | `numeric.zig` | the smallest `i128` does not fit | "a number has the text and the bytes that PostgreSQL gives it" |
| V65 | `numeric.zig` | a number under 1 has no zero before the point | "a number has the text and the bytes that PostgreSQL gives it" |
| V66 | `numeric.zig` | the zeros after the point are not written | "a number has the text and the bytes that PostgreSQL gives it" |
| V67 | `numeric.zig` | the digits before and after the point are counted down to a whole four | "an array of each type reads back" |
| V68 | `calendar.zig` | each fourth year is a leap year | "the days of 800 years follow one another" |
| V69 | `calendar.zig` | each month has 31 days | "the days of 800 years follow one another" |
| V70 | `calendar.zig` | March belongs to the year before | "each day has the number that PostgreSQL gives it" |
| V71 | `calendar.zig` | the last day of an era is a day later | "each day has the number that PostgreSQL gives it" |
| V72 | `calendar.zig` | 1 BC is the year 0 in a text | "a date is written as PostgreSQL writes it" |
| V73 | `date.zig` | a day that no calendar has is taken | "a date comes from a calendar and goes back to it" |
| V74 | `date.zig` | a day that has the number of `infinity` is taken from a calendar | "a date comes from a calendar and goes back to it" |
| V75 | `date.zig` | PostgreSQL's day reads as `infinity` | "a day that only one of the two counts can hold is refused" |
| V76 | `date.zig` | a day is written as `-infinity` | "a day that only one of the two counts can hold is refused" |
| V77 | `date.zig` | `infinity` is read as a day | "an array of each type reads back" |
| V78 | `date.zig` | `infinity` is written as a day | "an array of each type reads back" |
| V79 | `date.zig` | a year before the first one has no `BC` | "a date is written as PostgreSQL writes it" |
| V80 | `time.zig` | 24:00 is no time | "a time comes from a clock" |
| V81 | `time.zig` | a time can have 60 minutes | "a time comes from a clock" |
| V82 | `time.zig` | a second can have a million microseconds | "a time comes from a clock" |
| V83 | `time.zig` | a fraction keeps the zeros at its end | "a time is written as PostgreSQL writes it" |
| V84 | `timestamp.zig` | a local timestamp takes a time after 24:00 | "a local timestamp has the count of a moment, and its own parts" |
| V85 | `timestamp.zig` | a moment has no `Z` | "a moment is written by RFC 3339, and a local timestamp has no zone" |
| V86 | `inet.zig` | a prefix can be longer than its address | "an address that breaks its form is malformed" |
| V87 | `inet.zig` | an IPv4 address can have another length | "an address that breaks its form is malformed" |
| V88 | `inet.zig` | bytes can follow an address | "an address that breaks its form is malformed" |
| V89 | `inet.zig` | a prefix that is too long is written | "a prefix that is longer than the address is refused, and nothing is written" |
| V90 | `inet.zig` | a write with no space leaves a part of the address | "each value of bytes has the bytes that PostgreSQL gives it" |
| V91 | `interval.zig` | bytes can follow an interval | "a value of the wrong size or the wrong bytes is malformed" |
| V92 | `interval.zig` | a write with no space leaves a part of the interval | "each date, time and interval has the bytes that PostgreSQL gives it" |
| V93 | `interval.zig` | the months come before the days | "an array of each type reads back" |
| V94 | `scalar.zig` | a time after 24:00 is read | "a time out of its day is refused in both directions" |
| V95 | `scalar.zig` | a time after 24:00 is written | "a time out of its day is refused in both directions" |
| V96 | `scalar.zig` | a `json` that is not UTF-8 is read | "a text and a jsonb are UTF-8 in both directions" |
| V97 | `scalar.zig` | a `json` that is not UTF-8 is written | "a text and a jsonb are UTF-8 in both directions" |
| V98 | `scalar.zig` | a Zig enum can have values with no name | "a type that is not in the list has no id" |
| V99 | `scalar.zig` | a label takes no type that a database made | "an array of labels has the type of an enum that a database made" |
| V100 | `scalar.zig` | an array of labels goes with the id of an unknown type | "an array of labels has the type of an enum that a database made" |
| V101 | `type_id.zig` | no list takes a type that a database made | "a field of a label accepts a text and each type that is not built in" |
| V102 | `type_id.zig` | each list takes such a type | "an array of labels has the type of an enum that a database made" |
| V103 | `limits.zig` | a `numeric` has space for ten digits of base 10,000 | "each scale reads back" |
| V104 | `scalar.zig` | a `cidr` is no address | "a type has the ids of its parameter and of its column" |
| V105 | `load.zig` | a column has no quote before its name | "a load writes its own SQL, with each name in quotes" |
| V106 | `load.zig` | a quote in the name of a column is not doubled | "a load writes its own SQL, with each name in quotes" |
| V107 | `load.zig` | a row that does not fit leaves a part of itself | "a row is the count of its fields and each field, or nothing" |
| V108 | `load.zig` | the count of fields is one too high | "a row is the count of its fields and each field, or nothing" |
| V109 | `load.zig` | the check of a load has other SQL | "a load writes its own SQL, with each name in quotes" |
| V110 | `transaction_control.zig` | `copy` is not the word COPY | "the first command of the SQL is found behind blanks and comments" |
| V111 | `transaction_control.zig` | a word that starts with COPY is one | "the first command of the SQL is found behind blanks and comments" |
| V112 | `load.zig` | a load can have no table | the build of `load_with_no_table` in `build/refused_statements.zig` |
| V113 | `load.zig` | the name of a table can hold a zero byte | the build of `zero_byte_in_table` |
| V114 | `load.zig` | a load can have no column | the build of `load_with_no_column` |
| V115 | `scalar.zig` | a number can have bytes after it | "a value of the wrong size or the wrong bytes is malformed" |
| V116 | `scalar.zig` | the last bytes of a short text are not looked at | "one byte that is not ASCII makes a text no UTF-8, wherever it is" |
| V117 | `scalar.zig` | the first bytes of a short text are not looked at | "one byte that is not ASCII makes a text no UTF-8, wherever it is" |
| V118 | `scalar.zig` | two reads are to cover a text that is one byte longer than both | "one byte that is not ASCII makes a text no UTF-8, wherever it is" |
| V119 | `scalar.zig` | a text of three bytes is not looked at | "one byte that is not ASCII makes a text no UTF-8, wherever it is" |
| V120 | `scalar.zig` | a `date` is to have 8 bytes | "each type whose values have one size says that size" |
| V121 | `replicated.zig` | a value that did not change is NULL | "a value that did not change is not NULL, and only one type can say it" |
| V122 | `replicated.zig` | a value that did not change is NULL for a type that cannot say so | "a value that did not change is not NULL, and only one type can say it" |
| V123 | `replicated.zig` | a text is read as a value of any type | "only a label is read from a text" |
| V124 | `replicated.zig` | a type with a field `Changed` is a `MaybeUnchanged` | "a type that looks like one of them is none" |
| V125 | `replicated.zig` | the name of a table has no schema | "a table has its two names and the types of its columns" |
| V126 | `range.zig` | each byte of flags is taken | "a range with flags that PostgreSQL never writes is malformed" |
| V127 | `range.zig` | a bound that is included counts as excluded | "a range has the bytes that PostgreSQL gives it" |
| V128 | `range.zig` | a range can have bytes behind it | "a range with flags that PostgreSQL never writes is malformed" |
| V129 | `range.zig` | a multirange can have bytes behind it | "a broken multirange is malformed" |
| V130 | `range.zig` | the iterator over the ranges of the program does not go on | "a multirange gives each range in order, from the program and from a server" |
| V131 | `range.zig` | a range without an upper bound does not say so | "a range has the bytes that PostgreSQL gives it" |
| V132 | `range.zig` | the unused flags can be set | "a range with flags that PostgreSQL never writes is malformed" |
| V133 | `range.zig` | an empty range can have other flags | "a range with flags that PostgreSQL never writes is malformed" |
| V134 | `type_id.zig` | an array of texts names the first of the types of text | "an array writes the bytes that PostgreSQL gives it" |
| V135 | `field.zig` | a parameter is for the first of its types alone | "a type has the ids of its parameter and of its column" |
| V136 | `composite.zig` | a composite value can have more attributes than the struct | "a composite value with other attributes than the struct is refused" |
| V137 | `composite.zig` | the type of an attribute is not compared | "a composite value with other attributes than the struct is refused" |
| V138 | `composite.zig` | a `record` can have an attribute of any type | "nothing has checked a record, so each of its types is one that the struct knows" |
| V139 | `composite.zig` | a composite value can have bytes behind it | "a composite type gives each attribute, NULL and the value of a domain included" |
| V140 | `composite.zig` | an attribute cannot have the type of a domain | "a composite type gives each attribute, NULL and the value of a domain included" |
| V141 | `vector.zig` | the two unused bytes can be set | "a vector whose count does not fit its bytes is malformed" |
| V142 | `vector.zig` | the count of the numbers is not compared with the bytes | "a vector whose count does not fit its bytes is malformed" |
| V143 | `vector.zig` | a count above 32,767 goes out as a negative one | "a vector with more numbers than an Int16 counts is refused" |
| V144 | `hstore.zig` | an `hstore` can have bytes behind it | "a broken hstore is refused" |
| V145 | `hstore.zig` | a key can be NULL | "a broken hstore is refused" |
| V146 | `hstore.zig` | a value of NULL goes out as an empty text | "an hstore gives each pair, from the program and from a server" |
| V147 | `field.zig` | a field with the name of a type takes each type | "a composite type says what each attribute must be" |
| V148 | `named_type.zig` | the query does not ask for the attributes of a composite type | "each type with a name is in the query once, behind the types of its attributes" |
| V149 | `named_type.zig` | a type is in the query each time that the statement has it | "each type with a name is in the query once, behind the types of its attributes" |
| V150 | `named_type.zig` | the name of a type can hold a zero byte | `zig build test-refused-statements` |
| V151 | `named_type.zig` | a statement can have any count of types with a name | `zig build test-refused-statements` |
| V152 | `statement.zig` | a table that is replicated can have a type with a name | `zig build test-refused-statements` |
| V153 | `field.zig` | a `record` can be a parameter | `zig build test-refused-statements` |
| V154 | `array.zig` | the elements of an array can have any type | "an array whose elements have another type is malformed, even where their bytes could be read" |

## sim

Run on 2026-12-22, with `zig build test-sim`, and S66 to S84 on 2026-12-24, and S85 on 2026-12-26. S69 and S71 to S74 fail in
`zig build test-connection_test`, and S84 fails in `zig build test-pool_test`. Each one was caught.

| Id | File | Change | What fails |
| --- | --- | --- | --- |
| S1 | `server_run.zig` | an error does not drop the messages up to the Sync | "the simulated server answers as PostgreSQL does" |
| S2 | `server_run.zig` | a commit that fails at a Sync drops messages up to the next one | "the simulated server answers as PostgreSQL does" |
| S3 | `server_run.zig` | an error ends the transaction block | "the simulated server answers as PostgreSQL does" |
| S4 | `server_run.zig` | a Sync commits nothing | "the simulated server answers as PostgreSQL does" |
| S5 | `server_run.zig` | a COMMIT of a failed transaction says `COMMIT` | "the simulated server answers as PostgreSQL does" |
| S6 | `server_run.zig` | a commit whose deferred check fails keeps the changes | "the simulated server answers as PostgreSQL does" |
| S7 | `server_run.zig` | the last command of a query says that it is complete before the commit | "the simulated server answers as PostgreSQL does" |
| S8 | `io/polled_queries.zig` | a polled query keeps the manual flow that the program asked for, and nobody asks for more rows | `polled` |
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
| S29 | `server_copy.zig` | a trigger that fails before the data does not fail | "the simulated server answers as PostgreSQL does" |
| S30 | `server_copy.zig` | a cancel does not reach a COPY whose data has ended | "the simulated server answers as PostgreSQL does" |
| S31 | `server_copy.zig` | a cancel does not reach a COPY at its next data | "the simulated server answers as PostgreSQL does" |
| S32 | `server_copy.zig` | data that is wrong at once fails at the end | "the simulated server answers as PostgreSQL does" |
| S33 | `server_copy.zig` | data that is wrong at the end does not fail | "the simulated server answers as PostgreSQL does" |
| S34 | `server_copy.zig` | the binary format has an extension | "the rows of binary data are counted, and data that is cut is refused" |
| S35 | `server_copy.zig` | a COPY with no row changes the database | "the simulated server answers as PostgreSQL does" |
| S36 | `server.zig` | an answer goes out with no Flush | "an answer waits for a Flush or a Sync" |
| S37 | `server.zig` | the server keeps its request for the data | "each scenario comes to what it expects" |
| S38 | `server.zig` | data outside a COPY breaks the protocol | "the simulated server answers as PostgreSQL does" |
| S39 | `server_copy.zig` | a row can have any count of fields | "the rows of binary data are counted, and data that is cut is refused" |
| S40 | `server_copy.zig` | bytes can follow the end of the binary format | "the rows of binary data are counted, and data that is cut is refused" |
| S41 | `server_copy.zig` | a Sync in a COPY has an answer | "the simulated server answers as PostgreSQL does" |
| S42 | `server_copy.zig` | a cancel ends a COPY that has no row | "the simulated server answers as PostgreSQL does" |
| S43 | `server_listen.zig` | one transaction sends the same text twice | "the simulated server answers as PostgreSQL does" |
| S44 | `server_run.zig` | a commit changes no channel and sends no NOTIFY | "the simulated server answers as PostgreSQL does" |
| S45 | `server_listen.zig` | a session does not receive the NOTIFY of the transaction with its LISTEN | "the simulated server answers as PostgreSQL does" |
| S46 | `server_listen.zig` | a second LISTEN skips what came before it | "a session receives what came after its first LISTEN" |
| S47 | `server_listen.zig` | the first LISTEN brings what came before it | "a session receives what came after its first LISTEN" |
| S48 | `server_listen.zig` | a session receives each channel | "the simulated server answers as PostgreSQL does" |
| S49 | `server_listen.zig` | a session receives others in the middle of a transaction | "the simulated server answers as PostgreSQL does" |
| S50 | `server.zig` | a session receives others at the end of a part of a transaction | "the simulated server answers as PostgreSQL does" |
| S51 | `server.zig` | a session learns nothing at the end of a request | "the simulated server answers as PostgreSQL does" |
| S52 | `server.zig` | a session that runs nothing learns nothing | "the simulated server answers as PostgreSQL does" |
| S53 | `server.zig` | a notification does not wake the server | "a connection that runs nothing receives from another session at once" |
| S54 | `server_run.zig` | a standby takes a LISTEN | "a standby refuses a LISTEN, and the program learns why" |
| S55 | `server_listen.zig` | a quote in the name of a channel ends it as two quotes | "the name of a channel is read as SQL" |
| S56 | `server_listen.zig` | an UNLISTEN takes away the last channel | "a session keeps the channels that it still listens to" |
| S57 | `server_token.zig` | the server takes each token | "a server refuses a token and says which one it wants, and it refuses a password" |
| S58 | `server_token.zig` | the server says which token it wants also when it asked for a password | "a server refuses a token and says which one it wants, and it refuses a password" |
| S59 | `server_token.zig` | the server takes each password | "a server refuses a token and says which one it wants, and it refuses a password" |
| S60 | `server_run.zig` | a standby takes a write | "a standby refuses a write, and says when it becomes a primary" |
| S61 | `server.zig` | a server that becomes the primary does not say so | "a standby refuses a write, and says when it becomes a primary" |
| S62 | `server.zig` | a standby has more of the log than the primary | "a server sees the log up to its place" |
| S63 | `script.zig` | a commit with changes leaves the position where it is | "a server sees the log up to its place" |
| S64 | `script.zig` | a count does not keep the place of its commit | "a server sees the log up to its place" |
| S65 | `server_run.zig` | a transaction that only reads takes a write | "a transaction that only reads refuses a write, and the next one takes it" |
| S66 | `replication_log.zig` | a client gets the transaction that ends at its place once more | "a client goes on from the first commit that it does not have" |
| S67 | `replication_log.zig` | a standby has a transaction that did not arrive | "a standby that takes over lacks what it did not have" |
| S68 | `replication_log.zig` | the slot of a standby is further than its log | "a standby that takes over lacks what it did not have" |
| S69 | `server_replication.zig` | a status moves a slot back | "a server keeps its log for a program that confirms nothing" |
| S70 | `server_replication.zig` | a client confirms what the server did not send | "a client of a slot confirms only what the server sent" |
| S71 | `server_replication.zig` | a client gets what its slot no longer has | "a program that comes to an old slot gets what the server still has for it" |
| S72 | `server_replication.zig` | two sessions have one slot | "a slot that another session uses is asked for again" |
| S73 | `server.zig` | the server takes a client with no certificate where it needs one | "a client logs in with its certificate, and the server says why it refuses one" |
| S74 | `tls_server.zig` | the server says that each client showed a certificate | "a client logs in with its certificate, and the server says why it refuses one" |
| S75 | `server_savepoint.zig` | a savepoint starts outside a transaction | "the simulated server answers as PostgreSQL does" |
| S76 | `server_savepoint.zig` | the oldest savepoint of a name counts, and not the newest one | "the simulated server answers as PostgreSQL does" |
| S77 | `server_savepoint.zig` | a savepoint stays when it is released | "the simulated server answers as PostgreSQL does" |
| S78 | `server_savepoint.zig` | a savepoint is gone after the way back to it | "the simulated server answers as PostgreSQL does" |
| S79 | `server_savepoint.zig` | the way back keeps what ran behind the savepoint | "the simulated server answers as PostgreSQL does" |
| S80 | `server_savepoint.zig` | a transaction that failed stays so after the way back | "the simulated server answers as PostgreSQL does" |
| S81 | `server_run.zig` | a transaction that failed takes a new savepoint | "the simulated server answers as PostgreSQL does" |
| S82 | `server_run.zig` | a transaction that failed refuses the way back | "the simulated server answers as PostgreSQL does" |
| S83 | `server_run.zig` | the savepoints of a transaction stay for the next one | "the simulated server answers as PostgreSQL does" |
| S84 | `server_run.zig` | a transaction that failed refuses a way back that needs some time | "no cancel hits the way back" |
| S85 | `change_message.zig` | the text of a number has its bytes in the wrong order | "wire reads each message of a replication" |

## scram

Run on 2026-12-22, with `zig build test-scram`, and L21 to L26 with `zig build test-connection_test`. L27 to L32
were run on 2026-12-23. Each one was caught.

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
| L25 | `connection.zig` | a message of the login that has no space is lost | "a login is bound over TLS, and an output with little space changes nothing" |
| L26 | `session_start.zig` | a server that asks for the password in cleartext gets no answer | "a server that proves nothing starts no session, and gets no request" |
| L27 | `stored_password.zig` | the text has the client's key, and not its hash | "the text is the one that another implementation of RFC 5802 makes" |
| L28 | `stored_password.zig` | the two keys of the text are the same one | "the text is the one that another implementation of RFC 5802 makes" |
| L29 | `stored_password.zig` | a count under 4,096 is taken | "a password or a count that no login can use is refused" |
| L30 | `stored_password.zig` | a count over 100,000 is taken | "a password or a count that no login can use is refused" |
| L31 | `stored_password.zig` | an empty password is taken | "a password or a count that no login can use is refused" |
| L32 | `stored_password.zig` | a password outside ASCII is taken | "a password or a count that no login can use is refused" |

## tls

Run on 2026-12-23, and T36 to T44 on 2026-12-24, with `zig build test-tls`, `zig build test-connection` and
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
| T11 | `session.zig` | the server does not learn why its certificate is refused | "a certificate starts a session only when it is right in each way" |
| T12 | `session.zig` | the server's last record does not end the stream | "the server's last record ends the session while the stream is open" |
| T13 | `connection_tls.zig` | bytes behind the answer to the request for TLS are read as messages | "a server that does not take TLS gets nothing more, and its text stays unknown" |
| T14 | `connection_tls.zig` | the client goes on in cleartext when the server has no TLS | "a server that does not take TLS gets nothing more, and its text stays unknown" |
| T15 | `connection_tls.zig` | the login does not know that it goes over TLS | "a login over TLS is bound to the certificate" |
| T16 | `connection_tls.zig` | the client answers a server with no space for the answer | "a session starts with each kind of server, and direct TLS needs the name of the protocol" |
| T17 | `connection_tls.zig` | the program does not learn why the server was refused | "a certificate starts a session only when it is right in each way" |
| T18 | `connection_tls.zig` | the rest of a request goes out after the close | "an output that holds one statement at a time changes nothing" |
| T19 | `connection_tls.zig` | the server does not learn that the client goes | "a connection that closes says so to the server" |
| T20 | `connection_tls.zig` | the messages that wait go out after the close | "a request that did not go out does not follow the close" |
| T21 | `connection_tls.zig` | a record that was changed counts as the end of the stream | "a byte over TLS that changed on its way ends the session, and gives the program nothing false" |
| T22 | `input.zig` | more than one byte is read as the answer to the request for TLS | "one byte answers the request for TLS" |
| T23 | `input.zig` | a record has no space behind the part of a message | "the records follow the messages, and what is left moves to the start" |
| T24 | `input.zig` | the part of a record is lost when the messages move | "the records follow the messages, and what is left moves to the start" |
| T25 | `output.zig` | dropped messages count as written | "the output counts what it gave, and starts again when it is empty" |
| T26 | `output.zig` | messages that wait move without their bytes | "the output counts what it gave, and starts again when it is empty" |
| T27 | `output.zig` | a byte counts as given before it is | "the output counts what it gave, and starts again when it is empty" |
| T28 | `connection.zig` | bytes that come after the server's last record stop the program | "the server's last record ends the session while the stream is open" |
| T29 | `connection.zig` | a request goes out after the close | "nothing follows bytes that the socket has not taken" |
| T30 | `connection_receive.zig` | a row that is too long is kept when it came in one record | "each scenario comes to the same end over TLS as in cleartext" |
| T31 | `connection.zig` | a request says that the server broke the protocol when the TLS session failed | "a byte over TLS that changed on its way ends the session, and gives the program nothing false" |
| T32 | `session_start.zig` | the startup message goes out twice | "each scenario comes to the same end over TLS as in cleartext" |
| T33 | `connection_tls.zig` | an output that has no space for a handshake is taken | "TLS needs an output with space for its first message, and texts that hold no zero byte" |
| T34 | `connection.zig` | the client sends Terminate in the middle of a request | "a request that did not go out does not follow the close" |
| T35 | `connection_tls.zig` | a stream that ends during the handshake keeps the connection open | "a session over TLS that is cut or ended at each byte comes to the same end or says nothing false" |
| T36 | `client_certificate.zig` | a new certificate leaves the key of the one before | "a certificate goes with its own key, and an error leaves no key" |
| T37 | `client_certificate.zig` | a wipe leaves an RSA key | "a certificate goes with its own key, and an error leaves no key" |
| T38 | `client_certificate.zig` | a wipe leaves a P-256 key | "a certificate goes with its own key, and an error leaves no key" |
| T39 | `client_certificate.zig` | an RSA key is refused | "a client logs in with its certificate, and the server says why it refuses one" |
| T40 | `session.zig` | a session that shows a certificate says that it needs no more output | "a client with a certificate needs an output that holds it" |
| T41 | `session.zig` | the records that show a certificate are not written | "a client logs in with its certificate, and the server says why it refuses one" |
| T42 | `limits.zig` | a client shows three certificates at most | "the most certificates of the most bytes log in, and more are refused" |
| T43 | `limits.zig` | the certificates of a client have one byte less | "the most certificates of the most bytes log in, and more are refused" |
| T44 | `client_certificate.zig` | a client shows its own certificate alone, without the one that signed it | "a client logs in with its certificate, and the server says why it refuses one" |

## connection

Run on 2026-12-22, with `zig build test-connection` and `zig build test-connection_test`, and N142 to N258 on
2026-12-24. Each one was caught. Where several tests fail, the table names one. N187, N189 and N207 fail in
`zig build test-pool_test`.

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
| N16 | `connection_send.zig` | a request that waited is not planned again | "a request that waits for the statements of another does not prepare them again" |
| N17 | `connection.zig` | the input moves while the program reads its rows | "each scenario comes to what it expects" |
| N18 | `connection_receive.zig` | a request stays open when its connection ends | "a stream from the server is cut and ended at each byte" |
| N19 | `connection_receive.zig` | a request that waits for one that failed is never written | "each scenario comes to what it expects" |
| N20 | `connection_receive.zig` | a statement that the server lost is not prepared again | "a statement that the server lost is prepared again, and one that failed is not" |
| N21 | `connection_receive.zig` | a FATAL error counts as an ERROR, so the request says `not_committed` | "each scenario comes to what it expects" |
| N22 | `connection_receive.zig` | a warning is dropped | "each scenario comes to what it expects" |
| N23 | `connection_receive.zig` | a row with more columns than the statement reaches the program | "each scenario comes to what it expects" |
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
| N34 | `connection.zig` | a new transaction keeps the mark of a statement that did not run | "each scenario comes to what it expects" |
| N35 | `connection.zig` | a new transaction keeps the mark of a BEGIN that failed | "each scenario comes to what it expects" |
| N36 | `connection.zig` | a CancelRequest that went out is not noted | "a cancel names the session, and its connection ends when the server ends it" |
| N37 | `connection.zig` | a CancelRequest counts as sent before the TLS session starts | "a cancel names the session, and its connection ends when the server ends it" |
| N38 | `connection.zig` | a commit that rolled back has no cause | "each scenario comes to what it expects" |
| N39 | `connection.zig` | a commit with no transaction says `committed` | "each scenario comes to what it expects" |
| N40 | `connection.zig` | the warning of one request appears at the next one | "each scenario comes to what it expects" |
| N41 | `connection.zig` | a commit that rolls back is `unknown` at a loss | "a commit that can only roll back is never unknown" |
| N42 | `connection.zig` | a commit with no transaction is `unknown` at a loss | "each scenario comes to what it expects" |
| N43 | `connection.zig` | a statement is `unknown` at a loss when its transaction can only roll back | "a statement is never unknown when the end of its transaction can only roll back" |
| N44 | `connection.zig` | a transaction commits without a statement that did not run | "each scenario comes to what it expects" |
| N45 | `connection.zig` | a statement that went out ends as one that did not run | "no program learns something false, and each request ends" |
| N46 | `connection.zig` | a commit after a statement that did not run never ends | "each scenario comes to what it expects" |
| N47 | `connection.zig` | a statement goes out after one that did not run | "each scenario comes to what it expects" |
| N48 | `connection.zig` | what waits behind a statement that did not run stays there | "each scenario comes to what it expects" |
| N49 | `connection_receive.zig` | a wrong type does not stop the commit | "each scenario comes to what it expects" |
| N50 | `connection_receive.zig` | a BEGIN that failed is not noted | "each scenario comes to what it expects" |
| N51 | `connection_receive.zig` | a statement goes out after a BEGIN that failed | "each scenario comes to what it expects" |
| N52 | `connection_receive.zig` | a statement of a bundle loses its warning | "each scenario comes to what it expects" |
| N53 | `progress.zig` | the cause of a wrong type is about the last statement of a bundle | "each scenario comes to what it expects" |
| N54 | `progress.zig` | the last wrong type of a bundle is the one that counts | "each scenario comes to what it expects" |
| N55 | `progress.zig` | a statement of a bundle has no end of its own | "each scenario comes to what it expects" |
| N56 | `progress.zig` | the end of a statement of a bundle names the next one | "each scenario comes to what it expects" |
| N57 | `progress.zig` | the cause of one statement of a bundle appears at the next one | "each scenario comes to what it expects" |
| N58 | `progress.zig` | the rows of one statement of a bundle count for the next one | "each scenario comes to what it expects" |
| N59 | `progress.zig` | a transaction that failed counts as none | "each scenario comes to what it expects" |
| N60 | `progress.zig` | a transaction that never started counts as one | "each scenario comes to what it expects" |
| N61 | `session_start.zig` | the connection for a cancel sends a startup message | "a cancel names the session, and its connection ends when the server ends it" |
| N62 | `write_cursor.zig` | a commit that must roll back sends COMMIT | "each scenario comes to what it expects" |
| N63 | `connection.zig` | a cause is always about the first statement of a bundle | "each scenario comes to what it expects" |
| N64 | `connection.zig` | a statement goes out behind a BEGIN with no answer yet | "each scenario comes to what it expects" |
| N65 | `connection.zig` | a statement that must not run never ends | "each scenario comes to what it expects" |
| N66 | `input.zig` | a connection that runs nothing does not learn that the stream ended | "pool_connect_test.test.the server ends an idle connection, and the pool makes another one" |
| N67 | `input.zig` | a connection that runs nothing does not receive a record | "the server's last record ends the session while the stream is open" |
| N68 | `input.zig` | a connection that runs nothing does not receive a message | "a connection that runs nothing reads from the server while the stream is open" |
| N69 | `connection.zig` | a connection with no bytes says nothing of its requests | "each scenario comes to what it expects" |
| N70 | `connection.zig` | a busy connection with no bytes does not end a statement that must not run | "each scenario comes to what it expects" |
| N71 | `connection.zig` | a connection that closed with no bytes gives no end | "no program learns something false, and each request ends" |
| N72 | `copy_writer.zig` | each message of a load starts with the header of the binary format | "the header comes before the first row, and the trailer behind the last one" |
| N73 | `copy_writer.zig` | the binary format has no end | "the header comes before the first row, and the trailer behind the last one" |
| N74 | `copy_writer.zig` | the writer takes the rows of another load | "the header comes before the first row, and the trailer behind the last one" |
| N75 | `copy_writer.zig` | a row that is too long waits for the next event | "a row that is too long for one buffer is too long for each" |
| N76 | `copy_writer.zig` | a writer with nothing sends an empty message | "a load with no row is whole, and a writer with nothing sends nothing" |
| N77 | `copy_writer.zig` | no Sync goes out behind the end of the data | "the header comes before the first row, and the trailer behind the last one" |
| N78 | `copy_writer.zig` | the rows leave no place for the end of the data | "a row that is too long for one buffer is too long for each" |
| N79 | `copy_writer.zig` | a writer that the program left empty comes again at once | "a program that writes nothing gets the writer again after `more`" |
| N80 | `connection_copy.zig` | the writer comes before the socket has taken what came before | "no program learns something false, and each request ends" |
| N81 | `connection_copy.zig` | a stopped COPY keeps its writer | "no program learns something false, and each request ends" |
| N82 | `connection_copy.zig` | a stopped COPY sends no CopyFail | "a program that stops a COPY keeps nothing of it, and its connection goes on" |
| N83 | `progress_copy.zig` | a Sync goes out behind the Execute of a COPY | "each scenario comes to what it expects" |
| N84 | `progress_copy.zig` | no Sync goes out behind an error of a COPY | "each scenario comes to what it expects" |
| N85 | `progress_copy.zig` | a COPY that was stopped early still gives its data | "each scenario comes to what it expects" |
| N86 | `progress_copy.zig` | a load with wrong types still gives its rows | "each scenario comes to what it expects" |
| N87 | `progress_copy.zig` | a stop that comes before the server asks for the data is forgotten | "no program learns something false, and each request ends" |
| N88 | `progress.zig` | the server's error hides that the types of a load are wrong | "each scenario comes to what it expects" |
| N89 | `connection.zig` | a load with wrong types shows the error of its own refusal | "each scenario comes to what it expects" |
| N90 | `connection_receive.zig` | a load goes on in the text format | "a load goes on only in the binary format, with each of its columns" |
| N91 | `progress_copy.zig` | data that is too long is no failure | "each scenario comes to what it expects" |
| N92 | `progress_copy.zig` | data still comes to the program after a part of it was dropped | "each scenario comes to what it expects" |
| N93 | `write_cursor.zig` | a COPY sends no Flush | "each scenario comes to what it expects" |
| N94 | `write_cursor.zig` | a load does not ask for the types of its columns | "each scenario comes to what it expects" |
| N95 | `progress_copy.zig` | a load ends with no data | "a message that the state does not allow breaks the protocol" |
| N96 | `progress_copy.zig` | a load can give data of the server | "a message that the state does not allow breaks the protocol" |
| N97 | `progress_copy.zig` | a request has two COPYs | "a message that the state does not allow breaks the protocol" |
| N98 | `connection.zig` | a writer that the program left empty comes again in the next event | "a program that has its data late changes nothing" |
| N99 | `connection.zig` | a connection with no bytes gives no writer | "`copy_writable` comes again and again with no word of the program" |
| N100 | `connection.zig` | a connection that closed keeps its writer | "a `copy_writable` that the program did not take is gone when the request is stopped or the pool closes" |
| N101 | `connection_receive.zig` | the Sync of a COPY waits for the next write | "a load, a COPY of text and a COPY to the program" |
| N102 | `connection_copy.zig` | the last byte of a COPY is not noted | "no program learns something false, and each request ends" |
| N103 | `copy_writer.zig` | a writer with nothing counts as the start of the binary format | "a load with no row is whole, and a writer with nothing sends nothing" |
| N104 | `copy_writer.zig` | a load with no row sends no data | "a load with no row is whole, and a writer with nothing sends nothing" |
| N105 | `connection_receive.zig` | a notification can come before the login | "a notification before the login breaks the protocol" |
| N106 | `connection_receive.zig` | each connection receives notifications | "messages that the program did not ask for change nothing" |
| N107 | `connection_receive.zig` | the socket writes over a notification that the program reads | "a session receives each NOTIFY that commits while it listens" |
| N108 | `connection_receive.zig` | a notification can come before the start of the session | "a session learns nothing before it starts" |
| N109 | `connection_receive.zig` | a session gives the messages of the server to a program that did not ask for them | "each scenario comes to what it expects" |
| N110 | `connection_receive.zig` | the socket writes over a message that the program reads | "a stream with notices is cut and ended at each byte" |
| N111 | `connection_receive.zig` | a message that comes before the login is dropped | "a notice has the server's own words, also before the login" |
| N112 | `session_start.zig` | a token goes out as a password | "a server takes a token and a password that go to it as they are" |
| N113 | `session_start.zig` | a token goes to a server that asks for a password | "a token goes to no server that asks for something else or asks for nothing" |
| N114 | `session_start.zig` | a server that asks a second time has taken the token | "a token goes to no server that asks for something else or asks for nothing" |
| N115 | `session_start.zig` | what the server says of the token it wants is dropped | "a server refuses a token and says which one it wants, and it refuses a password" |
| N116 | `session_start.zig` | a refused token gets no answer | "a server refuses a token and says which one it wants, and it refuses a password" |
| N117 | `session_start.zig` | the client forgets that its token was refused | "a token goes to no server that asks for something else or asks for nothing" |
| N118 | `session_start.zig` | a password goes out for each request but `AuthenticationOk` | "a token goes to no server that asks for something else or asks for nothing" |
| N119 | `session_start.zig` | each message after the password starts the session | "a token goes to no server that asks for something else or asks for nothing" |
| N120 | `session_start.zig` | a token that went out is not said to be shown | "a token that the server refuses is asked for again after the backoff" |
| N121 | `session_start.zig` | the server's words on the token are cut in a character | "a demand that is too long is cut at a whole character" |
| N122 | `connection_send.zig` | a request for the position does not run after a statement of the transaction fails | "each scenario comes to what it expects" |
| N123 | `connection_end.zig` | a request for the position keeps the cause of the lost connection for itself | "the cause of a lost connection goes to the statement behind the request that reads the position" |
| N124 | `connection_end.zig` | a commit counts only when it is the last request | "a stream from the server is cut and ended at each byte" |
| N125 | `connection.zig` | a request for the position counts as the start of a new transaction | "a request that reads the position does not bring back a transaction that cannot commit" |
| N126 | `connection_receive.zig` | a row with fewer columns than the statement reaches the program | "each scenario comes to what it expects" |
| N127 | `connection_receive.zig` | a row can come when nothing runs | "a connection that has run nothing takes no row" |
| N128 | `connection_receive.zig` | a row that nobody reads stays in the input | "each scenario comes to what it expects" |
| N129 | `connection_receive.zig` | a message that has no body can have one | "a message that has no body is wrong with one" |
| N130 | `connection_send.zig` | a request that waited goes out with its first plan | "each scenario comes to what it expects" |
| N131 | `connection_send.zig` | a COPY that is refused is not refused at once | "each scenario comes to what it expects" |
| N132 | `write_cursor.zig` | two statements have one name | "each scenario comes to what it expects" |
| N133 | `server_error.zig` | the address of an error leads to the error before it | "each scenario comes to what it expects" |
| N134 | `rows.zig` | a row can have another count of columns than the statement | "each scenario comes to what it expects" |
| N135 | `rows.zig` | a row whose values are not exactly its bytes is right | "a row that breaks the protocol ends the session, whether or not the program reads it" |
| N136 | `rows.zig` | the connection does not learn of a broken row | "each scenario comes to what it expects" |
| N137 | `connection.zig` | the rows that the program did not read are not checked | "each scenario comes to what it expects" |
| N138 | `connection.zig` | a broken row does not end the session | "each scenario comes to what it expects" |
| N139 | `connection_receive.zig` | a first row with no count of columns stays in the input | "a row that breaks the protocol ends the session, whether or not the program reads it" |
| N140 | `connection_receive.zig` | a row that nobody gets is not checked | "a row that nobody gets must be right too" |
| N141 | `connection_receive.zig` | a row that nobody gets can have another count of columns | "a row that nobody gets must be right too" |
| N142 | `change.zig` | `is_stored` compares with the start of the transaction, and not with its end | "a transaction that starts where the last one ended is a new one" |
| N143 | `change.zig` | the key of an update is always that of the new row | "a long value that did not change comes from the old row, when the server sends that" |
| N144 | `change.zig` | `old` gives the key as a whole row | "a long value that did not change comes from the old row, when the server sends that" |
| N145 | `change.zig` | a change gives the row of any table | "an insert has a new row and a key, and no old row" |
| N146 | `change.zig` | a long value that did not change is never taken from the old row | "a long value that did not change comes from the old row, when the server sends that" |
| N147 | `change.zig` | a field whose column is before the last one is read from the place after that | "an insert has a new row and a key, and no old row" |
| N148 | `change.zig` | a truncate is of each table of the program | "a truncate is of each table that it names, and has no row" |
| N149 | `change.zig` | `old` gives nothing for an insert, and no error | "an insert has a new row and a key, and no old row" |
| N150 | `replication_table.zig` | a field of the key can be a column that is no key | "a table of another form is refused" |
| N151 | `replication_table.zig` | a column can have any type | "a table of another form is refused" |
| N152 | `replication_table.zig` | the key of the program can lack a column of the server's key | "a table of another form is refused" |
| N153 | `replication_table.zig` | a table with `REPLICA IDENTITY FULL` needs each column in the key | "a table of another form is refused" |
| N154 | `replication_table.zig` | a table of another schema is the one of the program | "each field has its place, and a column that the program does not name has none" |
| N155 | `replication_answer.zig` | a slot that the server lost is a good one | "a server says what it has of the slot" |
| N156 | `replication_answer.zig` | the setting -1 is a limit | "a server says what it has of the slot" |
| N157 | `replication_answer.zig` | a slot whose row has no name is a slot | "a server says what it has of the slot" |
| N158 | `replication_answer.zig` | a history says nothing of an older timeline | "a history says where each timeline ended" |
| N159 | `replication_answer.zig` | the limit is a count of megabytes | "a server says what it has of the slot" |
| N160 | `replication_command.zig` | a backslash in a text is not doubled | "a name cannot end the text that holds it" |
| N161 | `replication_command.zig` | a name in a list can end the list with `'` | "a name cannot end the text that holds it" |
| N162 | `replication_command.zig` | a command with no space leaves its first bytes | "the longest command has its limit, and one with no space writes nothing" |
| N163 | `replication_place.zig` | a quiet log is confirmed before the commits are | "a quiet log is confirmed only when each commit is" |
| N164 | `replication_place.zig` | a quiet log is never confirmed | "a quiet log is confirmed only when each commit is" |
| N165 | `replication_place.zig` | the program confirms a position that did not come | "a program confirms what came, and an earlier position changes nothing" |
| N166 | `replication_place.zig` | an earlier position moves the place back | "a program confirms what came, and an earlier position changes nothing" |
| N167 | `replication_place.zig` | a later session takes a slot that somebody made again | "a slot that somebody made again is refused, but not by the first session" |
| N168 | `replication_place.zig` | the first session needs a slot that it knows | "a slot that somebody made again is refused, but not by the first session" |
| N169 | `replication_place.zig` | a slot is compared with what the client would say, and not with what it said | "a slot that somebody made again is refused, but not by the first session" |
| N170 | `replication_place.zig` | a server whose log is too short is taken | "a server that lacks a commit is refused, and one that lacks only quiet log is not" |
| N171 | `replication_place.zig` | a server whose log took another way is taken | "a server that lacks a commit is refused, and one that lacks only quiet log is not" |
| N172 | `replication_place.zig` | the end of an old primary counts for its standby | "a server that lacks a commit is refused, and one that lacks only quiet log is not" |
| N173 | `replication_place.zig` | the client forgets where the slot was at the start | "a slot that somebody made again is refused, but not by the first session" |
| N174 | `replication_place.zig` | the client forgets what it said | "a slot is the same one when a commit came after the client confirmed a quiet log" |
| N175 | `replication.zig` | a new session keeps the tables that the last one described | "a change is of a table that this session described, and has its columns" |
| N176 | `replication.zig` | a slot that another session has ends the replication | "a slot that another session uses is asked for again" |
| N177 | `replication.zig` | an error that can pass ends the replication | "an error that can pass does not end a replication" |
| N178 | `replication.zig` | another server takes the place of the first one | "a slot that is gone, dropped or made again ends the replication, and so does another server" |
| N179 | `replication.zig` | a slot that was never used is a good one | "a slot that is gone, dropped or made again ends the replication, and so does another server" |
| N180 | `replication.zig` | a slot that the server lost starts | "a slot that is gone, dropped or made again ends the replication, and so does another server" |
| N181 | `replication.zig` | a server with no limit starts | "a replication needs a limit of the log and a publication" |
| N182 | `replication.zig` | the option for a server with no limit does nothing | "a replication needs a limit of the log and a publication" |
| N183 | `replication.zig` | a server without the publication starts | "a replication needs a limit of the log and a publication" |
| N184 | `replication.zig` | a new timeline needs no look at the history | "a replication goes on from a standby that has each commit of the program" |
| N185 | `replication.zig` | an older timeline starts without a look at the history | "a slot that is gone, dropped or made again ends the replication, and so does another server" |
| N186 | `replication.zig` | `kept_bytes` counts from what the client would say | "a server keeps its log for a program that confirms nothing" |
| N187 | `replication.zig` | a server that said something once is received for ever | "a server that says nothing for too long is lost, and one with a slow program is not" |
| N188 | `replication.zig` | a status goes out before the changes start | "a session tells no place before the server has started to send" |
| N189 | `replication.zig` | a status that asks for an answer becomes one that does not | "the connection opens with `replicate`, and the other requests go on" |
| N190 | `replication.zig` | a new session goes on in the transaction of the last one | "a replication that is cut or lost at any byte misses no change" |
| N191 | `replication_stream.zig` | a change can come outside a transaction | "a change comes in a transaction, and a transaction in no other one" |
| N192 | `replication_stream.zig` | a transaction can start in another one | "a change comes in a transaction, and a transaction in no other one" |
| N193 | `replication_stream.zig` | a server that asks for an answer gets none | "a client answers at once a server that asks whether it is there" |
| N194 | `replication_stream.zig` | the client does not note how far the server is | "a program gets each change once, and the server can drop its whole log" |
| N195 | `replication_stream.zig` | the client does not note the end of a commit | "a program gets each change once, and the server can drop its whole log" |
| N196 | `replication_stream.zig` | a table of another form is taken | "a table that the program does not know, or knows in another form, ends the replication" |
| N197 | `replication_stream.zig` | a change of a table that the program does not list is passed over | "a table that the program does not know, or knows in another form, ends the replication" |
| N198 | `replication_stream.zig` | a new row can have another count of columns | "a change is of a table that this session described, and has its columns" |
| N199 | `replication_stream.zig` | an old row can have another count of columns | "a change is of a table that this session described, and has its columns" |
| N200 | `replication_stream.zig` | a truncate can name a table that nobody described | "a change is of a table that this session described, and has its columns" |
| N201 | `replication_stream.zig` | the name of a table has no limit | "the name of a table that the program does not list has a limit" |
| N202 | `replication_stream.zig` | a change can come before the changes start | "a change comes in a transaction, and a transaction in no other one" |
| N203 | `connection_replication.zig` | a status goes out while the socket is busy | "the places that a program confirms while the socket is busy go out as one" |
| N204 | `connection_replication.zig` | a copy can end that did not start | "a server ends no copy that it did not start" |
| N205 | `connection_replication.zig` | the bytes of a change stay in the input | "a program gets each change once, and the server can drop its whole log" |
| N206 | `connection_replication.zig` | a change that is too long says nothing of its cause | "a change that is longer than the input ends the replication" |
| N207 | `connection_replication.zig` | each error of a login can end the replication | "a password that the server does not take yet ends no replication" |
| N208 | `connection_replication.zig` | a user without the right to replicate asks for ever | "the server says itself what it does not allow" |
| N209 | `connection_replication.zig` | a change from before the publication is passed over | "no change is passed over when the publication is younger than the slot" |
| N210 | `connection_replication.zig` | each warning ends the replication | "a notice, a warning or a setting can come between two changes" |
| N211 | `connection_replication.zig` | the last words of a session do not say how far the program is | "a client that leaves tells the server of a quiet log" |
| N212 | `connection_replication.zig` | an old server without the publication gives its own error | "no change is passed over when the publication is younger than the slot" |
| N213 | `connection_plain.zig` | a statement of a transaction goes out by the short way | "the short way refuses each other request, and writes nothing" |
| N214 | `connection_plain.zig` | two statements go out by the short way | "the short way refuses each other request, and writes nothing" |
| N215 | `connection_plain.zig` | a statement that is not prepared goes out by the short way | "the short way refuses each other request, and writes nothing" |
| N216 | `connection_plain.zig` | a statement goes out while the server still waits for the refusal of a COPY | "the short way refuses each other request, and writes nothing" |
| N217 | `connection_plain.zig` | a failed transaction before it fails the next request | "a statement alone goes out by the short way as by the general one" |
| N218 | `connection_plain.zig` | a transaction that the server lost is still lost at the next request | "a statement alone goes out by the short way as by the general one" |
| N219 | `connection_plain.zig` | the bytes of a row that is too long are read as messages | "what is in a row that is too long is no message, whatever it looks like" |
| N220 | `connection_plain.zig` | messages are read before the end of a statement that will not go out | "a statement that will not go out ends before the connection reads" |
| N221 | `connection_plain.zig` | BindComplete can have a body | "an answer to a statement that has an unusual end says what is true" |
| N222 | `connection_plain.zig` | the short way takes a ROLLBACK as any other command | "an answer to a statement that has an unusual end says what is true" |
| N223 | `progress_plain.zig` | a request with an error gets its rows | "a row that nobody gets must be right too" |
| N224 | `progress_plain.zig` | a statement that leaves a transaction open has committed | "an answer to a statement that has an unusual end says what is true" |
| N225 | `progress_plain.zig` | the end of a request that failed has no cause | "a stream from the server is cut and ended at each byte" |
| N226 | `input.zig` | the start of a TLS record is dropped with the last message | "a session starts with each kind of server, and direct TLS needs the name of the protocol" |
| N227 | `connection_plain.zig` | the messages before the rows stay in the input | "each scenario comes to what it expects" |
| N228 | `session_start.zig` | a timeout of zero goes out | "the startup message has the settings of the program, and no timeout of zero" |
| N229 | `session_start.zig` | the settings of the program are left out | "the startup message has the settings of the program, and no timeout of zero" |
| N230 | `session_start.zig` | the options for the server are left out | "the startup message has the settings of the program, and no timeout of zero" |
| N231 | `connection_description.zig` | a composite type can have fewer attributes than the struct | "each scenario comes to what it expects" |
| N232 | `connection_description.zig` | the names of the attributes are not compared | "each scenario comes to what it expects" |
| N233 | `connection_description.zig` | the types of the attributes are not compared | "each scenario comes to what it expects" |
| N234 | `connection_description.zig` | a composite type can have more attributes than the struct | "each scenario comes to what it expects" |
| N235 | `connection_description.zig` | the query with the names can have a parameter | "each scenario comes to what it expects" |
| N236 | `progress.zig` | the machine forgets that the query with the names had a parameter | "each scenario comes to what it expects" |
| N237 | `progress_describe.zig` | the columns of that query make its parameters right | "each scenario comes to what it expects" |
| N238 | `progress_describe.zig` | a statement after one with wrong names has wrong names too | "the types that a statement names come before the statement, and a wrong one keeps it from running" |
| N239 | `progress_describe.zig` | only the first statement of a batch can name types | "each scenario comes to what it expects" |
| N240 | `progress.zig` | a statement whose names are wrong is prepared | "the types that a statement names come before the statement, and a wrong one keeps it from running" |
| N241 | `write_cursor.zig` | a statement does not ask for the types that it names | "a request is the same however little the output holds, and the server describes a statement first" |
| N242 | `write_cursor.zig` | a load does not ask for the types that it names | "each scenario comes to what it expects" |
| N243 | `write_cursor.zig` | the query with the names stays when the statement does not fit | "a request is the same however little the output holds, and the server describes a statement first" |
| N244 | `connection_tls.zig` | a login with a certificate starts with an output that is too short | "a client with a certificate needs an output that holds it" |
| N245 | `connection_tls.zig` | a handshake goes on while the output does not hold the certificate | "a client with a certificate needs an output that holds it" |
| N246 | `progress_transaction.zig` | an end says that each savepoint ran as soon as BEGIN did | "an end says which of BEGIN and of the savepoints did not run" |
| N247 | `progress_transaction.zig` | the way back takes any command as its answer | "a message that the state does not allow breaks the protocol" |
| N248 | `progress_transaction.zig` | the way back ends before the savepoint is gone | "each end that the server states has its outcome" |
| N249 | `progress.zig` | the way back leaves no transaction open | "each end that the server states has its outcome" |
| N250 | `progress.zig` | an end does not say which savepoints did not run | "an end says which of BEGIN and of the savepoints did not run" |
| N251 | `write_cursor.zig` | only the first of BEGIN and of the savepoints goes out | "a request is the same however little the output holds, and the server describes a statement first" |
| N252 | `request.zig` | BEGIN goes out in place of the first savepoint | "a request is the same however little the output holds, and the server describes a statement first" |
| N253 | `connection_receive.zig` | a transaction does not go on after the way back | "each scenario comes to what it expects" |
| N254 | `progress_transaction.zig` | the way back takes any command as its second answer | "a message that the state does not allow breaks the protocol" |
| N255 | `progress_transaction.zig` | the way back takes any command as its first answer | "a message that the state does not allow breaks the protocol" |
| N256 | `progress.zig` | the way back claims that something is in the transaction | "each end that the server states has its outcome" |
| N257 | `request.zig` | the savepoints of a request do not count as commands before its statements | "each scenario comes to what it expects" |
| N258 | `connection_receive.zig` | a transaction goes on after the way back, though the server said that it has none | "a server that has no transaction, and then goes back in it, commits nothing" |
| N259 | `replication.zig` | a program that lists no table gets the values in binary | "a program that lists no table learns each one from the server, and gets each value as a text" |
| N260 | `replication_stream.zig` | what the server says of a table does not reach a program that lists none | "a program that lists no table learns each one from the server, and gets each value as a text" |
| N261 | `replication.zig` | a lost answer to a new slot says that no slot is there | "the end of a session at any byte leaves no doubt that the client does not name" |
| N262 | `connection_replication.zig` | an error that undoes a new slot leaves it in doubt | "no slot is made on a server that could fill its disk, or without its publication" |
| N263 | `replication.zig` | a slot is made on a server with no limit of the log | "no slot is made on a server that could fill its disk, or without its publication" |
| N264 | `replication.zig` | a client goes on after the session of its snapshot is gone | "a snapshot is gone with its session" |
| N265 | `replication.zig` | the status says that the server keeps its whole log for a snapshot | "a program copies the tables at the place of the slot, and then gets each later change once" |
| N266 | `replication_answer.zig` | the name of a snapshot can hold a quote | "a server says where a new slot is, and names its snapshot" |
| N267 | `session_start.zig` | the settings of the program count more than those that trompa needs | "the startup message has the settings of the program before those that trompa needs, and no timeout of zero" |
| N268 | `replication.zig` | a slot that the server made stays in doubt | "a snapshot is gone with its session" |
| N269 | `replication_command.zig` | a new slot comes with no snapshot | "a replication starts behind what the program has stored" |
| N270 | `replication.zig` | a session that holds a snapshot sends its status, which drops the snapshot | "a server makes a slot at the end of its log, and holds the snapshot" |
| N271 | `replication.zig` | each error says that there is no new slot | "an error says that no slot is there only when it comes before the server keeps the slot" |

Rows N34 and later were run on 2026-12-23, for what the pool needs of a connection. N1 to N33 were run again
that day. N45, N66 and N71 need `zig build test-pool_test`, because only a pool makes such a request.

N259 to N271 were run on 2026-12-26, for tables known at run time and for a first copy. N265 needs `zig build
test-pool_test`, and N266, N267 and N269 need `zig build test-connection`.

N72 and later are of COPY. Those with a test of `copy_writable` or of a program that stops need `zig build
test-pool_test`, and so do N80, N81, N87 and N102.

## pool

Run on 2026-12-23, with `zig build test-pool` and `zig build test-pool_test`, Q323 to Q432 on 2026-12-24, Q433 to Q444
on 2026-12-25, and Q445 to Q451 on 2026-12-26. Each one was caught. Where several tests fail, the table names one.

| Id | File | Change | The test that fails |
| --- | --- | --- | --- |
| Q1 | `pool_submit.zig` | a pool that closed takes a request | "a request that the pool cannot take is refused at once" |
| Q2 | `pool_submit.zig` | SQL at run time can start or end a transaction | "a request that the pool cannot take is refused at once" |
| Q3 | `pool_submit.zig` | a transaction that has ended takes a statement | "a transaction commits its statements, which the program can send without a wait" |
| Q4 | `pool_submit.zig` | the commit of a transaction with a statement that never ran goes to the server as it is | "after a failure, a transaction takes no more statements" |
| Q5 | `pool_submit.zig` | the commit of a lost transaction does not fail | "no program learns something false, and each request ends" |
| Q6 | `pool_submit.zig` | a rollback leaves the statements that wait | "a rollback drops the statements that wait, and an abandon gives no event" |
| Q7 | `pool_submit.zig` | a rollback of a lost transaction fails | "the deadline of a transaction ends its statement that runs" |
| Q8 | `pool_submit.zig` | a transaction that ended by itself keeps its place in the queue | "no program learns something false, and each request ends" |
| Q9 | `pool_submit.zig` | a statement waits in a transaction that cannot commit | "no program learns something false, and each request ends" |
| Q10 | `pool_submit.zig` | `abandon` gives an event | "no program learns something false, and each request ends" |
| Q11 | `pool_submit.zig` | a transaction can be canceled by the handle of its end before that end | "a cancel of one statement ends its transaction" |
| Q12 | `pool_submit.zig` | `more` changes nothing | "a manual flow reads the next rows when the program asks for them" |
| Q13 | `pool_submit.zig` | `more` is lost while the program holds the rows | "a program can ask for the next rows before it lets go of the last ones" |
| Q14 | `pool_submit.zig` | the deadline of a request does not wake the pool | "no program learns something false, and each request ends" |
| Q15 | `pool_submit.zig` | the deadline of the end of a transaction does not wake the pool | "no program learns something false, and each request ends" |
| Q16 | `pool_work.zig` | a connection takes a request while its cancel is on its way | "no program learns something false, and each request ends" |
| Q17 | `pool_work.zig` | a connection takes a request while it waits for the end of a stopped one | "a commit does not follow a statement that the server may never end" |
| Q18 | `pool_work.zig` | a connection has no age | "no program learns something false, and each request ends" |
| Q19 | `pool_work.zig` | a connection that must go takes the next request | "no program learns something false, and each request ends" |
| Q20 | `pool_work.zig` | an idle connection sends no probe | "no program learns something false, and each request ends" |
| Q21 | `pool_work.zig` | a second bundle goes out before the first one has ended | "no program learns something false, and each request ends" |
| Q22 | `pool_work.zig` | the end of a transaction goes out before its statements | "no program learns something false, and each request ends" |
| Q23 | `pool_work.zig` | the connection does not learn that a statement never ran | "no program learns something false, and each request ends" |
| Q24 | `pool_work.zig` | each bundle of a transaction starts with BEGIN | "no program learns something false, and each request ends" |
| Q25 | `pool_work.zig` | the statements of a bundle have one end | "no program learns something false, and each request ends" |
| Q26 | `pool_work.zig` | a manual flow does not wait for `more` | "a manual flow reads the next rows when the program asks for them" |
| Q27 | `pool_work.zig` | an event replaces one that the program has not taken | "no program learns something false, and each request ends" |
| Q28 | `pool_work.zig` | rows that were dropped are not missed | "no program learns something false, and each request ends" |
| Q29 | `pool_work.zig` | the time limit of a probe stays after its answer | "an idle connection asks the server whether it is there" |
| Q30 | `pool_work.zig` | a commit that passed its deadline waits without a limit | "a late commit still ends in time when the statements before it end" |
| Q31 | `pool_work.zig` | the wait for a cancel goes on for a commit that nothing stopped | "a statement that ends before its cancel arrives leaves its commit alone" |
| Q32 | `pool_work.zig` | the statements that wait do not end when one before them fails | "after a failure, a transaction takes no more statements" |
| Q33 | `pool_work.zig` | a request that the program stopped does not say so | "what ends one statement ends those that went out with it" |
| Q34 | `pool_work.zig` | an error of the server hides behind the stop that came with it | "an error of the server says more than a cancel that came with it" |
| Q35 | `pool_work.zig` | a stopped request says `connection`, and not why it was stopped | "a statement with its commit behind it can still be canceled" |
| Q36 | `pool_work.zig` | `require = .any` closes the connection to a standby | "a primary that became a standby loses its connection" |
| Q37 | `pool_work.zig` | a write in a read-only transaction closes the connection | "a transaction that only reads says nothing of the server" |
| Q38 | `pool_stop.zig` | a connection waits for the answer to a cancel without a limit | "no program learns something false, and each request ends" |
| Q39 | `pool_stop.zig` | a statement that never ran does not stop the commit | "no program learns something false, and each request ends" |
| Q40 | `pool_stop.zig` | what stops one statement of a transaction leaves those sent with it | "a statement with its commit behind it can still be canceled" |
| Q41 | `pool_stop.zig` | the deadline of a transaction leaves its statement that runs | "the deadline of a transaction ends its statement that runs" |
| Q42 | `pool_stop.zig` | a transaction that passed its deadline is not rolled back | "no program learns something false, and each request ends" |
| Q43 | `pool_stop.zig` | a cancel starts when only the end of the transaction is left | "a commit is never canceled, and it can be unknown" |
| Q44 | `pool_stop.zig` | a second cancel starts the wait again | "no program learns something false, and each request ends" |
| Q45 | `pool_stop.zig` | a stopped request still gives the rows that wait | "no program learns something false, and each request ends" |
| Q46 | `pool_stop.zig` | a stop takes away the event that the program holds | "a pool closes a request that waits for its cancel, while the program keeps rows of it" |
| Q47 | `pool_stop.zig` | a stop takes away the last event of another request | "a cancel of the commit leaves the last event of a statement" |
| Q48 | `pool_stop.zig` | rows that a stop dropped are not missed | "a cancel drops rows that the program did not take, and the request says so" |
| Q49 | `pool_connect.zig` | each connection tries a server that is down | "after a failure one connection tries at a time" |
| Q50 | `pool_connect.zig` | a new try does not wait | "the server ends an idle connection, and the pool makes another one" |
| Q51 | `pool_connect.zig` | the second address of a name is not tried | "each address of a name gets a try" |
| Q52 | `pool_connect.zig` | an address that does not answer ends the try of its name | "each address of a name gets a try" |
| Q53 | `pool_connect.zig` | a login has no limit | "no program learns something false, and each request ends" |
| Q54 | `pool_connect.zig` | a standby is taken as a primary | "the pool goes to the next endpoint at once, and stays with the one that works" |
| Q55 | `pool_connect.zig` | a login keeps its handshake memory | "no program learns something false, and each request ends" |
| Q56 | `pool_connect.zig` | the pool does not wait after it lost a session | "the server ends an idle connection, and the pool makes another one" |
| Q57 | `pool_connect.zig` | a cancel that can still act leaves the connection that it names | "no program learns something false, and each request ends" |
| Q58 | `pool_connect.zig` | a connection stays busy after its cancel | "no program learns something false, and each request ends" |
| Q59 | `pool_connect.zig` | a cancel that nobody needs goes on | "a cancel that never asked leaves the connection to the next request" |
| Q60 | `pool_connect.zig` | a cancel that the server can have is cut off | "each session and each cancel uses TLS, and each has a handshake of its own" |
| Q61 | `pool_connect.zig` | a cancel goes to the first address of the name | "no program learns something false, and each request ends" |
| Q62 | `pool_connect.zig` | a pool that closes waits for `more` | "no program learns something false, and each request ends" |
| Q63 | `pool_connect.zig` | a cancel that fails counts as a server that fails | "the end of a cancel does not hide why the pool lacks a connection" |
| Q64 | `connection_slot.zig` | a connection closes before its last words are out | "each session sends Terminate before its socket closes" |
| Q65 | `connection_slot.zig` | the last words wait for the socket without a limit | "no program learns something false, and each request ends" |
| Q66 | `connection_slot.zig` | a send that failed counts as sent | "no program learns something false, and each request ends" |
| Q67 | `pool_state.zig` | `take` gives the event of the last connection first | "the events of two connections come in the order in which they happened" |
| Q68 | `pool_state.zig` | `take` gives the ends of waiting requests first | "a statement that fails ends its transaction, and the commit says so" |
| Q69 | `pool_state.zig` | a stopped request of a manual flow still waits for `more` | "a cancel ends a manual flow while the program reads its rows" |
| Q70 | `pool_state.zig` | `deadline` does not know of an event that waits | "no program learns something false, and each request ends" |
| Q71 | `connection_slot.zig` | the time for the last words does not start with the close | "an old connection leaves in time when the socket takes no bytes" |
| Q72 | `pool_state.zig` | the end of an abandoned transaction gives an event | "no program learns something false, and each request ends" |
| Q73 | `config.zig` | a wait can be zero | "a configuration that cannot work is refused" |
| Q74 | `config.zig` | an address needs no name for its certificate | "an endpoint that is an address must say the name of its certificate" |
| Q75 | `reconnect.zig` | one lost server counts once for each connection to it | "the wait doubles up to its bound, and a connection that works resets it" |
| Q76 | `reconnect.zig` | the pool waits before it tries the next endpoint | "each endpoint gets a try before the pool waits" |
| Q77 | `rows.zig` | a column can be read as another type | "a column of SQL that is known at run time is read by its index and its type" |
| Q78 | `rows.zig` | rows can be read as those of a statement with other SQL | "the rows of a statement read as its type, and as no other" |
| Q79 | `rows.zig` | rows can be read as those of a statement with other columns | "the rows of a statement read as its type, and as no other" |
| Q80 | `pool_connect.zig` | a cancel that never went out closes the connection that it names | "a cancel that never asked leaves the connection to the next request" |
| Q81 | `pool_connect.zig` | a cancel with no answer counts as one that is over | "each address of a name gets a try" |
| Q82 | `pool_state.zig` | `deadline` does not know of the next try | "no program learns something false, and each request ends" |
| Q83 | `pool_state.zig` | an old password stays in memory | "a new password is for the logins that come" |
| Q84 | `pool_connect.zig` | the last failure stays after a server took a session | "while no server works the pool waits longer each time, and a request keeps its place" |
| Q85 | `pool_work.zig` | a connection takes a request during its probe | "no program learns something false, and each request ends" |
| Q86 | `pool_work.zig` | a connection takes a request inside a transaction of another | "no program learns something false, and each request ends" |
| Q87 | `pool_work.zig` | a cancel starts for a request that has ended | "no program learns something false, and each request ends" |
| Q88 | `pool_work.zig` | a busy connection counts as idle since its start | "no program learns something false, and each request ends" |
| Q89 | `pool_state.zig` | `deadline` says "now" for the event that the program holds | "a manual flow reads the next rows when the program asks for them" |
| Q90 | `pool_stop.zig` | a connection that closes is closed again | "a pool closes a request that waits for its cancel, while the program keeps rows of it" |
| Q91 | `pool_connect.zig` | a cancel outlives its connection, and touches the next session there | "a connection that closed starts again while its cancel still waits" |
| Q92 | `pool_connect.zig` | a connection whose cancel outlives it never starts again | "no program learns something false, and each request ends" |
| Q93 | `pool_connect.zig` | the end of a cancel hides why the pool lacks a connection | "the end of a cancel does not hide why the pool lacks a connection" |
| Q94 | `pool_connect.zig` | two logins share one handshake memory | "no program learns something false, and each request ends" |
| Q95 | `pool_connect.zig` | a cancel shares the handshake memory of a login | "no program learns something false, and each request ends" |
| Q96 | `pool_stop.zig` | the last reason to stop a request replaces the first one | "the first reason to stop a request is the one that it gives" |
| Q97 | `pool_stop.zig` | a transaction that passed its deadline keeps its place in the queue | "no program learns something false, and each request ends" |
| Q98 | `pool_stop.zig` | the deadline of a lost transaction comes again | "a transaction says why it was lost, also after its deadline" |
| Q99 | `pool_stop.zig` | `deadline` does not know of the next deadline of a request | "no program learns something false, and each request ends" |
| Q100 | `pool_state.zig` | the events have no order | "a statement that fails ends its transaction, and the commit says so" |
| Q101 | `request_slot.zig` | an old handle names the next request in its slot | "each use of a slot has an id of its own" |
| Q102 | `pool_connect.zig` | one login too many runs at one time | "after a failure one connection tries at a time" |
| Q103 | `pool_state.zig` | the password stays in memory after the pool closed | "a new password is for the logins that come" |
| Q104 | `pool_state.zig` | the connections stay open after the pool closed | "no program learns something false, and each request ends" |
| Q105 | `pool_connect.zig` | a connection of a closing pool tries its next address | "a pool that closes tries no other address" |
| Q106 | `connection_slot.zig` | a cancel whose stream failed counts as one that is over | "a connection whose cancel can still act runs nothing more" |
| Q107 | `rows.zig` | the address of an empty list of columns says whose the rows are | "the rows of a statement with no column read as its type" |
| Q108 | `connections.zig` | `turn` does not look at a connection that changed | "no program learns something false, and each request ends" |
| Q109 | `connections.zig` | `take` does not read a connection that changed | "no program learns something false, and each request ends" |
| Q110 | `connections.zig` | a connection is read once, also when its server sent more | "a connection that still has bytes to read is read again" |
| Q111 | `pool_submit.zig` | `turn` does not look at the connection of a transaction with a new statement | "no program learns something false, and each request ends" |
| Q112 | `pool_submit.zig` | `turn` does not look at the connection of a transaction that ends | "no program learns something false, and each request ends" |
| Q113 | `pool_stop.zig` | `turn` does not look at the connection of a transaction that was stopped | "the end of a transaction goes out as soon as no statement waits before it" |
| Q114 | `pool_state.zig` | an open transaction with no statement is a request that goes on | "a transaction commits its statements, which the program can send without a wait" |
| Q115 | `pool_state.zig` | a request in the queue does not go on | "a transaction commits its statements, which the program can send without a wait" |
| Q116 | `pool_state.zig` | a rollback does not go on | "a rollback drops the statements that wait, and an abandon gives no event" |
| Q117 | `pool_state.zig` | a request that went out does not go on | "a program can ask for the next rows before it lets go of the last ones" |
| Q118 | `connection_url.zig` | the user can hold a slash | "a text that is no such URL is refused" |
| Q119 | `connection_url.zig` | a URL has one host fewer than a pool takes | "a URL can have several hosts, and an address of IPv6 is in brackets" |
| Q120 | `connection_url.zig` | a setting without a value is passed over | "a text that is no such URL is refused" |
| Q121 | `connection_url.zig` | a setting that trompa does not have is passed over | "a text that is no such URL is refused" |
| Q122 | `connection_url.zig` | the timeout counts nanoseconds | "a URL with each part gives a configuration" |
| Q123 | `connection_url.zig` | `sslmode=verify-ca` gives cleartext | "only the word disable gives cleartext" |
| Q124 | `connection_url.zig` | `sslmode=prefer` is taken | "only the word disable gives cleartext" |
| Q125 | `connection_url.zig` | a URL with no anchor gives cleartext | "a URL with each part gives a configuration" |
| Q126 | `connection_url.zig` | a URL without a password sends the user as the password | "what a URL leaves out has the default of a configuration" |
| Q127 | `connection_url.zig` | a bracket needs no end | "a text that is no such URL is refused" |
| Q128 | `connection_url.zig` | a text can follow the bracket | "a text that is no such URL is refused" |
| Q129 | `connection_url.zig` | a number can have a sign or an underscore | "a text that is no such URL is refused" |
| Q130 | `connection_url.zig` | an escape can be the zero byte | "a text that is no such URL is refused" |
| Q131 | `connection_url.zig` | an escape can have a sign | "a text that is no such URL is refused" |
| Q132 | `connection_url.zig` | an escape can be short | "a text that is no such URL is refused" |
| Q133 | `connection_url.zig` | the buffer keeps one byte free | "a buffer with the length of the texts is long enough, and a shorter one fails" |
| Q134 | `connection_url.zig` | `postgresql://` is no such URL | "what a URL leaves out has the default of a configuration" |
| Q135 | `connection_url.zig` | a slash alone names a database | "only the word disable gives cleartext" |
| Q136 | `connection_url.zig` | `sslnegotiation=direct` asks for TLS in cleartext first | "a URL with each part gives a configuration" |
| Q137 | `connection_url.zig` | `target_session_attrs=any` takes a primary alone | "a URL with each part gives a configuration" |
| Q138 | `connection_url.zig` | `min_protocol_version=3.2` takes 3.0 | "a URL with each part gives a configuration" |
| Q139 | `connection_url.zig` | `channel_binding=require` does not refuse a server without it | "a URL with each part gives a configuration" |
| Q140 | `pool_submit.zig` | text that is no COPY is taken as one | "text that is no COPY is refused at once" |
| Q141 | `event.zig` | a COPY has no manual flow | "with a manual flow, each event of a COPY waits for `more`" |
| Q142 | `pool_work.zig` | a COPY goes out together with the statements of its transaction | "no program learns something false, and each request ends" |
| Q143 | `pool_work.zig` | a COPY of a transaction counts as a part of a bundle | "no program learns something false, and each request ends" |
| Q144 | `pool_work.zig` | a COPY that fails does not end the statements behind it | "a COPY that fails ends the statements of its transaction" |
| Q145 | `pool_stop.zig` | a stopped COPY waits for the data of the program | "no program learns something false, and each request ends" |
| Q146 | `pool_state.zig` | the writer stays for the program after its connection closed | "a `copy_writable` that the program did not take is gone when the request is stopped or the pool closes" |
| Q147 | `pool_state.zig` | the writer with a manual flow does not wait for `more` | "with a manual flow, each event of a COPY waits for `more`" |
| Q148 | `connection_slot.zig` | a writer that the program left empty comes again at once | "a program that writes nothing gets the writer again after `more`" |
| Q149 | `connection_slot.zig` | a `more` that comes before the writer is back is forgotten | "`more` counts when it comes before the program lets go of the writer" |
| Q150 | `pool_submit.zig` | `more` gives no writer | "a program that writes nothing gets the writer again after `more`" |
| Q151 | `pool_work.zig` | a stopped COPY still gives data to the program | "no program learns something false, and each request ends" |
| Q152 | `pool_work.zig` | a stopped COPY that lost data says that it is done | "no program learns something false, and each request ends" |
| Q153 | `pool_submit.zig` | a COPY runs outside its transaction | "no program learns something false, and each request ends" |
| Q154 | `pool_listen.zig` | the name of a channel can be empty | "a channel that no session can have is refused" |
| Q155 | `pool_listen.zig` | the name of a channel can be too long | "a channel that no session can have is refused" |
| Q156 | `pool_listen.zig` | the name of a channel can hold a zero byte | "a channel that no session can have is refused" |
| Q157 | `pool_listen.zig` | the name of a channel can be no UTF-8 | "a channel that no session can have is refused" |
| Q158 | `pool_listen.zig` | two requests listen to one channel | "no program learns something false, and each request ends" |
| Q159 | `pool_listen.zig` | a quote in the name of a channel is not doubled | "each command has the name of its channel in quotes" |
| Q160 | `pool_listen.zig` | a channel stays in use after its final event | "a program stops one channel, and can listen to it again" |
| Q161 | `pool_listen.zig` | a session of a standby runs the next LISTEN | "a primary that became a standby is lost, and the next session listens" |
| Q162 | `pool_listen.zig` | the connection that listens has no probe | "no program learns something false, and each request ends" |
| Q163 | `pool_listen.zig` | a request that was stopped listens again | "no program learns something false, and each request ends" |
| Q164 | `pool_listen.zig` | the end of a session ends the LISTEN that ran there | "a session that says nothing more is lost, and the next one listens" |
| Q165 | `pool_listen.zig` | a standby keeps the session that listens | "a primary that became a standby is lost, and the next session listens" |
| Q166 | `pool_listen.zig` | a standby ends the request with an error | "a primary that became a standby is lost, and the next session listens" |
| Q167 | `pool_listen.zig` | a LISTEN that was stopped on its way goes on | "no program learns something false, and each request ends" |
| Q168 | `pool_listen.zig` | the program does not receive `listening` | "no program learns something false, and each request ends" |
| Q169 | `pool_listen.zig` | a new session does not listen to the channels of the last one | "no program learns something false, and each request ends" |
| Q170 | `pool_listen.zig` | a LISTEN that the lost session had is forgotten | "no program learns something false, and each request ends" |
| Q171 | `pool_listen.zig` | an UNLISTEN that waits goes to the next session | "a channel that waits for its UNLISTEN ends when the session is lost" |
| Q172 | `pool_listen.zig` | a channel listens again while the pool closes | "no program learns something false, and each request ends" |
| Q173 | `pool_listen.zig` | a channel that was stopped listens again after a loss | "a channel that the program stopped ends when the session is lost" |
| Q174 | `pool_listen.zig` | a notification comes before `listening`, or after the stop | "no program learns something false, and each request ends" |
| Q175 | `pool_connect.zig` | the loss of a session changes no channel | "no program learns something false, and each request ends" |
| Q176 | `pool_connect.zig` | the connection that listens has an age | "no program learns something false, and each request ends" |
| Q177 | `pool_connect.zig` | each connection receives the channels of the program | "each other request goes on while the pool listens" |
| Q178 | `pool_work.zig` | the connection that listens takes requests of the queue | "no program learns something false, and each request ends" |
| Q179 | `pool_state.zig` | the counts of `status` include the connection that listens | "no program learns something false, and each request ends" |
| Q180 | `pool_state.zig` | `status` says that the pool receives before the login has ended | "the pool says that it receives once its session has started" |
| Q181 | `pool_stop.zig` | a second `cancel` ends the request before its UNLISTEN | "a channel that waits for its UNLISTEN ends when the session is lost" |
| Q182 | `pool_stop.zig` | an event of a channel comes after its stop | "a program stops a channel before it receives it" |
| Q183 | `pool_stop.zig` | a LISTEN that waits is looked for in the queue of the requests | "no program learns something false, and each request ends" |
| Q184 | `pool_submit.zig` | `more` says that a channel has ended | "a program receives its channels, and no other one" |
| Q185 | `pool.zig` | a parameter that a batch leaves out is zero | "a statement of a batch has the defaults of its parameters" |
| Q186 | `pool_listen.zig` | a LISTEN with no answer waits for ever | "no program learns something false, and each request ends" |
| Q187 | `log.zig` | an entry that finds the log full is not counted | "the log keeps its order, and the next entry says how many had no place" |
| Q188 | `log.zig` | each later entry counts the same dropped entries again | "the log keeps its order, and the next entry says how many had no place" |
| Q189 | `log.zig` | an entry goes over one that waits | "the log keeps its order, and the next entry says how many had no place" |
| Q190 | `log.zig` | the log gives its first place again and again | "the log keeps its order, and the next entry says how many had no place" |
| Q191 | `log.zig` | an alert with no name has a name | "an alert prints with its number, also when it has no name" |
| Q192 | `log.zig` | the line of an entry has the message of the server | "an entry prints as one line, and never the message of the server" |
| Q193 | `log.zig` | a message is cut in a character | "a message is cut between two characters" |
| Q194 | `log.zig` | a message that was cut does not say so | "a message is cut between two characters" |
| Q195 | `log.zig` | a problem has the level of what a program expects | "what a program expects has another level than a problem" |
| Q196 | `pool_work.zig` | a request does not keep when it was sent | "no program learns something false, and each request ends" |
| Q197 | `pool_log.zig` | a later answer takes the time of the first one | "the first answer and the end have a time each" |
| Q198 | `pool_log.zig` | a LISTEN that goes out again has a new time of its start | "a new session listens again, and the program learns it" |
| Q199 | `pool_work.zig` | a lost connection counts as an answer | "a request whose server is gone was sent and has no answer" |
| Q200 | `pool_work.zig` | the last words of the server are no answer | "no program learns something false, and each request ends" |
| Q201 | `pool_submit.zig` | the end of a transaction has the time of its `begin` | "each kind of request has its SQL in its span" |
| Q202 | `pool_log.zig` | a batch counts as one statement | "each kind of request has its SQL in its span" |
| Q203 | `pool_log.zig` | a span does not name the process of the server | "no program learns something false, and each request ends" |
| Q204 | `pool_log.zig` | a channel has the SQL of another request | "a channel has its LISTEN in its span, whatever ran last" |
| Q205 | `pool_log.zig` | a probe with no answer ends the session as a slow request does | "the log has the start and the end of each connection, and why" |
| Q206 | `pool_connect.zig` | a slow rollback ends the session as a probe with no answer does | "a server that does not roll back in time is no server without an answer" |
| Q207 | `pool_log.zig` | a session that ends because of its standby says its age | "a server that became a standby ends a connection for that reason" |
| Q208 | `pool_log.zig` | a session that ends with the pool says its age | "the log has the start and the end of each connection, and why" |
| Q209 | `pool_log.zig` | a cancel that could not go out says that it did | "the log says that a cancel went out, and that one could not" |
| Q210 | `pool_log.zig` | a cancel that nobody needs any more has an entry | "no program learns something false, and each request ends" |
| Q211 | `pool_connect.zig` | the log has nothing of what the server says | "the log has what the server says between two requests, and in one" |
| Q212 | `pool_connect.zig` | a failed login does not keep the reason of the server | "a new password is for the logins that come" |
| Q213 | `pool_log.zig` | the time to open a connection counts from the start of the clock | "the log has how long a connection took to open" |
| Q214 | `pool_connect.zig` | a new connection has the start of the one before it | "the log has how long a connection took to open" |
| Q215 | `pool_state.zig` | a request that ends in the queue has no span | "no program learns something false, and each request ends" |
| Q216 | `config.zig` | a token goes over cleartext | "a configuration that cannot work is refused" |
| Q217 | `credential.zig` | a token of OAuth can have a space | "a token has the characters that its form can carry" |
| Q218 | `credential.zig` | a token of OAuth can have each character | "a token has the characters that its form can carry" |
| Q219 | `credential.zig` | a token can be one byte too long | "a token has the characters that its form can carry" |
| Q220 | `credential.zig` | a second connection makes the pool ask again | "the pool asks once, keeps a credential for its time, and asks again after a refusal" |
| Q221 | `credential.zig` | a token has no end | "the pool asks once, keeps a credential for its time, and asks again after a refusal" |
| Q222 | `credential.zig` | a refusal of an old token drops the new one | "the pool asks once, keeps a credential for its time, and asks again after a refusal" |
| Q223 | `credential.zig` | a password of the configuration is dropped after a refusal | "a password of the configuration stays when a server refuses it" |
| Q224 | `credential.zig` | a new token leaves the server's words on the old one | "a token that the server refuses is asked for again after the backoff" |
| Q225 | `credential.zig` | the old text stays behind a shorter one | "the pool asks once, keeps a credential for its time, and asks again after a refusal" |
| Q226 | `pool_connect.zig` | a connection starts when there is no token | "the pool asks once for a token, and each request waits for it" |
| Q227 | `pool_connect.zig` | a connection does not know which token it shows | "a token that the server refuses is asked for again after the backoff" |
| Q228 | `pool_connect.zig` | a refusal does not end the token | "a token that the server refuses is asked for again after the backoff" |
| Q229 | `pool_connect.zig` | a refusal before the token went out ends it | "a server that refuses the user before it asks says nothing of the token" |
| Q230 | `pool_state.zig` | a pool that closes takes a new password | "a pool that has a token does not ask, and one that waits has nothing to do" |
| Q231 | `pool_state.zig` | the event comes a second time | "the pool asks once for a token, and each request waits for it" |
| Q232 | `pool_state.zig` | `has_event` does not know of the event | "the pool asks once for a token, and each request waits for it" |
| Q233 | `pool_state.zig` | the token stays in memory after `close` | "a new password is for the logins that come" |
| Q234 | `pool_state.zig` | a pool that closes still asks | "a pool that has a token does not ask, and one that waits has nothing to do" |
| Q235 | `pool_state.zig` | a new password keeps the keys of the old one | "the end of a cancel does not hide why the pool lacks a connection" |
| Q236 | `credential.zig` | the time that the program gives is not used | "the pool asks once, keeps a credential for its time, and asks again after a refusal" |
| Q237 | `replica_choice.zig` | a connection for a replica goes to the endpoint that has the primary | "a connection goes to an endpoint with the fewest, and chance picks among them" |
| Q238 | `replica_choice.zig` | all connections try an endpoint that failed, and not one | "an endpoint that failed waits, and then one connection tries it" |
| Q239 | `replica_choice.zig` | a connection goes to any endpoint, and not to one with the fewest | "an endpoint that failed waits, and then one connection tries it" |
| Q240 | `replica_choice.zig` | each connection of one round counts as a failure | "an endpoint that failed waits, and then one connection tries it" |
| Q241 | `replica_choice.zig` | an endpoint whose session was lost does not count as failed | "no replica can answer once each endpoint failed, was lost, or has the primary" |
| Q242 | `replica_choice.zig` | an endpoint that has the primary still promises a replica | "no replica can answer once each endpoint failed, was lost, or has the primary" |
| Q243 | `replica_choice.zig` | a connection that works does not end the failures | "an endpoint that failed waits, and then one connection tries it" |
| Q244 | `pool_replica.zig` | the requests go to the queue of the primary while no primary works | "no program learns something false, and each request ends" |
| Q245 | `pool_replica.zig` | the primary takes the requests while a replica works | "a read after a write goes to a replica that has the write, and else to the primary" |
| Q246 | `pool_replica.zig` | `without_replica = .wait` does nothing | "a program can ask that its reads wait for a replica" |
| Q247 | `pool_replica.zig` | a pool with no connection to a replica waits for one | "a pool with no connection to a replica gives its reads to the primary" |
| Q248 | `pool_replica.zig` | a replica that works does not count while its endpoint counts as failed | "a replica that became the primary runs a request once, also when it looks behind" |
| Q249 | `pool_replica.zig` | the connections of one round all go to one endpoint | "each replica has a connection, and a request goes to the server that it names" |
| Q250 | `pool_replica.zig` | a primary that is a standby, as `require = .any` allows, is no primary | "a pool that takes any server gives it the reads for a replica" |
| Q251 | `pool_connect.zig` | a primary counts as a replica | "no program learns something false, and each request ends" |
| Q252 | `request_slot.zig` | a request that goes to the primary keeps the position that it must see | "a transaction that waits for the position of a replica ends in each way" |
| Q253 | `pool_connect.zig` | replicas that do not answer take each handshake from the primary | "no program learns something false, and each request ends" |
| Q254 | `pool_work.zig` | a replica that became the primary keeps its connection | "a replica that becomes the primary loses its connection, and the pool finds both servers again" |
| Q255 | `pool_work.zig` | a replica that refuses a write counts as a primary that became read-only | "a write on a replica fails, and changes nothing" |
| Q256 | `pool_work.zig` | a connection to a replica takes the requests of the primary | "no program learns something false, and each request ends" |
| Q257 | `pool_state.zig` | the pool names no time for the next try at a replica | "the primary answers while no replica works, and a transaction still only reads there" |
| Q258 | `event.zig` | a request for a replica can write | "each BEGIN fits in its limit" |
| Q259 | `config.zig` | one replica connection is allowed with `require = .any` | "a pool with replicas knows its primary, and one without them waits for none" |
| Q260 | `config.zig` | `without_replica = .wait` is allowed without a replica connection | "a pool with replicas knows its primary, and one without them waits for none" |
| Q261 | `pool_work.zig` | a request goes to a replica without the question for its position | "no program learns something false, and each request ends" |
| Q262 | `pool_position.zig` | each position has the write | "no program learns something false, and each request ends" |
| Q263 | `pool_position.zig` | a replica that does not say its position has the write | "a transaction that waits for the position of a replica ends in each way" |
| Q264 | `pool_work.zig` | the program gets the rows of a replica that is behind | "no program learns something false, and each request ends" |
| Q265 | `pool_position.zig` | the pool runs a request again on a primary | "a replica that became the primary runs a request once, also when it looks behind" |
| Q266 | `pool_position.zig` | the pool runs a request again that the program stopped | "a request that the program stopped, or whose replica is gone, does not go to the primary" |
| Q267 | `pool_position.zig` | the pool runs a request again when its connection was lost | "a request that the program stopped, or whose replica is gone, does not go to the primary" |
| Q268 | `pool_position.zig` | the pool runs a write again that a replica refused | "a write on a replica that is behind fails there, as on one that is not" |
| Q269 | `pool_position.zig` | the span keeps the times of the first run | "a request that the primary runs again has the times and the server of its last run" |
| Q270 | `pool_position.zig` | a request that runs again says that it lost rows | "a read after a write goes to a replica that has the write, and else to the primary" |
| Q271 | `pool_position.zig` | a question for the position has no time limit | "a position that does not come holds up the end of its request for the time of a probe" |
| Q272 | `pool_position.zig` | a commit that ends with a warning waits for the position | "a position comes with what did what it was for, and with nothing else" |
| Q273 | `pool_position.zig` | a question that failed gives the position of an earlier one | "no program learns something false, and each request ends" |
| Q274 | `pool_position.zig` | a transaction that the program ended goes to the primary | "a transaction that waits for the position of a replica ends in each way" |
| Q275 | `pool_position.zig` | a transaction that ends before its BEGIN gets no end | "a transaction that waits for the position of a replica ends in each way" |
| Q276 | `pool_stop.zig` | the pool rolls back a transaction that the server never learned of | "a replica rolls back no transaction that it never learned of" |
| Q277 | `pool_work.zig` | a request goes out while the connection still waits for a position | "no program learns something false, and each request ends" |
| Q278 | `pool_work.zig` | a transaction starts before the replica says its position | "a commit gives the position, and a transaction on a replica sees it" |
| Q279 | `pool_log.zig` | the span says that the primary answered | "a read after a write goes to a replica that has the write, and else to the primary" |
| Q280 | `pool_submit.zig` | a pool with `require = .any` takes a position | "a pool that takes any server knows no position" |
| Q281 | `pool_submit.zig` | a request for the primary keeps the position | "a read after a write goes to a replica that has the write, and else to the primary" |
| Q282 | `pool_submit.zig` | a request that is no commit asks for a position | "no program learns something false, and each request ends" |
| Q283 | `pool_work.zig` | rows that were lost with the connection leave no trace | "a replica that became the primary runs a request once, also when it looks behind" |
| Q284 | `pool_work.zig` | a connection that was behind once stays behind | "no program learns something false, and each request ends" |
| Q286 | `pool_log.zig` | the log names the primary's next try after a replica failed | "another primary among the endpoints is no replica, and gets its next try later" |
| Q287 | `connections.zig` | `turn` does not look at a connection that has more to send | "no program learns something false, and each request ends" |
| Q288 | `connections.zig` | `turn` looks at a connection one nanosecond too late | "no program learns something false, and each request ends" |
| Q289 | `connections.zig` | a connection has no time for the end of its wait | "no program learns something false, and each request ends" |
| Q290 | `connections.zig` | a connection has no time for its probe | "no program learns something false, and each request ends" |
| Q291 | `connections.zig` | a connection has no time for its age | "no program learns something false, and each request ends" |
| Q292 | `connections.zig` | a connection stays free while it works | "no program learns something false, and each request ends" |
| Q293 | `connections.zig` | a connection that can take a request is not known as one | "no program learns something false, and each request ends" |
| Q294 | `connections.zig` | a connection that is steady keeps the marks of its cancel | "a connection that needs its cancel no more has no part in one" |
| Q295 | `connections.zig` | an event of a connection that ended waits on in the list | "a `copy_writable` that the program did not take is gone when the request is stopped or the pool closes" |
| Q296 | `connection_set.zig` | each connection counts in the first word of a set | "a set gives its connections from the first to the last" |
| Q297 | `connection_set.zig` | a range has one connection too many | "two sets meet" |
| Q298 | `connection_set.zig` | to take one connection empties its word | "no program learns something false, and each request ends" |
| Q299 | `pool_work.zig` | the last request in the queue leaves the other connections without a look | "a transaction goes on when a connection before it takes the last request that waits" |
| Q300 | `pool_work.zig` | a request in the queue does not look for a connection that is free | "no program learns something false, and each request ends" |
| Q301 | `pool_state.zig` | `turn` drops the operations that its caller had no space for | "a turn with space for one operation gives the others at the next turns" |
| Q302 | `pool_state.zig` | `deadline` does not know of a connection that changed | "the end of a transaction goes out as soon as no statement waits before it" |
| Q303 | `pool_state.zig` | `deadline` does not know of a login that derives its keys | "a pool wants its next turn at once while a login has more of its keys to derive" |
| Q304 | `pool_state.zig` | the end of a request goes before each event that came earlier | "a statement that fails ends its transaction, and the commit says so" |
| Q305 | `pool_stop.zig` | a deadline ends its request one nanosecond too late | "no program learns something false, and each request ends" |
| Q306 | `rows.zig` | the program gets the error of a value for a row that breaks the protocol | "a row that breaks the protocol ends the rows, and a value of another form does not" |
| Q307 | `rows.zig` | a row comes after one that broke the protocol | "a row that breaks the protocol ends the rows, and a value of another form does not" |
| Q308 | `rows.zig` | after the first row, the rows are those of each statement | "the rows of a statement read as its type, and as no other" |
| Q309 | `pool_state.zig` | the next request takes the slot that is unused the longest | "the next request takes the slot of the one that ended last" |
| Q310 | `pool.zig` | the buffers of two connections have nothing between them | "two buffers of a kind do not begin at one place of the processor's cache" |
| Q311 | `config.zig` | a Unix socket gets the TLS of `Config.tls` | "a Unix socket has its path from its directory and its port, and no TLS" |
| Q312 | `config.zig` | a token goes to a Unix socket | "a Unix socket has its path from its directory and its port, and no TLS" |
| Q313 | `config.zig` | a directory can be empty | "a Unix socket has its path from its directory and its port, and no TLS" |
| Q314 | `config.zig` | a directory can have a zero byte | "a Unix socket has its path from its directory and its port, and no TLS" |
| Q315 | `config.zig` | the name of a socket has the default port | "a Unix socket has its path from its directory and its port, and no TLS" |
| Q316 | `config.zig` | a Unix socket needs the name of a certificate | "a Unix socket has its path from its directory and its port, and no TLS" |
| Q317 | `config.zig` | a path can be longer than the system takes | "a Unix socket has its path from its directory and its port, and no TLS" |
| Q318 | `connection_url.zig` | a directory in a URL is the name of a host | "a URL can name the directory of a Unix socket" |
| Q319 | `connection_url.zig` | the setting `host` or `port` is a list | "a URL can name the directory of a Unix socket" |
| Q320 | `connection_url.zig` | the setting `host` or `port` changes the first of several hosts | "a URL can name the directory of a Unix socket" |
| Q321 | `connection_url.zig` | one Unix socket is enough for a URL to need no anchors | "a URL can name the directory of a Unix socket" |
| Q322 | `connection_url.zig` | a URL with `sslmode=disable` needs anchors | "a URL can name the directory of a Unix socket" |
| Q323 | `pool_replicate.zig` | a slot can have any name | "each wrong name is refused, and so is a pool with no slot for a request" |
| Q324 | `pool_replicate.zig` | a publication can have any name | "each wrong name is refused, and so is a pool with no slot for a request" |
| Q325 | `pool_replicate.zig` | two replications run at one time | "a pool replicates again after the program has the final event" |
| Q326 | `pool_replicate.zig` | a second one starts before the program has the final event of the first | "a pool replicates again after the program has the final event" |
| Q327 | `pool_replicate.zig` | the log does not say for the next replication that it is late | "a slot keeps what the program has not confirmed, and the log says once that it is late" |
| Q328 | `pool_replicate.zig` | a replication starts with the first endpoint, and not with the one that works | "a replication starts at the server that the other requests have" |
| Q329 | `pool_replicate.zig` | a new replication waits because of the last one | "a slot that another session has is asked for again, with a longer wait each time" |
| Q330 | `pool_replicate.zig` | the pool asks again without a wait | "a replication follows the primary to another server" |
| Q331 | `pool_replicate.zig` | a server can say nothing for ever | "a server that says nothing for too long is lost, and one with a slow program is not" |
| Q332 | `pool_replicate.zig` | a silent server is a lost connection in the log, and not one without an answer | "a server that says nothing for too long is lost, and one with a slow program is not" |
| Q333 | `pool_replicate.zig` | a status has the time of the last turn | "each word to the server has the time" |
| Q334 | `pool_replicate.zig` | the log says at each status that the replication is late | "a slot keeps what the program has not confirmed, and the log says once that it is late" |
| Q335 | `pool_replicate.zig` | a replication that was late once is late for ever | "a slot keeps what the program has not confirmed, and the log says once that it is late" |
| Q336 | `pool_replicate.zig` | `confirm` takes the handle of another request | "a program confirms only a commit that came" |
| Q337 | `pool_replicate.zig` | a lost session ends the replication | "a lost session loses no change" |
| Q338 | `pool_replicate.zig` | the span of a replication that failed has no answer | "a replication ends when its server cannot serve it, and says why" |
| Q339 | `pool_replicate.zig` | a change that the program holds stays after the end | "a program ends the replication while it holds a change, or before it has one" |
| Q340 | `pool_replicate.zig` | the connection stays open after the end | "the server receives the last position when the program ends the replication" |
| Q341 | `pool_replicate.zig` | `status` says what the client would say, and not what it said | "a slot keeps what the program has not confirmed, and the log says once that it is late" |
| Q342 | `pool_replicate.zig` | a server that does not start the changes gets no other try | "a server that starts no changes in time gets another try" |
| Q343 | `connection_slot.zig` | the end of a wait takes the time limit of a connection that closes | "a connection whose question gets no answer leaves in time when the socket takes no bytes" |
| Q344 | `pool_replicate.zig` | a server is lost while the program holds a change | "a server that says nothing for too long is lost, and one with a slow program is not" |
| Q345 | `pool_replicate.zig` | a status asks for no answer | "the connection opens with `replicate`, and the other requests go on" |
| Q346 | `connection_slot.zig` | a wait starts on a connection that closes | "a connection that is gone before its transaction told its position waits for nothing" |
| Q347 | `pool_state.zig` | a request that ended keeps its slot until the next `take` | "a pool replicates again after the program has the final event" |
| Q348 | `pool_state.zig` | a request whose final event is not made gives its slot back | "a program ends the replication while it holds a change, or before it has one" |
| Q349 | `pool_replicate.zig` | the last words of a session have the time of an earlier turn | "each word to the server has the time" |
| Q350 | `pool_position.zig` | a stopped request waits for its position for the time of a probe | "a request that was stopped ends in time, also when the position does not come" |
| Q351 | `pool_submit.zig` | a transaction with a connection always has an end for the server | "a transaction whose statements all end before they go out has no end for the server" |
| Q352 | `pool_submit.zig` | the connection keeps a transaction that the server never learned of | "a transaction whose statements all end before they go out has no end for the server" |
| Q353 | `connections.zig` | the first time stays when its connection gets a later one | "the first time at which a connection has work is right after each change of one" |
| Q354 | `connections.zig` | an earlier time is not the first one | "the first time at which a connection has work is right after each change of one" |
| Q355 | `connections.zig` | a connection is not read again after its event | "a connection whose event the program took is read again only when it has something to read" |
| Q356 | `connections.zig` | a connection has no mark after its event | "a connection whose event the program took is read again only when it has something to read" |
| Q357 | `connections.zig` | a connection that is steady again stays among the others | "a connection that needs its cancel no more has no part in one" |
| Q358 | `pool_state.zig` | a turn passes over the connections that start or cancel | "no program learns something false, and each request ends" |
| Q359 | `pool_state.zig` | a turn passes over the reads that wait for a replica | "a pool with no connection to a replica gives its reads to the primary" |
| Q360 | `connection_slot.zig` | a receive that failed is the end of the stream | "a connection whose cancel can still act runs nothing more" |
| Q361 | `connection_slot.zig` | a send that failed is passed over | "no program learns something false, and each request ends" |
| Q362 | `pool_state.zig` | a connection whose receive has no place loses its mark | "a turn with space for one operation gives the others at the next turns" |
| Q363 | `pool_work.zig` | a request that asks for the position goes out without it | "a read after a write goes to a replica that has the write, and else to the primary" |
| Q364 | `pool_work.zig` | a connection that needs a rollback does not send it | "the deadline of a transaction rolls it back, and its commit fails" |
| Q365 | `pool_work.zig` | a turn ends with the last request that waits | "a transaction goes on when a connection before it takes the last request that waits" |
| Q366 | `config.zig` | a setting can have a name that the protocol keeps | "a configuration that cannot work is refused" |
| Q367 | `config.zig` | a setting whose name `Config` has a field for passes in other letters | "a configuration that cannot work is refused" |
| Q368 | `config.zig` | more settings than the startup message holds are taken | "a configuration that cannot work is refused" |
| Q369 | `pool_connect.zig` | the connection that listens runs the SQL of a session too | "each session runs its SQL once, before the first request, but for the one that listens" |
| Q370 | `pool_connect.zig` | a session is ready although its SQL failed | "a session whose SQL fails takes no request, and the pool tries another one" |
| Q371 | `pool_connect.zig` | a session that ends during its SQL counts as two failures | "a session that ends during its SQL is a session that did not start" |
| Q372 | `pool_connect.zig` | SQL that leaves a transaction open is an error of the protocol | "a session whose SQL fails takes no request, and the pool tries another one" |
| Q373 | `pool_connect.zig` | SQL of a session that no output can hold is taken | "SQL that no connection can hold is refused at the start" |
| Q374 | `connection_url.zig` | the options of a URL are dropped | "a URL with each part gives a configuration" |
| Q375 | `pool_connect.zig` | the settings do not go to the connection | "a setting goes to the server, and one that it refuses says why" |
| Q376 | `config.zig` | the value of a setting can hold a zero byte | "a configuration that cannot work is refused" |
| Q377 | `config.zig` | the SQL of a session can hold a zero byte | "a configuration that cannot work is refused" |
| Q378 | `pool_options.zig` | the output need not hold the query with the names of a statement | "the output holds the query for the types that a statement names" |
| Q379 | `pool_options.zig` | the output need not hold the query with the names of a load | "the output holds the queries of a load" |
| Q380 | `rows.zig` | a column of SQL that is known at run time can have any type | "a column of SQL that is known at run time is read by its index and its type" |
| Q381 | `client_identity.zig` | a new certificate takes the memory of one that a handshake reads | "a handshake keeps its certificate until it is over" |
| Q382 | `pool_connect.zig` | a session that has started still holds its certificate | "a new certificate takes the place of one that has expired, and the sessions go on" |
| Q383 | `client_identity.zig` | the key of the certificate before stays in the memory | "a new certificate takes the place of one that has expired, and the sessions go on" |
| Q384 | `client_identity.zig` | new handshakes show the certificate from before | "a new certificate takes the place of one that has expired, and the sessions go on" |
| Q385 | `pool_connect.zig` | a connection does not remember which certificate it shows | "a handshake keeps its certificate until it is over" |
| Q386 | `client_identity.zig` | a pool that has closed takes a key | "a new certificate takes the place of one that has expired, and the sessions go on" |
| Q387 | `pool_state.zig` | an `init` that fails leaves the key in the memory | "a pool whose output has no space for a certificate does not start" |
| Q388 | `pool_state.zig` | a pool that has closed keeps the key | "each session and each cancel shows the certificate" |
| Q389 | `pool.zig` | the output of a cancel does not hold the certificate | "each session and each cancel shows the certificate" |
| Q390 | `config.zig` | a certificate goes with cleartext | "a login with a certificate needs one, and TLS" |
| Q391 | `config.zig` | `Auth.certificate` needs no certificate | "a login with a certificate needs one, and TLS" |
| Q392 | `config.zig` | `Auth.certificate` goes with a Unix socket | "a login with a certificate needs one, and TLS" |
| Q393 | `connection_url.zig` | a URL has `sslcert` without `sslkey` | "a URL names a certificate and its key, or none of them" |
| Q394 | `connection_url.zig` | a URL with `sslcert` and no password means `.trust` | "a URL names a certificate and its key, or none of them" |
| Q395 | `client_identity.zig` | the pool keeps the slices of the program | "each session and each cancel shows the certificate" |
| Q396 | `client_identity.zig` | a certificate that is refused takes the place of the one before | "a new certificate takes the place of one that has expired, and the sessions go on" |
| Q397 | `client_identity.zig` | a key that a handshake still read when a new one came stays in the memory | "a handshake keeps its certificate until it is over" |
| Q398 | `config.zig` | a certificate with no text is taken | "a URL names a certificate and its key, or none of them" |
| Q399 | `connection_url.zig` | a program does not learn that it has to read the files of `sslcert` and `sslkey` | "a URL names a certificate and its key, or none of them" |
| Q400 | `connection_url.zig` | `channel_binding=require` goes with a certificate in place of a password | "a URL names a certificate and its key, or none of them" |
| Q401 | `client_identity.zig` | the end of a handshake wipes the certificate that the next one shows | "each session and each cancel shows the certificate" |
| Q402 | `pool_nested.zig` | transactions go in each other without a limit | "transactions go in each other up to a depth" |
| Q403 | `pool_submit.zig` | a transaction takes a statement while one inside it is open | "a transaction inside another one commits with it" |
| Q404 | `pool_nested.zig` | a transaction inside one that failed takes statements | "a statement of the outer transaction that fails ends the inner one with it" |
| Q405 | `pool_nested.zig` | a transaction does not see that the one around it is lost | "the deadline of the outer transaction ends each one inside" |
| Q406 | `pool_nested.zig` | what runs of an inner transaction does not count for the one that is undone | "a rollback of the outer transaction leaves the end of the inner one that runs" |
| Q407 | `pool_nested.zig` | a RELEASE goes out for a transaction that failed | "the end of a transaction that failed takes one round trip, whatever the program asks for" |
| Q408 | `pool_nested.zig` | the end of a transaction does not wait for its statements | "a transaction inside another one commits with it" |
| Q409 | `pool_nested.zig` | a transaction that failed before the server learned of it is kept | "a program cancels the end of an inner transaction that the server never learned of" |
| Q410 | `pool_nested.zig` | the end that waits still releases the savepoint after a failure | "a cancel of a statement inside undoes its transaction alone" |
| Q411 | `pool_nested.zig` | the way back goes out for a savepoint that the server never learned of | "a program cancels the end of an inner transaction that the server never learned of" |
| Q412 | `pool_nested.zig` | the end of a transaction waits for ever behind a cancel | "a way back does not wait for ever for a cancel that nobody answers" |
| Q413 | `pool_nested.zig` | each statement sends the savepoints once more | "each of three transactions keeps or loses its own statements" |
| Q414 | `pool_nested.zig` | the way back can take for ever | "a way back that is late behind a stopped statement costs the connection" |
| Q415 | `pool_nested.zig` | the outer transaction goes on after a way back that failed | "a server that does not go back leaves the outer transaction with a rollback alone" |
| Q416 | `pool_nested.zig` | what fails behind a RELEASE counts for the transaction that ended | "a server that fails behind the end of an inner transaction undoes the one around it" |
| Q417 | `pool_nested.zig` | a savepoint that fails ends the transaction that it would start | "a server that refuses a savepoint goes back to the one before it, and the outer transaction goes on" |
| Q418 | `pool_work.zig` | COMMIT goes out behind an inner transaction that runs | "the commit of the outer transaction waits for an inner one that can still fail" |
| Q419 | `pool_work.zig` | ROLLBACK goes out behind a way back that runs | "the rollback of the outer transaction waits for the way back that runs" |
| Q420 | `pool_work.zig` | the statements of two transactions go out together | "a transaction inside another one commits with it" |
| Q421 | `pool_nested.zig` | the way back goes out for a transaction that ended with the one around it | "a rollback of the outer transaction leaves the end of the inner one that runs" |
| Q422 | `pool_stop.zig` | a failure inside ends the statements of the outer transaction | "the rollback of a transaction undoes it alone, whether its statements ran or not" |
| Q423 | `pool_stop.zig` | the rollback of an inner transaction fails when the outer one ends first | "a rollback of an inner transaction is what the program asked for, though the outer one ends first" |
| Q424 | `pool_stop.zig` | a cancel goes out while the way back runs | "no cancel hits the way back" |
| Q425 | `pool_stop.zig` | the outer transaction goes on after a cancel that can still act | "a cancel that can still act ends the outer transaction too" |
| Q426 | `pool_stop.zig` | the end of an inner transaction that was stopped has no time limit | "a way back that is late behind a stopped statement costs the connection" |
| Q427 | `pool_stop.zig` | a transaction with nothing left to send takes a connection | "a transaction whose statements are all undone waits for no connection" |
| Q428 | `pool_submit.zig` | the rollback of the outer transaction leaves those inside open | "the rollback of the outer transaction ends those inside, and so does an abandon" |
| Q429 | `pool_nested.zig` | the end of an inner transaction changes whose statements run after the outer one was undone | "a server that fails behind the end of an inner transaction hurts no other one" |
| Q430 | `pool_stop.zig` | the pool forgets a deadline that it sets while it looks at the others | "a way back does not wait for ever for a cancel that nobody answers" |
| Q431 | `pool_stop.zig` | the pool does not wake up for the time limit of a transaction that was stopped | "a way back does not wait for ever for a cancel that nobody answers" |
| Q432 | `pool_work.zig` | a transaction whose RELEASE did not run never goes back | "a statement that fails ends its own transaction, and the one around it goes on" |
| Q433 | `pool_stop.zig` | a request that finds no connection does not say why | "a request that found no connection says why the last one did not start" |
| Q434 | `pool_stop.zig` | a statement does not say why its transaction found no connection | "a request that found no connection says why the last one did not start" |
| Q435 | `pool_replica.zig` | a statement that waits for the one before it blames a connection | "a statement behind another one on its connection says nothing of the connections that fail" |
| Q436 | `pool_status.zig` | a request that the program cancels blames a connection | "a request that found no connection says why the last one did not start" |
| Q437 | `pool_replica.zig` | a request that the primary could answer names a replica | "a request for a replica names the kind of server that it waited for" |
| Q438 | `pool_replica.zig` | a request that waits for a replica names the primary | "a request for a replica names the kind of server that it waited for" |
| Q439 | `pool_connect.zig` | a server whose transactions only read is a primary | "a request for a replica names the kind of server that it waited for" |
| Q440 | `pool_replica.zig` | a request for a replica says nothing while the primary has not failed | "a request for a replica says why the others do not work, though the primary has not failed" |
| Q441 | `pool_status.zig` | a later failure changes the reason that the program holds | "the reason stays as it is while the program holds it" |
| Q442 | `pool_nested.zig` | a statement of a transaction that is over does not say why that one found no connection | "a request that found no connection says why the last one did not start" |
| Q443 | `pool_replica.zig` | a request that waits for the last replica blames another connection of the primary | "a request for a replica says why the others do not work, though the primary has not failed" |
| Q444 | `pool_replica.zig` | a statement of a transaction for a replica names the primary | "a request for a replica names the kind of server that it waited for" |
| Q445 | `pool_connect.zig` | the time limit of a login ends the wait for a slot | "a slot waits for the transactions before it, until its deadline" |
| Q446 | `pool_replicate.zig` | a snapshot ends at the deadline of its slot | "a program copies the tables at the place of the slot, and then gets each later change once" |
| Q447 | `pool_replicate.zig` | a slot that is there when the program cancels has the outcome `not_committed` | "a program copies the tables at the place of the slot, and then gets each later change once" |
| Q448 | `pool_replicate.zig` | a slot is asked for again after its snapshot is lost | "a slot whose snapshot is lost is not made again" |
| Q449 | `pool_replicate.zig` | the loss of a snapshot says that no slot is there | "a slot whose snapshot is lost is not made again" |
| Q450 | `pool_replicate.zig` | the status says that a pool with a snapshot replicates | "a program copies the tables at the place of the slot, and then gets each later change once" |
| Q451 | `pool.zig` | SQL that is known only at run time runs outside its transaction | "SQL that is known only at run time runs in its transaction, in the order of its statements" |

## io

Run on 2026-12-23, with `zig build test-io`, on Linux with io_uring and with epoll. D134 to D161 ran on 2026-12-26
with io_uring alone. Each one was caught. Where several tests fail, the table names the first. D67 needs an arm64
machine, so its test ran only without the change. With the change, the comparison of `bench/competitors/` failed on such
a machine: its server takes only AES.

| Id | File | Change | The test that fails |
| --- | --- | --- | --- |
| D1 | `driver.zig` | a message of another loop can end an operation | "the driver takes its own events alone" |
| D2 | `driver.zig` | an event of another part ends an operation | "the driver takes its own events alone" |
| D3 | `driver.zig` | a number that no operation has is one of the driver | "the driver takes its own events alone" |
| D4 | `driver.zig` | a socket that did not connect stays open | "an address that takes no connection is a failure of the connect, and the pool tries again" |
| D5 | `driver.zig` | a connect that a close ends closes its socket twice | "a pool that closes while it connects closes at once" |
| D6 | `driver.zig` | an operation that ends in `drive` lets the loop wait | "a socket that the system does not give is a failure of the connect, and the loop does not wait" |
| D7 | `driver.zig` | the loop never waits | "an address that takes no connection is a failure of the connect, and the pool tries again" |
| D8 | `driver.zig` | the limit is on the clock of the program | "the loop waits for what is left of the deadline, on its own clock" |
| D9 | `driver.zig` | a deadline that is now lets the loop wait | "the loop waits for what is left of the deadline, on its own clock" |
| D10 | `driver.zig` | a pool with nothing to wait for keeps the loop busy | "the loop waits for what is left of the deadline, on its own clock" |
| D11 | `driver.zig` | an operation that the loop has no space for is lost | "an operation waits in the driver while the loop has no space" |
| D12 | `driver.zig` | the operations that wait are not the ones that the loop refused | "an operation waits in the driver while the loop has no space" |
| D13 | `driver.zig` | a socket waits before it sends a short piece | "a socket sends each piece at once" |
| D14 | `driver.zig` | a pool with a name starts without a resolver | "a pool with a name needs a resolver" |
| D15 | `driver.zig` | an answer that the resolver has at once is not read | "a name gives its addresses of both families in turn, and IPv6 comes first" |
| D16 | `driver.zig` | the questions of a connection that closed keep their places | "a connection that closes ends its questions, and their places are free again" |
| D17 | `driver.zig` | a close ends before the resolve of its connection | "a pool that closes while it waits for a name closes at once" |
| D18 | `driver.zig` | a name with no address is no failure | "a name fails when neither family has an address, when it is no name, and when the resolver has no space" |
| D19 | `driver.zig` | a text that is no name waits for ever | "a name with no address, and a text that is no name, are failures of the resolve" |
| D20 | `driver.zig` | a socket that the system does not give is not reported | "a name leads to its server, and an address that takes no connection does not stop it" |
| D21 | `driver.zig` | an answer that comes later is not read | "a name leads to its server, and an address that takes no connection does not stop it" |
| D22 | `driver.zig` | a stream that broke looks like one that ended | "a stream that breaks fails the receive and the send" |
| D23 | `names.zig` | a connection that closes leaves its questions to the resolver | "a connection that closes ends its questions, and their places are free again" |
| D24 | `names.zig` | a connection that closed waits for its answers | "a pool that closes while it waits for a name closes at once" |
| D25 | `names.zig` | IPv4 comes before IPv6 | "a name gives its addresses of both families in turn, and IPv6 comes first" |
| D26 | `names.zig` | a name can have more addresses than the pool takes | "a name gives no more addresses than the pool takes" |
| D27 | `names.zig` | the first answer ends the name | "a name leads to its server, and an address that takes no connection does not stop it" |
| D28 | `names.zig` | an answer is given to another question | "a pool that closes while it waits for a name closes at once" |
| D29 | `names.zig` | more addresses than the driver keeps | "a name gives no more addresses than the pool takes" |
| D30 | `names.zig` | an IPv6 address is taken for an IPv4 one | "a name gives its addresses of both families in turn, and IPv6 comes first" |
| D31 | `names.zig` | a name keeps the addresses of the one before | "a name keeps no address of the one before" |
| D32 | `names.zig` | one family gives all its addresses first | "a name gives its addresses of both families in turn, and IPv6 comes first" |
| D33 | `driver.zig` | an IPv6 address is taken for an IPv4 one in a connect | "an address keeps its family, its bytes and its port" |
| D34 | `README.md` | a line of code that no example has | "each Zig block of the README is an excerpt of an example" |
| D35 | `readme_examples.zig` | the order of the lines does not count | "an excerpt keeps the order of its lines, and adds none" |
| D36 | `examples/consumer/build.zig` | the name of a module that trompa does not export | the nested build of examples/consumer |
| D37 | `driver.zig` | a name that the client knows is not used | "a server on this machine needs no name server" |
| D38 | `build/modules.zig` | the resolver gets no rotor | the build of `trompa_rotor` |
| D39 | `client.zig` | `wait` gives null while a request goes on | "a wait gives each event, and then null until the next request" |
| D40 | `client.zig` | the time is not read again after a tick | "a wait on a loop that has something else fails, and the time is that of the tick" |
| D41 | `client.zig` | an event of another part is taken for one of the client | the tests of the client, which do not end |
| D42 | `client.zig` | `wait` drops an event of another part | "a wait on a loop that has something else fails, and the time is that of the tick" |
| D43 | `client.zig` | one name server fewer than cocuyo takes | "a client takes as many name servers as cocuyo" |
| D44 | `client.zig` | the resolver never ends | the tests of the client, which do not end |
| D45 | `client.zig` | the resolver does not start for a name | "a client finds its server by its name, and other parts of the program use the loop too" |
| D46 | `client.zig` | the resolver starts when no name needs it | "a server on this machine needs no name server" |
| D47 | `client.zig` | the resolvers of two clients have one tag | "two clients on one loop take their own events alone" |
| D48 | `client.zig` | the drivers of two clients have one tag | "two clients on one loop take their own events alone" |
| D49 | `client.zig` | a long timeout wraps | "a timeout becomes a time, whatever its size" |
| D50 | `client.zig` | a name server with no socket stays | "a name server of a family that the machine does not have is left out" |
| D51 | `client.zig` | half of a line is read | "a text that was cut keeps its whole lines alone" |
| D52 | `client.zig` | the client is closed while its resolver has a socket | "a client finds its server by its name, and other parts of the program use the loop too" |
| D53 | `client.zig` | the machine's name servers are not read | "a client reads the machine's name servers when it has a name and the program gives none" |
| D54 | `client.zig` | the port of a name server is not used | "a client finds its server by its name, and other parts of the program use the loop too" |
| D55 | `client.zig` | `drive` has the time of the tick before | the tests of the client, which do not end |
| D56 | `known_names.zig` | a text that is an address needs a name server | "a text that is an address, a name of the file and localhost need no name server" |
| D57 | `known_names.zig` | the hosts file is not read | "a text that is an address, a name of the file and localhost need no name server" |
| D58 | `known_names.zig` | `localhost` needs a name server | "a text that is an address, a name of the file and localhost need no name server" |
| D59 | `known_names.zig` | a name in a comment counts | "a text that is an address, a name of the file and localhost need no name server" |
| D60 | `known_names.zig` | the case of a name counts | "a text that is an address, a name of the file and localhost need no name server" |
| D61 | `known_names.zig` | a name with no address is found | "a text that is an address, a name of the file and localhost need no name server" |
| D62 | `known_names.zig` | `localhost` has the loopback beside what the file says | "the file says what localhost is, and a name has as many addresses as the pool takes" |
| D63 | `known_names.zig` | `app.localhost` needs a name server | "a text that is an address, a name of the file and localhost need no name server" |
| D64 | `known_names.zig` | a name has one address fewer than the pool takes | "the file says what localhost is, and a name has as many addresses as the pool takes" |
| D65 | `known_names.zig` | a machine with no hosts file fails | "a machine with no hosts file has no names of it" |
| D66 | `known_names.zig` | a line that is too long ends the file | "a text that is an address, a name of the file and localhost need no name server" |
| D67 | `client.zig` | a client leaves its thread in the other mode on arm64 | "a client puts its thread in the mode that AES needs on arm64" |
| D68 | `client.zig` | a wait stops at the event of another part, and drops those that come after it | "a wait that fails loses no event of the client" |
| D69 | `client.zig` | a COPY has no token | "a load and a COPY take the options of the program" |
| D70 | `client.zig` | a COPY has the timeout of the library | "a load and a COPY take the options of the program" |
| D71 | `client.zig` | a COPY has no manual flow | "a load and a COPY take the options of the program" |
| D72 | `client.zig` | a COPY is not in its transaction | "a load and a COPY take the options of the program" |
| D73 | `client.zig` | a channel has no token | "a client receives a channel, and again after it lost the server" |
| D74 | `client.zig` | `valid_for` is not used | "a client asks for a token, and asks again when its time has passed" |
| D75 | `client.zig` | a request goes to the primary, whatever `server` says | "a client reads from a replica, and after its own write" |
| D76 | `client.zig` | a request drops its position | "a client reads from a replica, and after its own write" |
| D77 | `client.zig` | a request does not ask for a position | "a client reads from a replica, and after its own write" |
| D78 | `client.zig` | a COPY goes to the primary, whatever `server` says | "a client reads from a replica, and after its own write" |
| D79 | `client.zig` | a transaction starts on the primary, whatever `server` says | "a client reads from a replica, and after its own write" |
| D80 | `client.zig` | a transaction drops its position | "a client reads from a replica, and after its own write" |
| D81 | `shared_buffers.zig` | a connection that is behind keeps its receive in the loop | "a connection that is behind does not take the buffers of the others" |
| D82 | `shared_buffers.zig` | a long answer keeps the receive in the loop | "a long answer comes whole and in order, and then each receive is one of its own" |
| D83 | `shared_buffers.zig` | a buffer does not go back to the loop | "a connection with short answers leaves one receive in the loop" |
| D84 | `driver.zig` | a connection that closes keeps its buffers | "a connection closes while its receive stays" |
| D85 | `driver.zig` | the loop keeps the buffers when each connection has ended | "a connection with short answers leaves one receive in the loop" |
| D86 | `shared_buffers.zig` | the last buffer comes first | "a long answer comes whole and in order, and then each receive is one of its own" |
| D87 | `shared_buffers.zig` | the rest of a buffer is read from its start | "a connection with short answers leaves one receive in the loop" |
| D88 | `driver.zig` | a connection ends at its close, before its receive ends | "a connection closes while its receive stays" |
| D89 | `shared_buffers.zig` | a receive with no buffer left breaks the connection | "a connection receives by itself while the others have each shared buffer" |
| D90 | `shared_buffers.zig` | a long answer in the connection's own input does not end the count of short ones | "a long answer that comes by itself starts the count of the short ones again" |
| D91 | `driver.zig` | a connection that breaks does not say so | "a stream ends or breaks while the receive stays" |
| D92 | `shared_buffers.zig` | a receive that the loop did not take counts as one that stays | "a receive that is to stay waits in the driver while the loop is full, as each other one" |
| D93 | `driver.zig` | the pool does not learn that a receive ended with its connection | "a connection closes while its receive stays" |
| D94 | `shared_buffers.zig` | a connection that got no buffer asks for the shared ones again at once | "a connection receives by itself while the others have each shared buffer" |
| D95 | `shared_buffers.zig` | the driver asks for buffers again after the loop refused them | "a loop that has no buffers for the driver gives each answer its own receive" |
| D96 | `shared_buffers.zig` | the driver's own cancel breaks the connection | "a long answer comes whole and in order, and then each receive is one of its own" |
| D97 | `shared_buffers.zig` | a receive that the loop ended starts again after a long answer | "a long answer ends the short ones, also when the loop has ended the receive" |
| D98 | `shared_buffers.zig` | the last buffer is remembered after it went back | "a connection with short answers leaves one receive in the loop" |
| D99 | `driver.zig` | what came before the pool asked is not given to it | "a connection with short answers leaves one receive in the loop" |
| D100 | `shared_buffers.zig` | the driver forgets that the loop has the buffers | "a long answer comes whole and in order, and then each receive is one of its own" |
| D101 | `driver.zig` | a connection whose receive ended with nothing does not receive again | "a connection receives by itself while the others have each shared buffer" |
| D102 | `send_now.zig` | a send waits for a socket that is full | "a send waits in the loop while the socket is full, and each byte comes once and in order" (it does not end) |
| D103 | `send_now.zig` | a stream that broke has sent nothing, and no error | "a stream that breaks fails the receive and the send" |
| D104 | `driver.zig` | the loop does not get the send that the socket did not take | "a send waits in the loop while the socket is full, and each byte comes once and in order" |
| D105 | `driver.zig` | a send that the socket took in part counts as whole | "a send waits in the loop while the socket is full, and each byte comes once and in order" |
| D106 | `send_now.zig` | a send to a stream that broke raises the signal that ends the program | "a stream that breaks fails the receive and the send" |
| D107 | `build/modules.zig` | the client has no modules until rotor and cocuyo are there | the first build of examples/consumer with an empty cache, CI's job `install` |
| D108 | `build/modules.zig` | `use_rotor` takes it that the resolver is there | the same, with `-Down-rotor=true` |
| D109 | `client.zig` | the client reads the date in each round | "a client reads the date once a second, and not in each round" |
| D110 | `client.zig` | the client reads the date once and never again | "a client reads the date once a second, and not in each round" |
| D111 | `polled_queries.zig` | a page that is full does not say that there are more rows | "a page has the rows that fit, and says whether there are more" |
| D112 | `polled_queries.zig` | a second row takes the place of the first one, and no error comes | "a query of one row has it, has none, or fails at the second one" |
| D113 | `polled_queries.zig` | the rows of the first statement count as those of the second one | "a query of one row has it, has none, or fails at the second one" |
| D114 | `polled_queries.zig` | a commit with a warning is no failure, whatever the rules say | "the program's rules name each failure, and what no server saw has its own name" |
| D115 | `polled_queries.zig` | a stop before the first poll does not end the query | "a query that was stopped ends, whether it ran or not" |
| D116 | `polled_queries.zig` | a stop sends no cancel, so the query runs to its timeout | "a query that was stopped ends, whether it ran or not" |
| D117 | `polled_queries.zig` | a stop after the end changes the result | "a query that was stopped ends, whether it ran or not" |
| D118 | `polled_queries.zig` | the token of the program's own request is read as an address | "an event of the program's own request is left to the program" |
| D119 | `polled_queries.zig` | an error of `record_of` is dropped | "a row that the program refuses fails its query" |
| D120 | `schema_versions.zig` | each unique constraint counts as the key of the versions | "a version that fails says which one it was, and those before it stay" |
| D121 | `schema_versions.zig` | a version that another run took, and that the table does not have, is applied again | "a version that another run applied is passed over" |
| D122 | `schema_versions.zig` | a version that the program does not know counts as the last one | "a database gets the versions that it lacks alone" |
| D123 | `schema_versions.zig` | `.read` applies the versions | "a database gets the versions that it lacks alone" |
| D124 | `schema_versions.zig` | each error of the read counts as a table that is not there | "a version that fails says which one it was, and those before it stay" |
| D125 | `schema_versions.zig` | a table that another run made, and that is not there, is made again | "a table that another run made at the same time is read again" |
| D126 | `schema_versions.zig` | the row of a version comes after its SQL | "a version that another run applied is passed over" |
| D127 | `schema_versions.zig` | a number that is no version is cut to 32 bits | "a number that is no version is an error" |
| D128 | `schema_versions.zig` | a run starts while the client has a request | "a run that would take the events of a request does not start" |
| D129 | `schema_versions.zig` | a run that loses the race for the table fails | "a table that another run made at the same time is read again" |
| D130 | `schema_versions.zig` | a run that finds the table of another one fails | "a table that another run made at the same time is read again" |
| D131 | `schema_versions.zig` | a run that finds the type of another one's table fails | "a table that another run made at the same time is read again" |
| D132 | `client.zig` | `set_client_certificate` does nothing | "a client shows its certificate, and takes another one while it runs" |
| D133 | `client.zig` | an `init` that fails after the pool has started leaves the password and the key in the memory | "a client whose start fails keeps no password and no key" |
| D134 | `driver_reactor.zig` | an event takes the place of the oldest one that waits | "an attached client finds its server by its name, and gives the program no event of the loop" |
| D135 | `driver_reactor.zig` | the newest event goes first | "two attached clients on one reactor take their own events alone, with no tag" |
| D136 | `driver_reactor.zig` | an event does not make the task run | none ends: the tests run out of time |
| D137 | `driver_reactor.zig` | a driver that left keeps its poller | "an attached client finds its server by its name, and gives the program no event of the loop" |
| D138 | `driver_reactor.zig` | a driver that left still makes the task run | "an attached client finds its server by its name, and gives the program no event of the loop" |
| D139 | `driver_reactor.zig` | a record gives no `user_data` | "an attached client finds its server by its name, and gives the program no event of the loop" |
| D140 | `driver_reactor.zig` | the kinds of a connection have one record | "an attached client finds its server by its name, and gives the program no event of the loop" |
| D141 | `driver_reactor.zig` | a reactor that has not ticked is taken | "a reactor that refuses an attached client holds nothing of it" |
| D142 | `driver.zig` | one run takes twice the bound | "one run of an attached driver takes a bounded count of events, and the next run takes the rest" |
| D143 | `driver.zig` | the events that a run leaves wait for the next event | "one run of an attached driver takes a bounded count of events, and the next run takes the rest" |
| D144 | `driver.zig` | a run costs one unit whatever it takes | "one run of an attached driver takes a bounded count of events, and the next run takes the rest" |
| D145 | `driver.zig` | a run asks the resolver for no address | "an attached client finds its server by its name, and gives the program no event of the loop" |
| D146 | `driver.zig` | the poller does not try a waiting operation again | "an attached driver does nothing while the reactor has no place for its operation" |
| D147 | `driver.zig` | the poller gives no time to the loop | "an attached driver runs again at the deadline of its pool, and not before" |
| D148 | `driver.zig` | the poller does not make the task run at the deadline | "a request of an attached client ends at its time, when nothing else happens" |
| D149 | `driver.zig` | an event that waits for `take` counts in the limit of an attached driver | "an attached client does nothing while an event waits for the program" |
| D150 | `driver.zig` | a driver alone does not make its task run at its start | "an attached driver runs again at the deadline of its pool, and not before" |
| D151 | `client.zig` | an attached client does not run after its start | "an attached client that has nothing to do queues no task" |
| D152 | `client.zig` | a call of the program does not make an attached client run | "each answer of the program to an event makes an attached client go on" |
| D153 | `client.zig` | `set_password` does not make an attached client run | "the password that an attached client asked for makes it go on" |
| D154 | `client.zig` | an attached client is closed while a task of it waits | "an attached client finds its server by its name, and gives the program no event of the loop" |
| D155 | `client.zig` | the program's task runs after each run of the client | "an attached client that has nothing to do queues no task" |
| D156 | `client.zig` | the program's task does not run for an event | "an attached client finds its server by its name, and gives the program no event of the loop" |
| D157 | `client.zig` | the program's task does not run at the end | "an attached client finds its server by its name, and gives the program no event of the loop" |
| D158 | `client_resolver.zig` | a resolver that did not start on a reactor receives again after each cancel | "the program ends the reactor after an attached client whose resolver could not start" |
| D159 | `client.zig` | a client whose resolver did not start stays on the reactor | "the program ends the reactor after an attached client whose resolver could not start" |
| D160 | `shared_buffers.zig` | a receive into shared buffers has no record | "an attached client finds its server by its name, and gives the program no event of the loop" |
| D161 | `client.zig` | an attached client reads the clock of the system | "an attached client goes on when a `take` that gives nothing frees the last event" |
| D162 | `driver.zig` | `start_operations` makes the task run | "an attached driver starts operations before a tick, with no run of the task" |

## Real servers

Run on 2026-12-23 against PostgreSQL 18.7, and S8 against 18.6, with `tools/check_servers.py`. S86 and
S87 ran on 2026-12-26. Each one was caught.

| Id | File | Change | The part that fails |
| --- | --- | --- | --- |
| S1 | `connection/progress.zig` | a statement whose connection was lost says `not_committed` | `requests` and `losses` |
| S2 | `connection/progress.zig` | a statement of a transaction says `unknown` when no COMMIT went out | `losses` |
| S3 | `connection/session_start.zig` | a standby counts as a primary | `failover` |
| S4 | `value/constants.zig` | the first day of PostgreSQL's time is one day later | `types` |
| S5 | `wire/client.zig` | a cancel carries the first 4 bytes of its key alone | `requests` |
| S6 | `wire/constants.zig` | the first message of OAuth ends with one separator and not two | `login bearer` |
| S7 | `pool/pool_position.zig` | a replica that is late counts as one that has the write | `replicas` |
| S86 | `connection/replication/replication.zig` | a session that waits for a slot keeps the `lock_timeout` of the role | `first_copy` |
| S87 | `connection/replication/replication_command.zig` | a session that holds a snapshot keeps the `transaction_timeout` of the role | `first_copy` |

## The proofs

Run on 2026-12-22, with `zig build verify -- <proof>`, P3, P4 and P22 to P31 on 2026-12-23, and P32 to P51 on
2026-12-24. Each one was caught.

| Id | File | Change | The proof that fails |
| --- | --- | --- | --- |
| P1 | `core/reader.zig` | `take` lets a field end one byte past the input | `proof_take_gives_the_next_bytes_or_takes_nothing` |
| P2 | `wire/frame.zig` | `next` gives a frame one byte before its end | `proof_a_frame_lies_in_its_input_and_its_limit` |
| P3 | `wire/command_tag.zig` | the count of rows multiplies with no check | `proof_the_count_of_a_tag_never_overflows` |
| P4 | `wire/row.zig` | a value can go past the end of its row | `proof_a_row_of_any_count_is_read_in_its_body` |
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
| P21 | `connection/progress.zig` | a bundle needs no transaction | `proof_a_part_ends_only_with_a_result_in_a_transaction` |
| P22 | `value/numeric.zig` | a digit can lie any distance after the scale | `proof_a_number_of_any_count_of_digits_is_read_in_its_value` |
| P23 | `value/inet.zig` | an address can have any length | `proof_an_address_reads_from_any_bytes` |
| P24 | `value/date.zig` | PostgreSQL's day reads as `infinity` | `proof_a_day_keeps_its_count_in_both_directions` |
| P25 | `connection/progress_copy.zig` | a COPY that was stopped early still gives its data | `proof_data_goes_only_to_a_copy_of_the_program` |
| P26 | `connection/progress_copy.zig` | a COPY waits for data after its end | `proof_the_program_keeps_a_copy_valid` |
| P27 | `connection/progress_copy.zig` | a stop that comes before the server asks for the data is forgotten | `proof_a_stopped_copy_takes_no_data` |
| P28 | `connection/progress_copy.zig` | a Sync goes out while the server drops it | `proof_data_goes_only_to_a_copy_of_the_program` |
| P29 | `core/reader.zig` | `value` takes a value that goes past the end | `proof_an_array_of_any_count_is_read_in_its_value` |
| P30 | `wire/row.zig` | `whole_len` takes a row that is not there to its end | `proof_a_whole_row_lies_in_its_input_and_its_limit` |
| P31 | `connection/progress.zig` | a request with no statement that waits for "ReadyForQuery" is plain | `proof_each_plain_state_is_valid` |
| P32 | `wire/change.zig` | the values of a row end one byte behind it | `proof_the_values_of_a_change_are_read_in_its_body` |
| P33 | `wire/change.zig` | a table can say that it has more columns than it has | `proof_a_column_of_a_table_reads_again` |
| P34 | `wire/change.zig` | a transaction can end before its commit | `proof_a_change_is_read_in_its_body` |
| P35 | `wire/change.zig` | a truncate can say that it has more tables than it has | `proof_a_change_is_read_in_its_body` |
| P36 | `wire/change.zig` | a row has one value less than it says | `proof_each_value_of_a_change_reads_again` |
| P37 | `wire/replication.zig` | a keepalive can have bytes after it | `proof_what_a_server_streams_lies_in_its_body` |
| P38 | `connection/replication/replication_place.zig` | a quiet log is confirmed before the commits are | `proof_a_server_receives_only_what_the_program_stored` |
| P39 | `connection/replication/replication_place.zig` | a server whose log is too short is taken | `proof_a_server_receives_only_what_the_program_stored` |
| P40 | `connection/progress_plain.zig` | the rows of the statements before this one are not counted | `proof_the_short_way_of_a_plain_request_is_the_long_one` |
| P41 | `connection/progress_plain.zig` | the end of a request that failed has no cause | `proof_the_short_way_of_a_plain_request_is_the_long_one` |
| P42 | `connection/progress_plain.zig` | a statement that ran leaves no sign of its result | `proof_the_short_way_of_a_plain_request_is_the_long_one` |
| P43 | `wire/frame.zig` | `whole_len` takes no message that ends with the input | `proof_a_whole_message_is_a_frame` |
| P44 | `value/range.zig` | a range can have bytes behind it | `proof_a_range_reads_from_any_bytes` |
| P45 | `value/range.zig` | the loop over the ranges does not count | `proof_a_multirange_of_any_count_is_read_in_its_value` |
| P46 | `value/range.zig` | the iterator does not go on | `proof_each_range_of_a_multirange_reads_again` |
| P47 | `connection/progress.zig` | a statement whose names are wrong is prepared | `proof_a_statement_is_prepared_only_with_its_types` |
| P48 | `value/vector.zig` | a vector can have fewer bytes than its count needs | `proof_a_vector_reads_from_any_bytes` |
| P49 | `value/composite.zig` | an attribute has the byte that is behind it | `proof_a_composite_value_reads_from_any_bytes` |
| P50 | `connection/progress.zig` | the transaction goes on after a way back whatever the server says of it | `proof_a_transaction_goes_on_only_after_the_way_back` |
| P51 | `connection/progress.zig` | an end without an error names a savepoint that did not run | `proof_an_end_names_what_did_not_begin` |

Run them in the tree itself. In a copy of the tree with its `.zig-cache`, Zig can find the first tree's
files, and the proof then passes.

## The model

Run on 2026-12-23, and the last two models on 2026-12-24, with `zig build tla`, which runs each of them on each push. TLC finds a violation in each one.

| Id | File in `spec/tla/commit_outcome/mutants/` | Change | What is violated |
| --- | --- | --- | --- |
| T1 | `cancel_not_awaited.cfg` | the connection takes the next request while a cancel can still act | `CancelHitsItsOwn` |
| T2 | `failed_cancel_forgotten.cfg` | a cancel whose connection failed counts as one that ended | `CancelHitsItsOwn` |
| T3 | `failed_cancel_awaited.cfg` | the client waits for the end of a cancel whose connection failed | `EachRequestStarts` |
| T4 | `statement_behind_begin.cfg` | a statement goes out behind a BEGIN that can fail | `NoFalseLoss` |
| T5 | `commit_of_a_part.cfg` | a transaction commits though one of its statements did not run | `NoFalseCommit` |
| T6 | `given_statement_forgotten.cfg` | a lost statement counts as one that never went out | `NoFalseLoss` |
| T7 | `given_commit_forgotten.cfg` | a lost statement of a transaction does not look at the COMMIT behind it | `NoFalseLoss` |
| T8 | `tag_not_read.cfg` | the answer ROLLBACK to a COMMIT counts as a commit | `NoFalseCommit` |
| T9 | `result_is_a_commit.cfg` | the result of a statement counts as its commit | `NoFalseCommit` |
| T10 | `stop_is_a_loss.cfg` | a request that was stopped counts as one that did not commit | `NoFalseLoss` |
| T11 | `end_not_seen.cfg` | the client does not see that its session ended | `EachRequestEnds` |

The second model is of the data of a COPY.

| Id | File in `spec/tla/copy_data/mutants/` | Change | What is violated |
| --- | --- | --- | --- |
| T12 | `no_cancel.cfg` | a stop sends no cancel, and the server waits for a lock | `EachStopEnds` |
| T13 | `no_flush.cfg` | no Flush goes out behind the Execute | `EachAnswerGoesOut` |
| T14 | `no_refusal.cfg` | a stop sends no CopyFail, and the server waits for data | `EachStopEnds` |
| T15 | `no_sync_at_error.cfg` | no Sync goes out behind an error | `EachStopEnds` |
| T16 | `refusal_is_an_end.cfg` | a stop sends CopyDone in place of CopyFail | `NoPartOfTheData` |
| T17 | `sync_behind_execute.cfg` | a Sync goes out behind the Execute | `EachAnswerHasItsRequest` |
| T18 | `sync_twice.cfg` | an error after the end of the data brings a second Sync | `EachAnswerHasItsRequest` |

The third model is of the channels that a program listens to.

| Id | File in `spec/tla/listen/mutants/` | Change | What is violated |
| --- | --- | --- | --- |
| T19 | `channel_forgotten.cfg` | a new session does not listen to the channels of the last one | `EachChangeIsKnown` |
| T20 | `no_probe.cfg` | the client does not see that its session ended | `EachChangeIsKnown` |
| T21 | `no_word_of_listening.cfg` | the program does not receive `listening` | `NoChangeIsMissed` |
| T22 | `notification_dropped.cfg` | the client drops the notifications | `NoChangeIsMissed` |
| T23 | `reads_at_notifications_alone.cfg` | the program reads its table at each notification, and not at `listening` | `NoChangeIsMissed` |
| T24 | `tells_at_send.cfg` | `listening` comes before the answer to the LISTEN | `NoChangeIsMissed` |

The fourth model is of a slot and of the program that follows it.

| Id | File in `spec/tla/replicate/mutants/` | Change | What is violated |
| --- | --- | --- | --- |
| T25 | `compares_with_what_it_would_say.cfg` | the client compares the slot with what it would say now, and not with what it said | `FailsForAReason` |
| T26 | `confirms_before_it_stores.cfg` | the program confirms a commit that it has not stored | `NothingIsDroppedTooEarly` |
| T27 | `counts_what_the_old_primary_said.cfg` | a position of the old primary counts for the log of the new one | `NoChangeIsMissed` |
| T28 | `forgets_the_slot_of_the_start.cfg` | the client does not note where the slot was when the program started | `FailsForAReason` |
| T29 | `looks_at_the_length_alone.cfg` | the client does not ask a new primary where its log took another way | `NoChangeIsMissed` |
| T30 | `no_probe.cfg` | the client waits for a session that is gone | `EachChangeIsStored` |
| T31 | `no_word_of_the_session.cfg` | the program does not learn of a new session | `EachOneIsWhole` |
| T32 | `starts_after_what_came.cfg` | the next session starts after the last commit that came | `NoChangeIsMissed` |
| T33 | `takes_any_slot.cfg` | the client goes on with a slot that is another one | `NoChangeIsMissed` |
| T34 | `tells_commits_alone.cfg` | the client confirms nothing by itself, so a quiet table holds back the log | `TheLogIsFree` |
| T35 | `tells_each_position.cfg` | the client confirms each position that the server says | `NothingIsDroppedTooEarly` |
| T36 | `tells_what_came.cfg` | the client confirms a commit when it comes | `NothingIsDroppedTooEarly` |

The fifth model is of transactions inside a transaction.

| Id | File in `spec/tla/nested_transactions/mutants/` | Change | What is violated |
| --- | --- | --- | --- |
| T37 | `back_to_no_savepoint.cfg` | the client goes back to a savepoint that the server never learned of | `EachSavepointIsThere` |
| T38 | `commit_behind_an_inner_one.cfg` | COMMIT goes out behind the statements of an inner transaction | `OnlyItsOwnErrorEndsOne` |
| T39 | `no_end_after_an_error.cfg` | the end of a transaction that failed never goes out | `EachSavepointIsThere` |
| T40 | `release_after_an_error.cfg` | a RELEASE goes out for a transaction that failed | `EachSavepointIsThere` |
| T41 | `savepoint_error_is_inside.cfg` | a savepoint that fails ends the transaction that it would start | `EachSavepointIsThere` |
| T42 | `send_during_a_cancel.cfg` | the next statements go out while a cancel is on its way | `CancelsStayInside` |
| T43 | `two_go_together.cfg` | the statements of two transactions go out together | `CancelsStayInside` |
