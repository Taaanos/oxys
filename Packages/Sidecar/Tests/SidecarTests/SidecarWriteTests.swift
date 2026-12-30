import Foundation
import Testing
@testable import Sidecar

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let fixtures = packageRoot.appendingPathComponent("Tests/Fixtures/xmp")
private let when = Date(timeIntervalSince1970: 1_790_000_000)

private func fixture(_ path: String) throws -> Data { try Data(contentsOf: fixtures.appendingPathComponent(path)) }

private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

private let stripPatterns: [NSRegularExpression] = {
    var patterns: [String] = []
    for name in ["Rating", "Label", "MetadataDate"] {
        patterns.append(#"\s*[A-Za-z0-9]+:\#(name)\s*=\s*("[^"]*"|'[^']*')"#)
        patterns.append(#"\s*<[A-Za-z0-9]+:\#(name)\s*/>"#)
        patterns.append(#"\s*<([A-Za-z0-9]+):\#(name)>[^<]*</\1:\#(name)>"#)
    }
    // A declaration of the XMP namespace is the one other thing a patch may add.
    patterns.append(#"\s*xmlns:xmp\d*="http://ns.adobe.com/xap/1.0/""#)
    patterns.append(#"\s+"#)
    return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
}()

/// The text with our three properties (attributes and elements) cut out and whitespace dropped, so two packets
/// that differ only inside those properties compare equal.
private func stripped(_ s: String) -> String {
    let mutable = NSMutableString(string: s)
    for regex in stripPatterns {
        regex.replaceMatches(in: mutable, range: NSRange(location: 0, length: mutable.length), withTemplate: "")
    }
    return mutable as String
}

private let allFixtures = [
    "art-1.26.7/created-3star-red.xmp", "art-1.26.7/edited-5star-yellow.xmp", "art-1.26.7/trash-minus1-red.xmp",
    "art-1.26.7/cleared-0star-nolabel.xmp", "hand-written/attributes-4star-blue.xmp",
    "hand-written/elements-2star-green.xmp", "hand-written/xap-prefix-5star-yellow.xmp",
    "hand-written/multi-description-1star-red.xmp", "hand-written/reject-minus1.xmp",
    "hand-written/custom-label-select.xmp", "hand-written/other-namespace-ignored.xmp",
    "hand-written/lightroom-style-crs-3star-red.xmp",
]

@Suite struct PatcherTests {
    @Test(arguments: allFixtures)
    func outputDiffersOnlyInOurProperties(path: String) throws {
        let input = try fixture(path)
        for edit in [SidecarEdit(rating: 3, label: .set("Red")), SidecarEdit(rating: 0, label: .remove),
                     SidecarEdit(rating: -1, label: .keep)] {
            let output = try XMPPatcher.patch(input, edit: edit, date: when)
            #expect(stripped(text(output)) == stripped(text(input)), "\(path) \(edit)")
            let props = try XMPReader.parse(output)
            #expect(props.rating == edit.rating)
            switch edit.label {
            case .set(let name): #expect(props.label == name)
            case .remove: #expect(props.label == nil)
            case .keep: #expect(props.label == (try XMPReader.parse(input)).label)
            }
        }
    }

    /// M-25: a Lightroom-style sidecar keeps every line it has except our three properties. Lines are compared
    /// one by one, in order, so a moved, reformatted or dropped `crs:` setting shows up by name.
    @Test(arguments: [SidecarEdit(rating: 5, label: .set("Green")), SidecarEdit(rating: -1, label: .remove),
                      SidecarEdit(rating: 0, label: .keep)])
    func lightroomStyleSidecarKeepsEveryCameraRawLine(edit: SidecarEdit) throws {
        let input = text(try fixture("hand-written/lightroom-style-crs-3star-red.xmp"))
        let output = text(try XMPPatcher.patch(Data(input.utf8), edit: edit, date: when))
        func foreignLines(_ s: String) -> [String] {
            s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                .filter { !$0.contains("xmp:Rating") && !$0.contains("xmp:Label") && !$0.contains("xmp:MetadataDate") }
        }
        #expect(foreignLines(output) == foreignLines(input))
        #expect(output.contains("crs:Exposure2012=\"+0.35\""))
        #expect(output.contains("<rdf:li>64, 58</rdf:li>"))
        #expect(output.hasSuffix("<?xpacket end=\"w\"?>"))
        #expect(output.contains("crs:LocalExposure2012=\"+0.40\""))
    }

    @Test func keepsEveryOtherByteOfAForeignPacket() throws {
        let input = try fixture("hand-written/multi-description-1star-red.xmp")
        let output = try XMPPatcher.patch(input, edit: SidecarEdit(rating: 4, label: .set("Blue")), date: when)
        let expected = text(input)
            .replacingOccurrences(of: #"a:Rating="1""#, with: #"a:Rating="4""#)
            .replacingOccurrences(of: "<b:Label>Red</b:Label>", with: "<b:Label>Blue</b:Label>")
        // The only addition is the date, inserted on the Description that has the XMP namespace in scope.
        #expect(text(output).contains("crs:Exposure2012=\"+0.50\"/>"))
        #expect(text(output).replacingOccurrences(of: #" a:MetadataDate="[^"]*""#, with: "", options: .regularExpression) == expected)
    }

    @Test func replacesValuesInPlaceWithoutReformatting() throws {
        let input = try fixture("hand-written/attributes-4star-blue.xmp")
        let output = text(try XMPPatcher.patch(input, edit: SidecarEdit(rating: 2, label: .set("Green")), date: when))
        #expect(output.contains(#"xmp:Rating="2" xmp:Label="Green""#))
        #expect(output.hasPrefix("<?xpacket begin"))
        #expect(output.hasSuffix("<?xpacket end=\"w\"?>\n"))
    }

    @Test func removesAnElementFormLabelAndItsLine() throws {
        let input = try fixture("hand-written/elements-2star-green.xmp")
        let output = text(try XMPPatcher.patch(input, edit: SidecarEdit(rating: 2, label: .remove), date: when))
        #expect(!output.contains("Label"))
        #expect(output.contains("<xmp:Rating>2</xmp:Rating>"))
        #expect(!output.contains("\n\n"))
    }

    @Test func createsAPacketFromTheTemplate() throws {
        let output = try XMPPatcher.patch(nil, edit: SidecarEdit(rating: 3, label: .set("Red")), date: when)
        let props = try XMPReader.parse(output)
        #expect(props == XMPProperties(rating: 3, label: "Red"))
        #expect(text(output).contains("xmp:MetadataDate="))
    }

    @Test func declaresTheNamespaceWhenNoDescriptionHasIt() throws {
        let input = Data(#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+0.50"/></rdf:RDF></x:xmpmeta>"#.utf8)
        let output = try XMPPatcher.patch(input, edit: SidecarEdit(rating: 5, label: .keep), date: when)
        #expect(try XMPReader.parse(output).rating == 5)
        #expect(text(output).contains(#"crs:Exposure2012="+0.50""#))
    }

    @Test func addsADescriptionWhenThereIsNone() throws {
        let input = Data(#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"></rdf:RDF></x:xmpmeta>"#.utf8)
        let output = try XMPPatcher.patch(input, edit: SidecarEdit(rating: 1, label: .set("Blue")), date: when)
        #expect(try XMPReader.parse(output) == XMPProperties(rating: 1, label: "Blue"))
    }

    @Test func refusesWhatItCannotPatch() throws {
        #expect(throws: XMPPatchError.self) { try XMPPatcher.patch(Data("<a><b></a>".utf8), edit: SidecarEdit(rating: 1, label: .keep), date: when) }
        #expect(throws: XMPPatchError.self) { try XMPPatcher.patch(Data("<?xml version=\"1.0\"?><!DOCTYPE x><x/>".utf8), edit: SidecarEdit(rating: 1, label: .keep), date: when) }
        #expect(throws: XMPPatchError.self) { try XMPPatcher.patch("<a/>".data(using: .utf16), edit: SidecarEdit(rating: 1, label: .keep), date: when) }
    }

    @Test func metadataDateIsISO8601WithAnOffset() {
        #expect(XMPPatcher.metadataDate(when).wholeMatch(of: #/\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d/#) != nil)
    }
}

@Suite struct WriterTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-w-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func createsThenPatchesAndKeepsPermissions() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.xmp")
        let target = SidecarTarget(primary: url)
        #expect(SidecarWriter.write(SidecarEdit(rating: 3, label: .set("Red")), to: target) == .written(url))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(SidecarWriter.write(SidecarEdit(rating: 4, label: .remove), to: target) == .written(url))
        #expect(try XMPReader.parse(Data(contentsOf: url)) == XMPProperties(rating: 4, label: nil))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["a.xmp"])
    }

    @Test func readsTheFileJustBeforeWriting() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.xmp")
        let target = SidecarTarget(primary: url)
        _ = SidecarWriter.write(SidecarEdit(rating: 3, label: .set("Red")), to: target)
        // Another program adds develop settings in between.
        var text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        text = text.replacingOccurrences(of: "<rdf:Description ", with: #"<rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+1.00" "#)
        try Data(text.utf8).write(to: url)
        _ = SidecarWriter.write(SidecarEdit(rating: 5, label: .keep), to: target)
        let out = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(out.contains(#"crs:Exposure2012="+1.00""#))
        #expect(try XMPReader.parse(Data(out.utf8)) == XMPProperties(rating: 5, label: "Red"))
    }

    @Test func refusesAMalformedSidecarAndLeavesItAlone() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.xmp")
        let bad = Data("<rdf:RDF".utf8)
        try bad.write(to: url)
        guard case .refused = SidecarWriter.write(SidecarEdit(rating: 3, label: .keep), to: SidecarTarget(primary: url)) else {
            Issue.record("expected a refusal"); return
        }
        #expect(try Data(contentsOf: url) == bad)
    }

    @Test func fallbackIsPatchedWhenPrimaryDoesNotExist() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let primary = dir.appendingPathComponent("a.xmp"), other = dir.appendingPathComponent("a.ARW.xmp")
        try fixture("hand-written/attributes-4star-blue.xmp").write(to: other)
        let outcome = SidecarWriter.write(SidecarEdit(rating: 1, label: .keep), to: SidecarTarget(primary: primary, fallback: other))
        #expect(outcome == .written(other))
        #expect(!FileManager.default.fileExists(atPath: primary.path))
    }

    @Test func removesOnlyStaleTemps() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let stale = dir.appendingPathComponent(".a.xmp\(SidecarWriter.tempMarker)1"), fresh = dir.appendingPathComponent(".b.xmp\(SidecarWriter.tempMarker)2")
        for url in [stale, fresh] { try Data("x".utf8).write(to: url) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: stale.path)
        #expect(SidecarWriter.removeStaleTemps(in: dir) == 1)
        #expect(FileManager.default.fileExists(atPath: fresh.path))
    }

    @Test func staleTempCleanupLeavesFoldersAlone() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let tempFolder = dir.appendingPathComponent(".a.xmp\(SidecarWriter.tempMarker)dir")
        try FileManager.default.createDirectory(at: tempFolder, withIntermediateDirectories: true)
        let inner = tempFolder.appendingPathComponent("keep.txt")
        try Data("x".utf8).write(to: inner)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: tempFolder.path)
        #expect(SidecarWriter.removeStaleTemps(in: dir) == 0)
        #expect(FileManager.default.fileExists(atPath: inner.path))
    }

    @Test func aSidecarThatIsALinkIsRefusedAndLeftAlone() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("real.xmp"), link = dir.appendingPathComponent("a.xmp")
        try fixture("hand-written/attributes-4star-blue.xmp").write(to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let outcome = SidecarWriter.write(SidecarEdit(rating: 1, label: .keep), to: SidecarTarget(primary: link))
        #expect(outcome == .refused(link, reason: "Sidecar is a link"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
        #expect(try Data(contentsOf: real) == fixture("hand-written/attributes-4star-blue.xmp"))
    }

    // B-5: a FIFO with a sidecar name must not block the writer, and a huge file must not be read.
    @Test func aFIFOWithASidecarNameIsRefusedWithoutBlocking() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("a.xmp")
        try #require(mkfifo(fifo.path, 0o644) == 0)
        let outcome = SidecarWriter.write(SidecarEdit(rating: 1, label: .keep), to: SidecarTarget(primary: fifo))
        #expect(outcome == .refused(fifo, reason: "Sidecar is not a regular file"))
        let index = SidecarIndex(folder: dir)
        #expect(index.files(for: dir.appendingPathComponent("a.ARW"), preferring: .stem) == nil)
    }

    @Test func aFIFOBehindALinkIsReadAsNotRegular() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("pipe"), link = dir.appendingPathComponent("a.xmp")
        try #require(mkfifo(fifo.path, 0o644) == 0)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fifo)
        let photo = dir.appendingPathComponent("a.ARW")
        let result = SidecarReader.read(photo: photo, embeddedFallback: false, index: SidecarIndex(folder: dir), naming: .stem)
        guard case .malformed(_, let reason) = result else { Issue.record("expected malformed, got \(result)"); return }
        #expect(reason == "Sidecar is not a regular file")
    }

    @Test func aFileOverTheLimitIsRefusedBeforeItIsRead() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let big = dir.appendingPathComponent("a.xmp")
        // A sparse file: it claims 1 GB and holds no blocks, so reading it would fill memory.
        let fd = open(big.path, O_WRONLY | O_CREAT, 0o644)
        try #require(fd >= 0)
        try #require(ftruncate(fd, 1 << 30) == 0)
        close(fd)
        #expect(try SidecarReader.readBounded(big) == .tooLarge)
        let outcome = SidecarWriter.write(SidecarEdit(rating: 1, label: .keep), to: SidecarTarget(primary: big))
        #expect(outcome == .refused(big, reason: "File is too large to be a sidecar"))
    }

    @Test func theQueueKeepsWritingAfterAFIFO() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        try #require(mkfifo(dir.appendingPathComponent("bad.xmp").path, 0o644) == 0)
        let queue = SidecarWriteQueue()
        queue.submit(SidecarEdit(rating: 1, label: .keep), to: SidecarTarget(primary: dir.appendingPathComponent("bad.xmp")))
        queue.submit(SidecarEdit(rating: 3, label: .keep), to: SidecarTarget(primary: dir.appendingPathComponent("good.xmp")))
        queue.flush()
        #expect(try XMPReader.parse(Data(contentsOf: dir.appendingPathComponent("good.xmp"))).rating == 3)
    }

    @Test func atomicWriteRenameFailureCleansUpTempFile() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let targetDir = dir.appendingPathComponent("occupied.xmp")
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        do {
            try SidecarWriter.atomicWrite(Data("<x:xmpmeta/>".utf8), to: targetDir)
            Issue.record("expected rename over directory to fail")
        } catch let error as POSIXError {
            #expect(error.code == .EISDIR)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["occupied.xmp"])
    }
}

