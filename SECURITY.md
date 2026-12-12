# Security policy

Child Monitor handles children's activity, so security reports are welcome and taken seriously.

## Reporting a problem

Please report it privately: open the repository's **Security** tab and choose **Report a vulnerability**
(https://github.com/itaibech/childMonitor/security/advisories/new). Don't open a public issue.

Include what you found, how to reproduce it, and what someone could do with it. You'll get a first reply within a
week. Please give us a reasonable time to fix it before you talk about it publicly.

## In scope

- The website (https://itaibech.github.io/childMonitor/) and the database functions and policies in `supabase/`.
- The Windows client in `agent/` and the scripts in `installer/`.
- Especially: reading or changing another home's data, sending activity as a laptop without its install code, and
  turning the client off or around as a standard Windows user.

## Out of scope

- Denial of service, spam, and findings that need a parent's own Google account or a laptop's administrator account.
- Getting past the web filter or time limits by means a parent can see (the client is a deterrent, not a lock).

## Checking a download

Each release on GitHub lists the SHA-256 of `ChildMonitor.zip` and is built by GitHub Actions with a signed build
attestation. See `installer/README.md` for how to check both.
