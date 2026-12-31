# Remembering networks that block encrypted DNS by the server's name (design)

**A proposal; nothing of it is built yet.** The owner picked the idea on 2026-12-31. It
builds on `2026-12-26-hide-name-automatically-design.md` (item 70 in
`docs/HISTORY.md`).

## Intent

Some networks cut connections to encrypted DNS servers by the name the phone sends
(SNI). The module finds that out and hides the name there, but anew each time the phone
joins: lookups fail for a minute or two first. On a network one uses every day that is
a nuisance, and the way round it, "Hide server name" on for good, keeps NextDNS and
ControlD from answering anywhere.

So the module remembers such a network, and hides the name there from the start.

## What happens

1. **Learning.** As today: Unbound cannot resolve, the check blames the name, and
   without it Unbound resolves. New: the network is noted.
2. **Joining it again.** Within a few seconds the supervisor sees that the phone is on
   a noted network, hides the name, and has Unbound forget who did not answer. The log
   says "this network blocked encrypted DNS by the server's name before; the name is
   hidden".
3. **Is it still so?** Once after each join, when the network does not wait for a
   sign-in, the check runs in the background (two TLS connections, and the time from
   1.1.1.1). If a server gets through with its name, the name is sent again and the
   network is forgotten.
4. **Hiding does not help there any more:** as today (names sent again, fallback, a
   warning), and the network is forgotten.
5. **Another network:** as today, the name is sent again, or stays hidden if that one is
   noted, too.

"This network" says so and has a button: "This network blocked encrypted DNS by the
server's name before, so the name is hidden here from the start. [Forget]"

## Which network it is

Android numbers networks anew at each connection, so they are told apart by name. Both
stand in the default network's own line of `dumpsys connectivity`, which the module
reads already:

- Wi-Fi: its name (`SSID: "..."` after ` nc{`; seen on Android 14 and 17).
- Mobile data: its access point (`extra: epc.tmobile.com`).
- Ethernet, a VPN, or a Wi-Fi whose name Android does not print: not remembered; there
  it is as today.

Anyone can give a Wi-Fi the same name. What that brings about is a hidden name, which
any network can bring about today by cutting connections; the certificate is still
checked.

## Noticing it fast

`inotifyd` watches `/data/misc/net/rt_tables`, which Android writes as a network comes
up, when a DNS server at home needs that. It would watch it also while a network is
noted, the resolver is an encrypted one and the name is not hidden by the setting. The
supervisor then looks right away and every 2 seconds, five times.

## What is kept

- `/data/adb/unbound/hidename.known`, readable by root only: a line per network with
  its kind and name, and when the phone was last on it. At most 20; one not met for a
  year goes.
- Names of networks appear nowhere else: not in the log, the diagnostics or a backup, so
  that a pasted log does not tell where someone has been.

## Approaches

- **Remember, and check at each join** (this one).
- Check every network at each join, and remember nothing: helps on the first visit too,
  but contacts servers whenever the phone changes networks, and lookups still fail until
  the check is through.
- Remember without checking again: simpler, but a network that stops blocking would keep
  NextDNS out for good.

## Limits

- The first visit takes the usual minute or two.
- For the few seconds until the module sees the network, lookups can fail. Unbound is
  reloaded then, its cache kept.
- With "Hide server name" on, nothing is learned: nothing fails.
- Networks that block encrypted DNS altogether (port 853) are not remembered. There the
  network's own DNS answers, unencrypted, and to begin with that from memory would give
  up encryption without having tried.

## Tests

- Stub tests of the supervisor: learning, joining again, a network that no longer blocks,
  one where hiding fails now, a sign-in page, two noted networks in a row, a restart on a
  noted network, "Forget", a Wi-Fi name with quotes and odd characters, no name at all.
- That no name gets into the log, the diagnostics or a backup.
- On the emulators, where the connection is cut by name: Wi-Fi off and on, and the name
  has to be hidden again within seconds, without a failed look by the health check.
