import NodePulseCore
import SwiftUI

/// Why a node is offline and how old the values still on screen are.
struct OfflineNoticeView: View {
    let reason: OfflineReason
    let lastUpdated: Date?

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: reason.kind == .token ? "key.slash.fill" : "wifi.slash")
                .foregroundStyle(.red)
            TimelineView(.periodic(from: .now, by: 15)) { context in
                Text(headline(now: context.date))
                    .fontWeight(.semibold)
            }
            .fixedSize()
            Text(reason.message)
                .foregroundStyle(.secondary)
                .truncationMode(.tail)
        }
        .font(.pulse(.body))
        .lineLimit(1)
        .help(reason.message)
        .accessibilityElement(children: .combine)
    }

    private func headline(now: Date) -> String {
        guard let lastUpdated else { return String(localized: "离线") }
        return String(localized: "离线 · \(MetricFormatting.age(since: lastUpdated, now: now))更新")
    }
}

extension View {
    /// Fades values that are no longer live and turns their charts gray.
    func staleData(_ isStale: Bool) -> some View {
        opacity(isStale ? 0.45 : 1).environment(\.isStaleData, isStale)
    }
}
