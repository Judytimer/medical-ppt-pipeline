# Security and data handling

This repository must not contain patient-identifiable data, real medical source decks, account credentials, private keys, production logs, delivery archives, or proprietary image libraries.

## Repository rules

- Use synthetic or explicitly authorized fixtures only.
- Keep real account profiles and machine-local adapters in ignored `*.local.*` or designated private files.
- Never commit WeChat AppSecret values, access tokens, hidden-watermark keys, cookies, or exported browser sessions.
- Treat generated images and reports as potentially sensitive until they have been reviewed.
- A technical `PASS` does not mean medical, privacy, copyright, or publication approval.

## Before making the repository public

1. Review the complete Git history, not only the current tree.
2. Scan for credentials, absolute local paths, account names, real PPT titles and image metadata.
3. Verify that every fixture and visual asset is synthetic, self-created, or licensed for redistribution.
4. Rotate any credential that may have entered Git history, even if the file was later deleted.
5. Re-run the repository allowlist and large-file checks.

Report a suspected exposure privately to the repository owner. Do not open a public issue containing the secret or affected medical material.
