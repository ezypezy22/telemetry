# HL2 Telemetry

Live telemetry for the **Hermes Lite 2**: temperature, supply voltage, PA current, DC input power,
raw forward/reflected readings, TX/RX state, ADC overload, TX-session stats, history with
min/avg/max, alerts and CSV/JSON export. Runs on Windows, Linux and macOS (Electron).

> **Status: untested on real hardware.** It was built from the OpenHPSDR "Protocol 1" description and
> checked against a simulator only. Which telemetry word carries which quantity, and the conversion
> formulas, follow the usual HL2 conventions from memory and may need correcting. The app shows every
> raw word so a mismatch is easy to spot, and it can write a diagnostic report to send back.

## For a tester with an HL2

1. **Close any other SDR program** that is using the radio (Thetis, Quisk, SparkSDR, …). Only one
   program can talk to the radio at a time.
2. Start HL2 Telemetry, click **Find** (or type the radio's IP address), then **Connect**.
3. Compare the decoded values (temperature, supply voltage, PA current) with a reference program or a
   meter. Type what you see into the **Notes** box.
4. Click **Save diagnostic report** and send the file back. It contains the raw words, which
   telemetry addresses the radio sent, and your notes. The radio's MAC address is blanked.

The app never transmits. It sends only discovery, start/stop, and idle command frames whose control bytes
are all zero (MOX off, no TX audio).

## Run from source

    npm install
    npm start

Try it without a radio: run `npm run sim` in one terminal (it pretends to be an HL2 on 127.0.0.1) and
connect the app to `127.0.0.1`.

    npm test          # protocol tests, including an end-to-end run against the simulator
    npm run dist      # build an installer for the current OS into dist/

Windows and Linux packages are built by the GitHub Actions workflow (`.github/workflows/build.yml`).
Builds are unsigned: on macOS right-click the app and choose Open the first time; on Windows,
allow the network access prompt. Discovery uses UDP broadcast on port 1024, so the computer must be on
the same network as the radio.

## Where things are

| File | What it does |
|---|---|
| `src/hl2.js` | Protocol: discovery, start/stop, frame decoding, conversions, mapping table |
| `src/main.js` | Electron main process: history, TX stats, alerts, export, diagnostic report |
| `src/renderer/` | The interface |
| `tools/sim.js` | Fake HL2 for development |

If real hardware shows a different word assignment or scale, change `MAPPING` and `convert` in
`src/hl2.js`; nothing else depends on them.
