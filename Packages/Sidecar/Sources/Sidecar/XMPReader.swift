import Foundation

/// The properties Oxys reads from a sidecar. Anything else in the file is ignored.
public struct XMPProperties: Sendable, Hashable {
    /// `xmp:Rating`, -1 to 5. Nil when absent or not a whole number.
    public var rating: Int?
    /// `xmp:Label` exactly as written (matching is case-sensitive, F-04). Nil when absent or empty.
    public var label: String?
    /// `photomechanic:ColorClass`, 1 to 8. Nil when absent, 0 (none), or out of range.
    public var colorClass: Int?
    /// Flat keywords from `dc:subject` in order, trimmed and deduplicated.
    public var subjects: [String]
    /// Hierarchical keywords from `lr:hierarchicalSubject` in order, trimmed and deduplicated.
    public var hierarchicalSubjects: [String]

    public init(rating: Int? = nil, label: String? = nil, colorClass: Int? = nil,
                subjects: [String] = [], hierarchicalSubjects: [String] = []) {
        self.rating = rating
        self.label = label
        self.colorClass = colorClass
        self.subjects = subjects
        self.hierarchicalSubjects = hierarchicalSubjects
    }
}

public struct XMPParseError: Error, Sendable, Hashable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

struct XMPParsedBags: Sendable, Equatable {
    var subjects: [String]
    var hierarchical: [String]
    var tagsList: [String]

    init(subjects: [String] = [], hierarchical: [String] = [], tagsList: [String] = []) {
        self.subjects = subjects
        self.hierarchical = hierarchical
        self.tagsList = tagsList
    }
}

struct XMPParsedPacket: Sendable, Equatable {
    var properties: XMPProperties
    var digikamTagsList: [String]

    var bags: XMPParsedBags {
        XMPParsedBags(
            subjects: properties.subjects,
            hierarchical: properties.hierarchicalSubjects,
            tagsList: digikamTagsList
        )
    }
}

/// A namespace-aware read of `xmp:Rating`, `xmp:Label`, `photomechanic:ColorClass`, `dc:subject`, and
/// `lr:hierarchicalSubject`. Matches by namespace URI, so the `xap:` prefix of older Adobe files and any other prefix
/// work. Handles attributes and child elements, any number of `rdf:Description` blocks, and files with or without the
/// `<?xpacket?>` wrapper.
public enum XMPReader {
    public static let xmpNamespaces: Set<String> = [XMPNamespaces.xmp]
    public static let photoMechanicNamespace = XMPNamespaces.photoMechanic
    public static let dcNamespace = XMPNamespaces.dc
    public static let lrNamespace = XMPNamespaces.lr
    public static let digikamNamespace = XMPNamespaces.digikam
    static let rdfNamespace = XMPNamespaces.rdf

    public static func parse(_ data: Data) throws -> XMPProperties {
        try parsePacket(data).properties
    }

    static func parsePacket(_ data: Data) throws -> XMPParsedPacket {
        let (collector, parser, ok) = runParser(data)
        guard ok, collector.sawRDF else {
            let reason = parser.parserError?.localizedDescription ?? "no rdf:RDF element"
            throw XMPParseError(message: reason)
        }
        return XMPParsedPacket(properties: collector.properties, digikamTagsList: collector.digikamTagsList)
    }

    static func parseBagsLenient(_ data: Data) -> XMPParsedBags {
        let (collector, _, _) = runParser(data)
        return XMPParsedBags(
            subjects: collector.properties.subjects,
            hierarchical: collector.properties.hierarchicalSubjects,
            tagsList: collector.digikamTagsList
        )
    }

    private static func runParser(_ data: Data) -> (Collector, XMLParser, Bool) {
        let collector = Collector()
        let parser = XMLParser(data: data)
        // Namespaces are resolved by hand: with `shouldProcessNamespaces` the parser reports attributes by
        // qualified name only and gives no prefix bindings, so attribute namespaces could not be checked.
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = collector
        let ok = parser.parse()
        return (collector, parser, ok)
    }

    private final class Collector: NSObject, XMLParserDelegate {
        private enum Field { case rating, label, colorClass }
        private enum BagField { case subject, hierarchicalSubject, digikamTagsList }

