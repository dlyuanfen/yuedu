# 阅读 Gnoix 插件

基于 [rottenpen/ios-novel](https://github.com/rottenpen/ios-novel)「半页」（上游 commit b9cae0f）改的 Gnoix 插件：JSON 书源导入、多源搜索、书架、翻页阅读、离线缓存，另加本地 TXT/EPUB 导入与系统 TTS 听书。界面按书架/发现分段 + 小房子胶囊导航。

## 书源（永久链接）

364 个书源，复制下面链接在阅读里导入，链接永久有效、不会过期：

```
https://raw.githubusercontent.com/dlyuanfen/yuedu/main/book-sources.json
```

许可证：GPL-3.0（见 Resources/Licenses），改版同协议开源。

构建：GitHub Actions（macos-15）自动构建，产物 artifact `banye-gnoixplugin` 与 `yuedu-ipa`（1.5.7，分页铺满+页脚内缩）。

<!-- retrigger 1.5.7 runner capacity 2 -->

## 1.6.11 更新

- 界面质感升级（第一批）：书架封面圆角与柔和投影、已读进度胶囊；阅读页底栏五键改为毛玻璃悬浮胶囊；应用图标换为 3D 软陶风格。白底、整页翻页、搜索弹出下拉关闭与既有设置保持不变。

## 1.6.10 更新

- 修复 Edge 在线语音听书请求失败：微软已将 Sec-MS-GEC 校验升级至 v2 格式，旧版 token 被服务端拒绝（403），现已按新格式生成校验 token 并补齐请求头，恢复合成。


## 1.6.9 更新

- 新增 Edge 在线语音听书（微软神经网络语音，免费无需 Key，六位发音人可选）。
- 新增自动换源：当前书源章节加载失败或为空时，自动切换至其他同名书源继续阅读（可在阅读设置中关闭）。
- 新增听书定时关闭（15/30/45/60/90 分钟）。
- 章节预加载扩至后续三章，连续翻章直接命中缓存。
- 书源测速排序：搜索与换源时按书源响应耗时排序，响应较快的书源优先，并显示耗时。

