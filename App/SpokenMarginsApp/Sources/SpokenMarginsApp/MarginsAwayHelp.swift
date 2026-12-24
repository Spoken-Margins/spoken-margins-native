import SessionKit
import SwiftUI
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

/// "Ways to add a Margin" (#5877, #6809): the four kinds, then every way to make one while the phone stays in a
/// pocket, and where that Margin lands. Reached from Help › Margins, from Settings › Listening, under Headphone
/// double-press, and from the tip shown after a save (`MarginWayTipSlot`). It replaces Help's
/// two Siri paragraphs, the Record a Margin paragraph and the screenshots link. The three Shortcuts actions stay as
/// they are; this page says why each differs ("Your own shortcut").
///
/// The page doesn't import AppIntents: nothing here is an intent's text (#6701).
struct MarginsAwayHelp: View {
    /// The phrases Siri knows for Add a Margin. `scripts/tests/test_siri_phrases.py` checks each is a registered
    /// AppShortcut phrase, so the page never teaches one Siri doesn't hear (#4814).
    static let siriPhrases = ["Add a Margin in Spoken Margins", "Spoken Margins add a Margin"]
    /// Moved word for word from Help (#3894, #4926). `test_siri_phrases.py` holds it to "until you dismiss it" and to
    /// no promise that listening comes back by itself.
    static let afterSiriNote = "After Siri says the Margin was added, Siri stays open until you dismiss it: press the side button or swipe it away. Spoken Margins has no way to close it. If your listening doesn't start again once Siri has closed, tap Play."
    static let landingSummary = "A Margin made any of these ways goes into your live session if one runs, else onto what's playing, else into a quick session at the top of your Library."

    /// One row per way to make a Margin away from the screen, in the page's order.
    enum Way: String, CaseIterable, Equatable {
        case lockScreen, headphones, actionButton, watch, siri, screenshots, ownShortcut
    }

    /// The rows the page shows. The Watch row needs a paired Watch: `WatchMarginReceiver.watchSupported` is true on
    /// every iPhone, so it can't decide this.
    static let title = "Ways to add a Margin"

    static func ways(watchPaired: Bool) -> [Way] {
        Way.allCases.filter { $0 != .watch || watchPaired }
    }

    /// The Headphones toggle as a view of the one stored setting Settings' picker also writes: on is Add a Margin,
    /// off is Skip forward. Not shown while the setting marks the place, which a switch can't say (#6854).
    static func headphoneToggle(_ stored: Binding<String>) -> Binding<Bool> {
        Binding(
            get: { HeadphoneDoublePressAction(storedValue: stored.wrappedValue).addsMargin },
            set: { stored.wrappedValue = HeadphoneDoublePressAction(addsMargin: $0).rawValue }
        )
    }

    @AppStorage(HeadphoneDoublePressAction.storageKey) private var headphoneDoublePress = HeadphoneDoublePressAction.default.rawValue
    /// Set by tests; otherwise read from WatchConnectivity on appear.
    private let watchPairedOverride: Bool?
    @State private var watchPaired = false

    init(watchPaired: Bool? = nil) {
        watchPairedOverride = watchPaired
        _watchPaired = State(initialValue: watchPaired ?? false)
    }

