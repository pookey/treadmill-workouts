# Treadmill Workouts

Mac, iPhone and Apple Watch apps that run a treadmill for you over Bluetooth. Pick a workout and the belt changes speed at every step, while the app shows where you are in it, your heart rate and what comes next.

The apps are called **Walking Pad**. They were written for the KingSmith R3 walking pad, and can also drive other treadmills that speak FTMS, the Bluetooth standard for gym machines.

> [!IMPORTANT]
> The KingSmith R3 is the only real treadmill these apps have run. Support for other makes has only been tested against a simulated one. See [Treadmills](#treadmills).

![iPhone app: the workout list, a workout running, the fitness test and a finished workout](docs/images/iphone.png)

![Mac app: the workout list and a workout running](docs/images/mac.png)

![Watch app: ready to start, a workout running, the controls, the belt speed and the summary](docs/images/watch.png)

<sub>Taken in the simulators and on a Mac with a simulated treadmill, so the figures are examples.</sub>

## What it does

- **Interval workouts.** Norwegian 4x4 and 30/15s are built in. Add your own as short text files or Zwift `.zwo` files.
- **Free walk.** Set the speed as you go, with a time or distance goal if you like.
- **Heart-rate mode.** The belt speeds up and slows down to keep you in a heart-rate zone.
- **Fitness test and training plan.** The test estimates your VO2max and sets your zones, then the app builds a 4 to 8 week plan from them.
- **One workout on every device.** Start on the Mac or the iPhone, and see and control it from the other or from the Watch.
- **Run it outside.** Take the same workouts and training sessions out with the iPhone or just the Watch: it tells you each step and its pace, says when to speed up or ease off, and records the route.
- **Heart rate** from a Bluetooth strap (such as a Polar H10) or the Apple Watch.
- **Apple Health, FIT files and history.** Workouts are saved to Apple Health by the iPhone, and as FIT files for Garmin Connect, Strava and others.
- **Body tracking (iPhone).** Front and side photos show where your body is changing over months, with a rough body fat range. Everything stays on the phone.
- **Body scan on the web.** The same measuring as a page for a phone without the app, with its own sign-in and photo history. See [web](web/README.md).
- **Live Activity.** Follow and pause the workout from the Lock Screen or the Dynamic Island.

## Treadmills

| Treadmill | Status |
|---|---|
| KingSmith R3 (`KS-AP-RQ3`) | Works, and is found by itself |
| Other treadmills with FTMS | Should work, but not yet tried on a real one. Choose yours in Settings › Treadmill |
| Treadmills with their own protocol, such as older WalkingPads and most NordicTrack and ProForm | Not supported |

The apps read the treadmill's speed range and never set more than the **Top speed** in Settings, which is 12 km/h until you change it. If it has an incline that apps can set, you get buttons for it, and workouts can have hills. The R3 has none, so incline has only been tried on a simulated treadmill.

If you try another make, please open an issue to say how it went. Stand beside the belt for the first start, speed change and pause.

## Safety

- The belt starts only when you press Start, and the app never restarts it by itself.
- **If an app closes unexpectedly, the belt can keep running.** Keep the treadmill's own remote or stop button within reach.
- On a treadmill that doesn't count steps, the app can't tell that you've stepped off.
- Outside, watch where you're going, not the screen: the voice and the taps are there so you don't have to look.
- The fitness test gives an estimate and isn't a medical test. Stop at once if you feel dizzy or faint, or have chest pain.

There is more in the [Mac app's notes](macos/README.md#safety).

## Install

There's no download yet, so you build the apps yourself on a Mac with Xcode.

**Mac** (macOS 14 or later):

```bash
git clone https://github.com/pookey/treadmill-workouts
cd treadmill-workouts/macos
./build-app.sh install     # puts Walking Pad.app in ~/Applications
```

**iPhone and Watch** (iOS 17 and watchOS 10 or later): follow [ios/README.md](ios/README.md). With a free Apple developer account, the apps have to be installed again every 7 days.

A treadmill usually takes one Bluetooth connection at a time, so close its own app first.

## Write a workout

One step a line, in km/h or in percent of your threshold speed. `4x` repeats the indented lines below it.

```
name: Norwegian 4x4
10m 45-75% Warm up
4x
  4m 106% Hard
  3m 55% Easy
5m 60-40% Cool down
```

On a treadmill with an incline, put it after the speed: `4m 5.0 @6% Hill`. Without one, the same workout runs flat.

Save it as a `.txt` file in `~/Documents/Walking pad/Workouts/` on the Mac. A linked iPhone gets it too.

## The code

| Folder | What's in it |
|---|---|
| [macos/](macos/README.md) | The Mac app, the screens it shares with the iPhone, and PadKit: the treadmill protocol, workouts and a simulated treadmill |
| [ios/](ios/README.md) | The iPhone app, the Watch app and the Live Activity |
| [docs/PROTOCOL.md](docs/PROTOCOL.md) | The KingSmith R3's Bluetooth protocol |

`cd macos && swift test` runs the tests, on a Mac or on Linux, without a treadmill.

The apps began in a separate repository with a Python library for the R3. That one is private, so the pull request numbers in the older commits, such as `kingsmith-r3#19`, lead nowhere.

## License

[MIT](LICENSE). Not affiliated with KingSmith. Use at your own risk.