@Suite struct SidecarProcessStressTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-w-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func killingTheWriterMidWriteLeavesAWholeSidecar() throws {
        let tool = packageRoot.appendingPathComponent(".build/debug/SidecarStress")
        try #require(FileManager.default.isExecutableFile(atPath: tool.path), "build SidecarStress first (swift build)")
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.xmp")
        _ = SidecarWriter.write(SidecarEdit(rating: 1, label: .set("Red")), to: SidecarTarget(primary: url))
        let valid: Set<XMPProperties> = Set((0..<5).map { XMPProperties(rating: $0 + 1, label: ["Red", "Yellow", "Green", "Blue", "Purple"][$0]) })
        for round in 0..<25 {
            let child = Process()
            child.executableURL = tool
            child.arguments = ["crashloop", url.path]
            try child.run()
            Thread.sleep(forTimeInterval: 0.05 + Double(round % 5) * 0.03)
            kill(child.processIdentifier, SIGKILL)
            child.waitUntilExit()
            let props = try XMPReader.parse(Data(contentsOf: url))
            #expect(valid.contains(props), "round \(round): \(props)")
        }
        SidecarWriter.removeStaleTemps(in: dir, olderThan: 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["a.xmp"])
    }
}

@Suite struct QueueTests {
    @Test func aThousandDecisionsAllLand() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-q-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = SidecarWriteQueue()
        var last: [Int: Int] = [:]
        for n in 0..<1000 {
            let photo = n % 25, rating = n % 6
            queue.submit(SidecarEdit(rating: rating, label: .keep), to: SidecarTarget(primary: dir.appendingPathComponent("p\(photo).xmp")))
            last[photo] = rating
        }
        queue.flush()
        for (photo, rating) in last {
            #expect(try XMPReader.parse(Data(contentsOf: dir.appendingPathComponent("p\(photo).xmp"))).rating == rating)
        }
    }

    @Test func submitDoesNotWaitForTheDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-q-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = SidecarWriteQueue()
        let start = ContinuousClock.now
        for n in 0..<200 { queue.submit(SidecarEdit(rating: n % 6, label: .keep), to: SidecarTarget(primary: dir.appendingPathComponent("p.xmp"))) }
        #expect(ContinuousClock.now - start < .milliseconds(250))
        queue.flush()
    }
}

