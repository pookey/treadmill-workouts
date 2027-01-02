# Walking Pad for iPhone and Apple Watch

The iPhone app runs workouts on the pad by itself, over Bluetooth, with the same screens as the Mac app (the code is shared; see [../macos](../macos/README.md)). It also saves workouts to Apple Health, shows a Live Activity, and links the Mac and the Apple Watch.

## Build and install (on the Mac, with the iPhone connected and Developer Mode on)

```bash
brew install xcodegen
cd ios
DEVELOPMENT_TEAM=<your team id> xcodegen generate
open WalkingPadHealth.xcodeproj      # choose your iPhone, then Run (the Watch app installs with it)
```

With a free Apple developer account, the app has to be re-installed from Xcode every 7 days. In the Simulator, the apps use a pretend pad.

## Apple Health

- Every workout of a minute or more is saved as an indoor walk or run (outdoor, with its route, if you ran outside), with the pad's distance and steps, calories, heart rate second by second, and one segment per workout step.
- A workout that can't be saved straight away (Apple Health is closed to apps while the iPhone is locked) is kept, and saved the next time the iPhone is unlocked with the app running, or when you open it.
- The Mac can't write to Apple Health. It sends its workouts to the iPhone when the two are linked, and also leaves a copy in **iCloud Drive › Walking pad › Sessions**. Choose that folder once, under Settings › Apple Health, to pick up workouts the Mac ran while the iPhone app was closed.
- A workout that Health already has is skipped: one with the same id, or a walk or run that covers at least half of the same time.

## Running outside

Any workout in the list, a training plan session or a free walk can be done outside, without the treadmill. The fitness test and heart-rate mode can't.

- **With the iPhone:** choose **Run Outside** on the plan's card, or **Run Outside Instead** on a workout's ready screen. The phone can be locked in a pocket. The Watch, if you wear it, is a remote and gives your heart rate.
- **With the Watch alone:** choose a workout on it, then **Run Outside**. The iPhone can stay at home. The Watch saves the workout and its route to Apple Health, and the iPhone's history and training plan catch up when the two are next together.

The steps last as long as on the treadmill, at the same speeds, shown as pace (minutes per kilometre). A hill step becomes the flat pace that's as hard. A voice says each step before it starts, with 3-2-1 beeps or taps, and says "Speed up" or "Ease off" when you've been well off the pace for a while. Easy steps only ever get "Ease off", and steps under 45 seconds get neither, because GPS is too slow to judge them. The clock doesn't stop at traffic lights: use Pause.

GPS starts when you open the workout, and Start works without waiting for it. The route is kept on the iPhone, in the workout's FIT file and in Apple Health, and isn't sent to the Mac. The map in History comes from Apple Maps.

## Body tracking

The **Body** tab turns front and side photos into sizes for the chest, waist, top and bottom of the hips, and each upper arm, forearm, thigh and calf, and a rough range for body fat. Tape measurements, also of the neck and shoulders, can go beside them.

- **How It Works:** steps for the tape, with a drawing of where it goes, and for the photos and video. The words are the web page's own ([help.json](../web/site/help.json)).
- **Tape sets the level:** where photos and tape were done within three days of each other, their ratio is averaged over every such time, and applied to all check-ins. So the sizes match the tape, and the trend keeps its shape.
- **What counts as a change:** photos of the same body differ by a centimetre or more, so smaller changes say "no clear change". It starts from typical figures. After four or more check-ins within three days it uses your own scatter; about ten is better.
- **In 3D:** one check-in as a figure to turn and zoom (Your Body in 3D), or two with one inside the other (from Compare). It's a neutral figure with a head, hands and feet, shaped to the sizes and to the proportions, posture and curves in the front and side outlines. Two bodies share one posture, and changes too small to be sure of are drawn as none. It's the web page's own code ([body3d.js](../web/site/js/body3d.js)) in a web view, kept in the app and never online.
- **Video test:** films slow turns, arms out and hands behind the head, and measures them beside the photos, to find out which varies less. It changes nothing in the check-ins. The web page has the same test. The waist and hips come from their width averaged over every direction (times pi, that's what a tape measures), and the scale from the ears and ankles, so the top of the head may leave the picture in a small room. The videos are kept, without sound, to measure again.
- **What it can't do:** shape doesn't tell muscle from fat, and it isn't medical advice.
- **Where it's kept:** only on the iPhone, in the app's private folder and encrypted while the phone is locked. Photos and videos also stay out of backups, and nothing goes to the Mac.
- **Apple Health:** it can fill in height, sex, age and weight. Saving waist and body fat is off until you turn it on.

In the Simulator, set `WALKINGPAD_BODY_DEMO=1` to see example check-ins.

## Linking the Mac

Pair once: **Settings › Pair with iPhone…** on the Mac and **Settings › Pair with Mac…** on the iPhone, then check that both show the same six digits. After that the link is encrypted with a key only the two of them have. When they're on the same network:

- the pad takes one Bluetooth connection, so the app that starts a workout gets the pad, and the other shows the workout with buttons that work;
- settings, fitness tests, the training plan, your workout files and the history are the same on both. Whatever changed last wins.

## Apple Watch

Needs watchOS 10. It lists the workouts and is a remote for the running one, laid out like Apple's Workout app: the figures fill the screen, swipe right for End, Pause, Cool Down and Skip Step, swipe left for the belt speed and what comes next, and a summary shows at the end. It taps your wrist before and at each step. A button press that doesn't reach the iPhone says so, so you know to use the pad's own remote.

- **It opens by itself.** When a pad workout starts on the iPhone (or on the Mac, with the iPhone app linked), the iPhone opens the Watch app with a tap on your wrist, and it stays in front until the workout ends. The Watch has to be on your wrist and unlocked. If it hasn't joined after about 25 seconds, the iPhone says so.
- During a pad workout the Watch runs a workout of its own to read your heart rate, which goes to the iPhone (and the Mac). A strap on the iPhone or Mac wins when both are on, and its readings reach whichever of the two runs the workout. The iPhone saves the workout to Health; the Watch's own copy is thrown away, so nothing counts twice.
- **If the iPhone app crashes** mid-workout, iOS opens it again, and it stops the belt and saves the workout up to then. The pad's Bluetooth connection, the Watch's workout and, without the Watch, a workout session on the iPhone (iOS 26) each make that happen. Swiping the app away is different: iOS then leaves it closed, so the app stops the belt as it goes.
- **Record only** (Walk or Run on the Watch, without the pad) is a normal Watch workout and is saved by the Watch, unless it lasted under a minute.

## Live Activity (Lock Screen and Dynamic Island)

While a workout runs, the iPhone shows it on the Lock Screen, in the Dynamic Island, in StandBy and, on watchOS 11 or later, in the Watch's Smart Stack, where tapping it opens the Watch app. **Pause** on the Lock Screen or in the Dynamic Island stops the belt without unlocking the phone; starting it again takes the app or the Watch.

- **Run on this iPhone:** stays up to date with the phone locked, because the app keeps running for the pad's Bluetooth.
- **Run on the Mac:** up to date while the iPhone app is open or was recently. After 30 seconds without news it says to open the app.
