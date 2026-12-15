# Laddkoll

[![Support me on Patreon](https://img.shields.io/badge/Patreon-Support%20my%20work-FF424D?style=flat&logo=patreon&logoColor=white)](https://www.patreon.com/AndersBjarby)

A small macOS menu bar app that shows where your charger's power goes: how much the computer uses, how much goes into the battery, and when the battery will be full.

It started on a morning when the battery sat at 7 % with the charger plugged in. The charger was a 30 W one and the computer was busy, so almost nothing reached the battery. Laddkoll ("charge check" in Swedish) makes that visible.

- **In the menu bar:** watts into the battery (`+24 W`) or out of it (`−12 W`).
- **Click for more:** the charger's rating, a bar that splits it into *computer*, *battery*, *USB devices* (a phone charging from the Mac) and *unused*, a scrolling 10-minute power chart, the battery level over the last hours with a dashed forecast, and an ETA for a full charge. When the computer uses more than the charger gives, it says so.

Apple Silicon, macOS 14 or later. No extra permissions.

## Download

A signed and notarized build is under [Releases](../../releases). Unzip it and move `Laddkoll.app` to Applications.

## How it measures

The figures come from `AppleSmartBattery` → `PowerTelemetryData` in the IORegistry. Those values are snapshots, and power use comes in bursts: one second the charger reads 0 W, the next 57 W, and the battery current swings between +1 A and −3.7 A on a ten-second cycle (the battery voltage swings with it, so this is real, not noise). Averaging such snapshots gives the wrong picture. Laddkoll therefore:

- takes the **battery** figure from how its capacity in mAh actually changes (a least-squares slope over 90 s, times the voltage),
- takes the **charger** figure as a 30-second average,
- takes what goes **out through the ports** (a phone charging from the Mac) from `PowerOutDetails`, which macOS refreshes once a minute, and names the device: a drive by its volume names, another USB device by its product name, or else by what it reported over USB Power Delivery,
- counts the **computer** as charger − battery − losses − port output, so it all adds up,
- forecasts **full** from the mAh slope over the last five minutes: full speed to 80 %, half speed after that.

## Build

```sh
./build.sh              # SwiftPM build, ad hoc signed, starts the app
./scripts/release.sh    # Developer ID + notarization with the account signed in to Xcode → dist/Laddkoll-<version>.zip
```

`release.sh` generates the Xcode project from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) and needs a Developer ID certificate. To use your own team, change `DEVELOPMENT_TEAM` in `project.yml` and `TEAM` in the script.

## License

MIT
