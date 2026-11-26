# Native VaultBridge contract

- Preserve `ios/GITSYNCMD_LICENSE` and the upstream provenance in `README.md`.
- Never add credentials, tokens, private keys, vault contents, or local repository
  paths to source control, logs, analytics, or the sync journal.
- Automatic workflows must be non-destructive: no force push, reset, checkout
  discard, or file deletion. They may combine edits only by the documented
  no-loss rules in `SYNC_RULES.md` (Robert, 2026-11-26); anything else stops
  for a choice. Keep those rules identical to the Git Sync Desktop plugin's
  copy and change both together.
- Keep local commit distinct from network push in the manual UI.
- Maintain backward-compatible decoding for persisted repository configuration.
- Validate changes with a native build, focused tests, a disposable Git remote,
  and an iPhone device build before replacing the shipped Flutter application.
