# Security policy

## Supported versions

Security fixes are provided for the current 1.0.x release line. Pre-release builds and
older releases are not supported.

## Reporting a vulnerability

Please do not open a public issue for a suspected vulnerability.

- Use GitHub's private vulnerability reporting on this repository, or
- email **cigan1@gmail.com** with a description, reproduction steps, and the affected
  version.

Include the macOS version, the app version from About, and any relevant terminal output.
Do not include secrets, personal data, or customer data in a report.

## Response

This is a small, single-maintainer project. Reports are acknowledged and triaged on a
best-effort basis; there is no bug bounty, SLA, or guaranteed response time. If a report
is confirmed, the fix and disclosure timing will be coordinated with the reporter.

## Scope

The app runs a local login shell on a PTY and keeps scrollback in memory only. Relevant
areas include the PTY/session launcher, terminal parser and escape-sequence handling,
clipboard handling, config parsing, memory-pressure trimming, and the release/signing
pipeline. Vulnerabilities in macOS, the login shell, or programs run inside the terminal
are out of scope for this project.
