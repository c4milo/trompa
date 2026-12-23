//! Conversations with PostgreSQL 16.16, recorded by `tools/record_conversations.py`. Do not edit this
//! file: run the script again.
const Conversation = @import("conversation.zig").Conversation;

pub const conversations = [_]Conversation{
    .{
        .name = "a statement takes longer than its timeout",
        .wait = .timeout,
        .client = &.{
            "P\x00\x00\x00\x1b\x00SELECT pg_sleep(60)\x00\x00\x00B\x00\x00\x00\x10\x00\x00\x00\x01" ++
                "\x00\x01\x00\x00\x00\x01\x00\x01E\x00\x00\x00\x09\x00\x00\x00\x00\x00S\x00\x00\x00\x04",
            "P\x00\x00\x00,\x00INSERT INTO item VALUES (3, 'three')\x00\x00\x00B\x00\x00\x00\x10\x00" ++
                "\x00\x00\x01\x00\x01\x00\x00\x00\x01\x00\x01E\x00\x00\x00\x09\x00\x00\x00\x00\x00S\x00" ++
                "\x00\x00\x04",
        },
        .server = "1\x00\x00\x00\x042\x00\x00\x00\x04E\x00\x00\x00mSERROR\x00VERROR\x00C57014\x00Mcanceling" ++
            " statement due to statement timeout\x00Fpostgres.c\x00L3418\x00RProcessInterrupts\x00" ++
            "\x00Z\x00\x00\x00\x05I1\x00\x00\x00\x042\x00\x00\x00\x04C\x00\x00\x00\x0fINSERT 0 1\x00Z" ++
            "\x00\x00\x00\x05I",
        .has_row = true,
    },
    .{
        .name = "a statement is canceled",
        .wait = .canceled,
        .client = &.{
            "P\x00\x00\x00\x1b\x00SELECT pg_sleep(60)\x00\x00\x00B\x00\x00\x00\x10\x00\x00\x00\x01" ++
                "\x00\x01\x00\x00\x00\x01\x00\x01E\x00\x00\x00\x09\x00\x00\x00\x00\x00S\x00\x00\x00\x04",
        },
        .server = "1\x00\x00\x00\x042\x00\x00\x00\x04E\x00\x00\x00hSERROR\x00VERROR\x00C57014\x00Mcanceling" ++
            " statement due to user request\x00Fpostgres.c\x00L3438\x00RProcessInterrupts\x00\x00Z" ++
            "\x00\x00\x00\x05I",
        .has_row = false,
    },
    .{
        .name = "a statement of a transaction is canceled",
        .wait = .canceled,
        .client = &.{
            "P\x00\x00\x00\x0d\x00BEGIN\x00\x00\x00B\x00\x00\x00\x10\x00\x00\x00\x01\x00\x01\x00\x00" ++
                "\x00\x01\x00\x01E\x00\x00\x00\x09\x00\x00\x00\x00\x00P\x00\x00\x00\x1b\x00SELECT pg_slee" ++
                "p(60)\x00\x00\x00B\x00\x00\x00\x10\x00\x00\x00\x01\x00\x01\x00\x00\x00\x01\x00\x01E\x00" ++
                "\x00\x00\x09\x00\x00\x00\x00\x00S\x00\x00\x00\x04",
        },
        .server = "1\x00\x00\x00\x042\x00\x00\x00\x04C\x00\x00\x00\x0aBEGIN\x001\x00\x00\x00\x042\x00\x00" ++
            "\x00\x04E\x00\x00\x00hSERROR\x00VERROR\x00C57014\x00Mcanceling statement due to user req" ++
            "uest\x00Fpostgres.c\x00L3438\x00RProcessInterrupts\x00\x00Z\x00\x00\x00\x05E",
        .has_row = false,
    },
    .{
        .name = "the wait for a standby is canceled at the Sync",
        .wait = .standby_canceled,
        .client = &.{
            "P\x00\x00\x00,\x00INSERT INTO item VALUES (3, 'three')\x00\x00\x00B\x00\x00\x00\x10\x00" ++
                "\x00\x00\x01\x00\x01\x00\x00\x00\x01\x00\x01E\x00\x00\x00\x09\x00\x00\x00\x00\x00S\x00" ++
                "\x00\x00\x04",
        },
        .server = "1\x00\x00\x00\x042\x00\x00\x00\x04C\x00\x00\x00\x0fINSERT 0 1\x00N\x00\x00\x00\xe4SWARNI" ++
            "NG\x00VWARNING\x00C01000\x00Mcanceling wait for synchronous replication due to user requ" ++
            "est\x00DThe transaction has already committed locally, but might not have been replicate" ++
            "d to the standby.\x00Fsyncrep.c\x00L321\x00RSyncRepWaitForLSN\x00\x00Z\x00\x00\x00\x05I",
        .has_row = true,
    },
    .{
        .name = "the wait for a standby is canceled at the COMMIT",
        .wait = .standby_canceled,
        .client = &.{
            "P\x00\x00\x00\x0d\x00BEGIN\x00\x00\x00B\x00\x00\x00\x10\x00\x00\x00\x01\x00\x01\x00\x00" ++
                "\x00\x01\x00\x01E\x00\x00\x00\x09\x00\x00\x00\x00\x00P\x00\x00\x00,\x00INSERT INTO item " ++
                "VALUES (3, 'three')\x00\x00\x00B\x00\x00\x00\x10\x00\x00\x00\x01\x00\x01\x00\x00\x00\x01" ++
                "\x00\x01E\x00\x00\x00\x09\x00\x00\x00\x00\x00P\x00\x00\x00\x0e\x00COMMIT\x00\x00\x00B" ++
                "\x00\x00\x00\x10\x00\x00\x00\x01\x00\x01\x00\x00\x00\x01\x00\x01E\x00\x00\x00\x09\x00" ++
                "\x00\x00\x00\x00S\x00\x00\x00\x04",
        },
        .server = "1\x00\x00\x00\x042\x00\x00\x00\x04C\x00\x00\x00\x0aBEGIN\x001\x00\x00\x00\x042\x00\x00" ++
            "\x00\x04C\x00\x00\x00\x0fINSERT 0 1\x001\x00\x00\x00\x042\x00\x00\x00\x04N\x00\x00\x00" ++
            "\xe4SWARNING\x00VWARNING\x00C01000\x00Mcanceling wait for synchronous replication due to" ++
            " user request\x00DThe transaction has already committed locally, but might not have been" ++
            " replicated to the standby.\x00Fsyncrep.c\x00L321\x00RSyncRepWaitForLSN\x00\x00C\x00\x00" ++
            "\x00\x0bCOMMIT\x00Z\x00\x00\x00\x05I",
        .has_row = true,
    },
    .{
        .name = "the wait for a standby is canceled in a query",
        .wait = .standby_canceled,
        .client = &.{
            "Q\x00\x00\x00)INSERT INTO item VALUES (3, 'three')\x00",
        },
        .server = "N\x00\x00\x00\xe4SWARNING\x00VWARNING\x00C01000\x00Mcanceling wait for synchronous repli" ++
            "cation due to user request\x00DThe transaction has already committed locally, but might " ++
            "not have been replicated to the standby.\x00Fsyncrep.c\x00L321\x00RSyncRepWaitForLSN\x00" ++
            "\x00C\x00\x00\x00\x0fINSERT 0 1\x00Z\x00\x00\x00\x05I",
        .has_row = true,
    },
};
