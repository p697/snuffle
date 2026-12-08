import Foundation

/// Works out one day's orders from its money split several ways (RevenueCat's revenue chart by country, plan, kind
/// and store): every split gives each part's revenue and order count, and an order sits in one part of each. When
/// exactly one set of orders fits every split, those are the day's orders. RevenueCat has no list of transactions a
/// secret key can read, so this is how the 收入 tab lists them.
enum OrderMatching {
    /// An order, or several with the same parts that cannot be told apart: one key per split, in the splits' order.
    struct Piece: Hashable {
        var keys: [String]
        /// All of its orders together; negative for a refund.
        var amount: Double
        /// Orders it stands for; a refund counts none.
        var count: Int
    }

    /// Orders in a day beyond which no match is tried: the ways to fit them grow too fast.
    static let maxOrders = 8

    /// The orders behind one day's `splits`, or nil when none or several sets fit (or `tries` run out). A day with
    /// only a refund is one piece of no orders and a negative amount; a refund mixed with sales is not worked out.
    static func pieces(_ splits: [[String: RevenueDetail.Slice]], tries: Int = 20_000) -> [Piece]? {
        let parts = splits.map { $0.filter { abs($0.value.revenue) > 0.004 || $0.value.orders != 0 } }
        guard !parts.isEmpty else { return nil }
        let count = parts[0].values.reduce(0) { $0 + $1.orders }
        let total = parts[0].values.reduce(0) { $0 + $1.revenue }
        // Every split adds up to the same day.
        for split in parts {
            guard split.values.reduce(0, { $0 + $1.orders }) == count, abs(split.values.reduce(0, { $0 + $1.revenue }) - total) < 0.011 else { return nil }
        }
        if parts.allSatisfy(\.isEmpty) { return [] }
        // A refund counts no order and takes its money back on the day it happens.
        if parts.contains(where: { $0.values.contains { $0.revenue < -0.004 || $0.orders == 0 } }) {
            guard count == 0, parts.allSatisfy({ $0.count == 1 }) else { return nil }
            return [Piece(keys: parts.map { $0.keys.first! }, amount: rounded(total), count: 0)]
        }
        guard count <= maxOrders else { return nil }
        var search = Search(parts: parts, count: count, tries: tries)
        return search.run()
    }

    static func rounded(_ amount: Double) -> Double { (amount * 100).rounded() / 100 }

    /// Tries every way to hand each split's parts to the orders, the split with the most parts first, and solves each
    /// for the amounts.
    private struct Search {
        let parts: [[String: RevenueDetail.Slice]]
        let count: Int
        /// Splits by how many parts they have, most first.
        let order: [Int]
        /// Inverse of `order`: maps original split index to its position in `order`.
        let inverseOrder: [Int]
        /// Each split's parts sorted, with how many orders each still has to take.
        var remaining: [[(key: String, left: Int)]]
        /// For each split in `order`, the part of each order.
        var assigned: [[String]]
        var triesLeft: Int
        var found: [Piece]?
        var ambiguous = false

        init(parts: [[String: RevenueDetail.Slice]], count: Int, tries: Int) {
            self.parts = parts
            self.count = count
            let sortedOrder = parts.indices.sorted { parts[$0].count > parts[$1].count || (parts[$0].count == parts[$1].count && $0 < $1) }
            order = sortedOrder
            var inv = Array(repeating: 0, count: parts.count)
            for (pos, split) in sortedOrder.enumerated() { inv[split] = pos }
            inverseOrder = inv
            remaining = sortedOrder.map { index in parts[index].sorted { $0.key < $1.key }.map { ($0.key, $0.value.orders) } }
            assigned = sortedOrder.map { _ in [] }
            triesLeft = tries
        }

        mutating func run() -> [Piece]? {
            place(split: 0, at: 0)
            return ambiguous || triesLeft < 0 ? nil : found
        }

