import UIKit

/// Matches Jellyfin items to the bundled alternate-poster library
/// (PosterCache/[Title]/covers/) and serves the user's selected cover.
///
/// Everything expensive is paid once: the directory walk happens off the
/// launch path, folder matching (regex + fuzzy scan) is memoized per item —
/// including misses — and decoded images live in an NSCache. The scroll path
/// only ever touches `cachedPoster`, which is a single cache lookup.
final class PosterCacheManager {

    static let shared = PosterCacheManager()

    /// Poster library bundled into the app at PosterCache/.
    private let cacheBasePath: String

    /// itemId -> selected poster index (persisted)
    private var selections: [String: Int] = [:]

    /// Normalized title -> covers path mapping (built once, off-main).
    /// Includes both collection-level and individual movie entries.
    private var folderIndex: [String: String] = [:]

    /// covers path -> list of cover file paths
    private var coverFiles: [String: [String]] = [:]

    /// item.id -> covers path; `.some(nil)` memoizes a known miss so the
    /// fuzzy O(index) fallback never re-runs for the same title.
    private var matchMemo: [String: String?] = [:]

    /// Decoded custom posters, keyed by item.id.
    private let imageCache = NSCache<NSString, UIImage>()

    private let lock = NSLock()
    private var indexBuilt = false

    private let defaults = UserDefaults.standard
    private let selectionsKey = PrimeKeys.posterSelections

    private init() {
        if let bundlePath = Bundle.main.resourcePath {
            cacheBasePath = (bundlePath as NSString).appendingPathComponent("PosterCache")
        } else {
            cacheBasePath = ""
        }

        selections = defaults.dictionary(forKey: selectionsKey) as? [String: Int] ?? [:]
        imageCache.countLimit = 80

        // The directory walk is filesystem I/O — keep it off the launch path.
        // Until it finishes, readers just see misses and resolve async.
        Task.detached(priority: .utility) { [weak self] in
            self?.ensureIndex()
        }
    }

    // MARK: - Public API

    /// Instant lookup for the scroll path: returns a custom poster only when
    /// it is already decoded and cached. Never touches disk.
    func cachedPoster(for item: JellyfinItem) -> UIImage? {
        imageCache.object(forKey: item.id as NSString)
    }

