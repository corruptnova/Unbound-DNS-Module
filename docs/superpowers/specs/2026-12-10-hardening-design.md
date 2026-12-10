# Hardening: design

2026-12-10. For the owner's review before any code is written. The owner
asked for the design to be written with the designer's own calls; they are
listed at the end.

## Intent

Four protections from the suggestion lists, chosen as the next item on
2026-12-07. None is a reaction to a known incident. Each closes a gap
where the module trusts more than it needs to:

1. **Spoofing defence.** Unbound can notice a flood of answers to
   questions it never asked (the sign of a cache-poisoning attempt) and
   empty its cache. It is off by default, and since the module now saves
   the cache to disk, emptying the live cache alone is not enough.
2. **Certificates the user turned off.** Android lets a user switch off a
   built-in certificate authority (Settings → Security → Trusted
   credentials). The module builds its own certificate bundle from
   Android's store for list downloads and DNS-over-TLS, and ignores that
   choice.
3. **Limits for the download tools.** curl and `unbound-anchor` parse what
   servers on the internet send them. They already run as an unprivileged
   user; they get no limits on CPU time, memory or file size.
4. **Proof of where a release was built.** Releases are built and
   published by GitHub Actions, the daily ones with no person involved.
   Nothing lets a user check that a zip came from this repository's
   workflows.

## Goals

- `unwanted-reply-threshold` is on. When Unbound reports that it emptied
  its cache for it, the saved cache (`run/cache.dump`) is deleted too,
  before anything could load it back.
- A certificate authority switched off in Android's settings, by any user
  of the phone, is left out of the module's bundle: list downloads and
  DNS-over-TLS no longer trust it, within about 5 minutes. (Owner
  decision, 2026-12-10: DNS-over-TLS users get one restart; see part 2.)
- Every program `dropexec run` starts gets fixed limits on CPU time,
  writable memory, file size and open files, and no core dumps. The program
  cannot raise them.
- Every published release carries a GitHub build provenance attestation
  for its zip and `update.json`, checked in the same job before the
  release is published.

## Non-goals

- A dedicated user ID for downloads instead of `nobody` (9999), and a
  seccomp filter for `dropexec`: suggested earlier, not chosen.
- Root managers checking the attestation: KernelSU, Magisk and APatch
  install from `update.json`'s `zipUrl` and check nothing like it. The
  proof is for people who verify a download by hand.
- A checksum file in releases: GitHub already shows each file's SHA-256 on
  the release page (the API's `digest` field; checked on v1.26.3-r1).
- Trusting user-installed certificates (`cacerts-added`): they stay
  untrusted, as now.
- New settings or WebUI controls for any of this.

## Anti-goals (a failure even if it works)

- A limit that breaks list downloads, the trust-anchor update or the
  notifications on real phones.
- A certificate the user switched off still trusted because the module
  could not read Android's file, without anyone being told.
- A poisoned answer coming back from the saved cache after Unbound threw
  it away.
- Releases that stop going out (the daily automatic ones included)
  because of the attestation, without the run failing visibly.
- A certificate change that empties Unbound's cache. (A restart for
  DNS-over-TLS users is accepted: the saved cache carries the answers
  across it.)

## Constraints (as the code is today)

- `module/conf/unbound.conf` is the shipped base config; `custom.conf` is
  read after it and can override any option not in the locked last
  section.
- Unbound's warning when the threshold trips (checked in the 1.19.2
  binary): `unwanted reply total reached threshold (%u) you may be under
  attack. defensive action: clearing the cache`. It goes to stderr, which
  the supervisor appends to `log/unbound.log`. The counter behind it is
  per thread and starts again after each trip.
- The supervisor reads `log/unbound.log` only for blocked lookups, and
  only while recording is on (`blocked_fold`, position in
  `run/blocked.pos`). Rotation of `unbound.log` folds it first, under the
  `blocked` lock.
- The saved cache: `cache_save` (every 30 minutes and at every stop on
  purpose) and the load at each start live in `module/lib/cachesave.sh`;
  `cache_forget` deletes the file under the `cachesave` lock.
- `ca_bundle` (`module/lib/lists.sh`) concatenates the first of
  `/apex/com.android.conscrypt/cacerts` and `/system/etc/security/cacerts`
  into `run/ca.pem`, again when that is over a day old. Each file there
  holds one certificate in PEM, followed by a text dump.
  `install_ca_bundle` (`settings.sh`) copies it to `ca.pem` inside the
  chroot for Unbound's `tls-cert-bundle`, only in `setup_data` (install
  and boot). `unbound-anchor` checks IANA with its own built-in
  certificate and does not use the bundle.
