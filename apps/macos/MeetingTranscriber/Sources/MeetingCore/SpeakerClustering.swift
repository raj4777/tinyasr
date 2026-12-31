import Accelerate
import Foundation

/// Average-linkage clustering of unit-length voice embeddings.
public enum SpeakerClustering {
    /// Mean cosine similarity above which two groups count as one voice.
    public static let sameVoice: Float = 0.35

    /// Returns one label per embedding, numbered from 0 in order of first appearance.
    public static func cluster(_ embeddings: [[Float]], seconds: [Float], expected: Int?, sameVoice: Float = sameVoice) -> [Int] {
        let n = embeddings.count
        guard n > 1, let dim = embeddings.first?.count else { return [Int](repeating: 0, count: n) }
        let flat = embeddings.flatMap { $0 }
        var transposed = [Float](repeating: 0, count: flat.count)
        vDSP_mtrans(flat, 1, &transposed, 1, vDSP_Length(dim), vDSP_Length(n))
        var sim = [Float](repeating: 0, count: n * n)
        vDSP_mmul(flat, 1, transposed, 1, &sim, 1, vDSP_Length(n), vDSP_Length(n), vDSP_Length(dim))

        var owner = Array(0..<n)
        var alive = [Bool](repeating: true, count: n)
        var weight = seconds
        var count = n
        // Best partner per row, so each merge scans n rows instead of n * n pairs.
        var partner = [Int](repeating: -1, count: n)
        func refresh(_ i: Int) {
            var best = -Float.greatestFiniteMagnitude
            partner[i] = -1
            for j in 0..<n where alive[j] && j != i && sim[i * n + j] > best {
                best = sim[i * n + j]
                partner[i] = j
            }
        }
        for i in 0..<n { refresh(i) }

        func merge(_ a: Int, _ b: Int) {
            let total = weight[a] + weight[b]
            for j in 0..<n where alive[j] && j != a && j != b {
                let s = (sim[a * n + j] * weight[a] + sim[b * n + j] * weight[b]) / total
                sim[a * n + j] = s
                sim[j * n + a] = s
            }
            weight[a] = total
            alive[b] = false
            count -= 1
            for i in 0..<n where owner[i] == b { owner[i] = a }
            refresh(a)
            for j in 0..<n where alive[j] && j != a {
                if partner[j] == a || partner[j] == b {
                    refresh(j)
                } else if partner[j] < 0 || sim[j * n + a] > sim[j * n + partner[j]] {
                    partner[j] = a
                }
            }
        }

        let target = expected.map { max(1, $0) }
        while count > (target ?? 1) {
            var a = -1
            for i in 0..<n where alive[i] && partner[i] >= 0 {
                if a < 0 || sim[i * n + partner[i]] > sim[a * n + partner[a]] { a = i }
            }
            guard a >= 0 else { break }
            if sim[a * n + partner[a]] < sameVoice { break }
            merge(a, partner[a])
        }
        // A second or two of odd audio (a cough, a laugh) is not a new participant. Hand such
        // scraps to the closest voice, smallest first, before forcing real voices together.
        let floor = min(10, max(1.5, seconds.reduce(0, +) * 0.04))
        while count > 1, let small = (0..<n).filter({ alive[$0] }).min(by: { weight[$0] < weight[$1] }) {
            guard weight[small] < floor || count > (target ?? .max), partner[small] >= 0 else { break }
            if let target, count <= target { break }
            merge(partner[small], small)
        }

        var order: [Int: Int] = [:]
        return owner.map { c in
            if let known = order[c] { return known }
            order[c] = order.count
            return order[c]!
        }
    }
}
