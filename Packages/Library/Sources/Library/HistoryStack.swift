import Foundation

/// Bounded undo/redo stack shared by `UndoStack` and `LightTableUndoStack`.
struct HistoryStack<Step: Sendable>: Sendable {
    let limit: Int
    private(set) var undoSteps: [Step] = []
    private(set) var redoSteps: [Step] = []

    init(limit: Int) {
        self.limit = max(limit, 1)
    }

    var canUndo: Bool { !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }

    mutating func record(_ step: Step) {
        undoSteps.append(step)
        if undoSteps.count > limit {
            undoSteps.removeFirst(undoSteps.count - limit)
        }
        redoSteps.removeAll()
    }

    mutating func popUndo() -> Step? {
        guard let step = undoSteps.popLast() else { return nil }
        redoSteps.append(step)
        return step
    }

    mutating func popRedo() -> Step? {
        guard let step = redoSteps.popLast() else { return nil }
        undoSteps.append(step)
        return step
    }

    mutating func removeAll() {
        undoSteps.removeAll()
        redoSteps.removeAll()
    }

    mutating func mapSteps(_ transform: (Step) -> Step) {
        undoSteps = undoSteps.map(transform)
        redoSteps = redoSteps.map(transform)
    }
}

extension HistoryStack: Equatable where Step: Equatable {}
