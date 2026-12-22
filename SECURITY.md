# Security Policy

## Reporting a vulnerability

Please do not report security vulnerabilities in public issues. Use GitHub's
private vulnerability reporting / Security Advisories for this repository, or
contact the maintainer directly if that is unavailable. Include:

- affected component(s) and version/commit
- reproduction steps or a proof of concept
- impact and any suggested mitigation

## Scope

This repository contains the Huginn framework, Runes, Andvari and Muninn. When
deploying Muninn:

- Set the **Base URL** in `/workspace/settings/general` (or `MUNINN_BASE_URL`)
  to your canonical HTTPS origin. It is used for canonical links, email links
  and secure cookie/HSTS behavior.
- Keep `muninn.toml`, the SQLite database and backups private; they contain
  credentials (SMTP/S3) and password hashes.
- Run behind TLS termination and keep dependencies/system packages updated.
- Do not set `MUNINN_SKIP_SETUP=1` on a fresh database unless you know the
  deployment already has a configured admin account.
