# Backup and Restore: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Save the module's choices to one file in Download, and restore them from there.

**Architecture:** `module/lib/backup.sh` writes the file, and reads one into checked files in a folder of its own in `run/`; `ctl.sh` installs those under the apply lock, through `backup_files` / `apply_with_rollback`. A card in Settings.

**Tech Stack:** BusyBox ash and awk, `dropexec read`, plain JS, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-22-backup-restore-design.md`

## Global Constraints

- Folder `DOWNLOAD="${UNBOUND_DOWNLOAD:-/data/media/0/Download}"`; media user `MEDIA_UID=1023`; file mode 0660, owner 1023:1023.
- Names read: `unbound-dns-backup-` then 1-64 of `[A-Za-z0-9 ._()-]`, then `.txt`.
- File version 1; at most 64 MB (67108864 bytes); local lists at most 32 MB together.
- The file is only read with `dropexec read 1023 1023 DOWNLOAD NAME 67108864`.
- Checks are the existing ones: `setting_valid`, `valid_forwarder`, `valid_name`, `valid_url`, `blocklist.awk`, `valid_package`, and `custom.conf`'s, shared with `custom-set`.
- Never in the file: `REDIRECT`, `PRIVATE_DNS_SAVED*`, `LAST_UPDATE*`.
- Locks in the order apply, update, apps.
- Commit messages end with only the `Co-Authored-By` line.

## Review Focus

1. Unbound refuses the restored custom.conf: every file goes back, lists, apps and local lists too. (Task 2)
2. The file is swapped between preview and restore: refused. (Task 2)
3. A link, a folder or a pipe with a backup's name in Download: never opened by root. (Task 1, 2)
4. Lines ending in CR LF, "(1)" in the name: restored. (Task 2)
5. An update runs meanwhile: neither loses the other's change. (Task 2)

---

### Task 1: Saving

**Files:** Create `module/lib/backup.sh`, `tests/test_ctl_backup.sh`; Modify `module/ctl.sh` (`backup-save`, `backups`).

**Interfaces:** Produces `backup_write FILE` (skipped names in `$_bskip`), `valid_backup NAME`; `ctl.sh backup-save` -> `{"ok":true,"name":"..","skipped":["name"]}`; `ctl.sh backups` -> `{"backups":[{"name":"..","size":N}]}`, newest name first.

- [ ] Write the tests: the file's sections and values, owner and mode, no redirect or private DNS lines, a taken name not overwritten, no Download folder: says so, a full folder: nothing left behind, local files left out are named, `backups` lists only plain files with a right name.
- [ ] Run, see them fail. Implement. Run. Commit.

### Task 2: Reading and restoring

**Files:** Modify `module/lib/backup.sh`, `module/ctl.sh` (`backup-show`, `backup-restore`, `custom_check`, `restore_files`, `apply_with_rollback`), `tests/test_ctl_backup.sh`.

**Interfaces:** Produces `backup_read NAME` -> folder `$_bd` with `settings servers sources allow block apps custom.conf local/`, facts in `$_bd/info`, notes in `$_bd/notes`; `ctl.sh backup-show NAME` -> `{"ok":true,"name","id","saved","module","resolver_label","servers":[..],"lists":[names],"allow":N,"block":N,"apps":N,"custom":bool,"local":[..],"notes":[..]}`; `ctl.sh backup-restore NAME [ID]` -> as `settings-apply`.

- [ ] Write the tests: a round trip onto a phone with other choices; each invalid line left out and noted; refused files; swapped file; rollback; the redirect and private DNS unchanged; a list without a copy downloaded; an old list's copy removed.
- [ ] Run, see them fail. Implement. Run with `test_ctl_settings.sh`, `test_ctl.sh`. Commit.

### Task 3: The card and the docs

**Files:** Modify `module/webroot/settings.html`, `settings.js`, `style.css`; `tests/webui/webui.test.cjs`, `tests/emulator/smoke.sh`, `README.md`, `CHANGELOG.md`, `docs/DEVELOPMENT.md`, `docs/HANDOFF.md`.

- [ ] WebUI checks: save, listed, preview with notes, restore with a second tap, the form shows the restored values. Emulator: save, change a setting, restore, the setting is back and the file is readable through `/sdcard`.
- [ ] Run, see them fail. Implement. Docs. Full suite, WebUI test, both shellchecks. Commit.
