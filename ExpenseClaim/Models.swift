import Combine
import Foundation
import ImageIO
import UIKit
import Vision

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

/// Three-step claim flow: not yet submitted, submitted and waiting for
/// the money, and paid out. The middle step stops a submitted batch
/// from being exported and claimed a second time.
enum ExpenseStatus: String, Codable, CaseIterable, Identifiable {
    case pending
    case submitted
    case reimbursed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pending: return "未报销"
        case .submitted: return "已提交"
        case .reimbursed: return "已报销"
        }
    }

    var next: ExpenseStatus {
        switch self {
        case .pending: return .submitted
        case .submitted: return .reimbursed
        case .reimbursed: return .pending
        }
    }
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
    /// Optional so records and backups from older versions still decode;
    /// when absent the status falls back to the old isReimbursed flag.
    var statusRaw: String? = nil
    var createdAt: Date = Date()
    /// Optional so records and backups from older versions still decode.
    /// Lets a restore tell which copy of the same record is newer
    /// instead of silently keeping whichever is already on the phone.
    var updatedAt: Date? = nil

    var lastModifiedAt: Date { updatedAt ?? createdAt }

    var status: ExpenseStatus {
        get {
            if let statusRaw, let value = ExpenseStatus(rawValue: statusRaw) {
                return value
            }
            return isReimbursed ? .reimbursed : .pending
        }
        set {
            statusRaw = newValue.rawValue
            // Keep the old flag in sync so downgrading to an older
            // version still shows paid-out records correctly.
            isReimbursed = newValue == .reimbursed
        }
    }

    static let categories = ["餐饮", "交通", "住宿", "办公", "通讯", "医疗", "其他"]

    static func categorySymbol(_ category: String) -> String {
        switch category {
        case "餐饮": return "fork.knife"
        case "交通": return "car.fill"
        case "住宿": return "bed.double.fill"
        case "办公": return "briefcase.fill"
        case "通讯": return "phone.fill"
        case "医疗": return "cross.case.fill"
        default: return "tag.fill"
        }
    }
}

final class ExpenseStore: ObservableObject {
    @Published var expenses: [Expense] = []
    /// Set when the main data file could not be read: either it was
    /// recovered from the rolling backup, or saving is blocked until
    /// the user restores from a backup. Shown on the home screen so
    /// this never fails silently.
    @Published var loadWarning: String?

    let fileManager = FileManager.default
    private let thumbnailCache = NSCache<NSString, UIImage>()
    private var loadFailed = false

    private var documentsURL: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var dataURL: URL {
        documentsURL.appendingPathComponent("expenses.json")
    }

    /// Rolling copy of the previous good data file, written on every
    /// save and used to recover if the main file is ever corrupted.
    private var rollingBackupURL: URL {
        documentsURL.appendingPathComponent("expenses-backup.json")
    }

    var attachmentsURL: URL {
        documentsURL.appendingPathComponent("Attachments", isDirectory: true)
    }

    init() {
        thumbnailCache.countLimit = 120
        try? fileManager.createDirectory(at: attachmentsURL, withIntermediateDirectories: true)
        load()
        if !loadFailed {
            cleanupOrphanAttachments()
        }
    }

    var totalAmount: Double { expenses.reduce(0) { $0 + $1.amount } }
    var unreimbursedAmount: Double { expenses.filter { $0.status == .pending }.reduce(0) { $0 + $1.amount } }
    var submittedAmount: Double { expenses.filter { $0.status == .submitted }.reduce(0) { $0 + $1.amount } }
    var reimbursedAmount: Double { expenses.filter { $0.status == .reimbursed }.reduce(0) { $0 + $1.amount } }

    /// Returns false when the record could not be written to disk, so
    /// the editor can stay open instead of pretending the save worked.
    @discardableResult
    func add(_ expense: Expense) -> Bool {
        var expense = expense
        expense.updatedAt = Date()
        expenses.append(expense)
        guard save() else {
            expenses.removeAll { $0.id == expense.id }
            return false
        }
        return true
    }

