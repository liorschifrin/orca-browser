# Connecting to the phone

How a build gets from the Mac to the iPhone without a cable. Based on what past
builds did, up to 2026-12-11. Anything not tried is marked *untested*.

## Building

Run `ship-to-phone.sh` or `build-queue.py next` as usual. The script checks that
the phone answers, connects through RoamRun if it doesn't, checks that Xcode can
sign, and retries a dropped install once. Branches started before this was added
need `main` merged in, or the manual steps below first.

| Exit code | Meaning | Do this |
|---|---|---|
| 1 | The build failed | Read the log it names. |
| 5 | Xcode can't sign, almost always because it is signed out | Ask the user to sign in. Only they can, at the Mac: Xcode > Settings > Accounts > +. |
| 6 | The phone can't be reached, or refused the install | Pass on what the script printed, then see "When it fails". |

Leave RoamRun's bridge running afterwards. Don't turn on its device control, pair
anything, or change Tailscale's access rules.

### By hand

```sh
# Connect. Same command on any network; takes up to a minute. Go when ready is true.
RR=/Applications/RoamRun.app/Contents/MacOS/RoamRun
"$RR" up iPhone -d
"$RR" status iPhone --wait 60 --json | jq '.[0] | {state, ready, locked, detail}'
"$RR" doctor iPhone   # if it isn't ready: act on the first failure

# Signing. An empty list means Xcode is signed out; it can then only build apps
# whose profile hasn't expired (.dev1 is Orca 1, .dev2 is Orca 2).
defaults read com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists
for p in ~/Library/Developer/Xcode/UserData/"Provisioning Profiles"/*.mobileprovision; do
  for k in Name ExpirationDate; do security cms -D -i "$p" 2>/dev/null | plutil -extract $k raw -; done
done
```

## How it works

| Where the phone is | Path | Needs |
|---|---|---|
| Same Wi-Fi as the Mac (`state: local`) | Xcode finds the phone by Bonjour and connects directly. RoamRun stands aside. | A network that lets devices see each other. Campus, hotel and guest Wi-Fi often don't. |
| Another Wi-Fi (`state: ready`) | RoamRun on the Mac poses as the phone on the local network and relays Xcode's traffic over Tailscale. | Tailscale on for both, RoamRun's bridge up, Mac awake. |
| Cellular | Doesn't work. | Join any Wi-Fi, including another phone's hotspot. |

- There is no RoamRun app on the phone, only Tailscale.
- The direct link opens on demand and drops about 13 seconds after going idle, so
  `devicectl list devices` often says `unavailable` or `disconnected` for a
  reachable phone. RoamRun's `coreDevice` field is unreliable too. Trust `ready`.
- The phone's pairing port changes (49152 in November, 53786 in December).
  Don't test a fixed port; RoamRun finds the current one.
- RoamRun's setting to keep a session going on cellular is on, but the session
  dropped both times Wi-Fi was turned off.
- The bridge doesn't start at login, so it is off after a restart.
- On battery the Mac is set to sleep after a minute idle. Plugged in, it isn't.

## When it fails

| Symptom | Do this |
|---|---|
| `state: local` but not ready | The network is blocking discovery, or Tailscale on the phone is (seen once). Ask the user to turn Tailscale off on the phone; if that fails, use a cable or put the phone on other Wi-Fi with Tailscale on. |
| Tailscale is online, but RoamRun can't reach the phone | Ask the user to unlock the phone, check it is on Wi-Fi, and turn Tailscale off and on. |
| CoreDevice error 4, 3002, 4000, 4016 or 12040 during the install | The code is fine; the link dropped or the phone was locked. If the retry failed too, ask the user to unlock the phone and build again. |
| Installed, but couldn't launch | The phone is locked; the user opens the app by hand. If the log says `not been explicitly trusted`, see below. |

## The 7-day limit

The Apple account is free, so each app stops opening 7 days after its signing
profile was **issued**. Each of the three apps has its own profile and date.

- **Rebuilding doesn't reset the clock.** Xcode reuses a profile until it expires:
  builds made on Nov 9 carried a profile from Nov 3 that expired on Nov 10.
- **After expiry,** sign Xcode in if needed and rebuild. Each app gets a new 7
  days. Installing over the old copy is meant to keep its data; don't delete the app.
- **If iOS then refuses to open it,** the user trusts the developer again on the
  phone, while online: Settings > General > VPN & Device Management.
- **Before a trip,** start the 7 days fresh while the user is at the Mac: move that
  app's `.mobileprovision` file out of the folder shown above, then rebuild.
  *Untested.* Keep the file and put it back if the build fails, and never do this
  while Xcode is signed out.
- **Xcode keeps getting signed out** (found on Nov 11, Nov 27 and Dec 11; cause
  unknown). It only shows once a profile has expired, so check before the user leaves.
- A free account also allows only 3 installed apps, which the regular app and the
  two slots use up.

## Not built yet

**Show and renew expiry.** Add days left per app to `--status`, and a `--refresh`
that renews the profiles and rebuilds the regular app and both slots. The untested
step above has to be confirmed first, with Xcode signed in.

A paid Apple Developer membership (about $99 a year) is the only real fix for the
7-day limit: profiles last a year and the 3-app limit goes away. It would also
allow installs over cellular through RoamRun's `ota` command. Check first whether
it changes the team ID, since that could mean deleting the apps and their data once.
