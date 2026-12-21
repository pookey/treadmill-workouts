# Walking Pad for macOS

A native SwiftUI app for the KingSmith R3. It runs interval workouts with automatic speed control, shows the workout's zone-coloured profile and your position in it, reads a Bluetooth heart-rate strap (e.g. Polar H10), and saves a FIT file of each session.

```bash
./build-app.sh install     # builds and copies "Walking Pad.app" to ~/Applications
swift test                 # protocol, workout parser and FIT encoder tests
```

Needs Xcode (the script uses /Applications/Xcode.app). The first launch asks for Bluetooth permission.

- Workouts live in `~/Documents/Walking pad/Workouts/`: `.txt` files in the interval format described in the main README, or Zwift `.zwo` files. Starter workouts are copied there on first launch.
- FIT files go to `~/Documents/Walking pad/`.
- Safety: the belt only starts when you press Start, the workout pauses whenever the belt stops (for example from the remote), the app never restarts the belt by itself, and quitting pauses the belt.
- Cues: 10 s before each step a voice says what's next ("Next: 30 seconds at 9 kilometres per hour"), then it beeps at 3, 2 and 1 and gives a higher beep as the step starts. The device running the workout plays them (on the iPhone, also with the screen locked, ducking any music). Switch them off under **Cues** in the workout list. The Apple Watch taps your wrist at each step change; switch that off with **Step taps** on the Watch.
