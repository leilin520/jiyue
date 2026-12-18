import SwiftUI

// 己阅 v2 第一版：EPUB 原书排版（Readium）未打包，入口保留提示；
// 文字阅读模式可正常读 EPUB。后续版本再接 Readium。
enum EPUBReadingMode: String, CaseIterable {
    case original, text
    static let preferenceKey = "defaultEPUBReadingMode"

    var title: String {
        switch self {
        case .original: "EPUB 原书排版"
        case .text: "文字阅读与朗读"
        }
    }
}

struct EPUBReaderView: View {
    let book: Book
    let chapters: [BookChapter]
    let initialIndex: Int
    var restoresSavedLocation: Bool = true
    let onReadText: (Int, Double?, Bool) -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "book.closed")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("EPUB 原书排版暂未打包")
                .font(.headline)
            Text("己阅第一版先用文字阅读模式打开这本书，排版与朗读都可用；原书排版后续版本补上。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("用文字阅读打开") {
                onReadText(initialIndex, nil, false)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(book.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
