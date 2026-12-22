# Apps without blocking: Implementation Plan

> The rules changed after the review: see "How 1 works" in the design. The
> port and `interface-view` below were replaced by routing rules.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Settings page where chosen apps skip the blocking but still use Unbound.

**Architecture:** Unbound listens on a second loopback port answered from a view without the lists; the firewall sends chosen apps' uids there. The supervisor rebuilds the rules when the list changes.

**Tech Stack:** BusyBox ash, iptables, Unbound views, plain JS, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-22-apps-without-blocking-design.md`

## Global Constraints

- Port `APP_PORT=5337`; view name `apps`; list `lists/apps.list` (`APPS`).
- Rule per uid, in `UNBOUND_DNS`, after the RETURNs and before the general REDIRECT: `-p udp --dport 53 -m owner --uid-owner U -j REDIRECT --to-ports 5337`, the same for tcp.
- Package names: a letter first, then letters, digits, `_` and `.`, at least one `.`. Uids below 10000 (`uid % 100000`) never get a rule.
- Page title: `Apps without blocking`. Text: `These apps skip your blocklists and "Stop apps using their own encrypted DNS". Their lookups still go through Unbound, to the resolver you chose. Android shares answers between apps: for a while after one of these looks up a blocked name, other apps may reach it too.`
- The general rules, the exempt uids and the DoT block are unchanged when no app is chosen.
- Commit messages end with only the `Co-Authored-By` line.

## Review Focus

1. An app on the list is uninstalled and installed again (new uid): exempt again after a maintenance pass. (Task 2)
2. Two users have the app: both uids get rules. (Task 2)
3. The app shares a system uid (Settings): refused, with why. (Task 2)
4. An app dials 127.0.0.1:5337 itself: still blocked. (Task 1)
5. No `getPackagesInfo` in the manager: the page lists package names. (Task 3)

---

### Task 1: The unfiltered port

**Files:** Modify `module/lib/common.sh` (`APP_PORT`), `module/lib/daemon.sh` (`write_runtime_conf`), `module/conf/unbound.conf`; Test `tests/test_unbound_live.sh`, `tests/test_ctl.sh`.

**Interfaces:** Produces `APP_PORT`; `write_runtime_conf` writes, per address, `interface`, `interface-action ... allow`; for the main config (`$DATA/runtime.conf`) only, the same for `APP_PORT` with `interface-view ... apps`, and the `view:` clause (`view-first: no`, `local-zone: "apps.invalid." static`, `nodefault` for each zone of `LOCAL_BUILTIN`).

- [ ] Write the live checks: from a non-loopback address of the host, a listed name and a DoH name resolve on the app port and are NXDOMAIN on the main port; `localhost` answers on both; from 127.0.0.1 the app port blocks; blocked names are not logged for the app port. Stub check: runtime.conf has the lines for 127.0.0.1 and ::1; test-runtime.conf has no 5337.
- [ ] Run them, see them fail. Implement. Run `test_unbound_live.sh`, `test_ctl.sh`. Commit.

### Task 2: The list, the rules, the commands

**Files:** Modify `module/lib/common.sh` (`APPS`, `valid_package`), `module/lib/redirect.sh` (`app_uids`, `_nat_chain`, `exempt_list`), `module/lib/daemon.sh` (`redirect_tick`), `module/ctl.sh` (`apps`, `app-add`, `app-remove`, `settings` gains `"apps"`: how many); `tests/stubs/cmd` (`package list packages`); Create `tests/test_ctl_apps.sh`.

**Interfaces:** Consumes `APP_PORT`. Produces `ctl.sh apps` → `{"sdk":N,"apps":[{"package":"..","system":bool,"on":bool,"installed":bool}]}`; `app-add`/`app-remove` → `{"ok":true,"applied":bool}` or an error on stderr; marker `run/apps.changed`.

- [ ] Write `tests/test_ctl_apps.sh`: no app chosen: rules as before; add: both families, udp and tcp, after the last RETURN and before the general REDIRECT, both users' uids, no chain emptied while live, applied when the command returns; remove; reinstall with a new uid followed at maintenance; bad names, an app not installed and a system uid refused; no duplicate line; the JSON; added while the supervisor is stopped: `applied:false`, there at the next start.
- [ ] Run it, see it fail. Implement. Run it with `test_ctl_lifecycle.sh`, `test_ctl_daemon.sh`. Commit.

### Task 3: The page, the emulator, the docs

**Files:** Create `module/webroot/apps.html`, `module/webroot/apps.js`; Modify `settings.html`, `settings.js`, `style.css` if needed; `tests/webui/webui.test.cjs`, `tests/emulator/smoke.sh`, `README.md`, `CHANGELOG.md`, `docs/DEVELOPMENT.md`, `docs/HANDOFF.md`.

- [ ] Write the WebUI checks: the link in Settings with the count; without `getPackagesInfo` package names, with it labels; search; a switch adds and removes (apps.list); system apps behind "Show system apps"; a chosen, uninstalled app is listed and can be removed. Emulator: a blocked name resolves for a chosen app's uid and not for others; blocked again once removed.
- [ ] Run, see them fail. Implement. Docs. Full suite, WebUI test, both shellchecks. Commit.
