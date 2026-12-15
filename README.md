# VaultBridge

VaultBridge is a native SwiftUI iPhone app that safely synchronizes folders and
Obsidian vaults with Git. Its primary interface describes outcomes in ordinary
language while keeping normal Git controls available to experienced users.

## Get started

The public release contains source code and an **unsigned** IPA. The IPA cannot
be installed unchanged; build the app with your own Apple development team or
sign it with your own provisioning profile.

1. Follow [SETUP.md](SETUP.md) to install the app on an iPhone.
2. Prepare a GitHub, Forgejo/Gitea, GitLab, or other reachable Git repository.
3. In VaultBridge, add and clone that repository—or open an existing Git
   repository already stored on the phone.
4. Point Obsidian at the same folder.
5. Tap **Sync Now**. VaultBridge creates a local checkpoint before contacting
   the server and shows the phone and server commit IDs when it finishes.

The setup guide includes HTTPS tokens, SSH keys, on-device vault placement,
Git LFS, first-sync behavior, and common troubleshooting. For build-only and
command-line signing details, see [BUILDING.md](BUILDING.md).

For Obsidian on macOS, Windows, or Linux, use the
[Vault Git Sync (Desktop) companion plugin](https://github.com/haivri/obsidian-git-sync-desktop).
It saves local edits, merges remote updates, and pushes through Git and Git LFS.
Configure both devices with the same remote and branch, then sync before
switching devices. The desktop plugin is available as a GitHub release and is
not listed in the Obsidian community directory.

## Safety model

The vault screen has one button, **Sync Now**. It saves this phone, checks the
server, brings server changes in (a fast-forward when only the server moved, a
merge commit when both sides moved), uploads, and verifies. It changes only
when a person must choose: **Review your files**.

- A merge never rewrites phone commits, so the commit ID shown as proof of a
  save stays valid. Rebase remains an explicit "Advanced" tool in the drawer.
- Uploading checks the server first. A server that moved is reported in plain
  language and combined by the next sync instead of looping on a rejected push.
- VaultBridge never force-pushes.
- Combine and Emergency Replace contact the server before touching any phone
  file, so an offline device cannot strand edits in a stash. Edits that must be
  set aside are recorded as **sheltered edits**, shown on the vault screen, and
  put back automatically by the next sync or when a combine finishes.
- Replacing phone files from the server requires `REPLACE` and first preserves
  HEAD in `refs/vaultbridge/recovery/…` plus dirty and untracked files in a stash.
  Restoring that backup protects the current files the same way first, so it is
  always reversible.
- A true clash keeps both versions and says so afterwards
  ([SYNC_RULES.md](SYNC_RULES.md), rule C). Only a file renamed two different
  ways, or a branch merged by hand, asks for a choice. Revert lives in the
  expert drawer.

Automatic sync performs checkpoint → fetch → classify → merge → normal push.
It stops only for sign-in, host trust, a safety check, a file renamed two ways,
or recovery approval. Notes still being written, a server that moved during
the upload, a lost connection and a leftover Git lock are handled inside the
run or retried quietly. Runs are
journaled without filenames, URLs, credentials, or document contents. Work that
leaves the foreground holds a background assertion whose expiration cancels the
work cleanly and, on iOS 26, may continue as a system continued-processing task.

## Saving, review, and recovery

A single status card shows the next useful action. **All saved — you’re all set**
appears only after a fresh check confirms the same commit on the phone and
server, a clean working copy, and hydrated attachments. Offline saves remain
local; automatic retries back off. iOS controls when background work can run.

Edits that fit together are combined automatically, following
[SYNC_RULES.md](SYNC_RULES.md): changes on different lines, a tick plus a
rewording, lines both devices added, and Obsidian settings all combine with no
question. When both devices reworded the same line, both wordings are kept
(the other device’s first) and the sync carries on. The vault then shows
**Kept both versions in N files** with **Review** and **Dismiss**; Review
offers keep both, this iPhone’s only, or the other device’s only for each
file. An attachment changed on both devices keeps this iPhone’s file and saves
the other beside it as `name (other device).ext`. Both histories remain
protected, and a note never shows conflict markers. The one-card choice
(**Keep iPhone’s**, **Keep other’s**, **Keep both**, with **More options** for
whole-file choices, manual editing and separate files) remains for a file
renamed two different ways and for a branch merged by hand.

Ordinary editing of a note that arrived from another device saves without a
prompt. A save pauses only when a note goes back to an older version, loses
most of its text, a received file is deleted, or many files are deleted at
once. Keep what is on the iPhone or bring back the other device's version. **Recover previous work** is available outside Git tools and
restores an individual file while protecting its current bytes first.

## Requirements

- Xcode 26 or newer
- iOS 17 or newer
- A Git remote reachable over HTTPS or SSH

Public builds have no analytics endpoint and no hosted OAuth service. A Git
personal access token works without any external VaultBridge service.

## Origin and license

VaultBridge includes work originally imported from
[CodyBontecou/GitSync.md](https://github.com/CodyBontecou/GitSync.md) commit
`5322cb334cc543071ee941c0295f6afc37560ca0`. Its original MIT notice is preserved
at `ios/GITSYNCMD_LICENSE`.

VaultBridge is MIT licensed. Dependencies retain their own licenses; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).


## Protected text and selective recovery (1.2.0)

Protection now persists per incoming note across unrelated syncs and restarts.
Removing or replacing protected Markdown text requires review, including a
missing timestamp alongside another edit. Reopening a received completed task, changing other task states, or editing protected
sentences can require approval. Checking an otherwise unchanged task is recognized
as completion and does not trigger a text-loss prompt. The review displays the lost
text and rejects decisions made against older file or staged versions. Additions,
line-ending conversion, and reordering unchanged text do not trigger text-loss
review. Explicitly approved losses do not produce recurring prompts after saving.

**Recover previous work** now starts with searchable notes, including deleted
notes. Open a version, select changes, and inspect the result before restoring.
Other text and newer checkboxes remain current. Whole-file replacement remains a
separate explicit action. Current bytes are protected first; local recovery copies
also appear in note history. Nothing uploads until you sync. Selective previews
support UTF-8 notes up to 4 MiB and bounded line comparisons. Whole-file recovery
remains available when a selective preview cannot be displayed. Obsidian File
Recovery snapshots remain separate, in Obsidian's File recovery settings.

The vault’s **Sync details** and the dashboard show local-save and full-verification
times with the date and timezone. Offline saves and background activity do not make an old
verification look new. Existing vault configuration and protection records remain
compatible; missing legacy timestamps are shown as unknown.

## Tappable merge review and live sync status (1.3.0)

Tap the iPhone or Server text card to keep that version. Tap both cards to keep
both copies, or tap again to deselect. Each matched Markdown task has its own
choice, including checked, unchecked, and custom task states. Independent edits
still combine in a preview using the shared ancestor. Overlapping changes require
choices, and nothing is written until **Save merged file**. Selecting both retains
both originals verbatim; inspect the result for duplicate tasks.

**Sync details** explains pending local edits, saved versions, local-save time,
server-check time, full verification, and the latest local inspection. Technical
commit IDs are available in a secondary disclosure. While the vault screen is
active and idle, local status is inspected at most once per 15 seconds; this does
not fetch, upload, or resolve anything. Network checks keep the existing cadence.

During sync, a stage bar shows checking, local saving, getting/combining server
updates, uploading, and final verification. It reports actual workflow stages,
not a transfer percentage or a prediction of time remaining. Verification remains
in progress until files and attachment backups are checked. Interrupted or failed
runs never display a completed bar.

## Frictionless sync (1.4.0)

Sections above that describe 1.2.0 and 1.3.0 review prompts are superseded by
[SYNC_RULES.md](SYNC_RULES.md). Editing a received note no longer asks for
review, protection ends once the iPhone saves its own version, and safe
combinations finish without the review screen. The debug log records why a
sync paused (reason and file count only).

## Self-driving sync (1.5.0)

**Less work.** A sync with nothing to do walks the vault once and contacts the
server once. One edited note takes four walks, two fetches and one upload. The
safety check no longer re-reads every received file or writes copies into the
repository, the list of attachments is cached, and the attachment server is
asked only about attachments it has not confirmed (a full check runs weekly,
after an app update, and from Git Tools). **Sync details** shows how long the
last sync took; the debug log has per-step timings and counts, never names.

**Fewer stops.** Each run decides in one place whether a problem is retried
quietly, repaired inside the run, or needs a person. Notes still being written
are saved again. An upload refused because the server moved is combined again.
A lost connection waits and resumes when the connection returns. A leftover
Git lock older than two minutes is cleared. None of these notify. A true clash
keeps both versions (rule C in [SYNC_RULES.md](SYNC_RULES.md)); the vault then
shows **Kept both versions in N files** with **Review** and **Dismiss**. Sync
still stops for sign-in, host trust, a safety check, a file renamed two
different ways, and recovery approval.

**In the background.** With automatic sync on for a vault, the app syncs
settled edits while it is open (unchanged for 15 seconds) and checks the server
every ten minutes. While it is closed, iOS background refresh runs a sync when
iOS chooses to, typically a few times a day. iOS stops background refresh for
an app that was force-quit, in Low Power Mode, and when Background App Refresh
is off in Settings.

**Status.** While a sync works, the card shows a spinner and one playful word
that fits the step. VoiceOver reads the plain step, and **Sync details** shows
"Step N of 5" with the plain description. Results, problems, notifications and
logs are always plain.
