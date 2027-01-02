@_exported import SwiftUI
extension View { public func quickLookPreview<I: RandomAccessCollection>(_ u: Binding<URL?>, in: I) -> some View where I.Element == URL { self } }
