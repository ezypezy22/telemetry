First preview of **HL2 Telemetry**: live temperature, supply voltage, PA current, DC power, raw forward/reflected readings, TX/RX state, TX-session stats, history, alerts and CSV/JSON export for the Hermes Lite 2.

> **Pre-release: not yet tested on a real Hermes Lite 2.** It was built from the OpenHPSDR Protocol 1 description and checked against a simulator only. Which telemetry word carries which quantity, and the conversion formulas, may need correcting. Testing is exactly what this release is for.

### If you have an HL2
1. Close any other SDR program using the radio (Thetis, Quisk, SparkSDR, …). Only one program can talk to it at a time.
2. Download the file for your system below, start it, click **Find** (or type the radio's IP), then **Connect**.
3. Compare temperature, supply voltage and PA current with a reference program or meter, and type what you see into the **Notes** box.
4. Click **Save diagnostic report** and send the file back. The radio's MAC address is blanked in it.

The app never transmits: it only sends discovery, start/stop and idle command frames with MOX off.

### Downloads
- **Windows:** the `.exe` installer, or the `-win.zip` (no install).
- **macOS:** the `.dmg` (or `.zip`).
- **Linux:** the `.AppImage` (make it executable and run it), or the `.deb`.

These builds are unsigned. macOS: right-click the app and choose **Open** the first time. Windows: SmartScreen may warn; choose **More info → Run anyway**, and allow network access when asked.
