import AppKit
import Canvas
import Commands
import Imaging
import Library
import Metadata

extension SessionModel {
    func registerCommands() {
        commands.register("file.open") { [unowned self] _ in chooseFolder() }
        commands.register("file.openInNewTab") { [unowned self] _ in
            guard let url = store.chooseFolderURL(prompt: "Open in New Tab") else { return }
            store.openInNewTab(OpenTarget(folder: url), relativeTo: attachedWindow)
        }
        commands.register("file.openInNewWindow") { [unowned self] _ in
            guard let url = store.chooseFolderURL(prompt: "Open in New Window") else { return }
            store.openInNewWindow(OpenTarget(folder: url))
        }
        commands.register("file.addFolder", isAvailable: { [unowned self] in folder.content == .photos }) { [unowned self] _ in
            guard let url = store.chooseFolderURL(prompt: "Add Folder", message: "Choose a folder to add to this view") else { return }
            addFolder(url)
        }
        commands.register("file.reload") { [unowned self] _ in
            similarity.exit()
            folder.reload()
        }
        commands.register("file.saveDecisions", isAvailable: { [unowned self] in
            SessionCommandRules.canSaveDecisions(unsavedCount: folder.unsavedCount)
        }) { [unowned self] _ in
            Task { _ = await saveDecisionsElsewhere() }
        }

        for (id, step) in [("nav.next", FolderModel.Step.next), ("nav.previous", .previous),
                           ("nav.first", .first), ("nav.last", .last)] {
            commands.register(CommandID(rawValue: id)) { [unowned self] _ in
                switch commands.mode {
                case .grid: grid.step(step)
                case .loupe: loupe.navigate(step, folder: folder)
                case .compare: compare.step(step)
                }
            }
        }
        commands.register("nav.up") { [unowned self] _ in grid.move(.up) }
        commands.register("nav.down") { [unowned self] _ in grid.move(.down) }
        for (id, direction) in [("nav.burstNext", GroupStepDirection.next), ("nav.burstPrevious", .previous)] {
            let step = direction == .next ? 1 : -1
            commands.register(
                CommandID(rawValue: id),
                isAvailable: { [unowned self] in
                    SessionCommandRules.canStepGroup(
                        isSimilarityActive: folder.isSimilarityActive,
                        hasSimilarityGroups: !(folder.activeSimilarityGroups ?? []).isEmpty,
                        isBurstGroupingEnabled: folder.isBurstGroupingEnabled,
                        isSortedByCaptureTime: folder.filter.sortKey == .captureTime
                    )
                },
                title: { [unowned self] in
                    SessionCommandRules.groupStepTitle(direction: direction, isSimilarityActive: folder.isSimilarityActive)
                }
            ) { [unowned self] _ in
                switch commands.mode {
                case .grid:
                    if folder.isSimilarityActive {
                        folder.moveSimilarityGroup(direction: step)
                    } else {
                        folder.moveBurstInGrid(direction: step)
                    }
                case .loupe: loupe.navigateBurst(direction: step, folder: folder)
                case .compare: compare.stepBurst(direction: step)
                }
            }
        }
        commands.register("view.burstGrouping", isOn: { [unowned self] in folder.isBurstGroupingEnabled }) { [unowned self] _ in
            let next = BurstSettings.toggle()
            folder.stackRule = next
            if commands.mode == .grid { folder.normalizeForGridEntry() }
            let phrase = next.isEnabled ? "Stacking on (\(next.title))" : "Stacking off"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register("view.stackingOptions") { [unowned self] _ in
            showStackingPopover.toggle()
        }
        commands.register(
            "view.burstCollapseAll",
            isAvailable: { [unowned self] in
                SessionCommandRules.canCollapseAllStacks(
                    canCollapseBursts: folder.canCollapseBursts,
                    hasVisibleBursts: !folder.visibleBurstIDs.isEmpty
                )
            },
            title: { [unowned self] in
                SessionCommandRules.collapseAllStacksTitle(allCollapsed: folder.areAllBurstsCollapsed)
            }
        ) { [unowned self] _ in
            let next = folder.toggleAllBursts()
            BurstSettings.setDefaultExpansionMode(next)
            let phrase = next == .collapsed ? "Collapsed all stacks" : "Expanded all stacks"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register(
            "cull.rejectBurstRest",
            isAvailable: { [unowned self] in
                SessionCommandRules.canRejectRest(
                    isSimilarityActive: folder.isSimilarityActive,
                    hasActiveSimilarityGroup: folder.hasActiveSimilarityGroup(for: burstKeepTargets),
                    hasBurstMember: burstKeepTargets.contains { folder.burstMember(for: $0) != nil }
                )
            },
            title: { [unowned self] in
                SessionCommandRules.rejectRestTitle(isSimilarityActive: folder.isSimilarityActive)
            }
        ) { [unowned self] _ in
            if folder.isSimilarityActive {
                performSimilaritySiblingAction(.reject)
                return
            }
            rejectRestOfBurst()
        }
        commands.register("cull.clearGroupStars", isAvailable: { [unowned self] in
            SessionCommandRules.canRunSimilaritySiblingAction(
                isSimilarityActive: folder.isSimilarityActive,
                hasActiveSimilarityGroup: folder.hasActiveSimilarityGroup(for: burstKeepTargets)
            )
        }) { [unowned self] _ in
            performSimilaritySiblingAction(.clearStars)
        }
        commands.register("cull.demoteGroupStars", isAvailable: { [unowned self] in
            SessionCommandRules.canRunSimilaritySiblingAction(
                isSimilarityActive: folder.isSimilarityActive,
                hasActiveSimilarityGroup: folder.hasActiveSimilarityGroup(for: burstKeepTargets)
            )
        }) { [unowned self] _ in
            performSimilaritySiblingAction(.demoteOneStar)
        }
        registerSelection()
        commands.register("file.reveal", isAvailable: { [unowned self] in !fileActionTargets.isEmpty }) { [unowned self] _ in
            let urls = folder.revealURLs(for: fileActionTargets)
            NSWorkspace.shared.activateFileViewerSelecting(urls)
            announce(urls.count == 1 ? "Revealed 1 file in Finder" : "Revealed \(urls.count.formatted()) files in Finder")
        }
        commands.register("file.copyOriginals", isAvailable: { [unowned self] in !copyTargetPhotos.isEmpty }) { [unowned self] _ in
            copyOriginals()
        }
        commands.register("file.copyPath", isAvailable: { [unowned self] in !fileActionTargets.isEmpty }) { [unowned self] _ in
            let paths = fileActionTargets.map(\.path)
            guard !paths.isEmpty else { return }
            copyToPasteboard(paths.joined(separator: "\n"))
            let phrase = paths.count == 1 ? "Copied path" : "Copied \(paths.count.formatted()) paths"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        registerFilter()
        commands.modalActive = { [unowned self] in modalOverlay != .none }
        commands.modalKey = { [unowned self] input in handleModalKey(input) }
        commands.register(
            "file.edit",
            isAvailable: { [unowned self] in
                SessionCommandRules.allowsExternalEdit(
                    hasFileTargets: !fileActionTargets.isEmpty,
                    hasDefaultEditor: store.editors.defaultEditor != nil
                )
            },
            title: { [unowned self] in
                SessionCommandRules.editInDefaultTitle(editorName: store.editors.defaultEditor?.name)
            }
        ) { [unowned self] _ in
            if let editor = store.editors.defaultEditor { edit(in: editor) }
        }
        commands.register("file.editIn", isAvailable: { [unowned self] in
            SessionCommandRules.allowsEditInChooser(
                hasFileTargets: !fileActionTargets.isEmpty,
                hasInstalledEditor: store.editors.hasInstalledEditor
            )
        }) { [unowned self] _ in
            openEditorChooser()
        }
        commands.register(
            "file.airDrop",
            isAvailable: { [unowned self] in
                SessionCommandRules.allowsAirDrop(
                    isAirDropRunning: airDrop.isRunning,
                    hasFileTargets: !fileActionTargets.isEmpty,
                    isServiceAvailable: AirDropShareJob.isServiceAvailable
                )
            },
            title: { [unowned self] in
                SessionCommandRules.airDropTitle(
                    formatTitle: AirDropSettings.menuFormatTitle(for: AirDropSettings.resolvedFormat()),
                    hasRawTarget: hasRawAirDropTarget
                )
            }
        ) { [unowned self] _ in
            airDropPhotos()
        }
        commands.register(
            "file.airDropOriginals",
            isAvailable: { [unowned self] in
                SessionCommandRules.allowsAirDropOriginals(
                    hasFileTargets: !fileActionTargets.isEmpty,
                    isServiceAvailable: AirDropShareJob.isServiceAvailable
                )
            }
        ) { [unowned self] _ in
            airDropOriginals()
        }
        commands.register(
            "file.localSend",
            isAvailable: { [unowned self] in
                SessionCommandRules.allowsLocalSend(
                    isShareRunning: airDrop.isRunning,
                    hasFileTargets: !fileActionTargets.isEmpty,
                    isInstalled: store.localSend.isInstalled
                )
            },
            isVisible: { [unowned self] in
                store.localSend.isInstalled
            },
            title: { [unowned self] in
                SessionCommandRules.localSendTitle(
                    formatTitle: AirDropSettings.menuFormatTitle(for: AirDropSettings.resolvedFormat()),
                    hasRawTarget: hasRawAirDropTarget
                )
            }
        ) { [unowned self] _ in
            localSendPhotos()
        }
        commands.register(
            "file.localSendOriginals",
            isAvailable: { [unowned self] in
                SessionCommandRules.allowsLocalSendOriginals(
                    hasFileTargets: !fileActionTargets.isEmpty,
                    isInstalled: store.localSend.isInstalled
                )
            },
            isVisible: { [unowned self] in
                store.localSend.isInstalled
            }
        ) { [unowned self] _ in
            localSendOriginals()
        }
        commands.register("file.extract", isAvailable: { [unowned self] in
            SessionCommandRules.allowsExport(
                isExportRunning: extract.isRunning,
                hasExportableTarget: MediaActionPolicy.allowsExport(targets: fileActionTargets) { folder.photo(for: $0) }
            )
        }) { [unowned self] _ in
            exportPhotos()
        }
        commands.register("file.moveToTrash", isAvailable: { [unowned self] in !copyTargetPhotos.isEmpty }) { [unowned self] _ in
            moveToTrashSelectedPhotos()
        }
        commands.register(
            "file.extractCancel",
            isAvailable: { [unowned self] in airDrop.isShowing || extract.isShowing },
            title: { [unowned self] in
                SessionCommandRules.backgroundCancelTitle(
                    isAirDropRunning: airDrop.isRunning,
                    isAirDropShowing: airDrop.isShowing,
                    shareDestinationName: airDrop.state.destination?.displayName ?? ShareDestination.airDrop.displayName,
                    isExportRunning: extract.isRunning
                )
            }
        ) { [unowned self] _ in
            if airDrop.isRunning {
                airDrop.cancel()
            } else if airDrop.isShowing {
                airDrop.dismiss()
            } else if extract.isRunning {
                extract.cancel()
            } else {
                extract.dismiss()
            }
        }
        commands.register("help.cheatsheet") { [unowned self] _ in toggleCheatSheet() }
        commands.register(
            "view.filmstrip",
            title: { [unowned self] in
                SessionCommandRules.filmStripTitle(
                    mode: commands.mode,
                    filmStripVisible: filmStripVisible,
                    savedShowFilmStrip: showFilmStrip
                )
            }
        ) { [unowned self] _ in
            panelKey(.filmStrip, saved: showFilmStrip, toggle: { setFilmStrip(!showFilmStrip) }, turnOn: { setFilmStrip(true) })
        }
        commands.register("view.burstStrip", isOn: { [unowned self] in showBurstStrip }) { [unowned self] _ in
            toggleBurstStrip()
        }
        commands.keyActivity = { [unowned self] in
            cancelModeTransition()
            if filmStripVisible { filmStrip.keyPressed() }
        }
        commands.register("view.loupe") { [unowned self] _ in commands.mode = .loupe }
        commands.register("view.grid") { [unowned self] _ in
            folder.normalizeForGridEntry()
            commands.mode = .grid
            resetModeTransition(to: .grid)
        }
        commands.register("view.chrome", title: { [unowned self] in
            SessionCommandRules.toolbarTitle(isVisible: toolbarVisible)
        }) { [unowned self] _ in
            panelKey(.toolbar, saved: showToolbar, toggle: { setToolbar(!showToolbar) }, turnOn: { setToolbar(true) })
        }
        commands.register("view.tabBar", title: { [unowned self] in
            SessionCommandRules.tabBarTitle(isVisible: isTabBarVisible)
        }) { [unowned self] _ in
            guard let window = attachedWindow ?? NSApp.keyWindow else { return }
            window.toggleTabBar(nil)
            store.syncTabBarVisibility()
        }
        commands.register("view.focus", title: { [unowned self] in
            SessionCommandRules.focusModeTitle(isOn: focus.isOn)
        }) { [unowned self] _ in
            toggleFocus()
        }
        commands.register("view.slideshow", isOn: { [unowned self] in
            slideshow.isActive
        }, title: { [unowned self] in
            SessionCommandRules.slideshowTitle(isActive: slideshow.isActive)
        }) { [unowned self] _ in
            toggleSlideshow()
        }
        commands.register("view.fullscreen", title: { [unowned self] in
            SessionCommandRules.fullScreenTitle(
                isFullScreen: (attachedWindow ?? NSApp.keyWindow)?.styleMask.contains(.fullScreen) == true
            )
        }) { [unowned self] _ in
            (attachedWindow ?? NSApp.keyWindow)?.toggleFullScreen(nil)
        }
        commands.register("view.folderHeaders", isOn: { [unowned self] in showFolderHeaders }) { [unowned self] _ in
            setFolderHeaders(!showFolderHeaders)
        }
        commands.register("view.findSimilar", isAvailable: { [unowned self] in folder.content == .photos }) { [unowned self] _ in
            refreshSimilarPhotos()
        }
        commands.register("view.exitSimilar", isAvailable: { [unowned self] in similarity.isActive }) { [unowned self] _ in
            similarity.exit()
            if commands.mode == .compare { compare.listChanged() }
        }
        commands.register("window.mergeTabs", isAvailable: { [unowned self] in store.canMergeTabs(for: self) }) { [unowned self] _ in
            store.mergeTabs(into: self)
        }
        commands.register("window.openMergedView", isAvailable: { [unowned self] in store.canMergeTabs(for: self) }) { [unowned self] _ in
            store.openMergedView(from: self)
        }
        commands.register("window.separateTabs", isAvailable: { [unowned self] in
            SessionCommandRules.canSeparateTabs(folderCount: folder.folders.count)
        }) { [unowned self] _ in
            store.separateTabs(from: self)
        }
        commands.register("window.lightTable") { [unowned self] _ in
            store.showLightTableWindow()
        }
        commands.register("compare.enter", isAvailable: { [unowned self] in
            MediaActionPolicy.canEnterCompare(
                inGrid: commands.mode == .grid,
                current: folder.currentPhoto,
                selection: folder.selection.urls,
                visible: folder.visible,
                hasAtLeastTwoPhotos: (!folder.filter.isNarrowing && !folder.isSimilarityActive) ? (folder.photos.count - folder.videoCount >= 2) : nil
            )
        }) { [unowned self] _ in
            if compare.begin(from: commands.mode) { commands.mode = .compare }
        }
        commands.register("compare.switchSide") { [unowned self] _ in compare.switchSide() }
        commands.register("compare.swap") { [unowned self] _ in compare.swap() }
        commands.register("compare.advance") { [unowned self] _ in compare.advance() }
        commands.register("compare.exit") { [unowned self] _ in
            switch compare.origin ?? .grid {
            case .grid:
                folder.normalizeForGridEntry()
                commands.mode = .grid
                resetModeTransition(to: .grid)
            case .loupe:
                commands.mode = .loupe
            }
        }
        commands.register("grid.smaller") { [unowned self] _ in grid.resize(by: -1) }
        commands.register("grid.larger") { [unowned self] _ in grid.resize(by: 1) }
        let allowsLoupeInspection: @MainActor () -> Bool = { [unowned self] in
            SessionCommandRules.allowsPhotoInspection(
                in: commands.mode,
                currentItemAllowsInspection: MediaActionPolicy.allowsPhotoInspection(for: folder.currentPhoto)
            )
        }
        let allowsRawDevelop: @MainActor () -> Bool = { [unowned self] in
            SessionCommandRules.allowsRawDevelop(
                in: commands.mode,
                currentItemAllowsInspection: MediaActionPolicy.allowsPhotoInspection(for: folder.currentPhoto),
                canDevelop: loupe.canDevelop
            )
        }
        commands.register("zoom.toggle", isOn: { [unowned self] in activeZoomInfo?.isActualSize == true },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            if commands.mode == .compare { compare.toggleZoom() } else { loupe.toggleZoom() }
        }
        commands.register("zoom.actual", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            if commands.mode == .compare { compare.setZoom(.actual) } else { loupe.setZoom(.actual) }
        }
        commands.register("zoom.fit", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            if commands.mode == .compare { compare.setZoom(.fit) } else { loupe.setZoom(.fit) }
        }
        commands.register("zoom.in", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            if commands.mode == .compare { compare.stepZoom(.in) } else { loupe.stepZoom(.in) }
        }
        commands.register("zoom.out", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            if commands.mode == .compare { compare.stepZoom(.out) } else { loupe.stepZoom(.out) }
        }
        commands.register("zoom.link", isOn: { [unowned self] in compare.linked }) { [unowned self] _ in compare.toggleLink() }
        commands.register("zoom.raw", isOn: { [unowned self] in commands.mode == .compare ? compare.anyDeveloped : loupe.developState != .preview },
                          isAvailable: allowsRawDevelop) { [unowned self] _ in
            if commands.mode == .compare { compare.toggleRaw() } else { loupe.toggleRaw() }
        }
        commands.register("zoom.rawAlways", isOn: { [unowned self] in loupe.rawMode == .always },
                          isAvailable: allowsRawDevelop) { [unowned self] _ in
            loupe.toggleAlwaysRaw()
        }
        commands.register("zoom.lensCorrection", isOn: { LoupeController.lensCorrection },
                          isAvailable: allowsRawDevelop) { [unowned self] _ in
            guard allowsRawDevelop() else { return }
            let next = !LoupeController.lensCorrection
            UserDefaults.standard.set(next, forKey: "rawLensCorrection")
            let phrase = next ? "Lens correction on" : "Lens correction off"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register("cull.autoAdvance", isOn: { [unowned self] in autoAdvance }) { [unowned self] _ in
            autoAdvance.toggle()
            announce(autoAdvance ? "Auto-advance on" : "Auto-advance off")
        }
        commands.register("zoom.sticky", isOn: { [unowned self] in loupe.stickyZoom }) { [unowned self] _ in
            loupe.stickyZoom.toggle()
        }
        commands.register("overlay.peaking", isOn: { [unowned self] in loupe.peakingOn },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.togglePeaking()
        }
        commands.register("overlay.peakingEdges", isOn: { [unowned self] in loupe.peakingOn && loupe.peakingMode == .edges },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.setPeakingMode(.edges)
        }
        commands.register("overlay.peakingDetail", isOn: { [unowned self] in loupe.peakingOn && loupe.peakingMode == .fineDetail },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.setPeakingMode(.fineDetail)
        }
        commands.register("overlay.peakingMode", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.switchPeakingMode()
        }
        commands.register("overlay.highlights", isOn: { [unowned self] in loupe.highlightsOn },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.toggleHighlights()
        }
        commands.register("overlay.shadows", isOn: { [unowned self] in loupe.shadowsOn },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.toggleShadows()
        }
        commands.register("overlay.clippingThresholds", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.toggleClippingPopover()
        }
        commands.register("overlay.focusPoints", isOn: { [unowned self] in loupe.focusPointsOn },
                          isAvailable: allowsLoupeInspection) { [unowned self] phase in
            loupe.toggleFocusPoints(isReleaseHold: phase == .releaseHold)
        }
        commands.register("info.level.off", isOn: { [unowned self] in !infoVisible }) { [unowned self] _ in
            loupe.setInfoLevel(.off)
        }
        commands.register("info.level.name", isOn: { [unowned self] in infoVisible && loupe.infoLevel == .name }) { [unowned self] _ in
            loupe.setInfoLevel(.name)
            revealInFocus(.info)
        }
        commands.register("info.level.exif", isOn: { [unowned self] in infoVisible && loupe.infoLevel == .exif }) { [unowned self] _ in
            loupe.setInfoLevel(.exif)
            revealInFocus(.info)
        }
        commands.register("info.cycle") { [unowned self] _ in
            panelKey(.info, saved: loupe.showInfoStrip, toggle: { loupe.cycleInfo() }, turnOn: { loupe.cycleInfo() })
        }
        commands.register("info.decision", title: { [unowned self] in
            SessionCommandRules.decisionTitle(isVisible: loupe.showDecision)
        }) { [unowned self] _ in
            loupe.toggleDecision()
        }
        commands.register("info.truthBadge", title: { [unowned self] in
            SessionCommandRules.truthBadgeTitle(isVisible: loupe.showTruthBadge)
        }) { [unowned self] _ in
            loupe.toggleTruthBadge()
        }
        commands.register("info.histogram", title: { [unowned self] in
            SessionCommandRules.histogramTitle(isVisible: histogramVisible)
        }) { [unowned self] _ in
            panelKey(.histogram, saved: loupe.showHistogram, toggle: { loupe.toggleHistogram() },
                     turnOn: { if !loupe.showHistogram { loupe.toggleHistogram() } })
        }
        commands.register("info.inspector", title: { [unowned self] in
            SessionCommandRules.inspectorTitle(isVisible: inspectorVisible)
        }) { [unowned self] _ in
            panelKey(.inspector, saved: showInspector, toggle: { setInspector(!showInspector) }, turnOn: { setInspector(true) })
        }
        commands.register("info.fieldNext", isAvailable: { [unowned self] in
            SessionCommandRules.canStepExifField(exifVisible: exifVisible, inspectorActive: inspectorActive)
        }) { [unowned self] _ in
            loupe.moveExifFocus(1)
        }
        commands.register("info.fieldPrevious", isAvailable: { [unowned self] in
            SessionCommandRules.canStepExifField(exifVisible: exifVisible, inspectorActive: inspectorActive)
        }) { [unowned self] _ in
            loupe.moveExifFocus(-1)
        }
        commands.register("info.copy", isAvailable: { [unowned self] in
            SessionCommandRules.canCopyInfo(
                hasInspectorValue: inspectorValue != nil,
                exifVisible: exifVisible,
                hasExif: loupe.exif != nil
            )
        }) { [unowned self] _ in
            if !copyFocusedInspectorValue() { loupe.copyExif() }
        }
        commands.register("info.maps", isAvailable: { [unowned self] in loupe.exif?.gps != nil }) { [unowned self] _ in
            loupe.showInMaps()
        }
        let pans: [(String, PanDirection, Bool)] = [
            ("pan.left", .left, false), ("pan.right", .right, false), ("pan.up", .up, false), ("pan.down", .down, false),
            ("pan.pageLeft", .left, true), ("pan.pageRight", .right, true), ("pan.pageUp", .up, true), ("pan.pageDown", .down, true),
        ]
        for (id, direction, page) in pans {
            commands.register(CommandID(rawValue: id), isAvailable: allowsLoupeInspection) { [unowned self] _ in
                if commands.mode == .compare { compare.pan(direction, page: page) } else { loupe.pan(direction, page: page) }
            }
        }
        let allowsVideoPlayback: @MainActor () -> Bool = { [unowned self] in
            SessionCommandRules.allowsVideoPlayback(
                in: commands.mode,
                isCurrentVideo: folder.currentPhoto?.isVideo == true,
                isVideoUnsupported: loupe.video.state.isUnsupported
            )
        }
        commands.register(
            "video.playPause",
            isAvailable: allowsVideoPlayback,
            title: { [unowned self] in SessionCommandRules.videoPlayPauseTitle(isPlaying: loupe.video.state.isPlaying) }
        ) { [unowned self] _ in
            loupe.video.togglePlayPause()
        }
        commands.register("video.seekBackward", isAvailable: allowsVideoPlayback) { [unowned self] _ in
            loupe.video.seek(by: -VideoPlaybackState.seekStepSeconds)
        }
        commands.register("video.seekForward", isAvailable: allowsVideoPlayback) { [unowned self] _ in
            loupe.video.seek(by: VideoPlaybackState.seekStepSeconds)
        }
        commands.register("video.livePhotoAutoplay", isOn: { LivePhotoSettings.autoplayInLoupe }) { [unowned self] _ in
            let next = !LivePhotoSettings.autoplayInLoupe
            LivePhotoSettings.setAutoplayInLoupe(next)
            let phrase = next ? "Live Photo autoplay on" : "Live Photo autoplay off"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register("video.livePhotoReplay", isAvailable: { [unowned self] in
            SessionCommandRules.allowsLivePhotoReplay(
                in: commands.mode,
                isCurrentLivePhoto: folder.currentPhoto?.isLivePhoto == true,
                isPresentedVideo: loupe.presented.isVideo,
                hasLoupeFailure: loupe.failure != nil
            )
        }) { [unowned self] _ in
            loupe.replayLivePhoto()
        }
        let targetLivePhotoStillURLs: @MainActor () -> Set<URL> = { [unowned self] in
            let visibleExpandable = folder.visibleLivePhotoStillURLs
            return Set(folder.cullTargets.compactMap { url in
                guard let still = folder.livePhotoStillURL(for: url), visibleExpandable.contains(still) else { return nil }
                return still
            })
        }
        commands.register(
            "view.livePhotoToggleExpand",
            isAvailable: { !targetLivePhotoStillURLs().isEmpty },
            title: { [unowned self] in
                let targets = targetLivePhotoStillURLs()
                let allExpanded = !targets.isEmpty && targets.allSatisfy { folder.livePhotoExpansion.isExpanded($0) }
                return SessionCommandRules.livePhotoToggleExpandTitle(targetCount: targets.count, allExpanded: allExpanded)
            }
        ) { [unowned self] _ in
            let targets = targetLivePhotoStillURLs()
            guard !targets.isEmpty else { return }
            let allExpanded = targets.allSatisfy { folder.livePhotoExpansion.isExpanded($0) }
            folder.toggleLivePhotos(targets)
            let phrase = allExpanded
                ? (targets.count == 1 ? "Collapsed Live Photo" : "Collapsed \(targets.count) Live Photos")
                : (targets.count == 1 ? "Expanded Live Photo" : "Expanded \(targets.count) Live Photos")
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register(
            "view.livePhotoExpandAll",
            isAvailable: { [unowned self] in !folder.visibleLivePhotoStillURLs.isEmpty },
            title: { [unowned self] in
                SessionCommandRules.livePhotoExpandAllTitle(allExpanded: folder.areAllLivePhotosExpanded)
            }
        ) { [unowned self] _ in
            let next = folder.toggleAllLivePhotos()
            LivePhotoSettings.setDefaultExpansionMode(next)
            let phrase = next == .expanded ? "Expanded all Live Photos" : "Collapsed all Live Photos"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register(
            "photo.livePhotoSplit",
            isAvailable: { [unowned self] in !folder.splittableLivePhotoStillURLs(for: copyTargetPhotos).isEmpty },
            title: { [unowned self] in
                SessionCommandRules.livePhotoSplitTitle(count: folder.splittableLivePhotoStillURLs(for: copyTargetPhotos).count)
            }
        ) { [unowned self] _ in
            let stills = folder.splittableLivePhotoStillURLs(for: copyTargetPhotos)
            let count = folder.splitLivePhotos(stills)
            guard count > 0 else { return }
            let phrase = count == 1 ? "Split Live Photo" : "Split \(count) Live Photos"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register(
            "photo.livePhotoRejoin",
            isAvailable: { [unowned self] in !folder.rejoinableLivePhotoStillURLs(for: copyTargetPhotos).isEmpty },
            title: { [unowned self] in
                SessionCommandRules.livePhotoRejoinTitle(count: folder.rejoinableLivePhotoStillURLs(for: copyTargetPhotos).count)
            }
        ) { [unowned self] _ in
            let stills = folder.rejoinableLivePhotoStillURLs(for: copyTargetPhotos)
            let count = folder.rejoinLivePhotos(stills)
            guard count > 0 else { return }
            let phrase = count == 1 ? "Rejoined Live Photo" : "Rejoined \(count) Live Photos"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        let cullActions: [(String, CullAction)] = [
            ("cull.rate.0", .setRating(0)), ("cull.rate.1", .setRating(1)), ("cull.rate.2", .setRating(2)),
            ("cull.rate.3", .setRating(3)), ("cull.rate.4", .setRating(4)), ("cull.rate.5", .setRating(5)),
            ("cull.rate.down", .stepRating(-1)), ("cull.rate.up", .stepRating(1)), ("cull.reject", .toggleReject),
            ("cull.label.red", .toggleLabel(.red)), ("cull.label.yellow", .toggleLabel(.yellow)),
            ("cull.label.green", .toggleLabel(.green)), ("cull.label.blue", .toggleLabel(.blue)),
            ("cull.label.purple", .toggleLabel(.purple)),
        ]
        for (id, action) in cullActions {
            commands.register(CommandID(rawValue: id)) { [unowned self] phase in
                if commands.mode == .compare {
                    let advance = SessionCommandRules.shouldAdvanceAfterCull(
                        autoAdvanceSetting: autoAdvance,
                        isShiftAdvancing: phase == .performAdvancing
                    )
                    compare.cull(action, advance: advance)
                    return
                }
                let advanceTarget = SessionCommandRules.cullAdvanceTarget(
                    in: commands.mode,
                    autoAdvanceSetting: autoAdvance,
                    isShiftAdvancing: phase == .performAdvancing
                )
                if commands.mode == .grid {
                    let targets = folder.cullTargets
                    let collapsed = folder.collapsedBurstIDs(for: targets)
                    if !collapsed.isEmpty {
                        folder.expandBursts(collapsed)
                        let phrase = collapsed.count == 1 ? "Expanded stack" : "Expanded \(collapsed.count) stacks"
                        HUD.shared.show(phrase)
                        announce(phrase)
                        return
                    }
                    loupe.cull(action, advance: advanceTarget, folder: folder, targets: targets)
                    grid.syncAfterDecisionChange()
                    return
                }
                loupe.cull(action, advance: advanceTarget, folder: folder, targets: nil)
            }
        }
        commands.register(
            "cull.toggleSet",
            title: { [unowned self] in
                let targets: [URL] = switch commands.mode {
                case .grid: folder.cullTargets
                case .loupe: folder.currentURL.map { [$0] } ?? []
                case .compare: compare.pair.map { [$0.activeURL] } ?? []
                }
                let allInSet: Bool
                if case .removeFromSet = folder.selectionSetAction(for: targets, target: activeSelectionSet) {
                    allInSet = true
                } else {
                    allInSet = false
                }
                return SessionCommandRules.toggleTargetSetTitle(targetName: activeSelectionSet.name, allInSet: allInSet)
            }
        ) { [unowned self] phase in
            let advance = SessionCommandRules.shouldAdvanceAfterCull(
                autoAdvanceSetting: autoAdvance,
                isShiftAdvancing: phase == .performAdvancing
            )
            toggleSelectionSet(activeSelectionSet, targets: nil, advance: advance)
        }
        commands.register("cull.chooseSet") { [unowned self] _ in
            showSelectionSetPopover.toggle()
        }
        commands.register(
            "cull.toggleLightTable",
            isAvailable: { [unowned self] in !lightTableTargetPhotos.isEmpty },
            title: { [unowned self] in
                SessionCommandRules.toggleLightTableTitle(
                    allOnLightTable: store.lightTable.allOnLightTable(photos: lightTableTargetPhotos)
                )
            }
        ) { [unowned self] _ in
            if let message = store.lightTable.toggle(photos: lightTableTargetPhotos) {
                HUD.shared.show(message)
                announce(message)
            }
        }
        commands.register(
            "edit.undo",
            isAvailable: { [unowned self] in folder.undoName != nil },
            title: { [unowned self] in SessionCommandRules.undoTitle(actionName: folder.undoName) }
        ) { [unowned self] _ in
            if commands.mode == .compare { compare.undo() } else { loupe.undo(folder: folder) }
        }
        commands.register(
            "edit.redo",
            isAvailable: { [unowned self] in folder.redoName != nil },
            title: { [unowned self] in SessionCommandRules.redoTitle(actionName: folder.redoName) }
        ) { [unowned self] _ in
            if commands.mode == .compare { compare.redo() } else { loupe.redo(folder: folder) }
        }
        commands.shouldPassThroughSpace = { [unowned self] in
            !(folder.currentPhoto?.isVideo == true)
        }
        commands.inspectorKey = { [unowned self] code, shift, option in inspectorKey(code: code, shift: shift, option: option) }
        commands.contextualCopy = { [unowned self] in
            if copyFocusedInspectorValue() { return true }
            if commands.mode == .loupe && exifVisible && loupe.focusedExifField != nil {
                loupe.copyExif()
                return true
            }
            return false
        }
        commands.gridEscapeFallback = { [unowned self] in
            guard similarity.isActive else { return false }
            commands.perform("view.exitSimilar")
            return true
        }
        commands.loupeEscapeOverride = { [unowned self] in
            guard slideshow.isActive else { return false }
            exitSlideshow()
            return true
        }
    }

    private func copyFocusedInspectorValue() -> Bool {
        guard InspectorFocus.allowsFocus(isVisible: inspectorVisible, mode: commands.mode),
              let inspectorValue else { return false }
        copyToPasteboard(inspectorValue)
        HUD.shared.show("Copied")
        announce("Copied")
        return true
    }

    private func registerFilter() {
        commands.register("filter.bar", title: { [unowned self] in
            SessionCommandRules.filterBarTitle(isVisible: filterBarVisible)
        }) { [unowned self] _ in
            panelKey(.filterBar, saved: showFilterBar, toggle: {
                toggleFilterBar()
            }, turnOn: { setFilterBar(true) })
        }
        commands.register("filter.enabled", isOn: { [unowned self] in folder.filter.isOn }) { [unowned self] _ in
            folder.toggleFilter()
            let willRebuild = similarity.handleFilterChange()
            announceFilter(folder.filter.isOn ? "Filter on" : "Filter off", hud: true, willRebuildSimilarity: willRebuild)
            releaseKeyboardFromFilterBar()
        }
        commands.register("filter.find") { [unowned self] _ in
            requestFilterFind()
        }
        commands.register("filter.clear", isAvailable: { [unowned self] in folder.filter.hasCriteria }) { [unowned self] _ in
            folder.updateFilter { $0.clearCriteria() }
            let willRebuild = similarity.handleFilterChange()
            announceFilter("Filter cleared", hud: true, willRebuildSimilarity: willRebuild)
            releaseKeyboardFromFilterBar()
        }
        for n in 0...5 {
            commands.register(CommandID(rawValue: "filter.stars.\(n)"), isOn: { [unowned self] in folder.filter.stars == (n > 0 ? Set(n...5) : []) }) { [unowned self] _ in
                setFilter { $0.setMinimumStars(n) }
            }
        }
        commands.register("filter.stars.unrated", isOn: { [unowned self] in folder.filter.stars.contains(0) }) { [unowned self] _ in
            setFilter { $0.clickStar(0, toggle: true) }
        }
        commands.register("filter.label.any", isOn: { [unowned self] in folder.filter.labels.isEmpty && !folder.filter.noLabel }) { [unowned self] _ in
            setFilter { $0.labels = []; $0.noLabel = false }
        }
        commands.register("filter.label.none", isOn: { [unowned self] in folder.filter.noLabel }) { [unowned self] _ in
            setFilter { $0.noLabel.toggle() }
        }
        commands.register(
            "filter.set.active",
            isOn: { [unowned self] in folder.filter.sets.contains(activeSelectionSet) },
            title: { [unowned self] in
                SessionCommandRules.filterByTargetSetTitle(targetName: activeSelectionSet.name)
            }
        ) { [unowned self] _ in
            let target = activeSelectionSet
            setFilter { filter in
                if !filter.sets.insert(target).inserted {
                    filter.sets.remove(target)
                }
            }
        }
        for label in ColorLabel.allCases {
            commands.register(CommandID(rawValue: "filter.label.\(label.rawValue)"),
                              isOn: { [unowned self] in folder.filter.labels.contains(label) }) { [unowned self] _ in
                setFilter { if !$0.labels.insert(label).inserted { $0.labels.remove(label) } }
            }
        }
        for (id, mode) in [("showAll", RejectFilter.showAll), ("hide", .hideRejected), ("only", .onlyRejected)] {
            commands.register(CommandID(rawValue: "filter.rejects.\(id)"), isOn: { [unowned self] in folder.filter.rejects == mode }) { [unowned self] _ in
                setFilter { $0.rejects = mode }
            }
        }
        commands.register("filter.rejects.cycle") { [unowned self] _ in
            setFilter {
                $0.rejects = switch $0.rejects {
                case .showAll: .hideRejected
                case .hideRejected: .onlyRejected
                case .onlyRejected: .showAll
                }
            }
        }
        for (id, media) in [("all", MediaTypeFilter.all), ("photos", .photos), ("videos", .videos)] {
            commands.register(CommandID(rawValue: "filter.media.\(id)"), isOn: { [unowned self] in folder.filter.mediaType == media }) { [unowned self] _ in
                setFilter { $0.mediaType = media }
            }
        }
        commands.register("filter.sort.time", isOn: { [unowned self] in folder.filter.sortKey == .captureTime }) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .captureTime }
        }
        commands.register("filter.sort.name", isOn: { [unowned self] in folder.filter.sortKey == .filename }) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .filename }
        }
        commands.register(
            "filter.sort.folder",
            isOn: { [unowned self] in folder.filter.sortKey == .folder },
            isAvailable: { [unowned self] in SessionCommandRules.canSortByFolder(folderCount: folder.folders.count) }
        ) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .folder }
        }
        commands.register(
            "filter.sort.folderTime",
            isOn: { [unowned self] in folder.filter.sortKey == .folderThenCaptureTime },
            isAvailable: { [unowned self] in SessionCommandRules.canSortByFolder(folderCount: folder.folders.count) }
        ) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .folderThenCaptureTime }
        }
        commands.register(
            "filter.sort.duration",
            isOn: { [unowned self] in folder.filter.sortKey == .duration },
            isAvailable: { [unowned self] in SessionCommandRules.canSortByDuration(isVideoOnlyFilter: folder.filter.mediaType == .videos) }
        ) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .duration }
        }
        commands.register("filter.sort.reverse", isOn: { [unowned self] in !folder.filter.ascending }) { [unowned self] _ in
            setFilter(hud: true) { $0.ascending.toggle() }
        }
    }

    private func registerSelection() {
        commands.register("select.all", isAvailable: { [unowned self] in canSelectInCurrentMode }) { [unowned self] _ in
            if commands.mode == .grid { folder.selectAll() } else if filmStripVisible { folder.selectAllInLoupe() }
            announceSelection()
        }
        commands.register("select.none", isAvailable: { [unowned self] in
            SessionCommandRules.canSelectNone(activeSelectionCount: activeSelectionCount)
        }) { [unowned self] _ in
            if commands.mode == .grid { folder.selectNone() } else if filmStripVisible { folder.clearLoupeSelection() }
            announceSelection()
        }
        commands.register("select.cancel", isAvailable: { [unowned self] in
            SessionCommandRules.canCancelGridSelection(hasGridSelection: !folder.selection.isEmpty)
        }) { [unowned self] _ in
            folder.selectNone(); announceSelection()
        }
        commands.register("select.invert", isAvailable: { [unowned self] in canSelectInCurrentMode }) { [unowned self] _ in
            if commands.mode == .grid { folder.invertSelection() } else if filmStripVisible { folder.invertLoupeSelection() }
            announceSelection()
        }
        commands.register("select.deselectActive", isAvailable: { [unowned self] in
            SessionCommandRules.canDeselectActive(
                in: commands.mode,
                filmStripVisible: filmStripVisible,
                hasCurrentPhoto: folder.currentURL != nil,
                isCurrentSelectedInGrid: folder.currentURL.map { folder.selection.contains($0) } ?? false,
                isCurrentSelectedInLoupe: folder.currentURL.map { folder.loupeSelection.contains($0) } ?? false
            )
        }) { [unowned self] _ in
            if commands.mode == .grid { folder.deselectCurrent() } else if filmStripVisible { folder.deselectCurrentInLoupe() }
            announceSelection()
        }
        commands.register("select.by", isAvailable: { [unowned self] in canSelectInCurrentMode }) { [unowned self] _ in toggleSelectBy() }
        for (id, move) in [("select.extendNext", GridGeometry.Move.right), ("select.extendPrevious", .left),
                           ("select.extendUp", .up), ("select.extendDown", .down)] {
            commands.register(CommandID(rawValue: id)) { [unowned self] _ in grid.extend(move) }
        }
    }
}
