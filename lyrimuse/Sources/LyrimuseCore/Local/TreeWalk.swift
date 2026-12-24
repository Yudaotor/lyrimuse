import ApplicationServices
import Foundation

/// 在别的 App 的界面树里找一个节点:深度优先、先父后子、兄弟按原顺序,用显式栈,不随树深吃线程栈。
/// 屏幕锁着时 App 的窗口 / 子节点列表里会是 App 元素自己,递归写法会一直往下钻到爆栈,所以每处查找都要限深度。见 07 章决策 243。
public enum TreeWalk {
    /// 界面树最多往下看多少层:实测 Amazon Music 的网页树 13 层。
    public static let maxDepth = 100

    /// 第一个命中的节点。`check` 收到节点和「在不在要找的容器里」(`roots` 用 `inside`),返回这个节点算不算在容器里
    /// (传给它底下的节点)、是不是要找的。最多看 `limit` 个节点(所有 `roots` 合计)、`maxDepth` 层。
    public static func first<Node>(in roots: [Node], inside: Bool = true, limit: Int, maxDepth: Int = TreeWalk.maxDepth,
                                   children: (Node) -> [Node], check: (Node, Bool) -> (inside: Bool, hit: Bool)) -> Node? {
        var stack = roots.reversed().map { (node: $0, depth: 1, inside: inside) }
        var visited = 0
        while visited < limit, let (node, depth, inherited) = stack.popLast() {
            visited += 1
            let result = check(node, inherited)
            if result.hit { return node }
            guard depth < maxDepth else { continue }
            for child in children(node).reversed() { stack.append((child, depth + 1, result.inside)) }
        }
        return nil
    }

    /// 去掉列表里的 `e` 自己。
    public static func dropping(_ e: AXUIElement, from list: [AXUIElement]) -> [AXUIElement] {
        list.contains { CFEqual($0, e) } ? list.filter { !CFEqual($0, e) } : list
    }
}
