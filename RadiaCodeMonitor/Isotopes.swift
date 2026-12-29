import Foundation

/// Строка (линия) в базе изотопов RadiaCode.
/// Формат CSV: `название;цепочка;энергия_кэВ;интенсивность_%;флаг`.
/// Флаг & 4 != 0 — основная (идентификационная) линия, иначе — дополнительная/X-ray.
struct IsotopeLine: Identifiable {
    let id = UUID()
    let isotope: String
    let chain: String
    let energy: Float
    let intensity: Float
    let kind: Int

    var isMain: Bool { (kind & 4) != 0 }
}

struct Isotope: Identifiable {
    var id: String { name }
    let name: String
    let chain: String
    let lines: [IsotopeLine]
}

struct SpectrumPeak: Identifiable {
    let id = UUID()
    let channel: Int
    let energy: Double
    let excess: Double
    let candidates: [String]
}

enum IsotopeDB {
    /// База изотопов из приложения RadiaCode (файл `Isotopes_10x.csv` из Models/41E14C2E.bin).
    static func load() -> [Isotope] {
        guard let url = Bundle.main.url(forResource: "Isotopes_10x", withExtension: "csv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        return parse(text: text)
    }

    static func parse(text: String) -> [Isotope] {
        var linesByIso: [String: [IsotopeLine]] = [:]
        var chainByIso: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { continue }
            let f = s.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5, !f[0].isEmpty,
                  let energy = Float(f[2]), let intensity = Float(f[3]), let kind = Int(f[4]) else { continue }
            let iso = f[0]
            let chain = f[1]
            if !chain.isEmpty { chainByIso[iso] = chain }
            linesByIso[iso, default: []].append(
                IsotopeLine(isotope: iso, chain: chain, energy: energy, intensity: intensity, kind: kind)
            )
        }
        var out: [Isotope] = []
        for (name, lines) in linesByIso {
            out.append(Isotope(name: name,
                               chain: chainByIso[name] ?? "",
                               lines: lines.sorted { $0.energy < $1.energy }))
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Простой автопоиск пиков в спектре и сопоставление с линиями базы
    /// (допуск ±max(12 кэВ, 8 % от энергии) — грубая оценка разрешения CsI(Tl)).
    static func findPeaks(counts: [Int], a0: Double, a1: Double, a2: Double,
                          isotopes: [Isotope]) -> [SpectrumPeak] {
        let n = counts.count
        guard n > 60, a1 > 0 else { return [] }
        let w = 5
        var sm = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let lo = max(0, i - w), hi = min(n, i + w + 1)
            var sum = 0.0
            for j in lo..<hi { sum += Double(counts[j]) }
            sm[i] = sum / Double(hi - lo)
        }
        var peaks: [(Double, Int)] = []
        for i in 6..<(n - 6) {
            var isMax = true
            for j in (i - 3)...(i + 3) where j != i {
                if sm[j] > sm[i] { isMax = false; break }
            }
            if !isMax { continue }
            var side: [Double] = []
            let lo = max(0, i - 25), hiL = i - 5
            if hiL > lo { for j in lo..<hiL { side.append(sm[j]) } }
            let loR = i + 6, hiR = min(n, i + 26)
            if hiR > loR { for j in loR..<hiR { side.append(sm[j]) } }
            guard let base = side.min() else { continue }
            let excess = sm[i] - base
            if excess > 3.0 * sqrt(max(base, 1.0)) {
                peaks.append((excess, i))
            }
        }
        peaks.sort { $0.0 > $1.0 }
        var out: [SpectrumPeak] = []
        for (excess, ch) in peaks.prefix(10) {
            let E = a0 + a1 * Double(ch) + a2 * Double(ch) * Double(ch)
            let tol = max(12.0, E * 0.08)
            var cand: [String] = []
            for iso in isotopes {
                for l in iso.lines where abs(Double(l.energy) - E) <= tol {
                    let suffix = l.isMain ? "" : " (доп.)"
                    cand.append(String(format: "%@ %.1f кэВ%@", iso.name, l.energy, suffix))
                }
            }
            out.append(SpectrumPeak(channel: ch, energy: E, excess: excess,
                                    candidates: Array(cand.prefix(6))))
        }
        return out
    }
}
