# Security Policy

## Reporting a vulnerability

[Report a vulnerability privately on GitHub](https://github.com/telometto/nix-config/security/advisories/new).
You can also open the repository's [Security Advisories](https://github.com/telometto/nix-config/security/advisories)
page and select **Report a vulnerability**.

Keep vulnerability details out of public issues, pull requests, and comments.
Use the private report for follow-up questions and coordinate public disclosure
with the maintainer.

## What to include privately

- The affected commit and file, module option, workload, or workflow.
- What access someone needs, what they could do, and who could be affected.
- A short explanation of the cause or steps to reproduce it locally with dummy
  data. A code reference is enough if reproduction would require live access.

If you find an exposed credential, report its location and the commit or
workflow run where you saw it. **Do not use, test, or copy the credential.**
Omit private keys, tokens, password hashes, and contents of `nix-secrets`
from all reports. Redact logs and screenshots before sharing them.

## Scope and supported revisions

This repository tracks a personal NixOS and Home Manager configuration on
`main`. Please check whether the issue affects `main` if you can do so safely.
Report exposed credentials even if they appear only in Git history.

Examples include a service exposed beyond its intended network, a MicroVM or
container gaining unintended host access, or a CI job leaking secrets. For
flaws in an upstream package, contact that project privately. Let the
maintainer know if this configuration also needs a fix or a dependency update.

Limit testing to systems you own or have explicit permission to test.
Publishing this configuration does not authorize testing the hosts, services,
or networks it describes.
