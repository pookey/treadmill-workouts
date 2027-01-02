# Walking Pad for macOS

A native SwiftUI app for the KingSmith R3 and other FTMS treadmills. It runs interval workouts with automatic speed control, shows the workout's profile and your position in it, reads a Bluetooth heart-rate strap (e.g. Polar H10), and saves every session. The iPhone app ([../ios](../ios/README.md)) shares its code.

```bash
./build-app.sh install     # builds and copies "Walking Pad.app" to ~/Applications
swift test                 # also runs on Linux
```

Needs Xcode (the script uses /Applications/Xcode.app). The first launch asks for Bluetooth permission.


## Other treadmills

An R3 is found by itself. Any other treadmill that speaks FTMS, the Bluetooth standard for gym machines, can be picked in **Settings › Treadmill › Choose Treadmill**; the app then uses only that one. Its speed range and step size are read from the treadmill, and **Top speed** (12 km/h until you change it) is the most the app will ever set.

This has only been tested against a simulated treadmill, so try starting, changing speed and pausing from beside the belt first. Treadmills with their own protocol (older WalkingPads, most NordicTrack and ProForm) aren't supported. Without a step count, stepping off isn't noticed.

**Incline** is offered if the treadmill gives its range and says apps can set it. It's only changed when a workout has hills or you press the incline buttons, it goes flat again at the end, and the fitness test is always flat. If the treadmill won't take an incline, the workout says so and carries on. What it climbs goes into the FIT file and Apple Health.

## Workouts

- **Your own** live in `~/Documents/Walking pad/Workouts/`: `.txt` files or Zwift `.zwo` files. One step a line, in km/h (`5m 3.0-5.0 Warm up`) or in percent of your threshold speed (`4m 105% Hard`); An incline goes after the speed (`4m 5.0 @6% Hill`). `10x` repeats the indented lines below it.
- **Free walk**: + and − set the speed as you go, with a time or distance goal if you like.
- **Heart-rate mode**: the belt follows your heart rate to keep you in a zone.
- **Fitness test**: estimates VO2max, and sets your threshold speed and zones. **Training plan**: 4 to 8 weeks built from it, from the start date you choose. You can look through every session first, and reschedule or delete the plan later.
- **Zone matcher**: in the plan's easy sessions the belt works around the planned speed to keep you in zone 2: a little quicker until you get there, then back to the plan as your heart rate drifts up. It's on by default for easy and long sessions, off for threshold intervals (where it only slows you down), and not offered for 4×4s and 30/15s. Change it per type in the plan, or for one workout before you start.
- **Time in zone**: an easy or long plan session can last until you've had, say, 30 minutes in zone 2, instead of a fixed time. Only time in the zone counts, so the time left waits while you're below or above it. The main part ends after half as long again (at least 15 minutes more) whatever happens, and time without a heart-rate reading counts down as in a fixed-time session. Choose it before you start, or per type in the plan. Sessions run outside are always fixed time.
- During a workout: space pauses and resumes, ↑ and ↓ (or + and −) change the speed by 5%, or half a km/h on a free walk. **More** starts a step again or goes straight to the cool-down.

## Safety

- The belt only starts when you press Start. The app never restarts it by itself.
- Pause works at any moment, overtakes other commands, and is resent until the belt has stopped.
- The belt pauses when nobody has taken a step for 10 seconds (Settings › Pause the belt when I step off), when it keeps ignoring speed changes, and when the pad reconnects after dropping out.
- Quitting pauses the belt. If the app is closed any other way, the belt keeps running (the pad has no watchdog): use the remote, or open the app again and press **Stop Belt**. The recording up to then is saved.

## Files

In `~/Documents/Walking pad/`: a FIT file per workout, `Sessions/` (the same with everything the history and Apple Health need), `Fitness tests/` and `Training plan.json`.

## Code

- `Sources/PadKit`: everything without a screen or a radio. `PadClient` talks to the pad through a `PadTransport`; `WorkoutRunner` runs a workout; `SimulatedPad` is a pretend pad that speaks the real protocol (docs/PROTOCOL.md) and can misbehave on request, for the tests and the Simulator. `SimulatedPad(.init())` is a treadmill of another make (`WALKINGPAD_SIMULATE_OTHER=1` in the apps).
- `Sources/WalkingPad/Shared`: screens, Bluetooth and app state, for the Mac and the iPhone.
- `defaults write io.github.pookey.walkingpad simulatePad -bool YES` uses the pretend pad in the Mac app. `WALKINGPAD_BELT_CHECK` runs a hands-off check of the real one (see `BeltCheck.swift`: the belt moves).
