import SessionKit
import SwiftUI

extension View {
    /// Opens "hear it without the pauses" (#7152) over this screen. The sheet watches nothing of the app's model.
    func pauseComparisonSheet(
        _ request: Binding<PauseComparisonRequest?>, services: @escaping () -> PauseComparisonServices,
        onDismiss: (() -> Void)? = nil, fileID: String = #fileID, line: Int = #line
    ) -> some View {
        trackedSheet(item: request, onDismiss: onDismiss, fileID: fileID, line: line) { opened in
            AnyView(PauseComparisonSheet(request: opened, services: services()))
        }
    }
}

/// #7152: a recording as it was said, then with its pauses taken out, then what shared Margins should do. Or a practice
/// recording first, for a listener with no Margin yet.
struct PauseComparisonSheet: View {
    @StateObject private var model: PauseComparisonModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityFocusState private var titleFocused: Bool

    init(request: PauseComparisonRequest, services: PauseComparisonServices) {
        _model = StateObject(wrappedValue: PauseComparisonModel(request: request, services: services))
    }

    private var isLarge: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        VStack(spacing: 0) {
            closeRow
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    heading
                    PauseComparisonCard(model: model)
                    line
                    if isLarge { PauseComparisonChoice(model: model) }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
            VStack(spacing: 12) {
                // At the largest sizes the choice scrolls under the picture; pinned, it would leave no room for either.
                if !isLarge { PauseComparisonChoice(model: model) }
                PauseComparisonAction(model: model, done: { dismiss() })
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(AppColors.bone.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pauses.sheet")
        .onAppear(perform: model.begin)
        .onDisappear(perform: model.close)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.leftTheApp() }
            if phase == .active { model.cameBack() }
        }
        .onChange(of: model.stage) { _, _ in titleFocused = true }
        .onChange(of: model.hasHeardBoth) { _, both in
            guard both, let comparison = model.comparison else { return }
            AccessibilityNotification.Announcement(
                MarginPauseWords.result(comparison, isPractice: model.practiceMargin) + " " + MarginPauseWords.choiceLabel).post()
        }
    }

