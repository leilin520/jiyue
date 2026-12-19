//
//  CurlPageView.swift
//  Legado-iOS
//
//  仿真翻页：UIPageViewController pageCurl 转场，页内容为富文本 ReaderPageTextView
//

import SwiftUI
import UIKit

struct CurlPageView: UIViewControllerRepresentable {
    @ObservedObject var viewModel: ReaderViewModel
    let pages: [NSAttributedString]
    @Binding var currentPage: Int
    let layout: ReadLayoutConfig
    let pageBackground: UIColor
    /// 阅读背景图生效时传入：每页自带不透明图面，卷页时不透出下层正文
    var backgroundImage: UIImage? = nil
    let onTap: () -> Void

    private let leftTapRatio: CGFloat = 0.3
    private let rightTapRatio: CGFloat = 0.3

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pageVC = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal,
            options: [.spineLocation: UIPageViewController.SpineLocation.min.rawValue]
        )
        pageVC.dataSource = context.coordinator
        pageVC.delegate = context.coordinator
        pageVC.view.backgroundColor = pageBackground

        if pages.indices.contains(currentPage) {
            let firstVC = context.coordinator.viewController(at: currentPage)
            pageVC.setViewControllers([firstVC], direction: .forward, animated: false)
        }
        context.coordinator.rememberRenderedState(of: self)

        // 禁用默认点击手势，使用自定义点击区域
        for gesture in pageVC.gestureRecognizers {
            if gesture is UITapGestureRecognizer {
                gesture.isEnabled = false
            }
        }
        return pageVC
    }

    func updateUIViewController(_ uiViewController: UIPageViewController, context: Context) {
        context.coordinator.parent = self
        uiViewController.view.backgroundColor = pageBackground
        guard pages.indices.contains(currentPage) else { return }

        // 排版/章节变化后已渲染的页是旧的，整页重建
        if context.coordinator.renderedStateChanged(comparedTo: self) {
            let vc = context.coordinator.viewController(at: currentPage)
            uiViewController.setViewControllers([vc], direction: .forward, animated: false)
            context.coordinator.rememberRenderedState(of: self)
            return
        }

        let currentVC = uiViewController.viewControllers?.first
        let currentIndex = context.coordinator.index(of: currentVC)
        if currentIndex != currentPage {
            let direction: UIPageViewController.NavigationDirection =
                currentPage > (currentIndex ?? 0) ? .forward : .reverse
            let newVC = context.coordinator.viewController(at: currentPage)
            uiViewController.setViewControllers([newVC], direction: direction, animated: true)
        }
    }
}

// MARK: - Coordinator

extension CurlPageView {
    class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: CurlPageView

        private var renderedLayout: ReadLayoutConfig?
        private var renderedPageCount: Int = -1
        private var renderedFirstPageText: String?
        private var renderedBackground: UIColor?
        private var renderedBackgroundImage: UIImage?

        init(_ parent: CurlPageView) {
            self.parent = parent
        }

        func rememberRenderedState(of view: CurlPageView) {
            renderedLayout = view.layout
            renderedPageCount = view.pages.count
            renderedFirstPageText = view.pages.first?.string
            renderedBackground = view.pageBackground
            renderedBackgroundImage = view.backgroundImage
        }

        func renderedStateChanged(comparedTo view: CurlPageView) -> Bool {
            renderedLayout != view.layout
                || renderedPageCount != view.pages.count
                || renderedFirstPageText != view.pages.first?.string
                || renderedBackground != view.pageBackground
                || renderedBackgroundImage !== view.backgroundImage
        }

