import AVKit
import PadKit
import SwiftUI

/// The video test: does a filmed turn vary less than the photos? Each round is a photo check-in and then a turn.
/// Nothing here changes the check-ins' sizes.
struct BodyTurnTestView: View {
    @ObservedObject var store: BodyStore
    let profile: BodyProfile
    @StateObject private var turns: BodyTurnStore
    @State private var arms = BodyTurn.Arms.allCases
    @State private var cover: Cover?
    /// The photos are done and the turn is next, once the photos' page has gone.
    @State private var next: Cover?
    @State private var watching: BodyTurnRound?
    @State private var clearing = false
    /// How far it is with measuring the old turns again.
    @State private var again: Double?
    @State private var work: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    private enum Cover: Identifiable {
        case photos, turn(UUID?)
        var id: String { if case let .turn(c) = self { "turn\(c?.uuidString ?? "")" } else { "photos" } }
    }

    init(store: BodyStore, profile: BodyProfile) {
        self.store = store
        self.profile = profile
        #if targetEnvironment(simulator)
        _turns = StateObject(wrappedValue: BodyTurnStore(demo: store.isDemo ? BodyDemo.rounds(store.checkIns, profile: profile) : nil))
        #else
        _turns = StateObject(wrappedValue: BodyTurnStore())
        #endif
    }

