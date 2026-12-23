# Connecting to the phone

How a build gets from the Mac to the iPhone without a cable. Based on what past
builds did, up to 2026-12-18. Anything not tried is marked *untested*.

## Building

Run `ship-to-phone.sh` or `build-queue.py next` as usual. The script checks that
the phone answers, connects through RoamRun if it doesn't, checks that Xcode can
sign, and retries a dropped install once. Connecting can take about 3 minutes, before
and again after the build, so run it in the background or with a 10-minute timeout.
Branches started before this was added need `main` merged in, or the manual steps
below first.

| Exit code | Meaning | Do this |
|---|---|---|
| 1 | The build failed, or the checkout isn't usable | Read what it printed and the log it names. |
| 5 | Xcode can't sign | If it says Xcode is signed out, ask the user to sign in: Xcode > Settings > Accounts > +. Only they can. Otherwise pass on the error. |
| 6 | The phone can't be reached, or refused the install | Pass on what the script printed, then see "When it fails". |

Leave RoamRun's bridge running afterwards. Restart it only if its state is `error`
(the script does this). Don't turn on its device control, pair
anything, or change Tailscale's access rules.

### By hand

```sh
# Connect. Same command on any network; takes up to a minute. Go when ready is true.
# If state is error, run `"$RR" down iPhone` first: a failed bridge waits up to 10
# minutes between tries, and starting it again tries now.
RR=/Applications/RoamRun.app/Contents/MacOS/RoamRun
"$RR" up iPhone -d
"$RR" status iPhone --wait 60 --json | jq '.[0] | {state, ready, locked, detail}'
"$RR" doctor iPhone   # if it isn't ready: act on the first failure

# Signing. 0 means Xcode is signed out; it can then only build apps whose profile
# hasn't expired (.dev1 is Orca 1, .dev2 is Orca 2).
defaults read com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists | grep -c identifier
for p in ~/Library/Developer/Xcode/UserData/"Provisioning Profiles"/*.mobileprovision; do
  for k in Name ExpirationDate; do security cms -D -i "$p" 2>/dev/null | plutil -extract $k raw -; done
done
```

## How it works

| Where the phone is | Path | Needs |
|---|---|---|
| Same Wi-Fi as the Mac (`state: local`) | Xcode finds the phone by Bonjour and connects directly. RoamRun stands aside. | A network that lets devices see each other. Campus, hotel and guest Wi-Fi often don't. |
| Another Wi-Fi (`state: ready`) | RoamRun on the Mac poses as the phone on the local network and relays Xcode's traffic over Tailscale. | Tailscale on for both, RoamRun's bridge up, Mac awake. |
| Cellular, or sharing its own hotspot | Doesn't work. | Join any Wi-Fi, including another phone's hotspot. |

- There is no RoamRun app on the phone, only Tailscale.
- RoamRun only has the iPhone. The iPad needs the Mac's Wi-Fi or a cable.
- The direct link opens on demand and drops about 13 seconds after going idle, so
  `devicectl list devices` often says `unavailable` or `disconnected` for a
  reachable phone. RoamRun's `coreDevice` field is unreliable too. Trust `ready`.
- The phone's pairing port changes, probably when it restarts. RoamRun looks for the
  new one but gives up after 30 seconds, which a slow connection can exceed.
- A locked phone can still take an install; only the launch is refused. But a phone
  that has been locked for a while often stops answering.
- The bridge doesn't start at login, and it has stopped by itself once. The script
  starts it when needed, usually within 20 seconds.
- On battery the Mac is set to sleep after a minute idle. Plugged in, it isn't.

## When it fails

| Symptom | Do this |
|---|---|
| `state: local` but not ready | The network is blocking discovery, or Tailscale on the phone is (seen once). Ask the user to turn Tailscale off on the phone; if that fails, use a cable or put the phone on other Wi-Fi with Tailscale on. |
| `doctor` says the RemotePairing port doesn't answer, and the phone is unlocked and on Wi-Fi | The port has probably moved (it blocked builds on 2026-12-18). Ask the user to open RoamRun on the Mac, then the iPhone's Technical details > Find RemotePairing Port. No new pairing is needed. |
| Tailscale is online, but RoamRun can't reach the phone | Ask the user to unlock the phone, check it is on Wi-Fi, and turn Tailscale off and on. |
| CoreDevice error 4, 1011, 3002, 4000, 4016 or 12040 during the install | So far always the link or the phone, not the code. If the retry failed too, ask the user to unlock the phone and build again. |
| Installed, but couldn't launch | Usually the phone is locked; the user opens the app by hand. If the log says `not been explicitly trusted`, see below. |
| `Your team has no devices` (seen after signing in again) | The script fixes this with one build aimed at the phone. By hand: build with `-destination "id=<udid>" -allowProvisioningDeviceRegistration`. |

## The 7-day limit

The Apple account is free, so each app stops opening 7 days after its signing
profile was **issued**. Each of the three apps has its own profile and date.

- **Rebuilding doesn't reset the clock.** Xcode reuses a profile until it expires.
- **After expiry,** sign Xcode in if needed and rebuild. Each app gets a new 7
  days. Installing over the old copy is meant to keep its data; don't delete the app.
- **If iOS then refuses to open it,** the user trusts the developer again on the
  phone, while online: Settings > General > VPN & Device Management.
- **Before a trip,** try to start the 7 days fresh while the user is at the Mac: move
  that app's `.mobileprovision` file out of the folder shown above, rebuild, and check
  that the new file expires later. *Untested;* Xcode may fetch the old one again. Keep
  the file and put it back if the build fails. Never do this while signed out.
- **Xcode keeps getting signed out** (three times in a month; cause unknown). It only
  shows once a profile has expired, so check before the user leaves.
- A free account also allows only 3 installed apps, which the regular app and the
  two slots use up.

## Not built yet

- **Show expiry.** Print the date an app stops opening after each build and in
  `--status`, with a warning if Xcode is signed out. Read-only and ready to build.
- **Renew early.** A `--refresh` that renews the profiles and rebuilds all three apps.
  The untested step above has to be confirmed first.

A paid Apple Developer membership (about $99 a year) is the only real fix for the
7-day limit: profiles last a year and the 3-app limit goes away. Check first whether
it changes the team ID, since that could mean deleting the apps and their data once.