        // MARK: UIPageViewControllerDataSource

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let index = index(of: viewController), index > 0 else { return nil }
            return self.viewController(at: index - 1)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let index = index(of: viewController),
                  index < parent.pages.count - 1 else { return nil }
            return self.viewController(at: index + 1)
        }

        // MARK: UIPageViewControllerDelegate

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            if completed,
               let visibleVC = pageViewController.viewControllers?.first,
               let index = index(of: visibleVC) {
                parent.currentPage = index
                parent.viewModel.currentPageIndex = index
            }
        }

        // MARK: 辅助

        func viewController(at index: Int) -> UIViewController {
            guard parent.pages.indices.contains(index) else {
                return UIViewController()
            }
            let hostingVC = PageContentHostingController(
                text: parent.pages[index],
                layout: parent.layout,
                pageBackground: parent.pageBackground,
                backgroundImage: parent.backgroundImage,
                onTap: parent.onTap,
                leftTapRatio: parent.leftTapRatio,
                rightTapRatio: parent.rightTapRatio,
                onTurnPage: { [weak self] forward in
                    self?.handleTapNavigation(forward: forward)
                }
            )
            hostingVC.view.tag = index
            hostingVC.view.backgroundColor = parent.pageBackground
            return hostingVC
        }

        func index(of viewController: UIViewController?) -> Int? {
            viewController?.view.tag
        }

        private func handleTapNavigation(forward: Bool) {
            // 章内点按走卷页动画（updateUIViewController 带动画切页）；
            // 章首/章末点按跨章（上一章落到末页）
            if forward {
                if parent.currentPage + 1 < parent.pages.count {
                    parent.currentPage += 1
                    parent.viewModel.currentPageIndex = parent.currentPage
                } else {
                    parent.viewModel.turnPageForwardAcrossChapter(
                        totalPages: parent.pages.count)
                }
            } else {
                if parent.currentPage > 0 {
                    parent.currentPage -= 1
                    parent.viewModel.currentPageIndex = parent.currentPage
                } else {
                    parent.viewModel.turnPageBackwardAcrossChapter(
                        totalPages: parent.pages.count)
                }
            }
        }
    }
}

// MARK: - 页面内容宿主控制器

private class PageContentHostingController: UIHostingController<PageContent> {
    init(
        text: NSAttributedString,
        layout: ReadLayoutConfig,
        pageBackground: UIColor,
        backgroundImage: UIImage?,
        onTap: @escaping () -> Void,
        leftTapRatio: CGFloat,
        rightTapRatio: CGFloat,
        onTurnPage: @escaping (Bool) -> Void
    ) {
        let content = PageContent(
            text: text,
            layout: layout,
            pageBackground: pageBackground,
            backgroundImage: backgroundImage,
            onTap: onTap,
            leftTapRatio: leftTapRatio,
            rightTapRatio: rightTapRatio,
            onTurnPage: onTurnPage
        )
        super.init(rootView: content)
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - 页面内容 SwiftUI 视图

private struct PageContent: View {
    let text: NSAttributedString
    let layout: ReadLayoutConfig
    let pageBackground: UIColor
    let backgroundImage: UIImage?
    let onTap: () -> Void
    let leftTapRatio: CGFloat
    let rightTapRatio: CGFloat
    let onTurnPage: (Bool) -> Void

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // 不透明页面（背景图按屏幕坐标对齐，见 ReaderPageSurface）。
                // 不用 ignoresSafeArea 当 ZStack 子视图——那会把容器撑得
                // 比页面大，正文与点按区一起偏移/被裁。
                ReaderPageSurface(
                    backgroundImage: backgroundImage,
                    pageBackground: pageBackground,
                    size: geometry.size,
                    globalOrigin: geometry.frame(in: .global).origin)

                ReaderPageTextView(
                    attributedText: text,
                    layout: layout,
                    backgroundColor: .clear)
                    .frame(width: geometry.size.width,
                           height: geometry.size.height)

                tapZonesOverlay(width: geometry.size.width)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }

    @ViewBuilder
    private func tapZonesOverlay(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            Color.clear
                .contentShape(Rectangle())
                .frame(width: width * leftTapRatio)
                .onTapGesture { onTurnPage(false) }

            Color.clear
                .contentShape(Rectangle())
                .frame(width: width * (1 - leftTapRatio - rightTapRatio))
                .onTapGesture { onTap() }

            Color.clear
                .contentShape(Rectangle())
                .frame(width: width * rightTapRatio)
                .onTapGesture { onTurnPage(true) }
        }
    }
}
