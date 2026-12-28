import Foundation

enum OutputSubsets {
    /// Every non-empty subset, largest first. Same-size subsets keep the
    /// original order and drop later speakers before earlier ones.
    static func largestFirst<T>(_ items: [T]) -> [[T]] {
        guard !items.isEmpty else { return [] }
        var result: [[T]] = []
        for size in stride(from: items.count, through: 1, by: -1) {
            result.append(contentsOf: combinations(items, size: size))
        }
        return result
    }

    private static func combinations<T>(_ items: [T], size: Int) -> [[T]] {
        guard size > 0, size <= items.count else { return size == 0 ? [[]] : [] }
        if size == items.count { return [items] }
        var result: [[T]] = []
        func walk(start: Int, chosen: [T]) {
            if chosen.count == size {
                result.append(chosen)
                return
            }
            let remaining = size - chosen.count
            guard start <= items.count - remaining else { return }
            for index in start...(items.count - remaining) {
                walk(start: index + 1, chosen: chosen + [items[index]])
            }
        }
        walk(start: 0, chosen: [])
        return result
    }
}