    /// Resolves the custom poster off the main thread: folder match, file
    /// read, and decode happen here, once per title, then land in the cache.
    func resolvePoster(for item: JellyfinItem) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { [self] in
            ensureIndex()

            lock.lock()
            let memoized = matchMemo[item.id]
            let coversPath = memoized ?? matchFolderLocked(for: item)
            if memoized == nil { matchMemo[item.id] = coversPath }
            let paths = coversPath.flatMap { coverFiles[$0] } ?? []
            let index = selections[item.id] ?? 0
            lock.unlock()

            guard !paths.isEmpty else { return nil }
            let safePath = paths[index % paths.count]
            guard let image = UIImage(contentsOfFile: safePath) else { return nil }
            // Force-decode now; UIImage(contentsOfFile:) defers to first
            // render on the main thread otherwise.
            let decoded = image.preparingForDisplay() ?? image
            imageCache.setObject(decoded, forKey: item.id as NSString)
            return decoded
        }.value
    }

    // MARK: - Index

    private func ensureIndex() {
        lock.lock()
        defer { lock.unlock() }
        guard !indexBuilt else { return }
        indexBuilt = true
        buildIndexLocked()
    }

    private func buildIndexLocked() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cacheBasePath) else {
            Log.debug(.image, "Poster cache not found")
            return
        }

        guard let topFolders = try? fm.contentsOfDirectory(atPath: cacheBasePath) else { return }

        for folder in topFolders {
            let folderPath = (cacheBasePath as NSString).appendingPathComponent(folder)

            // Index the top-level folder's own covers (collection poster)
            indexCoversLocked(at: folderPath, name: folder)

            // Scan for sub-folders (individual movies inside a collection)
            guard let subFolders = try? fm.contentsOfDirectory(atPath: folderPath) else { continue }
            for sub in subFolders {
                guard sub != "covers" else { continue }
                let subPath = (folderPath as NSString).appendingPathComponent(sub)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: subPath, isDirectory: &isDir), isDir.boolValue else { continue }
                indexCoversLocked(at: subPath, name: sub)
            }
        }

        Log.debug(.image, "Indexed \(coverFiles.count) titles with custom posters")
    }

    private func indexCoversLocked(at folderPath: String, name: String) {
        let coversPath = (folderPath as NSString).appendingPathComponent("covers")
        let fm = FileManager.default

        guard let files = try? fm.contentsOfDirectory(atPath: coversPath) else { return }

        let imageFiles = files.filter { file in
            let ext = (file as NSString).pathExtension.lowercased()
            return ["jpg", "jpeg", "png", "webp"].contains(ext)
        }.sorted()

        guard !imageFiles.isEmpty else { return }

        let fullPaths = imageFiles.map { (coversPath as NSString).appendingPathComponent($0) }
        // Use the covers path as key (unique per folder)
        coverFiles[coversPath] = fullPaths

        let normalized = Self.normalize(name)
        // Individual movies override collection-level entries
        folderIndex[normalized] = coversPath
    }

    // MARK: - Matching (call with lock held)

    private func matchFolderLocked(for item: JellyfinItem) -> String? {
        let name = item.name
        let isCollection = item.type == "BoxSet"
        let normalized = Self.normalize(name)

        // 1. Exact match on item name
        if let path = folderIndex[normalized] {
            return path
        }

        // 2. Strip "collection" suffix (e.g. "Harry Potter Collection" -> "harry potter")
        let withoutCollection = normalized
            .replacingOccurrences(of: "\\s*collection$", with: "", options: .regularExpression)
        if withoutCollection != normalized, let path = folderIndex[withoutCollection] {
            return path
        }

        // 3. Try without year suffix like "(2010)"
        let withoutYear = normalized.replacingOccurrences(
            of: "\\s*\\(\\d{4}\\)$",
            with: "",
            options: .regularExpression
        )
        if withoutYear != normalized, let path = folderIndex[withoutYear] {
            return path
        }

        // 4. Try series name for episodes (e.g. "Breaking Bad")
        if let seriesName = item.seriesName {
            let normalizedSeries = Self.normalize(seriesName)
            if let path = folderIndex[normalizedSeries] {
                return path
            }
        }

        // 5. For collections, check if any folder key STARTS with the search term
        //    and points to a collection-level covers/ (top-level folder, not subfolder).
        //    This ensures "the lord of the rings" matches the parent folder, not a movie subfolder.
        let searchTerm = withoutCollection != normalized ? withoutCollection : withoutYear
        if isCollection {
            // Collection-level covers paths contain the base cache path + folder + /covers
            // Subfolder covers paths contain base + folder + subfolder + /covers (extra depth)
            let baseDepth = cacheBasePath.components(separatedBy: "/").count + 2 // base/folder/covers
            for (key, path) in folderIndex {
                let stripped = Self.normalize(
                    key.replacingOccurrences(of: "\\s*\\(.*?\\)$", with: "", options: .regularExpression)
                )
                if stripped == searchTerm || key.hasPrefix(searchTerm) {
                    let pathDepth = path.components(separatedBy: "/").count
                    // Only match collection-level (shallow) paths
                    if pathDepth <= baseDepth {
                        return path
                    }
                }
            }
        }

        // 6. Fuzzy: find the best (longest) key match for movies
        var bestMatch: (key: String, path: String)?
        for (key, path) in folderIndex {
            let matches = searchTerm.contains(key) || key.contains(searchTerm)
            if matches {
                if bestMatch == nil || key.count > bestMatch!.key.count {
                    bestMatch = (key, path)
                }
            }
        }
        if let best = bestMatch {
            return best.path
        }

        return nil
    }

    static func normalize(_ name: String) -> String {
        return name
            .lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
