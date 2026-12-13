# Security policy

## Reporting a concern

Please do not put security details in an issue, pull request, discussion or CI log. If GitHub shows **Security → Report a vulnerability** for this repository, use that private form.

If the form is unavailable, contact the maintainer through an existing private channel. If you have none, [open a contact request](https://github.com/maciekb/LyngView/issues/new?title=Private%20contact%20request) addressed to @maciekb. Ask only for a private channel. Do not include the affected feature, symptoms, logs, attachments or technical details in the request. Wait for a private channel before sharing the report.

In private, include the LyngView version or commit, tvOS version, relevant amplifier model and firmware, observed impact and any safe reproduction steps using synthetic data. Reports are assessed against the current `main` branch. There are no separate maintenance branches.

## Protecting personal information

- Remove hostnames, network addresses, device identifiers, local paths, account details and listening history from any material you share. Use synthetic track and preset names.
- Do not share signing files, certificates, provisioning profiles or account credentials, even privately.
- Use LyngView on a trusted local network. The amplifier uses unencrypted local connections. Do not expose its control interfaces to the internet.
- Use the [isolated simulator setup](Tests/README.md#safe-qa-entrypoint) for tests. Do not test against another person’s amplifier or interrupt playback without the owner’s permission.
