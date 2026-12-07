![TokenAtlas，适用于 Mac 和 iPhone 的 Agent 用量看板](docs/images/tokenatlas-cover.jpg)

# 今天谁在烧 Token？

上午让 Codex 改代码，下午让 Anti-Gravity 跑任务。到了晚上，你还能说出哪个模型用得最多、哪个账号的额度快见底了吗？

**TokenAtlas** 把这些数字放在 Mac 副屏上。热力图每一格都是一天，点开就能看到当天各来源和模型用了多少 Token。离开电脑，iPhone 主屏上的小组件还能看到 Mac 最近发来的快照。

![Mac 桌面看板的模拟数据示例：左侧为多账号额度，中央是 26 周热力图，下方为 14 日趋势与模型来源占比](docs/images/dashboard-demo.png)

*图中全部为虚构数据。示例日用了 8420 万 Token，Codex 占 56%，Anti-Gravity 占 32%，Cursor 占 12%。左侧 Codex 的 235% 是三个账号剩余额度之和，每个账号满额计 100%。*

## 看板怎么读

| 你想知道 | 在哪里看 |
| --- | --- |
| 哪天用得最猛？ | 在 Mac 的 26 周热力图点选日期，查看当日汇总、近 14 天柱状图和来源占比。固定色阶从粗糙、普通、优秀、精良、史诗、传说到神话。图例列出每档 Token 门槛，日期按 UTC+8 统计。 |
| 哪个模型用了最多 Token？ | 在 Mac 主窗口或副屏卡片将鼠标移到来源扇区，查看该来源的模型名称与 Token 数。来源占比和模型占比都以当天所有来源的 Token 总和为分母。原生 Mac 小组件可点选来源查看明细。左侧圆环显示账号剩余百分比，悬停可看每个账号的额度窗口与重置时间。 |
| 怎么把常看的额度放在前面？ | 在 Mac 主窗口或副屏卡片里上下拖动左侧额度圆环，顺序会自动保存。也可以右键置顶、置底或恢复默认顺序。Devin 默认排在最后。 |
| 三个 Codex 账号怎么区分？ | 一个账号用整圈，两个各占半圈，三个各占 120°。设置中还能切换同心圆或横条，并用金色标记区分套餐。 |
| 出门以后怎么看？ | iPhone 提供小号和大号小组件。Mac 每小时发布快照，保留最近两份。手机可手动更新，小组件的实际刷新时间由 iOS 安排。 |

七档从 100 万、500 万、1000 万、5000 万、1 亿、5 亿、10 亿 Token 起算，依次为灰、白、绿、蓝、紫、橙、红。深灰表示当天用量为 0，浅一档的灰色表示已有记录、尚未达到 100 万。彩色色块的饱和度取原色的 75%，不透明度为 70%。

## 把用量做成海报

在 Mac 主窗口或副屏卡片点「保存长报」，在 iPhone App 点「保存 AI 使用长报」，即可将一张完整的 PNG 长图存入相册。长报汇总记录跨度、累计 Token、模型使用频率和用量峰值等统计。第一次保存时，系统会请求添加照片的权限。旁边的菜单可将长报存到文件，也可以单独导出某款单页海报，或一次保存全部十张单页。

[查看虚构数据生成的完整长报](docs/images/tokenatlas-overview-demo.png) · [复制长报文案模板，生成自己的样张](docs/usage-report-template.md)

<p><img src="docs/images/tokenatlas-poster-demo.png" width="320" alt="由虚构用量生成的用量年历海报，带有稀有度图例和项目二维码"></p>

十款单页模板涵盖累计里程、用量年历、最常用模型、来源占比、单日战报、当日模型、用量高峰、双周对比、连续使用和 Token 构成。示例图仅使用虚构数据。分享图只呈现统计量、日期、识别出的公开模型与来源名，以及指向项目仓库的二维码。会话标题、账号标识、私有模型别名和本机路径会被排除。

## 接入你的 Agent

Mac 后台约每分钟读取本机记录。Codex 汇总本地会话、归档及具有精确计数的桌面活动，按请求或会话去重。工作模式的云端会话若只提供活动日期，看板会提示「GPT Work 用量未计入」，其 Token 数仍待来源提供。Anti-Gravity 汇总本机 App、CLI 及已有日报。Cursor 支持官方用量 CSV。DeepSeek、Devin 等可以通过 JSON 提供已有的用量或余额；有数据的来源才会显示。金额、积分和 Token 各自保留原单位。

完整会话留在 Mac。iPhone 通过自己的 iCloud 云盘接收用量摘要，摘要包含会话排行前五的标题、ID 和 Token 数。想和朋友比一比，可以自托管每日排行榜，每个人在设置中主动加入。[提供方接口、导入示例与排行榜部署](work/src/Provider-API.md)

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
python3 work/verify_codex_activity.py
python3 work/verify_codex_desktop_usage.py
python3 work/verify_work_coverage.py
```

以上检查使用临时生成的数据。海报计算也可独立验证。

```sh
swiftc -D POSTER_MATH_TEST work/phone/SharePosterData.swift work/verify_share_poster.swift -o /tmp/tokenatlas-verify-poster
/tmp/tokenatlas-verify-poster
```

## 许可证

TokenAtlas 的项目代码采用 [MIT 许可证](LICENSE)。使用或分发时请保留版权和许可声明。第三方图标和 Zstandard 保留各自的许可。[图标许可](work/src/marks/LICENSE.txt) · [Zstandard 许可](work/third-party/Zstandard-LICENSE.txt)