    @discardableResult
    func update(_ expense: Expense) -> Bool {
        guard let index = expenses.firstIndex(where: { $0.id == expense.id }) else { return false }
        let oldExpense = expenses[index]
        var expense = expense
        expense.updatedAt = Date()
        expenses[index] = expense
        guard save() else {
            // Roll back in memory too, and keep the removed vouchers:
            // deleting their files before the save succeeded would lose
            // them even though the old record is still the saved one.
            expenses[index] = oldExpense
            return false
        }
        let keptIDs = Set(expense.attachments.map(\.id))
        for attachment in oldExpense.attachments where !keptIDs.contains(attachment.id) {
            deleteAttachmentFile(attachment)
        }
        return true
    }

    func delete(_ expense: Expense) {
        let previous = expenses
        expenses.removeAll { $0.id == expense.id }
        // Delete voucher files only after the removal is on disk;
        // otherwise a failed save brings the record back on the next
        // launch with its vouchers already gone.
        guard save() else {
            expenses = previous
            return
        }
        expense.attachments.forEach(deleteAttachmentFile)
    }

    /// Removes the record but keeps attachment files, for undo-delete.
    /// Returns false (and keeps the record) when the removal could
    /// not be written, so the caller never schedules the voucher
    /// files for deletion while the record is still saved on disk.
    @discardableResult
    func removeRecord(_ expense: Expense) -> Bool {
        let previous = expenses
        expenses.removeAll { $0.id == expense.id }
        guard save() else {
            expenses = previous
            return false
        }
        return true
    }

    func deleteAttachmentFiles(for expense: Expense) {
        expense.attachments.forEach(deleteAttachmentFile)
    }

    /// Returns false when the restored record could not be written,
    /// so undo-delete can keep offering the undo instead of dropping
    /// the record while its voucher files are still on disk.
    @discardableResult
    func restore(_ expense: Expense) -> Bool {
        guard !expenses.contains(where: { $0.id == expense.id }) else { return true }
        expenses.append(expense)
        guard save() else {
            expenses.removeAll { $0.id == expense.id }
            return false
        }
        return true
    }

    /// Batch-set the status of records (e.g. mark a printed batch as
    /// submitted, or mark it reimbursed once the money arrives).
    func setStatus(_ status: ExpenseStatus, ids: Set<UUID>) {
        let previous = expenses
        var changed = false
        for index in expenses.indices where ids.contains(expenses[index].id)
            && Self.isForwardTransition(from: expenses[index].status, to: status) {
            expenses[index].status = status
            expenses[index].updatedAt = Date()
            changed = true
        }
        // Roll back on a failed write: showing 已提交/已报销 for a
        // change that never reached disk invites claiming the same
        // batch again after the next launch reverts it.
        if changed, !save() {
            expenses = previous
        }
    }

    /// Batch marking only moves records forward (未报销 -> 已提交 -> 已报销),
    /// so marking a filtered batch as submitted can never knock an already
    /// reimbursed record back into the pool to be claimed twice.
    static func isForwardTransition(from current: ExpenseStatus, to target: ExpenseStatus) -> Bool {
        switch (current, target) {
        case (.pending, .submitted), (.pending, .reimbursed), (.submitted, .reimbursed):
            return true
        default:
            return false
        }
    }

