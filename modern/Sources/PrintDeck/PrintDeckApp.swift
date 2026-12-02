#if os(iOS)
import SwiftUI
import UserNotifications
import PrintDeckCore

/// Lets print alerts show as banners while PrintDeck is open, too.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationPresenter()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound] }
}

@main
struct PrintDeckApp: App {
    @State private var store = PrinterStore()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if store.hasPrinter { DashboardView() } else { ConnectView() }
            }
            .environment(store)
            .onOpenURL { store.open($0) }
            .preferredColorScheme(.dark)
            .tint(.orange)
            .task {
                #if DEBUG
                DevRemote.shared.start(store: store)   // debug builds: let tools/phone/phone.sh drive the app
                #endif
                UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            }
        }
        .onChange(of: phase) { _, p in
            // Poll only while the app is on screen, or while failure detection keeps it running for a print.
            if p == .active { store.start() } else if !store.failureWatch.keepsRunning { store.stop() }
        }
    }
}

/// First run (or "Change printer"): ask for the printer's address and check it answers.
struct ConnectView: View {
    @Environment(PrinterStore.self) private var store
    @State private var address = ""
    @State private var checking = false
    @State private var error: String?
    @State private var searching = false
    @State private var found: [FoundPrinter]?
    var onDone: (() -> Void)?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("192.168.0.185", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(connect)
                } header: {
                    Text("Printer address")
                } footer: {
                    Text("The printer's IP address or name on your Wi-Fi. PrintDeck works with an Elegoo Centauri Carbon on Elegoo's own firmware (stock or OpenCentauri) or on OpenCentauri COSMOS, and with other Klipper printers through Moonraker. Add a port if it isn't the usual one, for example printer.local:7125.")
                }
                Section {
                    Button(action: search) {
                        HStack {
                            Label("Find printers on this Wi-Fi", systemImage: "antenna.radiowaves.left.and.right")
                            if searching { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(searching)
                    if let found {
                        if found.isEmpty {
                            Text("None answered. Check the printer is on and on the same Wi-Fi, or type its address.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(found) { f in
                            Button {
                                address = f.address
                                connect()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(f.name).foregroundStyle(.primary)
                                    Text("\(f.address) · \(f.kind.label)\(f.detail.isEmpty ? "" : " · " + f.detail)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } footer: {
                    if found == nil { Text("Asks every address on your network, which takes a few seconds. iOS may ask to allow PrintDeck to find devices on your local network.") }
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
                Section {
                    Button(action: connect) {
                        HStack {
                            Text("Connect")
                            if checking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || checking)
                }
            }
            .navigationTitle("PrintDeck")
            .onAppear { if address.isEmpty { address = store.address } }
        }
    }

    private func search() {
        searching = true
        Task {
            found = await PrinterDiscovery.scan(seconds: 3)
            searching = false
        }
    }

    private func connect() {
        checking = true
        error = nil
        Task {
            do {
                try await store.connect(to: address)
                onDone?()
            } catch {
                self.error = error.localizedDescription
            }
            checking = false
        }
    }
}
#endif
