# Noted

Mac、iPhone 和 iPad 上的笔记应用。

- 只使用纯 md 文件
- 纯本地软件，同步不使用 iCloud
- Rust 核心

## 功能简介

- 标题、列表、折叠、引用、表格、代码、公式、Mermaid 图表、白板、图片和附件
- 文件夹、标签、收藏、全文搜索、历史版本、回收站
- 导入 Markdown，导出 Markdown、TextBundle、HTML 或 PDF

## 构建

需要 macOS 15 以上、Xcode、Rust 和 XcodeGen。

```bash
rustup target add aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim
./scripts/build-core.sh
./scripts/build-apps.sh
```
