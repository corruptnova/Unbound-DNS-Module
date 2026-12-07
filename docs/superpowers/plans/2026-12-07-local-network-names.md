# Local Network Names Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On Wi-Fi and Ethernet, lookups for local names (fixed names, private reverse zones, and a network-announced domain proven not to exist publicly) go to the network's own DNS servers, applied to the running Unbound without reloads; on by default with a Settings switch.

**Architecture:** A new library `module/lib/localnames.sh` keeps Unbound's runtime forwards for the local zones in step with the default network, using `unbound-control` (`local_zone_remove`, `forward_add +i`, `flush_zone`, and back). The supervisor re-reads the network (`netdns_read`, extended with transport and announced domains) only when a cheap fingerprint of the phone's addresses changes or at each maintenance pass, and re-applies after any reload or start. A new `dropexec prove` asks the running Unbound whether a name is proven not to exist.

**Tech Stack:** BusyBox ash / POSIX sh, BusyBox awk, C (`src/dropexec.c`), Unbound 1.26.2, vanilla JS WebUI, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-07-local-network-names-design.md`

## Global Constraints

- Setting `LOCAL_NAMES`, values `0`/`1`, default `1`, in `SETTING_KEYS`; changing it never reloads or restarts Unbound.
- Fixed zones, verbatim: `lan.` `home.arpa.` `internal.` `home.` `localdomain.`
- Private reverse zones, verbatim: `10.in-addr.arpa.`, `16.172.in-addr.arpa.` … `31.172.in-addr.arpa.` (16 zones), `168.192.in-addr.arpa.`, `d.f.ip6.arpa.`
- Built-in Unbound zones lifted while forwarding and restored after: `home.arpa.` and every private reverse zone above.
- Forward only when the default network's transports include `WIFI` or `ETHERNET` and not `VPN`, to at most 4 of its servers (IPv6 ones only when `ipv6_upstream`, as `netdns_read` already filters).
- An announced domain is forwarded only if it is a plain name (letters, digits, `-`, `.`), at most 4 labels, not an `arpa` name, and `dropexec prove` through the running Unbound reports NXDOMAIN with the AD bit; never while DNSSEC is off in settings or while in the network DNS fallback.
- Never touch the forward for `.` (the network DNS fallback's).
- On every change of what is forwarded: `flush_zone` each local zone.
- With `REBIND_PROTECT=1`: `options.conf` always has `private-domain: "<zone>"` for each fixed zone, whatever `LOCAL_NAMES` says.
- Settings copy, verbatim: switch "Ask the network for local names"; blurb "Names like printer.lan or nas.home.arpa go to your Wi-Fi's own DNS server, as they would without this module. Only names that can't exist on the internet."
- Log lines, once per change: `local names: asking ADDR... for ZONES` / `local names: off (REASON)`.
- No new process on a supervisor pass when the fingerprint is unchanged and no maintenance pass is due.
- Shellcheck (`-S warning -s dash`) silent; test-first; commit messages end with only `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`, no session links.

## Review Focus

- A network whose `Domains:` is `com`, `google.com`, `arpa` or garbage: never forwarded. Test in Task 4.
- Leaving Wi-Fi for mobile data: forwards removed and the built-in reverse zones restored, so `168.192.in-addr.arpa` is answered by Unbound again. Test in Task 4.
- The network DNS fallback switching back while local forwards are in place: they survive. Test in Task 4.
- A reload (settings, list update, Clear DNS cache) or an Unbound restart: local forwards come back without a network change. Test in Task 4.
- Domains listed with several names (`Domains: lan home.example`): each judged on its own. Test in Task 2.

---

### Task 1: Pin Unbound's runtime behaviour (live test)

**Files:**
- Test: `tests/test_unbound_live.sh`

**Interfaces:**
- Produces: a ledger note (in the task report) answering whether `set_option private-domain:` takes effect at run time on the host's Unbound; later tasks rely on the command sequence verified here.

- [ ] **Step 1: Write the live checks** after the network-DNS-server section (which already runs a second Unbound, "the network's DNS server", on `PORT+1`): give that server `local-data: "printer.lan. A 192.168.1.50"` and `local-data: "50.1.168.192.in-addr.arpa. PTR printer.lan."`, then on the main Unbound, as the module will:
  - before: `q +short -x 192.168.1.50` is empty (built-in zone answers) — `assert_eq "live: private reverse answered by Unbound itself" "" ...`;
  - `ubctl local_zone_remove 168.192.in-addr.arpa.`, `ubctl forward_add +i 168.192.in-addr.arpa. 127.0.0.1@$((PORT+1))`, `ubctl forward_add +i lan. 127.0.0.1@$((PORT+1))`;
  - `assert_eq "live: local name through the router" 192.168.1.50 "$(q +short printer.lan A)"` with DNSSEC on;
  - `assert_eq "live: private reverse through the router" printer.lan. "$(q +short -x 192.168.1.50)"`;
  - back: `ubctl forward_remove +i lan.`, `ubctl forward_remove +i 168.192.in-addr.arpa.`, `ubctl local_zone 168.192.in-addr.arpa. static`, `ubctl flush_zone lan.`, `ubctl flush_zone 168.192.in-addr.arpa.` → the reverse lookup is empty again.
  - rebind: with `private-address: 192.168.0.0/16` in the main Unbound's config for this block, `printer.lan` is stripped unless `private-domain: "lan"` is in the config; then try `ubctl set_option private-domain: lan` at run time and record (in the report, and as a comment in the test) whether it took effect. Keep the assertion to what the config line does.
  - prove: the `dropexec prove` checks come in Task 3.
- [ ] **Step 2: Run** `sh tests/test_unbound_live.sh`. Expected: the new checks pass on the host's Unbound (they pin real behaviour; there is no module code yet to be red). Note the `private-domain` result in the report.
- [ ] **Step 3: Commit** — `Live test: Unbound takes local-zone forwards at run time`

### Task 2: The network, read once it may have changed

**Files:**
- Modify: `module/lib/fallback.sh` (`netdns_read`), `tests/stubs/dumpsys`
- Create: `module/lib/localnames.sh` (only `net_key` in this task; sourced by `ctl.sh` after `blocked.sh`)
- Test: `tests/test_ctl.sh` (the "network's DNS servers, read from dumpsys" section)

**Interfaces:**
- Produces: `netdns_read` also sets `_nd_lan` (1 when the default network's transports include WIFI or ETHERNET and not VPN, else 0) and `_nd_domains` (the `Domains:` value split on spaces/commas, `null` → empty). `net_key` sets `_nk` to a fingerprint of `${UNBOUND_IF_INET6:-/proc/net/if_inet6}` and the `/32 host LOCAL` addresses in `${UNBOUND_FIB_TRIE:-/proc/net/fib_trie}`, using shell builtins only.
- Stub options: `$STUB_STATE/transport` (default `WIFI`), `$STUB_STATE/domains` (default `null`).

- [ ] **Step 1: Failing tests.** At the top of `test_ctl.sh`, export `UNBOUND_FIB_TRIE="$TMP/fib_trie"` and create it with a few lines in the kernel's format, including `|-- 192.168.1.23` followed by `/32 host LOCAL`. Then, with the `nd` helper extended to print `lan=$_nd_lan domains=$_nd_domains`: default → `lan=1 domains=`; `echo CELLULAR > transport` → `lan=0`; `echo 'WIFI VPN'` → `lan=0`; `echo ETHERNET` → `lan=1`; `echo 'lan home.example' > domains` → `domains=lan home.example`. `net_key`: two calls with the same files give the same `_nk`; changing a LOCAL line in a test `fib_trie` file or `if_inet6` changes it; no `dumpsys` call is logged by `net_key`.
- [ ] **Step 2: Run** `sh tests/test_ctl.sh` (long; in the background). Expected: FAIL on the new fields.
- [ ] **Step 3: Implement** in `netdns_read` (transports from the same line's `nc{[ Transports: ... ]`) and `net_key` in `localnames.sh`; stub `dumpsys` prints `Domains: $(cat domains)` and `Transports: $(cat transport)` for the default network.
- [ ] **Step 4: Run** the suite and both shellchecks. Expected: green.
- [ ] **Step 5: Commit** — `Local names: read the network's transport and domains; a cheap network fingerprint`

### Task 3: `dropexec prove`

**Files:**
- Modify: `src/dropexec.c`, `tests/stubs/bin/dropexec`
- Test: `tests/test_dropexec.sh`, `tests/test_unbound_live.sh`

**Interfaces:**
- Produces: `dropexec prove UID GID GROUPS PORT NAME SECONDS` asks NAME SOA with the AD bit set, with the same retry, matching and exit codes as `probe`, and prints `RCODE AD` (`AD` is `1` when the reply's AD bit is set, else `0`), e.g. `3 1`. Stub: prints `$STUB_STATE/prove.NAME` if it exists, else `3 0`, and logs the call.

- [ ] **Step 1: Failing tests** in `test_dropexec.sh`, with the existing fake DNS responder used for `probe`: a reply with rcode 3 and AD set → `3 1`; rcode 3 without AD → `3 0`; rcode 0 with AD → `0 1`; the question sent is type SOA (6) with the AD bit set; the same argument refusals as `probe`. In `test_unbound_live.sh` (real internet, DNSSEC on): `prove … lan` → `3 1`; `prove … example.com` → `0 1`.
- [ ] **Step 2: Run** `sh tests/test_dropexec.sh`. Expected: FAIL (unknown command).
- [ ] **Step 3: Implement** `do_prove` sharing `do_probe`'s question building and wait loop (a qtype and a flags parameter, not a copy).
- [ ] **Step 4: Run** `test_dropexec.sh`, `test_unbound_live.sh`. Expected: green; the live `lan`/`example.com` results hold.
- [ ] **Step 5: Commit** — `dropexec prove: whether the resolver proves a name does not exist`

### Task 4: Forwarding the local zones

**Files:**
- Modify: `module/lib/localnames.sh`, `module/lib/settings.sh` (`LOCAL_NAMES`; `private-domain` lines), `module/lib/daemon.sh` (supervisor pass, start, reload hook), `module/lib/fallback.sh` (`upstream_restore` untouched by zones; reload signal), `module/ctl.sh` (no-reload key, wake, `cache-clear` hook), `tests/stubs/bin/unbound-control`
- Test: `tests/test_ctl.sh` (new section `# --- local network names ---`)

**Interfaces:**
- Consumes: `netdns_read` fields and `net_key` (Task 2); `dropexec prove` (Task 3).
- Produces (in `localnames.sh`):
  - `LOCAL_FIXED`, `LOCAL_REVERSE` (the zone lists in Global Constraints).
  - `localnames_tick` — per supervisor pass: cheap unless `net_key` changed, the maintenance pass is due, `run/localnames.reload` exists, or `run/localnames.want` differs from `LOCAL_NAMES`.
  - `localnames_apply [force]` — work out the wanted state (servers, zones, accepted domain) and make Unbound match it; state in `run/localnames` (`servers=`, `zones=`, `domain=`, `reason=`).
  - `localnames_off REASON` — remove every forward added and restore every lifted zone.
  - `localnames_reloaded` — called wherever a reload succeeds: touch `run/localnames.reload`, wake the supervisor.
  - `localnames_info` — one line for `ctl.sh diag`.
- Stub `unbound-control`: `forward_add`/`forward_remove` for a zone other than `.` keep `$STUB_STATE/ub.zones` (one `ZONE ARGS` line per zone), never `ub.forward`; `local_zone`, `local_zone_remove`, `flush_zone` logged (already) and answer `ok`.

- [ ] **Step 1: Failing tests** (supervisor running, stub Wi-Fi with `dns-servers` `/192.168.1.1`):
  - on start: `ub.zones` has `lan.` … `d.f.ip6.arpa.` with `+i … 192.168.1.1`; calls include `local_zone_remove 168.192.in-addr.arpa.` and `local_zone_remove home.arpa.` before the matching `forward_add`; module log has `local names: asking 192.168.1.1 for lan.`.
  - `echo CELLULAR > transport` and change the fingerprint file → within a few passes `ub.zones` empty, `local_zone 168.192.in-addr.arpa. static` called, log `local names: off (mobile data)`; back to WIFI → forwards back; no `reload`/`stop` calls throughout.
  - new servers (`/192.168.2.1`) with a fingerprint change → re-forwarded to them, `flush_zone lan.` called.
  - fingerprint unchanged and no maintenance due → no `dumpsys` call between two passes.
  - into the network DNS fallback and back (`into_fallback` helper): `ub.zones` unchanged and `ub.forward` handled as before.
  - `ctl settings-apply PREFETCH=0` (a reload) → `ub.zones` restored afterwards; `ctl restart` → restored.
  - `ctl settings-apply LOCAL_NAMES=0` → `"applied":true`, no reload, `ub.zones` empty, built-in zones restored; `=1` → back.
  - Review Focus: `Domains: com` / `google.com` / `arpa` / `x;y` → never in `ub.zones`; `Domains: fritz.box` with `prove.fritz.box` = `3 1` → forwarded; with `3 0` → not; `DNSSEC=0` → not; in the fallback → not (checked again after).
  - The verdict is kept per (network id, domain) in `run/localnames`: a fingerprint change or a maintenance pass on the same network does not call `dropexec prove` again; a new network id does.
  - `REBIND_PROTECT=1` → `options.conf` has `private-domain: "lan"` … for the five fixed zones, with `LOCAL_NAMES` 0 or 1.
  - `ctl diag` has a `local names:` line with the servers and zones.
- [ ] **Step 2: Run** `sh tests/test_ctl.sh` in the background. Expected: FAIL on the new section.
- [ ] **Step 3: Implement** `localnames.sh` per the Interfaces; `settings.sh` key, default, validation and `private-domain` lines; `daemon.sh`: `localnames_tick` once per pass next to `blocked_fold`, `localnames_apply force` after `start_unbound` succeeds, `localnames_reloaded` where `netdns_reloaded` is called; `ctl.sh`: `LOCAL_NAMES` joins the no-reload keys and wakes the supervisor, `cache-clear` calls `localnames_reloaded`, diag line. If Task 1 found `private-domain` ineffective at run time, an accepted announced domain with `REBIND_PROTECT=1` is written as a `private-domain` line and Unbound reloaded once for that network (test it); otherwise `set_option`.
- [ ] **Step 4: Run** the full suite and both shellchecks. Expected: green.
- [ ] **Step 5: Commit** — `Local names: forward the local zones to the network's DNS servers`

### Task 5: The Settings switch

**Files:**
- Modify: `module/webroot/settings.html`, `module/webroot/settings.js` (key list)
- Test: `tests/webui/webui.test.cjs`

**Interfaces:**
- Consumes: `LOCAL_NAMES` (Task 4).

- [ ] **Step 1: Failing WebUI checks:** the switch with the copy from Global Constraints, checked by default; unchecking and applying writes `LOCAL_NAMES=0` to `settings.conf`; checking again removes it (default not stored).
- [ ] **Step 2: Run** `node tests/webui/webui.test.cjs`. Expected: FAIL (no switch).
- [ ] **Step 3: Implement** the switch in the "Network and blocking" card, after "Use IPv6 to reach DNS servers".
- [ ] **Step 4: Run** the WebUI test; look at the Settings screenshot in light and dark.
- [ ] **Step 5: Commit** — `WebUI: Ask the network for local names`

### Task 6: Emulator and docs

**Files:**
- Modify: `tests/emulator/smoke.sh`, `README.md`, `CHANGELOG.md`, `docs/DEVELOPMENT.md`, `docs/HANDOFF.md`

- [ ] **Step 1: Emulator stage:** on the emulator's Wi-Fi, `ctl diag` shows `local names:` with a server; `svc wifi disable` → within 60 s the line says off and `ctl status` still resolves; `svc wifi enable` → back; ordinary lookups still resolve throughout. `bash -n` and the scripts shellcheck.
- [ ] **Step 2: Docs:** README feature line and Settings line; CHANGELOG under `## Unreleased`: "Names on your own network (printer.lan, nas.home.arpa) work again on Wi-Fi; on by default, in Settings."; DEVELOPMENT.md paragraph; HANDOFF: the setting, `run/localnames`, `localnames.sh`, and move "Local network names" out of Next up.
- [ ] **Step 3: Full run** (`sh tests/run.sh`, WebUI test, shellchecks), push the branch, watch CI with the emulator. Expected: green.
- [ ] **Step 4: Commit** — `Local names: emulator check and docs`
