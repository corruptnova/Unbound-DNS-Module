# WebUI with Tabs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One WebUI page with four tabs in a floating bar, as a test build for the owner's phone.

**Architecture:** `index.html` holds every page as a section; `nav.js` shows the one named after `#`. `common.js` gets `source()`, one reader per kind of state (status, network, blocked, lists, settings) that reads only while a page that shows it is on screen. One script per tab draws from those.

**Tech Stack:** Plain HTML, CSS and classic scripts; Playwright against the real `ctl.sh`.

**Spec:** `docs/superpowers/specs/2026-12-23-webui-tabs-design.md`

## Global Constraints

- No build step, no framework, nothing fetched from outside; no ES modules (`file://`).
- Text from lists, backups and logs only through `textContent`/`el()`.
- `ctl.sh` keeps its commands; no setting changes its meaning or default.
- Today's explanations stay word for word, behind "More".
- Stays on `claude/unbound-dns-kernelsu-module-0d5kfl`: not `main`, not a release, until the owner has used it and says so.

## Review Focus

1. Unsaved settings, then a change on another tab, or an app coming back to the foreground: nothing typed is lost. (Task 5)
2. Back pressed on a page opened from another tab's page: never leaves the WebUI early, never needs pressing through every tab visited. (Task 1)
3. A read that fails or is slow while tabs change: the page says so, reads don't pile up. (Tasks 1, 2)
4. Allow on a name in capitals, or under an allowed parent with an own block between. (Task 4)
5. A server with only an address, or the same row edited as text and back: refused with the reason, and still there to correct. (Task 5)

## Files

| File | Holds |
|---|---|
| `module/webroot/index.html` | all pages (`section.page[data-page][data-title]`), the bottom stack (`#toast`, `#apply-bar`, `nav#tabs`), `#busy` |
| `common.js` | as today, plus `source`, `act`, `busy`, `more texts` |
| `nav.js` | `Nav` |
| `home.js` | status card, three numbers, network row and page, recently blocked |
| `blocking.js` | lists, add a list, always/never block, the two at-once settings |
| `apps.js` | Apps without blocking (as today, loaded when shown) |
| `activity.js` | Blocked, Numbers, Log |
| `settings.js` | the settings form, server list, trust anchor, custom.conf, About |
| `backup.js` | Backup (moved out of `settings.js`) |
| `tests/webui/webui.test.cjs` | runs the parts side by side; same command line as today |
| `tests/webui/harness.cjs` | the fake phone and helpers |
| `tests/webui/part-*.cjs` | `nav`, `home`, `blocking`, `apps`, `activity`, `settings`, `backup` |

Gone: `app.js`, `blocked.html`, `blocked.js`, `apps.html`, `settings.html`.

## Interfaces

- `Nav.go(path)`, `Nav.page` (`'settings/dns'`), `Nav.tab`, `Nav.onShow(fn(path))`, `Nav.up()`.
  Paths: `home`, `home/network`, `blocking`, `blocking/{add,always,never,apps}`, `activity`, `activity/{numbers,log}`, `settings`, `settings/{dns,privacy,networks,cache,backup,advanced,about}`. A path without a section of its own shows its tab's.
- History is `[home]`, `[home, tab]` or `[home, tab, page]`; `history.state.depth` is 0 to 2. Another tab from depth 2: `history.go(-1)`, then replace.
- `source({ args, every, pages })` → `{ value, refresh(), draw(fn(value, before)), fail(fn(error)) }`; `pages` is a test on the path. One read at a time; one asked for meanwhile follows it.
- `act(fn, okText)` runs one action with the progress line, then refreshes what is on screen. `busy(text, fn)` does it behind the overlay.
- `setNow(key, value)` in `common.js` applies one key at once; when the settings are read anew, `fill()` in `settings.js` keeps every field with a change of its own.
- `allowState(name, allow, block)` → `'own'`, `'parent'` or `''`.

## Tasks

### Task 1: One page, tabs, Back

- [ ] Split the test into harness, parts and runner; the old checks still pass on the old pages.
- [ ] `part-nav`: each tab and each row opens the page with its title; Back from `settings/dns` → `settings` → `home`; from `settings/dns` a tap on Blocking, then Back → `home`; a tap on the current tab from a page of it → the tab, again → scrolled to the top; a reload stays on the page; the last control of every page, scrolled to, ends above the bar; field focused and viewport 844→500: `#tabs` hidden, back to 844: shown; no sideways scrolling at 320 px and at 390 px with `font-size: 130%`.
- [ ] Run it: fails (no `#tabs`). Write `index.html`, `style.css`, `nav.js`, `source`. Passes. Commit.

### Task 2: Home and This network

- [ ] Today's status, warning, Network and poll checks, with `#redirect-switch` for the button, the good state's text being the resolver's name, and the Network checks on `home/network`. New: the Blocked number reads "Off" while recording is off; three latest names while it is on.
- [ ] `home.js`. Passes. Commit.

### Task 3: Blocking and Apps without blocking

- [ ] Today's list, allowlist, own blocklist, rollback and apps checks at their new places. New: a list's address and Remove show after a tap; a preset already there reads "Added"; `BLOCK_DOH` and `BLOCK_ANSWER` apply at once.
- [ ] `blocking.js`, `apps.js`. Passes. Commit.

### Task 4: Activity

- [ ] Today's recording, statistics, cache and log checks. New: Allow → `allow.list` has the name, the button reads "Allowed", again → gone; `X.Tracker.net` counts as `x.tracker.net`; under an allowed parent "Allowed" is no button; with an own block between it is "Allow".
- [ ] `activity.js`. Passes. Commit.

### Task 5: Settings and Backup

- [ ] Today's settings and backup checks. New: each key of `ctl.sh settings` has exactly one control; a change kept across tabs, with the dot, and across `BLOCK_DOH` applied meanwhile; a refused change stays in the form; rows add, edit and remove servers and match the text form; the list's lines say what is set.
- [ ] `settings.js`, `backup.js`. Passes. Commit.

### Task 6: Docs, review, test build

- [ ] README "Use", `docs/DEVELOPMENT.md`, `CHANGELOG.md` (`## Unreleased`), `docs/HANDOFF.md` (r6 out; this waits for the owner; hotspot: devices with their own encrypted DNS are let through).
- [ ] Look at light and dark pictures of every page; compare texts and controls with the pages of r6; both shellcheck commands; full suite.
- [ ] Push; CI green, emulator included; send the owner the zip.
