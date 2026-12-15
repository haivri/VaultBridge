# Changelog

## 1.5.0

- Do far less work per sync. A sync with nothing to do walks the vault once and contacts the server once (before: three walks, two contacts). One edited note takes four walks, two fetches and one upload (before: about nine walks and three fetches).
- Stop re-reading every received file, and stop writing a copy of each into the repository, on every save and upload. Ask the server only about attachments it has not confirmed, with a full check weekly, after an app update and from Git Tools.
- Handle more inside the run without asking or notifying: notes still being written are saved again, an upload refused because the server moved is combined again, a lost connection waits and resumes when it returns, and a leftover Git lock is cleared.
- Keep both versions when the two devices truly clash, instead of pausing: both wordings of a reworded line (the other device's first), the edited note when the other device deleted it, and both files when an attachment changed on both. The vault shows "Kept both versions in N files" with Review and Dismiss. A file renamed two different ways, and a branch merged by hand, still ask.
- Combine when the other device changed an attachment that is already downloaded here; this used to stop the sync.
- Sync by itself: while the app is open, settled edits are saved and uploaded and the server is checked every ten minutes; while it is closed, iOS background refresh syncs when iOS allows it. Both follow the vault's automatic sync setting and pause in Low Power Mode.
- Show one playful word while syncing in place of the step counter and bar. Results and problems stay plain, VoiceOver reads the plain step, and Sync details shows the step and how long the last sync took.
- Git Sync Desktop 1.9.0 follows the same rule for clashes.

## 1.4.3

- Keep the step count and progress bar together, with the current activity on its own line. Longer messages wrap as text size increases.
- Switch directly between the saved status and live progress when sync starts or finishes. The progress explanation now lives under Sync details.

## 1.4.2

- Recognize unique moves of received files, including attachments whose full contents match their Git LFS hashes. Check the destination again before committing.
- Recognize a renamed note when it keeps the original lines in order, updates an embed to a verified moved attachment and may include new writing.
- Show the full path and last saved size for missing files, preview saved Markdown text and explain how keeping or restoring the files affects sync.
- Keep ambiguous moves, missing text and large deletion batches under review.

## 1.4.0

- Save ordinary edits to notes received from another device without a review. Rewording and ticking a line no longer raises "Human review needed".
- Pause before saving only when a note goes back to an older version, loses most of its text, a received file is deleted, or many files are deleted at once. Protection ends once the iPhone saves its own version.
- Combine safe overlaps automatically: adjacent lines, a tick plus a rewording, lines added at the same place, notes created on both devices, and Obsidian settings key by key.
- Replace the conflict review with one card: before, this iPhone and the other device with changed words marked, three equal buttons, and no confirm step. The detailed tools remain under More options.
- Keep this iPhone's text in a note while a choice is pending instead of conflict markers.
- Record the reason and file count of a paused sync in the debug log.
- Document the shared rules in SYNC_RULES.md.

## 1.3.0

- Select iPhone, Server, or both by tapping version cards; revise choices before saving.
- Review neighboring checkbox changes individually and display task states explicitly.
- Recognize task completion without treating it as lost text; retain protection for reopened tasks and missing timestamps.
- Preserve save and verification timestamps across persistence updates and reloads.
- Replace Git details with live, plain-language sync details and optional commit identifiers.
- Show actual sync stages and final verification; refresh local file status while the vault screen is active.

## 1.2.0

- Keep incoming-note protection across unrelated syncs and restarts.
- Review missing protected text and selectively restore note history while keeping newer edits.
- Display separate local-save and server-verification times.

## 1.1.4

- Add a per-vault Conflict Review preference, defaulting to merging into the original file.
- Offer two separate files first only when selected; every conflict still requires review and an explicit save.
- Preserve the preference across upgrades and concurrent sync metadata updates.

## 1.1.3

- Merge edits into one original file using the shared ancestor, preserving independent additions, task updates, and journal entries.
- Require a choice for overlapping edits and explicit saving of the preview.
- Separate the two-file copy action from the single-file merge flow.

## 1.1.2

- Preserve saved clone state when device protection or a file provider hides the repository temporarily.
- Reconnect an existing local Git repository when old versions cleared its clone metadata.
- Refuse to move or replace an occupied destination through the clone action.
- Show reconnect/download wording instead of declaring an existing vault un-cloned.

## 1.1.1

- Show line-numbered iPhone/server differences with unchanged text collapsed.
- Combine conflicting text by choosing each changed section, with editable choices and a complete result preview.
- Confirm whole-file replacements and offer local-only merge completion before recovery.
- Recover either original directly from a recent merge checkpoint.

## 1.0.0

- Native SwiftUI-only release.
- Plain-language, state-driven synchronization actions.
- Local checkpoint proof and separate upload action.
- Explicit rebase and merge choices with guided conflict wording.
- Guarded server replacement with recoverable Git ref and stash.
- Path-scoped Git/LFS staging for faster checkpoints.
- Durable sync phases and iOS background continuation.
- No analytics or hosted OAuth endpoint by default.
