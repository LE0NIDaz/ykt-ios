import SwiftUI
import Photos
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

/// 二维码展示 + 保存到相册（微信扫一扫支持从相册选码）。
struct QRCodeView: View {
    let image: UIImage?
    @State private var toast: String?

    var body: some View {
        VStack(spacing: 12) {
            if let image {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 230, maxHeight: 230)
                    .padding(12)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                Button("保存到相册") { save(image) }
                    .font(.footnote)
            } else {
                ProgressView().frame(height: 230)
            }
        }
        .alert(toast ?? "", isPresented: Binding(
            get: { toast != nil },
            set: { if !$0 { toast = nil } }
        )) {
            Button("好") { toast = nil }
        }
    }

    private func save(_ image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            DispatchQueue.main.async {
                guard status == .authorized || status == .limited else {
                    toast = "没有相册权限：设置 → 隐私与安全 → 照片 → 允许「添加照片」"
                    return
                }
                PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                } completionHandler: { success, _ in
                    DispatchQueue.main.async {
                        toast = success ? "已保存到相册，去微信扫一扫 → 相册选它"
                                         : "保存失败，请重试"
                    }
                }
            }
        }
    }
}
