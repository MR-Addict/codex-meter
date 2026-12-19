import SwiftUI
import MeterCore

struct UsageContentView: View {
    @ObservedObject var model: MeterModel
    let snapshot: UsageSnapshot
    let headline: HeadlineMetric?
    let now: Date

    var body: some View {
        let groupID = model.primaryGroupID(for: snapshot, headline: headline)
        let primary = snapshot.sections.filter { section in groupID.map { $0 == section.id } ?? !section.isCollapsible }
        let other = snapshot.sections.filter { section in groupID.map { $0 != section.id } ?? section.isCollapsible }

        VStack(spacing: 10) {
            ForEach(primary) { section in
                VStack(alignment: .leading, spacing: 5) {
                    if let title = section.title {
                        HStack(spacing: 5) {
                            MeterTheme.sectionHeaderLabel(title)
                            if groupID != nil && isActiveGroup(section) { activityDot }
                        }
                        .help(section.detailText ?? title)
                    }
                    sectionContents(section, primary: true)
                        .background(MeterTheme.cardBackground)
                }
            }
            if !other.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    MeterTheme.sectionHeaderLabel(snapshot.collapsibleSectionTitle ?? "Other allowances")
                    VStack(spacing: 0) {
                        ForEach(other) { section in
                            if section.id != other.first?.id { MeterTheme.hairlineDivider.padding(.horizontal, 11) }
                            disclosure(section)
                        }
                    }
                    .background(MeterTheme.cardBackground)
                }
            }
            if !snapshot.badges.isEmpty { UsageBadgesRow(badges: snapshot.badges) }
        }
    }

    private func isActiveGroup(_ section: QuotaSection) -> Bool {
        snapshot.serviceID == .antigravity && section.id == headline?.sectionID && model.isServiceRecentlyActive(snapshot.serviceID)
    }

    private var activityDot: some View {
        Circle().fill(MeterTheme.healthyGreen).frame(width: 5, height: 5)
            .accessibilityLabel("Recently active")
    }

    private func disclosure(_ section: QuotaSection) -> some View {
        let expanded = model.isSectionExpanded(section)
        let summary = section.summaryItem
        let tint = summary?.remainingPercent.map(MeterTheme.quotaColor) ?? Color.secondary
        return VStack(spacing: 0) {
            Button { model.toggleSection(section.id) } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(section.title ?? "Group").lineLimit(1)
                    if isActiveGroup(section) { activityDot }
                    Spacer(minLength: 4)
                    if !expanded {
                        if let percent = summary?.remainingPercent {
                            MiniQuotaProgressBar(percent: percent, tint: tint).frame(width: 42, height: 4)
                        }
                        if section.exhaustedWeekly != nil {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Text(summary?.valueDisplay ?? "—").monospacedDigit().foregroundStyle(tint)
                    }
                }
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 11).padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(section.detailText ?? section.title ?? "Details")
            if expanded { sectionContents(section, primary: false) }
        }
    }

    private func sectionContents(_ section: QuotaSection, primary: Bool) -> some View {
        let items = section.items.sorted { $0.window.rawValue < $1.window.rawValue }
        return VStack(alignment: .leading, spacing: 0) {
            if items.isEmpty {
                Text(section.emptyMessage ?? "No data available")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.vertical, 10)
            }
            ForEach(items) { item in
                if item.id != items.first?.id { MeterTheme.hairlineDivider }
                quotaRow(item, prominent: primary && (item.id == headline?.itemID || item.window == .fiveHour))
            }
            if let note = section.footnote {
                Text(note).font(.system(size: 10)).foregroundStyle(.secondary).padding(.bottom, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, primary ? 11 : 23).padding(.trailing, 11)
    }

    private func quotaRow(_ item: QuotaItem, prominent: Bool) -> some View {
        let balance = prominent && snapshot.serviceID == .deepseek
        let tint = valueColor(item, balance: balance)
        let reset = item.resetPolicy.formattedText(now: now)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.title).font(.system(size: prominent ? 12.5 : 11.5, weight: .medium))
                if let tag = item.tag { TagPill(text: tag) }
                if item.window == .weekly && item.exhausted && !item.isDisabled {
                    Label("Limit reached", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(.orange)
                }
                Spacer(minLength: 2)
                Text(item.valueDisplay)
                    .font(.system(size: balance ? 22 : (prominent ? 18 : 13), weight: .semibold, design: .rounded))
                    .monospacedDigit().foregroundStyle(tint)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            if let percent = item.remainingPercent {
                QuotaProgressBar(percent: percent, tint: tint, height: prominent ? 6 : 4)
            }
            if let reset {
                HStack {
                    Text(reset)
                    Spacer(minLength: 4)
                    if let date = item.resetPolicy.date, date > now {
                        let time = date.formatted(date: .omitted, time: .shortened)
                        if Calendar.current.isDate(date, inSameDayAs: now) {
                            Text(time)
                        } else {
                            Text("\(date.formatted(.dateTime.month(.abbreviated).day())) · \(time)")
                        }
                    }
                }
                .font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, prominent ? 10 : 8)
        .opacity(item.isDisabled ? 0.55 : 1)
        .accessibilityElement(children: .combine)
    }

    private func valueColor(_ item: QuotaItem, balance: Bool) -> Color {
        if item.isDisabled { return .secondary }
        if balance, let value = item.numericValue {
            if value <= 0 || headline?.subtitle == "Insufficient balance" { return .red }
            return value < 5 ? .orange : MeterTheme.healthyGreen
        }
        return item.remainingPercent.map(MeterTheme.quotaColor) ?? .primary
    }
}
