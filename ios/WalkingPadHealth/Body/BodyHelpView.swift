import SwiftUI

/// "How it works": the web page's own words and drawing, from web/site/help.json.
struct BodyHelp: Decodable {
    struct Part: Decodable { let part, title: String; let steps: [String] }
    struct Tape: Decodable {
        struct After: Decodable { let app: String }
        let title: String, before: [String], parts: [Part], after: After
    }
    struct Topic: Decodable { let title: String; let steps: [String]; let note: String? }
    /// Fractions of the height, down from the top of the head and across from the body's middle.
    struct Figure: Decodable {
        struct Line: Decodable { let part: String; let y, from, to: Double }
        let rings: [[[Double]]], lines: [Line]
    }
    let intro: [String], tape: Tape, sections: [Topic], figure: Figure

    static let bundled: BodyHelp? = Bundle.main.url(forResource: "help", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(BodyHelp.self, from: $0) }
}

struct BodyHelpView: View {
    /// Only the tape, to look at while typing the figures in.
    var tapeOnly = false
    @State private var open: Set<String> = []
    @State private var tapeOpen = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let help = BodyHelp.bundled {
                        if tapeOnly {
                            tape(help)
                        } else {
                            ForEach(help.intro, id: \.self) { Text($0) }
                            Card {
                                DisclosureGroup(isExpanded: $tapeOpen) {
                                    VStack(alignment: .leading, spacing: 16) {
                                        tape(help)
                                        Text(help.tape.after.app)
                                    }
                                    .padding(.top, 10)
                                } label: { heading(help.tape.title) }
                            }
                            ForEach(help.sections, id: \.title) { s in
                                Card {
                                    DisclosureGroup(isExpanded: isOpen(s.title)) {
                                        VStack(alignment: .leading, spacing: 10) {
                                            bullets(s.steps)
                                            if let note = s.note { Text(note) }
                                        }
                                        .padding(.top, 10)
                                    } label: { heading(s.title) }
                                }
                            }
                        }
                    } else {
                        Text("Part of the app is missing. Install it again.")
                    }
                }
                .font(.callout)
                .tint(.secondary)
                .padding(16)
            }
            .navigationTitle(tapeOnly ? "How to Measure" : "How It Works")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func isOpen(_ title: String) -> Binding<Bool> {
        Binding(get: { open.contains(title) }, set: { if $0 { open.insert(title) } else { open.remove(title) } })
    }

    private func heading(_ s: String) -> some View {
        Text(s).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
    }

    private func bullets(_ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(steps, id: \.self) { s in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(s).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func tape(_ help: BodyHelp) -> some View {
        bullets(help.tape.before)
        BodyTapePlaces(figure: help.figure, order: help.tape.parts.map(\.part))
        ForEach(Array(help.tape.parts.enumerated()), id: \.element.part) { i, p in
            VStack(alignment: .leading, spacing: 6) {
                Text("\(i + 1). \(p.title)").font(.callout.bold()).accessibilityAddTraits(.isHeader)
                bullets(p.steps)
            }
        }
    }
}

/// Where the tape goes, numbered as in the list below it.
private struct BodyTapePlaces: View {
    let figure: BodyHelp.Figure
    let order: [String]
    /// What's drawn, in hundredths of the height: the body, with the numbers either side.
    private static let box = CGRect(x: -34, y: -1, width: 68, height: 102)

    var body: some View {
        Canvas { context, size in
            let scale = size.width / Self.box.width
            func at(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: (x - Self.box.minX) * scale, y: (y - Self.box.minY) * scale)
            }
            func line(_ a: Double, _ b: Double, _ y: Double) -> Path {
                Path { $0.move(to: at(a, y)); $0.addLine(to: at(b, y)) }
            }
            var outline = Path()
            for ring in figure.rings {
                outline.addLines(ring.map { at($0[0] * 100, $0[1] * 100) })
                outline.closeSubpath()
            }
            context.fill(outline, with: .color(.white.opacity(0.22)))
            for l in figure.lines {
                let y = l.y * 100, left = l.from < 0
                context.stroke(line((left ? l.from : l.to) * 100, left ? -28 : 28, y), with: .color(.white.opacity(0.35)), lineWidth: 1)
                context.stroke(line(l.from * 100, l.to * 100, y), with: .color(.green), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                let number = (order.firstIndex(of: l.part) ?? 0) + 1
                context.draw(Text("\(number)").font(.system(size: 4.2 * scale, weight: .semibold)).foregroundStyle(.white), at: at(left ? -31 : 31, y))
            }
        }
        .aspectRatio(Self.box.width / Self.box.height, contentMode: .fit)
        .frame(maxWidth: 320)
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("Where the tape goes for each part")
    }
}
