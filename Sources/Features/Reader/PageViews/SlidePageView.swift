//
//  SlidePageView.swift
//  Legado-iOS
//
//  左右翻页：TabView 横向分页，跟手滑动、松手吸附到整页
//

import SwiftUI
import UIKit

struct SlidePageView: View {
    @ObservedObject var viewModel: ReaderViewModel
    let pages: [NSAttributedString]
    @Binding var currentPage: Int
    let layout: ReadLayoutConfig
    let pageBackground: UIColor
    let onTap: () -> Void

    var body: some View {
        TabView(selection: $currentPage) {
            ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                ReaderPageTextView(
                    attributedText: page,
                    layout: layout,
                    backgroundColor: pageBackground)
                    .background(Color(pageBackground))
                    .contentShape(Rectangle())
                    .onTapGesture { onTap() }
                    .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .onChange(of: currentPage) { newValue in
            viewModel.currentPageIndex = newValue
        }
    }
}
