import Foundation

/// What a write changes. Rating is always written; the label and selection sets are written, removed or left as they are.
public struct SidecarEdit: Sendable, Hashable {
    public enum LabelChange: Sendable, Hashable {
        /// Leave `xmp:Label` exactly as it is (an unknown label such as Lightroom's "Select", M-07/Q2).
        case keep
        case set(String)
        case remove
    }

    public enum SelectionSetsChange: Sendable, Hashable {
        /// Leave `dc:subject`, `lr:hierarchicalSubject`, and `digiKam:TagsList` completely untouched.
        case keep
        /// Replace only `Selection|<name>` entries (and corresponding flat words in `dc:subject`),
        /// preserving all non-Selection keywords.
        case replace(Set<String>)
    }

    public var rating: Int
    public var label: LabelChange
    public var selectionSets: SelectionSetsChange

    public init(rating: Int, label: LabelChange, selectionSets: SelectionSetsChange = .keep) {
        self.rating = min(max(rating, -1), 5)
        self.label = label
        self.selectionSets = selectionSets
    }
}

public struct XMPPatchError: Error, Sendable, Hashable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

/// Changes `xmp:Rating`, `xmp:Label`, `xmp:MetadataDate`, and (when requested) `Selection|*` entries in
/// `dc:subject`, `lr:hierarchicalSubject`, and existing `digiKam:TagsList` inside an XMP packet and keeps every other byte.
///
/// A toolkit would re-serialize the whole packet. This scans the bytes once, records where each start tag,
/// attribute value and element body sits, and then replaces, removes or inserts only those spans.
public enum XMPPatcher {
    static let xmpNamespace = "http://ns.adobe.com/xap/1.0/"
    static let dcNamespace = "http://purl.org/dc/elements/1.1/"
    static let lrNamespace = "http://ns.adobe.com/lightroom/1.0/"
    static let digikamNamespace = "http://www.digikam.org/ns/1.0/"
    static let rdfNamespace = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    static let selectionRoot = "Selection"

    /// A minimal packet for a photo's first decision: one `rdf:Description` declaring the XMP namespace.
    public static let template = Data("""
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"/>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>

        """.utf8)