@Suite struct WriteFailureQueueTests {
    @Test func aFailedWriteIsKeptAndRetriedLater() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-q-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { chmod(dir.path, 0o755); try? FileManager.default.removeItem(at: dir) }
        chmod(dir.path, 0o555)
        let queue = SidecarWriteQueue()
        let target = SidecarTarget(primary: dir.appendingPathComponent("a.xmp"))
        queue.submit(SidecarEdit(rating: 2, label: .remove), to: target)
        queue.flush()
        #expect(queue.unsavedCount == 1)
        #expect(queue.retryFailed() == 1)
        queue.flush()
        #expect(queue.unsavedCount == 1)
        chmod(dir.path, 0o755)
        queue.retryFailed(); queue.flush()
        #expect(queue.unsavedCount == 0)
        #expect(FileManager.default.fileExists(atPath: target.primary.path))
    }

    @Test func aNewSubmitClearsPriorRefusedStateOnceFixed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-q-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("real.xmp")
        let link = dir.appendingPathComponent("a.xmp")
        try Data("<x:xmpmeta/>".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        let queue = SidecarWriteQueue()
        queue.submit(SidecarEdit(rating: 2, label: .keep), to: SidecarTarget(primary: link))
        queue.flush()
        #expect(queue.unsavedCount == 1)

        // Replace symlink with a normal file; submitting a new edit clears the refused status and succeeds.
        try FileManager.default.removeItem(at: link)
        queue.submit(SidecarEdit(rating: 4, label: .keep), to: SidecarTarget(primary: link))
        queue.flush()
        #expect(queue.unsavedCount == 0)
        #expect(try XMPReader.parse(Data(contentsOf: link)).rating == 4)
    }
}
