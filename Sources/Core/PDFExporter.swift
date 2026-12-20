import AppKit
import CoreGraphics
import Foundation
import PDFKit

enum PDFExportError: LocalizedError {
    case emptyItems
    case renderFailed
    case printFailed

    var errorDescription: String? {
        switch self {
        case .emptyItems:
            return "当前没有可导出的有效密码记录"
        case .renderFailed:
            return "生成 PDF 文档失败"
        case .printFailed:
            return "无法唤起系统打印对话框"
        }
    }
}

enum PDFExporter {
    // 标准 A4 尺寸（72 DPI: 595 x 842 pt）
    private static let pageWidth: CGFloat = 595
    private static let pageHeight: CGFloat = 842
    private static let marginX: CGFloat = 36
    private static let marginTop: CGFloat = 44
    private static let marginBottom: CGFloat = 42

    private static let colIndexWidth: CGFloat = 26
    private static let colTitleWidth: CGFloat = 102
    private static let colUserWidth: CGFloat = 148
    private static let colPassWidth: CGFloat = 155
    // 剩余给备注列：595 - 72 - (26+102+148+155) = 92
    private static let colNoteWidth: CGFloat = 92

    static func generatePDFData(items: [VaultItem]) throws -> Data {
        let activeItems = items.filter { !$0.isDeleted }
        guard !activeItems.isEmpty else {
            throw PDFExportError.emptyItems
        }

        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        guard
            let consumer = CGDataConsumer(data: pdfData as CFMutableData),
            let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else {
            throw PDFExportError.renderFailed
        }

        let contentWidth = pageWidth - marginX * 2
        let exportDateStr = formattedNow()

        // 字体与样式
        let titleFont = NSFont.boldSystemFont(ofSize: 16)
        let metaFont = NSFont.systemFont(ofSize: 9.5)
        let headerFont = NSFont.boldSystemFont(ofSize: 9.5)
        let bodyFont = NSFont.systemFont(ofSize: 9.5)
        let subFont = NSFont.systemFont(ofSize: 8)
        let monoFont = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .medium)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.lineSpacing = 2

