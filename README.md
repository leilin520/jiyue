# 己阅 v2（jiyue）Gnoix 插件

基于 Aminark/legado-ios（commit 72126b6，GPL-3.0）二创，非官方版。源码与许可证随包分发（Licenses/）。

- 顶栏：头像最左 + 书架/发现/订阅分段胶囊 + 功能菜单（设置/自定义背景）；书架自带右上角搜索与整理菜单。
- 书架自定义背景：功能菜单「自定义背景」选图/清除，纯背景层+半透明罩，图片存插件目录。
- 阅读自定义背景：上游已有（阅读设置里日/夜背景图片槽位），图片存插件目录。
- 存储全部在 Gnoix 插件目录（SQLite），书源不进 UserDefaults。
- SwiftSoup/Kanna/ZIPFoundation 源码并入本体，避免与其他插件重复类闪退。
- 第一版占位：EPUB 原书排版（Readium 未打包，文字模式可读）、离线 MeloTTS（引擎未打包，系统/在线 TTS 可用）。
- 兼容安卓阅读备份导入；搜索同书聚合上游已有。

构建：GitHub Actions macos-15 + xcodegen，-scheme Jiyue，产物 jiyue.gnoixplugin.zip。
整包覆盖上传仓库（新增 Modules/ 等目录，单文件替换不够，别漏 .github）。
