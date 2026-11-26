# 项目规则

## 自拍提词器

以下规则适用于 GitHub 私有仓库 lynliu1982-oss/selfie-prompt 及其相关任务。

- 只在 Codex Cloud 或已连接该仓库的云端工作环境中读取、修改和验证项目代码。在 Windows 或 Mac 本地会话中收到该项目的任务时，不创建或修改本地 checkout、工作副本或补丁，不在本地运行测试、构建或签名。
- GitHub 仓库和 Actions 操作走 GitHub API。iOS 由 GitHub Actions 云 Mac 编译和签名，使用当前云构建分支 codex/ios-cloud-build。
- 真机测试使用云端生成并签名的 Ad Hoc IPA，生成可在电脑屏幕展示的安装二维码，供已登记的 iPhone 扫码安装。以手机实际安装和启动结果为真机验证依据。
- 当前会话无法使用云环境或访问 GitHub API 时，说明具体阻塞，暂停该项目的代码和构建操作，等待可用的云端环境。