        let wordWrapParagraph = NSMutableParagraphStyle()
        wordWrapParagraph.lineBreakMode = .byWordWrapping
        wordWrapParagraph.lineSpacing = 2

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: NSColor.black,
        ]
        let metaAttrs: [NSAttributedString.Key: Any] = [
            .font: metaFont,
            .foregroundColor: NSColor.darkGray,
        ]
        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: headerFont,
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph,
        ]
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph,
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: subFont,
            .foregroundColor: NSColor.darkGray,
            .paragraphStyle: paragraph,
        ]
        let monoAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph,
        ]
        let wordMonoAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: NSColor.black,
            .paragraphStyle: wordWrapParagraph,
        ]

        // 预计算每行高度，支持自动分页
        struct PreparedRow {
            let indexText: String
            let titleCell: NSAttributedString
            let userText: String
            let passAttr: NSAttributedString
            let noteText: String
            let rowHeight: CGFloat
        }

        let maxAllowedRowHeight: CGFloat = 620
        let preparedRows: [PreparedRow] = activeItems.enumerated().map { idx, item in
            let titleAttr = NSMutableAttributedString(string: item.title, attributes: bodyAttrs)
            if let wallet = item.wallet, !wallet.words.isEmpty {
                let tagLine = wallet.network.isEmpty ? "[钱包助记词]" : "[\(wallet.network) 钱包]"
                titleAttr.append(NSAttributedString(string: "\n\(tagLine)", attributes: subAttrs))
            }

            let userText: String
            let passAttr: NSAttributedString
            let noteText: String
            if let wallet = item.wallet, !wallet.words.isEmpty {
                userText = wallet.address.isEmpty ? (wallet.network.isEmpty ? "-" : wallet.network) : wallet.address
                let mnemonicFormatted = wallet.words.enumerated().map { "\($0.offset + 1).\($0.element)" }.joined(separator: "  ")
                passAttr = NSAttributedString(string: mnemonicFormatted, attributes: wordMonoAttrs)
                var noteParts: [String] = []
                if !wallet.passphrase.isEmpty { noteParts.append("口令: \(wallet.passphrase)") }
                if !item.notes.isEmpty { noteParts.append(item.notes) }
                noteText = noteParts.isEmpty ? "-" : noteParts.joined(separator: "\n")
            } else {
                userText = item.username.isEmpty ? "-" : item.username
                passAttr = NSAttributedString(string: item.password.isEmpty ? "-" : item.password, attributes: monoAttrs)
                noteText = item.notes.isEmpty ? "-" : item.notes
            }

            let h1 = measureHeight(titleAttr, width: colTitleWidth - 10)
            let h2 = measureHeight(NSAttributedString(string: userText, attributes: bodyAttrs), width: colUserWidth - 10)
            let h3 = measureHeight(passAttr, width: colPassWidth - 10)
            let h4 = measureHeight(NSAttributedString(string: noteText, attributes: subAttrs), width: colNoteWidth - 8)
            let maxH = min(maxAllowedRowHeight, max(18, max(max(h1, h2), max(h3, h4))) + 12)

            return PreparedRow(
                indexText: "\(idx + 1)",
                titleCell: titleAttr,
                userText: userText,
                passAttr: passAttr,
                noteText: noteText,
                rowHeight: maxH
            )
        }

        // 将行按页切分
        let firstPageHeaderH: CGFloat = 54
        let nextPageHeaderH: CGFloat = 28
        let tableHeaderH: CGFloat = 24
        let usableFirst = pageHeight - marginTop - marginBottom - firstPageHeaderH - tableHeaderH
        let usableNext = pageHeight - marginTop - marginBottom - nextPageHeaderH - tableHeaderH

        var pages: [[PreparedRow]] = []
        var currentPage: [PreparedRow] = []
        var usedHeight: CGFloat = 0

        for row in preparedRows {
            let limit = pages.isEmpty ? usableFirst : usableNext
            if !currentPage.isEmpty && usedHeight + row.rowHeight > limit {
                pages.append(currentPage)
                currentPage = [row]
                usedHeight = row.rowHeight
            } else {
                currentPage.append(row)
                usedHeight += row.rowHeight
            }
        }
        if !currentPage.isEmpty {
            pages.append(currentPage)
        }

        let totalPages = pages.count

        // 逐页绘制（翻转坐标系，原点在左上角，排版直观）
        for (pageIdx, rows) in pages.enumerated() {
            ctx.beginPDFPage(nil)
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx

            // 坐标系翻转到左上角
            ctx.translateBy(x: 0, y: pageHeight)
            ctx.scaleBy(x: 1, y: -1)

            var y = marginTop

            if pageIdx == 0 {
                NSAttributedString(string: "KeyCove 纸质密码备份", attributes: titleAttrs)
                    .draw(at: NSPoint(x: marginX, y: y))
                y += 24
                let metaLine = "导出时间：\(exportDateStr)    ·    共 \(activeItems.count) 条记录    ·    机密资料请妥善保管"
                NSAttributedString(string: metaLine, attributes: metaAttrs)
                    .draw(at: NSPoint(x: marginX, y: y))
                y += 22
            } else {
                let contLine = "KeyCove 纸质密码备份（续）  ·  导出时间：\(exportDateStr)"
                NSAttributedString(string: contLine, attributes: metaAttrs)
                    .draw(at: NSPoint(x: marginX, y: y))
                y += 20
            }

            // 表头背景
            let headerRect = CGRect(x: marginX, y: y, width: contentWidth, height: tableHeaderH)
            NSColor(white: 0.93, alpha: 1.0).setFill()
            NSBezierPath(rect: headerRect).fill()
            NSColor(white: 0.75, alpha: 1.0).setStroke()
            let headerBorder = NSBezierPath(rect: headerRect)
            headerBorder.lineWidth = 0.6
            headerBorder.stroke()

            let x0 = marginX
            let x1 = x0 + colIndexWidth
            let x2 = x1 + colTitleWidth
            let x3 = x2 + colUserWidth
            let x4 = x3 + colPassWidth

            NSAttributedString(string: "#", attributes: headerAttrs)
                .draw(with: CGRect(x: x0 + 5, y: y + 6, width: colIndexWidth - 8, height: 14), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            NSAttributedString(string: "名称", attributes: headerAttrs)
                .draw(with: CGRect(x: x1 + 5, y: y + 6, width: colTitleWidth - 10, height: 14), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            NSAttributedString(string: "账号", attributes: headerAttrs)
                .draw(with: CGRect(x: x2 + 5, y: y + 6, width: colUserWidth - 10, height: 14), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            NSAttributedString(string: "密码", attributes: headerAttrs)
                .draw(with: CGRect(x: x3 + 5, y: y + 6, width: colPassWidth - 10, height: 14), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            NSAttributedString(string: "备注", attributes: headerAttrs)
                .draw(with: CGRect(x: x4 + 4, y: y + 6, width: colNoteWidth - 8, height: 14), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)

            y += tableHeaderH

            // 绘制每一行
            for (rIdx, row) in rows.enumerated() {
                let rowRect = CGRect(x: marginX, y: y, width: contentWidth, height: row.rowHeight)
                if rIdx % 2 == 1 {
                    NSColor(white: 0.975, alpha: 1.0).setFill()
                    NSBezierPath(rect: rowRect).fill()
                }

                // 底边线
                NSColor(white: 0.84, alpha: 1.0).setStroke()
                let line = NSBezierPath()
                line.move(to: NSPoint(x: marginX, y: y + row.rowHeight))
                line.line(to: NSPoint(x: marginX + contentWidth, y: y + row.rowHeight))
                line.lineWidth = 0.5
                line.stroke()

                let padY: CGFloat = 6
                let drawOpts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
                NSAttributedString(string: row.indexText, attributes: subAttrs)
                    .draw(with: CGRect(x: x0 + 5, y: y + padY, width: colIndexWidth - 8, height: row.rowHeight - padY), options: drawOpts, context: nil)
                row.titleCell
                    .draw(with: CGRect(x: x1 + 5, y: y + padY, width: colTitleWidth - 10, height: row.rowHeight - padY), options: drawOpts, context: nil)
                NSAttributedString(string: row.userText, attributes: bodyAttrs)
                    .draw(with: CGRect(x: x2 + 5, y: y + padY, width: colUserWidth - 10, height: row.rowHeight - padY), options: drawOpts, context: nil)
                row.passAttr
                    .draw(with: CGRect(x: x3 + 5, y: y + padY, width: colPassWidth - 10, height: row.rowHeight - padY), options: drawOpts, context: nil)
                NSAttributedString(string: row.noteText, attributes: subAttrs)
                    .draw(with: CGRect(x: x4 + 4, y: y + padY, width: colNoteWidth - 8, height: row.rowHeight - padY), options: drawOpts, context: nil)

                y += row.rowHeight
            }

            // 页脚
            let footerY = pageHeight - marginBottom + 14
            let footerText = "机密文件 · 仅限本人离线保存    |    第 \(pageIdx + 1) / \(totalPages) 页"
            NSAttributedString(string: footerText, attributes: subAttrs)
                .draw(at: NSPoint(x: marginX, y: footerY))

            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }

        ctx.closePDF()
        return pdfData as Data
    }

    @MainActor
    static func printItems(_ items: [VaultItem]) throws {
        let data = try generatePDFData(items: items)
        guard let pdfDoc = PDFDocument(data: data) else {
            throw PDFExportError.renderFailed
        }
        let printInfo = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.leftMargin = 0
        printInfo.rightMargin = 0
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic

        guard let op = pdfDoc.printOperation(for: printInfo, scalingMode: .pageScaleToFit, autoRotate: true) else {
            throw PDFExportError.printFailed
        }
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        op.run()
    }

    private static func measureHeight(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
        let rect = attr.boundingRect(
            with: NSSize(width: width, height: 10_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return ceil(rect.height)
    }

    private static func formattedNow() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: Date())
    }
}
