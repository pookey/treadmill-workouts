# Walking Pad for iPhone (Apple Health)

Macs can't write to Apple Health, so this small iPhone app does it. The Mac app saves each finished session (one minute or longer) as JSON in **iCloud Drive › Walking pad › Sessions**. This app reads that folder and saves each new session to Apple Health as an indoor walk or run, with distance, active calories, steps, heart rate and one segment per workout step. Sessions that have already been saved are skipped.

## Build and install (on the Mac, with the iPhone connected and Developer Mode on)

```bash
brew install xcodegen
cd ios
DEVELOPMENT_TEAM=<your team id> xcodegen generate
open WalkingPadHealth.xcodeproj      # choose your iPhone, then Run (the Watch app installs with it)
```

On first launch, tap **Choose Folder** and pick *Walking pad/Sessions* in iCloud Drive, then allow Apple Health access. After that, opening the app saves any new sessions.

With a free Apple developer account, the app has to be re-installed from Xcode every 7 days.

## Apple Watch app

The project also builds a Watch app (`WalkingPadWatch`), installed with the iPhone app. It needs watchOS 10 and iOS 17.

- **Workout in Apple Health.** The Watch runs the session as a real Apple Watch workout, so it's saved to Health with full credit for your Activity rings. Heart rate and active calories come from the Watch. Distance comes from the pad (the Watch's own indoor guess is switched off).
- **Heart rate on the Mac.** The Watch can't act as a Bluetooth heart-rate strap, so its heart rate goes Watch → iPhone (HealthKit workout mirroring) → Mac (local network, Bonjour `_walkingpad._tcp`). The Mac app shows it as "HR: 120 bpm (Watch)" and records it in the FIT file. A Polar H10 always wins when both are on, because it's more accurate in intervals.
- **Starting.** Either tap Walk or Run on the Watch, or start a workout on the Mac while the iPhone app is open: the iPhone then opens the Watch app on a matching workout. Ending the workout on the Mac ends it on the Watch.
- **No double saving.** The Watch stores the Mac's session id on its workout, and the Mac marks the session file as recorded by the Watch. The iPhone importer skips a session that is marked, that has a Health workout with the same id, or that a walk or run already in Health covers for at least half its time (from this app, Apple's Workout app or anything else).

Allow Local Network access on the iPhone and the Mac when asked. The iPhone and the Mac must be on the same Wi-Fi network.

## Live Activity (Lock Screen and Dynamic Island)

While a workout runs, the iPhone shows it as a Live Activity on the Lock Screen, in the Dynamic Island, in StandBy and, on watchOS 11 or later, in the Apple Watch's Smart Stack. It shows the step (number, name and time left), the target and actual speed, the time left in the workout, your heart rate (Polar strap or Watch) and the target's zone colour.

- **Run on this iPhone:** stays up to date with the phone locked, because the app keeps running in the background for the pad's Bluetooth.
- **Run on the Mac:** the iPhone app shows it while it's open or recently opened. The local network link sleeps when the app is in the background, so after 30 seconds without news the activity says to open the app. The countdowns keep running on their own in the meantime.
- The finished workout stays on the Lock Screen for 10 minutes.

Live Activities are on by default; they can be turned off in Settings › Walking Pad. The widget extension is `WalkingPadLive`, embedded in the iPhone app.
