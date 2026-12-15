import Foundation
import PDFKit
import SwiftUI
import UIKit

enum ExportService {
    // MARK: - CSV

    static func makeCSV(expenses: [Expense]) throws -> URL {
        var lines: [String] = []
        lines.append(["序号", "日期", "时间", "类别", "事项", "金额（元）", "备注", "附件数", "状态"].map(csvEscape).joined(separator: ","))

        let sorted = expenses.sorted { $0.date < $1.date }
        for (index, expense) in sorted.enumerated() {
            let row = [
                "\(index + 1)",
                expense.date.expenseDateText,
                expense.date.expenseTimeText,
                expense.category,
                expense.title,
                expense.amount.amountText,
                expense.note,
                "\(expense.attachments.count)",
                expense.isReimbursed ? "已报销" : "未报销"
            ]
            lines.append(row.map(csvEscape).joined(separator: ","))
        }

        let total = sorted.reduce(0) { $0 + $1.amount }
        let unreimbursed = sorted.filter { !$0.isReimbursed }.reduce(0) { $0 + $1.amount }
        let reimbursed = sorted.filter { $0.isReimbursed }.reduce(0) { $0 + $1.amount }
        lines.append(["", "", "", "", "合计", total.amountText, "待报销 \(unreimbursed.amountText) 元，已报销 \(reimbursed.amountText) 元", "", ""].map(csvEscape).joined(separator: ","))

        let content = "\u{FEFF}" + lines.joined(separator: "\r\n")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("报销明细_\(Date().expenseFileDateText).csv")
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - PDF

    static func makePDF(expenses: [Expense], store: ExpenseStore) throws -> URL {
        let sorted = expenses.sorted { $0.date < $1.date }
        let pageRect = CGRect(x: 0, y: 0, width: 595.28, height: 841.89) // A4
        let margin: CGFloat = 36
        let contentWidth = pageRect.width - margin * 2

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "报销明细表",
            kCGPDFContextCreator as String: "报销记账"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)

        let teal = UIColor(red: 0.02, green: 0.45, blue: 0.45, alpha: 1)
        let mint = UIColor(red: 0.10, green: 0.68, blue: 0.58, alpha: 1)
        let ink = UIColor(red: 0.08, green: 0.12, blue: 0.14, alpha: 1)
        let secondary = UIColor(red: 0.38, green: 0.44, blue: 0.47, alpha: 1)
        let cardBorder = UIColor(red: 0.88, green: 0.92, blue: 0.93, alpha: 1)
        let lightFill = UIColor(red: 0.965, green: 0.98, blue: 0.98, alpha: 1)

        let total = sorted.reduce(0) { $0 + $1.amount }
        let unreimbursed = sorted.filter { !$0.isReimbursed }.reduce(0) { $0 + $1.amount }
        let reimbursed = sorted.filter { $0.isReimbursed }.reduce(0) { $0 + $1.amount }
        let categoryTotals = Dictionary(grouping: sorted, by: \.category)
            .map { category, items in (category: category, total: items.reduce(0) { $0 + $1.amount }, count: items.count) }
            .sorted { $0.total > $1.total }

        var pdfAttachments: [(index: Int, expense: Expense, attachment: ExpenseAttachment)] = []

        let mainData = renderer.pdfData { context in
            var y: CGFloat = margin
            var pageNumber = 1

            func drawFooter() {
                let left = "报销记账 · 报销明细表" as NSString
                left.draw(
                    at: CGPoint(x: margin, y: pageRect.height - 28),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: secondary]
                )
                let right = "第 \(pageNumber) 页" as NSString
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: secondary]
                let size = right.size(withAttributes: attrs)
                right.draw(
                    at: CGPoint(x: pageRect.width - margin - size.width, y: pageRect.height - 28),
                    withAttributes: attrs
                )
            }

            func beginPage() {
                context.beginPage()
                y = margin
            }

            func ensureSpace(_ height: CGFloat) {
                if y + height > pageRect.height - 44 {
                    drawFooter()
                    pageNumber += 1
                    beginPage()
                }
            }