        /// Gives order `index` a part of split `split` (in `order`), then the next order or split. Orders whose parts
        /// so far are the same take parts in sorted order, so each set of orders is tried once.
        mutating func place(split: Int, at index: Int) {
            guard !ambiguous, triesLeft >= 0 else { return }
            if split == order.count {
                triesLeft -= 1
                solve()
                return
            }
            if index == count {
                place(split: split + 1, at: 0)
                return
            }
            let floor: String? = index > 0 && (0..<split).allSatisfy({ assigned[$0][index] == assigned[$0][index - 1] }) ? assigned[split][index - 1] : nil
            for slot in remaining[split].indices where remaining[split][slot].left > 0 {
                let key = remaining[split][slot].key
                if let floor, key < floor { continue }
                remaining[split][slot].left -= 1
                assigned[split].append(key)
                place(split: split, at: index + 1)
                assigned[split].removeLast()
                remaining[split][slot].left += 1
                if ambiguous || triesLeft < 0 { return }
            }
        }

        /// The amounts of one way of handing out the parts: orders with the same parts merge into one unknown, and
        /// each part of each split is an equation. Kept when the equations fix every amount and all are positive.
        mutating func solve() {
            // Orders come out grouped: those with the same parts are next to each other.
            var groups: [(keys: [String], count: Int)] = []
            for index in 0..<count {
                let keys = (0..<order.count).map { assigned[$0][index] }
                if groups.last?.keys == keys { groups[groups.count - 1].count += 1 } else { groups.append((keys, 1)) }
            }
            var rows: [[Double]] = []
            for (position, split) in order.enumerated() {
                for (key, slice) in parts[split] {
                    rows.append(groups.map { $0.keys[position] == key ? 1 : 0 } + [slice.revenue])
                }
            }
            guard let amounts = Self.uniqueSolution(rows, unknowns: groups.count) else { return }
            guard amounts.allSatisfy({ $0 > 0.004 }) else { return }
            // Back in the splits' own order.
            let pieces = zip(groups, amounts).map { group, amount in
                Piece(keys: inverseOrder.map { group.keys[$0] }, amount: rounded(amount), count: group.count)
            }
            if let found, found != pieces { ambiguous = true } else { found = pieces }
        }

        /// The one solution of the equations `rows` (coefficients, then the sum), or nil when there is none or more than
        /// one. Sums are cents, so equations that hold to within a cent hold.
        static func uniqueSolution(_ rows: [[Double]], unknowns: Int) -> [Double]? {
            var matrix = rows
            var pivotRow = 0
            var pivots: [Int] = []
            pivots.reserveCapacity(unknowns)
            for column in 0..<unknowns {
                guard pivotRow < matrix.count else { return nil }
                var best = pivotRow
                var bestAbs = abs(matrix[pivotRow][column])
                for candidate in (pivotRow + 1)..<matrix.count {
                    let value = abs(matrix[candidate][column])
                    if value > bestAbs {
                        bestAbs = value
                        best = candidate
                    }
                }
                guard bestAbs > 1e-9 else {
                    // An amount no equation fixes.
                    return nil
                }
                if best != pivotRow { matrix.swapAt(pivotRow, best) }
                let invPivot = 1.0 / matrix[pivotRow][column]
                matrix[pivotRow][column] = 1.0
                for c in (column + 1)...unknowns {
                    matrix[pivotRow][c] *= invPivot
                }
                for row in matrix.indices where row != pivotRow {
                    let factor = matrix[row][column]
                    guard factor != 0 else { continue }
                    matrix[row][column] = 0
                    for c in (column + 1)...unknowns {
                        matrix[row][c] -= factor * matrix[pivotRow][c]
                    }
                }
                pivots.append(pivotRow)
                pivotRow += 1
            }
            // Equations left over must hold too.
            for row in pivotRow..<matrix.count where abs(matrix[row][unknowns]) > 0.011 { return nil }
            return pivots.map { matrix[$0][unknowns] }
        }
    }
}
