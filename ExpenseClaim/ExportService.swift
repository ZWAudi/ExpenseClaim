import Foundation
import PDFKit
import SwiftUI
import UIKit

enum ExportService {
    // MARK: - CSV

    static func makeCSV(expenses: [Expense], scope: String = "") throws -> URL {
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
                expense.status.title
            ]
            lines.append(row.map(csvEscape).joined(separator: ","))
        }

        let total = sorted.reduce(0) { $0 + $1.amount }
        let unreimbursed = sorted.filter { $0.status == .pending }.reduce(0) { $0 + $1.amount }
        let submitted = sorted.filter { $0.status == .submitted }.reduce(0) { $0 + $1.amount }
        let reimbursed = sorted.filter { $0.status == .reimbursed }.reduce(0) { $0 + $1.amount }
        lines.append(["", "", "", "", "合计", total.amountText, "待报销 \(unreimbursed.amountText) 元，已提交 \(submitted.amountText) 元，已报销 \(reimbursed.amountText) 元", "", ""].map(csvEscape).joined(separator: ","))
        if !scope.isEmpty {
            lines.append(["", "", "", "", "导出范围", "", scope, "", ""].map(csvEscape).joined(separator: ","))
        }

        let content = "\u{FEFF}" + lines.joined(separator: "\r\n")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("报销明细_\(Date().expenseFileDateText).csv")
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - PDF

    static func makePDF(expenses: [Expense], store: ExpenseStore, title: String = "报销明细表", scope: String = "") throws -> URL {
        let title = sanitizedTitle(title)
        let sorted = expenses.sorted { $0.date < $1.date }
        let pageRect = CGRect(x: 0, y: 0, width: 595.28, height: 841.89) // A4
        let margin: CGFloat = 36
        let contentWidth = pageRect.width - margin * 2

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: title,
            kCGPDFContextCreator as String: "报销记账"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)

        let teal = UIColor(white: 0.12, alpha: 1)
        let mint = UIColor(white: 0.38, alpha: 1)
        let ink = UIColor(white: 0.05, alpha: 1)
        let secondary = UIColor(white: 0.35, alpha: 1)
        let cardBorder = UIColor(white: 0.72, alpha: 1)
        let lightFill = UIColor(white: 0.97, alpha: 1)

        let total = sorted.reduce(0) { $0 + $1.amount }
        let unreimbursed = sorted.filter { $0.status == .pending }.reduce(0) { $0 + $1.amount }
        let submitted = sorted.filter { $0.status == .submitted }.reduce(0) { $0 + $1.amount }
        let reimbursed = sorted.filter { $0.status == .reimbursed }.reduce(0) { $0 + $1.amount }
        let categoryTotals: [(category: String, total: Double, count: Int)] =
            Dictionary(grouping: sorted, by: \.category)
                .map { category, items in
                    (category: category, total: items.reduce(0.0) { $0 + $1.amount }, count: items.count)
                }
                .sorted { $0.total > $1.total }

        var pdfAttachments: [(index: Int, expense: Expense, attachment: ExpenseAttachment)] = []

        let mainData = renderer.pdfData { context in
            var y: CGFloat = margin
            var pageNumber = 1

            func drawFooter() {
                let left = "报销记账 · \(title)" as NSString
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

            /// Draws text shrinking the font instead of truncating, so
            /// a large year-end total is never printed cut off.
            func drawFittedText(
                _ text: String,
                in rect: CGRect,
                baseSize: CGFloat,
                bold: Bool,
                color: UIColor,
                alignment: NSTextAlignment = .left,
                minSize: CGFloat = 8
            ) {
                var size: CGFloat = baseSize
                var font: UIFont = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
                var width: CGFloat = (text as NSString).size(withAttributes: [.font: font]).width
                while width > rect.width, size > minSize {
                    size -= 1
                    font = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
                    width = (text as NSString).size(withAttributes: [.font: font]).width
                }
                drawText(text, in: rect, font: font, color: color, alignment: alignment)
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
                    UIColor(white: 0.93, alpha: 1).setFill()
                    path.fill()
                    let symbol: String
                    if expense.attachments.isEmpty {
                        symbol = "无附件"
                    } else if expense.attachments.contains(where: { $0.kind == .pdf }) {
                        symbol = "PDF\n发票"
                    } else {
                        symbol = "附件\n缺失"
                    }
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

            let headerRect = CGRect(x: margin, y: y, width: contentWidth, height: 136)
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

            drawText(title, in: CGRect(x: margin + 20, y: y + 16, width: 260, height: 34),
                     font: UIFont.boldSystemFont(ofSize: 26), color: .white)
            drawText("导出时间：\(Date().expenseDateTimeText)    共 \(sorted.count) 条记录",
                     in: CGRect(x: margin + 20, y: y + 56, width: 330, height: 18),
                     font: UIFont.systemFont(ofSize: 11), color: UIColor.white.withAlphaComponent(0.86))
            if !scope.isEmpty {
                drawText("导出范围：\(scope)",
                         in: CGRect(x: margin + 20, y: y + 80, width: 330, height: 18),
                         font: UIFont.systemFont(ofSize: 11), color: UIColor.white.withAlphaComponent(0.86))
            }
            drawFittedText("待报销 \(unreimbursed.currencyText) · 已提交 \(submitted.currencyText) · 已报销 \(reimbursed.currencyText)",
                           in: CGRect(x: margin + 20, y: y + 104, width: 330, height: 18),
                           baseSize: 11, bold: false, color: UIColor.white.withAlphaComponent(0.86))

            drawText("合计金额", in: CGRect(x: pageRect.width - margin - 190, y: y + 18, width: 170, height: 18),
                     font: UIFont.systemFont(ofSize: 11), color: UIColor.white.withAlphaComponent(0.86), alignment: .right)
            drawFittedText(total.currencyText,
                           in: CGRect(x: pageRect.width - margin - 220, y: y + 40, width: 200, height: 40),
                           baseSize: 28, bold: true, color: .white, alignment: .right, minSize: 12)

            y += 152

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
                // Long notes used to be cut at 3 lines in the detailed
                // export; the card now grows to show up to 8.
                let noteHeight = textHeight("备注：\(noteText)", width: detailWidth, font: UIFont.systemFont(ofSize: 10.5), maxLines: 8)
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
                    fill: UIColor(white: 0.93, alpha: 1),
                    color: teal
                ) + 7
                _ = drawPill(
                    text: expense.status.title,
                    x: pillX, y: y + 39,
                    fill: expense.status == .reimbursed
                        ? UIColor(white: 0.88, alpha: 1)
                        : (expense.status == .submitted
                            ? UIColor(white: 0.93, alpha: 1)
                            : UIColor(white: 0.96, alpha: 1)),
                    color: expense.status == .reimbursed
                        ? UIColor(white: 0.12, alpha: 1)
                        : UIColor(white: 0.30, alpha: 1)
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
                // Shrink large amounts instead of truncating them.
                let amountText = expense.amount.currencyText
                var amountFontSize: CGFloat = 20
                while amountFontSize > 11,
                      (amountText as NSString).size(withAttributes: [.font: UIFont.boldSystemFont(ofSize: amountFontSize)]).width > 130 {
                    amountFontSize -= 1
                }
                drawText(amountText,
                         in: CGRect(x: pageRect.width - margin - 144, y: y + 32, width: 130, height: 30),
                         font: UIFont.boldSystemFont(ofSize: amountFontSize), color: teal, alignment: .right)

                y += cardHeight + 12

                for attachment in expense.attachments where attachment.kind == .pdf {
                    pdfAttachments.append((index + 1, expense, attachment))
                }
            }

            // ---------- Totals + signatures ----------
            ensureSpace(168)
            y += 4
            let totalRect = CGRect(x: margin, y: y, width: contentWidth, height: 82)
            lightFill.setFill()
            UIBezierPath(roundedRect: totalRect, cornerRadius: 14).fill()
            cardBorder.setStroke()
            UIBezierPath(roundedRect: totalRect, cornerRadius: 14).stroke()
            drawText("合计（\(sorted.count) 条）", in: CGRect(x: margin + 16, y: y + 10, width: 220, height: 18),
                     font: UIFont.systemFont(ofSize: 11), color: secondary)
            drawFittedText("待报销 \(unreimbursed.currencyText)    已提交 \(submitted.currencyText)    已报销 \(reimbursed.currencyText)",
                           in: CGRect(x: margin + 16, y: y + 32, width: 360, height: 18),
                           baseSize: 11, bold: false, color: ink)
            drawFittedText("合计大写：\(total.chineseUppercaseAmountText)",
                           in: CGRect(x: margin + 16, y: y + 54, width: contentWidth - 32, height: 18),
                           baseSize: 11, bold: false, color: ink, minSize: 7)
            drawFittedText(total.currencyText,
                           in: CGRect(x: pageRect.width - margin - 210, y: y + 16, width: 194, height: 34),
                           baseSize: 24, bold: true, color: teal, alignment: .right, minSize: 12)
            y += 106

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
                    // A corrupt/unreadable voucher still gets its page,
                    // clearly marked, instead of silently vanishing
                    // from the printed bundle.
                    let image: UIImage? = store.image(for: attachment)
                    pageNumber += 1
                    beginPage()

                    drawText("附件 \(index + 1) · \(expense.title)",
                             in: CGRect(x: margin, y: y, width: contentWidth - 150, height: 26),
                             font: UIFont.boldSystemFont(ofSize: 17), color: ink)
                    drawText(expense.amount.currencyText,
                             in: CGRect(x: pageRect.width - margin - 170, y: y, width: 170, height: 26),
                             font: UIFont.boldSystemFont(ofSize: 18), color: teal, alignment: .right)
                    y += 30
                    drawText("\(expense.category) · \(expense.date.expenseDateTimeText) · \(expense.status.title)",
                             in: CGRect(x: margin, y: y, width: contentWidth, height: 17),
                             font: UIFont.systemFont(ofSize: 11), color: secondary)
                    y += 20
                    if !expense.note.isEmpty {
                        let height = textHeight("备注：\(expense.note)", width: contentWidth, font: UIFont.systemFont(ofSize: 11), maxLines: 8)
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
                    if let image = image, image.size.width > 0, image.size.height > 0 {
                        let imageSize = image.size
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
                    } else {
                        drawText("附件文件已损坏或丢失，无法打印\n请回 App 里重新导入这张凭证后再导出",
                                 in: CGRect(x: margin, y: availableRect.midY - 30, width: contentWidth, height: 60),
                                 font: UIFont.boldSystemFont(ofSize: 15), color: teal,
                                 alignment: .center, lineBreakMode: .byWordWrapping)
                    }
                    drawFooter()
                }
            }

            // ---------- PDF invoice divider ----------
            if !pdfAttachments.isEmpty {
                pageNumber += 1
                beginPage()
                // Invoice files that no longer open are marked in the
                // list below instead of being promised and then
                // silently absent from the merged pages.
                var unreadableCount: Int = 0
                for item in pdfAttachments {
                    let url: URL = store.attachmentURL(for: item.attachment)
                    if PDFDocument(url: url) == nil {
                        unreadableCount += 1
                    }
                }
                drawText("PDF 发票附件", in: CGRect(x: margin, y: y + 120, width: contentWidth, height: 36),
                         font: UIFont.boldSystemFont(ofSize: 26), color: teal, alignment: .center)
                let subtitle: String
                if unreadableCount == 0 {
                    subtitle = "以下页面为导入的 PDF 发票原件，共 \(pdfAttachments.count) 个文件"
                } else {
                    subtitle = "以下页面为导入的 PDF 发票原件，共 \(pdfAttachments.count) 个文件，其中 \(unreadableCount) 个已损坏无法附上（清单里已标注）"
                }
                drawText(subtitle,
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
                    let itemURL: URL = store.attachmentURL(for: item.attachment)
                    let readable: Bool = PDFDocument(url: itemURL) != nil
                    let suffix: String = readable ? "" : "（文件损坏，未能附上）"
                    drawText("\(item.index). \(item.expense.title) · \(item.expense.amount.currencyText) · \(item.attachment.originalName)\(suffix)",
                             in: CGRect(x: margin + 40, y: listY, width: contentWidth - 80, height: 20),
                             font: UIFont.systemFont(ofSize: 12), color: ink, alignment: .center)
                    listY += 28
                }
                drawFooter()
            }
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(title)_\(Date().expenseFileDateText).pdf")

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

    /// Layout metrics for the one-page export, derived purely from the
    /// record count. Kept as a plain struct with explicit types so the
    /// drawing code below stays simple for the type checker.
    private struct OnePageLayout {
        let columns: Int
        let rows: Int
        let gap: CGFloat
        let cellWidth: CGFloat
        let cellHeight: CGFloat
        let thumbSide: CGFloat
        let textWidth: CGFloat
        let padX: CGFloat
        let padY: CGFloat
        let titleSize: CGFloat
        let amountSize: CGFloat
        let metaSize: CGFloat
        /// 5 = roomy, 4 = compact, 3 = very dense (see makeOnePagePDF).
        let lineCount: Int
        let noteLineCount: Int
        let lineHeights: [CGFloat]
        let spacing: CGFloat
        let totalTextHeight: CGFloat
    }

    /// Column tiers by record count, then cell/font sizes shrink to fit
    /// the fixed grid area, so any number of records lands on one page:
    ///   1-4 records: 1 column    5-12: 2 columns   13-28: 3 columns
    ///   29-48: 4 columns         49-80: 5 columns  81+: 6 columns
    private static func onePageLayout(count: Int, contentWidth: CGFloat, gridHeight: CGFloat) -> OnePageLayout {
        let safeCount: Int = max(count, 1)
        let columns: Int
        switch safeCount {
        case 1...4: columns = 1
        case 5...12: columns = 2
        case 13...28: columns = 3
        case 29...48: columns = 4
        case 49...80: columns = 5
        default: columns = 6
        }
        let rows: Int = (safeCount + columns - 1) / columns
        let gap: CGFloat = rows <= 10 ? 8 : (rows <= 16 ? 6 : 5)
        let cellWidth: CGFloat = (contentWidth - CGFloat(columns - 1) * gap) / CGFloat(columns)
        let rawCellHeight: CGFloat = (gridHeight - CGFloat(rows - 1) * gap) / CGFloat(rows)
        // Cap the height for few records so cards do not stretch absurdly;
        // the grid block is then centred vertically in the grid area.
        let cellHeight: CGFloat = min(rawCellHeight, CGFloat(150))

        let padX: CGFloat = 8
        let padY: CGFloat = max(CGFloat(4), min(CGFloat(8), cellHeight * 0.07))
        // Thumbnail: square, bounded by cell height, a share of the cell
        // width, and leaving at least ~64pt for text where possible.
        let thumbFloor: CGFloat = cellWidth >= 110 ? 28 : 22
        var thumbSide: CGFloat = min(cellHeight - padY * 2, CGFloat(120))
        thumbSide = min(thumbSide, max(thumbFloor, cellWidth * 0.30))
        thumbSide = min(thumbSide, max(thumbFloor, cellWidth - padX * 2 - 7 - 64))
        thumbSide = max(CGFloat(14), thumbSide)
        let textWidth: CGFloat = cellWidth - padX * 2 - thumbSide - 7

        // Font scale follows cell height, softened by available text width.
        let heightScale: CGFloat = cellHeight / 92
        let widthScale: CGFloat = 0.45 + textWidth / 150
        var scale: CGFloat = min(heightScale, widthScale)
        scale = max(CGFloat(0.5), min(CGFloat(1.15), scale))
        var titleSize: CGFloat = max(CGFloat(6.5), 12.5 * scale)
        var amountSize: CGFloat = max(CGFloat(7), 13.5 * scale)
        var metaSize: CGFloat = max(CGFloat(6), 9.5 * scale)

        let lineCount: Int = cellHeight >= 80 ? 5 : (cellHeight >= 40 ? 4 : 3)
        let noteLineCount: Int = cellHeight >= 108 ? 2 : 1

        func measureLineHeights(title: CGFloat, amount: CGFloat, meta: CGFloat) -> [CGFloat] {
            let titleHeight: CGFloat = UIFont.boldSystemFont(ofSize: title).lineHeight
            let amountHeight: CGFloat = UIFont.boldSystemFont(ofSize: amount).lineHeight
            let metaHeight: CGFloat = UIFont.systemFont(ofSize: meta).lineHeight
            if lineCount == 5 {
                return [titleHeight, amountHeight, metaHeight, metaHeight, metaHeight * CGFloat(noteLineCount)]
            }
            if lineCount == 4 {
                return [titleHeight, amountHeight, metaHeight, metaHeight]
            }
            return [titleHeight, amountHeight, metaHeight]
        }

        // Guarantee the text block fits the cell: if the minimum font
        // sizes above still overflow (very dense pages), shrink all
        // sizes by one common factor instead of overlapping cards.
        let availableHeight: CGFloat = cellHeight - padY * 2
        var lineHeights: [CGFloat] = measureLineHeights(title: titleSize, amount: amountSize, meta: metaSize)
        var contentHeight: CGFloat = 0
        for height in lineHeights { contentHeight += height }
        let neededHeight: CGFloat = contentHeight + 1.5 * CGFloat(lineCount - 1)
        if neededHeight > availableHeight {
            let fit: CGFloat = availableHeight / neededHeight
            titleSize *= fit
            amountSize *= fit
            metaSize *= fit
            lineHeights = measureLineHeights(title: titleSize, amount: amountSize, meta: metaSize)
            contentHeight = 0
            for height in lineHeights { contentHeight += height }
        }
        var spacing: CGFloat = (availableHeight - contentHeight) / CGFloat(lineCount - 1)
        spacing = max(CGFloat(0.5), min(CGFloat(6), spacing))
        let totalTextHeight: CGFloat = contentHeight + spacing * CGFloat(lineCount - 1)

        return OnePageLayout(
            columns: columns,
            rows: rows,
            gap: gap,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            thumbSide: thumbSide,
            textWidth: textWidth,
            padX: padX,
            padY: padY,
            titleSize: titleSize,
            amountSize: amountSize,
            metaSize: metaSize,
            lineCount: lineCount,
            noteLineCount: noteLineCount,
            lineHeights: lineHeights,
            spacing: spacing,
            totalTextHeight: totalTextHeight
        )
    }

    /// Single A4 page holding every record. Column count, thumbnail size
    /// and font sizes adapt to the record count (see onePageLayout), so
    /// the whole list always fits on one sheet for printing.
    /// Each card shows thumbnail, title, amount, category, date/time and
    /// note; the left accent bar marks status in grayscale for
    /// black-and-white printing (dark = 已报销, mid = 已提交,
    /// light = 未报销). Header carries the total, footer the
    /// 待报销/已提交/已报销 split and signature lines.
    static func makeOnePagePDF(expenses: [Expense], store: ExpenseStore, title: String = "报销明细表", scope: String = "") throws -> URL {
        let title = sanitizedTitle(title)
        let sorted: [Expense] = expenses.sorted { $0.date < $1.date }
        let pageRect = CGRect(x: 0, y: 0, width: 595.28, height: 841.89) // A4
        let margin: CGFloat = 28
        let contentWidth: CGFloat = pageRect.width - margin * 2
        let headerHeight: CGFloat = 58
        let footerHeight: CGFloat = 70
        let gridTop: CGFloat = margin + headerHeight + 10
        let footerTop: CGFloat = pageRect.height - margin - footerHeight
        let gridHeight: CGFloat = footerTop - 8 - gridTop
        let layout: OnePageLayout = onePageLayout(count: sorted.count, contentWidth: contentWidth, gridHeight: gridHeight)

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: title,
            kCGPDFContextCreator as String: "报销记账"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)

        let teal = UIColor(white: 0.12, alpha: 1)
        let mint = UIColor(white: 0.38, alpha: 1)
        let ink = UIColor(white: 0.05, alpha: 1)
        let secondary = UIColor(white: 0.35, alpha: 1)
        let cardBorder = UIColor(white: 0.72, alpha: 1)
        let doneGreen = UIColor(white: 0.12, alpha: 1)
        let submittedGray = UIColor(white: 0.42, alpha: 1)
        let pendingOrange = UIColor(white: 0.68, alpha: 1)

        let total: Double = sorted.reduce(0) { $0 + $1.amount }
        let unreimbursed: Double = sorted.filter { $0.status == .pending }.reduce(0) { $0 + $1.amount }
        let submitted: Double = sorted.filter { $0.status == .submitted }.reduce(0) { $0 + $1.amount }
        let reimbursed: Double = sorted.filter { $0.status == .reimbursed }.reduce(0) { $0 + $1.amount }

        // Compact date (no year) only when the text column is narrow and
        // all records fall in one year, so the year is never ambiguous.
        let fullDateFormatter = DateFormatter()
        fullDateFormatter.locale = Locale(identifier: "en_US_POSIX")
        fullDateFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        let compactDateFormatter = DateFormatter()
        compactDateFormatter.locale = Locale(identifier: "en_US_POSIX")
        compactDateFormatter.dateFormat = "MM-dd HH:mm"
        var spansMultipleYears: Bool = false
        if let first: Expense = sorted.first, let last: Expense = sorted.last {
            let calendar: Calendar = Calendar.current
            let firstYear: Int = calendar.component(.year, from: first.date)
            let lastYear: Int = calendar.component(.year, from: last.date)
            spansMultipleYears = firstYear != lastYear
        }
        let useCompactDate: Bool = layout.textWidth < 64 && !spansMultipleYears
        let dateFormatter: DateFormatter = useCompactDate ? compactDateFormatter : fullDateFormatter
        let notePrefix: String = layout.textWidth >= 72 ? "备注：" : ""

        let data: Data = renderer.pdfData { context in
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
                (text as NSString).draw(
                    in: rect,
                    withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
                )
            }

            /// Draws text shrinking the font (down to minSize) instead of
            /// truncating, so amounts and dates are never cut off.
            func drawFittedText(
                _ text: String,
                in rect: CGRect,
                baseSize: CGFloat,
                bold: Bool,
                color: UIColor,
                minSize: CGFloat = 5,
                alignment: NSTextAlignment = .left
            ) {
                var size: CGFloat = baseSize
                var font: UIFont = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
                var width: CGFloat = (text as NSString).size(withAttributes: [.font: font]).width
                while width > rect.width, size > minSize {
                    size -= 0.5
                    font = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
                    width = (text as NSString).size(withAttributes: [.font: font]).width
                }
                drawText(text, in: rect, font: font, color: color, alignment: alignment)
            }

            func drawThumbnail(for expense: Expense, in rect: CGRect) {
                let corner: CGFloat = max(CGFloat(4), min(CGFloat(10), rect.width / 5))
                let path = UIBezierPath(roundedRect: rect, cornerRadius: corner)
                let maxPixels: CGFloat = min(CGFloat(520), max(CGFloat(160), rect.width * 3))
                if let attachment: ExpenseAttachment = expense.attachments.first(where: { $0.kind == .image }),
                   let image: UIImage = store.thumbnail(for: attachment, maxPixelSize: maxPixels) {
                    context.cgContext.saveGState()
                    path.addClip()
                    // Aspect-fill crop, same as the detailed PDF.
                    let scale: CGFloat = max(rect.width / image.size.width, rect.height / image.size.height)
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
                    UIColor(white: 0.93, alpha: 1).setFill()
                    path.fill()
                    let isPDF: Bool = expense.attachments.contains { $0.kind == .pdf }
                    let label: String
                    if rect.width >= 34 {
                        label = isPDF ? "PDF\n发票" : (expense.attachments.isEmpty ? "无附件" : "附件\n缺失")
                    } else {
                        label = isPDF ? "PDF" : (expense.attachments.isEmpty ? "无" : "缺")
                    }
                    let labelSize: CGFloat = max(CGFloat(7), min(CGFloat(11), rect.width * 0.28))
                    let labelFont: UIFont = UIFont.boldSystemFont(ofSize: labelSize)
                    let labelHeight: CGFloat = min(rect.height, labelFont.lineHeight * 2 + 2)
                    drawText(
                        label,
                        in: CGRect(x: rect.minX + 2, y: rect.midY - labelHeight / 2, width: rect.width - 4, height: labelHeight),
                        font: labelFont,
                        color: teal,
                        alignment: .center,
                        lineBreakMode: .byWordWrapping
                    )
                }
                cardBorder.setStroke()
                path.lineWidth = 1
                path.stroke()
            }

            func drawCell(expense: Expense, index: Int, in rect: CGRect) {
                let corner: CGFloat = max(CGFloat(5), min(CGFloat(12), layout.cellHeight / 5))
                let cardPath = UIBezierPath(roundedRect: rect, cornerRadius: corner)
                UIColor.white.setFill()
                cardPath.fill()
                cardBorder.setStroke()
                cardPath.lineWidth = 1
                cardPath.stroke()

                // Status accent bar on the left edge.
                let barInset: CGFloat = layout.cellHeight >= 40 ? 8 : 5
                let barRect = CGRect(x: rect.minX, y: rect.minY + barInset, width: 3.5, height: rect.height - barInset * 2)
                let barColor: UIColor = expense.status == .reimbursed
                    ? doneGreen
                    : (expense.status == .submitted ? submittedGray : pendingOrange)
                barColor.setFill()
                UIBezierPath(roundedRect: barRect, cornerRadius: 1.75).fill()

                let thumbRect = CGRect(
                    x: rect.minX + layout.padX,
                    y: rect.midY - layout.thumbSide / 2,
                    width: layout.thumbSide,
                    height: layout.thumbSide
                )
                drawThumbnail(for: expense, in: thumbRect)

                let textX: CGFloat = thumbRect.maxX + 7
                let noteText: String = expense.note.isEmpty ? "无备注" : expense.note
                let noteColor: UIColor = expense.note.isEmpty ? secondary : ink
                let dateText: String = dateFormatter.string(from: expense.date)
                let statusText: String = expense.status.title

                var lineY: CGFloat = rect.midY - layout.totalTextHeight / 2
                func lineRect(_ line: Int, x: CGFloat, width: CGFloat) -> CGRect {
                    CGRect(x: x, y: lineY, width: width, height: layout.lineHeights[line])
                }
                func advance(_ line: Int) {
                    lineY += layout.lineHeights[line] + layout.spacing
                }

                // Line 1: index + title.
                drawText(
                    "\(index + 1). \(expense.title)",
                    in: lineRect(0, x: textX, width: layout.textWidth),
                    font: UIFont.boldSystemFont(ofSize: layout.titleSize),
                    color: ink
                )
                advance(0)

                // Line 2: amount; category right-aligned on the same
                // line in compact plans, its own line when roomy.
                if layout.lineCount == 5 {
                    drawFittedText(
                        expense.amount.currencyText,
                        in: lineRect(1, x: textX, width: layout.textWidth),
                        baseSize: layout.amountSize,
                        bold: true,
                        color: teal
                    )
                    advance(1)
                    drawText(
                        "\(expense.category) · \(statusText)",
                        in: lineRect(2, x: textX, width: layout.textWidth),
                        font: UIFont.systemFont(ofSize: layout.metaSize),
                        color: secondary
                    )
                    advance(2)
                    drawFittedText(
                        dateText,
                        in: lineRect(3, x: textX, width: layout.textWidth),
                        baseSize: layout.metaSize,
                        bold: false,
                        color: secondary
                    )
                    advance(3)
                    drawText(
                        notePrefix + noteText,
                        in: lineRect(4, x: textX, width: layout.textWidth),
                        font: UIFont.systemFont(ofSize: layout.metaSize),
                        color: noteColor,
                        lineBreakMode: .byWordWrapping
                    )
                } else {
                    let categoryWidth: CGFloat = layout.textWidth * 0.38
                    let amountWidth: CGFloat = layout.textWidth - categoryWidth - 4
                    drawFittedText(
                        expense.amount.currencyText,
                        in: lineRect(1, x: textX, width: amountWidth),
                        baseSize: layout.amountSize,
                        bold: true,
                        color: teal
                    )
                    drawText(
                        expense.category,
                        in: lineRect(1, x: textX + layout.textWidth - categoryWidth, width: categoryWidth),
                        font: UIFont.systemFont(ofSize: layout.metaSize),
                        color: secondary,
                        alignment: .right
                    )
                    advance(1)
                    if layout.lineCount == 4 {
                        let dateLine: String = layout.cellHeight >= 54 ? "\(dateText) · \(statusText)" : dateText
                        drawFittedText(
                            dateLine,
                            in: lineRect(2, x: textX, width: layout.textWidth),
                            baseSize: layout.metaSize,
                            bold: false,
                            color: secondary
                        )
                        advance(2)
                        drawText(
                            notePrefix + noteText,
                            in: lineRect(3, x: textX, width: layout.textWidth),
                            font: UIFont.systemFont(ofSize: layout.metaSize),
                            color: noteColor
                        )
                    } else {
                        // Very dense: date and note share the last line,
                        // date first so it is never truncated away.
                        let lastLine: String = expense.note.isEmpty ? dateText : "\(dateText) \(noteText)"
                        drawText(
                            lastLine,
                            in: lineRect(2, x: textX, width: layout.textWidth),
                            font: UIFont.systemFont(ofSize: layout.metaSize),
                            color: noteColor
                        )
                    }
                }
            }

            // ---------- Header ----------
            context.beginPage()
            let headerRect = CGRect(x: margin, y: margin, width: contentWidth, height: headerHeight)
            let headerPath = UIBezierPath(roundedRect: headerRect, cornerRadius: 14)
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

            drawText(title,
                     in: CGRect(x: margin + 16, y: margin + 9, width: 300, height: 26),
                     font: UIFont.boldSystemFont(ofSize: 19), color: .white)
            let scopeText: String = scope.isEmpty ? "" : "    范围：\(scope)"
            drawText("导出时间：\(Date().expenseDateTimeText)    共 \(sorted.count) 条\(scopeText)",
                     in: CGRect(x: margin + 16, y: margin + 38, width: 350, height: 15),
                     font: UIFont.systemFont(ofSize: 9.5), color: UIColor.white.withAlphaComponent(0.86))
            drawText("合计金额",
                     in: CGRect(x: pageRect.width - margin - 190, y: margin + 8, width: 174, height: 14),
                     font: UIFont.systemFont(ofSize: 9.5), color: UIColor.white.withAlphaComponent(0.86), alignment: .right)
            drawFittedText(total.currencyText,
                           in: CGRect(x: pageRect.width - margin - 220, y: margin + 23, width: 204, height: 30),
                           baseSize: 22, bold: true, color: .white, minSize: 11, alignment: .right)

            // ---------- Record grid ----------
            if sorted.isEmpty {
                drawText("暂无记录",
                         in: CGRect(x: margin, y: gridTop + gridHeight / 2 - 16, width: contentWidth, height: 24),
                         font: UIFont.boldSystemFont(ofSize: 16), color: secondary, alignment: .center)
                drawText("添加报销记录后再导出",
                         in: CGRect(x: margin, y: gridTop + gridHeight / 2 + 14, width: contentWidth, height: 16),
                         font: UIFont.systemFont(ofSize: 10.5), color: secondary, alignment: .center)
            } else {
                let blockHeight: CGFloat = CGFloat(layout.rows) * layout.cellHeight
                    + CGFloat(layout.rows - 1) * layout.gap
                let gridY: CGFloat = gridTop + max(CGFloat(0), (gridHeight - blockHeight) / 2)
                for (index, expense) in sorted.enumerated() {
                    let column: Int = index % layout.columns
                    let row: Int = index / layout.columns
                    let cellRect = CGRect(
                        x: margin + CGFloat(column) * (layout.cellWidth + layout.gap),
                        y: gridY + CGFloat(row) * (layout.cellHeight + layout.gap),
                        width: layout.cellWidth,
                        height: layout.cellHeight
                    )
                    drawCell(expense: expense, index: index, in: cellRect)
                }
            }

            // ---------- Footer: split + signatures ----------
            cardBorder.setStroke()
            let divider = UIBezierPath()
            divider.move(to: CGPoint(x: margin, y: footerTop))
            divider.addLine(to: CGPoint(x: pageRect.width - margin, y: footerTop))
            divider.lineWidth = 1
            divider.stroke()

            drawFittedText("待报销 \(unreimbursed.currencyText)    已提交 \(submitted.currencyText)    已报销 \(reimbursed.currencyText)",
                           in: CGRect(x: margin, y: footerTop + 7, width: 360, height: 17),
                           baseSize: 11.5, bold: true, color: ink, minSize: 8)
            drawText("左侧竖条：深色已报销 · 中灰已提交 · 浅灰未报销",
                     in: CGRect(x: pageRect.width - margin - 230, y: footerTop + 9, width: 230, height: 14),
                     font: UIFont.systemFont(ofSize: 8.5), color: secondary, alignment: .right)
            drawFittedText("合计大写：\(total.chineseUppercaseAmountText)",
                           in: CGRect(x: margin, y: footerTop + 27, width: contentWidth, height: 15),
                           baseSize: 10, bold: false, color: ink, minSize: 7)

            let signatureTitles: [String] = ["报销人", "审核人", "日期"]
            let signatureWidth: CGFloat = (contentWidth - 40) / 3
            let signatureY: CGFloat = footerTop + 48
            for (offset, title) in signatureTitles.enumerated() {
                let x: CGFloat = margin + CGFloat(offset) * (signatureWidth + 20)
                drawText(title,
                         in: CGRect(x: x, y: signatureY, width: 42, height: 15),
                         font: UIFont.systemFont(ofSize: 10.5), color: secondary)
                let lineY: CGFloat = signatureY + 15
                cardBorder.setStroke()
                let line = UIBezierPath()
                line.move(to: CGPoint(x: x + 44, y: lineY))
                line.addLine(to: CGPoint(x: x + signatureWidth, y: lineY))
                line.lineWidth = 1
                line.stroke()
            }
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(title)_\(Date().expenseFileDateText).pdf")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// User-customizable export title; falls back to the default when blank
    /// and strips characters that cannot appear in a file name.
    static func sanitizedTitle(_ raw: String) -> String {
        let cleaned = raw
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t"))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "报销明细表" : String(cleaned.prefix(40))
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
    var onComplete: ((Bool) -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            onComplete?(completed)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