    var body: some View {
        List {
            Section {
                ExperienceEditorialHeader(eyebrow: "Margins", title: Self.title)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 4, trailing: 4))
                MarginKindsPicture()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 8, trailing: 4))
            }
            Section {
                ForEach(Self.ways(watchPaired: watchPaired), id: \.self) { way in
                    row(way)
                }
            } header: {
                Text("Without the screen")
            } footer: {
                Text(Self.afterSiriNote)
                    .accessibilityIdentifier("marginsAway.afterSiri")
            }
            Section {
                MarginsAwayLandingPicture()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 8, trailing: 4))
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.bone)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let watchPairedOverride {
                watchPaired = watchPairedOverride
            } else {
                watchPaired = Self.readWatchPaired()
            }
        }
    }

    @ViewBuilder
    private func row(_ way: Way) -> some View {
        switch way {
        case .siri:
            MarginsAwayRow(symbol: "waveform") {
                Text("\u{201C}\(Self.siriPhrases[0])\u{201D}")
                    .font(.headline)
                    .foregroundStyle(AppColors.evergreen)
            } detail: {
                Text("or \u{201C}\(Self.siriPhrases[1])\u{201D}, then say it")
            }
            .accessibilityIdentifier("marginsAway.siri")
        case .actionButton:
            NavigationLink {
                MarginsButtonSetupHelp().miniPlayerKeepOut()
            } label: {
                MarginsAwayRow(symbol: "button.programmable", title: MarginsButtonSetupHelp.title, detail: "Set it up")
            }
            .accessibilityIdentifier("marginsAway.actionButton")
        case .headphones:
            // A double-press that marks (Settings' third choice, #6854) is said as it is: a switch would erase it.
            if headphoneDoublePress == HeadphoneDoublePressAction.markPlace.rawValue {
                MarginsAwayRow(symbol: "airpods", title: "Headphones",
                               detail: "Double-press marks this place. Change it in Settings.")
                    .accessibilityIdentifier("marginsAway.headphones.marks")
            } else {
                let isOn = Self.headphoneToggle($headphoneDoublePress)
                Toggle(isOn: isOn) {
                    MarginsAwayRow(symbol: "airpods", title: "Headphones",
                                   detail: isOn.wrappedValue ? "Double-press adds a Margin. Say \u{201C}stop margin\u{201D} to end it."
                                       : "Double-press skips forward")
                }
                .tint(AppColors.evergreen)
                .accessibilityLabel("Headphone double-press adds a Margin")
                .accessibilityIdentifier("marginsAway.headphones.toggle")
            }
        case .lockScreen:
            MarginsAwayRow(symbol: "lock.iphone", title: "Lock Screen",
                           detail: "The mic on the card for what's playing, or for your live session")
                .accessibilityIdentifier("marginsAway.lockScreen")
        case .watch:
            MarginsAwayRow(symbol: "applewatch", title: "Apple Watch",
                           detail: "The complication, or Record and double-tap in the app")
                .accessibilityIdentifier("marginsAway.watch")
        case .screenshots:
            NavigationLink {
                ScreenshotMarginsHelp().miniPlayerKeepOut()
            } label: {
                MarginsAwayRow(symbol: "camera.viewfinder", title: ScreenshotShortcutRecipe.title, detail: nil)
            }
            .accessibilityIdentifier("marginsAway.screenshots.link")
        case .ownShortcut:
            NavigationLink {
                MarginsShortcutHelp().miniPlayerKeepOut()
            } label: {
                MarginsAwayRow(symbol: "square.stack.3d.up", title: MarginsShortcutHelp.title, detail: nil)
            }
            .accessibilityIdentifier("marginsAway.ownShortcut.link")
        }
    }

    private static func readWatchPaired() -> Bool {
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported() else { return false }
        return WCSession.default.isPaired
        #else
        return false
        #endif
    }
}

/// The four kinds of Margin (#6809), as pictures. Not buttons: each says where it is made. Picture exists only in a
/// live session.
struct MarginKindsPicture: View {
    enum Kind: String, CaseIterable {
        case say, write, picture, mark

        var title: String {
            switch self {
            case .say: "Say it"
            case .write: "Write it"
            case .picture: "Picture it"
            case .mark: "Mark it"
            }
        }

        var place: String {
            switch self {
            case .say: "The mic, on the player"
            case .write: "The pencil beside it"
            case .picture: "In a live session"
            case .mark: "The bookmark beside the mic"
            }
        }

        var symbol: String {
            switch self {
            case .say: "waveform"
            case .write: "character.cursor.ibeam"
            case .picture: "camera.fill"
            case .mark: "bookmark.fill"
            }
        }
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var moves = false

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top),
                            count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(Kind.allCases, id: \.self) { kind in
                tile(kind)
            }
        }
        .onAppear { if !reduceMotion { moves = true } }
    }

    private func tile(_ kind: Kind) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: kind.symbol)
                .font(.title2)
                .foregroundStyle(AppColors.evergreen)
                .frame(minHeight: 34)
                .symbolEffect(.bounce, options: .repeat(2), value: moves)
                .accessibilityHidden(true)
            Text(kind.title)
                .font(.headline)
                .foregroundStyle(AppColors.text)
            Text(kind.place)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("marginsAway.kind.\(kind.rawValue)")
    }
}

