import Photos
import UIKit

/// Saves photos and videos to the Photos library (add-only access).
enum MediaSaver {
    static func save(image: UIImage, _ done: @escaping (Bool) -> Void) {
        authorized { ok in
            guard ok else { return done(false) }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, error in
                FileLog.shared.log("media", "photo saved=\(success) \(error.map { "\($0)" } ?? "")")
                DispatchQueue.main.async { done(success) }
            }
        }
    }

    static func saveVideo(at url: URL, _ done: @escaping (Bool) -> Void) {
        authorized { ok in
            guard ok else { return done(false) }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                FileLog.shared.log("media", "video saved=\(success) \(error.map { "\($0)" } ?? "")")
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.async { done(success) }
            }
        }
    }

    private static func authorized(_ done: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            DispatchQueue.main.async { done(status == .authorized || status == .limited) }
        }
    }
}
