import SwiftUI
import CryptoKit

enum ChecksumKind: String, CaseIterable, Identifiable, Sendable {
    case md5 = "MD5", sha1 = "SHA-1", sha256 = "SHA-256"
    var id: String { rawValue }
}

enum Checksummer {
    /// Berechnet eine Prüfsumme blockweise. `progress` wird mit Werten 0…1 aufgerufen.
    static func compute(_ kind: ChecksumKind, url: URL, progress: @escaping @Sendable (Double) -> Void) throws -> String? {
        switch kind {
        case .md5: var h = Insecure.MD5(); return try run(&h, url, progress)
        case .sha1: var h = Insecure.SHA1(); return try run(&h, url, progress)
        case .sha256: var h = SHA256(); return try run(&h, url, progress)
        }
    }

    private static func run<H: HashFunction>(_ h: inout H, _ url: URL, _ progress: @Sendable (Double) -> Void) throws -> String? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let total = Double((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        var done = 0.0
        var lastReported = 0.0
        while true {
            if Task.isCancelled { return nil }
            let chunk = try autoreleasepool { try handle.read(upToCount: 4 << 20) } ?? Data()
            if chunk.isEmpty { break }
            h.update(data: chunk)
            done += Double(chunk.count)
            if total > 0, done / total - lastReported >= 0.01 {
                lastReported = done / total
                progress(lastReported)
            }
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor @Observable
final class ChecksumModel {
    var results: [ChecksumKind: String] = [:]
    var running: ChecksumKind?
    var progress: Double = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ kind: ChecksumKind, url: URL) {
        task?.cancel()
        running = kind
        progress = 0
        task = Task { [weak self] in
            let job = Task.detached(priority: .userInitiated) { () -> String? in
                try? Checksummer.compute(kind, url: url) { p in
                    Task { @MainActor in self?.progress = p }
                }
            }
            let value = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            guard let self, !Task.isCancelled else { return }
            if let value { self.results[kind] = value }
            self.running = nil
        }
    }

    func cancel() {
        task?.cancel()
        running = nil
    }
}

struct ChecksumSection: View {
    let url: URL
    @ViewState private var model = ChecksumModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ForEach(ChecksumKind.allCases) { kind in
                    Button(kind.rawValue) { model.start(kind, url: url) }
                        .controlSize(.small)
                        .disabled(model.running != nil)
                }
            }
            if let running = model.running {
                HStack {
                    ProgressView(value: model.progress).controlSize(.small)
                    Text(running.rawValue).font(.caption2)
                    Button { model.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            ForEach(ChecksumKind.allCases.filter { model.results[$0] != nil }) { kind in
                let value = model.results[kind]!
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(kind.rawValue).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(value, forType: .string)
                        } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).help("Kopieren")
                    }
                    Text(value)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.top, 4)
        .onDisappear { model.cancel() }
    }
}