    /// True when the attachment entry exists but its file is gone or empty
    /// (e.g. after restoring an incomplete backup), so exports do not
    /// silently drop the voucher page.
    func attachmentFileIsPresent(_ attachment: ExpenseAttachment) -> Bool {
        let url = attachmentURL(for: attachment)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return false
        }
        let fileType: FileAttributeType? = attributes[.type] as? FileAttributeType
        if fileType == .typeDirectory {
            return false
        }
        guard let size = attributes[.size] as? NSNumber else {
            return false
        }
        return size.intValue > 0
    }

    func hasMissingVoucher(_ expense: Expense) -> Bool {
        expense.attachments.isEmpty || expense.attachments.contains { !attachmentFileIsPresent($0) }
    }

    func setStatus(_ status: ExpenseStatus, for expense: Expense) {
        guard let index = expenses.firstIndex(where: { $0.id == expense.id }) else { return }
        let previous = expenses[index]
        expenses[index].status = status
        expenses[index].updatedAt = Date()
        if !save() {
            expenses[index] = previous
        }
    }

    /// Swipe action: 未报销 -> 已提交 -> 已报销 -> 未报销.
    func advanceStatus(_ expense: Expense) {
        setStatus(expense.status.next, for: expense)
    }

    func attachmentURL(for attachment: ExpenseAttachment) -> URL {
        // Plain file name only: a crafted backup must not be able to
        // point an attachment at ../expenses.json and have it read
        // into a backup or deleted as a voucher file.
        attachmentsURL.appendingPathComponent((attachment.fileName as NSString).lastPathComponent)
    }

    func image(for attachment: ExpenseAttachment) -> UIImage? {
        guard attachment.kind == .image else { return nil }
        return UIImage(contentsOfFile: attachmentURL(for: attachment).path)
    }

    /// Downsampled thumbnail so long lists and PDF export stay fast and light.
    func thumbnail(for attachment: ExpenseAttachment, maxPixelSize: CGFloat = 360) -> UIImage? {
        guard attachment.kind == .image else { return nil }
        let key = "\(attachment.fileName)-\(Int(maxPixelSize))" as NSString
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        let url = attachmentURL(for: attachment)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return image(for: attachment)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return image(for: attachment)
        }
        let thumbnail = UIImage(cgImage: cgImage)
        thumbnailCache.setObject(thumbnail, forKey: key)
        return thumbnail
    }

    func saveAttachment(data: Data, originalName: String, kind: AttachmentKind) throws -> ExpenseAttachment {
        try fileManager.createDirectory(at: attachmentsURL, withIntermediateDirectories: true)

        let storedData: Data
        let ext: String
        switch kind {
        case .image:
            // Normalize screenshots/photos: fix orientation, cap size, store as JPEG.
            // This keeps HEIC/PNG screenshots consistent and the app data small.
            if let normalized = Self.normalizedImageData(from: data) {
                storedData = normalized
                ext = "jpg"
            } else {
                storedData = data
                let pathExtension = (originalName as NSString).pathExtension
                ext = pathExtension.isEmpty ? "jpg" : pathExtension
            }
        case .pdf:
            storedData = data
            ext = "pdf"
        }

        let fileName = "\(UUID().uuidString).\(ext)"
        let url = attachmentsURL.appendingPathComponent(fileName)
        try storedData.write(to: url, options: .atomic)
        return ExpenseAttachment(fileName: fileName, originalName: originalName, kind: kind)
    }

    private static func normalizedImageData(from data: Data, maxDimension: CGFloat = 2400) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let longestSide = max(image.size.width, image.size.height)
        guard longestSide > 0 else { return nil }
        let scale = min(1, maxDimension / longestSide)
        let targetSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let normalized = renderer.image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return normalized.jpegData(compressionQuality: 0.86)
    }

    private func deleteAttachmentFile(_ attachment: ExpenseAttachment) {
        try? fileManager.removeItem(at: attachmentURL(for: attachment))
        thumbnailCache.removeAllObjects()
    }

    private func decodeExpenses(from data: Data) -> [Expense]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([Expense].self, from: data)
    }

    private func load() {
        let mainExists = fileManager.fileExists(atPath: dataURL.path)
        if mainExists, let data = try? Data(contentsOf: dataURL),
           let decoded = decodeExpenses(from: data) {
            expenses = decoded
            return
        }
        // The main file is missing or unreadable. A fresh install has
        // neither file, which is fine; but if a rolling backup exists,
        // recover from it instead of showing an empty list. Previously
        // the rolling backup was written on every save yet never read,
        // so one corrupt main file meant an empty app whose new records
        // silently failed to save.
        guard let backupData = try? Data(contentsOf: rollingBackupURL),
              let recovered = decodeExpenses(from: backupData) else {
            if mainExists {
                // Keep a copy of the corrupt file and block saving, so
                // nothing overwrites what might still be recoverable.
                loadFailed = true
                if let data = try? Data(contentsOf: dataURL) {
                    let corruptURL = documentsURL.appendingPathComponent("expenses-corrupt-\(Date().expenseFileDateText).json")
                    try? data.write(to: corruptURL, options: .atomic)
                }
                loadWarning = "数据文件损坏，自动恢复失败。现在新增的记录无法保存，请先在左上角菜单「从备份恢复」。"
            }
            return
        }
        expenses = recovered
        // Rewrite the main file from the recovered records directly,
        // without going through save(), which would first copy the
        // corrupt main file over the good rolling backup.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(recovered) {
            try? data.write(to: dataURL, options: .atomic)
        }
        loadWarning = "数据文件异常，已自动从上一份备份恢复记录，可能少最近一次修改。建议点这里立即备份一次。"
    }

    @discardableResult
    func save() -> Bool {
        guard !loadFailed else {
            if loadWarning == nil {
                loadWarning = "数据文件损坏，现在新增的记录无法保存，请先在左上角菜单「从备份恢复」。"
            }
            return false
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(expenses) else {
            loadWarning = "记录保存失败，请先备份一次，避免数据丢失。"
            return false
        }
        // Rolling backup of the previous good file. Only copy it over
        // when it still decodes, so a corrupt main file can never
        // poison the backup that recovery depends on.
        if let previous = try? Data(contentsOf: dataURL),
           decodeExpenses(from: previous) != nil {
            try? previous.write(to: rollingBackupURL, options: .atomic)
        }
        do {
            try data.write(to: dataURL, options: .atomic)
        } catch {
            loadWarning = "记录保存失败：\(error.localizedDescription)。请先备份一次，避免数据丢失。"
            return false
        }
        if loadWarning?.hasPrefix("记录保存失败") == true {
            loadWarning = nil
        }
        return true
    }

    private func cleanupOrphanAttachments() {
        let referenced = Set(expenses.flatMap { $0.attachments.map(\.fileName) })
        guard let files = try? fileManager.contentsOfDirectory(atPath: attachmentsURL.path) else { return }
        for file in files where !referenced.contains(file) {
            try? fileManager.removeItem(at: attachmentsURL.appendingPathComponent(file))
        }
    }
}

