import PadKit
import SwiftUI

/// The main screen on both the Mac and the iPhone: the workout library, a workout running here, or a
/// mirror of one running on the other device.
struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let r = model.runner {
            RunView(model: model, runner: r, pad: model.pad, hr: model.hr)
        } else if let s = model.remote {
            MirrorView(model: model, status: s)
        } else {
            LibraryView(model: model)
        }
    }
}

/// A workout running on the other device (Mac or iPhone), with buttons that act on it there.
struct MirrorView: View {
    @ObservedObject var model: AppModel
    let status: LiveStatus

    private var target: Double? { status.workout.target(at: status.clock) }
    private var located: (Int, Double) { status.workout.locate(status.clock) }
    private var step: Step? { located.0 < status.workout.steps.count ? status.workout.steps[located.0] : nil }
    private var zoneColour: Color { target.map { Zones.colour(status.workout.zone(at: status.clock, kmh: $0)) } ?? Zones.colour(1) }
    private var done: Bool { status.state == "done" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(status.workout.name).font(.title.bold())
                Label(done ? "Finished on \(status.device)" : "Running on \(status.device) · \(status.state)" + (status.message.isEmpty ? "" : " · \(status.message)"),
                      systemImage: "dot.radiowaves.left.and.right")
                    .foregroundStyle(.secondary)
                ProfileChart(workout: status.workout, clock: status.clock, trace: model.remoteTrace, showAxes: true)
                    .frame(height: compactLayout ? 170 : 230)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: compactLayout ? 150 : 200), spacing: 12)], spacing: 12) {
                    Tile(title: step.map { _ in "Step \(located.0 + 1)/\(status.workout.steps.count) · left" } ?? "Finished",
                         value: formatDuration(step.map { Double($0.duration) - located.1 } ?? 0), accent: zoneColour)
                    Tile(title: "Target km/h", value: target.map { String(format: "%.1f", $0) } ?? "–", valueColour: zoneColour)
                    Tile(title: "Belt km/h", value: String(format: "%.1f", status.speedKmh))
                    Tile(title: "Heart rate", value: status.heartRate.map(String.init) ?? "–", valueColour: Color(red: 1, green: 0.22, blue: 0.37))
                    Tile(title: "Elapsed", value: "\(formatDuration(status.clock)) / \(formatDuration(Double(status.workout.duration)))")
                    Tile(title: "Distance", value: String(format: "%.2f km", Double(status.distanceM) / 1000))
                    Tile(title: "Steps · cadence", value: "\(status.steps) · \(status.cadence)")
                    Tile(title: "kcal", value: "\(status.kcal)")
                }
                HStack(spacing: 10) {
                    if done {
                        Button("Close") { model.dismissRemote() }
                    } else {
                        let waiting = status.state == "paused" || status.state == "ready"
                        Button(status.state == "ready" ? "Start" : (waiting ? "Resume" : "Pause")) {
                            model.sendCommand(waiting ? .resume : .pause)
                        }
                        .tint(waiting ? .green : .orange)
                        Button(status.isTest ? "Stop Test" : "Skip Step") { model.sendCommand(status.isTest ? .stopTest : .skip) }
                        Button("End & Save") { model.sendCommand(.end) }.tint(.red)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(compactLayout ? 16 : 24)
        }
    }
}

#if os(iOS)
let compactLayout = true
#else
let compactLayout = false
#endif