    /// `existing` is the file's current bytes, or nil to start from the template. Throws when the bytes are not
    /// an XMP packet this can patch safely; the caller then leaves the file alone.
    public static func patch(_ existing: Data?, edit: SidecarEdit, date: Date) throws -> Data {
        let sourceData = existing ?? template
        let bytes = [UInt8](sourceData)
        let doc = try Scanner(bytes).scan()
        var wanted: [(name: String, value: String?)] = [("Rating", String(edit.rating))]
        switch edit.label {
        case .keep: break
        case .set(let name): wanted.append(("Label", name))
        case .remove: wanted.append(("Label", nil))
        }
        wanted.append(("MetadataDate", metadataDate(date)))

        var edits: [Edit] = []
        var missingAttributes: [(name: String, value: String)] = []
        for (name, value) in wanted {
            var found = false
            for element in doc.elements where element.isRDFDescription {
                for attr in element.attributes where doc.isXMP(attr.name, in: element) == name {
                    found = true
                    if let value { edits.append(Edit(range: attr.value, text: escape(value))) }
                    else { edits.append(Edit(range: attr.span, text: "")) }
                }
            }
            for element in doc.elements where doc.isXMPChild(element) == name {
                found = true
                if let value { edits.append(element.setText(escape(value))) }
                else { edits.append(Edit(range: element.removalSpan(in: bytes), text: "")) }
            }
            if !found, let value { missingAttributes.append((name, value)) }
        }

        var missingChildren: [MissingBag] = []
        if case .replace(let targetNames) = edit.selectionSets {
            let existingBags = BagReader.read(sourceData)
            let (newSubjects, newHierarchical, newTagsList) = mergeSelectionSets(
                existingSubjects: existingBags.subjects,
                existingHierarchical: existingBags.hierarchical,
                existingTagsList: existingBags.tagsList,
                targetNames: targetNames
            )
            let rdfPrefix = doc.rdfPrefix()

            let bagSpecs: [(namespace: String, defaultPrefix: String, localName: String, items: [String], addIfMissing: Bool)] = [
                (dcNamespace, "dc", "subject", newSubjects, true),
                (lrNamespace, "lr", "hierarchicalSubject", newHierarchical, true),
                (digikamNamespace, "digiKam", "TagsList", newTagsList, false),
            ]
            for spec in bagSpecs {
                let matches = doc.elements.filter { doc.isChild($0, namespace: spec.namespace, localName: spec.localName) }
                if !matches.isEmpty {
                    for (index, element) in matches.enumerated() {
                        if index == 0, !spec.items.isEmpty {
                            edits.append(element.setText(formatBag(spec.items, rdfPrefix: rdfPrefix)))
                        } else {
                            edits.append(Edit(range: element.removalSpan(in: bytes), text: ""))
                        }
                    }
                } else if spec.addIfMissing, !spec.items.isEmpty {
                    missingChildren.append(MissingBag(
                        namespace: spec.namespace,
                        defaultPrefix: spec.defaultPrefix,
                        localName: spec.localName,
                        body: formatBag(spec.items, rdfPrefix: rdfPrefix)
                    ))
                }
            }
        }

        if !missingAttributes.isEmpty || !missingChildren.isEmpty {
            edits.append(contentsOf: try doc.insertions(attributes: missingAttributes, children: missingChildren))
        }

        var out = bytes
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            out.replaceSubrange(edit.range, with: Array(edit.text.utf8))
        }
        return Data(out)
    }

    struct MissingBag {
        var namespace: String
        var defaultPrefix: String
        var localName: String
        var body: String
    }

    private static func formatBag(_ items: [String], rdfPrefix: String) -> String {
        let lines = items.map { "     <\(rdfPrefix)li>\(escape($0))</\(rdfPrefix)li>" }.joined(separator: "\n")
        return "\n    <\(rdfPrefix)Bag>\n\(lines)\n    </\(rdfPrefix)Bag>\n   "
    }

    private static func mergeSelectionSets(
        existingSubjects: [String],
        existingHierarchical: [String],
        existingTagsList: [String],
        targetNames: Set<String>
    ) -> (subjects: [String], hierarchical: [String], tagsList: [String]) {
        let prefixPipe = "\(selectionRoot)|"
        let prefixSlash = "\(selectionRoot)/"

        var oldSelectionNames = Set<String>()
        var foreignHierarchical: [String] = []
        for entry in existingHierarchical {
            if entry.hasPrefix(prefixPipe) {
                let name = String(entry.dropFirst(prefixPipe.count))
                if !name.isEmpty { oldSelectionNames.insert(name) }
            } else {
                foreignHierarchical.append(entry)
            }
        }

        var foreignComponents = Set<String>()
        for entry in foreignHierarchical {
            for part in entry.split(separator: "|") {
                foreignComponents.insert(String(part))
            }
        }

        let sortedTargets = targetNames.sorted()
        let newHierarchical = foreignHierarchical + sortedTargets.map { "\(prefixPipe)\($0)" }

        let removedNames = oldSelectionNames.subtracting(targetNames)
        var removableWords = removedNames
        if sortedTargets.isEmpty {
            removableWords.insert(selectionRoot)
        }
        removableWords.subtract(foreignComponents)

        var newSubjects: [String] = []
        for word in existingSubjects {
            if removableWords.contains(word) { continue }
            if word.hasPrefix(prefixSlash) {
                let legacyName = String(word.dropFirst(prefixSlash.count))
                if !targetNames.contains(legacyName) && (removedNames.contains(legacyName) || existingHierarchical.isEmpty) {
                    continue
                }
            }
            if !newSubjects.contains(word) { newSubjects.append(word) }
        }
        if !sortedTargets.isEmpty {
            if !newSubjects.contains(selectionRoot) { newSubjects.append(selectionRoot) }
            for name in sortedTargets where !newSubjects.contains(name) {
                newSubjects.append(name)
            }
        }

        var newTagsList: [String] = existingTagsList.filter { !$0.hasPrefix(prefixSlash) }
        for name in sortedTargets {
            let entry = "\(prefixSlash)\(name)"
            if !newTagsList.contains(entry) { newTagsList.append(entry) }
        }

        return (newSubjects, newHierarchical, newTagsList)
    }

    /// `2026-10-01T20:30:00+02:00`, the form Lightroom writes.
    static func metadataDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
        return formatter.string(from: date)
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    struct Edit {
        var range: Range<Int>
        var text: String
    }

    struct Attribute {
        var name: String
        /// Leading whitespace through the closing quote: what removing the attribute deletes.
        var span: Range<Int>
        /// Between the quotes.
        var value: Range<Int>
    }

    struct Element {
        /// A finalized XML element is either self-closing (`<tag/>`) or paired with an explicit closing tag (`</tag>`).
        enum Closing {
            case selfClosing
            case paired(Range<Int>)
        }

        var name: String
        var parent: Int?
        /// Prefix to namespace URI in force on this element, the default namespace under "".
        var scope: [String: String]
        var attributes: [Attribute]
        var open: Range<Int>
        /// Where a new attribute goes: the `>` or `/>` that ends the start tag.
        var insertAt: Int
        var closing: Closing
        var isRDFDescription: Bool

        func setText(_ text: String) -> Edit {
            switch closing {
            case .selfClosing:
                Edit(range: open, text: "<\(name)>\(text)</\(name)>")
            case .paired(let close):
                Edit(range: open.upperBound..<close.lowerBound, text: text)
            }
        }

        /// The element, and the indentation before it, so removing it leaves no blank line behind.
        func removalSpan(in bytes: [UInt8]) -> Range<Int> {
            var start = open.lowerBound
            while start > 0, bytes[start - 1] == 0x20 || bytes[start - 1] == 0x09 { start -= 1 }
            if start > 0, bytes[start - 1] == 0x0A { start -= 1; if start > 0, bytes[start - 1] == 0x0D { start -= 1 } }
            let end = switch closing {
            case .selfClosing: open.upperBound
            case .paired(let close): close.upperBound
            }
            return start..<end
        }
    }

    struct Document {
        var elements: [Element]

        func resolve(_ qname: String, in element: Element, isAttribute: Bool) -> (uri: String?, local: String) {
            let parts = qname.split(separator: ":", maxSplits: 1).map(String.init)
            let (prefix, local) = parts.count == 2 ? (parts[0], parts[1]) : ("", qname)
            if prefix.isEmpty && isAttribute { return (nil, local) }
            return (element.scope[prefix], local)
        }

        /// The local name when `attr` is in the XMP namespace and one of ours.
        func isXMP(_ attr: String, in element: Element) -> String? {
            let (uri, local) = resolve(attr, in: element, isAttribute: true)
            return uri == xmpNamespace ? local : nil
        }

        /// The local name when `element` is a direct child of an `rdf:Description`, in the XMP namespace.
        func isXMPChild(_ element: Element) -> String? {
            guard let parent = element.parent, elements[parent].isRDFDescription else { return nil }
            let (uri, local) = resolve(element.name, in: element, isAttribute: false)
            return uri == xmpNamespace ? local : nil
        }

        func isChild(_ element: Element, namespace: String, localName: String) -> Bool {
            guard let parent = element.parent, elements[parent].isRDFDescription else { return false }
            let (uri, local) = resolve(element.name, in: element, isAttribute: false)
            return uri == namespace && local == localName
        }

        func rdfPrefix() -> String {
            guard let rdf = elements.first(where: { resolve($0.name, in: $0, isAttribute: false) == (rdfNamespace, "RDF") }) else {
                return "rdf:"
            }
            return rdf.name.split(separator: ":").dropLast().first.map { $0 + ":" } ?? ""
        }

        private func uniquePrefix(default preferred: String, for uri: String, in scope: [String: String]) -> (prefix: String, needsDeclaration: Bool) {
            if let existing = scope.filter({ !$0.key.isEmpty && $0.value == uri }).keys.min() {
                return (existing, false)
            }
            var prefix = preferred
            var n = 1
            while let bound = scope[prefix], bound != uri {
                n += 1
                prefix = "\(preferred)\(n)"
            }
            return (prefix, true)
        }

        /// Adds missing XMP attributes and bag child elements to the first `rdf:Description` that has the XMP
        /// namespace in scope (or the first `rdf:Description`, or a new one). Combines attribute and child edits
        /// into a single `Edit` when expanding a self-closing `rdf:Description` so ranges never overlap.
        func insertions(attributes missingAttributes: [(name: String, value: String)], children missingChildren: [MissingBag]) throws -> [Edit] {
            let target = elements.first(where: { $0.isRDFDescription && $0.scope.contains(where: { !$0.key.isEmpty && $0.value == xmpNamespace }) })
                ?? elements.first(where: { $0.isRDFDescription })

            guard let target else {
                guard let rdf = elements.first(where: { resolve($0.name, in: $0, isAttribute: false) == (rdfNamespace, "RDF") }),
                      case .paired(let close) = rdf.closing else {
                    throw XMPPatchError(message: "no rdf:RDF element to add a description to")
                }
                let prefix = rdfPrefix()
                var declarations = ""
                var attrText = ""
                if !missingAttributes.isEmpty {
                    declarations += " xmlns:xmp=\"\(xmpNamespace)\""
                    attrText = missingAttributes.map { " xmp:\($0.name)=\"\(escape($0.value))\"" }.joined()
                }
                var declared = Set<String>()
                var childText = ""
                for child in missingChildren {
                    if declared.insert(child.namespace).inserted {
                        declarations += " xmlns:\(child.defaultPrefix)=\"\(child.namespace)\""
                    }
                    childText += "\n   <\(child.defaultPrefix):\(child.localName)>\(child.body)</\(child.defaultPrefix):\(child.localName)>"
                }
                let text: String
                if childText.isEmpty {
                    text = "<\(prefix)Description \(prefix)about=\"\"\(declarations)\(attrText)/>\n"
                } else {
                    text = "<\(prefix)Description \(prefix)about=\"\"\(declarations)\(attrText)>\(childText)\n  </\(prefix)Description>\n"
                }
                return [Edit(range: close.lowerBound..<close.lowerBound, text: text)]
            }

            var scope = target.scope
            var attrText = ""
            if !missingAttributes.isEmpty {
                let (xmpPrefix, needsDecl) = uniquePrefix(default: "xmp", for: xmpNamespace, in: scope)
                if needsDecl {
                    attrText += " xmlns:\(xmpPrefix)=\"\(xmpNamespace)\""
                    scope[xmpPrefix] = xmpNamespace
                }
                attrText += missingAttributes.map { " \(xmpPrefix):\($0.name)=\"\(escape($0.value))\"" }.joined()
            }

            var childText = ""
            for child in missingChildren {
                let (prefix, needsDecl) = uniquePrefix(default: child.defaultPrefix, for: child.namespace, in: scope)
                if needsDecl {
                    attrText += " xmlns:\(prefix)=\"\(child.namespace)\""
                    scope[prefix] = child.namespace
                }
                childText += "\n   <\(prefix):\(child.localName)>\(child.body)</\(prefix):\(child.localName)>"
            }

            if childText.isEmpty {
                return attrText.isEmpty ? [] : [Edit(range: target.insertAt..<target.insertAt, text: attrText)]
            }

            switch target.closing {
            case .selfClosing:
                return [Edit(range: target.insertAt..<target.open.upperBound, text: "\(attrText)>\(childText)\n  </\(target.name)>")]
            case .paired(let close):
                var result: [Edit] = []
                if !attrText.isEmpty {
                    result.append(Edit(range: target.insertAt..<target.insertAt, text: attrText))
                }
                result.append(Edit(range: close.lowerBound..<close.lowerBound, text: "\(childText)\n  "))
                return result
            }
        }
    }

    private final class BagReader: NSObject, XMLParserDelegate {
        private enum BagField { case subject, hierarchical, tagsList }

        var subjects: [String] = []
        var hierarchical: [String] = []
        var tagsList: [String] = []

        private var scopes: [[String: String]] = []
        private var activeBag: (depth: Int, field: BagField)?
        private var capturingItem: (depth: Int, field: BagField, text: String)?

        static func read(_ data: Data) -> (subjects: [String], hierarchical: [String], tagsList: [String]) {
            let reader = BagReader()
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = false
            parser.shouldResolveExternalEntities = false
            parser.delegate = reader
            _ = parser.parse()
            return (reader.subjects, reader.hierarchical, reader.tagsList)
        }

        private func resolve(_ qualified: String) -> (uri: String?, local: String) {
            let parts = qualified.split(separator: ":", maxSplits: 1).map(String.init)
            let (prefix, local) = parts.count == 2 ? (parts[0], parts[1]) : ("", qualified)
            for scope in scopes.reversed() {
                if let uri = scope[prefix] { return (uri, local) }
            }
            return (nil, local)
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            var scope: [String: String] = [:]
            for (key, value) in attributes {
                if key == "xmlns" { scope[""] = value }
                else if key.hasPrefix("xmlns:") { scope[String(key.dropFirst(6))] = value }
            }
            scopes.append(scope)
            let (uri, local) = resolve(elementName)
            if uri == XMPPatcher.rdfNamespace, local == "li", let bag = activeBag {
                capturingItem = (scopes.count, bag.field, "")
            } else if uri == XMPPatcher.dcNamespace, local == "subject" {
                activeBag = (scopes.count, .subject)
            } else if uri == XMPPatcher.lrNamespace, local == "hierarchicalSubject" {
                activeBag = (scopes.count, .hierarchical)
            } else if uri == XMPPatcher.digikamNamespace, local == "TagsList" {
                activeBag = (scopes.count, .tagsList)
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            capturingItem?.text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            if let item = capturingItem, item.depth == scopes.count {
                let value = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    switch item.field {
                    case .subject: if !subjects.contains(value) { subjects.append(value) }
                    case .hierarchical: if !hierarchical.contains(value) { hierarchical.append(value) }
                    case .tagsList: if !tagsList.contains(value) { tagsList.append(value) }
                    }
                }
                capturingItem = nil
            }
            if let bag = activeBag, bag.depth == scopes.count {
                activeBag = nil
            }
            scopes.removeLast()
        }
    }

    /// One pass over the bytes. UTF-8 (or ASCII) only: a UTF-16 packet is refused rather than guessed at.
    struct Scanner {
        private struct PendingElement {
            var name: String
            var parent: Int?
            var scope: [String: String]
            var attributes: [Attribute]
            var open: Range<Int>
            var insertAt: Int
            var closing: Element.Closing?
            var isRDFDescription: Bool
        }

        let b: [UInt8]
        init(_ bytes: [UInt8]) { b = bytes }

        func scan() throws -> Document {
            guard !b.prefix(512).contains(0) else { throw XMPPatchError(message: "not a UTF-8 XMP packet") }
            var pending: [PendingElement] = []
            var stack: [Int] = []
            var i = 0
            while i < b.count {
                guard b[i] == 0x3C else { i += 1; continue }
                if starts(i, "<!--") { i = try find("-->", from: i + 4) + 3 }
                else if starts(i, "<![CDATA[") { i = try find("]]>", from: i + 9) + 3 }
                else if starts(i, "<?") { i = try find("?>", from: i + 2) + 2 }
                else if starts(i, "<!") { throw XMPPatchError(message: "a DOCTYPE in an XMP packet") }
                else if starts(i, "</") {
                    let end = try find(">", from: i)
                    guard let top = stack.popLast() else { throw XMPPatchError(message: "unbalanced end tag") }
                    pending[top].closing = .paired(i..<(end + 1))
                    i = end + 1
                } else {
                    var (element, next) = try startTag(at: i, parent: stack.last, scope: stack.last.map { pending[$0].scope } ?? [:])
                    let (uri, local) = (element.scope[prefix(of: element.name)], element.name.split(separator: ":").last.map(String.init))
                    element.isRDFDescription = uri == rdfNamespace && local == "Description"
                    pending.append(element)
                    if element.closing == nil { stack.append(pending.count - 1) }
                    i = next
                }
            }
            guard stack.isEmpty else { throw XMPPatchError(message: "unclosed element") }
            let elements = try pending.map { e -> Element in
                guard let closing = e.closing else { throw XMPPatchError(message: "unclosed element") }
                return Element(name: e.name, parent: e.parent, scope: e.scope, attributes: e.attributes,
                               open: e.open, insertAt: e.insertAt, closing: closing, isRDFDescription: e.isRDFDescription)
            }
            return Document(elements: elements)
        }

        private func prefix(of qname: String) -> String {
            qname.contains(":") ? String(qname.split(separator: ":", maxSplits: 1)[0]) : ""
        }

        private func starts(_ i: Int, _ s: StaticString) -> Bool {
            let n = s.utf8CodeUnitCount
            guard i + n <= b.count else { return false }
            return s.withUTF8Buffer { buf in (0..<n).allSatisfy { b[i + $0] == buf[$0] } }
        }

        private func find(_ s: StaticString, from: Int) throws -> Int {
            var i = from
            while i < b.count { if starts(i, s) { return i }; i += 1 }
            throw XMPPatchError(message: "unterminated markup")
        }

        private func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }

        private func startTag(at start: Int, parent: Int?, scope inherited: [String: String]) throws -> (PendingElement, Int) {
            var i = start + 1
            let nameStart = i
            while i < b.count, !isSpace(b[i]), b[i] != 0x2F, b[i] != 0x3E { i += 1 }
            guard i > nameStart, i < b.count else { throw XMPPatchError(message: "bad start tag") }
            let name = String(decoding: b[nameStart..<i], as: UTF8.self)
            var attributes: [Attribute] = []
            var scope = inherited
            while true {
                let wsStart = i
                while i < b.count, isSpace(b[i]) { i += 1 }
                guard i < b.count else { throw XMPPatchError(message: "unterminated start tag") }
                if b[i] == 0x3E || b[i] == 0x2F { break }
                let attrStart = i
                while i < b.count, !isSpace(b[i]), b[i] != 0x3D { i += 1 }
                let attrName = String(decoding: b[attrStart..<i], as: UTF8.self)
                while i < b.count, isSpace(b[i]) { i += 1 }
                guard i < b.count, b[i] == 0x3D else { throw XMPPatchError(message: "attribute without a value") }
                i += 1
                while i < b.count, isSpace(b[i]) { i += 1 }
                guard i < b.count, b[i] == 0x22 || b[i] == 0x27 else { throw XMPPatchError(message: "unquoted attribute") }
                let quote = b[i]
                let valueStart = i + 1
                i = valueStart
                while i < b.count, b[i] != quote { i += 1 }
                guard i < b.count else { throw XMPPatchError(message: "unterminated attribute") }
                attributes.append(Attribute(name: attrName, span: wsStart..<(i + 1), value: valueStart..<i))
                i += 1
                let value = String(decoding: b[valueStart..<(i - 1)], as: UTF8.self)
                if attrName == "xmlns" { scope[""] = value } else if attrName.hasPrefix("xmlns:") { scope[String(attrName.dropFirst(6))] = value }
            }
            let insertAt = i
            let selfClosing = b[i] == 0x2F
            if selfClosing { i += 1 }
            guard i < b.count, b[i] == 0x3E else { throw XMPPatchError(message: "bad start tag end") }
            let element = PendingElement(name: name, parent: parent, scope: scope, attributes: attributes,
                                         open: start..<(i + 1), insertAt: insertAt,
                                         closing: selfClosing ? .selfClosing : nil, isRDFDescription: false)
            return (element, i + 1)
        }
    }
}