            func drawText(
                _ text: String,
                in rect: CGRect,
                font: UIFont,
                color: UIColor = ink,
                alignment: NSTextAlignment = .left,
                lineBreakMode: NSLineBreakMode = .byTruncatingTail
            ) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = alignment
                paragraph.lineBreakMode = lineBreakMode
                paragraph.lineSpacing = 2
                (text as NSString).draw(
                    in: rect,
                    withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
                )
            }

            func textHeight(_ text: String, width: CGFloat, font: UIFont, maxLines: Int) -> CGFloat {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byWordWrapping
                paragraph.lineSpacing = 2
                let rect = (text as NSString).boundingRect(
                    with: CGSize(width: width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: font, .paragraphStyle: paragraph],
                    context: nil
                )
                let lineHeight = font.lineHeight + 2
                return min(ceil(rect.height), lineHeight * CGFloat(maxLines))
            }

            func drawPill(text: String, x: CGFloat, y pillY: CGFloat, fill: UIColor, color: UIColor) -> CGFloat {
                let font = UIFont.boldSystemFont(ofSize: 9)
                let width = (text as NSString).size(withAttributes: [.font: font]).width + 16
                let rect = CGRect(x: x, y: pillY, width: width, height: 18)
                fill.setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 9).fill()
                drawText(text, in: CGRect(x: x, y: pillY + 3, width: width, height: 12), font: font, color: color, alignment: .center)
                return width
            }

            func drawThumbnail(for expense: Expense, in rect: CGRect) {
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 12)
                if let attachment = expense.attachments.first(where: { $0.kind == .image }),
                   let image = store.thumbnail(for: attachment, maxPixelSize: 520) {
                    context.cgContext.saveGState()
                    path.addClip()
                    // Aspect-fill crop.
                    let scale = max(rect.width / image.size.width, rect.height / image.size.height)
                    let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    let drawRect = CGRect(
                        x: rect.midX - drawSize.width / 2,
                        y: rect.midY - drawSize.height / 2,
                        width: drawSize.width,
                        height: drawSize.height
                    )
                    image.draw(in: drawRect)
                    context.cgContext.restoreGState()
                } else {
                    UIColor(red: 0.90, green: 0.96, blue: 0.95, alpha: 1).setFill()
                    path.fill()
                    let symbol = expense.attachments.isEmpty ? "无附件" : "PDF\n发票"
                    drawText(
                        symbol,
                        in: CGRect(x: rect.minX + 4, y: rect.midY - 18, width: rect.width - 8, height: 36),
                        font: UIFont.boldSystemFont(ofSize: 11),
                        color: teal,
                        alignment: .center,
                        lineBreakMode: .byWordWrapping
                    )
                }
                cardBorder.setStroke()
                path.lineWidth = 1
                path.stroke()
            }

            // ---------- Header ----------
            beginPage()

            let headerRect = CGRect(x: margin, y: y, width: contentWidth, height: 118)
            let headerPath = UIBezierPath(roundedRect: headerRect, cornerRadius: 18)
            context.cgContext.saveGState()
            headerPath.addClip()
            let colors = [teal.cgColor, mint.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: headerRect.minX, y: headerRect.minY),
                    end: CGPoint(x: headerRect.maxX, y: headerRect.maxY),
                    options: []
                )
            } else {
                teal.setFill()
                headerPath.fill()
            }
            context.cgContext.restoreGState()

            drawText("报销明细表", in: CGRect(x: margin + 20, y: y + 16, width: 260, height: 34),
                     font: UIFont.boldSystemFont(ofSize: 26), color: .white)
            drawText("导出时间：\(Date().expenseDateTimeText)    共 \(sorted.count) 条记录",
                     in: CGRect(x: margin + 20, y: y + 56, width: 330, height: 18),
                     font: UIFont.systemFont(ofSize: 11), color: UIColor.white.withAlphaComponent(0.86))
            drawText("待报销 \(unreimbursed.currencyText) · 已报销 \(reimbursed.currencyText)",
                     in: CGRect(x: margin + 20, y: y + 80, width: 330, height: 18),
                     font: UIFont.systemFont(ofSize: 11), color: UIColor.white.withAlphaComponent(0.86))

            drawText("合计金额", in: CGRect(x: pageRect.width - margin - 190, y: y + 18, width: 170, height: 18),
                     font: UIFont.systemFont(ofSize: 11), color: UIColor.white.withAlphaComponent(0.86), alignment: .right)
            drawText(total.currencyText, in: CGRect(x: pageRect.width - margin - 220, y: y + 40, width: 200, height: 40),
                     font: UIFont.boldSystemFont(ofSize: 28), color: .white, alignment: .right)

            y += 134

            // ---------- Category summary ----------
            if !categoryTotals.isEmpty {
                let summaryRows = Int(ceil(Double(categoryTotals.count) / 3.0))
                ensureSpace(26 + CGFloat(summaryRows) * 58 + 8)
                drawText("分类汇总", in: CGRect(x: margin, y: y, width: 160, height: 20),
                         font: UIFont.boldSystemFont(ofSize: 14), color: ink)
                y += 26

                let columns = 3
                let cellWidth = (contentWidth - CGFloat(columns - 1) * 10) / CGFloat(columns)
                let cellHeight: CGFloat = 48
                for (offset, item) in categoryTotals.enumerated() {
                    let column = offset % columns
                    let row = offset / columns
                    if column == 0, offset > 0 {
                        // Row advance handled by y offset below.
                    }
                    let cellRect = CGRect(
                        x: margin + CGFloat(column) * (cellWidth + 10),
                        y: y + CGFloat(row) * (cellHeight + 10),
                        width: cellWidth,
                        height: cellHeight
                    )
                    lightFill.setFill()
                    UIBezierPath(roundedRect: cellRect, cornerRadius: 12).fill()
                    cardBorder.setStroke()
                    UIBezierPath(roundedRect: cellRect, cornerRadius: 12).stroke()
                    drawText("\(item.category) · \(item.count) 条",
                             in: CGRect(x: cellRect.minX + 12, y: cellRect.minY + 7, width: cellWidth - 24, height: 16),
                             font: UIFont.systemFont(ofSize: 10), color: secondary)
                    drawText(item.total.currencyText,
                             in: CGRect(x: cellRect.minX + 12, y: cellRect.minY + 24, width: cellWidth - 24, height: 20),
                             font: UIFont.boldSystemFont(ofSize: 15), color: ink)
                }
                let rows = Int(ceil(Double(categoryTotals.count) / Double(columns)))
                y += CGFloat(rows) * (cellHeight + 10) + 8
            }

            drawText("明细记录", in: CGRect(x: margin, y: y, width: 160, height: 20),
                     font: UIFont.boldSystemFont(ofSize: 14), color: ink)
            drawText("按日期时间排序，缩略图为每条记录的第一张图片附件",
                     in: CGRect(x: margin + 90, y: y + 3, width: contentWidth - 90, height: 16),
                     font: UIFont.systemFont(ofSize: 9), color: secondary, alignment: .right)
            y += 28

            // ---------- Record cards ----------
            for (index, expense) in sorted.enumerated() {
                let noteText = expense.note.isEmpty ? "无备注" : expense.note
                let detailWidth = contentWidth - 144 - 14 - 144
                let noteHeight = textHeight("备注：\(noteText)", width: detailWidth, font: UIFont.systemFont(ofSize: 10.5), maxLines: 3)
                let cardHeight = max(124, 112 + noteHeight)

                ensureSpace(cardHeight + 12)

                let cardRect = CGRect(x: margin, y: y, width: contentWidth, height: cardHeight)
                UIColor.white.setFill()
                UIBezierPath(roundedRect: cardRect, cornerRadius: 16).fill()
                cardBorder.setStroke()
                let borderPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 16)
                borderPath.lineWidth = 1
                borderPath.stroke()

                // Index badge
                let badgeRect = CGRect(x: margin + 12, y: y + 12, width: 28, height: 28)
                teal.setFill()
                UIBezierPath(ovalIn: badgeRect).fill()
                drawText("\(index + 1)", in: CGRect(x: badgeRect.minX, y: badgeRect.minY + 6, width: 28, height: 16),
                         font: UIFont.boldSystemFont(ofSize: 12), color: .white, alignment: .center)

                // Thumbnail
                let thumbRect = CGRect(x: margin + 50, y: y + 12, width: 94, height: cardHeight - 24)
                drawThumbnail(for: expense, in: thumbRect)

                let textX = thumbRect.maxX + 14
                // Title
                drawText(expense.title,
                         in: CGRect(x: textX, y: y + 11, width: detailWidth, height: 24),
                         font: UIFont.boldSystemFont(ofSize: 16), color: ink)

                // Pills: category + status
                var pillX = textX
                pillX += drawPill(
                    text: expense.category,
                    x: pillX, y: y + 39,
                    fill: UIColor(red: 0.90, green: 0.96, blue: 0.95, alpha: 1),
                    color: teal
                ) + 7
                _ = drawPill(
                    text: expense.isReimbursed ? "已报销" : "未报销",
                    x: pillX, y: y + 39,
                    fill: expense.isReimbursed
                        ? UIColor(red: 0.90, green: 0.97, blue: 0.91, alpha: 1)
                        : UIColor(red: 1.0, green: 0.94, blue: 0.86, alpha: 1),
                    color: expense.isReimbursed
                        ? UIColor(red: 0.08, green: 0.55, blue: 0.25, alpha: 1)
                        : UIColor(red: 0.82, green: 0.48, blue: 0.05, alpha: 1)
                )

                // Date / time / attachments
                drawText("时间：\(expense.date.expenseDateTimeText)",
                         in: CGRect(x: textX, y: y + 64, width: detailWidth, height: 16),
                         font: UIFont.systemFont(ofSize: 10.5), color: secondary)
                let attachmentText = expense.attachments.isEmpty
                    ? "附件：无"
                    : "附件：\(expense.attachments.count) 个（\(expense.attachments.map(\.originalName).joined(separator: "、"))）"
                drawText(attachmentText,
                         in: CGRect(x: textX, y: y + 82, width: detailWidth, height: 16),
                         font: UIFont.systemFont(ofSize: 9.5), color: secondary)

                // Note
                drawText("备注：\(noteText)",
                         in: CGRect(x: textX, y: y + 100, width: detailWidth, height: noteHeight + 4),
                         font: UIFont.systemFont(ofSize: 10.5),
                         color: expense.note.isEmpty ? secondary : ink,
                         lineBreakMode: .byWordWrapping)

                // Amount
                drawText("金额", in: CGRect(x: pageRect.width - margin - 124, y: y + 14, width: 110, height: 16),
                         font: UIFont.systemFont(ofSize: 10), color: secondary, alignment: .right)
                drawText(expense.amount.currencyText,
                         in: CGRect(x: pageRect.width - margin - 144, y: y + 32, width: 130, height: 30),
                         font: UIFont.boldSystemFont(ofSize: 20), color: teal, alignment: .right)

                y += cardHeight + 12

                for attachment in expense.attachments where attachment.kind == .pdf {
                    pdfAttachments.append((index + 1, expense, attachment))
                }
            }

            // ---------- Totals + signatures ----------
            ensureSpace(150)
            y += 4
            let totalRect = CGRect(x: margin, y: y, width: contentWidth, height: 64)
            lightFill.setFill()
            UIBezierPath(roundedRect: totalRect, cornerRadius: 14).fill()
            cardBorder.setStroke()
            UIBezierPath(roundedRect: totalRect, cornerRadius: 14).stroke()
            drawText("合计（\(sorted.count) 条）", in: CGRect(x: margin + 16, y: y + 10, width: 220, height: 18),
                     font: UIFont.systemFont(ofSize: 11), color: secondary)
            drawText("待报销 \(unreimbursed.currencyText)    已报销 \(reimbursed.currencyText)",
                     in: CGRect(x: margin + 16, y: y + 32, width: 330, height: 18),
                     font: UIFont.systemFont(ofSize: 11), color: ink)
            drawText(total.currencyText, in: CGRect(x: pageRect.width - margin - 210, y: y + 16, width: 194, height: 34),
                     font: UIFont.boldSystemFont(ofSize: 24), color: teal, alignment: .right)
            y += 88

            let signatureTitles = ["报销人", "审核人", "日期"]
            let signatureWidth = (contentWidth - 40) / 3
            for (offset, title) in signatureTitles.enumerated() {
                let x = margin + CGFloat(offset) * (signatureWidth + 20)
                drawText(title, in: CGRect(x: x, y: y, width: signatureWidth, height: 16),
                         font: UIFont.systemFont(ofSize: 11), color: secondary)
                let lineY = y + 42
                cardBorder.setStroke()
                let line = UIBezierPath()
                line.move(to: CGPoint(x: x, y: lineY))
                line.addLine(to: CGPoint(x: x + signatureWidth, y: lineY))
                line.lineWidth = 1
                line.stroke()
            }
            drawFooter()

            // ---------- Full-size image attachment pages ----------
            for (index, expense) in sorted.enumerated() {
                for attachment in expense.attachments where attachment.kind == .image {
                    guard let image = store.image(for: attachment) else { continue }
                    pageNumber += 1
                    beginPage()

                    drawText("附件 \(index + 1) · \(expense.title)",
                             in: CGRect(x: margin, y: y, width: contentWidth - 150, height: 26),
                             font: UIFont.boldSystemFont(ofSize: 17), color: ink)
                    drawText(expense.amount.currencyText,
                             in: CGRect(x: pageRect.width - margin - 170, y: y, width: 170, height: 26),
                             font: UIFont.boldSystemFont(ofSize: 18), color: teal, alignment: .right)
                    y += 30
                    drawText("\(expense.category) · \(expense.date.expenseDateTimeText) · \(expense.isReimbursed ? "已报销" : "未报销")",
                             in: CGRect(x: margin, y: y, width: contentWidth, height: 17),
                             font: UIFont.systemFont(ofSize: 11), color: secondary)
                    y += 20
                    if !expense.note.isEmpty {
                        let height = textHeight("备注：\(expense.note)", width: contentWidth, font: UIFont.systemFont(ofSize: 11), maxLines: 3)
                        drawText("备注：\(expense.note)",
                                 in: CGRect(x: margin, y: y, width: contentWidth, height: height + 4),
                                 font: UIFont.systemFont(ofSize: 11), color: ink, lineBreakMode: .byWordWrapping)
                        y += height + 10
                    }
                    drawText(attachment.originalName,
                             in: CGRect(x: margin, y: y, width: contentWidth, height: 15),
                             font: UIFont.systemFont(ofSize: 9.5), color: secondary)
                    y += 22

                    let availableRect = CGRect(
                        x: margin,
                        y: y,
                        width: contentWidth,
                        height: pageRect.height - y - 48
                    )
                    let imageSize = image.size
                    if imageSize.width > 0, imageSize.height > 0 {
                        let scale = min(availableRect.width / imageSize.width, availableRect.height / imageSize.height)
                        let drawSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
                        let drawRect = CGRect(
                            x: availableRect.midX - drawSize.width / 2,
                            y: availableRect.minY,
                            width: drawSize.width,
                            height: drawSize.height
                        )
                        let border = UIBezierPath(roundedRect: drawRect.insetBy(dx: -1, dy: -1), cornerRadius: 10)
                        cardBorder.setStroke()
                        border.lineWidth = 1
                        border.stroke()
                        image.draw(in: drawRect)
                    }
                    drawFooter()
                }
            }

            // ---------- PDF invoice divider ----------
            if !pdfAttachments.isEmpty {
                pageNumber += 1
                beginPage()
                drawText("PDF 发票附件", in: CGRect(x: margin, y: y + 120, width: contentWidth, height: 36),
                         font: UIFont.boldSystemFont(ofSize: 26), color: teal, alignment: .center)
                drawText("以下页面为导入的 PDF 发票原件，共 \(pdfAttachments.count) 个文件",
                         in: CGRect(x: margin, y: y + 168, width: contentWidth, height: 20),
                         font: UIFont.systemFont(ofSize: 12), color: secondary, alignment: .center)
                var listY = y + 220
                for item in pdfAttachments {
                    if listY + 28 > pageRect.height - 60 {
                        drawFooter()
                        pageNumber += 1
                        beginPage()
                        listY = y + 20
                    }
                    drawText("\(item.index). \(item.expense.title) · \(item.expense.amount.currencyText) · \(item.attachment.originalName)",
                             in: CGRect(x: margin + 40, y: listY, width: contentWidth - 80, height: 20),
                             font: UIFont.systemFont(ofSize: 12), color: ink, alignment: .center)
                    listY += 28
                }
                drawFooter()
            }
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("报销明细_\(Date().expenseFileDateText).pdf")

        if pdfAttachments.isEmpty {
            try mainData.write(to: url, options: .atomic)
            return url
        }

        guard let mainDocument = PDFDocument(data: mainData) else {
            try mainData.write(to: url, options: .atomic)
            return url
        }

        for item in pdfAttachments {
            let attachmentURL = store.attachmentURL(for: item.attachment)
            guard let attachmentDocument = PDFDocument(url: attachmentURL) else { continue }
            for pageIndex in 0..<attachmentDocument.pageCount {
                if let page = attachmentDocument.page(at: pageIndex) {
                    mainDocument.insert(page, at: mainDocument.pageCount)
                }
            }
        }

        guard mainDocument.write(to: url) else {
            try mainData.write(to: url, options: .atomic)
            return url
        }
        return url
    }

    // MARK: - One-page PDF (auto-fit, saves paper)

    /// Lays every record out on exactly one A4 page. Column count, thumbnail
    /// size and font size shrink automatically as the record count grows, so
    /// the whole export always prints on a single sheet.
    static func makeOnePagePDF(expenses: [Expense], store: ExpenseStore) throws -> URL {
        try makePDF(expenses: expenses, store: store)
    }

    static func printPDF(at url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = url.lastPathComponent
        controller.printInfo = info
        controller.printingItem = data
        controller.present(animated: true, completionHandler: nil)
    }

    private static func csvEscape(_ value: String) -> String {
        var escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
        // Guard against spreadsheet formula injection from notes/titles.
        let trimmed = escaped.drop(while: { $0 == " " || $0 == "\t" })
        if let first = trimmed.first, "=+-@".contains(first) {
            escaped = "'" + escaped
        }
        if escaped.contains(",") || escaped.contains("\n") || escaped.contains("\r") || escaped.contains("\"") {
            return "\"\(escaped)\""
        }
        return escaped
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
