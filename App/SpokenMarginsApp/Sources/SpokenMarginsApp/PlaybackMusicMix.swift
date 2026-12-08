import SwiftUI
import SessionKit

/// #4677: Play over music on Now Playing. One line under the show name: the "Play over your music?" hint, once ever,
/// at a collision; or, while Spoken Margins is playing over another app's music, the "Over music" chip that opens
/// Your music. The rules are `MusicMixHintPolicy` and `MusicMixDecision` in SessionKit. A modifier on the header, so
/// with neither line showing the page's layout is exactly as before, and the checks still run when the pane appears.
struct PlaybackMusicLine: ViewModifier {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.firstRunGuide) private var firstRunGuide
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(MusicMixPreferences.hintSeenKey) private var hintSeen = false
    @State private var showsHint = false
    @State private var isShowMePresented = false
    @State private var isYourMusicPresented = false

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            content
            if model.mixesWithOtherAudio, !model.snapshot.isRecording, model.snapshot.itemId == model.selectedItem.id {
                PlaybackMusicChip(
                    lowered: model.lowersBackgroundAudio,
                    isPlaying: model.snapshot.status.isPlaybackActive,
                    unavailable: model.playingImportedCommentary != nil,
                    open: { isYourMusicPresented = true }
                )
            } else if showsHint {
                PlaybackMusicHint(
                    showMe: {
                        model.recordMusicHint("show_me")
                        hide()
                        isShowMePresented = true
                    },
                    dismiss: {
                        model.recordMusicHint("dismissed")
                        hide()
                    }
                )
                .motionTransition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onAppear(perform: checkHint)
        .onChange(of: scenePhase) { _, phase in if phase == .active { checkHint() } }
        .onChange(of: model.snapshot.status) { _, status in
            if status.isPlaybackActive { hide() } else { checkHint() }
        }
        .onChange(of: model.selectedItem.id) { _, _ in hide() }
        // iOS can report the other app's music a moment after it paused the item, so look once more shortly after.
        .task(id: model.snapshot.status) {
            guard !model.snapshot.status.isPlaybackActive, model.showsMixWithOtherAudioOption || !hintSeen else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { checkHint() }
        }
        .trackedSheet(isPresented: $isShowMePresented) {
            PlaybackMusicShowMeSheet(isPresented: $isShowMePresented).environmentObject(model)
        }
        .trackedSheet(isPresented: $isYourMusicPresented) {
            PlaybackMusicSettingsSheet(isPresented: $isYourMusicPresented).environmentObject(model)
        }
    }

    private func hide() {
        guard showsHint else { return }
        withMotion(.easeOut(duration: 0.2)) { showsHint = false }
    }

    /// Checked when the Now pane appears, when the app comes to the front with it up, and when playback pauses.
    /// With Play over music on, the line is the per-item control that starts mixing, so it shows at every collision;
    /// off, it shows once ever (#6018).
    private func checkHint() {
        // Already mixing: the chip is the line, and the offer would only log a "shown" nobody saw.
        guard !showsHint, !model.mixesWithOtherAudio, model.showsMixWithOtherAudioOption || !hintSeen else { return }
        let guide = firstRunGuide?.guide
            ?? FirstRunGuide(stored: UserDefaults.standard.string(forKey: FirstRunGuideModel.guideStepKey))
        let shows = MusicMixHintPolicy.shows(.init(
            nowPaneOnScreen: true, // this line lives on the Now pane
            itemIsPlaying: model.snapshot.status.isPlaybackActive,
            musicIsPlaying: model.isMusicPlaying,
            keepsMusicPlaying: model.showsMixWithOtherAudioOption,
            hintSeen: hintSeen,
            isRecording: model.snapshot.isRecording,
            firstRunGatePasses: MusicMixHintPolicy.firstRunGatePasses(
                guide: guide, hasEarlierLaunch: (LaunchRecorder.shared?.history.launches.count ?? 0) > 1)
        ))
        guard shows else { return }
        hintSeen = true // written when the line first draws: with the switch off it never shows again
        model.recordMusicHint("shown")
        withMotion(.easeOut(duration: 0.45)) { showsHint = true }
    }
}

