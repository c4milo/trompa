# Security policy

## How to report a vulnerability

Use GitHub's private vulnerability reports: [open a report](https://github.com/c4milo/trompa/security/advisories/new).
It stays private between you and the maintainer. Do not open a public issue or a pull request for a vulnerability.

Say which version you use, what an attacker can do, and how to repeat it. A test or the bytes of the messages help
most.

## What to expect

One maintainer runs this project. You get an answer within 7 days. Within 30 days you learn whether the report is
confirmed, is not a vulnerability, or needs more information. The date of a fix follows from that. Advisories credit
the reporter, unless you decline.

## Supported versions

The latest release gets fixes. Before 1.0 there are no backports.

## In scope

The library in `src/` and the driver in `io/`. For example:

- A message of a server that makes trompa crash, read or write outside a buffer, or loop without end.
- A connection that trompa accepts with a wrong certificate, a wrong host name or a wrong login proof.
- A fall back to cleartext, or to a weaker login than the configuration asks for.
- A password or a value of a query that reaches the wrong server or the wrong request.
- An outcome of `committed` or `not_committed` that is false.

## Out of scope

- `tools/`, `bench/`, `examples/` and `spec/`, which are not part of the library.
- A program that stops at an assertion because it broke a rule of the API.
- What a configuration asks for in words, such as `.tls = .cleartext` or `.auth = .trust`.
- Bugs of PostgreSQL. Report those to [the PostgreSQL project](https://www.postgresql.org/support/security/).
