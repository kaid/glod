# Security Policy

## Reporting a vulnerability

Please do not report security vulnerabilities in public issues. Use GitHub's
private vulnerability reporting / Security Advisories for this repository, or
contact the maintainer directly if that is unavailable. Include:

- affected component(s) and version/commit
- reproduction steps or a proof of concept
- impact and any suggested mitigation

## Deployment checklist

- Set the **Base URL** in `/workspace/settings/general` (or `MUNINN_BASE_URL`)
  to your canonical HTTPS origin. It is used for canonical links, email links,
  Secure cookies and HSTS.
- Keep `muninn.toml`, the SQLite database and backups private; they contain
  SMTP/S3 credentials and password hashes. `muninn.toml` is written with 0600
  permissions and backup/restore scripts run with `umask 077`.
- Run behind TLS termination and keep dependencies/system packages updated.
- Do not set `MUNINN_SKIP_SETUP=1` on a fresh database unless you know the
  deployment already has a configured admin account.
- Enable GitHub private vulnerability reporting / Security Advisories for the
  published repository.

## Current hardening

- Setup is one-shot: `POST /setup` returns 403 after completion and
  `setup_initialize` refuses to run again.
- Passwords: minimum 8 characters, Argon2id with OWASP parameters
  (`m=19456 KiB, t=2, p=1`, 16-byte salt, 32-byte tag; versioned
  `argon2id$memory$passes$parallelism$salt$digest` records). Legacy
  `pbkdf2-sha256$...` / 60k records are accepted and transparently rehashed on login;
  constant-time digest comparison.
  Password changes/resets revoke all sessions for the user.
- Sessions: opaque 32-byte random IDs, HttpOnly + SameSite=Lax cookies, Secure
  when `base_url` is HTTPS, rotation on login/register/setup.
- CSRF: same-origin check on unsafe methods using Origin / Sec-Fetch-Site.
- Response headers: CR/LF neutralized in `set_header`/`add_header`; CSP includes
  `script-src-attr 'none'`, `form-action 'self'`, `frame-src 'none'`,
  `object-src 'none'`, `base-uri 'self'`, `frame-ancestors 'none'`.
- Story content: HTML sanitizer rejects script/event/javascript URLs and
  protocol-relative/backslash/control-char URLs; titles capped at 200 chars,
  subtitles 300, bodies 512 KB, cover URLs 600; comments/notes capped at 2000.
- Uploads: image magic + dimension checks (<= 12000 per side, <= 40 MP),
  5 MB default per-file limit, per-user upload rate limit (100/hour), uploader
  ownership for metadata/replace/delete (staff can manage all), theme archives
  capped at 16 MB / ratio 200.
- Rate limits (login/register/invite/forgot/verify/upload) are stored in the
  SQLite `rate_limits` table so they survive restarts and work across instances
  sharing a database.
- Telemetry: opt-in via `MUNINN_TELEMETRY=1`; stored only in process memory (span ring + topology counters); UI/API are admin-only (`/workspace/settings/telemetry/data`); static assets and telemetry API calls are excluded from tracing; no request bodies, headers, query strings or secrets are recorded.
- Themes: template-only (no `<script>`), escaped expressions by default,
  validated/scoped CSS (no `@import`, remote `url()`, `javascript:`), installed
  packages stored in SQLite and admin-only.

## Known residual considerations

- CSP still requires `'unsafe-inline'` for inline hydration/theme scripts and
  styles; a future nonce/hash rollout would remove that.
- CSRF has no per-form token (Origin/Sec-Fetch-Site check); very old browsers or
  header-stripping proxies may weaken that check.
- Rate limiting is keyed by username/email/uploader, not client IP; put a
  reverse-proxy/WAF rate limiter in front for hostile internet traffic.
- SMTP/S3 secrets are stored in SQLite/settings and bootstrap config (plaintext
  at rest); protect backups and disk access.
- Media library listing is shared; non-staff users can upload and manage their
  own uploads, while staff can manage all uploads.
