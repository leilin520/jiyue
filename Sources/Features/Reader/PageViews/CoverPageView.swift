//
//  CoverPageView.swift
//  Legado-iOS
//
//  覆盖翻页：新页从右侧滑入覆盖静止的旧页
//  滑动翻页（style = .slideTogether）：新旧页一起滑动
//

import SwiftUI
import UIKit

struct CoverPageView: View {
    enum Style {
        case cover          // 覆盖翻页
        case slideTogether  // 滑动翻页
    }

    @ObservedObject var viewModel: ReaderViewModel
    let pages: [NSAttributedString]
    @Binding var currentPage: Int
    let layout: ReadLayoutConfig
    let pageBackground: UIColor
    var style: Style = .cover
    let onTap: () -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var isDragging = false

    private let swipeThreshold: CGFloat = 80
    private let velocityThreshold: CGFloat = 300

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width

            ZStack {
                // 底层：当前页（滑动翻页时跟随手指一起动）
                pageContent(at: currentPage)
                    .frame(width: width, height: geometry.size.height)
                    .offset(x: style == .slideTogether ? dragOffset : 0)

                // 向左拖（翻到下一页）：下一页从右侧滑入
                if dragOffset < 0, currentPage + 1 < pages.count {
                    pageContent(at: currentPage + 1)
                        .frame(width: width, height: geometry.size.height)
                        .offset(x: width + dragOffset)
                        .shadow(color: .black.opacity(0.3), radius: 8, x: -4, y: 0)
                }

                // 向右拖（翻到上一页）：上一页从左侧滑入
                if dragOffset > 0, currentPage > 0 {
                    pageContent(at: currentPage - 1)
                        .frame(width: width, height: geometry.size.height)
                        .offset(x: -width + dragOffset)
                        .shadow(color: .black.opacity(0.3), radius: 8, x: 4, y: 0)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 15, coordinateSpace: .local)
                    .onChanged { value in
                        isDragging = true
                        let translation = value.translation.width
                        // 边界阻尼：第一页不能向右翻，最后一页不能向左翻
                        if currentPage <= 0 && translation > 0 {
                            dragOffset = translation * 0.3
                        } else if currentPage >= pages.count - 1 && translation < 0 {
                            dragOffset = translation * 0.3
                        } else {
                            dragOffset = translation
                        }
                    }
                    .onEnded { value in
                        let velocity = value.predictedEndTranslation.width
                            - value.translation.width
                        let shouldSwipe = abs(dragOffset) > swipeThreshold
                            || abs(velocity) > velocityThreshold
                        let targetPage: Int
                        if shouldSwipe && dragOffset < 0 && currentPage + 1 < pages.count {
                            targetPage = currentPage + 1
                        } else if shouldSwipe && dragOffset > 0 && currentPage > 0 {
                            targetPage = currentPage - 1
                        } else {
                            targetPage = currentPage
                        }
                        withAnimation(.easeOut(duration: 0.25)) {
                            if targetPage == currentPage + 1 {
                                dragOffset = -width
                            } else if targetPage == currentPage - 1 {
                                dragOffset = width
                            } else {
                                dragOffset = 0
                            }
                        }
                        // 延迟更新页码，等动画完成
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
                            if targetPage != currentPage {
                                currentPage = targetPage
                                viewModel.currentPageIndex = targetPage
                            }
                            dragOffset = 0
                            isDragging = false
                        }
                    }
            )
            .simultaneousGesture(
                TapGesture()
                    .onEnded { _ in
                        if !isDragging {
                            onTap()
                        }
                    }
            )
        }
    }

    @ViewBuilder
    private func pageContent(at index: Int) -> some View {
        if index >= 0 && index < pages.count {
            ReaderPageTextView(
                attributedText: pages[index],
                layout: layout,
                backgroundColor: pageBackground)
                .background(Color(pageBackground))
        } else {
            Color.clear
        }
    }
}