// MARK: - OCR amount recognition

struct AmountCandidate: Identifiable, Equatable {
    let amount: Double
    let score: Int
    var id: Double { amount }
    var isHighConfidence: Bool { score >= 50 }
}

enum AmountRecognizer {
    /// Recognizes likely payment amounts from a screenshot/invoice image.
    static func recognizeAmounts(in imageData: Data) async -> [AmountCandidate] {
        guard let image = UIImage(data: imageData), let cgImage = image.cgImage else {
            return []
        }
        return await withCheckedContinuation { continuation in
            let resumeBox = ResumeBox(continuation: continuation)
            let request = VNRecognizeTextRequest { request, _ in
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                resumeBox.resume(returning: parseAmounts(from: lines))
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: cgOrientation(from: image.imageOrientation), options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try handler.perform([request])
                } catch {
                    resumeBox.resume(returning: [])
                }
            }
        }
    }

    private final class ResumeBox {
        private var continuation: CheckedContinuation<[AmountCandidate], Never>?
        private let lock = NSLock()

        init(continuation: CheckedContinuation<[AmountCandidate], Never>) {
            self.continuation = continuation
        }

        func resume(returning value: [AmountCandidate]) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(returning: value)
        }
    }

    static func parseAmounts(from lines: [String]) -> [AmountCandidate] {
        var scored: [(amount: Double, score: Int)] = []
        // Tiered keywords: the amount actually payable must outrank any
        // other ¥ figure on the page (tax, balance, list price), because
        // ties are broken by size and those are often larger.
        let strongKeywords = ["价税合计", "小写", "实付", "实付款", "应付", "合计", "总计"]
        let mediumKeywords = ["付款", "支付", "金额", "消费", "CNY", "RMB"]
        // Never a payable amount, even when shown with a ¥ sign.
        let hardExcluded = ["余额", "可用额度", "订单号", "交易号", "流水号", "卡号", "手机号", "发票号码", "发票代码", "纳税人识别号", "校验码"]

        for line in lines {
            let normalized = line
                .replacingOccurrences(of: "，", with: ",")
                .replacingOccurrences(of: "．", with: ".")
            if hardExcluded.contains(where: { normalized.contains($0) }) { continue }
            let keywordScore: Int
            if strongKeywords.contains(where: { normalized.contains($0) }) {
                keywordScore = 100
            } else if mediumKeywords.contains(where: { normalized.contains($0) }) {
                keywordScore = 60
            } else {
                keywordScore = 0
            }
            let isExcludedContext = ["电话", "时间", "日期", "税率"].contains { normalized.contains($0) }
                && !normalized.contains("¥") && !normalized.contains("￥")
            if isExcludedContext { continue }

            // Numbers like 1,234.56 / 88.00 / 88
            let pattern = #"(?<![0-9])([0-9]{1,3}(?:,[0-9]{3})+(?:\.[0-9]{1,2})?|[0-9]+(?:\.[0-9]{1,2})?)(?![0-9])"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(normalized.startIndex..., in: normalized)
            for match in regex.matches(in: normalized, range: range) {
                guard let matchRange = Range(match.range(at: 1), in: normalized) else { continue }
                let text = String(normalized[matchRange]).replacingOccurrences(of: ",", with: "")
                // Construction invoices can pass ¥1,000,000; the old cap
                // silently ignored those totals.
                guard let amount = Double(text), amount > 0, amount < 100_000_000 else { continue }
                // Skip likely years / dates / times / phone fragments.
                if amount >= 2000, amount <= 2100, !text.contains(".") { continue }
                var score = keywordScore
                if text.contains(".") { score += 20 }
                if normalized.contains("¥") || normalized.contains("￥") { score += 30 }
                scored.append((amount, score))
            }
        }

        var seen = Set<Double>()
        return scored
            .filter { $0.score >= 20 }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.amount > rhs.amount
            }
            .filter { seen.insert($0.amount).inserted }
            .prefix(5)
            .map { AmountCandidate(amount: $0.amount, score: $0.score) }
    }

    private static func cgOrientation(from orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}

