//
//  PageSplitter.swift
//  Legado-iOS
//
//  基于 TextKit (NSLayoutManager) 的文本分页引擎
//  v3.1.0：分页与渲染用同一套 TextKit 排版（UITextView），
//  保证两端对齐/首行缩进/字距/段距/分隔线/页末匀空白分页结果与显示一致。
//  文本预处理：简繁转换、合并硬换行、智能分段；标点禁则走 lineBreakStrategy。
//

import Foundation
import UIKit

// MARK: - 分页配置

struct PageConfig {
    var layout: ReadLayoutConfig
    /// 页面区域大小（含页边距，不含页眉页脚——页眉页脚在 PagedReaderView 里先扣掉）
    var containerSize: CGSize

    var contentSize: CGSize {
        CGSize(
            width: max(10, containerSize.width - CGFloat(layout.marginLeft + layout.marginRight)),
            height: max(10, containerSize.height - CGFloat(layout.marginTop + layout.marginBottom))
        )
    }

    var bodyFont: UIFont {
        ReaderFont.uiFont(family: layout.fontFamily,
                          size: CGFloat(layout.fontSize),
                          weight: layout.fontWeight)
    }

    var textUIColor: UIColor {
        UIColor(readerHex: layout.effectiveTextHex) ?? .label
    }

    static func `default`(containerSize: CGSize) -> PageConfig {
        PageConfig(layout: ReadLayoutStore.shared.config, containerSize: containerSize)
    }
}

// MARK: - 字体/颜色工具

enum ReaderFont {
    /// 按字体名 + 字重（细/中/粗）构造 UIFont，找不到字体回退系统字体
    static func uiFont(family: String, size: CGFloat, weight: ReaderFontWeight) -> UIFont {
        let uiWeight: UIFont.Weight
        switch weight {
        case .light: uiWeight = .light
        case .regular: uiWeight = .regular
        case .bold: uiWeight = .bold
        }
        if family.isEmpty || family == "System" {
            return UIFont.systemFont(ofSize: size, weight: uiWeight)
        }
        guard let base = UIFont(name: family, size: size) else {
            return UIFont.systemFont(ofSize: size, weight: uiWeight)
        }
        if weight == .regular { return base }
        // 给命名加字重 trait；字体没有对应字重时系统会合成/回退
        let traits: [UIFontDescriptor.TraitKey: Any] = [.weight: uiWeight.rawValue]
        let descriptor = base.fontDescriptor.addingAttributes([.traits: traits])
        let weighted = UIFont(descriptor: descriptor, size: size)
        // trait 没生效且要求粗体时，用 bold symbolic trait 再试
        if weight == .bold,
           weighted.fontDescriptor.symbolicTraits.contains(.traitBold) == false,
           let boldDescriptor = base.fontDescriptor.withSymbolicTraits(.traitBold) {
            return UIFont(descriptor: boldDescriptor, size: size)
        }
        return weighted
    }

    /// 常用中文字体（名称为 iOS 内置字体名，缺失时 uiFont 自动回退系统字体）
    static let curatedFonts: [(name: String, displayName: String)] = [
        ("System", "系统默认"),
        ("PingFangSC-Regular", "苹方黑体"),
        ("STSongti-SC-Regular", "宋体"),
        ("STKaiti-SC-Regular", "楷体"),
        ("STFangsong", "仿宋"),
        ("STYuanti-SC-Regular", "圆体"),
        ("STHeitiSC-Light", "黑体细"),
        ("HiraginoSansGB-W3", "冬青黑体")
    ]

    static func displayName(for family: String) -> String {
        if let hit = curatedFonts.first(where: { $0.name == family }) {
            return hit.displayName
        }
        return family
    }
}

extension UIColor {
    convenience init?(readerHex: String) {
        var hex = readerHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        self.init(
            red: CGFloat((value & 0xFF0000) >> 16) / 255.0,
            green: CGFloat((value & 0x00FF00) >> 8) / 255.0,
            blue: CGFloat(value & 0x0000FF) / 255.0,
            alpha: 1.0
        )
    }

    var readerHexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X",
                      Int((r * 255).rounded()),
                      Int((g * 255).rounded()),
                      Int((b * 255).rounded()))
    }
}

// MARK: - 分页结果

