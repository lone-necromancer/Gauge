import SwiftUI

/// Review sheet for the Optimize button: Gauge suggests, you pick, you confirm, then it acts.
struct OptimizerView: View {
    @EnvironmentObject private var monitor: Monitor
    @Environment(\.dismiss) private var dismiss
    @State private var suggestions: [Suggestion] = []
    @State private var selected: Set<String> = []
    @State private var confirming = false
    @State private var scanned = false
    /// Fixed suggestions instead of a live scan (used by --snapshot).
    private let preset: [Suggestion]?

    init(preset: [Suggestion]? = nil) {
        self.preset = preset
        if let preset {
            _suggestions = State(initialValue: preset)
            _selected = State(initialValue: Set(preset.filter(\.recommended).map(\.id)))
            _scanned = State(initialValue: true)
        }
    }

    private var chosen: [Suggestion] { suggestions.filter { selected.contains($0.id) } }
    private var chosenMemory: UInt64 { chosen.reduce(0) { $0 + $1.memory } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if !scanned {
                ProgressView("Looking for stale processes…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if suggestions.isEmpty {
                empty
            } else {
                list
            }
            Divider()
            footer
        }
        .frame(width: 620, height: 560)
        .onAppear { if preset == nil { scan() } }
        .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button(confirmButton, role: .destructive, action: run)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wand.and.stars").font(.title2).foregroundStyle(Palette.cpu)
            VStack(alignment: .leading, spacing: 2) {
                Text("Optimize").font(.title3.weight(.semibold))
                Text("Gauge found these processes worth ending. Nothing happens until you choose and confirm.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button { scan() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Scan again")
        }
        .padding(16)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.seal").font(.system(size: 36)).foregroundStyle(Palette.good)
            Text("Nothing to clean up").font(.headline)
            Text("No leftover helpers, runaway or long-idle processes right now. Idle suggestions need Gauge to have watched a process for at least 10 minutes.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Suggestion.Kind.allCases, id: \.self) { kind in
                    let items = suggestions.filter { $0.kind == kind }
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(kind.rawValue, systemImage: kind.symbol).font(.callout.weight(.semibold))
                                Spacer()
                                Button(items.allSatisfy { selected.contains($0.id) } ? "Deselect all" : "Select all") {
                                    let ids = Set(items.map(\.id))
                                    if ids.isSubset(of: selected) { selected.subtract(ids) } else { selected.formUnion(ids) }
                                }
                                .buttonStyle(.link).font(.caption)
                            }
                            Text(kind.explanation).font(.caption).foregroundStyle(.secondary)
                            ForEach(items) { item in
                                SuggestionRow(item: item, isOn: Binding(
                                    get: { selected.contains(item.id) },
                                    set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }
                                ))
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var footer: some View {
        HStack {
            if !chosen.isEmpty {
                Text("\(chosen.count) selected · frees up to \(Format.bytes(chosenMemory))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("End Selected…") { confirming = true }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
        }
        .padding(16)
    }

    // MARK: Confirmation

    private var processTotal: Int { chosen.filter { if case .terminate = $0.action { return true } else { return false } }.reduce(0) { $0 + $1.processCount } }
    private var appTotal: Int { chosen.filter { if case .quitApp = $0.action { return true } else { return false } }.count }

    private var confirmTitle: String {
        var parts: [String] = []
        if processTotal > 0 { parts.append("end \(processTotal) process\(processTotal == 1 ? "" : "es")") }
        if appTotal > 0 { parts.append("quit \(appTotal) app\(appTotal == 1 ? "" : "s")") }
        return (parts.joined(separator: " and ") + "?").capitalizedFirst
    }

    private var confirmButton: String { processTotal > 0 ? "End \(chosen.count) Selected" : "Quit \(appTotal)" }

    private var confirmMessage: String {
        let names = chosen.prefix(8).map { "• \($0.title)" }.joined(separator: "\n")
        let more = chosen.count > 8 ? "\n…and \(chosen.count - 8) more" : ""
        return "\(names)\(more)\n\nUnsaved work in ended processes may be lost. Frees up to \(Format.bytes(chosenMemory))."
    }

    // MARK: Actions

    private func scan() {
        scanned = false
        DispatchQueue.main.async {
            suggestions = preset ?? monitor.optimizerSuggestions()
            selected = Set(suggestions.filter(\.recommended).map(\.id))
            scanned = true
        }
    }

    private func run() {
        let items = chosen
        let count = Optimizer.perform(items)
        monitor.post("Optimize ended \(count) item\(count == 1 ? "" : "s"), freeing up to \(Format.bytes(items.reduce(0) { $0 + $1.memory })).")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { monitor.tick() }
        dismiss()
    }
}

private struct SuggestionRow: View {
    let item: Suggestion
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $isOn).toggleStyle(.checkbox).labelsHidden()
            AppIcon(path: item.bundlePath, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.title).font(.callout).lineLimit(1)
                    if item.recommended {
                        Text("Recommended").font(.caption2.weight(.semibold)).foregroundStyle(Palette.good)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Palette.good.opacity(0.12), in: Capsule())
                    }
                }
                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Text(Format.bytes(item.memory)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(8)
        .background(isOn ? Palette.cpu.opacity(0.1) : Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
