// Keep node internals and editing callbacks inside the portable core.
import Foundation

extension Runtime {
    package var editingPath: String? { focusedFieldPath }

    package func editorFrame(for path: String) -> CGRect? {
        textFieldRegions.first(where: { $0.path == path })?.rect
    }
}

extension RenderNode {

    /// The benchmark host locates the drawn button and its accessibility frame.
    package func firstText(where matches: (String) -> Bool) -> (text: String, frame: CGRect)? {
        if case .text(let value) = kind, matches(value) { return (value, frame) }
        for child in children {
            if let match = child.firstText(where: matches) { return match }
        }
        return nil
    }

    package func treeDescription(depth: Int = 0) -> String {
        var line = String(repeating: " ", count: depth * 2) + String(describing: kind).prefix(60)
        line += " f=\(Int(frame.origin.x)),\(Int(frame.origin.y)) \(Int(frame.size.width))x\(Int(frame.size.height))"
        if depth < 4 {
            for child in children.prefix(6) {
                line += "\n" + child.treeDescription(depth: depth + 1)
            }
        }
        return line
    }
}
