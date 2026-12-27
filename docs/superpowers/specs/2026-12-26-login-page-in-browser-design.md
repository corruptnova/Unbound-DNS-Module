# Sign-in pages that open in the browser (design)

Proposed 2026-12-26. The owner chose A the same day; it is built
(`logintab_*` in `module/lib/login.sh`).

## Intent

Since Android 16, "Sign in to network" can open the page in the default
browser (a "custom tab") instead of Android's login app. The lookups are the
browser's then and go to Unbound, so a page only the Wi-Fi's own DNS server
knows does not load, as before `2026-12-22-wifi-login-design.md`.

The login app does it (`CaptivePortalLoginActivity`, android17-release) when
the default browser can and one of these is so:

1. Google turned the flag `captive_portal_custom_tabs` on for the phone;
2. the Wi-Fi asks for it through its captive portal API;
3. Google turned it on for everyone with an update of that part of Android
   ("for public rollout").

On the owner's phone 1 was off on 2026-12-22. The diagnostics show only that.

## Approaches

**A. Keep the page in the login app (recommended).** The same flag at -1 is
Android's own "off in any case", ahead of all three (`isFeatureNotChickenedOut`;
on Android 16 there is only 1, and -1 is off there too). The login app's
lookups already go to the Wi-Fi's DNS server.

- For: a few lines; nothing to notice or to be quick about; no lookup of the
  browser ever leaves Unbound.
- Against: it changes a setting of Android's outside the module, as Private
  DNS is now. The page does not have the browser's saved passwords and
  passkeys, as on every phone where the flag is off.

**B. Let the browser's lookups past Unbound** on the Wi-Fi that waits for the
sign-in, with the login app's kind of rules, for the browser's uid and that
network's mark.

- For: the page opens as Google means it to.
- Against: the module must know within a second or two that a Wi-Fi wants a
  sign-in (it looks every 30 s now), which takes a new helper that waits for
  address changes, and several reads of `dumpsys`; if it comes too late,
  Android has kept the "no such name". Until the sign-in is done, all the
  browser's lookups on that Wi-Fi are neither filtered nor encrypted.

**C. Leave it.** "Use classic view" in the tab's menu already goes back to the
login app (Android 16 QPR2 and later), for who knows it.

## How (A)

- `device_config override captive_portal_login captive_portal_custom_tabs -1`:
  a local value that Google's updates of the flag do not replace, kept across
  restarts. Android 15 and later; on older ones nothing is done.
- Set while DNS is redirected by the module's switch, once Android has
  started; looked at again on maintenance passes, as Android's rescue mode can
  empty such values. Not touched where the fallback holds the redirect off for
  a while.
- Taken back (`clear_override`: Google's value counts again) when the switch
  goes off, the module is disabled or stopped, and by `uninstall.sh`.
- An override someone else has set for this flag stays, and is not taken back.
- No switch of its own. The diagnostics already show the flag's value.
- Texts: a line in the README and in `docs/DEVELOPMENT.md`.

## Not known

- That -1 keeps the page in the login app is seen in the Android 17 emulator
  with a pretend sign-in page (its Chrome opens the page without the module),
  not on a phone that would open the browser: the owner's never did. See item
  74 of the handoff.

## Tests (A)

- `test_ctl_login.sh`, with a stub: set once, again after it is emptied,
  Android not started yet, no `override` command, someone else's value,
  taken back in each of the cases above.
- Emulator, Android 17: the value is -1 with the module on, and Google's
  again once it is off; with a fake sign-in page and the flag on, the login
  app and not the browser, if the image can. Android 14: nothing set.
