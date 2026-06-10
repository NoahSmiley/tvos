import UIKit

final class ImageLoader {

    static let shared = ImageLoader()

    private let cache = NSCache<NSString, UIImage>()
    private var activeTasks: [String: Task<UIImage?, Never>] = [:]
    private let queue = DispatchQueue(label: "me.athion.prime.imageloader", attributes: .concurrent)

    /// Artwork-tuned session. The shared session's URLCache is far too small
    /// for walls of 600–1920px art, so every cold launch re-downloaded the
    /// entire home screen; a disk-backed cache turns relaunches into local
    /// reads (or cheap 304 revalidations).
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 50 * 1024 * 1024,
                                   diskCapacity: 500 * 1024 * 1024)
        return URLSession(configuration: config)
    }()

    private init() {
        // 300 sounded generous until Live TV: hundreds of channel logos
        // cycling through evicted the home screen's posters every visit.
        cache.countLimit = 600
        cache.totalCostLimit = 100 * 1024 * 1024 // 100 MB
    }

    func loadImage(from url: URL?) async -> UIImage? {
        guard let url else { return nil }
        let key = url.absoluteString as NSString
        let mapKey = url.absoluteString

        if let cached = cache.object(forKey: key) {
            return cached
        }

        // Atomically coalesce duplicate in-flight requests: the check for an
        // existing task AND the insert of a new one happen inside a single
        // barrier block so two callers can never both create a task for the
        // same URL (the previous sync-read-then-barrier-write left a race
        // window between the two).
        let task: Task<UIImage?, Never> = queue.sync(flags: .barrier) {
            if let existing = activeTasks[mapKey] { return existing }
            let session = self.session
            let newTask = Task<UIImage?, Never> { [weak self] in
                do {
                    let (data, _) = try await session.data(from: url)
                    guard let decoded = UIImage(data: data) else { return nil }
                    // Force-decode here, off the main thread. UIImage(data:)
                    // defers JPEG decode to first *render* — which is the main
                    // thread, mid-scroll: one frame hitch per new card.
                    let image = decoded.preparingForDisplay() ?? decoded
                    // Cost reflects the *decoded* footprint (≈ w·h·4), not the
                    // compressed download size, so NSCache's totalCostLimit
                    // tracks real memory pressure and evicts on time.
                    let cost = Int(image.size.width * image.size.height *
                                   image.scale * image.scale * 4)
                    self?.cache.setObject(image, forKey: key, cost: cost)
                    return image
                } catch {
                    Log.error(.image, "Failed to load \(Log.url(url)): \(error)")
                    return nil
                }
            }
            activeTasks[mapKey] = newTask
            return newTask
        }

        let result = await task.value

        queue.sync(flags: .barrier) {
            _ = activeTasks.removeValue(forKey: mapKey)
        }

        return result
    }

    // MARK: - Dominant color memo

    /// `dominantColor` decodes and walks the full bitmap — worth doing exactly
    /// once per artwork, not once per cell configure as posters scroll in and
    /// out of view.
    private static let colorCache = NSCache<NSString, UIColor>()

    static func cachedDominantColor(for image: UIImage, key: String) async -> UIColor? {
        if let hit = colorCache.object(forKey: key as NSString) { return hit }
        guard let color = await Task.detached(priority: .utility, operation: { image.dominantColor }).value
        else { return nil }
        colorCache.setObject(color, forKey: key as NSString)
        return color
    }

    /// Channel-logo analysis (dark-logo detection + dominant color), memoized
    /// per logo URL — the same logos reappear on every Live TV rebuild.
    private final class LogoAnalysis {
        let isDark: Bool
        let dominant: UIColor?
        init(isDark: Bool, dominant: UIColor?) {
            self.isDark = isDark
            self.dominant = dominant
        }
    }

    private static let logoCache = NSCache<NSString, LogoAnalysis>()

    static func cachedLogoAnalysis(for image: UIImage, key: String) async -> (isDark: Bool, dominant: UIColor?) {
        if let hit = logoCache.object(forKey: key as NSString) {
            return (hit.isDark, hit.dominant)
        }
        let result = await Task.detached(priority: .utility) {
            (image.isDark, image.dominantColor)
        }.value
        logoCache.setObject(LogoAnalysis(isDark: result.0, dominant: result.1), forKey: key as NSString)
        return result
    }
}

