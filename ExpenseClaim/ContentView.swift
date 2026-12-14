import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var store = ExpenseStore()
    @State private var filter: ExpenseFilter = .unreimbursed
    @State private var searchText = ""
    @State private var showingEditor = false
    @State private var editingExpense: Expense?
    @State private var exportFile: ExportFile?
    @State private var alertMessage: String?

    private var filteredExpenses: [Expense] {
        store.expenses
            .filter { expense in
                switch filter {
                case .all:
                    return true
                case .unreimbursed:
                    return !expense.isReimbursed
                case .reimbursed:
                    return expense.isReimbursed
                }
            }
            .filter { expense in
                guard !searchText.isEmpty else { return true }
                return expense.title.localizedCaseInsensitiveContains(searchText)
                    || expense.category.localizedCaseInsensitiveContains(searchText)
                    || expense.note.localizedCaseInsensitiveContains(searchText)
            }
            .sorted { $0.date > $1.date }
    }

    private var filteredTotal: Double {
        filteredExpenses.reduce(0) { $0 + $1.amount }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                summaryCard
                Picker("筛选", selection: $filter) {
                    ForEach(ExpenseFilter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if filteredExpenses.isEmpty {
                    ContentUnavailableView(
                        "暂无记录",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("点右上角加号，添加付款截图或发票并填写金额。")
                    )
                    .frame(maxHeight: .infinity)
                } else {
                    List {
                        ForEach(filteredExpenses) { expense in
                            Button {
                                editingExpense = expense
                            } label: {
                                ExpenseRow(expense: expense, store: store)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    store.delete(expense)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                Button {
                                    store.toggleReimbursed(expense)
                                } label: {
                                    Label(
                                        expense.isReimbursed ? "未报销" : "已报销",
                                        systemImage: expense.isReimbursed ? "arrow.uturn.backward" : "checkmark.circle"
                                    )
                                }
                                .tint(.green)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("报销记账")
            .searchable(text: $searchText, prompt: "搜索事项、类别或备注")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            exportPDF()
                        } label: {
                            Label("导出 PDF 表格和附件", systemImage: "doc.richtext")
                        }
                        Button {
                            exportCSV()
                        } label: {
                            Label("导出 CSV 表格", systemImage: "tablecells")
                        }
                        Button {
                            printPDF()
                        } label: {
                            Label("打印 PDF", systemImage: "printer")
                        }
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                    .disabled(filteredExpenses.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingEditor = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                    .accessibilityLabel("添加报销记录")
                }
            }
            .sheet(isPresented: $showingEditor) {
                ExpenseEditorView(store: store, expense: nil)
            }
            .sheet(item: $editingExpense) { expense in
                ExpenseEditorView(store: store, expense: expense)
            }
            .sheet(item: $exportFile) { file in
                ActivityView(items: [file.url])
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private var summaryCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(filter.summaryTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(filteredTotal.currencyText)
                    .font(.title2.bold())
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("记录")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("\(filteredExpenses.count) 条")
                    .font(.headline)
            }
        }
        .padding()
        .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private func exportPDF() {
        do {
            let url = try ExportService.makePDF(expenses: filteredExpenses, store: store)
            exportFile = ExportFile(url: url)
        } catch {
            alertMessage = "导出 PDF 失败：\(error.localizedDescription)"
        }
    }

    private func exportCSV() {
        do {
            let url = try ExportService.makeCSV(expenses: filteredExpenses)
            exportFile = ExportFile(url: url)
        } catch {
            alertMessage = "导出表格失败：\(error.localizedDescription)"
        }
    }

    private func printPDF() {
        do {
            let url = try ExportService.makePDF(expenses: filteredExpenses, store: store)
            ExportService.printPDF(at: url)
        } catch {
            alertMessage = "生成打印文件失败：\(error.localizedDescription)"
        }
    }
}

private enum ExpenseFilter: String, CaseIterable, Identifiable {
    case all
    case unreimbursed
    case reimbursed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .unreimbursed: return "未报销"
        case .reimbursed: return "已报销"
        }
    }

    var summaryTitle: String {
        switch self {
        case .all: return "全部合计"
        case .unreimbursed: return "待报销合计"
        case .reimbursed: return "已报销合计"
        }
    }
}

private struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ExpenseRow: View {
    let expense: Expense
    @ObservedObject var store: ExpenseStore

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 4) {
                Text(expense.title)
                    .font(.headline)
                    .lineLimit(1)
                Text("\(expense.date.expenseDateText) · \(expense.category) · \(expense.attachments.count) 个附件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !expense.note.isEmpty {
                    Text(expense.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                Text(expense.amount.currencyText)
                    .font(.headline)
                Text(expense.isReimbursed ? "已报销" : "未报销")
                    .font(.caption2.bold())
                    .foregroundStyle(expense.isReimbursed ? .green : .orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background((expense.isReimbursed ? Color.green : Color.orange).opacity(0.14), in: Capsule())
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let attachment = expense.attachments.first(where: { $0.kind == .image }),
           let image = store.image(for: attachment) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.teal.opacity(0.14))
                Image(systemName: expense.attachments.isEmpty ? "receipt" : "doc.richtext")
                    .foregroundStyle(.teal)
            }
            .frame(width: 52, height: 52)
        }
    }
}

private struct PendingAttachment: Identifiable {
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

private struct ExpenseEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: ExpenseStore
    let expense: Expense?

    @State private var title: String
    @State private var amountText: String
    @State private var date: Date
    @State private var category: String
    @State private var note: String
    @State private var isReimbursed: Bool
    @State private var attachments: [PendingAttachment]
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var showingFileImporter = false
    @State private var alertMessage: String?

    init(store: ExpenseStore, expense: Expense?) {
        self.store = store
        self.expense = expense
        _title = State(initialValue: expense?.title ?? "")
        _amountText = State(initialValue: expense.map { String(format: "%.2f", $0.amount) } ?? "")
        _date = State(initialValue: expense?.date ?? Date())
        _category = State(initialValue: expense?.category ?? "餐饮")
        _note = State(initialValue: expense?.note ?? "")
        _isReimbursed = State(initialValue: expense?.isReimbursed ?? false)
        _attachments = State(initialValue: (expense?.attachments ?? []).map {
            PendingAttachment(existing: $0, data: nil, originalName: $0.originalName, kind: $0.kind)
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("金额和事项") {
                    HStack {
                        Text("¥")
                            .foregroundStyle(.secondary)
                        TextField("金额", text: $amountText)
                            .keyboardType(.decimalPad)
                            .font(.title3.bold())
                    }
                    TextField("事项，例如：打车、午餐、酒店", text: $title)
                    Picker("类别", selection: $category) {
                        ForEach(Expense.categories, id: \.self) { item in
                            Text(item).tag(item)
                        }
                    }
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                    Toggle("已报销", isOn: $isReimbursed)
                }

                Section("付款截图 / 发票附件") {
                    if attachments.isEmpty {
                        Text("还没有附件")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(attachments) { attachment in
                            HStack(spacing: 12) {
                                attachmentThumbnail(attachment)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(attachment.originalName)
                                        .lineLimit(1)
                                    Text(attachment.kind == .pdf ? "PDF 发票" : "图片附件")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    attachments.removeAll { $0.id == attachment.id }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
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
                        .frame(minHeight: 80)
                }
            }
            .navigationTitle(expense == nil ? "添加报销" : "编辑报销")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .bold()
                }
            }
            .onChange(of: selectedPhotos) { _, newItems in
                Task {
                    await loadPhotos(newItems)
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.image, .pdf],
                allowsMultipleSelection: true
            ) { result in
                loadFiles(result)
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    @ViewBuilder
    private func attachmentThumbnail(_ attachment: PendingAttachment) -> some View {
        if let image = attachment.image ?? attachment.existing.flatMap({ store.image(for: $0) }) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.red.opacity(0.12))
                Image(systemName: "doc.richtext")
                    .foregroundStyle(.red)
            }
            .frame(width: 48, height: 48)
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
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
        }
    }

    private func loadFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            for url in urls {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                guard let data = try? Data(contentsOf: url) else { continue }
                let kind: AttachmentKind = url.pathExtension.lowercased() == "pdf" ? .pdf : .image
                attachments.append(PendingAttachment(
                    existing: nil,
                    data: data,
                    originalName: url.lastPathComponent,
                    kind: kind
                ))
            }
        case .failure(let error):
            alertMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    private func save() {
        let normalizedAmount = amountText
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let amount = Double(normalizedAmount), amount > 0 else {
            alertMessage = "请填写正确的金额。"
            return
        }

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
                }
            }

            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let savedExpense = Expense(
                id: expense?.id ?? UUID(),
                title: trimmedTitle.isEmpty ? category : trimmedTitle,
                amount: amount,
                date: date,
                category: category,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                attachments: savedAttachments,
                isReimbursed: isReimbursed,
                createdAt: expense?.createdAt ?? Date()
            )

            if expense == nil {
                store.add(savedExpense)
            } else {
                store.update(savedExpense)
            }
            dismiss()
        } catch {
            alertMessage = "保存失败：\(error.localizedDescription)"
        }
    }
}

#Preview {
    ContentView()
}
