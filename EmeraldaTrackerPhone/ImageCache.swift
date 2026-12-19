import ImageIO
import SwiftUI

/// Card images are loaded once, kept in memory, and backed by a disk cache, so scrolling
/// back through results or switching screens never re-downloads or flickers.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let memory: NSCache<NSURL, PlatformImage> = {
        let cache = NSCache<NSURL, PlatformImage>()
        cache.countLimit = 900
        cache.totalCostLimit = 220 * 1024 * 1024
        return cache
    }()

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("PokemonTracker/Images", isDirectory: true)
        configuration.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 600 * 1024 * 1024, directory: directory)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 30
        configuration.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: configuration)
    }()

    private let loader = InFlight()

    func cached(_ url: URL) -> PlatformImage? {
        memory.object(forKey: url as NSURL)
    }

    func load(_ url: URL) async -> PlatformImage? {
        if let hit = cached(url) { return hit }
        return await loader.run(url) { [session, memory] in
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            guard let result = try? await session.data(for: request) else { return nil }
            let (data, response) = result
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            guard let image = ImageCache.decode(data, maxPixel: 900) else { return nil }
            memory.setObject(image, forKey: url as NSURL, cost: image.pixelArea * 4)
            return image
        }
    }

    /// Decodes the JPEG into a ready-to-draw bitmap here, off the main thread, so scrolling
    /// never stalls on image decoding.
    static func decode(_ data: Data, maxPixel: Int) -> PlatformImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return PlatformImage.from(cgImage)
    }

    /// Starts loading images that are about to scroll into view.
    func prefetch(_ urls: [URL]) {
        for url in urls where cached(url) == nil {
            Task.detached(priority: .utility) { _ = await ImageCache.shared.load(url) }
        }
    }

    private actor InFlight {
        private var tasks: [URL: Task<PlatformImage?, Never>] = [:]

        func run(_ url: URL, _ work: @escaping @Sendable () async -> PlatformImage?) async -> PlatformImage? {
            if let task = tasks[url] { return await task.value }
            let task = Task { await work() }
            tasks[url] = task
            let image = await task.value
            tasks[url] = nil
            return image
        }
    }
}

/// A remote image that shows instantly when cached and fades in when it arrives.
struct RemoteImage<Placeholder: View>: View {
    var url: URL?
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: PlatformImage?
    @State private var shownURL: URL?

    init(url: URL?, contentMode: ContentMode = .fill, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.contentMode = contentMode
        self.placeholder = placeholder
        let hit = url.flatMap { ImageCache.shared.cached($0) }
        _image = State(initialValue: hit)
        _shownURL = State(initialValue: hit == nil ? nil : url)
    }

    var body: some View {
        ZStack {
            if let image, shownURL == url {
                Image(platformImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                shownURL = nil
                return
            }
            if shownURL == url, image != nil { return }
            if let hit = ImageCache.shared.cached(url) {
                image = hit
                shownURL = url
                return
            }
            let loaded = await ImageCache.shared.load(url)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                image = loaded
                shownURL = loaded == nil ? nil : url
            }
        }
    }
}
