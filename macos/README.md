# Walking Pad for macOS

A native SwiftUI app for the KingSmith R3. It runs interval workouts with automatic speed control, shows the workout's profile and your position in it, reads a Bluetooth heart-rate strap (e.g. Polar H10), and saves every session. The iPhone app ([../ios](../ios/README.md)) shares its code.

```bash
./build-app.sh install     # builds and copies "Walking Pad.app" to ~/Applications
swift test                 # also runs on Linux
```

Needs Xcode (the script uses /Applications/Xcode.app). The first launch asks for Bluetooth permission.

## Workouts

- **Your own** live in `~/Documents/Walking pad/Workouts/`: `.txt` files or Zwift `.zwo` files. One step a line, in km/h (`5m 3.0-5.0 Warm up`) or in percent of your threshold speed (`4m 105% Hard`); `10x` repeats the indented lines below it.
- **Free walk**: + and − set the speed as you go, with a time or distance goal if you like.
- **Heart-rate mode**: the belt follows your heart rate to keep you in a zone.
- **Fitness test**: estimates VO2max, and sets your threshold speed and zones. **Training plan**: 4 to 8 weeks built from it.
- During a workout: space pauses and resumes, ↑ and ↓ (or + and −) change the speed by 5%, or half a km/h on a free walk. **More** starts a step again or goes straight to the cool-down.

## Safety

- The belt only starts when you press Start. The app never restarts it by itself.
- Pause works at any moment, overtakes other commands, and is resent until the belt has stopped.
- The belt pauses when nobody has taken a step for 10 seconds (Settings › Pause the belt when I step off), when it keeps ignoring speed changes, and when the pad reconnects after dropping out.
- Quitting pauses the belt. If the app is closed any other way, the belt keeps running (the pad has no watchdog): use the remote, or open the app again and press **Stop Belt**. The recording up to then is saved.

## Files

In `~/Documents/Walking pad/`: a FIT file per workout, `Sessions/` (the same with everything the history and Apple Health need), `Fitness tests/` and `Training plan.json`.

## Code

- `Sources/PadKit`: everything without a screen or a radio. `PadClient` talks to the pad through a `PadTransport`; `WorkoutRunner` runs a workout; `SimulatedPad` is a pretend pad that speaks the real protocol (docs/PROTOCOL.md) and can misbehave on request, for the tests and the Simulator.
- `Sources/WalkingPad/Shared`: screens, Bluetooth and app state, for the Mac and the iPhone.
- `defaults write io.github.pookey.walkingpad simulatePad -bool YES` uses the pretend pad in the Mac app. `WALKINGPAD_BELT_CHECK` runs a hands-off check of the real one (see `BeltCheck.swift`: the belt moves).
