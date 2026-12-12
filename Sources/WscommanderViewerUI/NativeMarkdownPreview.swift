import AppKit
import WscommanderCore

// MARK: - Syntax Highlight Palette & AppKit Styler

@MainActor
enum SyntaxHighlightPalette {
    static func color(for kind: SyntaxTokenKind) -> NSColor {
        switch kind {
        case .keyword: return keywordColor
        case .type: return typeColor
        case .string: return stringColor
        case .number: return numberColor
        case .comment: return commentColor
        case .attribute: return attributeColor
        case .property: return propertyColor
        case .tag: return tagColor
        case .diffAdded: return diffAddedColor
        case .diffRemoved: return diffRemovedColor
        case .diffHeader: return diffHeaderColor
        }
    }

    private static let keywordColor = dynamic(light: (0.608, 0.137, 0.576), dark: (0.988, 0.373, 0.639))
    private static let typeColor = dynamic(light: (0.110, 0.275, 0.580), dark: (0.365, 0.847, 1.000))
    private static let stringColor = dynamic(light: (0.769, 0.102, 0.086), dark: (0.988, 0.416, 0.365))
    private static let numberColor = dynamic(light: (0.110, 0.000, 0.812), dark: (0.816, 0.749, 0.412))
    private static let commentColor = dynamic(light: (0.365, 0.424, 0.475), dark: (0.490, 0.545, 0.604))
    private static let attributeColor = dynamic(light: (0.494, 0.275, 0.125), dark: (0.855, 0.569, 0.337))
    private static let propertyColor = dynamic(light: (0.196, 0.427, 0.455), dark: (0.404, 0.718, 0.643))
    private static let tagColor = dynamic(light: (0.294, 0.129, 0.690), dark: (0.631, 0.404, 0.902))
    private static let diffAddedColor = dynamic(light: (0.078, 0.478, 0.184), dark: (0.337, 0.827, 0.392))
    private static let diffRemovedColor = dynamic(light: (0.702, 0.114, 0.157), dark: (0.973, 0.318, 0.286))
    private static let diffHeaderColor = dynamic(light: (0.020, 0.314, 0.682), dark: (0.475, 0.753, 1.000))

    private static func dynamic(light: (CGFloat, CGFloat, CGFloat),
                                dark: (CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let (r, g, b) = isDark ? dark : light
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        }
    }
}

@MainActor
package enum SyntaxHighlightStyler {
    /// Builds an attributed string with monospaced `font` and syntax-colored foreground ranges.
    package static func attributedString(for text: String, language: SyntaxLanguage?, font: NSFont) -> NSAttributedString {
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.textColor
        ]
        let attributed = NSMutableAttributedString(string: text, attributes: baseAttributes)
        guard let language else { return attributed }
        let tokens = SyntaxHighlighter.tokenize(text, language: language)
        guard !tokens.isEmpty else { return attributed }
        let length = attributed.length
        attributed.beginEditing()
        for token in tokens where NSMaxRange(token.range) <= length {
            attributed.addAttribute(.foregroundColor, value: SyntaxHighlightPalette.color(for: token.kind), range: token.range)
        }
        attributed.endEditing()
        return attributed
    }

    /// Applies syntax colors via layout/rendering attributes so plain-text `textStorage`, undo history, and `string` remain untouched.
    package static func applyTokens(_ tokens: [SyntaxToken], expectedUTF16Length: Int, to textView: NSTextView) {
        guard (textView.string as NSString).length == expectedUTF16Length else { return }

        if let textLayoutManager = textView.textLayoutManager,
           let contentStorage = textLayoutManager.textContentManager as? NSTextContentStorage {
            let documentRange = contentStorage.documentRange
            if !documentRange.isEmpty {
                textLayoutManager.removeRenderingAttribute(.foregroundColor, for: documentRange)
            }
            guard expectedUTF16Length > 0, !tokens.isEmpty else {
                textView.needsDisplay = true
                return
            }
            var cursorOffset = 0
            var cursorLocation = documentRange.location
            for token in tokens {
                let startOffset = token.range.location
                let endOffset = NSMaxRange(token.range)
                guard startOffset >= cursorOffset, endOffset <= expectedUTF16Length else { continue }
                guard let startLocation = contentStorage.location(cursorLocation, offsetBy: startOffset - cursorOffset),
                      let endLocation = contentStorage.location(startLocation, offsetBy: token.range.length),
                      let range = NSTextRange(location: startLocation, end: endLocation) else {
                    break
                }
                textLayoutManager.addRenderingAttribute(
                    .foregroundColor,
                    value: SyntaxHighlightPalette.color(for: token.kind),
                    for: range
                )
                cursorLocation = endLocation
                cursorOffset = endOffset
            }
            textView.needsDisplay = true
            return
        }

        if let layoutManager = textView.layoutManager {
            let fullRange = NSRange(location: 0, length: expectedUTF16Length)
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: fullRange)
            for token in tokens where NSMaxRange(token.range) <= expectedUTF16Length {
                layoutManager.addTemporaryAttribute(
                    .foregroundColor,
                    value: SyntaxHighlightPalette.color(for: token.kind),
                    forCharacterRange: token.range
                )
            }
        }
    }

    package static func clearTemporaryHighlighting(in textView: NSTextView) {
        let length = (textView.string as NSString).length
        if let textLayoutManager = textView.textLayoutManager,
           let contentStorage = textLayoutManager.textContentManager as? NSTextContentStorage {
            let documentRange = contentStorage.documentRange
            if !documentRange.isEmpty {
                textLayoutManager.removeRenderingAttribute(.foregroundColor, for: documentRange)
            }
            textView.needsDisplay = true
            return
        }
        if let layoutManager = textView.layoutManager, length > 0 {
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
        }
    }
}