- Android keeps a copy of each system certificate a user switched off in
  `/data/misc/user/N/cacerts-removed/`, one directory per user, named like
  the store's file (`<subject hash>.<n>`, the number not necessarily the
  same). AOSP's `TrustedCertificateStore` writes the certificate DER
  encoded (to be confirmed by the builder against the AOSP source).
- `dropexec run` (`src/dropexec.c`, `do_run`) has three callers: curl for
  list downloads (`download_source`, with `--max-time 300` and
  `--max-filesize 104857600`), `unbound-anchor` (`_anchor_update` in
  `ctl.sh`), and `cmd notification post` as the shell user (`notify_post`).
  It opens PROG as root, closes inherited descriptors, drops privileges,
  sets `no_new_privs` and execs, so the program keeps dropexec's process
  and its exit status reaches the caller unchanged.
- Android's memory allocators reserve large address ranges up front
  (inaccessible until used). A limit on address space (`RLIMIT_AS`) counts
  those reservations; a limit on writable data (`RLIMIT_DATA`, Linux 4.7+)
  counts only what becomes writable. `RLIMIT_NPROC` counts every process
  and thread of the user, system-wide, and uid 9999 is shared.
- Releases are published by two workflows: `release.yml` (tag or by hand)
  and `check-updates.yml` (daily, or by hand). Both build through
  `build.yml` and publish in a `publish` job with
  `gh release create ... dist/*`. Every action is pinned to a commit hash.
  The repository is public, so attestations use GitHub's free public
  signing (Sigstore). "Immutable releases" is off for the repository.

## Approaches

**Spoofing defence: how the module learns the cache was emptied.**
- *Watch Unbound's log for its warning* (chosen). Exact and cheap: a scan
  of what was appended since the last look. Needs its own read position,
  independent of blocked-lookups recording.
- *Infer it from statistics* (`unwanted.replies`, or a sudden drop in
  cache size). No counter says "the cache was emptied"; a guess either way.
- *Stop saving the cache while unwanted replies are high.* Leaves a dump
  saved just before the trip, and needs a second threshold of our own.

**Disabled certificates: how to match them.**
- *By certificate bytes* (chosen): decode the PEM of each system file
  whose name shares the removed file's hash, and compare with the removed
  file. Exact; only a few decodes, as removals are rare.
- *By file name.* Cheap, but the number after the dot can differ between
  the store and the removed copy, so it could leave out the wrong
  certificate or miss the right one.
- *By subject hash alone.* Leaves out every certificate with that subject,
  also renewed ones the user never switched off.

**Limits: where to set them.**
- *In `dropexec run`, the same fixed limits for every program it starts*
  (chosen). One place, no new arguments; the values suit all three
  callers.
- *`ulimit` in the shell before calling dropexec.* Spread over three
  callers, and BusyBox `ulimit` cannot set every limit.
- *Limits per caller, passed as arguments.* More to get wrong, for no
  caller that needs different values.

**Release proof.**
- *GitHub's `actions/attest-build-provenance` in both publish jobs*
  (chosen). Standard, free for a public repository, checked with
  `gh attestation verify`.
- *A signature with a key of our own* (minisign or GPG). A secret key to
  keep in the repository's secrets, and the same trust in GitHub Actions
  in the end.
- *Attesting in `build.yml`.* Would attest every CI build of every
  branch and needs the permissions there too.

## Design

### 1. Spoofing defence

- `unwanted-reply-threshold: 10000000` in `module/conf/unbound.conf`,
  next to the other hardening options, with a comment. Ten million is
  Unbound's suggested value. A phone on a flaky link sees late replies,
  but nowhere near that many.
