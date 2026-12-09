import AppKit
import Canvas
import SwiftUI

/// The empty, loading, and error states shown when no photos are on screen.
/// Uses standard macOS window background (never Liquid Glass, per D-00) and keeps `LaunchMetrics.reportFirstWindow()`.
struct EmptyStateView: View {
    enum Kind: Equatable {
        case welcome(keyHint: String)
        case restorePrompt(folderCount: Int, summary: String)
        case opening
        case empty(hasSubfolderPhotos: Bool)
        case failed(reason: String)
    }

    let kind: Kind
    let openFolder: () -> Void
    var chooseSubfolders: (() -> Void)? = nil
    var restoreSession: (() -> Void)? = nil
    var startFresh: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
            FirstDrawReporter()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            switch kind {
            case .welcome(let keyHint):
                VStack(spacing: 16) {
                    ContentUnavailableView {
                        Label("Open a Folder of Photos", systemImage: "photo.on.rectangle.angled")
                    } description: {
                        Text(keyHint.isEmpty
                             ? "Drop a folder here or choose File > Open…"
                             : "Drop a folder here or press \(keyHint).")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Button("Open Folder…", action: openFolder)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                .padding(24)

            case .restorePrompt(let folderCount, let summary):
                VStack(spacing: 16) {
                    ContentUnavailableView {
                        Label("Restore Previous Session?", systemImage: "rectangle.stack")
                    } description: {
                        Text(summary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        Button("Start Fresh") {
                            startFresh?()
                        }
                        .controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                        Button("Restore Session (\(folderCount.formatted()) \(folderCount == 1 ? "folder" : "folders"))") {
                            restoreSession?()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(24)

            case .opening:
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("Opening folder…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)

            case .empty(let hasSubfolderPhotos):
                VStack(spacing: 16) {
                    ContentUnavailableView {
                        Label("No Photos in This Folder", systemImage: "folder")
                    } description: {
                        Text(hasSubfolderPhotos
                             ? "This folder doesn’t directly contain any supported photos, but its subfolders do. Open a subfolder to view them."
                             : "Choose a folder containing supported RAW, JPEG, HEIC, or TIFF files.")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        if hasSubfolderPhotos, let chooseSubfolders {
                            Button("Choose Subfolders…", action: chooseSubfolders)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                        }
                        Button("Open Another Folder…", action: openFolder)
                            .controlSize(.large)
                    }
                }
                .padding(24)

            case .failed(let reason):
                VStack(spacing: 16) {
                    ContentUnavailableView {
                        Label("Can’t Open This Folder", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(reason)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Button("Open Another Folder…", action: openFolder)
                        .controlSize(.large)
                }
                .padding(24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown over Grid or Loupe when an active filter matches no photos.
struct EmptyFilterView: View {
    let summary: String
    let clearFilter: () -> Void

    var body: some View {
        ZStack {
            Color(white: LoupeView.canvasGray)
                .ignoresSafeArea()
            VStack(spacing: 16) {
                ContentUnavailableView {
                    Label("No Matching Photos", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No photos match the current filter (\(summary)).")
                }
                .fixedSize(horizontal: false, vertical: true)
                Button("Clear Filter", action: clearFilter)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

/// Reports the first window draw for `LaunchMetrics` (`OXYS_REPORT_LAUNCH`).
private struct FirstDrawReporter: NSViewRepresentable {
    func makeNSView(context: Context) -> FirstDrawNSView { FirstDrawNSView() }
    func updateNSView(_ nsView: FirstDrawNSView, context: Context) {}

    final class FirstDrawNSView: NSView {
        private var reportedFirstDraw = false

        override func draw(_ dirtyRect: NSRect) {
            if !reportedFirstDraw {
                reportedFirstDraw = true
                LaunchMetrics.reportFirstWindow()
            }
        }
    }
}