    private var closeRow: some View {
        HStack {
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(MarginPauseWords.close)
            .accessibilityIdentifier("pauses.close")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private var isPracticing: Bool {
        [.practice, .recording, .needsMicrophone, .needsSpeech].contains(model.stage)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.stage == .nothing ? MarginPauseWords.nothingTitle : isPracticing ? MarginPauseWords.practiceTitle : MarginPauseWords.title)
                .font(.title2.bold())
                .fontDesign(.serif)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
                .accessibilityIdentifier("pauses.title")
            if isPracticing {
                Text(MarginPauseWords.practicePrompt)
                    .font(.body)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One line under the picture: what came out, or what went wrong. Its room is kept, so nothing above moves.
    private var line: some View {
        Text(lineWords ?? " ")
            .font(.callout)
            .foregroundStyle(AppColors.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(lineWords == nil)
            .accessibilityIdentifier("pauses.line")
    }

    private var lineWords: String? {
        switch model.stage {
        case .needsSpeech: MarginPauseWords.needsSpeech
        case .needsMicrophone: MarginPauseWords.needsMicrophone
        case .failed: MarginPauseWords.failed
        case .missing: MarginPauseWords.missing
        case .nothing: MarginPauseWords.nothing
        case .ready where model.hasHeardBoth:
            model.notice ?? model.comparison.map { MarginPauseWords.result($0, isPractice: model.practiceMargin) }
        default: model.notice
        }
    }
}

/// The cream card: the recording's picture and, once there are two versions, a tile for each.
private struct PauseComparisonCard: View {
    @ObservedObject var model: PauseComparisonModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 8) {
            picture
                .frame(height: 170)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(pictureLabel)
                .accessibilityIdentifier("pauses.picture")
            Text(caption ?? " ")
                .font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundStyle(AppColors.captureOchreText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                // Faded, not removed: at the largest sizes it wraps, and the tiles under it would jump mid-play.
                .opacity(model.stage == .ready && model.isClosedUp ? 0 : 1)
                .accessibilityHidden(true) // the picture's label says it
            if model.stage == .ready, let comparison = model.comparison {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    tile(.original, MarginPauseWords.asSaid, comparison.durationMs)
                    tile(.cleaned, MarginPauseWords.without, comparison.cleanedDurationMs)
                }
            }
        }
        .padding(14)
        .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var picture: some View {
        switch model.stage {
        case .practice, .needsMicrophone, .needsSpeech, .recording:
            // The shape to aim for; the voice fills it, and then the newest sound stays in view.
            let live = Array(model.liveHeights.suffix(PausePracticeShape.bars.count))
            let shape = PausePracticeShape.bars
            PauseBars(count: shape.count, isGone: { _ in false }) { index in
                index < live.count
                    ? (live[index], AppColors.tileCoral)
                    : (shape[index].height, shape[index].isCut ? AppColors.captureOchreText.opacity(0.7) : AppColors.interjectText.opacity(0.16))
            }
        case .preparing where model.bars.isEmpty:
            ProgressView().tint(AppColors.captureEvergreen)
        default:
            let bars = model.bars
            let duration = Double(max(1, model.comparison?.durationMs ?? 1))
            PauseBars(count: bars.count, isGone: { model.isClosedUp && bars[$0].isCut }) { index in
                let isHeard = model.playing != nil && (Double(index) + 0.5) / Double(bars.count) * duration <= Double(model.headMs)
                return bars[index].isCut
                    ? (bars[index].height, AppColors.captureOchreText.opacity(isHeard ? 1 : 0.75))
                    : (bars[index].height, AppColors.interjectText.opacity(isHeard ? 1 : 0.42))
            }
        }
    }

    private var caption: String? {
        switch model.stage {
        case .practice, .needsMicrophone, .needsSpeech: MarginPauseWords.practiceShape
        case .recording: MarginPauseComparison.clock(model.recordedMs)
        case .ready: MarginPauseWords.key
        default: nil
        }
    }

    private var pictureLabel: String {
        switch model.stage {
        case .practice, .needsMicrophone, .needsSpeech: MarginPauseWords.practiceShape
        case .recording: MarginPauseWords.recordingLabel
        case .ready: model.comparison.map(MarginPauseWords.picture) ?? ""
        case .preparing: MarginPauseWords.preparing
        case .nothing, .failed, .missing: MarginPauseWords.plainPicture
        }
    }

    private func tile(_ version: PauseComparisonModel.Version, _ name: String, _ durationMs: Int) -> some View {
        let isPlaying = model.playing == version
        return Button { model.toggle(version) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill").font(.footnote)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                    Text(MarginPauseComparison.clock(durationMs)).font(.footnote.monospacedDigit())
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isPlaying ? Color.white : AppColors.interjectText)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56, maxHeight: .infinity, alignment: .leading)
            .background(isPlaying ? AppColors.captureEvergreen : AppColors.interjectText.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(MarginPauseWords.versionLabel(name, durationMs: durationMs))
        .accessibilityHint(isPlaying ? "Pauses" : "Plays")
        .accessibilityIdentifier(version == .original ? "pauses.original" : "pauses.cleaned")
    }
}

/// "When you share Margins": shown once both versions were heard. Its room is there from the start, so the button under
/// it never moves when it arrives (#6478).
private struct PauseComparisonChoice: View {
    @ObservedObject var model: PauseComparisonModel

    var body: some View {
        if model.stage == .ready {
            let isOffered = model.hasHeardBoth || model.answeredHere
            VStack(alignment: .leading, spacing: 8) {
                Text(model.answeredHere ? MarginPauseWords.saved : MarginPauseWords.choiceLabel)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pauses.choice.label")
                option(MarginPauseWords.takeOut, takesOut: true)
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("pauses.takeOut")
                option(MarginPauseWords.keep, takesOut: false)
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityIdentifier("pauses.keep")
            }
            .opacity(isOffered ? 1 : 0)
            .allowsHitTesting(isOffered)
            .accessibilityHidden(!isOffered)
        }
    }

    private func option(_ title: String, takesOut: Bool) -> some View {
        Button { model.choose(takesOut) } label: {
            HStack(spacing: 8) {
                if model.answer == takesOut { Image(systemName: "checkmark").accessibilityHidden(true) }
                Text(title).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityAddTraits(model.answer == takesOut ? .isSelected : [])
    }
}

/// The one button at the bottom.
private struct PauseComparisonAction: View {
    @ObservedObject var model: PauseComparisonModel
    let done: () -> Void

    var body: some View {
        switch model.stage {
        case .practice:
            microphone(symbol: "mic.fill", label: MarginPauseWords.practiceRecord, action: model.startPractice)
        case .recording:
            microphone(symbol: "stop.fill", label: MarginPauseWords.practiceStop, action: model.finishPractice)
        case .preparing:
            Button {} label: {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(MarginPauseWords.preparing)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(true)
            .accessibilityIdentifier("pauses.preparing")
        case .ready:
            if model.answeredHere {
                PauseReadyButton(kind: .done, action: done)
            } else if model.playing != nil {
                PauseReadyButton(kind: .pause, action: model.silence)
            } else {
                PauseReadyButton(kind: model.hasHeardBoth ? .hearAgain : .hearBoth, action: model.hearBoth)
            }
        case .nothing:
            VStack(spacing: 8) {
                wide(MarginPauseWords.done, "pauses.done", action: done).buttonStyle(PrimaryButtonStyle())
                wide(MarginPauseWords.tryAnother, "pauses.tryAnother", action: model.practiceAgain).buttonStyle(SecondaryButtonStyle())
            }
        case .failed:
            wide(MarginPauseWords.tryAgain, "pauses.tryAgain", action: model.retry).buttonStyle(PrimaryButtonStyle())
        case .missing:
            wide(MarginPauseWords.done, "pauses.done", action: done).buttonStyle(PrimaryButtonStyle())
        case .needsSpeech:
            let asks = SpeechRecognitionAccess.state == .notDetermined
            wide(asks ? MarginPauseWords.allow : MarginPauseWords.openSettings, "pauses.allowSpeech") {
                SpeechRecognitionFix.perform { model.cameBack() }
            }
            .buttonStyle(PrimaryButtonStyle())
        case .needsMicrophone:
            wide(MarginPauseWords.openSettings, "pauses.openSettings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    private func wide(_ title: String, _ identifier: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                Text(title).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier(identifier)
    }

    private func microphone(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .semibold)) // fixed: it fills a fixed circle
                    .foregroundStyle(Color.white)
                    .frame(width: 88, height: 88)
                    .background(AppColors.tileCoral, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityIdentifier(symbol == "mic.fill" ? "pauses.record" : "pauses.stop")
            Text(MarginPauseWords.practiceNote)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The bottom button once there are two versions. Every label takes the room of the longest one, "Hear both again", so
/// the button never grows or shrinks when playback ends by itself, at any text size (#6478).
struct PauseReadyButton: View {
    enum Kind: CaseIterable { case hearBoth, pause, hearAgain, done }

    let kind: Kind
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            ZStack {
                words(MarginPauseWords.hearAgain, symbol: "play.fill").opacity(0).accessibilityHidden(true)
                words(title, symbol: symbol)
            }
            // The secondary style is 2 points narrower on each side, and a different width could wrap differently.
            .padding(.horizontal, kind == .hearAgain ? 2 : 0)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
        if kind == .hearAgain {
            button.buttonStyle(SecondaryButtonStyle())
        } else {
            button.buttonStyle(PrimaryButtonStyle())
        }
    }

    private func words(_ title: String, symbol: String?) -> some View {
        HStack(spacing: 8) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(title).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var title: String {
        switch kind {
        case .hearBoth: MarginPauseWords.hearBoth
        case .pause: MarginPauseWords.pause
        case .hearAgain: MarginPauseWords.hearAgain
        case .done: MarginPauseWords.done
        }
    }

    private var symbol: String? {
        switch kind {
        case .hearBoth: "play.fill"
        case .pause: "pause.fill"
        case .hearAgain, .done: nil
        }
    }

    private var identifier: String {
        switch kind {
        case .hearBoth, .hearAgain: "pauses.hearBoth"
        case .pause: "pauses.pause"
        case .done: "pauses.done"
        }
    }
}

/// A row of upright bars. A bar that is gone takes no width, so the rest close up.
struct PauseBars: View {
    let count: Int
    let isGone: (Int) -> Bool
    let bar: (Int) -> (height: Double, color: Color)

    init(count: Int, isGone: @escaping (Int) -> Bool, bar: @escaping (Int) -> (height: Double, color: Color)) {
        self.count = count
        self.isGone = isGone
        self.bar = bar
    }

    var body: some View {
        GeometryReader { proxy in
            let slot = proxy.size.width / CGFloat(max(1, count))
            HStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { index in
                    let drawn = bar(index)
                    let gone = isGone(index)
                    Capsule()
                        .fill(drawn.color)
                        .frame(width: gone ? 0 : max(1.5, slot * 0.58), height: max(4, proxy.size.height * drawn.height))
                        .frame(width: gone ? 0 : slot)
                        .opacity(gone ? 0 : 1)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}

/// The practice's shape to aim for, and the tip's small picture: talk, a pause, talk, a pause with an um in it, talk.
enum PausePracticeShape {
    static let bars: [MarginPauseComparison.Bar] = {
        let talk: [Double] = [0.45, 0.8, 0.6, 1, 0.7, 0.35, 0.9, 0.55, 0.75, 0.4, 0.65]
        func words(_ count: Int) -> [MarginPauseComparison.Bar] {
            (0..<count).map { .init(height: talk[$0 % talk.count], isCut: false) }
        }
        let quiet = [MarginPauseComparison.Bar](repeating: .init(height: 0.04, isCut: true), count: 9)
        let um = [0.04, 0.04, 0.04, 0.04, 0.26, 0.32, 0.3, 0.24, 0.04, 0.04, 0.04, 0.04].map { MarginPauseComparison.Bar(height: $0, isCut: true) }
        return words(11) + quiet + words(9) + um + words(12)
    }()
}

/// The tip's picture on Now: the same shape, small.
struct PauseTipPicture: View {
    var body: some View {
        let bars = stride(from: 0, to: PausePracticeShape.bars.count, by: 3).map { PausePracticeShape.bars[$0] }
        PauseBars(count: bars.count, isGone: { _ in false }) { index in
            (bars[index].height, bars[index].isCut ? AppColors.captureOchreText : AppColors.interjectText)
        }
        .padding(8)
        .frame(width: 84, height: 56)
        .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }
}
