import SwiftUI

struct ActivityDashboardView: View {
    var onOpenSettings: () -> Void = {}

    @Environment(StudyActivityStore.self) private var activity
    @Environment(LibraryStore.self) private var library

    @State private var selectedDate: Date = Date()

    private let weeksCount = 16
    private let daysPerWeek = 7

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientGlassBackground(theme: activity.selectedTheme)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 26) {
                        editorialMetricsHero
                        heatmapCard
                        minimalStageBreakdown
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    frostedTopHeader
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: - Sticky Frosted Liquid Glass Top Navigation Bar

    private var frostedTopHeader: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("学习足迹")
                    .font(.system(size: 22, weight: .bold))
                Text("每日专注时长与听写复利记录")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            activity.isPreviewingDemoHeatmap.toggle()
                        }
                    } label: {
                        Text(activity.isPreviewingDemoHeatmap ? "还原真实" : "预览样本")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(activity.isPreviewingDemoHeatmap ? GlassPalette.celadon : .primary)
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Capsule())

                    Button(action: onOpenSettings) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.22)
        }
    }

    // MARK: - Clean Typographic Hero

    private var editorialMetricsHero: some View {
        let today = activity.todayLog

        return FrostedGlassCard(
            cornerRadius: 28,
            padding: 24,
            frostIntensity: activity.glassFrostIntensity,
            highlighted: true
        ) {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .lastTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(today.totalMinutes)")
                                .font(.system(size: 52, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text("/ \(activity.dailyGoalMinutes) min")
                                .font(.system(size: 15, weight: .regular, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Text("今日专注时长")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    SpecularRingGauge(
                        progress: activity.todayProgressRatio,
                        accent: GlassPalette.celadon,
                        size: 58,
                        lineWidth: 4.5,
                        centerTop: "\(Int((activity.todayProgressRatio * 100).rounded()))%",
                        centerBottom: "达标"
                    )
                }

                Divider().opacity(0.18)

                HStack {
                    metricColumn(value: "\(activity.currentStreakDays) 天", label: "当前连续")
                    Spacer()
                    metricColumn(value: "\(activity.totalStudyMinutesAllTime) m", label: "累计时长")
                    Spacer()
                    metricColumn(value: "\(activity.totalSentencesDictatedAllTime)", label: "累计听写句")
                    Spacer()
                    metricColumn(value: "\(library.lessons.filter { activity.progress(for: $0.id).isMasteredPiece }.count)/\(library.lessons.count)", label: "已通课程")
                }
            }
        }
    }

    private func metricColumn(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 16-Week Frosted Glass Heatmap

    private var heatmapCard: some View {
        let gridDates = buildHeatmapDates()
        let selectedLog = activity.log(for: selectedDate)

        return FrostedGlassCard(
            cornerRadius: 26,
            padding: 22,
            frostIntensity: activity.glassFrostIntensity
        ) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("近 16 周活跃记录")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    HStack(spacing: 4) {
                        ForEach(0...4, id: \.self) { lvl in
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(heatmapColor(level: lvl))
                                .frame(width: 10, height: 10)
                        }
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(0..<gridDates.count, id: \.self) { weekIdx in
                            let week = gridDates[weekIdx]
                            VStack(spacing: 5) {
                                ForEach(0..<week.count, id: \.self) { dayIdx in
                                    let date = week[dayIdx]
                                    let isFuture = date > Date()
                                    let log = activity.log(for: date)
                                    let isSelected = Calendar.current.isDate(date, inSameDayAs: selectedDate)

                                    Button {
                                        if !isFuture { selectedDate = date }
                                    } label: {
                                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                            .fill(isFuture ? Color.clear : heatmapColor(level: log.intensityLevel))
                                            .frame(width: 14.5, height: 14.5)
                                            .overlay {
                                                if isSelected {
                                                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                                        .strokeBorder(Color.primary, lineWidth: 1.3)
                                                }
                                            }
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isFuture)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack {
                    Text(selectedLog.dateKey)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if selectedLog.intensityLevel == 0 {
                        Text("无学习记录")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    } else {
                        Text("\(selectedLog.totalMinutes) 分钟 · 听写 \(selectedLog.sentencesDictated) 句 · 背诵 \(selectedLog.recitationCount) 次")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(GlassPalette.celadon)
                    }
                }
            }
        }
    }

    // MARK: - Minimal Stage Effort List

    private var minimalStageBreakdown: some View {
        let maxMinutes = max(10, LearningStage.allCases.map { activity.stageTotalMinutes($0) }.max() ?? 10)

        return FrostedGlassCard(
            cornerRadius: 26,
            padding: 22,
            frostIntensity: activity.glassFrostIntensity
        ) {
            VStack(alignment: .leading, spacing: 16) {
                Text("五阶投入分布")
                    .font(.system(size: 14, weight: .semibold))

                ForEach(LearningStage.allCases) { stage in
                    let mins = activity.stageTotalMinutes(stage)
                    let ratio = CGFloat(mins) / CGFloat(maxMinutes)

                    HStack(spacing: 14) {
                        Text(stage.shortTitle)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(width: 58, alignment: .leading)

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.06))
                                Capsule()
                                    .fill(Color.primary.opacity(0.68))
                                    .frame(width: max(4, geo.size.width * ratio))
                            }
                        }
                        .frame(height: 5)

                        Text("\(mins)m")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func buildHeatmapDates() -> [[Date]] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today)
        let endOfCurrentWeek = cal.date(byAdding: .day, value: 7 - weekday, to: today) ?? today
        let totalDays = weeksCount * daysPerWeek
        let startDay = cal.date(byAdding: .day, value: -(totalDays - 1), to: endOfCurrentWeek) ?? today

        var matrix: [[Date]] = []
        for w in 0..<weeksCount {
            var col: [Date] = []
            for d in 0..<daysPerWeek {
                if let cellDate = cal.date(byAdding: .day, value: w * daysPerWeek + d, to: startDay) {
                    col.append(cellDate)
                }
            }
            matrix.append(col)
        }
        return matrix
    }

    private func heatmapColor(level: Int) -> Color {
        switch level {
        case 0: return Color.primary.opacity(0.06)
        case 1: return GlassPalette.celadon.opacity(0.26)
        case 2: return GlassPalette.celadon.opacity(0.48)
        case 3: return GlassPalette.celadon.opacity(0.72)
        default: return GlassPalette.celadon
        }
    }
}
