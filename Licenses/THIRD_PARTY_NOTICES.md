# 第三方许可

己阅 v3（jiyue）是基于 oilycn/legado-ios 二创的 Gnoix 插件，非官方版。上游作者 chrn11，项目仓库：<https://github.com/oilycn/legado-ios>，许可为 GNU General Public License v3（GPL-3.0）；本插件整体按 GPL-3.0 分发，完整文本见 [LICENSE-GPL-3.0.txt](LICENSE-GPL-3.0.txt)。分发编译产物时须同时提供对应源码与本许可说明。第三方材料保留其原版权与适用许可。

## oilycn/legado-ios（上游）

- 项目：<https://github.com/oilycn/legado-ios>，作者 chrn11。
- 许可：GPL-3.0，完整文本见 [LICENSE-GPL-3.0.txt](LICENSE-GPL-3.0.txt)；Legado 相关许可见 [Legado-LICENSE.txt](Legado-LICENSE.txt)。
- 材料：阅读器主体代码（书架、发现、订阅、搜索、阅读、听书、书源规则引擎等），经插件化改造后并入本插件 Sources/。

## 漫画 tab（仅 IPA 版，移植自漫画插件）

- 材料：己阅独立 App（IPA 版）底部「漫画」tab 的全部代码，位于 Sources/MangaTab/，移植自 lei 自有的 Gnoix 漫画插件（MangaReader，导入开源阅读 Legado 漫画源与 Venera 源）；类型统一加 MangaTab 前缀，SwiftSoup 复用己阅已并入的 VendorSwiftSoup，未重复引入。插件版不包含此目录（project.yml 插件 target excludes MangaTab/**，且文件内有 #if JIYUE_APP 条件编译）。
- 许可：与本项目整体一致，按 GPL-3.0 分发，完整文本见 [LICENSE-GPL-3.0.txt](LICENSE-GPL-3.0.txt)；分发 IPA 产物时须同时提供对应源码与本许可说明。Venera 源运行时按其公开 JS API 重新实现，未包含 Venera 本体代码。

## SwiftSoup（源码并入）

- 项目：<https://github.com/scinfu/SwiftSoup>。
- 用途：HTML 与 CSS 解析。源码并入本体（Sources/VendorSwiftSoup/），不静态链接，避免与宿主/其他插件重复 ObjC 类闪退。
- 许可：MIT，完整版权及许可见 [SwiftSoup-LICENSE.txt](SwiftSoup-LICENSE.txt)。

## Kanna（源码并入）

- 项目：<https://github.com/tid-kijyun/Kanna>。
- 用途：XPath 解析，底层用 iOS SDK 自带 libxml2。源码并入本体（Sources/VendorKanna/），不静态链接。
- 许可：MIT，完整版权及许可见 [Kanna-LICENSE.txt](Kanna-LICENSE.txt)。

## ZIPFoundation（源码并入）

- 项目：<https://github.com/weichsel/ZIPFoundation>。
- 用途：EPUB ZIP 容器读取等。源码并入本体（Sources/VendorZIPFoundation/），不静态链接。
- 许可：MIT，完整版权及许可见 [ZIPFoundation-LICENSE.txt](ZIPFoundation-LICENSE.txt)。

## Kingfisher（只链接，不引用符号）

- 项目：<https://github.com/onevcat/Kingfisher>（MIT）。
- 用途：仅为满足 GnoixPluginKit 契约而链接；插件代码不引用 Kingfisher 符号（宿主 PluginKit 未导出其符号，直接引用会导致 dlopen 失败）。

第三方材料继续遵循其各自许可。GPL 覆盖软件的使用和分发，不提供第三方网站、书籍、封面或服务的内容授权。
