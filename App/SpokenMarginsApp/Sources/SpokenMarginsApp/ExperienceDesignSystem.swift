import SessionKit
import SwiftUI
import UIKit

struct ExperienceEditorialHeader: View {
    let eyebrow: String
    let title: String
    let detail: String?

    init(eyebrow: String, title: String, detail: String? = nil) {
        self.eyebrow = eyebrow
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(eyebrow.uppercased())
                .font(.caption.weight(.bold))
                .tracking(1.15)
                .foregroundStyle(AppColors.evergreen)
            Text(title)
                .font(.system(.largeTitle, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
            if let detail {
                Text(detail)
                    .font(.body)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ExperienceSurface<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast

    let tint: Color?
    let padding: CGFloat
    let content: Content

    init(tint: Color? = nil, padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.tint = tint
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(AppColors.text)
            .background(AppColors.panel)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(tint ?? AppColors.border, lineWidth: contrast == .increased ? 2 : 0.75)
            }
    }
}

/// Apple's minimum hit area for a control. A control drawn smaller keeps its look and gets this much room to tap (#151).
enum TapTarget {
    static let minimum: CGFloat = 44
}

extension View {
    /// Gives a small control at least 44 × 44 pt to tap. Apply it after the visible background or clip, so the
    /// drawn shape stays the same size and only the hit area grows.
    func minimumTapTarget() -> some View {
        frame(minWidth: TapTarget.minimum, minHeight: TapTarget.minimum)
            .contentShape(Rectangle())
    }
}

extension View {
    /// Grows the hit area by this much on each side without moving anything: the layout keeps its size, and
    /// the control still looks the same. For controls in rows too tight to take a 44 pt frame (#1929).
    func expandedHitArea(horizontal: CGFloat = 0, vertical: CGFloat = 0) -> some View {
        padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .contentShape(Rectangle())
            .padding(.horizontal, -horizontal)
            .padding(.vertical, -vertical)
    }
}

/// A bare icon button label (dismiss ✕, clear search) with a 44 pt hit area around the unchanged glyph (#151).
struct TapTargetIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .minimumTapTarget()
    }
}

/// A row with a time or percent gutter on the left. The gutter's width scales with the text size so
/// "1:02:03" or "100%" fits; at accessibility sizes it would eat half the row, so the time sits above the
/// content instead (#1938).
struct GutterRow<Gutter: View, Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric private var gutterWidth: CGFloat
    private let alignment: VerticalAlignment
    private let spacing: CGFloat?
    private let gutter: Gutter
    private let content: Content

    init(
        gutterWidth: CGFloat,
        alignment: VerticalAlignment = .center,
        spacing: CGFloat? = nil,
        @ViewBuilder gutter: () -> Gutter,
        @ViewBuilder content: () -> Content
    ) {
        _gutterWidth = ScaledMetric(wrappedValue: gutterWidth, relativeTo: .caption)
        self.alignment = alignment
        self.spacing = spacing
        self.gutter = gutter()
        self.content = content()
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                gutter
                content
            }
        } else {
            HStack(alignment: alignment, spacing: spacing) {
                gutter.frame(width: gutterWidth, alignment: .leading)
                content
            }
        }
    }
}

struct ExperienceFilterChip<Content: View>: View {
    private let preferences = AppAccessibilityPreferences()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var wrappingVerticalPadding: CGFloat = 6
    let isActive: Bool
    /// The Library's chips show words at every text size, so a long label may wrap onto a second line
    /// inside a rounded rectangle (#4762). Other chips keep the one-line capsule.
    let allowsWrapping: Bool
    let content: Content

    init(isActive: Bool, allowsWrapping: Bool = false, @ViewBuilder content: () -> Content) {
        self.isActive = isActive
        self.allowsWrapping = allowsWrapping
        self.content = content()
    }

    // A 19 pt radius on a 38 pt chip is a capsule, so the wrapping shape only differs once the chip grows.
    private var shape: AnyShape {
        allowsWrapping ? AnyShape(RoundedRectangle(cornerRadius: 19, style: .continuous)) : AnyShape(Capsule())
    }

