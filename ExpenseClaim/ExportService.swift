import Foundation
import PDFKit
import SwiftUI
import UIKit

enum ExportService {
    static func makeCSV(expenses: [Expense]) throws -> URL {
        var lines: [String] = []
        lines.append(["序号", "日期", "类别", "事项", "金额（元）", "备注", "附件数", "状态"].map(csvEscape).joined(separator: ","))

        let sorted = expenses.sorted { $0.date < $1.date }
        for (index, expense) in sorted.enumerated() {
            let row = [
                "\(index + 1)",
                expense.date.expenseDateText,
                expense.category,
                expense.title,
                String(format: "%.2f", expense.amount),
                expense.note,
                "\(expense.attachments.count)",
                expense.isReimbursed ? "已报销" : "未报销"
            ]
            lines.append(row.map(csvEscape).joined(separator: ","))
        }

        let total = sorted.reduce(0) { $0 + $1.amount }
        lines.append(["", "", "", "合计", String(format: "%.2f", total), "", "", ""].map(csvEscape).joined(separator: ","))

        let content = "\u{FEFF}" + lines.joined(separator: "\r\n")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("报销明细_\(Date().expenseFileDateText).csv")
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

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

        let titleFont = UIFont.boldSystemFont(ofSize: 22)
        let headerFont = UIFont.boldSystemFont(ofSize: 11)
        let bodyFont = UIFont.systemFont(ofSize: 11)
        let smallFont = UIFont.systemFont(ofSize: 10)

        let columns: [(title: String, width: CGFloat)] = [
            ("序号", 36),
            ("日期", 78),
            ("类别", 58),
            ("事项", 148),
            ("金额（元）", 82),
            ("备注", 121)
        ]

        var pdfAttachments: [(expense: Expense, attachment: ExpenseAttachment)] = []

        let mainData = renderer.pdfData { context in
            var y: CGFloat = margin
            var pageNumber = 1

            func drawFooter() {
                let text = "第 \(pageNumber) 页" as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: smallFont,
                    .foregroundColor: UIColor.gray
                ]
                let size = text.size(withAttributes: attributes)
                text.draw(
                    at: CGPoint(x: pageRect.width - margin - size.width, y: pageRect.height - 28),
                    withAttributes: attributes
                )
            }

            func startPage(isFirst: Bool) {
                context.beginPage()
                y = margin
                if isFirst {
                    let title = "报销明细表" as NSString
                    title.draw(
                        at: CGPoint(x: margin, y: y),
                        withAttributes: [.font: titleFont, .foregroundColor: UIColor.black]
                    )
                    y += 34

                    let total = sorted.reduce(0) { $0 + $1.amount }
                    let info = "导出日期：\(Date().expenseDateText)    记录：\(sorted.count) 条    合计：\(total.currencyText)" as NSString
                    info.draw(
                        at: CGPoint(x: margin, y: y),
                        withAttributes: [.font: bodyFont, .foregroundColor: UIColor.darkGray]
                    )
                    y += 26
                }
            }

            func drawTableHeader() {
                var x = margin
                let headerRect = CGRect(x: margin, y: y, width: contentWidth, height: 28)
                UIColor.systemGray5.setFill()
                UIBezierPath(rect: headerRect).fill()
                UIColor.systemGray3.setStroke()
                UIBezierPath(rect: headerRect).stroke()

                for column in columns {
                    let rect = CGRect(x: x + 4, y: y + 7, width: column.width - 8, height: 16)
                    (column.title as NSString).draw(
                        in: rect,
                        withAttributes: [.font: headerFont, .foregroundColor: UIColor.black]
                    )
                    x += column.width
                }
                y += 28
            }

            startPage(isFirst: true)
            drawTableHeader()

            for (index, expense) in sorted.enumerated() {
                let rowHeight: CGFloat = 36
                if y + rowHeight > pageRect.height - 48 {
                    drawFooter()
                    pageNumber += 1
                    startPage(isFirst: false)
                    drawTableHeader()
                }

                let rowRect = CGRect(x: margin, y: y, width: contentWidth, height: rowHeight)
                if index % 2 == 1 {
                    UIColor.systemGray6.setFill()
                    UIBezierPath(rect: rowRect).fill()
                }
                UIColor.systemGray4.setStroke()
                UIBezierPath(rect: rowRect).stroke()

                let values = [
                    "\(index + 1)",
                    expense.date.expenseDateText,
                    expense.category,
                    expense.title,
                    String(format: "%.2f", expense.amount),
                    expense.note
                ]

                var x = margin
                for (columnIndex, column) in columns.enumerated() {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.lineBreakMode = .byTruncatingTail
                    paragraph.maximumLineHeight = 14
                    if columnIndex == 4 {
                        paragraph.alignment = .right
                    }
                    let rect = CGRect(x: x + 4, y: y + 4, width: column.width - 8, height: rowHeight - 8)
                    (values[columnIndex] as NSString).draw(
                        in: rect,
                        withAttributes: [
                            .font: bodyFont,
                            .foregroundColor: UIColor.black,
                            .paragraphStyle: paragraph
                        ]
                    )
                    x += column.width
                }
                y += rowHeight
            }

            let total = sorted.reduce(0) { $0 + $1.amount }
            if y + 34 > pageRect.height - 48 {
                drawFooter()
                pageNumber += 1
                startPage(isFirst: false)
            }
            y += 10
            let totalText = "合计金额：\(total.currencyText)" as NSString
            totalText.draw(
                at: CGPoint(x: margin, y: y),
                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 14), .foregroundColor: UIColor.black]
            )
            drawFooter()

            // Attachment image pages.
            for (index, expense) in sorted.enumerated() {
                for attachment in expense.attachments {
                    if attachment.kind == .pdf {
                        pdfAttachments.append((expense, attachment))
                        continue
                    }
                    guard let image = store.image(for: attachment) else { continue }
                    pageNumber += 1
                    context.beginPage()
                    let caption = "附件 \(index + 1)：\(expense.title)  \(expense.amount.currencyText)  \(expense.date.expenseDateText)" as NSString
                    caption.draw(
                        at: CGPoint(x: margin, y: margin),
                        withAttributes: [.font: headerFont, .foregroundColor: UIColor.black]
                    )

                    let availableRect = CGRect(
                        x: margin,
                        y: margin + 30,
                        width: contentWidth,
                        height: pageRect.height - margin * 2 - 58
                    )
                    let imageSize = image.size
                    guard imageSize.width > 0, imageSize.height > 0 else { continue }
                    let scale = min(availableRect.width / imageSize.width, availableRect.height / imageSize.height)
                    let drawSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
                    let drawRect = CGRect(
                        x: availableRect.midX - drawSize.width / 2,
                        y: availableRect.minY,
                        width: drawSize.width,
                        height: drawSize.height
                    )
                    image.draw(in: drawRect)
                    drawFooter()
                }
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
        let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
        if escaped.contains(",") || escaped.contains("\n") || escaped.contains("\"") {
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
