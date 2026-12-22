# Proof of Workout

An iPhone app that reads an Oura Ring directly over Bluetooth and turns your days into a GitHub-style contribution heatmap. No Oura account, no cloud, no HealthKit: the history stays in a SQLite file on your phone.

> **Status: not yet tested with a real ring.** The protocol, sync and storage code is tested against a simulated ring, and CI builds and launches the app in the simulator. The Bluetooth protocol is unofficial and Oura can change it with a firmware update.

This is not a medical device and is not affiliated with Oura.

## What it shows

- **Year heatmap** of active minutes, time in bed, HRV or heart rate, with daily goals and streaks. An outlined square means no data; a gray one means zero.
- **Charts** by day, week, month and year for heart rate, active minutes, time in bed, sleeping heart rate, HRV, breathing, skin temperature, blood oxygen and battery.
- **Live heart rate** while the app is open.
- **Export** of daily values (CSV) or the whole database (SQLite).

It does not show step counts, sleep stages or Oura's scores. The app syncs when you open it or pull to refresh, not in the background. The ring keeps recording by itself, but its storage is finite, so open the app regularly.

## Install

You need a Mac with Xcode 16 or newer and an iPhone with iOS 17 or newer.

1. Open `ProofOfWorkout.xcodeproj`.
2. Under **Signing & Capabilities**, choose your team. Change the bundle identifier if Xcode says it is taken.
3. Select your iPhone and press **Run**.

The simulator has no Bluetooth. To see the app there, add `-demo` to the scheme's launch arguments for synthetic data.

## Connect a ring that is paired with the Oura app

A ring accepts only one key. To move it here it has to be factory reset, which **erases everything stored on the ring** and stops the Oura app from using it.

1. Open the Oura app and let it sync. Export anything you want to keep from your Oura account.
2. [Factory reset the ring](https://support.ouraring.com/hc/en-us/articles/360025446854-Factory-Reset-an-Oura-Product) from the Oura app. Do not set it up there again.
3. In iOS **Settings → Bluetooth**, forget the ring. Close or delete the Oura app.
4. Put the ring on its powered charger next to the phone. In Proof of Workout, tap **Connect to ring** and accept the pairing prompt.
5. Tap **Register this ring**.
6. Check that the ring battery shows a percentage. Wear the ring for a while, then sync again.

To go back, factory reset the ring again and set it up in the Oura app. This app has no reset command, so a ring registered here may need the [charger-based reset](https://github.com/Th0rgal/open_oura/blob/main/docs/factory-reset.md) described by the open_oura project, or help from Oura Support.

**The key exists only in this iPhone's Keychain.** If the phone is lost or erased, the ring needs another reset. The history is left out of iPhone backups and is deleted with the app, so export it now and then.

## How the numbers are made

| Metric | Source |
| --- | --- |
| Heart rate | Median of the beat intervals in each ring record |
| Active minutes | Minutes the ring rates at 3 MET or more |
| Time in bed | The ring's bedtime windows, overlaps merged, filed under the wake-up day |
| Sleeping heart rate, breathing | The ring's sleep summaries |
| HRV | The ring's five-minute RMSSD averages |
| Skin temperature | First sensor, 30–42 °C only, so a ring on the table is ignored |
| Blood oxygen | Experimental and uncalibrated |

The ring timestamps records with its own counter. The app sets the ring's clock on every sync, and the ring's log of that ties the counter to real time. Every record is stored in its original form, so better decoding can be added later.

## Code

- `RingCore/`: packets, decoding, sync and storage. No iPhone needed: `swift test --package-path RingCore` (on Linux, install `libsqlite3-dev`).
- `ProofOfWorkout/`: the SwiftUI app and the Bluetooth connection.
- `legacy/`: the original notebook that made heatmaps from an Apple Health export.

## Credits

Inspired by [RingScope](https://github.com/adhikary97/RingScope). This is a separate implementation and contains none of its code. The protocol knowledge comes from [open_oura](https://github.com/Th0rgal/open_oura) (MIT) and [ringverse/protocol](https://github.com/ringverse/protocol).