// MARK: - Formatting

extension Date {
    var expenseDateText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter.string(from: self)
    }

    var expenseTimeText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: self)
    }

    var expenseDateTimeText: String {
        "\(expenseDateText) \(expenseTimeText)"
    }

    var expenseMonthText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        return formatter.string(from: self)
    }

    var expenseMonthKey: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: self)
    }

    var expenseFileDateText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: self)
    }
}

extension Double {
    var currencyText: String {
        formatted(.currency(code: "CNY"))
    }

    var amountText: String {
        String(format: "%.2f", self)
    }

    /// Formal Chinese uppercase amount （大写金额）, as used on printed
    /// reimbursement forms, e.g. 1234.56 -> 壹仟贰佰叁拾肆元伍角陆分.
    var chineseUppercaseAmountText: String {
        // Clamp so an absurd stored amount can never crash the
        // conversion; real totals stay far below this.
        let cents = Int64((min(abs(self), 99_999_999_999_999) * 100).rounded())
        let integer = cents / 100
        let fraction = cents % 100
        let jiao = fraction / 10
        let fen = fraction % 10
        let digits = ["零", "壹", "贰", "叁", "肆", "伍", "陆", "柒", "捌", "玖"]
        let smallUnits = ["", "拾", "佰", "仟"]
        let groupUnits = ["", "万", "亿", "兆"]

        func groupText(_ value: Int64) -> String {
            var text = ""
            var pendingZero = false
            var position = 3
            while position >= 0 {
                var divisor: Int64 = 1
                for _ in 0..<position { divisor *= 10 }
                let digit = (value / divisor) % 10
                if digit == 0 {
                    if !text.isEmpty, value % divisor != 0 {
                        pendingZero = true
                    }
                } else {
                    if pendingZero {
                        text += "零"
                        pendingZero = false
                    }
                    text += digits[Int(digit)] + smallUnits[position]
                }
                position -= 1
            }
            return text
        }

        var result: String
        if integer == 0 {
            result = "零元"
        } else {
            var groups: [Int64] = []
            var remaining = integer
            while remaining > 0 {
                groups.append(remaining % 10000)
                remaining /= 10000
            }
            result = ""
            var pendingZero = false
            var groupIndex = groups.count - 1
            while groupIndex >= 0 {
                let value = groups[groupIndex]
                if value == 0 {
                    let hasLowerNonZero = groups[..<groupIndex].contains { $0 != 0 }
                    if !result.isEmpty, hasLowerNonZero {
                        pendingZero = true
                    }
                } else {
                    if pendingZero, !result.hasSuffix("零") {
                        result += "零"
                    }
                    pendingZero = false
                    // A lower group starting with zeros needs a 零 after
                    // the higher group, e.g. 10001 -> 壹万零壹.
                    if !result.isEmpty, value < 1000, !result.hasSuffix("零") {
                        result += "零"
                    }
                    let unit = groupIndex < groupUnits.count ? groupUnits[groupIndex] : ""
                    result += groupText(value) + unit
                }
                groupIndex -= 1
            }
            result += "元"
        }

        if jiao == 0, fen == 0 {
            result += "整"
        } else {
            if jiao > 0 {
                result += digits[Int(jiao)] + "角"
            } else if integer > 0 {
                result += "零"
            }
            if fen > 0 {
                result += digits[Int(fen)] + "分"
            } else {
                result += "整"
            }
        }
        if integer == 0, jiao == 0, fen > 0 {
            result = digits[Int(fen)] + "分"
        }
        return result
    }
}

