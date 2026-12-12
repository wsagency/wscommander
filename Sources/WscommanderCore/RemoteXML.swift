import Foundation

/// Small, bounded tree for the two XML protocols. Work with direct children so
/// properties in an unsuccessful WebDAV propstat never leak into a successful one.
final class RemoteXML: NSObject, XMLParserDelegate {
    let name: String
    let namespace: String?
    private(set) var value = ""
    private(set) var children = [RemoteXML]()
    private var stack = [RemoteXML]()
    private var count = 0

    private init(_ name: String, _ namespace: String? = nil) {
        self.name = name
        self.namespace = namespace
    }

    static func parse(_ data: Data, root: String) throws -> RemoteXML {
        guard let source = String(data: data, encoding: .utf8), !source.contains("<!DOCTYPE"),
              !source.utf8.contains(0) else { throw HTTPRemote.invalidResponse }
        let parser = XMLParser(data: data)
        let document = RemoteXML("")
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = document
        guard parser.parse(), parser.parserError == nil, document.stack.isEmpty, document.children.count == 1,
              let element = document.children.first, element.name == root else { throw HTTPRemote.invalidResponse }
        return element
    }

    func all(_ name: String) -> [RemoteXML] { children.filter { $0.name == name && $0.namespace == namespace } }
    subscript(_ name: String) -> String? { all(name).first?.value }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        count += 1
        guard stack.count < 32, count <= 200_000 else { parser.abortParsing(); return }
        let child = RemoteXML(elementName, namespaceURI)
        (stack.last ?? self).children.append(child)
        stack.append(child)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.value += string }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let text = String(data: CDATABlock, encoding: .utf8) else { parser.abortParsing(); return }
        stack.last?.value += text
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        _ = stack.popLast()
    }
}
