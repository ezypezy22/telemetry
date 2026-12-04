import SwiftUI

@main
struct FlexTelemetryApp: App {
    @State private var radio = RadioClient()
    @AppStorage("useFahrenheit") private var fahrenheit = false

    var body: some Scene {
        WindowGroup("Flex Telemetry") {
            ContentView().environment(radio)
        }
        .defaultSize(width: 1500, height: 780)

        MenuBarExtra {
            ForEach(cardSpecs) { spec in
                if let m = radio.meter(named: spec.name) {
                    Text("\(spec.title): \(display(m, fahrenheit: fahrenheit).text)")
                }
            }
            Divider()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        } label: {
            Text(menuBarTitle)
        }
    }

    private var menuBarTitle: String {
        guard radio.connected else { return "Flex —" }
        let t = radio.meter(named: "PATEMP").map { display($0, fahrenheit: fahrenheit).text } ?? "—"
        let f = radio.meter(named: "MAINFAN").map { display($0, fahrenheit: fahrenheit).text } ?? "—"
        return "\(t) · \(f)"
    }
}
