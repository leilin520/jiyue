// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  ImageModify.swift
//  MangaReader
//
//  Venera ImageLoadingConfig.modifyImage 的实现：
//  脚本字符串里定义 modifyImage(image) 函数，返回处理后的 Image。
//  Image API 与官方 init.js 一致：width / height / copyRange(x,y,w,h) /
//  copyAndRotate90() / fillImageAt(x,y,image) /
//  fillImageRangeAt(x,y,image,srcX,srcY,w,h) / Image.empty(w,h)。
//  坐标原点左上角，y 向下；empty 为透明黑；越界抛错（与官方 Dart 实现一致）。
//  典型用途：禁漫天堂把页面切成横条打乱顺序，脚本按条重组。
//

import Foundation
import JavaScriptCore
import UIKit

/// RGBA8888 像素缓冲（行优先，左上角原点）。
final class MangaTabRawImage {
    let width: Int
    let height: Int
    var pixels: [UInt8]   // RGBA，每像素 4 字节

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        self.pixels = [UInt8](repeating: 0, count: width * height * 4)
    }

    init?(uiImage: UIImage) {
        guard let cg = uiImage.cgImage else { return nil }
        let w = cg.width
        let h = cg.height
        guard w > 0, h > 0 else { return nil }
        width = w
        height = h
        pixels = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            // 不做翻转：CGBitmapContext 的内存首行就是图片顶行，
            // 与 uiImage() 里 CGImage 首行=顶行一致。
            // （v1.2.0 在这里 translate+scale(1,-1) 翻了一次，
            //   切条顺序对了但整页倒立。）
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if !ok { return nil }
    }

    func uiImage() -> UIImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(
                width: width, height: height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent
              ) else { return nil }
        return UIImage(cgImage: cg)
    }

    func copyRange(x: Int, y: Int, w: Int, h: Int) -> MangaTabRawImage? {
        guard x >= 0, y >= 0, w > 0, h > 0, x + w <= width, y + h <= height else { return nil }
        let out = MangaTabRawImage(width: w, height: h)
        for row in 0..<h {
            let srcStart = ((y + row) * width + x) * 4
            let dstStart = row * w * 4
            out.pixels.replaceSubrange(dstStart..<(dstStart + w * 4),
                                       with: pixels[srcStart..<(srcStart + w * 4)])
        }
        return out
    }

    func fillImageAt(x: Int, y: Int, image: MangaTabRawImage) -> Bool {
        fillImageRangeAt(x: x, y: y, image: image, srcX: 0, srcY: 0,
                         w: image.width, h: image.height)
    }

    func fillImageRangeAt(x: Int, y: Int, image: MangaTabRawImage,
                          srcX: Int, srcY: Int, w: Int, h: Int) -> Bool {
        guard x >= 0, y >= 0, srcX >= 0, srcY >= 0, w > 0, h > 0,
              x + w <= width, y + h <= height,
              srcX + w <= image.width, srcY + h <= image.height else { return false }
        for row in 0..<h {
            let srcStart = ((srcY + row) * image.width + srcX) * 4
            let dstStart = ((y + row) * width + x) * 4
            pixels.replaceSubrange(dstStart..<(dstStart + w * 4),
                                   with: image.pixels[srcStart..<(srcStart + w * 4)])
        }
        return true
    }

    /// 顺时针旋转 90 度（与官方 Dart 实现一致）。
    func copyAndRotate90() -> MangaTabRawImage {
        let out = MangaTabRawImage(width: height, height: width)
        for j in 0..<height {
            for i in 0..<width {
                let src = (j * width + i) * 4
                let dst = (i * height + (height - j - 1)) * 4
                out.pixels[dst] = pixels[src]
                out.pixels[dst + 1] = pixels[src + 1]
                out.pixels[dst + 2] = pixels[src + 2]
                out.pixels[dst + 3] = pixels[src + 3]
            }
        }
        return out
    }
}

