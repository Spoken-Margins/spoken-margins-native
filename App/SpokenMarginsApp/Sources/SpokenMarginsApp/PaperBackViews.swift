import SwiftUI
import SessionKit

/// The words of "Send the paper back" (#5603) that only the app draws.
enum PaperBackWords {
    static let fix = "Fix"

    /// "3 comments · go into the PDF", under the picture.
    static func countLine(_ count: Int, document: PDFCommentExportState.Document) -> String {
        let comments = count == 1 ? "1 comment" : "\(count) comments"
        return "\(comments) · go into the \(document == .word ? "Word document" : "PDF")"
    }
}

/// The paper-back sheet's picture (#5603, mockup `04-send-sheet`): a white page with the comment's sentence highlighted,
/// and the comment beside it as a Margin mark, rising in once. It shows the result instead of describing it.
struct PaperBackLandingPicture: View {
    let sentence: String
    let comment: String
    @State private var shown = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            AppColors.softGreen
            page
                .frame(width: 190)
                .padding(.leading, 16)
                .padding(.top, 14)
            mark
                .frame(width: 140, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 12)
                .padding(.top, 22)
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 8)
        }
        .frame(height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your comment, landing on: \(sentence)")
        .onAppear { withMotion(.easeOut(duration: 0.45).delay(0.3)) { shown = true } }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 5) {
            line(0.9)
            line(0.7)
            Text(sentence.isEmpty ? "…" : sentence)
                .font(.system(size: 11.5, design: .serif))
                .foregroundStyle(Color.black)
                .lineLimit(4)
                .padding(.horizontal, 2)
                .background(AppColors.ochre.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
            line(0.85)
            line(0.6)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.white)
        .overlay(Rectangle().stroke(AppColors.border, lineWidth: 0.5))
    }

    private func line(_ fraction: CGFloat) -> some View {
        GeometryReader { proxy in
            Capsule().fill(AppColors.secondaryText.opacity(0.4)).frame(width: proxy.size.width * fraction, height: 3.5)
        }
        .frame(height: 3.5)
    }

    private var mark: some View {
        HStack(alignment: .top, spacing: 7) {
            Capsule().fill(AppColors.ochre).frame(width: 3)
            Text(comment)
                .font(.caption)
                .foregroundStyle(AppColors.interjectText)
                .lineLimit(5)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .fixedSize(horizontal: false, vertical: true)
        .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: AppColors.listeningBackground.opacity(0.09), radius: 6, y: 3)
    }
}

/// The Margin a "Fix" tap opens (#5603).
struct PaperBackFix: Identifiable {
    var id: String { margin.id }
    let margin: Interjection
    /// The words the editor opens with; a save writes nothing if the Margin no longer shows them.
    let words: String
    let sentence: String?
}

/// "Fix the words" (#5603, mockup `05-fix-words`): the sentence, an editor holding the Margin's words, and Save. The saved
/// words become what the Margin shows everywhere; the recording and the heard words are kept.
struct PaperBackFixWordsSheet: View {
    let fix: PaperBackFix
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var failed = false
    @FocusState private var focused: Bool

    init(fix: PaperBackFix) {
        self.fix = fix
        _text = State(initialValue: fix.words)
    }

    private var fixed: String? { PaperBack.fixedWords(text, replacing: fix.words) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let sentence = fix.sentence {
                        Text("“\(sentence)”")
                            .font(.subheadline.italic())
                            .fontDesign(.serif)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    TextEditor(text: $text)
                        .focused($focused)
                        .frame(minHeight: 110)
                        .padding(8)
                        .scrollContentBackground(.hidden)
                        .background(AppColors.inputBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppColors.evergreen, lineWidth: 1.5))
                        .accessibilityLabel("Your words")
                        .accessibilityIdentifier("paperBack.fix.editor")
                    Text(failed ? "Those words changed while you were editing. Close and try again." : "Your recording is kept.")
                        .font(.footnote)
                        .foregroundStyle(failed ? AppColors.dangerText : AppColors.secondaryText)
                }
                .padding(20)
            }
            .background(AppColors.panel)
            .navigationTitle("Fix the words")
            .navigationBarTitleDisplayMode(.inline)
            .miniPlayerKeepOut()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let fixed else { return }
                        if model.fixMarginWords(fix.margin, text: fixed, basedOn: fix.words) { dismiss() } else { failed = true }
                    }
                    .fontWeight(.semibold)
                    .disabled(fixed == nil)
                    .accessibilityIdentifier("paperBack.fix.save")
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("paperBack.fix.sheet")
    }
}
