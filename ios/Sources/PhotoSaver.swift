import Photos
import SwiftUI
import UIKit

/// 元画像を、元のファイルのまま(形式・画質を変えずに)写真アプリに保存する。
enum PhotoSaver {
    enum State: Equatable {
        case saving
        case done(Int)
        case failed(String)

        var message: String {
            switch self {
            case .saving: return "保存中…"
            case .done(let n): return n == 1 ? "写真に保存しました" : "\(n) 枚を写真に保存しました"
            case .failed(let m): return "保存できませんでした: \(m)"
            }
        }
    }

    static func save(_ items: [Item]) async -> State {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return .failed("写真への追加が許可されていません(設定 → View Fans → 写真)")
        }
        var saved = 0
        for item in items {
            do {
                let data = try await API.shared.imageData(item.imageId, variant: .original)
                try await PHPhotoLibrary.shared().performChanges {
                    let req = PHAssetCreationRequest.forAsset()
                    let opts = PHAssetResourceCreationOptions()
                    if let name = item.originalName, !name.isEmpty { opts.originalFilename = name }
                    req.addResource(with: .photo, data: data, options: opts)
                }
                saved += 1
            } catch {
                if saved == 0 && items.count == 1 { return .failed(error.localizedDescription) }
            }
        }
        if saved == 0 { return .failed("1枚も保存できませんでした") }
        return .done(saved)
    }
}

/// 写真への保存の進み具合を、画面の下に小さく出す。
struct SaveToast: View {
    let state: PhotoSaver.State?

    var body: some View {
        Group {
            if let state {
                Text(state.message)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 60)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: state)
        .allowsHitTesting(false)
    }
}
