import AppKit
import SwiftUI

// MARK: - Curve Windows Chip Editor

struct HistoryCacheRow: View {
    let clear: () async throws -> Void
    @State private var sizeBytes: Int64?
    @State private var clearing = false
    @State private var failure: String?

    @State private var clearTask: Task<Void, Never>?
    @MainActor private static var pendingClear: Task<Void, Error>?

    nonisolated private static func readSize() async -> Int64? {
        guard !Task.isCancelled else { return nil }
        return MetricsStore.diskHistorySizeBytes()
    }

    private var formattedSize: String? {
        guard let bytes = sizeBytes, bytes > 0 else { return nil }
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    var body: some View {
        erasedVStack(alignment: .leading, spacing: 4) {
            if let formattedSize {
                erasedHStack(spacing: 8) {
                    settingsText(L("本地缓存 %@", formattedSize), font: .caption, style: .secondary)
                        .monospacedDigit()
                    Spacer()
                    ActionButton(title: L("清除缓存"), mini: true, destructive: true) {
                        guard !clearing else { return }
                        clearing = true
                        failure = nil
                        let operation = Self.pendingClear ?? Task { @MainActor [clear] in
                            defer { Self.pendingClear = nil }
                            try await clear()
                        }
                        Self.pendingClear = operation
                        clearTask = Task { @MainActor in
                            let result = await operation.result
                            guard !Task.isCancelled else { return }
                            clearing = false
                            clearTask = nil
                            switch result {
                            case .success: sizeBytes = nil
                            case .failure(let error): failure = L("清除缓存失败：%@", error.localizedDescription)
                            }
                        }
                    }
                    .disabled(clearing)
                }
            }
            if let failure {
                settingsText(failure, font: .caption, style: .secondary)
            }
        }
        .task(priority: .utility) {
            failure = nil
            sizeBytes = nil
            if let pending = Self.pendingClear { _ = await pending.result }
            guard !Task.isCancelled else { return }
            let bytes = await Self.readSize()
            if !Task.isCancelled { sizeBytes = bytes }
        }
        .onDisappear {
            clearTask?.cancel()
            clearTask = nil
            clearing = false
        }
    }
}

struct CurveWindowsEditor: View {
    @Binding var value: Any
    @State private var customInput = ""
    @Environment(\.accessibilityReduceMotion) private var reduced

    private static let presetSeconds: [Int] = [
        30, 60, 300, 900, 3600, 21600, 86400, 604800, 1209600, 2592000,
    ]

    private var windows: [Int] { value as? [Int] ?? [60, 300, 3600] }

    private func label(for sec: Int) -> String {
        L10n.duration(sec)
    }

    private func parseSeconds(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let multiplier: Int
        let numberPart: Substring
        if trimmed.hasSuffix("d") { multiplier = 86400; numberPart = trimmed.dropLast() }
        else if trimmed.hasSuffix("h") { multiplier = 3600; numberPart = trimmed.dropLast() }
        else if trimmed.hasSuffix("m") { multiplier = 60; numberPart = trimmed.dropLast() }
        else if trimmed.hasSuffix("s") { multiplier = 1; numberPart = trimmed.dropLast() }
        else { multiplier = 1; numberPart = trimmed[...] }
        guard let count = Int(numberPart), count > 0 else { return nil }
        let (total, overflow) = count.multipliedReportingOverflow(by: multiplier)
        guard !overflow, (1...HistoryWindows.maximum).contains(total) else { return nil }
        return total
    }

    private func add(_ sec: Int) {
        guard (1...HistoryWindows.maximum).contains(sec), !windows.contains(sec) else { return }
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            value = (windows + [sec]).sorted()
        }
    }

    private func remove(_ sec: Int) {
        guard windows.count > 1 else { return }
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            value = windows.filter { $0 != sec }
        }
    }

    var body: some View {
        let remainingPresets = Self.presetSeconds.filter { !windows.contains($0) }
        let parsedCustom = parseSeconds(customInput)
        erasedVStack(alignment: .leading, spacing: 8) {
            AnyView(FlowChipRow {
                ForEach(windows, id: \.self) { sec in
                    RemovableChipPill(
                        title: label(for: sec),
                        accented: true,
                        onRemove: windows.count > 1 ? { remove(sec) } : nil
                    )
                }
            })

            if !remainingPresets.isEmpty {
                AnyView(FlowChipRow(spacing: 5) {
                    settingsText(L("快速添加"), font: .caption, style: .secondary).padding(.vertical, 2)
                    ForEach(remainingPresets, id: \.self) { sec in
                        ActionButton(title: "+ \(label(for: sec))", mini: true) { add(sec) }
                    }
                })
            }

            AnyView(erasedHStack(spacing: 6) {
                TextField(L("自定义（如 12h、14d、30d）"), text: $customInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 195)
                    .onSubmit(commitCustom)
                ActionButton(title: L("添加"), action: commitCustom)
                    .disabled(parsedCustom.map { windows.contains($0) } ?? true)
            })
        }
    }

    private func commitCustom() {
        guard let sec = parseSeconds(customInput), !windows.contains(sec) else { return }
        add(sec)
        customInput = ""
    }
}
