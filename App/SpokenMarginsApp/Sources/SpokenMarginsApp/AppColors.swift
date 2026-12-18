import SwiftUI
import SessionKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// Moved out of Gate1RootView.swift so leaf views can compile without the root view (render spike, 12-18).
enum AppColors {
    static let listeningBackground = dynamicColor(AppSemanticColorRGB.listeningBackground)
    static let captureBackground = dynamicColor(AppSemanticColorRGB.captureBackground)
    static let listeningAccent = dynamicColor(AppSemanticColorRGB.listeningAccent)
    static let background = dynamicColor(AppSemanticColorRGB.background)
    static let panel = dynamicColor(AppSemanticColorRGB.panel)
    static let inputBackground = dynamicColor(AppSemanticColorRGB.inputBackground)
    static let border = contrastAware(AppSemanticColorRGB.border, increased: AppSemanticColorRGB.borderIncreased)
    static let text = dynamicColor(AppSemanticColorRGB.text)
    static let secondaryText = dynamicColor(AppSemanticColorRGB.secondaryText)
    static let green = dynamicColor(AppSemanticColorRGB.green)
    static let primaryAction = dynamicColor(AppSemanticColorRGB.primaryAction)
    static let softGreen = dynamicColor(AppSemanticColorRGB.softGreen)
    static let accent = dynamicColor(AppSemanticColorRGB.accent)
    static let accentSoft = dynamicColor(AppSemanticColorRGB.accentSoft)
    static let watchBackground = dynamicColor(AppSemanticColorRGB.watchBackground)
    static let watchControl = dynamicColor(AppSemanticColorRGB.watchControl)
    static let watchSecondary = dynamicColor(AppSemanticColorRGB.listeningSecondary)
    static let watchStar = dynamicColor(AppSemanticColorRGB.watchStar)
    static let dangerText = dynamicColor(AppSemanticColorRGB.dangerText)
    static let dangerBackground = dynamicColor(AppSemanticColorRGB.dangerBackground)
    static let interjectText = dynamicColor(AppSemanticColorRGB.captureText)
    static let bone = dynamicColor(AppSemanticColorRGB.bone)
    static let evergreen = dynamicColor(AppSemanticColorRGB.evergreen)
    static let onEvergreen = dynamicColor(AppSemanticColorRGB.onEvergreen)
    static let ochre = dynamicColor(AppSemanticColorRGB.ochre)
    static let coral = dynamicColor(AppSemanticColorRGB.coral)
    static let plum = dynamicColor(AppSemanticColorRGB.plum)
    static let star = dynamicColor(AppSemanticColorRGB.star)
    static let watchDanger = dynamicColor(AppSemanticColorRGB.watchDanger)

    static func dynamicColor(_ colors: AppDynamicRGB) -> Color {
        #if canImport(UIKit)
        return Color(UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? colors.dark : colors.light
            return UIColor(red: value.red, green: value.green, blue: value.blue, alpha: 1)
        })
        #elseif canImport(AppKit)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let value = isDark ? colors.dark : colors.light
            return NSColor(srgbRed: value.red, green: value.green, blue: value.blue, alpha: 1)
        })
        #else
        return Color(red: colors.light.red, green: colors.light.green, blue: colors.light.blue)
        #endif
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .foregroundStyle(.white)
            .background(AppColors.primaryAction.opacity(configuration.isPressed ? 0.78 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 14)
            .frame(minHeight: 42)
            .foregroundStyle(AppColors.text)
            .background(AppColors.softGreen.opacity(configuration.isPressed ? 0.7 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8)).expandedHitArea(vertical: 1)
    }
}

struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(AppColors.text)
            .background(AppColors.softGreen.opacity(configuration.isPressed ? 0.7 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8)).expandedHitArea(horizontal: 5, vertical: 5)
    }
}