    private var test: BodyTurnTest { BodyTurnTest(rounds: turns.rounds, checkIns: store.checkIns) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    about
                    start
                    if !old.isEmpty { outdated }
                    if !turns.rounds.isEmpty { results(test); list }
                }
                .padding(16)
            }
            .navigationTitle("Video Test")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { turns.load() }
        .onDisappear { work?.cancel() }
        .fullScreenCover(item: $cover, onDismiss: { cover = next; next = nil }) { c in
            switch c {
            case .photos:
                BodyCaptureView(profile: profile, previous: store.checkIns.first { $0.result?.isComparable ?? false }?.result, atTapeLevel: { $0 }, onDone: { result, photos in
                    let c = BodyCheckIn(profile: profile, result: result)
                    if store.add(c, photos: photos) { next = .turn(c.id) }
                    cover = nil
                }, onCancel: { cover = nil })
            case let .turn(checkIn):
                BodyTurnCaptureView(arms: arms, profile: profile, checkIn: checkIn, store: turns) { cover = nil }
            }
        }
        .sheet(item: $watching) { r in BodyTurnFilmView(round: r, turns: turns) }
        .alert("Video Test", isPresented: Binding(get: { turns.problem != nil && cover == nil }, set: { if !$0 { turns.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(turns.problem ?? "") }
        .confirmationDialog("Delete all test videos?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Delete Videos", role: .destructive) { turns.deleteAll() }
        } message: { Text("The turns and their sizes go too. The photo check-ins stay. This can't be undone.") }
    }

    private var about: some View {
        Card {
            Label("Does video read better than photos?", systemImage: "arrow.triangle.2.circlepath.camera").font(.headline)
            Text("Each round is a normal photo check-in and then two slow turns in front of the phone: one with your arms away from your sides, one with your hands behind your head. Do \(BodyTurnTest.roundsAdvised) rounds on one day, in the same clothes. Whichever varies less from round to round reads better.")
            Text("The photos count as ordinary check-ins. The videos have no sound and stay on this iPhone, out of your backups.")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { arms = BodyTurn.Arms.allCases; cover = .photos } label: { Label("Start a Round", systemImage: "camera.fill") }
                .buttonStyle(PillButtonStyle(colour: PillButtonStyle.green))
            Menu {
                Button("Arms away from your sides") { arms = [.out]; cover = .turn(nil) }
                Button("Hands behind your head") { arms = [.behindHead]; cover = .turn(nil) }
            } label: { Label("Just Film a Turn", systemImage: "video").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered).controlSize(.large)
            Text("Stand far enough back to turn, and stay on the same spot. It doesn't matter if the top of your head leaves the picture while you turn.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var old: [BodyTurnRound] { turns.rounds.filter { $0.isOutdated && FileManager.default.fileExists(atPath: turns.video($0.id).path) } }

    private var outdated: some View {
        Card {
            Text("Measure the Videos Again").font(.headline)
            Text("\(old.count == 1 ? "One turn was" : "\(old.count) turns were") measured the old way, or not finished. Measure again from the video\(old.count == 1 ? "" : "s") before comparing.")
                .font(.callout).foregroundStyle(.secondary)
            if let again { ProgressView(value: again) } else {
                Button("Measure Again", action: measureOld).buttonStyle(.bordered).controlSize(.large)
            }
        }
    }

    private func measureOld() {
        let all = old
        again = 0
        work = Task {
            for (i, r) in all.enumerated() {
                let new = await BodyTurnFilm.remeasured(r, turns.video(r.id)) { share in
                    Task { @MainActor in if again != nil { again = (Double(i) + share) / Double(all.count) } }
                }
                guard let new else { break }
                turns.save(new)
            }
            again = nil
        }
    }

    private func results(_ t: BodyTurnTest) -> some View {
        Card {
            Text("Photos against video").font(.headline)
            if let p = t.photoScatter, t.videoScatter != nil || t.handsUpScatter != nil {
                Text("Typical scatter of chest, waist and hips").font(.callout)
                Text(["Photos \(plusMinus(p))", t.videoScatter.map { "arms out \(plusMinus($0))" }, t.handsUpScatter.map { "hands up \(plusMinus($0))" }].compactMap { $0 }.joined(separator: ", "))
                    .font(.callout.bold())
            } else {
                Text("The scatter shows after three rounds on one day.").font(.callout).foregroundStyle(.secondary)
            }
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("cm").gridColumnAlignment(.leading)
                    Text("Photos"); Text("Arms out"); Text("Hands up"); Text("Tape")
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(t.rows) { r in
                    Divider()
                    GridRow {
                        Text(r.part.name).font(.subheadline)
                        figure(r.photos)
                        figure(r.video)
                        figure(r.handsUp)
                        Text(r.tape.map { String(format: "%.1f", $0) } ?? "–").monospacedDigit()
                    }
                }
            }
            Text("As measured, before the tape sets the level. Few rounds give only a rough idea of the scatter. With your arms out, the chest, arms and legs use the photos' sums over many more moments.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func plusMinus(_ v: Double) -> String { String(format: "±%.1f cm", v) }

    private func figure(_ f: BodyTurnTest.Figure?) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(f.map { String(format: "%.1f", $0.mean) } ?? "–")
            if let s = f?.scatter { Text(String(format: "±%.1f", s)).font(.caption).foregroundStyle(.secondary) }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Turns").font(.headline)
            ForEach(turns.rounds) { r in
                Button { watching = r } label: {
                    HStack(spacing: 12) {
                        Image(systemName: r.result == nil ? "questionmark.video" : "video").foregroundStyle(.secondary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())).font(.headline)
                            Text(r.problem ?? (r.arms == .behindHead ? "Hands behind your head" : r.checkIn == nil ? "Turn only" : "Photos and turn"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button("Delete All Test Videos…", role: .destructive) { clearing = true }.padding(.top, 8)
        }
    }
}

/// One turn: its video, measuring it again, and deleting it.
private struct BodyTurnFilmView: View {
    let round: BodyTurnRound
    @ObservedObject var turns: BodyTurnStore
    @State private var player: AVPlayer?
    @State private var progress: Double?
    @State private var work: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    private var now: BodyTurnRound { turns.rounds.first { $0.id == round.id } ?? round }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let player { VideoPlayer(player: player) } else { ContentUnavailableView("No Video", systemImage: "video.slash") }
                if let why = now.problem { Text(why).font(.callout).foregroundStyle(.secondary) }
                if let progress { ProgressView(value: progress) { Text("Measuring") } }
                HStack(spacing: 12) {
                    Button("Measure Again", action: measure).disabled(player == nil || progress != nil)
                    Button("Delete", role: .destructive) { work?.cancel(); player = nil; turns.delete(round.id); dismiss() }
                }
                .buttonStyle(.bordered).controlSize(.large)
            }
            .padding(16)
            .navigationTitle(round.date.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear {
            let url = turns.video(round.id)
            if FileManager.default.fileExists(atPath: url.path) { player = AVPlayer(url: url) }
        }
        .onDisappear { work?.cancel(); player?.pause() }
    }

    private func measure() {
        progress = 0
        work = Task {
            let r = await BodyTurnFilm.remeasured(now, turns.video(round.id)) { share in
                Task { @MainActor in if progress != nil { progress = share } }
            }
            if let r { turns.save(r) }
            progress = nil
        }
    }
}
