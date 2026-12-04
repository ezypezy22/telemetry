# Flex Telemetry

A macOS dashboard for the FlexRadio 8000 series, built with SwiftUI and developed against an 8600.
It talks to the radio over the SmartSDR network API (TCP 4992 for commands and status, UDP for meter data).

**Shows:** fan RPM (a dial whose blades spin with the real speed), PA temperature, PA and CPU supply
voltage, PA current, DC input power, PA efficiency and heat, forward/reflected power, SWR, mic level
and peak, ALC, compressor peak, S-meter (when a slice is open), TX/RX state, ATU status, oscillator
and GPS status, connected clients, link latency, and a TX-session summary (count, on-air time,
peaks).

**Also:** 24 hours of history saved between launches, per-tile min/avg/max, alerts with macOS
notifications (PA temperature, fan, supply voltage, SWR), °C/°F, and CSV/JSON export.

The fan speed is read-only. The API has no control for it.

## Build

Needs macOS 14+ and the Swift toolchain (Xcode or the Command Line Tools).

    ./build.sh        # builds "Flex Telemetry.app" next to the script (ad-hoc signed)

On first launch macOS asks for **Local Network** access; allow it. Enter the radio's IP address in the
window header and press Connect; it is remembered for next time. The app listens on UDP port
14991 for meter data, so it can run alongside SmartSDR.

GPS position is deliberately not read or stored.