    var body: some View {
        HStack(spacing: 5) {
            // Under Differentiate Without Color the active chip says so with a glyph as well as its fill (#1922).
            if isActive && preferences.differentiatesWithoutColor {
                Image(systemName: "checkmark").font(.caption.weight(.bold)).accessibilityHidden(true)
            }
            content
                .fixedSize(horizontal: false, vertical: allowsWrapping)
        }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isActive ? AppColors.onEvergreen : AppColors.text)
            .padding(.horizontal, 13)
            .padding(.vertical, allowsWrapping && dynamicTypeSize.isAccessibilitySize ? wrappingVerticalPadding : 0)
            .frame(minHeight: 38)
            .background(isActive ? AppColors.evergreen : AppColors.panel)
            .clipShape(shape)
            .overlay {
                shape.stroke(isActive ? AppColors.evergreen : AppColors.border)
            }
            .minimumTapTarget()
            .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Marks a shared Margin the listener hasn't heard yet (#469). The word carries the meaning, not the color.
struct NewMarginBadge: View {
    var body: some View {
        Text("New")
            .font(.caption2.weight(.bold))
            .foregroundStyle(AppColors.onEvergreen)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(AppColors.evergreen, in: Capsule())
            .accessibilityLabel("New to you")
    }
}

extension View {
    func experienceListBlock(
        horizontalSizeClass: UserInterfaceSizeClass?,
        verticalPadding: CGFloat = 11
    ) -> some View {
        frame(maxWidth: horizontalSizeClass == .regular ? 960 : .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(
                top: verticalPadding,
                leading: horizontalSizeClass == .regular ? 28 : 16,
                bottom: verticalPadding,
                trailing: horizontalSizeClass == .regular ? 28 : 16
            ))
            .listRowSeparator(.hidden)
            .listRowBackground(AppColors.bone)
    }
}

/// The stop mark inside the spinner of a play button whose start is pending (#2098). It grows with the listener's text
/// size, as the play and pause glyphs beside it do, but is held to 1.6 times its size: the spinner and the circle around
/// it keep one size, and a mark any larger would overrun them (#3726).
struct StartPendingStopMark: View {
    private let baseSize: CGFloat
    @ScaledMetric private var scaledSize: CGFloat

    init(baseSize: CGFloat) {
        self.baseSize = baseSize
        _scaledSize = ScaledMetric(wrappedValue: baseSize, relativeTo: .caption)
    }

    var body: some View {
        Image(systemName: "stop.fill")
            .font(.system(size: min(scaledSize, baseSize * 1.6), weight: .bold))
    }
}

struct SMExperienceTypeCover: View {
    let id: String
    let mediaType: String
    let sourceReferenceType: String?
    let size: CGFloat

    init(row: LibraryItemRow, size: CGFloat) {
        id = row.id
        mediaType = row.mediaType
        sourceReferenceType = row.sourceReferenceType
        self.size = size
    }

