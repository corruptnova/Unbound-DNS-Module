# Hiding the server's name automatically (design)

Asked for by the owner on 2026-12-26: "Since blocking can be detected, can not
sending the server name be done automatically?" and "I would also warn if the
network continues to block even after automatically switching to not sending the
server name". Approved the same day, to go into r7: "Build it first, I want to
release it under R7".

## Intent

Some networks cut connections to encrypted DNS servers by the name the phone
sends (SNI). The module finds that out already (`netcheck`, verdict `sni`) but
only offers a button. Until it is pressed, lookups go to the network's own DNS,
unencrypted, or fail where falling back is off. The module should press it
itself, and say so clearly when that is not enough.

## What happens

1. Unbound cannot resolve with encrypted servers, and the check says `sni`: no
   server gets through with its name, at least one does without.
2. The test Unbound (port 5336) tries it without the name. The certificate is
   checked as ever.
3. It resolves: the real Unbound changes over, by a reload that keeps the cache
   (it reads `tls-use-sni` only then), and leaves the fallback. No
   notification; the Network card says "server name hidden on this network",
   and so do its events.
4. It does not, or it stops working later on the same network: names are sent
   again, falling back works as today, and the owner is warned (below).
5. Another network: names are sent again.

"Hide server name" stays, for hiding it always. The automatic part has no
switch of its own.

## The warning

- When: the check finds encrypted DNS blocked and hiding the name did not help,
  or could not (port 853 closed, nothing connects). As soon as that is certain,
  not after the 10 minutes other problems get.
- Not while the network waits for a sign-in: all is blocked until then. It is
  looked at again after it.
- What: "This network blocks encrypted DNS", what the phone does meanwhile (the
  network's DNS answers and sees the lookups, blocking works; or lookups fail),
  and that hiding the server's name did not help. In the notification, the
  Network card and the module list.
- By the "Notifications" setting, and not again within 6 hours, as the others.

## Found while planning (my calls)

- The check looks at two server names. Two NextDNS names would hide that Quad9,
  third in the list, gets through: it takes two providers instead. And as
  NextDNS answers nobody without the name, "fails with and without it" is tried
  with the test Unbound too, which has all servers.
- "Nothing connects" is also what a server that is down looks like. The warning
  must not blame the network for it: where all servers are of one provider, the
  check tries Cloudflare's 1.1.1.1 as well (it already asks it for the time).
  Where that works, the verdict is that the servers do not answer. And without
  a sign that the internet works at all, there is no warning.
- The check runs again at each failing look (30 s at first, then up to every 5
  minutes), as a network can let more through later: after a sign-in, say.
- With falling back off, a new network was looked at after up to 5 minutes; now
  within one pass (30 s) as with it on, or the warning would outlive its network.

## Limits

- A new network takes a minute or two to be found out, at every new connection
  to it. Until then it is as today.
- NextDNS and ControlD need the name. NextDNS's filters do not apply while it
  is hidden; its servers could not be reached there anyway.
- A network can bring this about on purpose. It gains nothing but that: the
  certificate is still checked.

## Approaches

- **Automatic, per network** (this one).
- Never send the name with the built-in Cloudflare and Quad9: no delay, but no
  help for custom servers, such as the owner's.
- Try both ways at every connection: Unbound has one setting for all servers
  and cannot.

## Tests

- Stub tests of the supervisor: each path above, a sign-in page, another
  network, "Hide server name" on, falling back off, Recursive.
- A live test with the real Unbound against a server behind a filter that cuts
  a TLS hello with its name in it; on the emulators, the same filter by
  iptables.
