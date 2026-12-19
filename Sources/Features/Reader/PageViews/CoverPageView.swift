//
//  CoverPageView.swift
//  Legado-iOS
//
//  覆盖翻页：下一页从右侧完整滑入覆盖静止的当前页，上一页从左侧完整滑入，
//  滑入页带阴影边缘，当前页随覆盖进度轻微变暗。
//  滑动翻页（style = .slideTogether）：新旧页贴在一起跟随手指滑动。
//  两种模式都：拖拽跟手、松手按位移/轻扫判定翻页或回弹、
//  点按左/右三分区翻页（章首/章末跨章）、点按中间显隐菜单。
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
    /// 阅读背景图生效时传入：每页自带不透明图面，
    /// 否则透明页滑入时新旧正文叠在一起、阴影只剩字形。
    var backgroundImage: UIImage? = nil
    var style: Style = .cover
    let onTap: () -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var isDragging = false
    @State private var isAnimating = false
    /// 动画代次：旧动画的收尾回调不能打断新一轮拖拽/动画
    @State private var animationToken = 0

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let progress = width > 0 ? min(1, abs(dragOffset) / width) : 0

            ZStack {
                // 底层：当前页（滑动翻页时跟随手指；覆盖翻页时静止并轻微变暗）
                pageContent(at: currentPage, size: geometry.size,
                            globalOrigin: geometry.frame(in: .global).origin)
                    .offset(x: style == .slideTogether ? dragOffset : 0)
                    .overlay {
                        if style == .cover && dragOffset != 0 {
                            Color.black.opacity(0.18 * progress)
                                .allowsHitTesting(false)
                        }
                    }

                // 向左拖/点右区（下一页）：下一页从右侧完整滑入覆盖
                if dragOffset < 0, currentPage + 1 < pages.count {
                    pageContent(at: currentPage + 1, size: geometry.size,
                            globalOrigin: geometry.frame(in: .global).origin)
                        .offset(x: width + dragOffset)
                        .shadow(color: .black.opacity(0.35),
                                radius: 12, x: -6, y: 0)
                }

                // 向右拖/点左区（上一页）：上一页从左侧完整滑入覆盖
                if dragOffset > 0, currentPage > 0 {
                    pageContent(at: currentPage - 1, size: geometry.size,
                            globalOrigin: geometry.frame(in: .global).origin)
                        .offset(x: -width + dragOffset)
                        .shadow(color: .black.opacity(0.35),
                                radius: 12, x: 6, y: 0)
                }
            }
            .frame(width: width, height: height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(dragGesture(width: width))
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        guard !isDragging, !isAnimating, width > 0 else { return }
                        let zone = value.location.x / width
                        if zone < 0.3 {
                            tapTurn(forward: false, width: width)
                        } else if zone > 0.7 {
                            tapTurn(forward: true, width: width)
                        } else {
                            onTap()
                        }
                    }
            )
            .onChange(of: pages.count) { _ in
                // 章节/排版变化换了分页：不在动画中就清掉残留偏移
                if !isAnimating {
                    dragOffset = 0
                    isDragging = false
                }
            }
        }
    }

    // MARK: - 手势

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .onChanged { value in
                guard !isAnimating, width > 0 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                // 竖向为主的滑动不翻页（避免斜滑误翻）
                if abs(dy) > abs(dx) * 1.2 {
                    if isDragging {
                        dragOffset = 0
                        isDragging = false
                    }
                    return
                }
                isDragging = true
                // 边界阻尼：第一页向右、最后一页向左只能拉出一点
                let damped: CGFloat
                if (currentPage <= 0 && dx > 0)
                    || (currentPage >= pages.count - 1 && dx < 0) {
                    damped = dx * 0.3
                } else {
                    damped = dx
                }
                dragOffset = min(max(damped, -width), width)
            }
            .onEnded { value in
                guard !isAnimating, width > 0 else { return }
                let wasDragging = isDragging
                isDragging = false
                guard wasDragging, dragOffset != 0 else {
                    dragOffset = 0
                    return
                }
                // 松手判定：位移过阈值（约屏宽 16%，48~90pt）即翻页；
                // 位移不大但轻扫预测落点够远也翻页；否则回弹。
                // 旧版拿 predictedEndTranslation 差值当速度且阈值 300，
                // 轻扫几乎永远触发不了。
                // 判定用手指原始位移，不用阻尼后的 dragOffset：
                // 章首/章末 dragOffset 只有原始位移 0.3 倍，拿它比阈值
                // 等于慢拖跨章要拖屏宽一半以上才触发。
                let threshold = min(90, max(48, width * 0.16))
                let rawDx = value.translation.width
                let predicted = value.predictedEndTranslation.width
                let goNext = rawDx < -threshold
                    || (rawDx < -24 && predicted < -width * 0.45)
                let goPrev = rawDx > threshold
                    || (rawDx > 24 && predicted > width * 0.45)

                if goNext, currentPage + 1 < pages.count {
                    animateTo(targetPage: currentPage + 1, width: width)
                } else if goPrev, currentPage > 0 {
                    animateTo(targetPage: currentPage - 1, width: width)
                } else {
                    // 章末继续左滑 / 章首继续右滑且判定成立：跨章
                    let crossForward = goNext && currentPage + 1 >= pages.count
                    let crossBackward = goPrev && currentPage <= 0
                    animateTo(targetPage: currentPage, width: width) {
                        if crossForward {
                            viewModel.turnPageForwardAcrossChapter(
                                totalPages: pages.count)
                        } else if crossBackward {
                            viewModel.turnPageBackwardAcrossChapter(
                                totalPages: pages.count)
                        }
                    }
                }
            }
    }

    /// 点按分区翻页：走和拖拽松手相同的完整覆盖动画
    private func tapTurn(forward: Bool, width: CGFloat) {
        if forward {
            if currentPage + 1 < pages.count {
                animateTo(targetPage: currentPage + 1, width: width)
            } else {
                viewModel.turnPageForwardAcrossChapter(totalPages: pages.count)
            }
        } else {
            if currentPage > 0 {
                animateTo(targetPage: currentPage - 1, width: width)
            } else {
                viewModel.turnPageBackwardAcrossChapter(totalPages: pages.count)
            }
        }
    }

    /// 把滑入页动画到完整覆盖（或回弹到 0），动画结束才落页码，
    /// 避免页码先变导致底层页跳变。动画期间忽略新手势。
    private func animateTo(targetPage: Int, width: CGFloat,
                           completion: (() -> Void)? = nil) {
        let targetOffset: CGFloat
        if targetPage == currentPage + 1 {
            targetOffset = -width
        } else if targetPage == currentPage - 1 {
            targetOffset = width
        } else {
            targetOffset = 0
        }
        isAnimating = true
        animationToken += 1
        let token = animationToken
        let duration = targetOffset == 0 ? 0.22 : 0.28
        // 点按翻页时 dragOffset 为 0，滑入页还没出现在层级里：
        // 先把偏移挪到起始侧让它插入层级，下一帧再动画到完整覆盖，
        // 否则同一次更新里插入+改偏移，动画起点会被吞掉、直接跳页。
        if dragOffset == 0, targetOffset != 0 {
            dragOffset = targetOffset > 0 ? 1 : -1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                guard token == animationToken else { return }
                withAnimation(.easeOut(duration: duration)) {
                    dragOffset = targetOffset
                }
            }
        } else {
            withAnimation(.easeOut(duration: duration)) {
                dragOffset = targetOffset
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.04) {
            guard token == animationToken else { return }
            if targetPage != currentPage, pages.indices.contains(targetPage) {
                currentPage = targetPage
                viewModel.currentPageIndex = targetPage
            }
            dragOffset = 0
            isDragging = false
            isAnimating = false
            completion?()
        }
    }

    // MARK: - 单页

    @ViewBuilder
    private func pageContent(at index: Int, size: CGSize,
                             globalOrigin: CGPoint) -> some View {
        ZStack {
            ReaderPageSurface(backgroundImage: backgroundImage,
                              pageBackground: pageBackground,
                              size: size, globalOrigin: globalOrigin)
            if index >= 0 && index < pages.count {
                ReaderPageTextView(
                    attributedText: pages[index],
                    layout: layout,
                    backgroundColor: .clear)
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}