extension View {
    /// Adds the Play over music line under Now Playing's header (#4677).
    func playbackMusicLine() -> some View { modifier(PlaybackMusicLine()) }
}

/// The dark value of the `softGreen` token, which the hint and the chip fill with on the always-dark player.
private let musicLineFill: Color = {
    let dark = AppSemanticColorRGB.softGreen.dark
    return Color(red: dark.red, green: dark.green, blue: dark.blue)
}()

/// Three equalizer bars: the glyph the hint and the chip share. They move only while `moving` and never under Reduce
/// Motion.
private struct MusicBarsGlyph: View {
    var moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(AppColors.listeningAccent)
                    .frame(width: 3, height: height(index))
            }
        }
        .frame(height: 14, alignment: .bottom)
        .accessibilityHidden(true)
        .onAppear { if moving && !reduceMotion { phase = true } }
        .onChange(of: moving) { _, now in phase = now && !reduceMotion }
        .motionAnimation(moving ? .easeInOut(duration: 0.5).repeatForever(autoreverses: true) : .default, value: phase)
    }

    private func height(_ index: Int) -> CGFloat {
        let still: [CGFloat] = [8, 13, 10]
        let moved: [CGFloat] = [13, 6, 12]
        return phase ? moved[index] : still[index]
    }
}

/// After 1: "Play over your music?" with Show me and a dismiss button.
struct PlaybackMusicHint: View {
    let showMe: () -> Void
    let dismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 10) {
            MusicBarsGlyph(moving: false)
            Text("Play over your music?")
                .font(.subheadline)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: showMe) {
                Text("Show me")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.listeningAccent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("playback.musicHint.showMe")
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.watchSecondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("playback.musicHint.dismiss")
        }
        .padding(.leading, 16)
        .frame(minHeight: 48)
        .background(musicLineFill, in: RoundedRectangle(cornerRadius: dynamicTypeSize.isAccessibilitySize ? 14 : 24, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.musicHint")
    }
}

/// After 3: the "Over music" chip, only while Spoken Margins is playing over another app's music.
struct PlaybackMusicChip: View {
    let lowered: Bool
    let isPlaying: Bool
    let unavailable: Bool
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var label: String { lowered ? "Over music, lowered" : "Over music" }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                MusicBarsGlyph(moving: isPlaying)
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.listeningAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(musicLineFill, in: RoundedRectangle(cornerRadius: dynamicTypeSize.isAccessibilitySize ? 14 : 17, style: .continuous))
            .padding(.vertical, 5) // a 44 pt hit area around the 34 pt capsule
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unavailable)
        .accessibilityLabel(label)
        .accessibilityHint("Changes how your music plays with this")
        .accessibilityValue(unavailable ? "Unavailable while a friend's Margin plays" : "")
        .accessibilityIdentifier("playback.musicChip")
    }
}

/// The two picture tiles, *Music full* and *Music lowered*, shared by Show me and Your music.
struct PlaybackMusicLevelTiles: View {
    let lowered: Bool
    let choose: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            tile(title: "Music full", lowers: false)
            tile(title: "Music lowered", lowers: true)
        }
    }

    private func tile(title: String, lowers: Bool) -> some View {
        let selected = lowered == lowers
        return Button { choose(lowers) } label: {
            VStack(alignment: .leading, spacing: 10) {
                MusicLevelPicture(musicScale: lowers ? 0.38 : 1)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppColors.listeningBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? AppColors.listeningAccent : AppColors.watchSecondary.opacity(0.35), lineWidth: selected ? 2 : 1)
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(AppColors.listeningAccent, AppColors.listeningBackground)
                        .offset(x: 6, y: -6)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier(lowers ? "playback.musicTile.lowered" : "playback.musicTile.full")
    }
}

