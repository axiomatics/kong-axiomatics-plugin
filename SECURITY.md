# Security policy

## Reporting a vulnerability

Please do not report security issues in a public issue or pull request. Report them privately
through the [Axiomatics customer support portal](https://support.axiomatics.com/), marked as a
security issue, or, where it is offered on this repository, through GitHub's private vulnerability
reporting (**Security → Report a vulnerability**). Include the plugin's version, Kong's version, and
the steps to reproduce.

For help that isn't a vulnerability: Axiomatics customers use the
[customer support portal](https://support.axiomatics.com/); everyone else opens a GitHub issue.

## Scope

The plugin is a policy enforcement point: it builds authorization requests from what Kong
receives, asks Axiomatics ADS, and enforces the answer. In scope: anything that lets a request
through that ADS denied or wasn't asked about, a request that reaches ADS with attributes the caller
could forge, and secrets or personal data written where they shouldn't be.

The plugin relies on assumptions that are documented, not vulnerabilities:

- **The plugin verifies the token itself** (issuer, audience, RS256 signature from the issuer's
  JWKS, expiry); a deployment that sets no issuer or audience is refused by the schema.
- **Fail closed.** No answer from ADS is a deny.
- The rest are listed in [spec/connector-settings.md](spec/connector-settings.md#assumptions).

## Supported versions

The latest released version receives fixes. `kong-axiomatics-plugin` 0.1 (the plugin this
repository held before 2.0) is no longer maintained: see [MIGRATION.md](MIGRATION.md).

| Package | Current version |
|---|---|
| `kong-plugin-axiomatics-authz` (LuaRocks) | 2.0.0 |

## How we check

Every change runs luacheck, the unit tests and the LuaRocks package build (`.github/workflows/ci.yml`).
Axiomatics' connectors repository also runs static analysis, dependency and secret scans, and the
end-to-end and conformance tests against ADS before each release.
