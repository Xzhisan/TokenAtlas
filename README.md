# TokenAtlas · Agent 用量

在 Mac 上汇总 Codex 和 Anti-Gravity 的本机 Token 记录，把各来源的累计用量、模型占比和剩余额度显示在桌面卡片上。iPhone 通过 iCloud 读取 Mac 生成的快照，提供小号和大号主屏小组件。

## 看板

- Mac 提供按日热力图、柱状图、当日汇总和累计 Token。选中日期后可以查看来源和模型占比。
- Codex 每个有效账号按 100% 计。可选分段圆弧、同心圆或横条，悬停查看单账号额度和重置时间。套餐标记可手动设置。
- Cursor 支持导入用量 CSV。Devin、DeepSeek 等可通过提供方接口接入，读到数据后才显示。
- Mac 每小时发布快照，保留当前和上一份。iPhone 可以手动更新，小组件每小时向 iOS 请求刷新。
- 排行榜支持自托管，用户在设置里选择加入后才会上报。接口格式、导入说明和服务启动方法见[提供方接口](work/src/Provider-API.md)。

## 构建 Mac 版

需要 macOS 14 或以上、完整 Xcode、Python 3 和 libzstd。安装 Homebrew 的用户可以用以下命令构建。

```sh
brew install zstd
python3 work/deploy.py
```

将生成的 `work/build/Agent用量.app` 拖到「应用程序」后打开。在「数据来源」中确认要读取的本机记录。若使用自行安装的 libzstd，可用 `ZSTD_LIBRARY` 指定其路径。

## 构建 iPhone 版

Mac 和 iPhone 需要使用同一个 iCloud 云盘账号及同一组应用标识。真机安装前，请在自己的 Apple 开发者团队中配置 App Group 和 iCloud Documents 容器。以下命令中的 `com.yourname.TokenAtlas` 是示例，请替换成自己的标识。

```sh
export TOKENATLAS_BUNDLE_PREFIX=com.yourname.TokenAtlas
export TOKENATLAS_APP_GROUP=group.com.yourname.TokenAtlas.phone
export TOKENATLAS_ICLOUD_CONTAINER=iCloud.com.yourname.TokenAtlas
python3 work/deploy.py
python3 work/make_phone_project.py
open work/phone/AgentUsagePhone.xcodeproj
```

在 Xcode 中为主 App 和 Widget 选择自己的签名团队，选择 `AgentUsagePhone` 方案和目标 iPhone 后运行。首次打开会读取 Mac 发布的快照。长按 iPhone 主屏幕，在小组件图库搜索「Agent 用量」。

## 本地验证

```sh
python3 work/verify.py
python3 work/verify_accounts.py
```

以上回归使用临时生成的测试数据。第三方图标的授权见[图标许可证](work/src/marks/LICENSE.txt)，Zstandard 的授权见[依赖许可证](work/third-party/Zstandard-LICENSE.txt)。
