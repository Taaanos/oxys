import AppKit
import Canvas
import Commands
import Library
import SwiftUI

/// Dedicated app-wide Light Table window (B-50, ADR-024).
struct LightTableWindowView: View {
    let model: LightTableModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color(white: LoupeView.canvasGray)

            if model.previewItemID != nil {
                LightTablePreviewView(model: model)
            } else {
                LightTableGridView(model: model)
                if model.isEmpty {
                    ContentUnavailableView {
                        Label("Light Table is Empty", systemImage: "rectangle.3.group")
                    } description: {
                        let toggleHint = model.fallbackCommands.keyText("cull.toggleLightTable")
                        let keyPhrase = toggleHint.isEmpty ? "the Light Table shortcut" : toggleHint
                        Text("Press \(keyPhrase) in Grid, Loupe, or Compare, or drag photos and videos here to build a sequence.")
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                }
            }
        }
        .overlay { HUDView(hud: .shared) }
        .overlay {
            if model.showEditorChooser {
                LightTableEditorChooserView(model: model)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if model.extract.isShowing {
                ExtractPlate(job: model.extract)
                    .padding(.leading, 12)
                    .padding(.bottom, 16)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: model.extract.isShowing)
        .toolbar(id: "oxys.lightTable") {
            LightTableToolbar(model: model)
        }
        .background(LightTableWindowAccessor(model: model))
        .navigationTitle("Light Table")
        .navigationSubtitle(subtitle)
        .focusedSceneValue(\.activeLightTable, model)
    }

    private var subtitle: String {
        guard !model.isEmpty else { return "" }
        var parts = [model.count == 1 ? "1 item" : "\(model.count.formatted()) items"]
        if !model.state.selectedIDs.isEmpty && model.previewItemID == nil {
            parts.append("\(model.state.selectedIDs.count.formatted()) selected")
        }
        parts.append(Self.sortTitle(model.state.sort))
        return parts.joined(separator: " · ")
    }

    static func sortTitle(_ sort: LightTableSort) -> String {
        let base: String = switch sort.field {
        case .custom: "Custom Order"
        case .captureTime: "Capture Time"
        case .filename: "Filename"
        case .rating: "Rating"
        case .colorLabel: "Color Label"
        }
        guard !sort.isCustom else { return base }
        return "\(base) (\(sort.direction == .ascending ? "↑" : "↓"))"
    }
}

private struct LightTableToolbar: CustomizableToolbarContent {
    let model: LightTableModel

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "columns", placement: .principal) {
            Picker("Columns", selection: Binding(
                get: { model.state.columns },
                set: { model.setColumns($0) }
            )) {
                Text("1").tag(LightTableColumns.one)
                Text("2").tag(LightTableColumns.two)
                Text("3").tag(LightTableColumns.three)
                Text("Auto").tag(LightTableColumns.auto)
            }
            .pickerStyle(.segmented)
            .help("Layout columns: 1 (⌘1), 2 (⌘2), 3 (⌘3), Auto (⌘0)")
            .accessibilityLabel("Light Table columns")
            .disabled(model.previewItemID != nil)
        }
        ToolbarSpacer(.flexible)
        ToolbarItem(id: "sort") {
            Menu {
                sortButton("Custom Order", field: .custom)
                Divider()
                sortButton("Capture Time", field: .captureTime)
                sortButton("Filename", field: .filename)
                sortButton("Rating", field: .rating)
                sortButton("Color Label", field: .colorLabel)
                if !model.state.sort.isCustom {
                    Divider()
                    Button {
                        model.setSort(LightTableSort(field: model.state.sort.field, direction: .ascending))
                    } label: {
                        if model.state.sort.direction == .ascending {
                            Label("Ascending", systemImage: "checkmark")
                        } else {
                            Text("Ascending")
                        }
                    }
                    Button {
                        model.setSort(LightTableSort(field: model.state.sort.field, direction: .descending))
                    } label: {
                        if model.state.sort.direction == .descending {
                            Label("Descending", systemImage: "checkmark")
                        } else {
                            Text("Descending")
                        }
                    }
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .help("Sort Light Table display order")
            .accessibilityLabel("Sort Light Table")
            .disabled(model.isEmpty)
        }
        ToolbarItem(id: "preview") {
            Toggle(
                "Preview",
                systemImage: model.previewItemID != nil ? "eye.fill" : "eye",
                isOn: Binding(
                    get: { model.previewItemID != nil },
                    set: { on in
                        if on { model.openPreview() } else { model.closePreview() }
                    }
                )
            )
            .toggleStyle(.button)
            .help("Sequence preview (Space)")
            .disabled(model.isEmpty)
        }
        ToolbarItem(id: "export") {
            Button {
                model.exportSequence()
            } label: {
                Label("Export", systemImage: "square.and.arrow.down")
            }
            .help("Export sequence (⇧⌘E)")
            .disabled(model.isEmpty || model.extract.isRunning)
        }
        ToolbarItem(id: "clear") {
            Button {
                model.requestClear()
            } label: {
                Label("Clear", systemImage: "trash")
            }
            .help("Clear Light Table (keeps files on disk)")
            .disabled(model.isEmpty)
        }
    }

    @ViewBuilder
    private func sortButton(_ title: String, field: LightTableSortField) -> some View {
        Button {
            let direction = model.state.sort.field == field ? model.state.sort.direction : .ascending
            model.setSort(LightTableSort(field: field, direction: direction))
        } label: {
            if model.state.sort.field == field {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

private struct LightTableEditorChooserView: View {
    let model: LightTableModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let editors = model.editors.editors
        GlassEffectContainer {
            ZStack {
                Color.black.opacity(0.35)
                    .contentShape(Rectangle())
                    .onTapGesture { model.closeEditorChooser() }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Edit In").font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(Array(editors.enumerated()), id: \.element.id) { index, editor in
                        let installed = model.editors.isInstalled(editor)
                        HStack {
                            Text(index < 9 ? "\(index + 1)" : "").foregroundStyle(.secondary).frame(width: 16)
                            Text(editor.name)
                            if editor.id == model.editors.defaultEditor?.id { Text("Default").foregroundStyle(.secondary) }
                            Spacer()
                            if !installed { Text("Not Installed").foregroundStyle(.secondary) }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(index == model.editorChooserIndex ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .opacity(installed ? 1 : 0.5)
                        .contentShape(Rectangle())
                        .onTapGesture { model.chooseEditor(at: index) }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(installed ? editor.name : "\(editor.name), not installed")
                        .accessibilityAddTraits(index == model.editorChooserIndex ? .isSelected : [])
                    }
                    Text("↑ ↓ and Return, or a number. Esc closes.").font(.callout).foregroundStyle(.secondary).padding(.top, 6)
                }
                .padding(16)
                .frame(width: 340)
                .glassEffect(.regular, in: .rect(cornerRadius: 12))
                .glassEffectTransition(reduceMotion ? .identity : .materialize)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
            }
        }
    }
}

private struct LightTableWindowAccessor: NSViewRepresentable {
    let model: LightTableModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        view.onWindow = { window in
            context.coordinator.attach(window)
        }
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        view.onWindow = { window in
            context.coordinator.attach(window)
        }
        if let window = view.window {
            context.coordinator.attach(window)
        }
    }

    static func dismantleNSView(_ view: HostView, coordinator: Coordinator) {
        view.onWindow = nil
        coordinator.detach()
    }

    @MainActor
    final class HostView: NSView {
        var onWindow: (@MainActor (NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindow?(window)
            }
        }
    }

    @MainActor
    final class Coordinator {
        let model: LightTableModel
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(model: LightTableModel) {
            self.model = model
        }

        func attach(_ window: NSWindow) {
            if self.window === window {
                if model.attachedWindow !== window {
                    model.attachWindow(window)
                }
                return
            }
            detach()
            self.window = window
            model.attachWindow(window)
            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.windowWillClose() }
            })
            observers.append(center.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    if self.model.attachedWindow !== window {
                        self.model.attachWindow(window)
                    } else {
                        self.model.reconcileAvailability()
                    }
                }
            })
            observers.append(center.addObserver(
                forName: NSWindow.didBecomeMainNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    if self.model.attachedWindow !== window {
                        self.model.attachWindow(window)
                    } else {
                        self.model.reconcileAvailability()
                    }
                }
            })
        }

        func detach() {
            let center = NotificationCenter.default
            for observer in observers {
                center.removeObserver(observer)
            }
            observers.removeAll()
            window = nil
        }
    }
}
