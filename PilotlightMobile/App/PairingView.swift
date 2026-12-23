import SwiftUI
import VisionKit

struct PairingView: View {
    @Environment(AppModel.self) private var model
    @State private var scanning = false
    @State private var typing = false

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "flame.fill")
                .font(.system(size: 72))
                .foregroundStyle(.blue)
            Text("Pilotlight").font(.largeTitle.bold())
            Text("On your Mac, open Pilotlight › Settings › General and click Show Pairing Code.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            if DataScannerViewController.isSupported {
                Button { scanning = true } label: { Text("Scan Pairing Code").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
            }
            Button { typing = true } label: { Text("Enter Network Key").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .frame(maxWidth: 420)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pageBackground()
        .sheet(isPresented: $scanning) { ScannerSheet() }
        .sheet(isPresented: $typing) { ManualPairingSheet() }
    }
}

private struct ScannerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Group {
                if let problem {
                    ContentUnavailableView("Can't Scan", systemImage: "camera", description: Text(problem))
                } else {
                    Scanner(onLink: { link in
                        dismiss()
                        // Scanning was the user's decision; no second question.
                        model.pair(link)
                    }, onProblem: { problem = $0 })
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .navigationTitle("Scan Pairing Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let onLink: (PairingLink) -> Void
    let onProblem: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        guard !scanner.isScanning, !context.coordinator.started else { return }
        context.coordinator.started = true
        Task {
            // The first use asks for camera access.
            guard await AVCaptureAccess.request() else {
                onProblem("Allow camera access for Pilotlight in the Settings app, or type the network key instead.")
                return
            }
            do { try scanner.startScanning() } catch { onProblem(error.localizedDescription) }
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onLink: onLink) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

        let onLink: (PairingLink) -> Void
        var started = false
        private var done = false

        init(onLink: @escaping (PairingLink) -> Void) { self.onLink = onLink }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard !done, let text = code.payloadStringValue, let url = URL(string: text),
                      let link = PairingLink(url: url) else { continue }
                done = true
                scanner.stopScanning()
                onLink(link)
            }
        }
    }
}

private struct ManualPairingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var hosts = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("XXXXX-XXXXX-XXXXX-XXXXX", text: $key)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                } header: {
                    Text("Network Key")
                } footer: {
                    Text("Shown in Pilotlight on your Mac, in Settings › General.")
                }
                Section {
                    TextField("mini, 100.64.0.1", text: $hosts)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("Addresses (optional)")
                } footer: {
                    Text("Macs on your Wi-Fi appear by themselves. Add Tailscale names or addresses to reach them from elsewhere.")
                }
            }
            .navigationTitle("Connect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") {
                        let list = hosts.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
                        model.pair(PairingLink(networkKey: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                               hosts: list.filter { EndpointKey.parse($0) != nil }))
                        dismiss()
                    }
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
