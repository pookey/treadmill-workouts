import PadKit
import SwiftUI
import UIKit

/// Two check-ins laid over each other, with what changed between them.
struct BodyCompareView: View {
    @ObservedObject var store: BodyStore
    @State private var before: UUID?
    @State private var after: UUID?
    @Environment(\.dismiss) private var dismiss

    private var choices: [BodyCheckIn] { store.checkIns.filter { $0.result?.isComparable ?? false } }
    private func checkIn(_ id: UUID?) -> BodyCheckIn? { choices.first { $0.id == id } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Card {
                        picker("Before", $before)
                        picker("After", $after)
                    }
                    if let a = checkIn(before), let b = checkIn(after) {
                        if let scene = Body3DScene(a, b, trend: store.trend) {
                            NavigationLink { Body3DPage(scene: scene) } label: {
                                Label("See It in 3D", systemImage: "rotate.3d").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent).tint(.green).controlSize(.large)
                        }
                        outlines(a, b)
                        changes(a, b)
                        photos(a, b)
                    }
                }
                .padding(16)
            }
            .navigationTitle("Compare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear {
            if before == nil { before = choices.last?.id }
            if after == nil { after = choices.first?.id }
        }
    }

    private func picker(_ title: String, _ value: Binding<UUID?>) -> some View {
        LabeledContent(title) {
            Picker(title, selection: value) {
                ForEach(choices) { Text($0.date.formatted(date: .abbreviated, time: .shortened)).tag(UUID?.some($0.id)) }
            }
            .labelsHidden()
        }
    }

    private func outlines(_ a: BodyCheckIn, _ b: BodyCheckIn) -> some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                BodyOverlay(title: "Front", before: a.result?.front, after: b.result?.front)
                BodyOverlay(title: "Side", before: a.result?.side, after: b.result?.side)
            }
            HStack(spacing: 16) {
                Label("Before", systemImage: "square.fill").foregroundStyle(BodyOverlay.beforeColour)
                Label("After", systemImage: "square").foregroundStyle(BodyOverlay.afterColour)
            }
            .font(.caption)
            Text("Both are drawn at the same height. Arms and feet held a little differently show up here too, so go by the sizes below.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func changes(_ a: BodyCheckIn, _ b: BodyCheckIn) -> some View {
        Card {
            Text("What changed").font(.headline)
            ForEach(BodyPart.listed { store.trend.change(.photo($0), from: a.id, to: b.id) != nil }) { part in
                if let c = store.trend.change(.photo(part), from: a.id, to: b.id) { row(part.name, c) }
            }
            if let c = store.trend.change(.bodyFat, from: a.id, to: b.id) { row("Body fat", c, unit: "points") }
            ForEach(BodyPart.allCases) { part in
                if let c = store.trend.change(.tape(part), from: a.id, to: b.id) { row("\(part.name), tape", c) }
            }
            Text("Shape can't tell muscle from fat.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ name: String, _ c: BodyTrend.Change, unit: String = "cm") -> some View {
        LabeledContent(name) {
            Text(c.isClear ? String(format: "%+.1f \(unit)", c.delta) : "No clear change")
                .monospacedDigit().foregroundStyle(c.isClear ? .primary : .secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func photos(_ a: BodyCheckIn, _ b: BodyCheckIn) -> some View {
        Card {
            Text("Photos").font(.headline)
            ForEach(BodyView.allCases, id: \.self) { view in
                HStack(alignment: .top, spacing: 12) {
                    BodyPhoto(store: store, id: a.id, view: view, name: "Before, \(view.rawValue)")
                    BodyPhoto(store: store, id: b.id, view: view, name: "After, \(view.rawValue)")
                }
            }
        }
    }
}

/// One view of the body from two check-ins: the earlier one filled, the later one as a line.
struct BodyOverlay: View {
    let title: String
    let before: BodyOutline?
    let after: BodyOutline?
    nonisolated static let beforeColour = Color.white.opacity(0.35)
    nonisolated static let afterColour = Color.cyan

    var body: some View {
        VStack(spacing: 6) {
            Canvas { context, size in
                if let before { context.fill(Self.path(before, size), with: .color(Self.beforeColour), style: FillStyle(eoFill: true)) }
                if let after { context.stroke(Self.path(after, size), with: .color(Self.afterColour), lineWidth: 2) }
            }
            .aspectRatio(0.55, contentMode: .fit)
            .accessibilityElement()
            .accessibilityLabel("\(title) outlines")
            .accessibilityValue(before == nil && after == nil ? "None" : "Sizes are listed below")
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    nonisolated private static func path(_ o: BodyOutline, _ size: CGSize) -> Path {
        let scale = size.height * 0.96
        return Path { p in
            for ring in o.rings where ring.count > 2 {
                p.addLines(ring.map { CGPoint(x: size.width / 2 + $0.x * scale, y: size.height * 0.98 - $0.y * scale) })
                p.closeSubpath()
            }
        }
    }
}

/// A kept photo, read only when it's on screen.
struct BodyPhoto: View {
    @ObservedObject var store: BodyStore
    let id: UUID
    let view: BodyView
    let name: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)).aspectRatio(0.75, contentMode: .fit)
                    .overlay { Text("No photo").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity)
        .privacySensitive()
        .accessibilityElement()
        .accessibilityLabel(image == nil ? "\(name): no photo" : "\(name) photo")
        .task(id: id) {
            image = nil
            if let d = await store.photo(id, view), !Task.isCancelled { image = UIImage(data: d) }
        }
    }
}

/// One check-in: its sizes, photos and tape, and deleting it.
struct BodyDetailView: View {
    @ObservedObject var store: BodyStore
    let id: UUID
    let age: Int?
    @State private var taping = false
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if let c = store.checkIns.first(where: { $0.id == id }) {
                    VStack(alignment: .leading, spacing: 16) {
                        sizes(c.result?.isComparable ?? true ? store.trend.checkIn(id) ?? c : c)
                        if let scene = Body3DScene(c, trend: store.trend) {
                            NavigationLink { Body3DPage(scene: scene) } label: {
                                Label("See It in 3D", systemImage: "rotate.3d").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered).controlSize(.large)
                        }
                        if c.result != nil {
                            Card {
                                Text("Photos").font(.headline)
                                HStack(alignment: .top, spacing: 12) {
                                    BodyPhoto(store: store, id: id, view: .front, name: "Front")
                                    BodyPhoto(store: store, id: id, view: .side, name: "Side")
                                }
                            }
                        }
                        Button { taping = true } label: {
                            Label(c.tape.isEmpty ? "Add Tape Measurements" : "Edit Tape Measurements", systemImage: "ruler").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered).controlSize(.large)
                        Button(role: .destructive) { deleting = true } label: {
                            Label("Delete Check-In", systemImage: "trash").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered).controlSize(.large)
                    }
                    .padding(16)
                    .navigationTitle(c.date.formatted(date: .abbreviated, time: .shortened))
                    .sheet(isPresented: $taping) { BodyTapeView(store: store, checkIn: c, age: age) }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .confirmationDialog("Delete this check-in?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete Check-In", role: .destructive) { store.delete(id); dismiss() }
        } message: {
            Text("Its photos and measurements go, and its figures in Apple Health. This can't be undone.")
        }
    }

    private func sizes(_ c: BodyCheckIn) -> some View {
        Card {
            if let r = c.result, !r.isComparable {
                Text("Measured by an earlier version of the app, which could misread photos. It's left out of your trends, and you can delete it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(BodyPart.listed { c.result?.sizes[$0] != nil }) { part in
                if let s = c.result?.sizes[part] {
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent(part.name, value: cmText(s.cm)).font(.body.bold())
                        BodyChangeText(change: store.trend.change(.photo(part), at: id, since: .previous), since: "since the one before", brief: true)
                    }
                }
            }
            if let f = BodyTrend.bodyFat(c) { LabeledContent("Body fat, rough range", value: bodyFatText(f)).font(.body.bold()) }
            ForEach(BodyPart.allCases) { part in
                if let cm = c.tape[part] { LabeledContent("\(part.name), by tape", value: cmText(cm)) }
            }
            if let kg = c.profile.weightKg { LabeledContent("Weight", value: String(format: "%.1f kg", kg)) }
            Text("Shape can't tell muscle from fat, and this isn't medical advice.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