        var properties = XMPProperties()
        var digikamTagsList: [String] = []
        var sawRDF = false
        /// One prefix-to-URI scope per open element; the default namespace has the empty prefix.
        private var scopes: [[String: String]] = []
        /// Active bag container (`dc:subject`, `lr:hierarchicalSubject`, or `digiKam:TagsList`) and its element depth.
        private var activeBag: (depth: Int, field: BagField)?
        /// Set while inside a recognized child element or `rdf:li` inside an active bag; its text accumulates here.
        private var capturing: (depth: Int, field: Field, text: String)?
        private var capturingBagItem: (depth: Int, field: BagField, text: String)?

        private func resolve(_ qualified: String, isAttribute: Bool) -> (uri: String?, local: String) {
            let parts = qualified.split(separator: ":", maxSplits: 1).map(String.init)
            let (prefix, local) = parts.count == 2 ? (parts[0], parts[1]) : ("", qualified)
            // An unprefixed attribute has no namespace; an unprefixed element takes the default one.
            if prefix.isEmpty && isAttribute { return (nil, local) }
            for scope in scopes.reversed() { if let uri = scope[prefix] { return (uri, local) } }
            return (nil, local)
        }

        private func field(uri: String?, local: String) -> Field? {
            guard let uri else { return nil }
            if XMPReader.xmpNamespaces.contains(uri) {
                switch local {
                case "Rating": return .rating
                case "Label": return .label
                default: return nil
                }
            }
            if uri == XMPNamespaces.photoMechanic, local == "ColorClass" {
                return .colorClass
            }
            return nil
        }

        private func bagField(uri: String?, local: String) -> BagField? {
            guard let uri else { return nil }
            if uri == XMPNamespaces.dc, local == "subject" { return .subject }
            if uri == XMPNamespaces.lr, local == "hierarchicalSubject" { return .hierarchicalSubject }
            if uri == XMPNamespaces.digikam, local == "TagsList" { return .digikamTagsList }
            return nil
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            var scope: [String: String] = [:]
            for (key, value) in attributes {
                if key == "xmlns" { scope[""] = value } else if key.hasPrefix("xmlns:") { scope[String(key.dropFirst(6))] = value }
            }
            scopes.append(scope)
            let (uri, local) = resolve(elementName, isAttribute: false)
            if uri == XMPNamespaces.rdf {
                if local == "RDF" { sawRDF = true }
                if local == "Description" {
                    for (key, value) in attributes where !key.hasPrefix("xmlns") {
                        let (attrURI, attrLocal) = resolve(key, isAttribute: true)
                        if let target = field(uri: attrURI, local: attrLocal) { set(target, value) }
                    }
                } else if local == "li", let bag = activeBag {
                    capturingBagItem = (scopes.count, bag.field, "")
                }
            } else if let bagTarget = bagField(uri: uri, local: local) {
                activeBag = (scopes.count, bagTarget)
            } else if let target = field(uri: uri, local: local) {
                capturing = (scopes.count, target, "")
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            capturing?.text += string
            capturingBagItem?.text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            if let capture = capturing, capture.depth == scopes.count {
                set(capture.field, capture.text)
                capturing = nil
            }
            if let item = capturingBagItem, item.depth == scopes.count {
                appendBagItem(item.field, item.text)
                capturingBagItem = nil
            }
            if let bag = activeBag, bag.depth == scopes.count {
                activeBag = nil
            }
            scopes.removeLast()
        }

        private func set(_ field: Field, _ raw: String) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            switch field {
            case .rating:
                if let n = Int(value) { properties.rating = min(max(n, -1), 5) }
            case .label:
                properties.label = value.isEmpty ? nil : value
            case .colorClass:
                if let n = Int(value), (1...8).contains(n) { properties.colorClass = n }
                else if value == "0" { properties.colorClass = nil }
            }
        }

        private func appendBagItem(_ field: BagField, _ raw: String) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            switch field {
            case .subject:
                if !properties.subjects.contains(value) { properties.subjects.append(value) }
            case .hierarchicalSubject:
                if !properties.hierarchicalSubjects.contains(value) { properties.hierarchicalSubjects.append(value) }
            case .digikamTagsList:
                if !digikamTagsList.contains(value) { digikamTagsList.append(value) }
            }
        }
    }
}
