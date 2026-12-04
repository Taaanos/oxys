import Foundation

/// The properties Oxys reads from a sidecar. Anything else in the file is ignored.
public struct XMPProperties: Sendable, Hashable {
    /// `xmp:Rating`, -1 to 5. Nil when absent or not a whole number.
    public var rating: Int?
    /// `xmp:Label` exactly as written (matching is case-sensitive, F-04). Nil when absent or empty.
    public var label: String?
    /// `photomechanic:ColorClass`, 1 to 8. Nil when absent, 0 (none), or out of range.
    public var colorClass: Int?

    public init(rating: Int? = nil, label: String? = nil, colorClass: Int? = nil) {
        self.rating = rating
        self.label = label
        self.colorClass = colorClass
    }
}

public struct XMPParseError: Error, Sendable, Hashable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

/// A namespace-aware read of `xmp:Rating`, `xmp:Label`, and `photomechanic:ColorClass`. Matches by namespace URI,
/// so the `xap:` prefix of older Adobe files and any other prefix work. Handles attributes and child elements,
/// any number of `rdf:Description` blocks, and files with or without the `<?xpacket?>` wrapper.
public enum XMPReader {
    public static let xmpNamespaces: Set<String> = ["http://ns.adobe.com/xap/1.0/"]
    public static let photoMechanicNamespace = "http://ns.camerabits.com/photomechanic/1.0/"
    static let rdfNamespace = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    public static func parse(_ data: Data) throws -> XMPProperties {
        let collector = Collector()
        let parser = XMLParser(data: data)
        // Namespaces are resolved by hand: with `shouldProcessNamespaces` the parser reports attributes by
        // qualified name only and gives no prefix bindings, so attribute namespaces could not be checked.
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = collector
        guard parser.parse(), collector.sawRDF else {
            let reason = parser.parserError?.localizedDescription ?? "no rdf:RDF element"
            throw XMPParseError(message: reason)
        }
        return collector.properties
    }

    private final class Collector: NSObject, XMLParserDelegate {
        private enum Field { case rating, label, colorClass }

        var properties = XMPProperties()
        var sawRDF = false
        /// One prefix-to-URI scope per open element; the default namespace has the empty prefix.
        private var scopes: [[String: String]] = []
        /// Set while inside a recognized child element; its text accumulates here.
        private var capturing: (depth: Int, field: Field, text: String)?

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
            if uri == XMPReader.photoMechanicNamespace, local == "ColorClass" {
                return .colorClass
            }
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
            if uri == XMPReader.rdfNamespace {
                if local == "RDF" { sawRDF = true }
                if local == "Description" {
                    for (key, value) in attributes where !key.hasPrefix("xmlns") {
                        let (attrURI, attrLocal) = resolve(key, isAttribute: true)
                        if let target = field(uri: attrURI, local: attrLocal) { set(target, value) }
                    }
                }
            } else if let target = field(uri: uri, local: local) {
                capturing = (scopes.count, target, "")
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            capturing?.text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            if let capture = capturing, capture.depth == scopes.count {
                set(capture.field, capture.text)
                capturing = nil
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
    }
}
