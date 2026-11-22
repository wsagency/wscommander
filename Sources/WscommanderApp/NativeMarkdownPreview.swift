import AppKit

actor NativeMarkdownPreview {
    static let shared = NativeMarkdownPreview()
    static let maximumBytes = 1024 * 1024

    enum PreviewError: LocalizedError {
        case tooLarge
        case cannotRender

        var errorDescription: String? {
            switch self {
            case .tooLarge:
                String(localized: "This document is too large to render as Markdown.", comment: "Status for a Markdown preview above its rendering limit.")
            case .cannotRender:
                String(localized: "This document could not be rendered as Markdown.", comment: "Status when the Markdown preview could not be rendered.")
            }
        }
    }

    func parse(_ source: String) throws -> AttributedString {
        guard source.utf8.count <= Self.maximumBytes else { throw PreviewError.tooLarge }
        try Task.checkCancellation()
        let markdown = try AttributedString(markdown: source, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .throwError
        ))
        guard markdown.runs.prefix(20_001).count <= 20_000 else { throw PreviewError.tooLarge }
        return markdown
    }

    @MainActor
    static func makeTextView() -> NSTextView {
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.importsGraphics = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 14, height: 12)
        view.setAccessibilityLabel(String(localized: "Markdown preview", comment: "Accessibility label for the native Markdown preview."))
        return view
    }

    /// Project only local text and visual attributes into AppKit. In particular, no attachments,
    /// link destinations or HTML go through an HTML importer or become interactive.
    @MainActor
    static func display(_ markdown: AttributedString, in view: NSTextView, fontSize: CGFloat) {
        let output = NSMutableAttributedString(string: "")
        let baseSize = max(12, fontSize)
        var previousBlock: Int?
        var previousTableRow: Int?
        var endsInNewline = true
        var listedItems: Set<Int> = []

        output.beginEditing()
        for run in markdown.runs {
            let components = run.presentationIntent?.components ?? []
            let block = components.first?.identity
            let inline = run.inlinePresentationIntent ?? []
            var size = baseSize
            var bold = inline.contains(.stronglyEmphasized)
            var monospace = inline.contains(.code) || inline.contains(.inlineHTML) || inline.contains(.blockHTML)
            var quotation = false
            var indent = 0.0
            var listItem: (identity: Int, ordinal: Int, ordered: Bool)?
            var tableRow: Int?
            for (index, component) in components.enumerated() {
                switch component.kind {
                case .header(let level):
                    size += max(2, 14 - CGFloat(level) * 2)
                    bold = true
                case .codeBlock:
                    monospace = true
                    indent += 12
                case .blockQuote:
                    quotation = true
                    indent += 14
                case .listItem(let ordinal):
                    indent += 16
                    if listItem == nil, components.indices.contains(index + 1) {
                        listItem = (component.identity, ordinal, components[index + 1].kind == .orderedList)
                    }
                case .tableHeaderRow:
                    bold = true
                    tableRow = component.identity
                case .tableRow:
                    tableRow = component.identity
                default: break
                }
            }

            let weight: NSFont.Weight = bold ? .bold : .regular
            var font = monospace ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                : NSFont.systemFont(ofSize: size, weight: weight)
            if inline.contains(.emphasized) || run.imageURL != nil {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = tableRow != nil || monospace ? 3 : 8
            paragraph.headIndent = indent
            paragraph.firstLineHeadIndent = indent
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font, .paragraphStyle: paragraph,
                .foregroundColor: quotation || run.imageURL != nil ? NSColor.secondaryLabelColor : NSColor.labelColor
            ]
            if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if inline.contains(.code) { attributes[.backgroundColor] = NSColor.quaternaryLabelColor }

            if block != previousBlock && output.length > 0 {
                if let tableRow, tableRow == previousTableRow {
                    output.append(NSAttributedString(string: "   │   ", attributes: attributes))
                } else if !endsInNewline {
                    output.append(NSAttributedString(string: "\n", attributes: attributes))
                }
            }
            if let listItem, listedItems.insert(listItem.identity).inserted {
                let marker = listItem.ordered ? "\(listItem.ordinal). " : "• "
                output.append(NSAttributedString(string: marker, attributes: attributes))
            }
            let text = String(markdown[run.range].characters)
            output.append(NSAttributedString(string: text, attributes: attributes))
            previousBlock = block
            previousTableRow = tableRow
            endsInNewline = text.hasSuffix("\n")
        }
        output.endEditing()
        view.textStorage?.setAttributedString(output)
    }
}
