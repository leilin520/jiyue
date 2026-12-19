//
//  SlidePageView.swift
//  Legado-iOS
//
//  左右翻页：TabView 横向分页，跟手滑动、松手吸附到整页；
//  点按左/右三分区翻页（章首/章末跨章）、点按中间显隐菜单。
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
        GeometryReader { geometry in
            TabView(selection: $currentPage) {
                ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                    ReaderPageTextView(
                        attributedText: page,
                        layout: layout,
                        backgroundColor: pageBackground)
                        .frame(width: geometry.size.width,
                               height: geometry.size.height)
                        .background(Color(pageBackground))
                        .clipped()
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            SpatialTapGesture()
                                .onEnded { value in
                                    handleTap(at: value.location,
                                              width: geometry.size.width)
                                }
                        )
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .onChange(of: currentPage) { newValue in
                viewModel.currentPageIndex = newValue
            }
        }
    }

    private func handleTap(at location: CGPoint, width: CGFloat) {
        guard width > 0 else {
            onTap()
            return
        }
        let zone = location.x / width
        if zone < 0.3 {
            if currentPage > 0 {
                withAnimation(.easeOut(duration: 0.28)) {
                    currentPage -= 1
                }
            } else {
                viewModel.turnPageBackwardAcrossChapter(totalPages: pages.count)
            }
        } else if zone > 0.7 {
            if currentPage + 1 < pages.count {
                withAnimation(.easeOut(duration: 0.28)) {
                    currentPage += 1
                }
            } else {
                viewModel.turnPageForwardAcrossChapter(totalPages: pages.count)
            }
        } else {
            onTap()
        }
    }
}