struct PageSplitResult {
    /// 每页的富文本（可直接喂 UITextView）
    let pages: [NSAttributedString]
    /// 整章富文本（连续滚动模式用）
    let fullText: NSAttributedString
    /// 每页对应 fullText.string 的 Range
    let pageRanges: [Range<String.Index>]
    var totalPages: Int { pages.count }
}

extension NSAttributedString.Key {
    static let readerTitle = NSAttributedString.Key("jiyue.reader.title")
    static let readerSeparator = NSAttributedString.Key("jiyue.reader.separator")
    static let readerSpacer = NSAttributedString.Key("jiyue.reader.spacer")
}

// MARK: - PageSplitter

final class PageSplitter {

    /// 分页入口：预处理 -> 富文本 -> TextKit 分页
    static func split(text: String, title: String?, config: PageConfig) -> PageSplitResult {
        let processed = preprocess(text, layout: config.layout)
        let full = buildAttributedString(processedText: processed, title: title, config: config)
        let contentSize = config.contentSize
        guard contentSize.width > 10, contentSize.height > 10, full.length > 0 else {
            return PageSplitResult(pages: full.length > 0 ? [full] : [],
                                   fullText: full, pageRanges: [])
        }

        let storage = NSTextStorage(attributedString: full)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: contentSize.width,
                                                     height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        // 按行收集，攒满一页就断页。行 fragment 的 rect 含段距，
        // 切片单独渲染时高度只会更小，不会溢出。
        var pageCharRanges: [NSRange] = []
        var pageStartGlyph = 0
        var pageTopY: CGFloat = 0
        var isFirstLineOfPage = true
        let glyphCount = layoutManager.numberOfGlyphs

        layoutManager.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: glyphCount)
        ) { lineRect, _, _, glyphRange, _ in
            if isFirstLineOfPage {
                pageStartGlyph = glyphRange.location
                pageTopY = lineRect.minY
                isFirstLineOfPage = false
                return
            }
            if lineRect.maxY - pageTopY > contentSize.height {
                // 这一行放不下：上一页到此行为止
                let charRange = layoutManager.characterRange(
                    forGlyphRange: NSRange(location: pageStartGlyph,
                                           length: glyphRange.location - pageStartGlyph),
                    actualGlyphRange: nil)
                if charRange.length > 0 { pageCharRanges.append(charRange) }
                pageStartGlyph = glyphRange.location
                pageTopY = lineRect.minY
            }
        }
        if pageStartGlyph < glyphCount {
            let charRange = layoutManager.characterRange(
                forGlyphRange: NSRange(location: pageStartGlyph,
                                       length: glyphCount - pageStartGlyph),
                actualGlyphRange: nil)
            if charRange.length > 0 { pageCharRanges.append(charRange) }
        }
        if pageCharRanges.isEmpty {
            pageCharRanges = [NSRange(location: 0, length: full.length)]
        }

        let nsFull = full.string as NSString
        var pages: [NSAttributedString] = []
        var pageRanges: [Range<String.Index>] = []
        for (index, charRange) in pageCharRanges.enumerated() {
            var slice = NSMutableAttributedString(
                attributedString: full.attributedSubstring(from: charRange))
            // 页首若是段落中段（上一页断在段中），去掉首行缩进和段前距
            if charRange.location > 0 {
                let prevChar = nsFull.substring(
                    with: NSRange(location: charRange.location - 1, length: 1))
                if prevChar != "\n" {
                    stripFirstParagraphIndent(slice)
                }
            }
            trimEdgeDecorations(slice)
            // 章后距的 spacer 若被单独挤到最后一页，丢掉它，避免多一页空白
            if index == pageCharRanges.count - 1, pages.count >= 1,
               isOnlySpacer(slice) {
                continue
            }
            if slice.length == 0 { continue }
            pages.append(slice)
            // charRange 是 fullText 的 UTF-16 范围，换算成 String.Index
            let fullString = full.string
            let start = String.Index(utf16Offset: min(charRange.location, full.length),
                                     in: fullString)
            let end = String.Index(
                utf16Offset: min(charRange.location + charRange.length, full.length),
                in: fullString)
            pageRanges.append(start..<end)
        }
        if pages.isEmpty {
            pages = [full]
            pageRanges = [full.string.startIndex..<full.string.endIndex]
        }

        // 页末匀空白：把每页剩余高度匀到行距里（末页太短不匀）
        // 页数太多时逐页 measure 的额外排版成本翻倍，跳过匀空白
        if config.layout.justifyPageBottom, pages.count <= 60 {
            pages = pages.enumerated().map { index, page in
                justifyPageBottom(page, config: config,
                                  isLastPage: index == pages.count - 1)
            }
        }

        return PageSplitResult(pages: pages, fullText: full, pageRanges: pageRanges)
    }

    // MARK: 富文本构建

    /// 由预处理后的纯文本构建整章富文本（标题段 + 正文段 + 段间分隔线）
    static func buildAttributedString(processedText: String,
                                      title: String?,
                                      config: PageConfig) -> NSAttributedString {
        let layout = config.layout
        let fontSize = CGFloat(layout.fontSize)
        let textColor = config.textUIColor
        let result = NSMutableAttributedString()

        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.alignment = layout.textAlignment.nsAlignment
        bodyStyle.lineSpacing = CGFloat(layout.lineSpacing)
        bodyStyle.paragraphSpacing = CGFloat(layout.paragraphSpacing)
        bodyStyle.firstLineHeadIndent = CGFloat(layout.firstLineIndentChars) * fontSize
        bodyStyle.lineBreakMode = .byWordWrapping
        // 标点禁则：pushOut 让标点不落在行首（挤压上一行），关则标准断行
        bodyStyle.lineBreakStrategy = layout.punctuationKinsoku ? .pushOut : .standard

        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: config.bodyFont,
            .foregroundColor: textColor,
            .paragraphStyle: bodyStyle,
            .kern: CGFloat(layout.letterSpacing)
        ]

        var paragraphs = processedText
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // 章节标题：正文首行已是标题则把它提为标题段，否则在前面加标题段
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var hasTitle = false
        if !cleanTitle.isEmpty {
            if let first = paragraphs.first,
               first == cleanTitle || first.hasPrefix(cleanTitle) && first.count <= cleanTitle.count + 4 {
                paragraphs.removeFirst()
            }
            hasTitle = true
        }

        if hasTitle {
            // 章前距：标题上方 spacer（paragraphSpacingBefore 在首段不可靠，用 spacer 段）
            if layout.chapterBeforeSpacing > 0 {
                result.append(spacer(height: CGFloat(layout.chapterBeforeSpacing),
                                     color: textColor))
            }
            let titleStyle = NSMutableParagraphStyle()
            // 标题对齐独立设置（居中/靠左/靠右），不再跟随正文对齐
            titleStyle.alignment = layout.titleAlignment.nsAlignment
            titleStyle.lineSpacing = CGFloat(layout.lineSpacing)
            titleStyle.paragraphSpacing = CGFloat(layout.titleBottomSpacing)
            titleStyle.lineBreakMode = .byWordWrapping
            titleStyle.lineBreakStrategy = bodyStyle.lineBreakStrategy
            let titleFont = ReaderFont.uiFont(
                family: layout.fontFamily,
                size: fontSize * CGFloat(layout.titleFontScale),
                weight: .bold)
            result.append(NSAttributedString(string: cleanTitle + "\n", attributes: [
                .font: titleFont,
                .foregroundColor: textColor,
                .paragraphStyle: titleStyle,
                .kern: CGFloat(layout.letterSpacing),
                .readerTitle: true
            ]))
        }

        let separatorLines = min(max(layout.paragraphSeparatorLines, 0), 3)
        for (index, paragraph) in paragraphs.enumerated() {
            let isLast = index == paragraphs.count - 1
            var attrs = bodyAttrs
            if separatorLines > 0 && !isLast {
                // 有分隔线时段距拆一半给分隔线段，总间距不变
                let style = bodyStyle.mutableCopy() as! NSMutableParagraphStyle
                style.paragraphSpacing = CGFloat(layout.paragraphSpacing) / 2
                attrs[.paragraphStyle] = style
            }
            result.append(NSAttributedString(
                string: paragraph + (isLast ? "" : "\n"), attributes: attrs))

            if separatorLines > 0 && !isLast {
                result.append(separatorParagraph(lines: separatorLines, config: config))
            }
        }

        // 章后距：章末正文下方 spacer
        if layout.chapterAfterSpacing > 0, !paragraphs.isEmpty {
            result.append(NSAttributedString(string: "\n", attributes: bodyAttrs))
            result.append(spacer(height: CGFloat(layout.chapterAfterSpacing),
                                 color: textColor))
        }
        return result
    }

    /// 预览/设置页用：直接拿原文构建
    static func previewAttributedString(text: String, title: String?,
                                        config: PageConfig) -> NSAttributedString {
        buildAttributedString(processedText: preprocess(text, layout: config.layout),
                              title: title, config: config)
    }

    private static func spacer(height: CGFloat, color: UIColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 0
        style.paragraphSpacing = height
        style.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: "\u{200B}\n", attributes: [
            .font: UIFont.systemFont(ofSize: 1),
            .foregroundColor: color,
            .paragraphStyle: style,
            .readerSpacer: true
        ])
    }

    private static func separatorParagraph(lines: Int, config: PageConfig) -> NSAttributedString {
        let width = config.contentSize.width
        let attachment = NSTextAttachment()
        attachment.image = separatorImage(lines: lines, width: width,
                                          color: config.textUIColor)
        let height = separatorHeight(lines: lines)
        // 宽度留 1pt 余量，避免恰好等宽时被 TextKit 挤到下一行
        attachment.bounds = CGRect(x: 0,
                                   y: (CGFloat(config.layout.fontSize) - height) / 2
                                       - CGFloat(config.layout.fontSize) * 0.18,
                                   width: max(width - 1, 1), height: height)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = 0
        style.paragraphSpacing = CGFloat(config.layout.paragraphSpacing) / 2
        style.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: config.bodyFont,
            .foregroundColor: config.textUIColor,
            .paragraphStyle: style,
            .readerSeparator: true
        ]
        let paragraph = NSMutableAttributedString(string: "\u{FFFC}\n", attributes: attrs)
        paragraph.addAttribute(.attachment, value: attachment,
                               range: NSRange(location: 0, length: 1))
        return paragraph
    }

    private static func separatorHeight(lines: Int) -> CGFloat {
        switch lines {
        case 1: return 5
        case 2: return 9
        default: return 13
        }
    }

    private static var separatorImageCache: [String: UIImage] = [:]
    private static let separatorCacheLock = NSLock()

    private static func separatorImage(lines: Int, width: CGFloat, color: UIColor) -> UIImage {
        let key = "\(lines)|\(Int(width))|\(color.readerHexString)"
        separatorCacheLock.lock()
        let cached = separatorImageCache[key]
        separatorCacheLock.unlock()
        if let cached { return cached }
        let height = separatorHeight(lines: lines)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: max(width, 1),
                                                             height: height))
        let image = renderer.image { ctx in
            color.withAlphaComponent(0.35).setStroke()
            let cg = ctx.cgContext
            cg.setLineWidth(0.7)
            let gap: CGFloat = 4
            let totalSpan = CGFloat(lines - 1) * gap
            let startY = (height - totalSpan) / 2
            for i in 0..<lines {
                let y = startY + CGFloat(i) * gap
                cg.move(to: CGPoint(x: 0, y: y))
                cg.addLine(to: CGPoint(x: width, y: y))
            }
            cg.strokePath()
        }
        separatorCacheLock.lock()
        if separatorImageCache.count > 24 { separatorImageCache.removeAll() }
        separatorImageCache[key] = image
        separatorCacheLock.unlock()
        return image
    }

    // MARK: 页末匀空白

    /// 把页面剩余高度匀进各行行距，使页底对齐；量不准就原样返回，绝不溢出
    private static func justifyPageBottom(_ page: NSAttributedString,
                                          config: PageConfig,
                                          isLastPage: Bool) -> NSAttributedString {
        let contentSize = config.contentSize
        let (usedHeight, lineCount) = measure(page, width: contentSize.width)
        let extra = contentSize.height - usedHeight
        guard lineCount > 3, extra > 2 else { return page }
        // 末页（或任何太短的页）不硬撑
        if usedHeight < contentSize.height * 0.55 { return page }
        _ = isLastPage

        var delta = min(extra / CGFloat(lineCount - 1),
                        CGFloat(config.layout.fontSize) * 0.9)
        for _ in 0..<3 {
            guard delta > 0.3 else { break }
            let adjusted = addingLineSpacing(page, delta: delta)
            let (newHeight, _) = measure(adjusted, width: contentSize.width)
            if newHeight <= contentSize.height + 0.5 {
                return adjusted
            }
            // 溢出：按比例缩小再试
            let gained = newHeight - usedHeight
            if gained <= 0 { break }
            delta *= extra / gained * 0.95
        }
        return page
    }

    private static func measure(_ text: NSAttributedString,
                                width: CGFloat) -> (height: CGFloat, lines: Int) {
        let storage = NSTextStorage(attributedString: text)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width,
                                                     height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        var lines = 0
        layoutManager.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)
        ) { _, _, _, _, _ in lines += 1 }
        let used = layoutManager.usedRect(for: container)
        return (used.height, lines)
    }

    private static func addingLineSpacing(_ page: NSAttributedString,
                                          delta: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: page)
        result.enumerateAttribute(.paragraphStyle,
                                  in: NSRange(location: 0, length: result.length),
                                  options: []) { value, range, _ in
            guard let style = value as? NSParagraphStyle else { return }
            // 标题段和 spacer 不参与匀空白
            if result.attribute(.readerTitle, at: range.location, effectiveRange: nil) != nil { return }
            if result.attribute(.readerSpacer, at: range.location, effectiveRange: nil) != nil { return }
            let copy = style.mutableCopy() as! NSMutableParagraphStyle
            copy.lineSpacing += delta
            result.addAttribute(.paragraphStyle, value: copy, range: range)
        }
        return result
    }

    // MARK: 切片修正

    private static func stripFirstParagraphIndent(_ slice: NSMutableAttributedString) {
        guard slice.length > 0 else { return }
        let ns = slice.string as NSString
        let firstParaEnd = ns.range(of: "\n").location
        let range = NSRange(location: 0,
                            length: firstParaEnd == NSNotFound ? slice.length : firstParaEnd)
        guard range.length > 0,
              let style = slice.attribute(.paragraphStyle, at: 0,
                                          effectiveRange: nil) as? NSParagraphStyle
        else { return }
        let copy = style.mutableCopy() as! NSMutableParagraphStyle
        copy.firstLineHeadIndent = 0
        copy.paragraphSpacingBefore = 0
        slice.addAttribute(.paragraphStyle, value: copy, range: range)
    }

    /// 去掉页首/页尾的分隔线段和多余换行（分隔线不该孤零零挂在页边）
    private static func trimEdgeDecorations(_ slice: NSMutableAttributedString) {
        func firstParagraphRange() -> NSRange {
            let ns = slice.string as NSString
            let nl = ns.range(of: "\n").location
            return NSRange(location: 0,
                           length: nl == NSNotFound ? slice.length : nl + 1)
        }
        func lastParagraphRange() -> NSRange {
            let ns = slice.string as NSString
            var end = slice.length
            if end > 0, ns.substring(with: NSRange(location: end - 1, length: 1)) == "\n" {
                end -= 1
            }
            guard end > 0 else { return NSRange(location: 0, length: slice.length) }
            let head = ns.substring(to: end) as NSString
            let nl = head.range(of: "\n", options: .backwards).location
            let start = nl == NSNotFound ? 0 : nl + 1
            return NSRange(location: start, length: slice.length - start)
        }
        var guardCount = 0
        while slice.length > 0, guardCount < 4 {
            guardCount += 1
            let range = firstParagraphRange()
            let isSeparator = slice.attribute(.readerSeparator, at: 0,
                                              effectiveRange: nil) != nil
            let text = (slice.string as NSString).substring(with: range)
            if isSeparator || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && slice.attribute(.readerSpacer, at: 0, effectiveRange: nil) == nil
                && slice.attribute(.readerTitle, at: 0, effectiveRange: nil) == nil {
                slice.deleteCharacters(in: range)
            } else {
                break
            }
        }
        guardCount = 0
        while slice.length > 0, guardCount < 4 {
            guardCount += 1
            let range = lastParagraphRange()
            guard range.location < slice.length else { break }
            let isSeparator = slice.attribute(.readerSeparator, at: range.location,
                                              effectiveRange: nil) != nil
            if isSeparator {
                slice.deleteCharacters(in: range)
            } else {
                break
            }
        }
    }

    private static func isOnlySpacer(_ slice: NSAttributedString) -> Bool {
        let text = slice.string.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(
                CharacterSet(charactersIn: "\u{200B}")))
        return text.isEmpty
    }

    // MARK: - 文本预处理（简繁 / 合并硬换行 / 智能分段）

    static func preprocess(_ text: String, layout: ReadLayoutConfig) -> String {
        var result = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // 换源后新源正文可能带整页 HTML/img 标签（规则没净化干净）：
        // 标签原样进 TextKit 会排成几百页乱码且分页极慢。剥标签、
        // <br>/<p> 转换行、图片占位；剥完为空且原文有图时给明确提示
        if result.contains("<") {
            result = stripHTML(result)
        }
        // 超长正文封顶（正常一章几千到几万字；几十万字多半是
        // nextContentUrl 串了整本书或规则抓了整页），防分页卡死
        let maxLength = 200_000
        if result.count > maxLength {
            result = String(result.prefix(maxLength))
                + "\n（本章内容过长，已截断显示；可换源重试）"
        }

        // 简繁转换（系统 CFStringTransform）
        switch layout.scriptConversion {
        case .original:
            break
        case .simplified:
            result = convertScript(result, transform: "Hant-Hans")
        case .traditional:
            result = convertScript(result, transform: "Hans-Hant")
        }

        if layout.mergeHardBreaks {
            result = mergeHardBreaks(result, targetLength: layout.mergeTargetLength)
        }
        if layout.smartSegment {
            result = smartSegment(result)
        }

        // 压缩连续空行（单次正则，旧版 while+全串替换长文 O(n²)）、
        // 去首尾空白
        if let regex = try? NSRegularExpression(pattern: "\n{3,}") {
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: "\n\n")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 剥 HTML：块级标签转换行、img 占位、其余标签删除、实体解码。
    /// 只在正文含 "<" 时走，正则均为线性扫描。
    private static func stripHTML(_ text: String) -> String {
        var result = text
        func replace(_ pattern: String, _ template: String) {
            guard let regex = try? NSRegularExpression(
                pattern: pattern, options: [.caseInsensitive]) else { return }
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: template)
        }
        let hadImage = result.lowercased().contains("<img")
        replace(#"<script[\s\S]*?</script>"#, "")
        replace(#"<style[\s\S]*?</style>"#, "")
        replace(#"<br\s*/?>"#, "\n")
        replace(#"</(p|div|li|h[1-6]|tr|section|article)>"#, "\n")
        replace(#"<img[^>]*>"#, "[图片]")
        replace(#"<[^>]+>"#, "")
        result = result
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
        if result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || result.trimmingCharacters(in: .whitespacesAndNewlines) == "[图片]" {
            return hadImage
                ? "本章为图片内容，文本阅读器无法显示。请返回用漫画方式打开，或换源重试。"
                : result
        }
        return result
    }

    private static func convertScript(_ text: String, transform: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, transform as CFString, false)
        return mutable as String
    }

    /// 合并硬换行：把被硬换行切碎的短行拼回段落，
    /// 攒够目标段长且行尾是句末标点才断段；空行始终断段。
    private static func mergeHardBreaks(_ text: String, targetLength: Int) -> String {
        let sentenceEnders: Set<Character> = ["。", "！", "？", "…", "」", "』", "”", "’", ".", "!", "?"]
        var paragraphs: [String] = []
        var buffer = ""
        // buffer.count 是 O(n) 字素计数，每行都查会让长章 O(n²)
        // （换源后超长无换行正文卡「分页中」主因之一），增量维护
        var bufferCount = 0
        func flush() {
            let trimmed = buffer.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { paragraphs.append(trimmed) }
            buffer = ""
            bufferCount = 0
        }
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
                continue
            }
            if buffer.isEmpty {
                buffer = line
                bufferCount = line.count
            } else {
                // 中英文之间补空格，纯中文直接拼
                let needSpace = buffer.last.map { $0.isASCII && $0.isLetter } == true
                    && line.first.map { $0.isASCII && $0.isLetter } == true
                buffer += (needSpace ? " " : "") + line
                bufferCount += line.count + (needSpace ? 1 : 0)
            }
            let endsSentence = buffer.last.map { sentenceEnders.contains($0) } == true
            if bufferCount >= targetLength && endsSentence {
                flush()
            }
        }
        flush()
        return paragraphs.joined(separator: "\n")
    }

    /// 智能分段：过长段落按句末标点切成约 120~180 字一段；
    /// 整章几乎没有分段时同样生效（单段超长会被切开）。
    private static func smartSegment(_ text: String) -> String {
        let maxParagraph = 240
        let target = 150
        var output: [String] = []
        for rawParagraph in text.components(separatedBy: "\n") {
            let paragraph = rawParagraph.trimmingCharacters(in: .whitespaces)
            if paragraph.isEmpty { continue }
            guard paragraph.count > maxParagraph else {
                output.append(paragraph)
                continue
            }
            var chunk = ""
            // chunk.count 每字查一次是 O(n²)，增量计数
            var chunkCount = 0
            var index = paragraph.startIndex
            while index < paragraph.endIndex {
                let char = paragraph[index]
                chunk.append(char)
                chunkCount += 1
                let next = paragraph.index(after: index)
                let isSentenceEnd = "。！？…".contains(char)
                // 句末标点后跟右引号/右括号时连它们一起收尾
                let nextIsCloser = next < paragraph.endIndex
                    && "」』”’）】".contains(paragraph[next])
                // 无句末标点的超长段（URL/图片标签串）硬切，防单段
                // 几万字进 TextKit 一行排不完
                if (chunkCount >= target && isSentenceEnd && !nextIsCloser)
                    || chunkCount >= maxParagraph * 2 {
                    output.append(chunk)
                    chunk = ""
                    chunkCount = 0
                }
                index = next
            }
            if !chunk.isEmpty {
                // 尾巴太短就并回上一段，避免孤段
                if chunkCount < 40, let last = output.last, last.count < maxParagraph {
                    output[output.count - 1] = last + chunk
                } else {
                    output.append(chunk)
                }
            }
        }
        return output.joined(separator: "\n")
    }
}

extension ReaderTitleAlignment {
    var nsAlignment: NSTextAlignment {
        switch self {
        case .center: return .center
        case .left: return .left
        case .right: return .right
        }
    }
}

extension ReaderTextAlignment {
    var nsAlignment: NSTextAlignment {
        switch self {
        case .justified: return .justified
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }
}

// MARK: - 分页缓存

final class PageSplitCache {
    static let shared = PageSplitCache()

    private struct CacheKey: Hashable {
        let textHash: Int
        let titleHash: Int
        let configHash: Int
    }

    private var cache: [CacheKey: PageSplitResult] = [:]
    private let queue = DispatchQueue(label: "com.legado.pagesplit.cache",
                                      attributes: .concurrent)
    private let maxCacheCount = 6

    private init() {}

    func getOrSplit(text: String, title: String?, config: PageConfig) -> PageSplitResult {
        let key = CacheKey(textHash: text.hashValue,
                           titleHash: (title ?? "").hashValue,
                           configHash: configHashValue(config))
        var cached: PageSplitResult?
        queue.sync { cached = cache[key] }
        if let result = cached { return result }

        let result = PageSplitter.split(text: text, title: title, config: config)
        queue.async(flags: .barrier) { [weak self] in
            guard let self else { return }
            if self.cache.count >= self.maxCacheCount { self.cache.removeAll() }
            self.cache[key] = result
        }
        return result
    }

    func invalidate() {
        queue.async(flags: .barrier) { [weak self] in self?.cache.removeAll() }
    }

    private func configHashValue(_ config: PageConfig) -> Int {
        var hasher = Hasher()
        let layout = config.layout
        // 只 hash 影响排版的字段（主题色影响分隔线颜色，也算）
        hasher.combine(layout.fontSize)
        hasher.combine(layout.fontFamily)
        hasher.combine(layout.fontWeight.rawValue)
        hasher.combine(layout.letterSpacing)
        hasher.combine(layout.lineSpacing)
        hasher.combine(layout.paragraphSpacing)
        hasher.combine(layout.justifyPageBottom)
        hasher.combine(layout.firstLineIndentChars)
        hasher.combine(layout.scriptConversion.rawValue)
        hasher.combine(layout.textAlignment.rawValue)
        hasher.combine(layout.paragraphSeparatorLines)
        hasher.combine(layout.smartSegment)
        hasher.combine(layout.mergeHardBreaks)
        hasher.combine(layout.mergeTargetLength)
        hasher.combine(layout.punctuationKinsoku)
        hasher.combine(layout.marginTop)
        hasher.combine(layout.marginBottom)
        hasher.combine(layout.marginLeft)
        hasher.combine(layout.marginRight)
        hasher.combine(layout.titleAlignment.rawValue)
        hasher.combine(layout.titleFontScale)
        hasher.combine(layout.titleBottomSpacing)
        hasher.combine(layout.chapterBeforeSpacing)
        hasher.combine(layout.chapterAfterSpacing)
        hasher.combine(layout.effectiveTextHex)
        hasher.combine(config.containerSize.width)
        hasher.combine(config.containerSize.height)
        return hasher.finalize()
    }
}
