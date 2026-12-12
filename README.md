# Smart Tello

Native iPhone app to fly a DJI/Ryze Tello with joysticks, offline voice commands (EN/FR) and live video. Follow-me mode coming soon. SwiftUI, no Mac needed.

## Features

- **Joysticks:** two on-screen sticks like the official app. The left stick is altitude and turn, the right is forward/back and sideways. A finger that slides off the pad keeps controlling.
- **Voice:** on-device speech recognition, so it works on the Tello's Wi-Fi with no internet. English and French.
- **Live video:** H.264 from the drone. Turn the phone sideways for a full-screen view with the sticks over the picture.
- **Pocket Pilot UI:** a handheld-controller look with rubber thumbsticks, physical keys, a speed fader, a flight timer, an altitude ladder, and Liftoff / Landed pop-ups. Design mockups are in `design/`.
- **Safety:** Emergency cuts the motors on touch. An experimental soft emergency tries to restart the blades just above the floor.
- **Logs:** every command and reply is logged, with a share button for the log file.

## Voice commands

| Action | English | French |
| --- | --- | --- |
| Take off / land | take off, launch / land | décolle / atterris |
| Up / down | up, rise / down, lower | monte / descends |
| Left / right | left / right | gauche / droite |
| Forward / back | forward / back | avance / recule |
| Stop (hover) | stop, hover, halt | arrête |
| Emergency | emergency, kill | urgence |

Voice moves are short 0.7 s bursts. A held stick overrides voice on the same axis.

## Build

Requires Xcode, iOS 17+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. In `project.yml`, set `DEVELOPMENT_TEAM` and the bundle ids to your own.
2. Generate and build:

```bash
xcodegen generate
xcodebuild build -project SmartTello.xcodeproj -scheme SmartTello -destination 'generic/platform=iOS'
```

Run on a real iPhone: the simulator can't join the drone's Wi-Fi. Allow Local Network, Microphone and Speech Recognition when asked.

## Use

1. Power on the Tello and join its `TELLO-xxxxxx` Wi-Fi on the phone.
2. Open the app. It connects on its own, or tap Retry.
3. Fly with the sticks, the buttons, or tap Voice commands.

Tests (voice parser): `.claude/verify.sh` runs XcodeGen and the unit tests on a simulator.

## Notes

- The standard Tello has no `stop` command; Stop sends zero speeds so it hovers.
- The drone refuses takeoff when the battery is low or it is too hot. The app shows the reason.
- The drone replies to one source port, so the app always uses local UDP port 9000.

## Roadmap

- Follow-me (person detection on the video stream)
