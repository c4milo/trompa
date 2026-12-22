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
