# Credential inventory — where every secret lives on this machine

**Names and locations only. No values appear in this file, and none may be added.**

This is the answer to "where is that credential?" without opening a `.env` and
without pasting a secret into chat, a ticket, or a commit. Every file listed here
is gitignored; `scripts/detect-literal-credentials.ps1` and
`scripts/assert-no-staged-secrets.ps1` fail the build if a value ever reaches a
tracked file.

Verified 2026-12-03 against the running 0.3.9 stack.

---

## The four files

| File | Holds | Consumed by |
|---|---|---|
| `deploy/client-bundle/.env` | pacgate-api, deer-flow, nginx, db, OpenViking, legal connectors | `compose.prod.yaml` via `env_file: .env` |
| `deploy/client-bundle/qm-pacgate/.env` | qm core signing secrets, auth broker, SMTP, model lane | `compose.qm.yaml` via `env_file` + `environment:` |
| `deploy/client-bundle/qm-pacgate/.env.secrets` | `AUTH_PASSWORD_USERS` only | `compose.qm.yaml` via `env_file` with **`format: raw`** |
| `deploy/client-bundle/qm-pacgate/.qm-admin-credentials` | the qm operator login, in plain text | humans — see below |
| `deploy/client-bundle/.deer-flow-credentials` | deer-flow UI login (lives in deer-flow's SQLite, not `.env`) | `scripts/run-benchmark.ps1`, `test-model-picker-e2e.ps1` |

Two stacks, two `.env` files, because they are two compose projects rooted at two
directories. Four variables appear in **both** and must agree **by value** —
`scripts/test-cross-stack-credentials.ps1` enforces that.

### Why `.env.secrets` exists and why `format: raw` is mandatory

A scrypt hash is `scrypt$15$8$1$<salt>$<digest>`. Compose v2.24+ interpolates `$`
inside `env_file` values by default, so the hash arrives truncated and qm refuses
to boot with *"the hash for … was not produced by the password helper"*. Measured
2026-12-02 on Compose v5.8.1. `format: raw` is the fix; do not remove it.

---

## `deploy/client-bundle/.env`

### pacgate-api identity and signing

| Key | What it is |
|---|---|
| `PACGATE_DB_PASSWORD` | Postgres password for the `pacgate` role |
| `PACGATE_JWT_SECRET` | The key the API verifies tokens with |
| `PACGATE_SANITIZER_KEY` | Key material for the sanitizer (64 chars) |
| `PACGATE_TENANT_ID` | Tenant UUID |
| `PACGATE_API_EMAIL` / `PACGATE_API_PASSWORD` | The deployment admin login |
| `PACGATE_JWT_TOKEN` | Cached token; normally empty |
| `PACGATE_MATTER_ID` | A matter this identity can read (used by gates) |
| `PACGATE_SETUP_TOKEN` | One-time setup gate |
| `PACGATE_GENERATE_SETUP_TOKEN` | `1` = compose generates the setup token |
| `PACGATE_ALLOW_REGISTRATION` | Registration gate |
| `PACGATE_COOKIE_SECURE` | Cookie `Secure` flag |
| `GATEWAY_CORS_ORIGINS` | Comma-separated trusted browser origins |

### OpenViking (memory lane)

| Key | What it is |
|---|---|
| `OPENVIKING_ROOT_API_KEY` | Server root credential. **Cannot read or write memory on 0.5.x** — admin APIs only |
| `OPENVIKING_API_KEY` | What clients present. **Must be the account-scoped key, never the root key** |
| `OPENVIKING_SERVICE_KEY` | The account-scoped key issued by `scripts/ov-issue-service-key.ps1` |
| `OPENVIKING_USER_API_KEY` | The `pacgate` user key. Read only by `test-legal-journey.ps1`, but it is what makes the recall lane PASS — see below |
| `OPENVIKING_CONF_CONTENT` | Generated server config (contains the root key) |
| `OPENVIKING_BASE_URL` | **Dead key — nothing reads it.** Kept so an older `.env` does not look broken |

`OPENVIKING_API_KEY` and `OPENVIKING_SERVICE_KEY` must be **equal**. They were not
until 2026-12-03: `OPENVIKING_API_KEY` still held the root key, so deer-flow and the
qm sandbox would have authenticated as different principals and every `ov-*` call
would have failed `-32001`. Fixed; the cross-stack gate now passes.

### The two OpenViking identities, and why both exist

The 0.5.6 account-store cutover created a **new** user, `pacgate-service`, and the
service key resolves to it. But every memory written before the cutover lives under
the **old** user `pacgate` — 18 files that the new key cannot see. That is why the
legal-journey recall lane reported SKIP while the service was perfectly healthy: the
write went to `pacgate-service`, the probe was deduped against nothing, and the
pre-existing `recall-lane` memories were invisible.

`OPENVIKING_USER_API_KEY` carries the `pacgate` user key, so the journey reads the
memories that actually exist. Recreate it if lost:

```powershell
# root key can administer; list then create the user
curl -H "X-API-Key: $root" http://localhost:1933/api/v1/admin/accounts/default/users
curl -X POST -H "X-API-Key: $root" -H 'Content-Type: application/json' \
     -d '{"user_id":"pacgate","role":"admin"}' \
     http://localhost:1933/api/v1/admin/accounts/default/users
```

The response's `user_key` is the value for `OPENVIKING_USER_API_KEY`. It is 108
chars and starts `ZGVmYXVsdA.` (base64 of `default`).

### Legal connectors (all optional — absent means `available=false`, never an error)

`YUANDIAN_API_KEY`, `PKULAW_API_KEY`, `FYOPEN_API_KEY`, `COURTLISTENER_API_KEY`,
`VAQUILL_API_KEY`, `OPENCORPORATES_API_KEY`.

Read by `pacgate-search`'s `default_router()` from `env_file`. The canonical
documentation for these is the comment block above `env_file:` in
`compose.prod.yaml` — `scripts/test-connector-registry.ps1` scans that block and
fails if a documented key is one the code never reads. Keyless connectors that work
with no credential at all: `gleif`, `courtlistener`, `sec_edgar`, `eur-lex`.

### Model lane

`PACGATE_MODEL_MAIN`, `PACGATE_MODEL_MID`, `PACGATE_MODEL_LOW`,
`DEERFLOW_TITLE_INVOKE_TIMEOUT_S`.

---

## `deploy/client-bundle/qm-pacgate/.env`

### Signing secrets (all generated by `setup-qm.ps1`, 64 hex chars)

`CAPABILITY_SECRET`, `CONNECTOR_SECRET_KEY`, `CORE_SIGNING_SECRET`,
`PORTAL_IDENTITY_SECRET`, `SKILL_SIGNING_SECRET`, `AUTH_TOKEN_SECRET`,
`AUTH_CLIENT_SECRET`, `PORTAL_SESSION_SECRET`, `AUTH_SIGNING_JWK` (176 chars, a JWK).

`PORTAL_SESSION_SECRET` is also what `qm admin-login` signs its link with — it must
match the value the portal validates against, or the link 403s.

### Identity and access

| Key | What it is |
|---|---|
| `ADMIN_GRANTS` | `<email>:org_admin` — who is an operator |
| `AUTH_ALLOWED_EMAILS` | Who may sign in at all |
| `AUTH_EMAIL_FROM` | From-address on sign-in mail |
| `QM_PUBLIC_URL` | The **single** origin the portal accepts a sign-in POST from. Must be `basePort + 2` |
| `PUBLIC_API_URL` | Core's public API base |

### Sign-in transport

`SMTP_HOST`, `SMTP_USERNAME`, `SMTP_PASSWORD`.

**These point at `mailpit`, which 0.1.20 retired.** Email delivery is therefore
non-functional and the portal says *"Email delivery isn't configured"*. Sign-in
works through `AUTH_PASSWORD_USERS` instead. If real email is ever wanted, point
these at the firm's SMTP server — do not re-add a mailpit service.

### Model lane

`MODEL_API_KEY`, `OPENAI_API_KEY` (both `ollama-local` — Ollama needs no real key).

### Shared with the pacgate stack (must match by value)

`PACGATE_API_EMAIL`, `PACGATE_API_PASSWORD`, `OPENVIKING_ROOT_API_KEY`,
`OPENVIKING_SERVICE_KEY`, `OPENVIKING_API_KEY`.

### Other

`OPENVIKING_ACCOUNT`, `OPENVIKING_USER`, `FIRECRAWL_API_KEY`, `POSTGRES_PASSWORD`.

---

## `deploy/client-bundle/qm-pacgate/.env.secrets`

`AUTH_PASSWORD_USERS` — comma-separated `<email>:<scrypt-hash>`.

Generate with `new-password-user.ps1 -Email <addr> -Append`. It uses qm's own hash
helper, so the digest is one qm accepts. **Never** put this in `.env` or in a
compose `environment:` block — the `$` separators get interpolated away.

The script writes to `.env` by default; **move the line to `.env.secrets`** after
running it. That is the one manual step in the rotation.

---

## `deploy/client-bundle/qm-pacgate/.qm-admin-credentials`

`QM_ADMIN_URL`, `QM_ADMIN_EMAIL`, `QM_ADMIN_PASSWORD`, `QM_ADMIN_ROLE`.

The qm operator login, **in plain text**, because there is no other way to recover
it. The hash in `.env.secrets` is one-way, and `qm admin-login` cannot substitute:
it refuses any `publicUrl` that is not `https` or `localhost`, so on a LAN host it
throws *"admin-login requires an HTTPS public URL"*, and the token it mints is
audience-bound to `qm.config.jsonc`'s `publicUrl` (`localhost:8182`) while the
portal validates against `QM_PUBLIC_URL` (`pacgate-ai02:8182`).

Rotate with `new-password-user.ps1`, move the hash to `.env.secrets`, recreate
core, then update this file. Changing one without the other locks you out.

---

## `deploy/client-bundle/.deer-flow-credentials`

`DEER_FLOW_EMAIL`, `DEER_FLOW_PASSWORD`, `DEER_FLOW_ROLE`.

The deer-flow UI login. It lives in deer-flow's own SQLite
(`/app/backend/.deer-flow/data/deerflow.db`), **not** in `.env`. If that container's
data is reset, the admin is lost — recreate it through `/setup` and update this file.

---

## Verifying, without printing a value

```powershell
# Are the live credentials still VALID (not merely present)?
pwsh -File scripts/audit-e2e-credentials.ps1

# Do the two stacks agree on the shared four?
pwsh -File scripts/test-cross-stack-credentials.ps1

# Has any value leaked into a tracked file or the staged diff?
pwsh -File scripts/detect-literal-credentials.ps1
pwsh -File scripts/assert-no-staged-secrets.ps1
```

All four print tags and lengths, never values.

---

## Rules

1. **Never commit a value.** All four files are gitignored; keep it that way.
2. **Never paste a value into chat, a ticket, or a doc.** Name the key and the file.
3. **`restart` does not re-read `.env`.** Use `up -d --force-recreate`.
4. **Rotation is still outstanding** for the 2026-09-15 and 2026-10-15 exposures —
   see `plans/013-credential-rotation.md`. Both repos are public.
