//
//  ReadingRecordView.swift
//  己阅：阅读记录
//
//  读过但没点「加入书架」的书只进这里（isHistoryOnly 且已读过），
//  不出现在书架。可续读、加入书架、删除记录。
//

import SwiftUI
import CoreData

struct ReadingRecordView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var books: [Book] = []
    @State private var readingBook: Book?

    var body: some View {
        NavigationStack {
            Group {
                if books.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 44))
                            .foregroundColor(.secondary.opacity(0.5))
                        Text("暂无阅读记录")
                            .font(.headline).foregroundColor(.secondary)
                        Text("读过但没有加入书架的书会出现在这里")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(books) { book in
                            recordRow(book)
                        }
                        .onDelete(perform: deleteRecords)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("阅读记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                if !books.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("清空", role: .destructive) { clearAll() }
                    }
                }
            }
            .onAppear(perform: reload)
            .fullScreenCover(item: $readingBook, onDismiss: reload) { book in
                JiyueReaderView(book: book)
            }
        }
    }

    private func recordRow(_ book: Book) -> some View {
        HStack(spacing: 12) {
            BookCoverView(url: book.displayCoverUrl, baseUrl: book.origin)
                .frame(width: 48, height: 64)
                .background(Color.gray.opacity(0.1))
                .cornerRadius(5)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.name).font(.headline).lineLimit(1)
                if let chapter = book.durChapterTitle, !chapter.isEmpty {
                    Text(chapter)
                        .font(.caption).foregroundColor(.secondary).lineLimit(1)
                }
                Text(progressText(book))
                    .font(.caption2).foregroundColor(.secondary)
            }
            Spacer()
            Button {
                book.isHistoryOnly = false
                book.durChapterTime = Int64(Date().timeIntervalSince1970)
                try? CoreDataStack.shared.save()
                NotificationCenter.default.post(name: .jiyueBookshelfChanged, object: nil)
                reload()
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("加入书架")
        }
        .contentShape(Rectangle())
        .onTapGesture { readingBook = book }
    }

    private func progressText(_ book: Book) -> String {
        let percent = Int((book.readProgress * 100).rounded())
        let date = Date(timeIntervalSince1970: TimeInterval(book.durChapterTime))
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return "已读 \(percent)% · \(formatter.string(from: date))"
    }

    private func reload() {
        let request = Book.fetchRequest()
        request.predicate = NSPredicate(
            format: "isHistoryOnly == YES AND durChapterTime > 0")
        request.sortDescriptors = [
            NSSortDescriptor(key: "durChapterTime", ascending: false)
        ]
        books = (try? CoreDataStack.shared.viewContext.fetch(request)) ?? []
    }

    private func deleteRecords(at offsets: IndexSet) {
        // 先摘数组再删对象，防 SwiftUI 访问已删对象闪退
        let targets = offsets.compactMap {
            books.indices.contains($0) ? books[$0] : nil
        }
        books.removeAll { book in targets.contains { $0.objectID == book.objectID } }
        let context = CoreDataStack.shared.viewContext
        targets.forEach { context.delete($0) }
        try? CoreDataStack.shared.save()
        reload()
    }

    private func clearAll() {
        let targets = books
        books = []
        let context = CoreDataStack.shared.viewContext
        targets.forEach { context.delete($0) }
        try? CoreDataStack.shared.save()
        reload()
    }
}
