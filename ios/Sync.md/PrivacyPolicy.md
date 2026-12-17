# Vault Bridge Privacy Policy

Effective December 16, 2026

Vault Bridge is a Git client for iPhone and iPad. You choose the folders and Git services it connects to. The app does not require a Vault Bridge account. The standard release has no advertising, tracking or developer analytics endpoint.

## On your device

Vault Bridge reads and writes the folders you connect so it can compare, save, sync and recover files. It stores repository settings, folder permissions, branch and sync details, and Git author information locally. Git history and recovery copies can include earlier or deleted content. Other apps with access to the folder, your file provider and device backups may retain copies.

Passwords, tokens and SSH keys are stored using Apple Keychain. Repository history can include URLs and local paths in Keychain and may survive app removal or reinstallation.

## When you connect or sync

Vault Bridge contacts your chosen Git host and any configured large-file service. Depending on the operation, they receive network information such as your IP address, account and authentication information, repository and branch names, files, attachments, commit history, timestamps, and Git author name and email. SSH uses your private key locally to prove identity. If you use GitHub features, the app may request profile and repository information from GitHub.

Sync can run while the app is open or in the background when enabled. Check repository visibility and access before syncing. People with repository access can see pushed content and history. Public repositories can be read by anyone. Hosting and storage providers apply their own privacy and retention terms. If you choose a server operated by the developer, its operator can access data sent to that server.

## Diagnostics and support

The app keeps local diagnostic information such as timings, operation names, errors and a sync journal to help diagnose interrupted work. The journal keeps the latest entry per repository. Local notifications can display sync information on your device. Apple may process purchases and diagnostics according to your Apple settings.

Support is available at https://github.com/haivri/VaultBridge/issues. Issues are public. Share only a general description. Never post passwords, tokens, private keys, private URLs, notes or unredacted logs. GitHub and project maintainers can see what you post. You can edit your posts or ask the maintainers to remove them. GitHub may retain copies under its own policies.

## Your choices

Turn off automatic sync in Vault Settings to stop scheduled syncing for a vault. Choose Remove from VaultBridge to remove its configuration and associated repository credentials. External folders, local files, separate account credentials and repository history may remain. Remove unwanted files separately after backing up anything you need. Deleting the app removes its local app container, but Keychain items and backups may remain.

Revoke tokens, authorized apps or SSH keys at the Git host to stop access. Manage remote data and Git history with the repository owner or provider. Deleting a file from the current version does not erase earlier commits or other people's copies.

For privacy questions or deletion requests about support material, use the support link above without disclosing sensitive details. For data held by your chosen service, contact that service directly.
