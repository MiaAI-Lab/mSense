import CoreImage.CIFilterBuiltins
import SwiftUI

/// A QR code on white, so every camera reads it in every theme.
struct QRCode: View {
    let text: String
    let label: String
    var body: some View {
        if let code = Self.image(text) {
            Image(decorative: code, scale: 1).interpolation(.none).resizable().scaledToFit().frame(width: 230, height: 230)
                .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityElement().accessibilityLabel(label)
        }
    }
    static func image(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
}
