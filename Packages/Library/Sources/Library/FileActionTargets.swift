import Foundation

/// Active UI scope that determines which photos a file action targets (B-38).
public enum FileActionScope: Sendable, Equatable {
    case grid
    case loupe(filmStripVisible: Bool)
    case compare(activeURL: URL?)
}

/// Pure target resolution, drag-target, and accessibility helpers for mode-scoped file actions (B-38).
public enum FileActionTargets: Sendable {
    /// Resolves which photo URLs a file action targets in `scope`, keeping Grid and Loupe selections isolated.
    public static func resolve(
        scope: FileActionScope,
        currentURL: URL?,
        gridTargets: [URL],
        loupeSelection: Selection,
        visible: [Photo]
    ) -> [URL] {
        switch scope {
        case .grid:
            return gridTargets
        case .loupe(filmStripVisible: true):
            if !loupeSelection.isEmpty {
                let selected = visible.filter { loupeSelection.contains($0.url) }.map(\.url)
                if !selected.isEmpty { return selected }
            }
            return currentURL.map { [$0] } ?? []
        case .loupe(filmStripVisible: false):
            return currentURL.map { [$0] } ?? []
        case .compare(activeURL: let activeURL):
            return (activeURL ?? currentURL).map { [$0] } ?? []
        }
    }

    /// Resolves drag targets from `anchorURL`, dragging the whole selection only when `anchorURL` is part of it.
    public static func dragTargets(anchorURL: URL, selection: Selection, visible: [Photo]) -> [URL] {
        guard selection.contains(anchorURL) else { return [anchorURL] }
        let selected = visible.filter { selection.contains($0.url) }.map(\.url)
        return selected.isEmpty ? [anchorURL] : selected
    }

    /// Formats the VoiceOver accessibility label for a Film Strip thumbnail cell.
    public static func filmStripAccessibilityLabel(base: String, isCurrent: Bool, isSelected: Bool) -> String {
        switch (isCurrent, isSelected) {
        case (true, true): "\(base), current photo, selected"
        case (true, false): "\(base), current photo"
        case (false, true): "\(base), selected"
        case (false, false): base
        }
    }
}
