# Specifications

The documents that trompa implements, unmodified. `SHA256SUMS` shows that they stay so:

```sh
shasum -a 256 -c SHA256SUMS
```

| File | Source | Read for |
| --- | --- | --- |
| `protocol.sgml` | `doc/src/sgml/protocol.sgml` of PostgreSQL's source, branch `REL_18_STABLE`, commit `aafb084b93aa5ac3b866ad75082be60bff79e40e` | the messages, and the order in which they can come |
| `copy.sgml` | `doc/src/sgml/ref/copy.sgml` of the same commit | the binary format of a COPY |
| `POSTGRESQL_COPYRIGHT` | `COPYRIGHT` of the same commit | the licence of the two files above |
| `rfc5802.txt` | the RFC Editor, by way of [chapulin](https://github.com/c4milo/chapulin)'s `docs/rfcs/` | SCRAM: its messages and its keys |
| `rfc5929.txt` | the same | the hash of a certificate that binds a login to TLS |
| `rfc7677.txt` | the same | SCRAM with SHA-256, and its example |

Where the documentation and the server's source differ, the code says so at the line that depends on
it. One such place is known: `NegotiateProtocolVersion` carries the major version and the minor version,
and the documentation names the minor version alone.