// MARK: - Markdown Image Attachment

@MainActor
private final class ScaledMarkdownImageAttachment: NSTextAttachment {
    private let naturalSize: NSSize
    private let fallbackMaxWidth: CGFloat

    init(decoded: ListerDecodedImage, altText: String, maxWidth: CGFloat) {
        let size = NSSize(width: decoded.width, height: decoded.height)
        self.naturalSize = size
        self.fallbackMaxWidth = max(120, maxWidth)
        super.init(data: nil, ofType: nil)
        let bitmap = NSImage(cgImage: decoded.pixels, size: size)
        bitmap.cacheMode = .never
        bitmap.accessibilityDescription = altText
        self.image = bitmap
        self.bounds = NSRect(origin: .zero, size: Self.fittedSize(natural: size, maxWidth: self.fallbackMaxWidth))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: NSRect,
                                   glyphPosition position: CGPoint, characterIndex charIndex: Int) -> NSRect {
        let available = availableWidth(textContainer: textContainer, proposedLineFragment: lineFrag)
        return NSRect(origin: .zero, size: Self.fittedSize(natural: naturalSize, maxWidth: available))
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: NSRect,
                                   position: CGPoint) -> NSRect {
        let available = availableWidth(textContainer: textContainer, proposedLineFragment: proposedLineFragment)
        return NSRect(origin: .zero, size: Self.fittedSize(natural: naturalSize, maxWidth: available))
    }

    private func availableWidth(textContainer: NSTextContainer?, proposedLineFragment: NSRect) -> CGFloat {
        let containerWidth = textContainer?.containerSize.width ?? proposedLineFragment.width
        if containerWidth.isFinite, containerWidth > 0 {
            let padding = (textContainer?.lineFragmentPadding ?? 5) * 2
            return max(40, containerWidth - padding - 8)
        }
        if proposedLineFragment.width > 0 {
            return max(40, proposedLineFragment.width - 8)
        }
        return fallbackMaxWidth
    }

    private static func fittedSize(natural: NSSize, maxWidth: CGFloat) -> NSSize {
        guard natural.width > 0, natural.height > 0 else { return .zero }
        guard natural.width > maxWidth else { return natural }
        let scale = maxWidth / natural.width
        return NSSize(width: floor(natural.width * scale), height: floor(natural.height * scale))
    }
}

// MARK: - Native Markdown Preview & Bounded Image Loader

private final class MarkdownRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(MarkdownImageResolver.isAllowedRedirectURL(request.url) ? request : nil)
    }
}

