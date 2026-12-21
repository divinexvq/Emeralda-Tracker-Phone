import SwiftUI
#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif

// The same source files build the Mac app and the iPhone app. These few helpers hide the
// differences between AppKit and UIKit.

extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

extension PlatformImage {
    static func from(_ cgImage: CGImage) -> PlatformImage {
        #if canImport(UIKit)
        UIImage(cgImage: cgImage)
        #else
        NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #endif
    }

    var cg: CGImage? {
        #if canImport(UIKit)
        cgImage
        #else
        cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }

    var pixelArea: Int {
        #if canImport(UIKit)
        Int(size.width * scale * size.height * scale)
        #else
        Int(size.width * size.height)
        #endif
    }
}

enum Device {
    static var isPhone: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }
}
