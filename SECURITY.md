# Security Policy

## Supported Versions

Only the latest release on the [Releases](../../releases) page gets security fixes. The app checks for updates once a day and can install them itself.

## Reporting a Vulnerability

Please **don't** open a public issue for security problems. Instead, use GitHub's private reporting: **Security → Report a vulnerability** on this repository.

Include what's affected (file or feature), how to reproduce it, and what an attacker could do. You'll get a reply as soon as possible, and a fix will be released before details are made public.

## Scope

In scope:
- The app, its scripts and the installer DMG.
- How downloads are verified (Wine wrapper and engine, Legendary, Visual C++ runtimes, app updates).
- Handling of sign-in codes, logs and problem reports, which are meant to have personal details removed.

Out of scope, so please report these upstream:
- Wine, Sikarugir, Apple D3DMetal, Steam, the Epic Games Store, Legendary and the games themselves.

Requests to bypass DRM or anti-cheat are out of scope and won't be accepted.
