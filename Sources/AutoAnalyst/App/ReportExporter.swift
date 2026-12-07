import AppKit
import AutoAnalystCore
import UniformTypeIdentifiers

/// Saves a Markdown report as Markdown, HTML or a paginated PDF.
@MainActor
enum ReportExporter {
    enum Format: String, CaseIterable {
        case pdf = "PDF", markdown = "Markdown", html = "HTML"
        var type: UTType {
            switch self {
            case .pdf: return .pdf
            case .markdown: return UTType(filenameExtension: "md") ?? .plainText
            case .html: return .html
            }
        }
        var ext: String {
            switch self {
            case .pdf: return "pdf"
            case .markdown: return "md"
            case .html: return "html"
            }
        }
    }

    static func export(markdown: String, title: String, suggestedName: String) {
        let panel = NSSavePanel()
        panel.title = "Export report"
        panel.canCreateDirectories = true
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: Format.allCases.map(\.rawValue))
        let label = NSTextField(labelWithString: "Format:")
        let accessory = NSStackView(views: [label, popup])
        accessory.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = accessory
        let base = suggestedName.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = base + ".pdf"
        panel.allowedContentTypes = [Format.pdf.type]

        let handler = PopupHandler(panel: panel, popup: popup, base: base)
        popup.target = handler
        popup.action = #selector(PopupHandler.changed(_:))

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let format = Format.allCases[max(0, popup.indexOfSelectedItem)]
        do {
            try write(markdown: markdown, title: title, format: format, to: url)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
        _ = handler   // keep the target alive while the panel runs
    }

    static func write(markdown: String, title: String, format: Format, to url: URL) throws {
        switch format {
        case .markdown:
            try markdown.write(to: url, atomically: true, encoding: .utf8)
        case .html:
            try Report.html(fromMarkdown: markdown, title: title).write(to: url, atomically: true, encoding: .utf8)
        case .pdf:
            try writePDF(html: Report.html(fromMarkdown: markdown, title: title), to: url)
        }
    }

    /// Lays the HTML out in a text view and prints it to a PDF file, so long reports paginate.
    static func writePDF(html: String, to url: URL) throws {
        guard let data = html.data(using: .utf8),
              let attributed = NSAttributedString(html: data, options: [.characterEncoding: String.Encoding.utf8.rawValue],
                                                  documentAttributes: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595, height: 842)   // A4 points
        info.topMargin = 40; info.bottomMargin = 40; info.leftMargin = 40; info.rightMargin = 40
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.jobDisposition = .save
        info.dictionary().setObject(url, forKey: NSPrintInfo.AttributeKey.jobSavingURL.rawValue as NSString)

        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 1))
        textView.textStorage?.setAttributedString(attributed)
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        if let used = textView.layoutManager?.usedRect(for: textView.textContainer!) {
            textView.frame.size.height = used.height + 20
        }

        let op = NSPrintOperation(view: textView, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run() else { throw CocoaError(.fileWriteUnknown) }
    }

    @MainActor
    private final class PopupHandler: NSObject {
        let panel: NSSavePanel
        let popup: NSPopUpButton
        let base: String
        init(panel: NSSavePanel, popup: NSPopUpButton, base: String) {
            self.panel = panel
            self.popup = popup
            self.base = base
        }
        @objc func changed(_ sender: Any?) {
            let format = Format.allCases[max(0, popup.indexOfSelectedItem)]
            panel.allowedContentTypes = [format.type]
            let current = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = (current.isEmpty ? base : current) + "." + format.ext
        }
    }
}