// MARK: - Backup / restore

struct ExpenseBackup: Codable {
    struct AttachmentFile: Codable {
        var fileName: String
        var dataBase64: String
    }

    var version: Int = 1
    var exportedAt: Date = Date()
    var expenses: [Expense]
    var attachmentFiles: [AttachmentFile]
    /// Custom export title, so a restore on a new phone keeps it.
    /// Optional so backups made by older versions still decode.
    var exportTitle: String?
}

extension ExpenseStore {
    func makeBackupFile(exportTitle: String? = nil) throws -> URL {
        var files: [ExpenseBackup.AttachmentFile] = []
        var seen = Set<String>()
        for expense in expenses {
            for attachment in expense.attachments where !seen.contains(attachment.fileName) {
                seen.insert(attachment.fileName)
                let url = attachmentURL(for: attachment)
                // Never write a silently incomplete backup: if an
                // attachment file is missing, say so instead of
                // producing a backup that restores broken records.
                guard let data = try? Data(contentsOf: url), !data.isEmpty else {
                    throw NSError(
                        domain: "ExpenseClaim",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "附件「\(attachment.originalName)」文件缺失或已损坏，备份已取消，以免备份不完整。"]
                    )
                }
                files.append(ExpenseBackup.AttachmentFile(fileName: attachment.fileName, dataBase64: data.base64EncodedString()))
            }
        }
        let backup = ExpenseBackup(expenses: expenses, attachmentFiles: files, exportTitle: exportTitle)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(backup)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("报销记账备份_\(Date().expenseFileDateText).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Restores records from a backup file. Restoring the same backup
    /// twice never duplicates data: a record already on the phone is
    /// only replaced when the backup copy was modified later (e.g. the
    /// backup was made on another phone after editing it there), and
    /// a newer on-phone copy is never overwritten by an older backup.
    func restoreBackup(from data: Data) throws -> (added: Int, updated: Int, skipped: Int, missingAttachments: Int, exportTitle: String?) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(ExpenseBackup.self, from: data)

        try fileManager.createDirectory(at: attachmentsURL, withIntermediateDirectories: true)
        for file in backup.attachmentFiles {
            // Only accept plain file names from the backup.
            let safeName = (file.fileName as NSString).lastPathComponent
            guard safeName == file.fileName, !safeName.isEmpty,
                  let fileData = Data(base64Encoded: file.dataBase64) else { continue }
            let url = attachmentsURL.appendingPathComponent(safeName)
            // Replace a missing or empty (truncated) file with the
            // backup copy; keeping the empty shell would leave the
            // voucher broken even though the backup had it intact.
            var existingSize: NSNumber? = nil
            if let existingAttributes = try? fileManager.attributesOfItem(atPath: url.path),
               let size = existingAttributes[.size] as? NSNumber {
                existingSize = size
            }
            if existingSize == nil || existingSize?.intValue == 0 {
                try? fileData.write(to: url, options: .atomic)
                thumbnailCache.removeAllObjects()
            }
        }

        // Drop attachment entries whose file name is not a plain
        // name (path traversal in a crafted backup); the record
        // itself is kept and will show as 无凭证 instead.
        var restoredExpenses: [Expense] = []
        restoredExpenses.reserveCapacity(backup.expenses.count)
        for original in backup.expenses {
            var expense: Expense = original
            var keptAttachments: [ExpenseAttachment] = []
            for attachment in expense.attachments {
                let plainName: String = (attachment.fileName as NSString).lastPathComponent
                if !attachment.fileName.isEmpty, plainName == attachment.fileName {
                    keptAttachments.append(attachment)
                }
            }
            expense.attachments = keptAttachments
            restoredExpenses.append(expense)
        }

        var added = 0
        var updated = 0
        var skipped = 0
        var orphanedAttachments: [ExpenseAttachment] = []
        for expense in restoredExpenses {
            if let index = expenses.firstIndex(where: { $0.id == expense.id }) {
                let existing = expenses[index]
                if expense != existing, expense.lastModifiedAt > existing.lastModifiedAt {
                    let keptIDs = Set(expense.attachments.map(\.id))
                    orphanedAttachments.append(contentsOf: existing.attachments.filter { !keptIDs.contains($0.id) })
                    expenses[index] = expense
                    updated += 1
                } else {
                    skipped += 1
                }
            } else {
                expenses.append(expense)
                added += 1
            }
        }
        // A successful restore is also the way out of a corrupt-data
        // state: clear the save block first, otherwise the restored
        // records would vanish on the next launch.
        if loadFailed {
            loadFailed = false
            loadWarning = nil
        }
        // Always write, even when nothing changed: a retry after an
        // earlier failed restore must actually persist the records
        // instead of reporting success from memory alone.
        let saved = save()
        guard saved else {
            throw NSError(
                domain: "ExpenseClaim",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "恢复的记录没能保存到手机上，请检查手机存储空间后重新恢复一次。"]
            )
        }
        // Vouchers dropped by a newer backup copy are deleted only
        // after the updated records are safely on disk, and only if
        // no remaining record still references the same file.
        if saved {
            let referencedNames = Set(expenses.flatMap { $0.attachments.map(\.fileName) })
            for attachment in orphanedAttachments where !referencedNames.contains(attachment.fileName) {
                deleteAttachmentFile(attachment)
            }
        }
        // Count attachments whose files are still missing after the
        // restore (e.g. an incomplete backup), so the user is told
        // instead of discovering broken records later.
        var missingAttachments = 0
        var countedNames = Set<String>()
        for expense in restoredExpenses {
            for attachment in expense.attachments where !countedNames.contains(attachment.fileName) {
                countedNames.insert(attachment.fileName)
                // Empty files count as missing too, same as the
                // export check, so a truncated voucher is reported.
                if !attachmentFileIsPresent(attachment) {
                    missingAttachments += 1
                }
            }
        }
        return (added: added, updated: updated, skipped: skipped, missingAttachments: missingAttachments, exportTitle: backup.exportTitle)
    }
}
