import Combine
import Foundation
import UIKit

enum AttachmentKind: String, Codable {
    case image
    case pdf
}

struct ExpenseAttachment: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var fileName: String
    var originalName: String
    var kind: AttachmentKind
}

struct Expense: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var amount: Double
    var date: Date
    var category: String
    var note: String
    var attachments: [ExpenseAttachment]
    var isReimbursed: Bool
    var createdAt: Date = Date()

    static let categories = ["餐饮", "交通", "住宿", "办公", "通讯", "医疗", "其他"]
}

final class ExpenseStore: ObservableObject {
    @Published private(set) var expenses: [Expense] = []

    private let fileManager = FileManager.default

    private var documentsURL: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var dataURL: URL {
        documentsURL.appendingPathComponent("expenses.json")
    }

    var attachmentsURL: URL {
        documentsURL.appendingPathComponent("Attachments", isDirectory: true)
    }

    init() {
        try? fileManager.createDirectory(at: attachmentsURL, withIntermediateDirectories: true)
        load()
    }

    func add(_ expense: Expense) {
        expenses.append(expense)
        save()
    }

    func update(_ expense: Expense) {
        guard let index = expenses.firstIndex(where: { $0.id == expense.id }) else { return }
        let oldAttachments = expenses[index].attachments
        expenses[index] = expense
        let keptIDs = Set(expense.attachments.map(\.id))
        for attachment in oldAttachments where !keptIDs.contains(attachment.id) {
            deleteAttachmentFile(attachment)
        }
        save()
    }

    func delete(_ expense: Expense) {
        expenses.removeAll { $0.id == expense.id }
        expense.attachments.forEach(deleteAttachmentFile)
        save()
    }

    func toggleReimbursed(_ expense: Expense) {
        guard let index = expenses.firstIndex(where: { $0.id == expense.id }) else { return }
        expenses[index].isReimbursed.toggle()
        save()
    }

    func attachmentURL(for attachment: ExpenseAttachment) -> URL {
        attachmentsURL.appendingPathComponent(attachment.fileName)
    }

    func image(for attachment: ExpenseAttachment) -> UIImage? {
        guard attachment.kind == .image else { return nil }
        return UIImage(contentsOfFile: attachmentURL(for: attachment).path)
    }

    func saveAttachment(data: Data, originalName: String, kind: AttachmentKind) throws -> ExpenseAttachment {
        try fileManager.createDirectory(at: attachmentsURL, withIntermediateDirectories: true)
        let ext: String
        switch kind {
        case .image:
            ext = (originalName as NSString).pathExtension.isEmpty ? "jpg" : (originalName as NSString).pathExtension
        case .pdf:
            ext = "pdf"
        }
        let fileName = "\(UUID().uuidString).\(ext)"
        let url = attachmentsURL.appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        return ExpenseAttachment(fileName: fileName, originalName: originalName, kind: kind)
    }

    private func deleteAttachmentFile(_ attachment: ExpenseAttachment) {
        try? fileManager.removeItem(at: attachmentURL(for: attachment))
    }

    private func load() {
        guard let data = try? Data(contentsOf: dataURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([Expense].self, from: data) {
            expenses = decoded
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(expenses) else { return }
        try? data.write(to: dataURL, options: .atomic)
    }
}

extension Date {
    var expenseDateText: String {
        formatted(.dateTime.year().month().day())
    }

    var expenseFileDateText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyyMMdd_HHmm"
        return formatter.string(from: self)
    }
}

extension Double {
    var currencyText: String {
        formatted(.currency(code: "CNY"))
    }
}