/// A row of music bars over a row of voice bars. The voice bars breathe, and hold still under Reduce Motion.
private struct MusicLevelPicture: View {
    let musicScale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false
    private let musicHeights: [CGFloat] = [10, 16, 12, 18, 9, 14, 17, 11, 15, 8, 13, 16]
    private let voiceHeights: [CGFloat] = [6, 12, 16, 9, 14, 7, 15, 11, 8, 13, 10, 6]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            bars(musicHeights.map { $0 * musicScale }, color: AppColors.watchSecondary)
            bars(voiceHeights, color: AppColors.listeningAccent)
                .scaleEffect(x: 1, y: breathing ? 1 : 0.55, anchor: .bottom)
        }
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withMotion(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { breathing = true }
        }
    }

    private func bars(_ heights: [CGFloat], color: Color) -> some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, height in
                Capsule().fill(color).frame(width: 4, height: max(3, height))
            }
        }
        .frame(height: 18, alignment: .bottom)
    }
}

/// The footnote that Show me and Settings share.
struct PlaybackMusicControlsNote: View {
    var body: some View {
        Label {
            Text("Headphone buttons and the Lock Screen player then control the music.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "headphones")
        }
        .font(.footnote)
        .foregroundStyle(AppColors.watchSecondary)
    }
}

/// After 2: the Show me sheet. One tap on Play over music saves the choice, closes the sheet and plays the item over
/// the music.
struct PlaybackMusicShowMeSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Binding var isPresented: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var lowered = MusicMixPreferences.lowersMusic(.standard)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Your music, under your listening")
                    .font(.system(.title3, design: .serif).weight(.bold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                PlaybackMusicLevelTiles(lowered: lowered) { lowered = $0 }
                PlaybackMusicControlsNote()
                Button {
                    isPresented = false
                    model.playOverMusic(lowers: lowered)
                } label: {
                    Text("Play over music")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(AppColors.listeningBackground)
                        .background(AppColors.listeningAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("playback.musicShowMe.play")
                Button {
                    model.recordMusicHint("not_now")
                    isPresented = false
                } label: {
                    Text("Not now")
                        .font(.body)
                        .foregroundStyle(AppColors.listeningAccent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("playback.musicShowMe.notNow")
            }
            .padding(20)
        }
        .background(AppColors.listeningBackground)
        .preferredColorScheme(.dark)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }
}

/// After 4: Your music, from the chip. The tiles apply at once; the voice level moved here from Listening options;
/// Stop the music plays this item alone and leaves the Settings switch on.
struct PlaybackMusicSettingsSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Binding var isPresented: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(MusicMixPreferences.lowersMusicKey) private var lowered = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Your music")
                        .font(.system(.title3, design: .serif).weight(.bold))
                        .foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { isPresented = false } label: {
                        Text("Done")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(AppColors.listeningAccent)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("playback.musicSettings.done")
                }
                PlaybackMusicLevelTiles(lowered: model.mixesWithOtherAudio ? model.lowersBackgroundAudio : lowered) {
                    model.chooseMusicLowered($0)
                }
                voiceLevel
                Divider().overlay(AppColors.watchSecondary.opacity(0.4))
                Button {
                    model.stopTheMusic()
                    isPresented = false
                } label: {
                    Text("Stop the music")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Plays this alone. Play over music stays on in Settings.")
                .accessibilityIdentifier("playback.musicSettings.stop")
            }
            .padding(20)
        }
        .background(AppColors.listeningBackground)
        .preferredColorScheme(.dark)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(330), .large])
    }

    /// Today's Spoken Margins level slider, moved here unchanged but for its name and the end labels.
    private var voiceLevel: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Voice level")
                Spacer()
                Text(model.mixedPlaybackVolume, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .accessibilityHidden(true)
            Slider(
                value: $model.mixedPlaybackVolume,
                in: 0...Gate1AppModel.mixedPlaybackVolumeMaximum,
                step: 0.05,
                onEditingChanged: { isEditing in
                    if !isEditing { model.mixedPlaybackVolumeChanged() }
                }
            )
            .tint(AppColors.ochre)
            .accessibilityLabel("Voice level")
            .accessibilityValue(Text(model.mixedPlaybackVolume, format: .percent.precision(.fractionLength(0))))
            .accessibilityIdentifier("playback.mixedAudioVolume.slider")
        }
    }
}
