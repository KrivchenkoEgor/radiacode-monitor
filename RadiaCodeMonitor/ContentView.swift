import SwiftUI

struct ContentView: View {
    @StateObject private var manager = RadiaCodeManager()

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 300, idealWidth: 340, maxWidth: 460)
            readingsPane
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 980, minHeight: 640)
    }

    // MARK: - Левая панель

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("RadiaCode Monitor").font(.title2).bold()
                Spacer()
            }

            HStack(spacing: 8) {
                Button(manager.isScanning ? "Остановить поиск" : "Сканировать") {
                    manager.toggleScan()
                }
                if manager.isScanning {
                    ProgressView().scaleEffect(0.6).frame(width: 16, height: 16)
                }
                Spacer()
            }

            Text(manager.status).font(.caption).foregroundStyle(.secondary)

            Text("Приборы RadiaCode").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if manager.devices.isEmpty {
                        Text(manager.isScanning ? "Идёт поиск…" : "Нажмите «Сканировать»")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    ForEach(manager.devices) { d in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text(String(d.id.uuidString.prefix(8)) + "…")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(d.rssi) дБм")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Button(manager.connectedID == d.id ? "Откл." : "Подкл.") {
                                if manager.connectedID == d.id {
                                    manager.disconnect()
                                } else {
                                    manager.connect(d)
                                }
                            }
                            .controlSize(.small)
                        }
                        .padding(6)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(manager.connectedID == d.id
                                      ? Color.accentColor.opacity(0.15)
                                      : Color(nsColor: .controlBackgroundColor))
                        )
                    }
                }
                .padding(2)
            }
            .frame(maxHeight: 220)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor).opacity(0.5)))

            Divider()

            Text("Журнал").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(manager.logLines.indices, id: \.self) { i in
                        Text(manager.logLines[i])
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor).opacity(0.5)))
        }
        .padding(12)
    }

    // MARK: - Правая панель

    private var readingsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if manager.connectedID == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Подключитесь к прибору").font(.title3).bold()
                        Text("Нажмите «Сканировать» слева, выберите найденный RadiaCode-101 и нажмите «Подкл.». Прибор сам начнёт передавать показания.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 20)
                } else {
                    headerRow
                    metricGrid
                    deviceInfoSection
                    spectrumSection
                    eventsSection
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(manager.rtdCount > 0 ? Color.green : Color.orange)
                .frame(width: 10, height: 10)
            Text(manager.connectedName ?? "RadiaCode").font(.title3).bold()
            Spacer()
            if let lu = manager.lastUpdate {
                Text("обновлено \(timeString(lu))").font(.caption).foregroundStyle(.secondary)
            }
            Text("пакетов: \(manager.rtdCount)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var metricGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
            MetricCard(
                title: "Мощность дозы",
                value: doseRateText,
                subtitle: doseRateSubtitle,
                tint: .green
            )
            MetricCard(
                title: "Скорость счёта",
                value: countRateText,
                subtitle: countRateSubtitle,
                tint: .blue
            )
            MetricCard(
                title: "Заряд АКБ",
                value: chargeText,
                subtitle: chargeSubtitle,
                tint: manager.chargeLevel.map { $0 < 20 ? Color.red : Color.orange } ?? .gray,
                progress: manager.chargeLevel.map { $0 / 100.0 }
            )
            MetricCard(
                title: "Температура",
                value: temperatureText,
                subtitle: "VSFR · каждые 4 с",
                tint: .orange
            )
            MetricCard(
                title: "Накопленная доза",
                value: accumulatedDoseText,
                subtitle: accumulatedDoseSubtitle,
                tint: .purple
            )
            MetricCard(
                title: "Время накопления",
                value: durationText,
                subtitle: manager.duration.map { "\($0) с" } ?? "ждём RareData…",
                tint: .teal
            )
        }
    }

    private var deviceInfoSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Прибор").font(.headline)
            infoRow("Прошивка", manager.fwVersion.isEmpty ? "—" : manager.fwVersion)
            infoRow("Серийный номер", manager.serial.isEmpty ? "—" : manager.serial)
            infoRow("Флаги", "0x" + String(manager.lastFlags, radix: 16))
            infoRow("Последняя DoseRateDB", manager.lastDB)
        }
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key).font(.caption).foregroundStyle(.secondary).frame(width: 190, alignment: .leading)
            Text(value).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            Spacer()
        }
    }

    private var spectrumSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Спектр").font(.headline)
                Spacer()
                Button("Прочитать спектр") { manager.readSpectrum() }
                    .controlSize(.small)
            }
            HStack(spacing: 8) {
                Text("Изотоп:").font(.caption).foregroundStyle(.secondary)
                Picker("", selection: $manager.selectedIsotopeName) {
                    Text("не выбран").tag(String?.none)
                    ForEach(manager.isotopes) { iso in
                        Text(iso.chain.isEmpty ? iso.name : "\(iso.name) · \(iso.chain)")
                            .tag(String?.some(iso.name))
                    }
                }
                .labelsHidden()
                .frame(width: 240)
                if let iso = manager.selectedIsotopeInfo {
                    Text("линий: \(iso.lines.count)").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("база RadiaCode: \(manager.isotopes.count) изотопов").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if let counts = manager.spectrumCounts, !counts.isEmpty {
                SpectrumChart(counts: counts,
                              a0: manager.spectrumA0, a1: manager.spectrumA1, a2: manager.spectrumA2,
                              markerEnergies: manager.selectedIsotopeInfo?.lines.map { Double($0.energy) } ?? [])
                    .frame(height: 150)
                Text("Каналов: \(counts.count) · сумма: \(counts.reduce(0, +)) · время набора: \(manager.spectrumDuration) с")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Нажмите «Прочитать спектр» — 1024 канала (формат SpecFormatVersion=1).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let iso = manager.selectedIsotopeInfo {
                isotopeLinesView(iso)
            }
            if !manager.spectrumPeaks.isEmpty {
                peaksView
            }
        }
    }

    private func isotopeLinesView(_ iso: Isotope) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Линии \(iso.name)" + (iso.chain.isEmpty ? "" : " (цепочка \(iso.chain))") + " — показывает на графике:")
                .font(.caption).bold()
            ForEach(iso.lines) { l in
                HStack(spacing: 8) {
                    Text(String(format: "%.1f кэВ", l.energy)).monospacedDigit().frame(width: 82, alignment: .leading)
                    Text(String(format: "%.1f %%", l.intensity)).monospacedDigit().frame(width: 58, alignment: .leading)
                    Text(l.isMain ? "основная" : "доп./X-ray")
                        .font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                }
                .font(.caption)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var peaksView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Пики спектра (автопоиск · сопоставление с базой RadiaCode)")
                .font(.caption).bold()
            ForEach(manager.spectrumPeaks) { p in
                HStack(alignment: .top, spacing: 8) {
                    Text(String(format: "%.1f кэВ", p.energy))
                        .monospacedDigit().frame(width: 82, alignment: .leading)
                    Text(String(format: "канал %d · изб. %.0f", p.channel, p.excess))
                        .font(.caption2).foregroundStyle(.secondary)
                        .frame(width: 105, alignment: .leading)
                    Text(p.candidates.isEmpty ? "кандидатов нет" : p.candidates.joined(separator: ", "))
                        .font(.caption2)
                    Spacer()
                }
                .font(.caption)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var eventsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("События").font(.headline)
            if manager.events.isEmpty {
                Text("Событий пока нет.").font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(manager.events.indices, id: \.self) { i in
                            Text(manager.events[i])
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            }
        }
    }

    // MARK: - Форматирование

    private func timeString(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: d)
    }

    private func fmt(_ v: Double?, _ digits: Int) -> String {
        guard let v = v, v.isFinite else { return "—" }
        return String(format: "%.\(digits)f", v)
    }

    /// dose_rate в протоколе — R/h; ×1e4 = µSv/h.
    private var doseRateText: String {
        guard let dr = manager.doseRate else { return "—" }
        return String(format: "%.3f µSv/ч", dr * 1e4)
    }

    private var doseRateSubtitle: String {
        guard let dr = manager.doseRate else { return "" }
        var s = String(format: "%.1f нЗв/ч", dr * 1e7)
        if let e = manager.doseRateErr { s += String(format: " · ±%.1f %%", e) }
        return s
    }

    private var countRateText: String {
        guard let cr = manager.countRate else { return "—" }
        return String(format: "%.2f cps", cr)
    }

    private var countRateSubtitle: String {
        guard let cr = manager.countRate else { return "" }
        var s = String(format: "%.1f cpm", cr * 60)
        if let e = manager.countRateErr { s += String(format: " · ±%.1f %%", e) }
        return s
    }

    private var chargeText: String {
        guard let c = manager.chargeLevel else { return "—" }
        return String(format: "%.2f %%", c)
    }

    private var temperatureText: String {
        guard let t = manager.temperature else { return "—" }
        return String(format: "%.2f °C", t)
    }

    private var accumulatedDoseText: String {
        guard let d = manager.accumulatedDose else { return "—" }
        return String(format: "%.2f µR", d * 1e6)
    }

    private var accumulatedDoseSubtitle: String {
        guard let d = manager.accumulatedDose else { return "ждём RareData…" }
        return String(format: "≈ %.3f µSv · поток", d * 1e4)
    }

    private var chargeSubtitle: String {
        if let t = manager.rareUpdatedAt {
            return "RareData · \(timeString(t))"
        }
        return "ждём RareData…"
    }

    private var durationText: String {
        guard let s = manager.duration else { return "—" }
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return "\(h) ч \(m) мин \(sec) с"
    }
}

