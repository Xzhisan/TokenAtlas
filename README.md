![TokenAtlas，适用于 Mac 和 iPhone 的 Agent 用量看板](docs/images/tokenatlas-cover.jpg)

# 今天谁在烧 Token？

上午让 Codex 改代码，下午让 Anti-Gravity 跑任务。到了晚上，你还能说出哪个模型用得最多、哪个账号的额度快见底了吗？

**TokenAtlas** 把这些数字放在 Mac 副屏上。热力图每一格都是一天，点开就能看到当天各来源和模型用了多少 Token。离开电脑，iPhone 主屏上的小组件还能看到 Mac 最近发来的快照。

![Mac 桌面看板的模拟数据示例：左侧为多账号额度，中央是 26 周热力图，下方为 14 日趋势与模型来源占比](docs/images/dashboard-demo.png)

*图中全部为虚构数据。示例日用了 184.2 万 Token，Codex 占 56%，Anti-Gravity 占 32%，Cursor 占 12%。左侧 Codex 的 235% 是三个账号剩余额度之和，每个账号满额计 100%。*

## 看板怎么读

| 你想知道 | 在哪里看 |
| --- | --- |
| 哪天用得最猛？ | 在 Mac 的 26 周热力图选一天，查看当日汇总、近 14 天柱状图和所选日的来源占比。日期按 UTC+8 统计。 |
| 哪个模型用了最多 Token？ | 打开「来源与模型占比」查看各模型的 Token 数。左侧圆环显示账号剩余百分比，悬停可看每个账号的额度窗口与重置时间。 |
| 三个 Codex 账号怎么区分？ | 一个账号用整圈，两个各占半圈，三个各占 120°。设置中还能切换同心圆或横条，并用金色标记区分套餐。 |
| 出门以后怎么看？ | iPhone 提供小号和大号小组件。Mac 每小时发布快照，保留最近两份。手机可手动更新，小组件的实际刷新时间由 iOS 安排。 |

## 接入你的 Agent

Codex 和 Anti-Gravity 从本机记录统计 Token。Cursor 支持官方用量 CSV。DeepSeek、Devin 等可以通过 JSON 提供已有的用量或余额；有数据的来源才会显示。金额、积分和 Token 各自保留原单位。

原始会话留在 Mac，iPhone 通过自己的 iCloud 云盘接收统计快照。想和朋友比一比，可以自托管每日排行榜，每个人在设置中主动加入。[提供方接口、导入示例与排行榜部署](work/src/Provider-API.md)

## 在自己的设备上运行

Mac 版需要 macOS 14+、完整 Xcode、Python 3 和 libzstd。iPhone 小组件需要 iOS 17+。以下命令从仓库根目录运行。

**只用 Mac**，两条命令即可构建。

```sh
brew install zstd
python3 work/deploy.py
```

把生成的 `work/build/Agent用量.app` 拖到「应用程序」并打开，在「数据来源」选择要统计的本机记录。已有 libzstd 时可以用 `ZSTD_LIBRARY` 指定其路径。

**Mac 与 iPhone 一起用**，先在自己的 Apple 开发者团队中配置 App Group 与 iCloud Documents 容器，然后用同一组标识构建两端。将下面的示例前缀替换为自己的标识。

```sh
export TOKENATLAS_BUNDLE_PREFIX=com.yourname.TokenAtlas
export TOKENATLAS_APP_GROUP=group.com.yourname.TokenAtlas.phone
export TOKENATLAS_ICLOUD_CONTAINER=iCloud.com.yourname.TokenAtlas
python3 work/deploy.py
python3 work/make_phone_project.py
open work/phone/AgentUsagePhone.xcodeproj
```

1. 安装并打开这次构建的 Mac App。若之前装过默认配置的版本，请用新包替换并重新打开。
2. 在 Xcode 中为主 App 和 Widget 选择自己的团队，选中 `AgentUsagePhone` 方案和目标 iPhone，运行。
3. 两台设备登录同一 iCloud 云盘账号。Mac 发出第一份快照后，打开手机 App 即可读取。长按 iPhone 主屏幕，在小组件图库搜索「Agent 用量」。

## 开发与验证

```sh
python3 work/verify.py
python3 work/verify_accounts.py
```

测试使用临时生成的数据。

## 许可证

TokenAtlas 的项目代码采用 [MIT 许可证](LICENSE)。使用或分发时请保留版权和许可声明。第三方图标和 Zstandard 保留各自的许可。[图标许可](work/src/marks/LICENSE.txt) · [Zstandard 许可](work/third-party/Zstandard-LICENSE.txt)
