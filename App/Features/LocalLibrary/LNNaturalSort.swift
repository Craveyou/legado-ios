import Foundation

/// 自然排序：1 < 2 < 10。
///
/// The previous comparator violated strict weak ordering: digit runs
/// were accumulated into an Int with wrapping overflow (very long
/// numbers wrapped and compared wrong), numerically equal runs with
/// different leading zeros ("a01" vs "a1") compared as equal, and a
/// differing character fell back to a whole-string case-insensitive
/// numeric compare, which can disagree with the chunk-wise result and
/// make sort order depend on input order. This version compares
/// digit runs by (stripped length, digits) with no overflow, compares
/// other characters case-insensitively, and breaks remaining ties
/// deterministically so distinct strings never compare equal.
enum LNNaturalSort {
    static func less(_ a: String, _ b: String) -> Bool {
        compare(a, b) == .orderedAscending
    }

    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        if a == b { return .orderedSame }
        let an = a as NSString, bn = b as NSString
        var i = 0, j = 0
        // First tie-breaker seen (leading zeros / letter case), applied
        // only if everything else compares equal.
        var tieBreak: ComparisonResult = .orderedSame
        while i < an.length && j < bn.length {
            let ca = an.character(at: i)
            let cb = bn.character(at: j)
            if isDigit(ca) && isDigit(cb) {
                let startI = i, startJ = j
                while i < an.length && isDigit(an.character(at: i)) { i += 1 }
                while j < bn.length && isDigit(bn.character(at: j)) { j += 1 }
                let runA = an.substring(with: NSRange(location: startI, length: i - startI))
                let runB = bn.substring(with: NSRange(location: startJ, length: j - startJ))
                let digitsA = String(runA.drop(while: { $0 == "0" }))
                let digitsB = String(runB.drop(while: { $0 == "0" }))
                if digitsA.count != digitsB.count {
                    return digitsA.count < digitsB.count ? .orderedAscending : .orderedDescending
                }
                if digitsA != digitsB {
                    return digitsA < digitsB ? .orderedAscending : .orderedDescending
                }
                if tieBreak == .orderedSame && runA.count != runB.count {
                    // Same value, different leading zeros: fewer zeros first.
                    tieBreak = runA.count < runB.count ? .orderedAscending : .orderedDescending
                }
                continue
            }
            if ca != cb {
                let lowerA = lowercased(ca), lowerB = lowercased(cb)
                if lowerA != lowerB {
                    // Non-ASCII (e.g. Chinese) keeps locale/pinyin order
                    // for the single differing character.
                    if lowerA > 127 && lowerB > 127,
                       let scalarA = UnicodeScalar(lowerA), let scalarB = UnicodeScalar(lowerB) {
                        let order = String(scalarA).localizedStandardCompare(String(scalarB))
                        if order != .orderedSame { return order }
                    } else {
                        return lowerA < lowerB ? .orderedAscending : .orderedDescending
                    }
                }
                if tieBreak == .orderedSame {
                    tieBreak = ca < cb ? .orderedAscending : .orderedDescending
                }
            }
            i += 1
            j += 1
        }
        if i < an.length { return .orderedDescending }
        if j < bn.length { return .orderedAscending }
        if tieBreak != .orderedSame { return tieBreak }
        // Distinct strings that compared equal chunk-wise (should not
        // happen, but keep the ordering total and deterministic).
        return a < b ? .orderedAscending : .orderedDescending
    }

    static func sorted<S: Sequence>(_ seq: S, _ key: (S.Element) -> String) -> [S.Element] {
        seq.sorted { less(key($0), key($1)) }
    }

    private static func isDigit(_ c: unichar) -> Bool { c >= 48 && c <= 57 }

    private static func lowercased(_ c: unichar) -> unichar {
        guard let scalar = UnicodeScalar(c) else { return c }
        let lowered = String(scalar).lowercased()
        guard lowered.unicodeScalars.count == 1, let first = lowered.unicodeScalars.first,
              first.value <= 0xFFFF else { return c }
        return unichar(first.value)
    }
}
