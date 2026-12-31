import Foundation

/// Pure-Foundation background palette extraction (mirrors Android `BackgroundManager.extractThemeColorsFromArgb`).
enum BackgroundThemePalette {
    static let maxColors = 5

    static func extractColors(
        fromRGBA pixels: [UInt8],
        maxColors: Int = BackgroundThemePalette.maxColors
    ) -> [Int] {
        guard pixels.count >= 4, maxColors > 0 else { return [] }

        var counts: [Int: Int] = [:]
        counts.reserveCapacity(256)
        let lastStart = pixels.count - 4
        var i = 0
        while i <= lastStart {
            if pixels[i + 3] >= 128 {
                let r = min(255, (Int(pixels[i]) / 32) * 32 + 16)
                let g = min(255, (Int(pixels[i + 1]) / 32) * 32 + 16)
                let b = min(255, (Int(pixels[i + 2]) / 32) * 32 + 16)
                let key = (0xFF << 24) | (r << 16) | (g << 8) | b
                counts[key, default: 0] += 1
            }
            i += 4
        }

        struct Candidate {
            let key: Int
            let h: Double
            let s: Double
            let v: Double
            let count: Int
        }

        var candidates: [Candidate] = []
        candidates.reserveCapacity(counts.count)
        for (key, count) in counts {
            let r = (key >> 16) & 0xFF
            let g = (key >> 8) & 0xFF
            let b = key & 0xFF
            let hsv = rgbToHsv(r: r, g: g, b: b)
            guard hsv.s > 0.15, hsv.v > 0.20, hsv.v < 0.95 else { continue }
            candidates.append(
                Candidate(
                    key: key,
                    h: hsv.h,
                    s: min(max(hsv.s, 0.35), 0.75),
                    v: min(max(hsv.v, 0.45), 0.85),
                    count: count
                )
            )
        }
        guard !candidates.isEmpty else { return [] }

        candidates.sort {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.key < $1.key
        }

        var selected: [Candidate] = []
        selected.reserveCapacity(maxColors)
        for cand in candidates {
            if selected.count >= maxColors { break }
            let distinct = selected.allSatisfy { picked in
                hueDistance(cand.h, picked.h) >= 28.0 ||
                    (abs(cand.s - picked.s) + abs(cand.v - picked.v)) >= 0.30
            }
            if distinct { selected.append(cand) }
        }

        let fallbackTarget = min(3, maxColors)
        if selected.count < fallbackTarget {
            for cand in candidates {
                if selected.count >= fallbackTarget { break }
                let distinct = selected.allSatisfy { picked in
                    hueDistance(cand.h, picked.h) >= 14.0 ||
                        abs(cand.v - picked.v) >= 0.15 ||
                        abs(cand.s - picked.s) >= 0.18
                }
                if distinct { selected.append(cand) }
            }
        }

        var result: [Int] = []
        var seen: Set<Int> = []
        for cand in selected {
            let argb = hsvToArgb(h: cand.h, s: cand.s, v: cand.v)
            if seen.insert(argb).inserted {
                result.append(argb)
            }
        }
        return result
    }

    static func rgbComponents(of argb: Int) -> (r: Double, g: Double, b: Double) {
        let r = Double((argb >> 16) & 0xFF) / 255.0
        let g = Double((argb >> 8) & 0xFF) / 255.0
        let b = Double(argb & 0xFF) / 255.0
        return (r, g, b)
    }

    private static func hueDistance(_ h1: Double, _ h2: Double) -> Double {
        let diff = abs(h1 - h2).truncatingRemainder(dividingBy: 360.0)
        return min(diff, 360.0 - diff)
    }

    private static func rgbToHsv(r rInt: Int, g gInt: Int, b bInt: Int) -> (h: Double, s: Double, v: Double) {
        let r = Double(rInt) / 255.0
        let g = Double(gInt) / 255.0
        let b = Double(bInt) / 255.0
        let maxVal = max(r, g, b)
        let minVal = min(r, g, b)
        let delta = maxVal - minVal
        var h = 0.0
        if delta != 0.0 {
            if maxVal == r {
                h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxVal == g {
                h = 60.0 * (((b - r) / delta) + 2.0)
            } else {
                h = 60.0 * (((r - g) / delta) + 4.0)
            }
            if h < 0.0 { h += 360.0 }
        }
        let s = maxVal == 0.0 ? 0.0 : delta / maxVal
        return (h, s, maxVal)
    }

    private static func hsvToArgb(h hRaw: Double, s: Double, v: Double) -> Int {
        var h = hRaw.truncatingRemainder(dividingBy: 360.0)
        if h < 0.0 { h += 360.0 }
        let c = v * s
        let x = c * (1.0 - abs((h / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = v - c
        let rf: Double
        let gf: Double
        let bf: Double
        if h < 60.0 {
            (rf, gf, bf) = (c, x, 0.0)
        } else if h < 120.0 {
            (rf, gf, bf) = (x, c, 0.0)
        } else if h < 180.0 {
            (rf, gf, bf) = (0.0, c, x)
        } else if h < 240.0 {
            (rf, gf, bf) = (0.0, x, c)
        } else if h < 300.0 {
            (rf, gf, bf) = (x, 0.0, c)
        } else {
            (rf, gf, bf) = (c, 0.0, x)
        }
        let r = min(255, max(0, Int((rf + m) * 255.0 + 0.5)))
        let g = min(255, max(0, Int((gf + m) * 255.0 + 0.5)))
        let b = min(255, max(0, Int((bf + m) * 255.0 + 0.5)))
        return (0xFF << 24) | (r << 16) | (g << 8) | b
    }
}
