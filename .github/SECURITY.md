# Security Policy

> [!WARNING]
> **Garlic is early pre-alpha. It uses Blood's cryptography and TLS, which are unaudited. Do not use them in production.**

## Report a vulnerability

Report it privately through [GitHub Security Advisories](https://github.com/garlic-blood/garlic-api/security/advisories/new). Please don't open a public issue. Include:

- The commit of garlic-api you use, and `blood --version`.
- Your operating system and architecture.
- The smallest example that shows the problem, and what an attacker could do with it.

We'll acknowledge your report, work on a fix with you and agree when to make it public. Only `main` gets fixes.

## What's in scope

Anything in this repository: its packages, examples and tools. Problems in Blood itself, its standard library or its packages, such as `http`, `tls` or `jwt`, go to [Blood](https://github.com/anomalyco/blood/security/advisories/new).
