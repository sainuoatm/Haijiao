# 海角 iOS 版

JSBox 版海角社区客户端的 SwiftUI 原生重写，功能对齐：首页（热帖/新闻/关注/原创/推荐）、帖子详情（图片解码、引用帖、视频播放、收藏）、搜索、收藏、关注列表、用户主页、设置登录。

账号密码在 App 设置页填写登录，token 存 Keychain。收藏夹 folderId 与视频 PID 在设置页配置（与 JSBox 版一致）。

构建：GitHub Actions 未签名 IPA，SideStore/LC 签名安装。

视频播放：加密 HLS 经 AVAssetResourceLoaderDelegate 拦截 key 请求，
按假 key 与同名 .jpg 的 base64 pad 循环 XOR 还原真 key 后播放。