    init(id: String, mediaType: String, sourceReferenceType: String? = nil, size: CGFloat) {
        self.id = id
        self.mediaType = mediaType
        self.sourceReferenceType = sourceReferenceType
        self.size = size
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
                .fill(background)
            Image(systemName: systemImage)
                .font(.system(size: size * 0.34, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Circle()
                .fill(foreground.opacity(0.13))
                .frame(width: size * 0.52, height: size * 0.52)
                .offset(x: size * 0.16, y: size * 0.18)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
        .accessibilityHidden(true)
    }

    private var systemImage: String {
        let normalized = mediaType.lowercased()
        if SpokenNoteItem.isSpokenNote(mediaType: mediaType) { return "mic.fill" }
        if normalized.contains("podcast") || normalized.contains("audio") { return "waveform" }
        if normalized.contains("epub") || normalized.contains("book") { return "book.closed.fill" }
        if normalized.contains("pdf") { return "doc.richtext.fill" }
        if sourceReferenceType == "url" { return "safari.fill" }
        return "doc.text.fill"
    }

    private var background: Color {
        switch stableSeed {
        case 0: AppColors.softGreen
        case 1: AppColors.ochre.opacity(0.20)
        default: AppColors.plum.opacity(0.16)
        }
    }

    private var foreground: Color {
        switch stableSeed {
        case 0: AppColors.evergreen
        case 1: AppColors.ochreText
        default: AppColors.plum
        }
    }

    private var stableSeed: Int {
        id.utf8.reduce(0) { partial, byte in (partial &* 31 &+ Int(byte)) % 3 }
    }
}

struct SMExperienceEmptyState: View {
    let systemImage: String
    let title: String
    let detail: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        ContentUnavailableView {
            // The headline wraps to as many lines as it needs at every text size. Set on the Text itself, the line limit
            // beats any one-line limit the system view sets around its label (#3837: "You’re not following anythin…").
            Label {
                Text(title)
                    .lineLimit(nil)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: systemImage)
            }
        } description: {
            Text(detail)
        } actions: {
            Button(actionTitle, action: action)
                .filledActionButton()
        }
        .frame(maxWidth: .infinity, minHeight: 260)
    }
}

/// The Follow control in a show row: a small filled pill drawn to the size of its word, inside a clear 44 pt target.
/// `filledActionButton()` puts the label's 44 pt frame inside the system's bordered padding, so a row's Follow became a
/// 120 × 58 pt pill that squeezed the show's title into hyphenated scraps on the Pack screen. Here the target is the
/// clear frame around the pill, so the hit area stays 44 pt and the row's text keeps its width. The label colour is
/// `onEvergreen` on evergreen, the pair the contrast audit checks (#537).
struct RowFollowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(AppColors.onEvergreen)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(AppColors.evergreen))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .frame(minWidth: TapTarget.minimum, minHeight: TapTarget.minimum)
            .contentShape(Rectangle())
    }
}

extension View {
    /// The filled action button. It sets the label to `onEvergreen`: the system's white label on
    /// dark-mode evergreen is about 1.8:1, which the owner couldn't read on Add to Library (#537).
    /// The contrast audit checks `onEvergreen` against evergreen and plum, so tint with one of those.
    func filledActionButton(tint: Color = AppColors.evergreen) -> some View {
        buttonStyle(.borderedProminent)
            .tint(tint)
            .foregroundStyle(AppColors.onEvergreen)
    }
}

/// The spinner inside a filled action button's label (#6732). `filledActionButton()` colours the label through
/// `foregroundStyle`, but a circular `ProgressView` draws in the `tint` (there the button's own fill) or the system's
/// grey, never the label colour: beside "Making link…" it was nearly invisible in dark mode. This one draws in
/// `onEvergreen`, the label colour the contrast audit checks against evergreen and plum. `test_filled_button_labels.py`
/// fails a plain `ProgressView()` in a filled button's label.
struct FilledButtonSpinner: View {
    var body: some View {
        ProgressView().tint(AppColors.onEvergreen)
    }
}

extension View {
    /// For a symbol in a fixed slot (a circle, a tile, a row's icon column): a fixed point size, since grown with the
    /// text it spills out of the slot onto the words (#6886, #6899). The words beside it still grow. Pass the default
    /// size of the text style it stands in for. It is a fixed font and not a `dynamicTypeSize` limit: that limit left a
    /// symbol with no font of its own at full AX5 size on the Your AI tiles.
    func slotGlyphFont(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        font(.system(size: size, weight: weight))
    }
}

/// A text field whose placeholder is drawn in the app's secondary text colour. SwiftUI's default placeholder is a
/// system grey: 1.73:1 on the input fill in light mode and 2.48:1 in dark (#3738). The call shape is `TextField`'s, so a
/// field changes by its name alone. Alerts keep the plain `TextField`: the system draws their fields.
struct AppTextField: View {
    private let title: String
    private let text: Binding<String>
    private let axis: Axis?

    init(_ title: String, text: Binding<String>, axis: Axis? = nil) {
        self.title = title
        self.text = text
        self.axis = axis
    }

    /// `labelsHidden()` alone leaves the field with no spoken name once it holds text, so the title is set again as
    /// its accessibility label (#7164).
    /// `TextField`'s axis is not optional, and its absence is the single-line default, so the two shapes stay apart.
    @ViewBuilder
    var body: some View {
        let prompt = Text(title).foregroundStyle(AppColors.secondaryText)
        if let axis {
            TextField(text: text, prompt: prompt, axis: axis) { Text(title) }.labelsHidden().accessibilityLabel(title)
        } else {
            TextField(text: text, prompt: prompt) { Text(title) }.labelsHidden().accessibilityLabel(title)
        }
    }
}

