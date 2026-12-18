import SwiftUI

#if os(macOS) && !targetEnvironment(macCatalyst)
import AppKit

// iOS-only SwiftUI modifiers the app's views call, as no-ops on macOS, so the app's own view files compile here
// unchanged. They change keyboard and bar behaviour, never what a still picture of the screen shows. The app never
// links this file.

struct TextInputAutocapitalization: Sendable {
    static let never = Self(), sentences = Self(), words = Self(), characters = Self()
}

enum UIKeyboardType: Sendable { case `default`, URL, numberPad, decimalPad, emailAddress, asciiCapable, webSearch }

extension View {
    func textInputAutocapitalization(_ value: TextInputAutocapitalization?) -> some View { self }
    func keyboardType(_ value: UIKeyboardType) -> some View { self }
}

// The app's views hold decoded pictures as UIImage; NSImage stands in.
typealias UIImage = NSImage

extension NSImage {
    convenience init(cgImage: CGImage) { self.init(cgImage: cgImage, size: .zero) }
}

extension Image {
    init(uiImage: NSImage) { self.init(nsImage: uiImage) }
}

/// Stands in for `NavigationBarItem.TitleDisplayMode`, which macOS marks unavailable; the solver prefers this
/// available overload.
enum ShimTitleDisplayMode { case automatic, inline, large }

extension View {
    func navigationBarTitleDisplayMode(_ mode: ShimTitleDisplayMode) -> some View { self }
}

extension NSImage {
    private var bitmap: NSBitmapImageRep? { tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) }
    func pngData() -> Data? { bitmap?.representation(using: .png, properties: [:]) }
    func jpegData(compressionQuality: CGFloat) -> Data? {
        bitmap?.representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }
}
#endif
