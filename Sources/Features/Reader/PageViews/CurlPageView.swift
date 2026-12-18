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

        init(_ parent: CurlPageView) {
            self.parent = parent
        }

        func rememberRenderedState(of view: CurlPageView) {
            renderedLayout = view.layout
            renderedPageCount = view.pages.count
            renderedFirstPageText = view.pages.first?.string
            renderedBackground = view.pageBackground
        }

        func renderedStateChanged(comparedTo view: CurlPageView) -> Bool {
            renderedLayout != view.layout
                || renderedPageCount != view.pages.count
                || renderedFirstPageText != view.pages.first?.string
                || renderedBackground != view.pageBackground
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
            let newIndex: Int
            if forward {
                newIndex = min(parent.currentPage + 1, parent.pages.count - 1)
            } else {
                newIndex = max(parent.currentPage - 1, 0)
            }
            if newIndex != parent.currentPage {
                parent.currentPage = newIndex
                parent.viewModel.currentPageIndex = newIndex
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
        onTap: @escaping () -> Void,
        leftTapRatio: CGFloat,
        rightTapRatio: CGFloat,
        onTurnPage: @escaping (Bool) -> Void
    ) {
        let content = PageContent(
            text: text,
            layout: layout,
            pageBackground: pageBackground,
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
    let onTap: () -> Void
    let leftTapRatio: CGFloat
    let rightTapRatio: CGFloat
    let onTurnPage: (Bool) -> Void

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(pageBackground).ignoresSafeArea()

                ReaderPageTextView(
                    attributedText: text,
                    layout: layout,
                    backgroundColor: pageBackground)

                tapZonesOverlay(width: geometry.size.width)
            }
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