/// Action Button or Back Tap (#6809): both run a shortcut, so make one with Record a Margin, then pick it.
struct MarginsButtonSetupHelp: View {
    static let title = "Action Button or Back Tap"
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section("1 · In Shortcuts") {
                MarginsAwayRow(symbol: "plus", title: "New shortcut", detail: "Add the action Record a Margin")
                Button {
                    if let url = URL(string: "shortcuts://") { openURL(url) }
                } label: {
                    Text(ScreenshotShortcutRecipe.openShortcutsTitle).frame(maxWidth: .infinity, minHeight: 44)
                }
                .filledActionButton()
                .accessibilityIdentifier("marginsAway.buttonSetup.openShortcuts")
            }
            Section("2 · Then pick it") {
                MarginsAwayRow(symbol: "button.programmable", title: "Action Button",
                               detail: "Settings › Action Button › Shortcut")
                MarginsAwayRow(symbol: "hand.tap", title: "Back Tap",
                               detail: "Settings › Accessibility › Touch › Back Tap")
            }
            Section {
                MarginsAwayRow(symbol: "stop.fill", title: "End it by saying \u{201C}stop margin\u{201D}.", detail: nil)
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.bone)
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// "Your own shortcut": the three Spoken Margins actions, each named by what it takes, the three checks a shortcut
/// can run first (#6388), and Open Shortcuts.
struct MarginsShortcutHelp: View {
    static let title = "Your own shortcut"
    static let checksLine = "A shortcut can check first: Is Spoken Margins Playing?, Is a Live Session Running?, Is a Call On?"
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                MarginsAwayRow(symbol: "textformat", title: "Add Margin",
                               detail: "Words, from Dictate Text or Ask for Input")
                MarginsAwayRow(symbol: "waveform", title: "Add Voice Margin",
                               detail: "A recording, from Record Audio or Voice Memos")
                MarginsAwayRow(symbol: "button.horizontal.top.press", title: "Record a Margin",
                               detail: "Opens the app and records")
            } header: {
                Text("Spoken Margins actions")
            } footer: {
                Text(Self.checksLine)
            }
            Section {
                Button {
                    if let url = URL(string: "shortcuts://") { openURL(url) }
                } label: {
                    Text(ScreenshotShortcutRecipe.openShortcutsTitle).frame(maxWidth: .infinity, minHeight: 44)
                }
                .filledActionButton()
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("help.marginsAway.openShortcuts")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.bone)
        .navigationTitle(Self.title)
    }
}

/// One row: a 30 pt evergreen tile with its symbol, then a headline over a footnote.
private struct MarginsAwayRow<Title: View, Detail: View>: View {
    let symbol: String
    let title: Title
    let detail: Detail
    @ScaledMetric(relativeTo: .headline) private var tileSide: CGFloat = 30

    init(symbol: String, @ViewBuilder title: () -> Title, @ViewBuilder detail: () -> Detail) {
        self.symbol = symbol
        self.title = title()
        self.detail = detail()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: tileSide * 0.5, weight: .semibold))
                .foregroundStyle(AppColors.onEvergreen)
                .frame(width: tileSide, height: tileSide)
                .background(AppColors.evergreen, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title
                detail
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private extension MarginsAwayRow where Title == AnyView, Detail == AnyView {
    init(symbol: String, title: String, detail: String?) {
        self.init(symbol: symbol) {
            AnyView(Text(title).font(.headline).foregroundStyle(AppColors.text))
        } detail: {
            AnyView(Group { if let detail { Text(detail) } })
        }
    }
}

/// Where a Margin made away from the screen lands, in order: the live session if one runs, else what's playing, else a
/// quick session at the top of the Library. Nothing in it is tappable; VoiceOver reads it as one sentence.
private struct MarginsAwayLandingPicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var discSide: CGFloat = 22
    @State private var dropped = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            margin
                .padding(.bottom, 4)
                .opacity(dropped ? 1 : 0)
                .offset(y: dropped ? 0 : -10)
            place(1, "Your live session", note: "if one runs", first: true)
            orLine
            place(2, "What's playing", note: "at this moment", first: false)
            orLine
            place(3, "A quick session", note: "top of Library", first: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MarginsAwayHelp.landingSummary)
        .accessibilityIdentifier("marginsAway.landing")
        .onAppear {
            // Once, on appear; never loops. Still under Reduce Motion.
            guard !dropped else { return }
            withMotion(reduceMotion ? nil : .easeOut(duration: 0.7)) { dropped = true }
        }
    }

    private var margin: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(AppColors.ochre).frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                Text("Your Margin · 12:04").font(.subheadline.weight(.semibold))
                Text("Check the 2019 numbers he quotes here.").font(.callout)
            }
            .foregroundStyle(AppColors.interjectText)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var orLine: some View {
        Text("or")
            .font(.caption)
            .foregroundStyle(AppColors.secondaryText)
            .padding(.leading, 22)
    }

    private func place(_ number: Int, _ title: String, note: String, first: Bool) -> some View {
        HStack(spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(first ? AppColors.interjectText : AppColors.text)
                .frame(width: discSide, height: discSide)
                .background(first ? AppColors.listeningAccent : AppColors.softGreen, in: Circle())
            Text(title)
                .font(.subheadline.weight(.semibold))
                // listeningBackground is the same dark green in light and dark mode, so its title stays light.
                .foregroundStyle(first ? Color.white : AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
            // At AX3 and up the notes go, so each place keeps its whole name on the line.
            if dynamicTypeSize < .accessibility3 {
                Spacer(minLength: 8)
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(first ? AppColors.watchSecondary : AppColors.secondaryText)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            if first {
                shape.fill(AppColors.listeningBackground)
            } else {
                shape.strokeBorder(AppColors.border, style: StrokeStyle(lineWidth: 0.75, dash: [4, 3]))
            }
        }
    }
}
