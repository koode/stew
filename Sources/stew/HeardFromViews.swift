import StewCore
import SwiftUI

/// The sources of "Where did you hear about stew?" as chips. A source is one click;
/// Other opens a line for the text, sent with Return or Send.
struct HeardFromChips: View {
    @Binding var question: HeardFromQuestion
    /// Smaller chips, where the page has little room.
    var compact = false
    let send: () -> Void

    var body: some View {
        // Compact, the text for Other takes the chips' place, so the page keeps its height.
        if compact, question.showsDetail {
            HStack(spacing: 8) {
                Button { question.source = nil } label: {
                    Label("All sources", systemImage: "chevron.left").labelStyle(.iconOnly)
                }
                .buttonStyle(ChoiceChipStyle(compact: true))
                .focusEffectDisabled()
                .help("Back to the list")
                detailField
            }
        } else {
            chips
        }
    }

    private var chips: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowLayout(spacing: compact ? 5 : 6, rowSpacing: compact ? 5 : 6) {
                ForEach(HeardFromSource.allCases, id: \.self) { source in
                    Button(source.label) {
                        if source == .other {
                            question.source = question.source == .other ? nil : .other
                        } else {
                            question.source = source
                            send()
                        }
                    }
                    .buttonStyle(ChoiceChipStyle(selected: question.source == source, compact: compact))
                    .focusEffectDisabled()
                }
            }
            if question.showsDetail {
                HStack(spacing: 8) { detailField }
            }
        }
    }

    @ViewBuilder private var detailField: some View {
        TextField("Where", text: $question.detail, prompt: Text("Other: a newsletter, a podcast, a blog"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .onChange(of: question.detail) {
                let limited = HeardFromQuestion.limited(question.detail)
                if limited != question.detail { question.detail = limited }
            }
            .onSubmit(send)
        FormButton("Send", role: .primary, action: send)
    }
}

/// Why stew asks, under the question.
enum HeardFromWording {
    static let why = "Optional, and asked only once. stewcli.com has no analytics, so this is how we learn what brought you here."
    /// The setup window's shorter line: the step has little room left.
    static let whyShort = "Optional. stewcli.com has no analytics, so this is how we learn what brought you here."
    /// Where a reply given before any sign-in goes.
    static let whereItGoes = "Sent with your stew account when you sign in. Until then it stays on this Mac."
    static let thanks = "Thanks, that helps."
}
