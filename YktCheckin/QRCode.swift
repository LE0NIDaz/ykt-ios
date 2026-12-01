import SwiftUI
import CoreImage.CIFilterBuiltins

enum QRCode {
    static func image(_ content: String, scale: CGFloat = 10) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(
            by: CGAffineTransform(scaleX: scale, y: scale)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

/// 二维码展示 + 存到相册（微信扫码页可以从相册选二维码）。
struct QRCodeView: View {
    let image: UIImage?

    var body: some View {
        VStack(spacing: 12) {
            if let image {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 240, maxHeight: 240)
                    .padding(12)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                Button("保存到相册") { save(image) }
                    .font(.footnote)
            } else {
                ProgressView().frame(height: 240)
            }
        }
    }

    private func save(_ image: UIImage) {
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
    }
}