extension UIImageView {
    /// Sets the image, fading it in when it arrived over the network rather
    /// than from cache. A frame-late image popping in reads as jank; a cache
    /// hit staying instant reads as fast. `elapsed` is the load duration;
    /// `targetAlpha` supports views that rest below full opacity.
    func setImage(_ image: UIImage?, loadedIn elapsed: TimeInterval, targetAlpha: CGFloat = 1) {
        guard let image else { self.image = nil; return }
        if elapsed > 0.06 {
            alpha = 0
            self.image = image
            UIView.animate(withDuration: 0.28, delay: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.alpha = targetAlpha
            }
        } else {
            self.image = image
            alpha = targetAlpha
        }
    }
}

// MARK: - Dominant Color Extraction

extension UIImage {
    /// Extracts the most prominent non-white/non-black color from the image
    var dominantColor: UIColor? {
        guard let cgImage = self.cgImage else { return nil }

        let size = CGSize(width: 8, height: 8)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var rawData = [UInt8](repeating: 0, count: Int(size.width * size.height * 4))

        guard let context = CGContext(
            data: &rawData,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: Int(size.width) * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.draw(cgImage, in: CGRect(origin: .zero, size: size))

        var bestR: CGFloat = 0, bestG: CGFloat = 0, bestB: CGFloat = 0
        var bestSaturation: CGFloat = 0

        for i in stride(from: 0, to: rawData.count, by: 4) {
            let r = CGFloat(rawData[i]) / 255.0
            let g = CGFloat(rawData[i + 1]) / 255.0
            let b = CGFloat(rawData[i + 2]) / 255.0

            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
            let brightness = maxC

            // Skip very dark, very light, or very desaturated colors
            if brightness < 0.15 || brightness > 0.9 { continue }
            if saturation < 0.1 { continue }

            if saturation > bestSaturation {
                bestSaturation = saturation
                bestR = r; bestG = g; bestB = b
            }
        }

        if bestSaturation > 0.1 {
            return UIColor(red: bestR, green: bestG, blue: bestB, alpha: 1)
        }

        return nil
    }

    /// Returns true if the image is mostly dark with no color (pure black logos on transparent)
    var isDark: Bool {
        guard let cgImage = self.cgImage else { return false }

        let size = CGSize(width: 10, height: 10)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var rawData = [UInt8](repeating: 0, count: Int(size.width * size.height * 4))

        guard let context = CGContext(
            data: &rawData,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: Int(size.width) * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }

        context.draw(cgImage, in: CGRect(origin: .zero, size: size))

        var totalBrightness: CGFloat = 0
        var maxSaturation: CGFloat = 0
        var opaquePixels: CGFloat = 0

        for i in stride(from: 0, to: rawData.count, by: 4) {
            let a = CGFloat(rawData[i + 3]) / 255.0
            if a < 0.3 { continue }
            let r = CGFloat(rawData[i]) / 255.0
            let g = CGFloat(rawData[i + 1]) / 255.0
            let b = CGFloat(rawData[i + 2]) / 255.0
            totalBrightness += (r * 0.299 + g * 0.587 + b * 0.114)
            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            if maxC > 0 { maxSaturation = max(maxSaturation, (maxC - minC) / maxC) }
            opaquePixels += 1
        }

        guard opaquePixels > 0 else { return false }
        let avgBrightness = totalBrightness / opaquePixels

        // Only invert if truly dark AND has no color (pure black text logos)
        // Logos like ESPN (red on transparent) have saturation and should NOT be inverted
        return avgBrightness < 0.2 && maxSaturation < 0.3
    }
}
