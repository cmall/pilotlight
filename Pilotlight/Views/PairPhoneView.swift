import CoreImage.CIFilterBuiltins
import SwiftUI

/// A QR code that hands the network key and addresses to the iPhone app.
struct PairPhoneView: View {
    @Environment(\.dismiss) private var dismiss
    let link: PairingLink

    var body: some View {
        VStack(spacing: 14) {
            Text("Connect Your iPhone").font(.title3.weight(.semibold))
            Text("Open Pilotlight on your iPhone or iPad and tap Scan Pairing Code, or point the Camera app at this code.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let image = Self.qrCode(link.url.absoluteString) {
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 240, height: 240)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Pairing code")
            }
            Text("This code contains your network key. Don't share a picture of it.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(width: 380)
    }

    static func qrCode(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
