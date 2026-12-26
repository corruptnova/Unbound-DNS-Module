# Hiding the server's name automatically: implementation plan

**Goal:** where a network blocks encrypted DNS by the server's name, the module
stops sending it there by itself, and warns when that does not help.

**Architecture:** `lib/hidename.sh` holds the state (`run/hidename`: the
network's id and `on` or `blocked`) and the two moves (hide, send again), each a
reload under the `apply` and `update` locks. The supervisor acts when a check
(`ctl.sh netcheck`) has ended while Unbound cannot resolve; nothing else does.

**Spec:** `docs/superpowers/specs/2026-12-26-hide-name-automatically-design.md`

## Constraints

- busybox ash; shell builtins only on the supervisor's quiet passes.
- `HIDE_SNI=1` and Recursive are left alone. The certificate is always checked.
- Warning title: "This network blocks encrypted DNS".

## Review focus

- The internet itself is out: no warning, and no hiding.
- The user's own server is down, or its certificate is wrong: no warning.
- A settings change or list update holds the lock: tried again, nothing lost.
- The phone reboots with the name hidden: it is sent again at the start.
- `custom.conf` sets the root forward, or `tls-use-sni` itself.

## Tasks

1. **The check** (`lib/netcheck.sh`, `tests/test_netcheck.sh`): two providers;
   the 1.1.1.1 control (`control=`, verdict `servers`); `run/netcheck.new` and a
   wake at its end; `netcheck auto` logs only a change; the way Unbound goes
   now (`hide_sni`), not only the setting.
2. **Hide and send again** (`lib/hidename.sh`, `settings.sh`, `fallback.sh`,
   `daemon.sh`, new `tests/test_ctl_hidename.sh`, stubs): `hide_sni`,
   `hidename_read`, `hidename_apply NET|""`, `hidename_try`, `hidename_act`,
   `hidename_net`, `hidename_start`; `test_unbound_check hide`.
3. **The warning** (`daemon.sh`): `run/hidename` `blocked`; health message, module
   list, the notification `dotblocked` at once.
4. **The card and the WebUI** (`network_json`, `home.js`, `index.html`), diag.
5. **The real Unbound** (`tests/test_unbound_live.sh`, `tests/snicut.py`): a
   filter that cuts a hello with the name; the emulator's by iptables.
6. **Docs, changelog, full checks, CI, a test zip to the owner.**