enum MangaTabImageModifier {
    /// 在独立 JSContext 里执行 modifyImage 脚本。失败返回 nil（调用方用原图）。
    static func apply(script: String, to image: UIImage) -> UIImage? {
        guard let raw = MangaTabRawImage(uiImage: image) else { return nil }
        var registry: [Int: MangaTabRawImage] = [0: raw]
        var nextKey = 1
        guard let ctx = JSContext() else { return nil }

        let widthFn: @convention(block) (Int) -> Int = { key in registry[key]?.width ?? 0 }
        let heightFn: @convention(block) (Int) -> Int = { key in registry[key]?.height ?? 0 }
        let emptyFn: @convention(block) (Int, Int) -> Int = { w, h in
            guard w > 0, h > 0, w * h <= 100_000_000 else { return -1 }
            let key = nextKey
            nextKey += 1
            registry[key] = MangaTabRawImage(width: w, height: h)
            return key
        }
        let copyRangeFn: @convention(block) (Int, Int, Int, Int, Int) -> Int = { key, x, y, w, h in
            guard let src = registry[key], let out = src.copyRange(x: x, y: y, w: w, h: h) else { return -1 }
            let newKey = nextKey
            nextKey += 1
            registry[newKey] = out
            return newKey
        }
        let rotateFn: @convention(block) (Int) -> Int = { key in
            guard let src = registry[key] else { return -1 }
            let newKey = nextKey
            nextKey += 1
            registry[newKey] = src.copyAndRotate90()
            return newKey
        }
        let fillFn: @convention(block) (Int, Int, Int, Int) -> Bool = { key, x, y, imageKey in
            guard let dst = registry[key], let src = registry[imageKey] else { return false }
            return dst.fillImageAt(x: x, y: y, image: src)
        }
        let fillRangeFn: @convention(block) (Int, Int, Int, Int, Int, Int, Int, Int) -> Bool = {
            key, x, y, imageKey, srcX, srcY, w, h in
            guard let dst = registry[key], let src = registry[imageKey] else { return false }
            return dst.fillImageRangeAt(x: x, y: y, image: src, srcX: srcX, srcY: srcY, w: w, h: h)
        }
        ctx.setObject(widthFn, forKeyedSubscript: "__imgWidth" as NSString)
        ctx.setObject(heightFn, forKeyedSubscript: "__imgHeight" as NSString)
        ctx.setObject(emptyFn, forKeyedSubscript: "__imgEmpty" as NSString)
        ctx.setObject(copyRangeFn, forKeyedSubscript: "__imgCopyRange" as NSString)
        ctx.setObject(rotateFn, forKeyedSubscript: "__imgRotate90" as NSString)
        ctx.setObject(fillFn, forKeyedSubscript: "__imgFill" as NSString)
        ctx.setObject(fillRangeFn, forKeyedSubscript: "__imgFillRange" as NSString)

        ctx.evaluateScript(imageClassJS)
        if ctx.exception != nil { return nil }
        // 脚本可能用 function / let / const / var 定义 modifyImage，
        // 与脚本同一次求值里取出函数再调用（词法绑定，类似 ComicSource 实例化）。
        let wrapped = script + "\n;(function(){ var __img = new Image(0); var __res = modifyImage(__img); return __res && typeof __res.key === 'number' ? __res.key : -1; })();"
        guard let value = ctx.evaluateScript(wrapped), ctx.exception == nil else { return nil }
        let resultKey = Int(value.toInt32())
        guard resultKey >= 0, let result = registry[resultKey] else { return nil }
        return result.uiImage()
    }

    private static let imageClassJS = """
    class Image {
      constructor(key) { this.key = key; }
      get width() { return __imgWidth(this.key); }
      get height() { return __imgHeight(this.key); }
      copyRange(x, y, width, height) {
        var k = __imgCopyRange(this.key, x|0, y|0, width|0, height|0);
        return k < 0 ? null : new Image(k);
      }
      copyAndRotate90() {
        var k = __imgRotate90(this.key);
        return k < 0 ? null : new Image(k);
      }
      fillImageAt(x, y, image) {
        if (!__imgFill(this.key, x|0, y|0, image.key)) {
          throw new Error("fillImageAt out of bounds");
        }
      }
      fillImageRangeAt(x, y, image, srcX, srcY, width, height) {
        if (!__imgFillRange(this.key, x|0, y|0, image.key, srcX|0, srcY|0, width|0, height|0)) {
          throw new Error("fillImageRangeAt out of bounds");
        }
      }
      static empty(width, height) {
        var k = __imgEmpty(width|0, height|0);
        if (k < 0) throw new Error("Image.empty invalid size");
        return new Image(k);
      }
    }
    """
}
#endif // JIYUE_APP
