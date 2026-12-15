# Native VaultBridge contract

- Preserve `ios/GITSYNCMD_LICENSE` and the upstream provenance in `README.md`.
- Never add credentials, tokens, private keys, vault contents, or local repository
  paths to source control, logs, analytics, or the sync journal.
- Automatic workflows must be non-destructive: no force push, reset, checkout
  discard, or file deletion. They may combine edits only by the documented
  no-loss rules in `SYNC_RULES.md` (Robert, 2026-11-26). A true clash keeps
  both versions and reports it afterwards (rule C; Robert, 2026-12-15); only
  the cases rule C lists stop for a choice. Keep those rules identical to the
  Git Sync Desktop plugin's copy and change both together.
- A sync run decides what to do about a failure in one place,
  `SyncFailure.classify`: retry quietly, repair and continue, or ask a person.
  Only "ask a person" may send a notification. Add new failure handling there,
  with a row in its table test, not as a branch in the coordinator.
- Keep local commit distinct from network push in the manual UI.
- Maintain backward-compatible decoding for persisted repository configuration.
- Validate changes with a native build, focused tests, a disposable Git remote,
  and an iPhone device build before replacing the shipped Flutter application.
