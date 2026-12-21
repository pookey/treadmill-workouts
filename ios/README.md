# Walking Pad for iPhone (Apple Health)

Macs can't write to Apple Health, so this small iPhone app does it. The Mac app saves each finished session (one minute or longer) as JSON in **iCloud Drive › Walking pad › Sessions**. This app reads that folder and saves each new session to Apple Health as an indoor walk or run, with distance, active calories, steps, heart rate and one segment per workout step. Sessions that have already been saved are skipped.

## Build and install (on the Mac, with the iPhone connected and Developer Mode on)

```bash
brew install xcodegen
cd ios
DEVELOPMENT_TEAM=<your team id> xcodegen generate
open WalkingPadHealth.xcodeproj      # choose your iPhone, then Run
```

On first launch, tap **Choose Folder** and pick *Walking pad/Sessions* in iCloud Drive, then allow Apple Health access. After that, opening the app saves any new sessions.

With a free Apple developer account, the app has to be re-installed from Xcode every 7 days.
