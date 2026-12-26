import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PendingAttachment: Identifiable {
    let id = UUID()
    var existing: ExpenseAttachment?
    var data: Data?
    var originalName: String
    var kind: AttachmentKind

    var image: UIImage? {
        if let data {
            return UIImage(data: data)
        }
        return nil
    }
}

struct ExpenseEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: ExpenseStore
    let expense: Expense?
    let template: Expense?
    private let initialSnapshot: String

    @State private var title: String
    @State private var amountText: String
    @State private var date: Date
    @State private var category: String
    @State private var note: String
    @State private var status: ExpenseStatus
    @State private var attachments: [PendingAttachment]
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var showingFileImporter = false
    @State private var alertMessage: String?
    @State private var recognizedAmounts: [AmountCandidate] = []
    @State private var isRecognizing = false
    @State private var previewAttachment: PendingAttachment?
    @State private var isSaving = false
    @State private var isLoadingPhotos = false
    @State private var duplicateMessage: String?
    @State private var showingDiscardConfirm = false

    init(store: ExpenseStore, expense: Expense?, template: Expense? = nil) {
        self.store = store
        self.expense = expense
        self.template = template
        // A copy starts from the template's matter/amount/category/note but
        // with today's date, unreimbursed, and no attachments, so the old
        // invoice screenshot is never submitted twice by accident.
        let source = expense ?? template
        let initialTitle = source?.title ?? ""
        let initialAmount = source.map { $0.amount.amountText } ?? ""
        let initialDate = expense?.date ?? Date()
        let initialCategory = source?.category ?? "餐饮"
        let initialNote = source?.note ?? ""
        let initialStatus = expense?.status ?? .pending
        let initialAttachments = (expense?.attachments ?? []).map {
            PendingAttachment(existing: $0, data: nil, originalName: $0.originalName, kind: $0.kind)
        }
        _title = State(initialValue: initialTitle)
        _amountText = State(initialValue: initialAmount)
        _date = State(initialValue: initialDate)
        _category = State(initialValue: initialCategory)
        _note = State(initialValue: initialNote)
        _status = State(initialValue: initialStatus)
        _attachments = State(initialValue: initialAttachments)
        initialSnapshot = Self.snapshot(
            title: initialTitle, amountText: initialAmount, date: initialDate,
            category: initialCategory, note: initialNote,
            status: initialStatus,
            attachmentIDs: initialAttachments.map { $0.id.uuidString }
        )
    }

    private static func snapshot(
        title: String, amountText: String, date: Date, category: String,
        note: String, status: ExpenseStatus, attachmentIDs: [String]
    ) -> String {
        [title, amountText, String(date.timeIntervalSince1970), category, note,
         status.rawValue, attachmentIDs.joined(separator: ",")]
            .joined(separator: "|")
    }

    private var hasUnsavedChanges: Bool {
        Self.snapshot(
            title: title, amountText: amountText, date: date, category: category,
            note: note, status: status,
            attachmentIDs: attachments.map { $0.id.uuidString }
        ) != initialSnapshot
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("金额")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("¥")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.teal)
                            TextField("0.00", text: $amountText)
                                .keyboardType(.decimalPad)
                                .font(.system(size: 34, weight: .bold, design: .rounded))
                        }
                        if isRecognizing {
                            HStack(spacing: 7) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("正在识别截图金额…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else if !recognizedAmounts.isEmpty {
                            VStack(alignment: .leading, spacing: 7) {
                                Text("识别到可能的金额，点选填入")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(recognizedAmounts) { candidate in
                                            Button(candidate.amount.currencyText) {
                                                amountText = candidate.amount.amountText
                                                Haptics.success()
                                            }
                                            .font(.subheadline.weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 7)
                                            .background(Color.teal.opacity(0.12), in: Capsule())
                                            .foregroundStyle(.teal)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("事项") {
                    TextField("事项，例如：打车、午餐、酒店", text: $title)
                    categoryChips
                    DatePicker("日期和时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    Picker("状态", selection: $status) {
                        ForEach(ExpenseStatus.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("付款截图 / 发票附件") {
                    if attachments.isEmpty {
                        Text("还没有附件，导入截图或 PDF 发票后会自动尝试识别金额")
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 12)], spacing: 12) {
                            ForEach(attachments) { attachment in
                                attachmentCell(attachment)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if isLoadingPhotos || !selectedPhotos.isEmpty {
                        HStack(spacing: 7) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在导入截图，导入完才能保存…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    PhotosPicker(selection: $selectedPhotos, maxSelectionCount: 10, matching: .images) {
                        Label("从相册导入截图", systemImage: "photo.on.rectangle.angled")
                    }
                    Button {
                        showingFileImporter = true
                    } label: {
                        Label("从文件导入发票", systemImage: "folder")
                    }
                }

                Section("备注") {
                    TextEditor(text: $note)
                        .frame(minHeight: 92)
                        .overlay(alignment: .topLeading) {
                            if note.isEmpty {
                                Text("例如：客户拜访打车、项目餐费、发票号…")
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppBackground())
            .navigationTitle(expense != nil ? "编辑报销" : (template != nil ? "复制报销" : "添加报销"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if hasUnsavedChanges {
                            showingDiscardConfirm = true
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .bold()
                        .disabled(isSaving || isLoadingPhotos || !selectedPhotos.isEmpty)
                }
            }
            .onChange(of: selectedPhotos) { _, newItems in
                Task { await loadPhotos(newItems) }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.image, .pdf],
                allowsMultipleSelection: true
            ) { result in
                loadFiles(result)
            }
            .sheet(item: $previewAttachment) { attachment in
                AttachmentPreviewView(attachment: attachment, store: store)
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .confirmationDialog("有未保存的修改，放弃吗？", isPresented: $showingDiscardConfirm, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
            .interactiveDismissDisabled(hasUnsavedChanges)
            .alert("可能重复记录", isPresented: Binding(
                get: { duplicateMessage != nil },
                set: { if !$0 { duplicateMessage = nil } }
            )) {
                Button("返回检查", role: .cancel) {}
                Button("仍然保存") { save(allowDuplicate: true) }
            } message: {
                Text(duplicateMessage ?? "")
            }
        }
        .tint(.teal)
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Expense.categories, id: \.self) { item in
                    let selected = category == item
                    Button {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                            category = item
                        }
                        Haptics.light()
                    } label: {
                        Label(item, systemImage: Expense.categorySymbol(item))
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(
                                selected ? Color.teal : Color(.tertiarySystemFill),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
    }

    private func attachmentCell(_ attachment: PendingAttachment) -> some View {
        ZStack(alignment: .topTrailing) {
            Button {
                previewAttachment = attachment
            } label: {
                VStack(spacing: 6) {
                    attachmentThumbnail(attachment)
                    Text(attachment.kind == .pdf ? "PDF 发票" : "图片")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)

            Button(role: .destructive) {
                attachments.removeAll { $0.id == attachment.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white, .red)
                    .shadow(radius: 3)
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel("删除附件")
        }
    }

    @ViewBuilder
    private func attachmentThumbnail(_ attachment: PendingAttachment) -> some View {
        if let image = attachment.image ?? attachment.existing.flatMap({ store.thumbnail(for: $0, maxPixelSize: 360) }) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.red.opacity(0.10))
                Image(systemName: "doc.richtext")
                    .font(.title2)
                    .foregroundStyle(.red)
            }
            .frame(width: 92, height: 92)
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        await MainActor.run { isLoadingPhotos = true }
        var imageDatas: [Data] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                imageDatas.append(data)
                await MainActor.run {
                    attachments.append(PendingAttachment(
                        existing: nil,
                        data: data,
                        originalName: "付款截图.jpg",
                        kind: .image
                    ))
                }
            }
        }
        await MainActor.run {
            selectedPhotos = []
            isLoadingPhotos = false
        }
        if !imageDatas.isEmpty {
            await recognizeAmounts(from: imageDatas)
        }
    }

    private func loadFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            var imageDatas: [Data] = []
            var pdfDatas: [Data] = []
            for url in urls {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                guard let data = try? Data(contentsOf: url) else { continue }
                let kind: AttachmentKind = url.pathExtension.lowercased() == "pdf" ? .pdf : .image
                if kind == .image {
                    imageDatas.append(data)
                } else {
                    pdfDatas.append(data)
                }
                attachments.append(PendingAttachment(
                    existing: nil,
                    data: data,
                    originalName: url.lastPathComponent,
                    kind: kind
                ))
            }
            if !imageDatas.isEmpty || !pdfDatas.isEmpty {
                Task { await recognizeAmounts(from: imageDatas, pdfDatas: pdfDatas) }
            }
        case .failure(let error):
            alertMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    private func recognizeAmounts(from datas: [Data], pdfDatas: [Data] = []) async {
        await MainActor.run { isRecognizing = true }
        var merged: [AmountCandidate] = []
        // Electronic invoices are usually PDFs with a text layer, so
        // their 价税合计 can be read directly without OCR.
        for pdfData in pdfDatas {
            guard let document = PDFDocument(data: pdfData) else { continue }
            var lines: [String] = []
            for pageIndex in 0..<document.pageCount {
                if let text = document.page(at: pageIndex)?.string {
                    lines.append(contentsOf: text.components(separatedBy: .newlines))
                }
            }
            var candidates = AmountRecognizer.parseAmounts(from: lines)
            if candidates.isEmpty {
                // Scanned / photo PDFs have no text layer, so render the
                // first pages and OCR them like a screenshot instead of
                // giving up on the amount.
                for pageIndex in 0..<min(document.pageCount, 3) {
                    guard let page = document.page(at: pageIndex) else { continue }
                    let bounds = page.bounds(for: .cropBox)
                    guard bounds.width > 0, bounds.height > 0 else { continue }
                    let scale = 1600 / bounds.width
                    let size = CGSize(width: 1600, height: bounds.height * scale)
                    let image = page.thumbnail(of: size, for: .cropBox)
                    guard let imageData = image.pngData() else { continue }
                    candidates = await AmountRecognizer.recognizeAmounts(in: imageData)
                    if !candidates.isEmpty { break }
                }
            }
            for candidate in candidates
            where !merged.contains(where: { $0.amount == candidate.amount }) {
                merged.append(candidate)
            }
        }
        for data in datas {
            let candidates = await AmountRecognizer.recognizeAmounts(in: data)
            for candidate in candidates where !merged.contains(where: { $0.amount == candidate.amount }) {
                merged.append(candidate)
            }
            if merged.contains(where: { $0.isHighConfidence }) {
                break
            }
        }
        merged.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.amount > $1.amount
        }
        await MainActor.run {
            isRecognizing = false
            recognizedAmounts = Array(merged.prefix(5))
            if amountText.trimmingCharacters(in: .whitespaces).isEmpty,
               let first = merged.first, first.isHighConfidence {
                amountText = first.amount.amountText
            }
        }
    }

    private func save(allowDuplicate: Bool = false) {
        // Saving mid-import would drop the screenshot the user just
        // picked, leaving a record with no voucher.
        guard !isLoadingPhotos, selectedPhotos.isEmpty else {
            alertMessage = "截图还在导入中，等导入完再保存，避免漏掉凭证。"
            Haptics.warning()
            return
        }
        var normalizedAmount = amountText
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedAmount.contains(","), normalizedAmount.contains(".") {
            // 1,234.56 -> remove thousand separators.
            normalizedAmount = normalizedAmount.replacingOccurrences(of: ",", with: "")
        } else {
            // 88,50 -> decimal comma.
            normalizedAmount = normalizedAmount.replacingOccurrences(of: ",", with: ".")
        }
        guard let amount = Double(normalizedAmount), amount > 0 else {
            alertMessage = "请填写正确的金额。"
            Haptics.warning()
            return
        }
        guard amount <= 99_999_999.99 else {
            alertMessage = "金额太大了，请检查是不是多打了几个零（单条上限 ¥99,999,999.99）。"
            Haptics.warning()
            return
        }
        // Amounts are stored to the cent, so 0.001 would round to a
        // ¥0.00 record that still counts as a claim line.
        let roundedAmount: Double = (amount * 100).rounded() / 100
        guard roundedAmount > 0 else {
            alertMessage = "金额太小了，四舍五入后是 ¥0.00，请检查填写。"
            Haptics.warning()
            return
        }

        // Guard against claiming the same expense twice: warn when an
        // existing record has the same amount, category and day.
        if !allowDuplicate {
            let cents = (amount * 100).rounded()
            let duplicate = store.expenses.first { existing in
                existing.id != expense?.id
                    && (existing.amount * 100).rounded() == cents
                    && existing.category == category
                    && Calendar.current.isDate(existing.date, inSameDayAs: date)
            }
            if let duplicate {
                duplicateMessage = "已有一条相同金额的\(category)记录：「\(duplicate.title)」\(duplicate.amount.currencyText)，\(duplicate.date.expenseDateTimeText)。确定不是重复记账吗？"
                Haptics.warning()
                return
            }
        }

        isSaving = true
        defer { isSaving = false }
        var newlySavedAttachments: [ExpenseAttachment] = []
        do {
            var savedAttachments: [ExpenseAttachment] = []
            for attachment in attachments {
                if let existing = attachment.existing {
                    savedAttachments.append(existing)
                } else if let data = attachment.data {
                    let saved = try store.saveAttachment(
                        data: data,
                        originalName: attachment.originalName,
                        kind: attachment.kind
                    )
                    savedAttachments.append(saved)
                    newlySavedAttachments.append(saved)
                }
            }

            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            var savedExpense = Expense(
                id: expense?.id ?? UUID(),
                title: trimmedTitle.isEmpty ? category : trimmedTitle,
                amount: roundedAmount,
                date: date,
                category: category,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                attachments: savedAttachments,
                isReimbursed: status == .reimbursed,
                createdAt: expense?.createdAt ?? Date()
            )
            savedExpense.status = status

            let saved = expense == nil ? store.add(savedExpense) : store.update(savedExpense)
            guard saved else {
                // The write failed (or saving is blocked): stay in the
                // editor with everything intact instead of closing as
                // if it worked, and drop the files just written so a
                // retry does not leave orphans behind.
                for attachment in newlySavedAttachments {
                    store.deleteAttachmentFiles(for: Expense(
                        title: "", amount: 0, date: Date(), category: "", note: "",
                        attachments: [attachment], isReimbursed: false
                    ))
                }
                alertMessage = store.loadWarning ?? "保存失败，记录还没有保存，请重试。"
                Haptics.warning()
                return
            }
            Haptics.success()
            dismiss()
        } catch {
            // Roll back files written during this failed save.
            for attachment in newlySavedAttachments {
                store.deleteAttachmentFiles(for: Expense(
                    title: "", amount: 0, date: Date(), category: "", note: "",
                    attachments: [attachment], isReimbursed: false
                ))
            }
            alertMessage = "保存失败：\(error.localizedDescription)"
            Haptics.warning()
        }
    }
}

// MARK: - Attachment preview

struct AttachmentPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let attachment: PendingAttachment
    @ObservedObject var store: ExpenseStore
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if attachment.kind == .pdf {
                    if let existing = attachment.existing {
                        PDFPreviewView(url: store.attachmentURL(for: existing))
                    } else if let data = attachment.data {
                        PDFPreviewView(data: data)
                    }
                } else if let image = attachment.image ?? attachment.existing.flatMap({ store.image(for: $0) }) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    scale = min(5, max(1, lastScale * value.magnification))
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation {
                                scale = scale > 1 ? 1 : 2.5
                                lastScale = scale
                            }
                        }
                } else {
                    Text("无法预览这个附件")
                        .foregroundStyle(.white)
                }
            }
            .navigationTitle(attachment.originalName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
}

struct PDFPreviewView: UIViewRepresentable {
    var url: URL?
    var data: Data?

    init(url: URL) {
        self.url = url
        self.data = nil
    }

    init(data: Data) {
        self.url = nil
        self.data = data
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        if let url {
            view.document = PDFDocument(url: url)
        } else if let data {
            view.document = PDFDocument(data: data)
        }
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}

enum Haptics {
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

#Preview {
    ContentView()
}

// MARK: - Statistics

/// Monthly trend, category breakdown and reimbursement progress, with
/// spring-animated bars and ring. Purely derived from existing records.