// MARK: - Компоненты UI

struct MetricCard: View {
    let title: String
    let value: String
    let subtitle: String
    var tint: Color = .accentColor
    var progress: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 21, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let p = progress {
                ProgressView(value: min(max(p, 0), 1)).tint(tint)
            }
            if !subtitle.isEmpty {
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.18), lineWidth: 1))
    }
}

struct SpectrumChart: View {
    let counts: [Int]
    var a0: Double = 0
    var a1: Double = 0
    var a2: Double = 0
    var markerEnergies: [Double] = []

    var body: some View {
        Canvas { ctx, size in
            guard !counts.isEmpty else { return }
            let maxV = max(1, counts.max() ?? 1)
            let n = counts.count
            let w = max(1.0, size.width / CGFloat(n))
            var path = Path()
            for i in 0..<n {
                let v = CGFloat(counts[i])
                let h = sqrt(v / CGFloat(maxV)) * (size.height - 2)
                let x = CGFloat(i) * w
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x, y: size.height - h))
            }
            ctx.stroke(path, with: .color(.accentColor), lineWidth: max(1, w))
            if a1 > 0 {
                for e in markerEnergies {
                    var ch = -1
                    for i in 0..<n {
                        if a0 + a1 * Double(i) + a2 * Double(i) * Double(i) >= e { ch = i; break }
                    }
                    guard ch >= 0 else { continue }
                    let x = (CGFloat(ch) + 0.5) * w
                    var mp = Path()
                    mp.move(to: CGPoint(x: x, y: 0))
                    mp.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(mp, with: .color(.orange.opacity(0.85)), lineWidth: 1)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .clipped()
    }
}
