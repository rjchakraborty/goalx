# Security policy

## Supported versions

Security fixes are applied to the latest code on the `production` branch.

## Report a vulnerability

Do not open a public issue for a suspected vulnerability or exposed secret.
Use
[GitHub private vulnerability reporting](https://github.com/rjchakraborty/goalx/security/advisories/new)
and include:

- the affected component and version or commit;
- reproduction steps;
- expected and observed impact;
- any suggested mitigation;
- whether credentials or user data may be involved.

You should receive an acknowledgement through the private advisory. Please
allow time to reproduce, fix, and coordinate disclosure.

## Sensitive material

GoalX must never commit:

- service-account files or OAuth client secrets;
- Gemini, Stripe, GitHub, or other private API keys;
- Firebase App Check debug tokens;
- Android keystores or `key.properties`;
- Apple private keys, provisioning profiles, or signing certificates;
- disposable E2E account credentials;
- real user financial exports, screenshots, or logs.

Firebase client configuration contains public app identifiers, not server
credentials, but this repository still requires each contributor to generate
their own configuration to prevent accidental use of a maintainer backend.
