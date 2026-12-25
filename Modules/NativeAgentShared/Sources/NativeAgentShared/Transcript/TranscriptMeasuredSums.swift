import CoreGraphics
// Blueprint: | `TranscriptMeasuredSums.swift` | Running sums of the paragraph heights measured so far and the lines they stand for: a height learned, a paragraph added and a sum read each cost the logarithm of the conversation, never its length |

struct TranscriptMeasuredSums {
    struct Sum {
        var height: CGFloat = 0
        var lines = 0

        static func += (sum: inout Sum, more: Sum) {
            sum.height += more.height
            sum.lines += more.lines
        }
    }

    private var nodes: [Sum] = []

    mutating func append(_ value: Sum) {
        let node = nodes.count + 1, floor = node - (node & -node)
        var sum = value, child = nodes.count
        while child > floor {
            sum += nodes[child - 1]
            child -= child & -child
        }
        nodes.append(sum)
    }

    mutating func add(_ value: Sum, at position: Int) {
        var node = position + 1
        while node <= nodes.count {
            nodes[node - 1] += value
            node += node & -node
        }
    }

    mutating func cut(to count: Int) {
        if count < nodes.count { nodes.removeSubrange(count...) }
    }

    mutating func clear() { nodes = Array(repeating: Sum(), count: nodes.count) }

    func first(_ count: Int) -> Sum {
        var sum = Sum(), node = count
        while node > 0 {
            sum += nodes[node - 1]
            node -= node & -node
        }
        return sum
    }
}