package actor NativeMarkdownPreview {
    package static let shared = NativeMarkdownPreview()
    package static let maximumBytes = 1024 * 1024
    static let maximumImageBytes = 16 * 1024 * 1024
    static let maximumImagePreviewSide = 2_048
    static let maximumImagesPerDocument = 32
    static let maximumCachedImages = 64

    package enum PreviewError: LocalizedError {
        case tooLarge
        case cannotRender

        package var errorDescription: String? {
            switch self {
            case .tooLarge:
                String(localized: "This document is too large to render as Markdown.", comment: "Status for a Markdown preview above its rendering limit.")
            case .cannotRender:
                String(localized: "This document could not be rendered as Markdown.", comment: "Status when the Markdown preview could not be rendered.")
            }
        }
    }

    private struct CachedImage {
        let image: ListerDecodedImage
        let byteSize: Int64?
        let modifiedTime: TimeInterval?
    }

    @MainActor private static var imageCache: [MarkdownImageSource: CachedImage] = [:]
    @MainActor private static var cacheOrder: [MarkdownImageSource] = []
    @MainActor private static var viewRenderGenerations = NSMapTable<NSTextView, NSUUID>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    private let redirectGuard = MarkdownRedirectGuard()
    private lazy var imageSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)
    }()

    package func parse(_ source: String) throws -> AttributedString {
        guard source.utf8.count <= Self.maximumBytes else { throw PreviewError.tooLarge }
        try Task.checkCancellation()
        let markdown = try AttributedString(markdown: source, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .throwError
        ))
        guard markdown.runs.prefix(20_001).count <= 20_000 else { throw PreviewError.tooLarge }
        return markdown
    }

    func loadImages(_ requests: [MarkdownImageSource]) async -> [MarkdownImageSource: (image: ListerDecodedImage, byteSize: Int64?, modifiedTime: TimeInterval?)] {
        var loaded: [MarkdownImageSource: (image: ListerDecodedImage, byteSize: Int64?, modifiedTime: TimeInterval?)] = [:]
        for source in requests.prefix(Self.maximumImagesPerDocument) {
            if Task.isCancelled { break }
            if let item = await loadSingleImage(source) {
                loaded[source] = item
            }
        }
        return loaded
    }

    private func loadSingleImage(_ source: MarkdownImageSource) async -> (image: ListerDecodedImage, byteSize: Int64?, modifiedTime: TimeInterval?)? {
        switch source {
        case .local(let url):
            return await loadLocalImage(at: url)
        case .remote(let url):
            return await loadRemoteImage(at: url)
        }
    }

    private func loadLocalImage(at url: URL) async -> (image: ListerDecodedImage, byteSize: Int64?, modifiedTime: TimeInterval?)? {
        do {
            try Task.checkCancellation()
            let resourceValues = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard resourceValues.isRegularFile == true else { return nil }
            let reportedSize = resourceValues.fileSize ?? 0
            guard reportedSize > 0, reportedSize <= Self.maximumImageBytes else { return nil }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: Self.maximumImageBytes + 1),
                  data.count <= Self.maximumImageBytes else { return nil }
            let decoded = try await ListerImageDecoder.shared.decode(
                data: data,
                maxBytes: Self.maximumImageBytes,
                maxPreviewSide: Self.maximumImagePreviewSide
            )
            return (decoded, Int64(data.count), resourceValues.contentModificationDate?.timeIntervalSinceReferenceDate)
        } catch {
            return nil
        }
    }

    private func loadRemoteImage(at url: URL) async -> (image: ListerDecodedImage, byteSize: Int64?, modifiedTime: TimeInterval?)? {
        guard MarkdownImageResolver.isAllowedRedirectURL(url) else { return nil }
        do {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.httpMethod = "GET"
            let (bytes, response) = try await imageSession.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  MarkdownImageResolver.isAllowedRedirectURL(http.url ?? url) else {
                return nil
            }
            if http.expectedContentLength > Int64(Self.maximumImageBytes) { return nil }
            var data = Data()
            if http.expectedContentLength > 0 {
                data.reserveCapacity(min(Self.maximumImageBytes, Int(http.expectedContentLength)))
            }
            for try await byte in bytes {
                try Task.checkCancellation()
                data.append(byte)
                if data.count > Self.maximumImageBytes { return nil }
            }
            guard !data.isEmpty else { return nil }
            let decoded = try await ListerImageDecoder.shared.decode(
                data: data,
                maxBytes: Self.maximumImageBytes,
                maxPreviewSide: Self.maximumImagePreviewSide
            )
            return (decoded, nil, nil)
        } catch {
            return nil
        }
    }

    @MainActor
    package static func makeTextView() -> NSTextView {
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

    @MainActor
    package static func cancelRender(in view: NSTextView) {
        viewRenderGenerations.setObject(NSUUID(), forKey: view)
    }

    @MainActor
    private static func cachedImagesSnapshot(for markdown: AttributedString,
                                             documentURL: URL?,
                                             policy: MarkdownImagePolicy) -> [MarkdownImageSource: ListerDecodedImage] {
        guard policy.allowsAnyImages else { return [:] }
        var resolved: [MarkdownImageSource: ListerDecodedImage] = [:]
        for run in markdown.runs {
            guard let imageURL = run.imageURL,
                  let source = MarkdownImageResolver.resolve(imageURL: imageURL, documentURL: documentURL, policy: policy),
                  let cached = imageCache[source] else { continue }
            if case .local(let url) = source,
               let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
               Int64(vals.fileSize ?? -1) != cached.byteSize || vals.contentModificationDate?.timeIntervalSinceReferenceDate != cached.modifiedTime {
                continue
            }
            resolved[source] = cached.image
        }
        return resolved
    }

    @MainActor
    private static func storeCachedImages(_ loaded: [MarkdownImageSource: (image: ListerDecodedImage, byteSize: Int64?, modifiedTime: TimeInterval?)]) {
        for (source, entry) in loaded {
            imageCache[source] = CachedImage(image: entry.image, byteSize: entry.byteSize, modifiedTime: entry.modifiedTime)
            cacheOrder.removeAll { $0 == source }
            cacheOrder.append(source)
            while cacheOrder.count > maximumCachedImages {
                let evicted = cacheOrder.removeFirst()
                imageCache.removeValue(forKey: evicted)
            }
        }
    }

    /// Renders Markdown into `view` immediately with cached images, and returns an async task loading any missing local/remote raster images.
    @MainActor
    @discardableResult
    package static func render(_ markdown: AttributedString,
                       in view: NSTextView,
                       fontSize: CGFloat,
                       documentURL: URL?,
                       imagePolicy: MarkdownImagePolicy,
                       syntaxHighlighting: Bool) -> Task<Void, Never>? {
        let generation = NSUUID()
        viewRenderGenerations.setObject(generation, forKey: view)

        let cached = cachedImagesSnapshot(for: markdown, documentURL: documentURL, policy: imagePolicy)
        let unresolved = display(
            markdown,
            in: view,
            fontSize: fontSize,
            documentURL: documentURL,
            imagePolicy: imagePolicy,
            syntaxHighlighting: syntaxHighlighting,
            resolvedImages: cached
        )
        guard !unresolved.isEmpty, imagePolicy.allowsAnyImages else { return nil }

        return Task { @MainActor [weak view] in
            let loaded = await NativeMarkdownPreview.shared.loadImages(unresolved)
            guard let view, !Task.isCancelled,
                  viewRenderGenerations.object(forKey: view) === generation,
                  !loaded.isEmpty else {
                return
            }
            storeCachedImages(loaded)
            var merged = cached
            for (source, entry) in loaded {
                merged[source] = entry.image
            }
            let scrollOrigin = view.enclosingScrollView?.contentView.bounds.origin
            let selectedRange = view.selectedRange()
            _ = display(
                markdown,
                in: view,
                fontSize: fontSize,
                documentURL: documentURL,
                imagePolicy: imagePolicy,
                syntaxHighlighting: syntaxHighlighting,
                resolvedImages: merged
            )
            let maxLength = (view.string as NSString).length
            let clampedLoc = min(selectedRange.location, maxLength)
            let clampedLen = min(selectedRange.length, max(0, maxLength - clampedLoc))
            view.setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
            if let scrollOrigin, let clipView = view.enclosingScrollView?.contentView {
                clipView.scroll(to: scrollOrigin)
                view.enclosingScrollView?.reflectScrolledClipView(clipView)
            }
        }
    }

    /// Project only local text, raster image attachments, and syntax colors into AppKit.
    /// In particular, no links or inline HTML go through an HTML importer or become interactive.
    @MainActor
    @discardableResult
    static func display(_ markdown: AttributedString,
                        in view: NSTextView,
                        fontSize: CGFloat,
                        documentURL: URL? = nil,
                        imagePolicy: MarkdownImagePolicy = .none,
                        syntaxHighlighting: Bool = true,
                        resolvedImages: [MarkdownImageSource: ListerDecodedImage] = [:]) -> [MarkdownImageSource] {
        let output = NSMutableAttributedString(string: "")
        let baseSize = max(12, fontSize)
        let maxImageWidth = max(120, (view.textContainer?.containerSize.width ?? view.bounds.width) - 36)
        var previousBlock: Int?
        var previousTableRow: Int?
        var endsInNewline = true
        var listedItems: Set<Int> = []
        var unresolvedSources: [MarkdownImageSource] = []
        var seenSources: Set<MarkdownImageSource> = []
        var activeCodeBlock: (identity: Int, language: SyntaxLanguage, startOffset: Int)?

        func flushCodeBlock() {
            guard let active = activeCodeBlock else { return }
            activeCodeBlock = nil
            let endOffset = output.length
            guard endOffset > active.startOffset else { return }
            let range = NSRange(location: active.startOffset, length: endOffset - active.startOffset)
            let snippet = (output.string as NSString).substring(with: range)
            for token in SyntaxHighlighter.tokenize(snippet, language: active.language) {
                let tokenRange = NSRange(location: active.startOffset + token.range.location, length: token.range.length)
                if NSMaxRange(tokenRange) <= endOffset {
                    output.addAttribute(.foregroundColor, value: SyntaxHighlightPalette.color(for: token.kind), range: tokenRange)
                }
            }
        }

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
            var codeBlockComponent: (identity: Int, hint: String?)?
            for (index, component) in components.enumerated() {
                switch component.kind {
                case .header(let level):
                    size += max(2, 14 - CGFloat(level) * 2)
                    bold = true
                case .codeBlock(let hint):
                    monospace = true
                    indent += 12
                    if codeBlockComponent == nil {
                        codeBlockComponent = (component.identity, hint)
                    }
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
                if activeCodeBlock?.identity != codeBlockComponent?.identity {
                    flushCodeBlock()
                }
                if let tableRow, tableRow == previousTableRow {
                    output.append(NSAttributedString(string: "   │   ", attributes: attributes))
                } else if !endsInNewline {
                    output.append(NSAttributedString(string: "\n", attributes: attributes))
                }
            }
            if let codeBlockComponent {
                if activeCodeBlock?.identity != codeBlockComponent.identity {
                    flushCodeBlock()
                    if syntaxHighlighting, let language = SyntaxHighlighter.detect(markdownLanguageHint: codeBlockComponent.hint) {
                        activeCodeBlock = (identity: codeBlockComponent.identity, language: language, startOffset: output.length)
                    }
                }
            } else {
                flushCodeBlock()
            }
            if let listItem, listedItems.insert(listItem.identity).inserted {
                let marker = listItem.ordered ? "\(listItem.ordinal). " : "• "
                output.append(NSAttributedString(string: marker, attributes: attributes))
            }

            let text = String(markdown[run.range].characters)
            if let imageURL = run.imageURL {
                let altText = (text.isEmpty || text == "\u{FFFC}")
                    ? (imageURL.lastPathComponent.isEmpty ? imageURL.absoluteString : imageURL.lastPathComponent)
                    : text
                if imagePolicy.allowsAnyImages,
                   let source = MarkdownImageResolver.resolve(imageURL: imageURL, documentURL: documentURL, policy: imagePolicy) {
                    if let decoded = resolvedImages[source] {
                        let attachment = ScaledMarkdownImageAttachment(decoded: decoded, altText: altText, maxWidth: maxImageWidth)
                        let attachmentString = NSMutableAttributedString(attachment: attachment)
                        attachmentString.addAttributes([.font: font, .paragraphStyle: paragraph], range: NSRange(location: 0, length: attachmentString.length))
                        output.append(attachmentString)
                        previousBlock = block
                        previousTableRow = tableRow
                        endsInNewline = false
                        continue
                    } else if seenSources.count < Self.maximumImagesPerDocument, seenSources.insert(source).inserted {
                        unresolvedSources.append(source)
                    }
                }
                output.append(NSAttributedString(string: altText, attributes: attributes))
                endsInNewline = altText.hasSuffix("\n")
            } else {
                output.append(NSAttributedString(string: text, attributes: attributes))
                endsInNewline = text.hasSuffix("\n")
            }
            previousBlock = block
            previousTableRow = tableRow
        }
        flushCodeBlock()
        output.endEditing()
        view.textStorage?.setAttributedString(output)
        return unresolvedSources
    }
}
