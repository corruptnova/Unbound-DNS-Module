# Hearing of changes instead of looking for them (design)

Not approved yet: nothing of it is built. The owner asked for it on 2027-01-02, with
Private DNS in it, and for a closer look at two timers: whether Unbound can resolve, and
apps added or removed.

## Intent

The module finds most changes by looking: every 30 seconds, every minute or every 5
minutes. Android and the kernel announce many of them the moment they happen. A small
listener that sleeps until then lets the module react in a second or two.

It is about reacting sooner. It saves hardly any battery: the look every 30 seconds
stays, as nothing announces that Android has dropped the module's firewall rules.

## What you would notice

| Change | Today | Then (expected) |
|---|---|---|
| Joining a remembered network: the name is hidden | 2 to 3 s | 1 to 2 s |
| Joining a network that blocks encrypted DNS for the first time | 1 to 2 minutes | 10 s, or 30 s if it swallows it silently |
| Leaving such a network | up to 30 s | 1 to 2 s |
| Names on your home network after joining it | up to 30 s | 1 to 2 s |
| Private DNS turned on by hand | stays on until a restart | off again in 2 to 3 s, and a notification |
| An app from "Apps without blocking" installed again | blocked for up to 5 minutes | 1 to 2 s |

## The listener

A small program of the module's own, in C like its other helpers, takes the place of
`inotifyd`. It sleeps in the kernel and hears of:

- **Addresses and routing rules.** Android changes the rule for its default network
  (priority 31000) whenever it uses another network. Only that rule, the hotspot's (21000)
  and addresses count, and only if something is different afterwards: routers announce the
  same address again and again, and Android rewrites other rules on mobile data with
  nothing going on.
- **Files put in place**, by name: the module folder (as today), the hotspot's switch (as
  today), Android's settings, and its list of apps.

Changes come in bursts, so it waits until it has been quiet for 0.3 seconds, 2 at most,
then notes what changed and wakes the supervisor once. The supervisor looks at the network
once for everything that needs it, and again 2 seconds later, as Android adds some details
then (five times, as today, where a DNS server at home needs its exception on Android 17).
If announcements were lost, that counts as a change.

If the program ends, it is started again. If it cannot run at all, the module looks every
10 seconds, as it does today without `inotifyd`.

## Can Unbound resolve?

Today Unbound's counters are read once a minute. If five or more lookups went out and
next to none was answered, a question of our own confirms it, and the module acts.

**New: the counters are also read 3, 6 and 12 seconds after a change of network.** That is
when nearly all such trouble starts, and the counters show it at once. Tried with a real
Unbound on a computer, four lookups a second, two seconds after they began:

| Network | Asked | Answered | Failed | |
|---|---|---|---|---|
| works | 8 | 8 | 0 | fine |
| cuts the connections | 8 | 0 | 8 | noticed |
| swallows them | 8 | 0 | 0 | noticed |

A false alarm, on a slow network say, does no harm: the question of our own gets its answer.
Where connections are swallowed it waits 10 seconds for one, twice; hence the 30 seconds above.

- **Dead spots.** If the network's own DNS servers do not answer either, the early looks
  conclude nothing. As today, only three looks a minute apart let the module hold the
  redirect off, or it would stop blocking each time a Wi-Fi is slow to get going.
- **The look once a minute stays**, for a network or a server that fails while in use, and
  for a phone with fewer than five lookups after joining.

**Not chosen: having Unbound report failed lookups in its log** (`log-servfail`). Cut
connections are reported at once, but where they were swallowed nothing came for 18 to 24
seconds on a computer, and nothing in 50 seconds on the emulators. It would also write the
names of sites that failed to the phone's storage.

## Apps added or removed

Android keeps a list of all apps in a file (`/data/system/packages.list`) and replaces it
with each installation, update and removal. Tried on the emulators with Android 14, 16 and
17: within 0.1 seconds of the app's folder coming or going, each time. So the listener
watches that file too.

The supervisor then checks whether an app on the list "Apps without blocking", or the one
that shows sign-in pages, has another number (uid) now: once, however many apps are updated
in a row. Today it does so every 5 minutes, and that stays as a safety net.

## Private DNS

The module sets it to Off once after each restart. Turned on by hand later, it stays on:
lookups then fail, or go around Unbound.

New, while the module's redirect is on:

- Turned on, it is Off again 2 to 3 seconds later. Android writes its settings
  (`/data/system/users/0/settings_global.xml`) 0.2 to 0.3 seconds after a change, tried on
  Android 14, 16 and 17. Other settings are in the same file, so the module asks Android
  for this one each time.
- A notification says so: "Private DNS is off again. It would let lookups fail or go around
  Unbound. To use it, turn off the switch at the top of the module's Home page first."
- What you chose is remembered, and set when the module is removed.
- If it is turned on a third time within 10 minutes, something insists, an app for example.
  The module then leaves it on and only warns, until the next restart or until it is off.
- With the redirect off, or held off because Unbound cannot resolve, it is left alone.

## What stays on a timer

- **Firewall rules** (30 s). Android says nothing when they change: no record in the
  kernel's log or Android's on 14, 16 and 17.
- **A network in use that changes its mind**: it starts blocking, or you sign in to it
  without the phone changing networks.
- **Everything that is about time itself**: waiting before another try, before a
  notification, between updates of the lists, saving the cache, keeping logs small.

## Approaches

- **A program of our own** (this one). A few hundred lines, and the only one that can leave
  out what does not matter before a shell wakes up.
- **Android's `ip monitor`, next to `inotifyd`.** Nothing to build, but a shell has to read
  every line, over 100 for one change of network on Android 17, in a text that differs
  between versions. And `inotifyd` starts a shell for every file in a folder, not only for
  the one that matters.
- **An Android app** that asks Android directly. It would know more (a sign-in, for one), but
  would have to be installed, kept running and allowed to, next to the module.
- **Shorter timers.** Simple, but looking ten times as often costs battery all day and is
  still slower.

## Limits

- The first lookups on a network that blocks encrypted DNS still fail, for seconds instead of
  minutes.
- Names that Android has looked up already come from its own memory, whatever changes.

## Tests

- **The program, on a real kernel in a network namespace**: each announcement, the same address
  announced again (silent), a burst (one wake), files replaced by renaming, other files in the
  same folder (silent), lost announcements.
- **The supervisor, with stand-ins**: one look per change, the early looks at the counters, a
  slow network that answers late, every rule for Private DNS, the program missing or ending.
- **The emulators (14, 16, 17)**: Wi-Fi off and on, a network that cuts and one that swallows,
  Private DNS turned on by hand, an app installed again, and that the module uses no more
  CPU at rest than today.

## To build, in this order

1. The listener, with what the module reacts to already.
2. The early looks at Unbound's counters.
3. Private DNS.
4. Apps.

Each step is of use without the next.

## For the owner to decide

1. Private DNS turned on by hand: **turn it off again and say so** (recommended), or only say
   so and leave it on?
2. Is the program of our own all right, or should it be another of the approaches?