/// The one search box for the app's tabs that search (Library, Margins; #4018): a magnifier, an `AppTextField`, and a
/// clear button once there is text, in a panel at least 48 pt tall. A tap anywhere in the panel focuses the field. The
/// identifier sits on the field itself, since the UI tests query `app.textFields[...]`; the clear button's is
/// `<identifier>.clear`.
///
/// The keyboard it raises always has a way down (#4636): the Search key closes it, each screen that hosts the field
/// closes it on a drag with `.scrollDismissesKeyboard(.interactively)`, and a screen without its own Done adds
/// `.searchKeyboardDoneBar()`. All keep the text and leave the filters alone.
struct AppSearchField: View {
    private let placeholder: String
    private let text: Binding<String>
    private let identifier: String
    @FocusState private var isFocused: Bool

    init(_ placeholder: String, text: Binding<String>, identifier: String) {
        self.placeholder = placeholder
        self.text = text
        self.identifier = identifier
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityHidden(true)
            AppTextField(placeholder, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($isFocused)
                .onSubmit { isFocused = false }
                .accessibilityIdentifier(identifier)
            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                } label: {
                    TapTargetIcon(systemName: "xmark.circle.fill")
                        .foregroundStyle(AppColors.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("\(identifier).clear")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppColors.border) }
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
    }
}

extension View {
    /// A Done button on the keyboard bar of the screen that hosts an `AppSearchField` (#4636). It sits on the host's
    /// list, not inside the field, because a toolbar declared in a List row may never reach the navigation stack. It
    /// resigns the first responder, so the text, the filters and the sort stay as they are. Not for a sheet whose
    /// navigation bar already has its own Done.
    func searchKeyboardDoneBar() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
                .accessibilityIdentifier("search.keyboard.done")
            }
        }
    }
}

/// `AppTextField` for secrets, with the same placeholder colour.
struct AppSecureField: View {
    private let title: String
    private let text: Binding<String>

    init(_ title: String, text: Binding<String>) {
        self.title = title
        self.text = text
    }

    var body: some View {
        // A prompt makes a Form row show the label beside the field; the placeholder alone is what the row showed.
        SecureField(text: text, prompt: Text(title).foregroundStyle(AppColors.secondaryText)) {
            Text(title)
        }
        .labelsHidden()
    }
}

/// A listener-facing failure: an icon as well as a colour, because colour alone
/// cannot tell failure from status for a red-green colour-blind listener (#308).
struct FailureMessageLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .foregroundStyle(AppColors.dangerText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// Puts the app's input colour behind a `TextEditor`. A `TextEditor` paints its own opaque scroll background,
    /// black in the dark scheme, which covered a plain `.background(AppColors.inputBackground)` (#1563).
    func inputEditorBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(AppColors.inputBackground)
            .increasedContrastEdge(cornerRadius: 8)
    }
}

extension AppColors {
    /// Ochre for text, icons and control tints (#1920); `ochre` stays the fill. Lives here, not in Gate1RootView,
    /// which may not grow (hot-file ratchet).
    static let ochreText = dynamicColor(AppSemanticColorRGB.ochreText)
    /// Warning copy and its icon, in place of the system orange (#1920).
    static let warningText = dynamicColor(AppSemanticColorRGB.warningText)
    /// Text and icons on a `captureBackground` card, which is pale yellow in both appearances (#6739): `ochreText`,
    /// `secondaryText` and `evergreen` turn light in dark mode, so a capture card uses these fixed ones instead.
    static let captureOchreText = dynamicColor(AppSemanticColorRGB.captureOchreText)
    static let captureSecondaryText = dynamicColor(AppSemanticColorRGB.captureSecondaryText)
    static let captureEvergreen = dynamicColor(AppSemanticColorRGB.captureEvergreen)
}

extension AppColors {
    /// The system's unread blue, light and dark: the one colour for something new to the listener (#4698). Never green
    /// or orange, so it reads for red-green colour blindness beside the evergreen. Built from the audit's own values, so
    /// `AppColorContrastAudit` measures the dot against the row.
    static let unread = dynamicColor(AppSystemColorRGB.blue)
}
