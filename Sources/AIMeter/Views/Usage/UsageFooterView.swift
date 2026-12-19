import SwiftUI
import MeterCore

extension ServiceState {
    func updatedText(at now: Date) -> String? {
        guard let lastSuccess else { return nil }
        let seconds = Int(now.timeIntervalSince(lastSuccess))
        if seconds < 5 { return "Updated just now" }
        if seconds < 60 { return "Updated \(seconds)s ago" }
        if seconds < 3600 { return "Updated \(seconds / 60)m ago" }
        return "Updated " + lastSuccess.formatted(date: .abbreviated, time: .shortened)
    }
}

struct UsageFooterView: View {
    @ObservedObject var state: ServiceState
    let now: Date

    var body: some View {
        HStack(spacing: 5) {
            if let error = state.error {
                Label(state.failure?.category.headerSubtitle ?? "Update failed", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(error)
            }
            Spacer(minLength: 0)
            if let updated = state.updatedText(at: now) {
                Text(updated).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .font(.system(size: 10))
    }
}
