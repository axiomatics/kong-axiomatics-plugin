# Records demo: Kong + Axiomatics ADS, end to end

A records API behind Kong. The plugin verifies each caller's token, asks ADS, and lets the call
through only on Permit. ADS reads the user's role and department from the token itself and fetches
the record's owner and department from the API: the policy needs nothing else from Kong.

```mermaid
sequenceDiagram
    participant U as demo.sh (Alice, Bob, ...)
    participant K as Kong + axiomatics-authz
    participant I as Demo issuer
    participant ADS as Axiomatics ADS
    participant R as Records API
    U->>K: GET /protected/record?id=124 + Bearer token
    K->>I: issuer keys (JWKS, cached)
    K->>K: verify the token
    K->>ADS: api.method=GET, api.path, record.recordId=124, user.jwt=token
    ADS->>ADS: JWT connector: user.uid, user.role, user.department
    ADS->>R: HTTP connector: GET /record/124 -> owner, department
    ADS-->>K: Permit / Deny
    K->>R: forwarded on Permit (403 otherwise)
```

**Policy** ([ads/policy.alfa](ads/policy.alfa)): managers read every record; employees read their
department's records and their own; everything else is denied.

| User | Role | Department |
|---|---|---|
| alice | manager | Sales |
| bob | employee | Sales |
| carol | employee | Engineering |
| dan | employee | Finance |
| elena | employee | Finance |

## Run it

Needs Docker, and Axiomatics ADS 26.1 or later (its jar and a licence; the demo's attribute
connectors ship inside ADS).

```bash
cp example.env .env                                       # the password Kong and ADS share
cp <your ADS jar> ads/access-decision-service.jar         # git-ignored
cp <your ADS licence> ads/license/ads.license             # git-ignored
docker compose up -d --build --wait
./demo.sh
```

```
user     role         department  123 124 131 132
alice    manager      Sales        ok  ok  ok  ok
bob      employee     Sales        ok  ok  --  --
carol    employee     Engineering  --  ok  --  --
dan      employee     Finance      --  --  ok  ok
elena    employee     Finance      --  --  ok  ok
no token: 401  unprotected route: 200
```

Try your own calls with a user's token from `tokens/` (the demo issuer writes one per user when
it starts):

```bash
curl -i "http://localhost:8000/protected/record?id=124" -H "Authorization: Bearer $(cat tokens/carol.jwt)"
```

Change who may read what in [backend/data.json](backend/data.json) (records and users; restart
`records` and `issuer`) or in the policy ([ads/gen_domain.py](ads/gen_domain.py), then
`python ads/gen_domain.py` and restart `ads`). `docker compose down` stops everything.

## What's in it

| Piece | What it does |
|---|---|
| [kong.yml](kong.yml) | the records API with a protected route (the plugin) and an unprotected one; the plugin sends the token as `user.jwt` (`token_attribute`) and renames its attributes to the domain's (`api.method`, `api.path`, `record.recordId`) |
| [ads/](ads/) | ADS from your jar; the domain with the policy and three attribute connectors (JWT parser, HTTP, JSON parser) |
| [backend/](backend/) | the records API, and a demo token issuer (RS256 key made at start, OpenID discovery and JWKS) standing in for your identity provider |
| [demo.sh](demo.sh) | every user against four records, a call without a token, and the unprotected route |

For trying it out only: fixed demo password, verbose decision log (`decision_log: full`; the
token is redacted there), tokens valid for a year.