- The supervisor scans the new bytes of `log/unbound.log` for the
  warning text (a fixed-string match), keeping its place in
  `run/unwanted.pos`. It looks:
  - at every maintenance pass (5 minutes), when the log has grown;
  - right before `cache_save`;
  - at each start, before the saved cache is loaded (this covers the
    previous Unbound's last lines);
  - before `unbound.log` is rotated, so lines moved to `unbound.log.1`
    are never missed.
  A log that shrank (rotated or emptied) starts the position again from 0.
- When it finds the warning: `cache_forget` (the saved file goes), a line
  in `module.log` ("unbound: emptied its cache after a flood of unwanted
  replies, a sign of a spoofing attempt; the saved copy is deleted too"),
  and the time in `run/unwanted.last`, which `ctl.sh diag` prints. No
  notification: Unbound has already acted and there is nothing for the
  user to do.
- If a save was due at the same moment, it is skipped: the next one
  writes the emptied cache.

### 2. Certificates turned off in Android

- `ca_bundle` builds `run/ca.pem` from the system store as now, leaving
  out every certificate that has a copy in any
  `/data/misc/user/*/cacerts-removed/`. For each removed file `H.n`, the
  store files `H.*` are candidates. A candidate's PEM block is decoded
  (`base64 -d`, in BusyBox and toybox) and compared byte for byte with the
  removed file. The removed file is taken as DER, or as PEM if it starts
  with `-----BEGIN`.
- A removed file that matches no store certificate is logged once per
  file ("trust: a certificate turned off in Android settings was not
  found in the system store"), and the bundle is built without it. This
  is the normal case for a certificate Android has since dropped from the
  store; the log line makes the other case (a format the module does not
  understand) visible.
- `cacerts-added` stays ignored.
- Freshness: a fingerprint of the inputs (the store directory's listing,
  and each `cacerts-removed` directory's names, sizes and times) is kept
  in `run/ca.stamp`. `ca_bundle` rebuilds when it differs, not after a
  day. The supervisor calls it at every maintenance pass; list downloads
  and `setup_data` call it as now.
- When the bundle changed, the supervisor copies it into the chroot
  (`install_ca_bundle`). If Unbound forwards over TLS
  (`RESOLVER` is not `recursive`) it then restarts Unbound, saving the
  cache on the way down and loading it back at the start, as any restart
  does. A reload is not enough: Unbound 1.26.3 rebuilds its outgoing TLS
  context on a reload only when its own `tls-service-key` files changed,
  and on `fast_reload` only when the `tls-cert-bundle` path changed
  (`daemon/daemon.c` `daemon_reload_sslctxs`, `daemon/remote.c`
  `fr_check_sslctx_change`); a live test on 1.19.2 agreed. Owner decision,
  2026-12-10: restart. With the recursive resolver, only the file is
  replaced.
- `ctl.sh diag` gets a line: how many certificates the bundle holds and
  how many were left out as turned off.
- Effect of turning off a certificate a server needs: a list download
  fails with curl's certificate error (shown on that list, its last copy
  kept); a DNS-over-TLS server fails, and the health check handles it as
  any unreachable server. That is the user's choice.

### 3. Limits in `dropexec run`

In `do_run`, before the exec, soft and hard limit alike (so the program
cannot raise them), except the CPU limit: soft 120 s, hard 125 s. Linux
checks the hard CPU limit first and sends `SIGKILL` there, so with both at
120 s the program would end with 137 and no words; with the hard limit a
little higher, `SIGXCPU` (152) comes at 120 s and `SIGKILL` stays the
backstop. (Found in the task review, 2026-12-10.)

| Limit | Value | Why |
|---|---|---|
| `RLIMIT_CORE` | 0 | no core dumps of what a download held |
| `RLIMIT_CPU` | 120 s | curl's own limit is 300 s of wall time; a download needs a few seconds of CPU |
| `RLIMIT_DATA` | 256 MiB | far above what curl, `unbound-anchor` or `cmd` use |
| `RLIMIT_FSIZE` | 128 MiB | above curl's `--max-filesize` (100 MiB); it writes the download into `run/` |
| `RLIMIT_NOFILE` | 128 | each needs a handful |

- Not `RLIMIT_AS` (the allocators' reservations) and not `RLIMIT_NPROC`
  (shared uid, counts threads system-wide).
- The values are fixed in the code. The header comment of `dropexec.c`
  lists them.
- `download_source` turns the exit statuses of the two limits that kill
  into words for the list's error: 152 (`SIGXCPU`) "stopped: used too
  much CPU time", 153 (`SIGXFSZ`) "stopped: the download grew too big".
  Running out of memory shows as curl's own error. `_anchor_update` does
  the same in its failure text.

### 4. Release provenance

- In the `publish` job of `release.yml` and of `check-updates.yml`, after
  the artifact is downloaded and before `gh release create`:
  1. `actions/attest-build-provenance`, pinned to a commit hash, with the
     zip and `update.json` as subjects;
  2. `gh attestation verify` on the zip, with `--repo` set to this
     repository. If it fails, the job fails and nothing is published.
- Permissions on those two jobs only: `contents: write` (as now),
  `id-token: write`, `attestations: write`.
- README: a short "Check a download" note: compare the SHA-256 GitHub
  shows on the release page, or run
  `gh attestation verify unbound-dns-vX.zip --repo corruptnova/Unbound-DNS-Module`.
- **Immutable releases** (a repository setting, not part of this change):
  once on, a published release's files and tag can no longer be changed,
  even with a stolen token. Recommended, for the owner to switch on after
  the builder confirms `gh release create` with files still works with it.

### Tests (test-first)

- `test_unbound_live.sh`: the shipped config with the threshold loads in
  the real Unbound.
- `test_ctl.sh`:
  - the warning line written into `unbound.log` makes the next save, or
    the next start's load, delete `cache.dump` instead, with the
    `module.log` line once; other lines do not; the warning in the part
    rotated to `unbound.log.1` is still found; a log that shrank starts
    again from 0;
  - with test certificates made by `openssl` on the build host and two
    new path variables (the store directories and the removed
    directories), the bundle leaves out a removed DER copy and a removed
    PEM copy, keeps a different certificate with the same hash, honours a
    removal by a second user, ignores `cacerts-added`, logs an unmatched
    removed file once, rebuilds within one maintenance pass after a
    removal appears, restarts Unbound once for a DNS-over-TLS resolver and
    not for the recursive one;
  - the curl stub exiting 152 or 153 gives the list the words above.
- `test_dropexec.sh`: a shell started through `dropexec run` reports the
  five limits (`ulimit`), and cannot raise them.
- Emulator (`smoke.sh`):
  - the existing list download and trust-anchor update pass under the
    limits, with the bundled curl and `unbound-anchor`;
  - a DER copy of the certificate authority behind the test list's server
    placed in `/data/misc/user/0/cacerts-removed/` makes the next update
    fail with a certificate error; removing it makes it pass again.
- Release proof: nothing runs it before a release. The publish job's own
  verify step is the check; after the next release, verify the zip once
  by hand.

### Docs

- README: the "Check a download" note; a line under "Good to know" that
  certificates turned off in Android's settings are not trusted for list
  downloads or DNS-over-TLS either.
- `docs/DEVELOPMENT.md`: the limits in "Sandbox", the trust store rule,
  the spoofing defence with the saved cache, and the attestation in
  "Releases".
- `CHANGELOG.md` under `## Unreleased`, a line each, for the user.
- `docs/HANDOFF.md`: the new state files (`run/unwanted.pos`,
  `run/unwanted.last`, `run/ca.stamp`) and the state of the work.

## Left to the builder

- Confirm the warning text in Unbound 1.26.3's source.
- Confirm from AOSP's `TrustedCertificateStore` how a removed certificate
  is written (DER expected) and named.
- Confirm `base64 -d` in the BusyBox the root managers provide and in
  toybox.
- Prove `RLIMIT_DATA` at 256 MiB on the emulator with the bundled static
  curl. If it breaks a download there, leave that one limit out and record
  why.
- Confirm that a reload makes Unbound read `tls-cert-bundle` again (a live
  test: replace the bundle, reload, check a TLS forward fails or works).
  Answered 2026-12-10: it does not; a restart does.
- The current release of `actions/attest-build-provenance` and its commit
  hash.
- Whether `gh release create` with files works with immutable releases
  on, before the owner turns them on.
- The plan's task order and commits. One pull request for all four parts.

## Calls made in this design (the owner asked for them; correct any)

1. The threshold is Unbound's suggested 10,000,000, fixed in the shipped
   config, not a setting; `custom.conf` can change it.
2. When it trips: the saved cache is deleted and it is logged; no
   notification.
3. A certificate switched off by any user of the phone is left out for
   everyone, since DNS-over-TLS and list downloads serve every user.
4. User-installed certificates stay untrusted.
5. Certificate changes are picked up within about 5 minutes; DNS-over-TLS
   users get a restart (owner decision, 2026-12-10; the saved cache is
   loaded back). Recursive users get no restart.
6. A removed certificate the module cannot match is logged, not fatal:
   refusing to build a bundle would stop every download.
7. The limits: 120 s CPU, 256 MiB writable memory, 128 MiB file size, 128
   open files, no core dumps, the same for all three programs; no
   address-space or process-count limits.
8. Both publishing workflows attest the zip and `update.json`, and a
   release whose attestation does not verify is not published.
9. No checksum file: GitHub already shows each file's SHA-256.
10. Immutable releases are recommended but left to the owner, outside this
    change.
11. One pull request for the four parts.
