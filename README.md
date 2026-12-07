# TokenAtlas

**TokenAtlas 把你用过的 AI 工具画进一张使用长报。** 不论你常用 Claude、Gemini、Codex，还是在几个订阅之间轮换，都可以在 Mac 副屏看当天的 Token 和剩余额度，在 iPhone 小组件接着看。点一次「保存长报」，就能把这段使用历史存进相册。

[![TokenAtlas 1.12 的 AI 使用长报封面，点击查看完整示例](docs/images/tokenatlas-overview-cover-v1.12.png)](docs/images/tokenatlas-overview-demo.png)

[查看完整长图](docs/images/tokenatlas-overview-demo.png) · [复制长报文案模板](docs/usage-report-template.md) · [在自己的设备上运行](#在自己的设备上运行)

## 一张图读懂你的 AI 使用习惯

- **用量是怎么积起来的？** 沿着累计曲线看第一次跨过里程碑的日期，也能看到各来源分别贡献了多少 Token。
- **哪款模型用得最重，哪款用得最久？** 在这份虚构样张里，GPT 6.2 Sol 用了 86.01 亿 Token，累计第一。Gemini 4 Neon 在 157 个不同日期出现，使用天数第一。一天里从两个来源用同一模型，只算一个活跃日。
- **哪一天创了纪录？** 全部来源加起来的单日高峰、单个模型的单日纪录各有日期。最长连续使用、活跃日中位数、近七天变化和缓存读取占比也列在同一张图里。

Mac 主窗口和副屏卡片点 **「保存长报」**，iPhone App 点 **「保存 AI 使用长报」**，即可在本机生成一张 1080 × 4800 的 PNG。图底附项目地址和二维码。首次存入相册时，系统会请求添加照片的权限。菜单里还可以导出到文件，或选择十款单项图。首页所有示例均使用虚构数据。

<details>
<summary>展开完整分享样张</summary>

<a href="docs/images/tokenatlas-overview-demo.png"><img src="docs/images/tokenatlas-overview-demo.png" width="360" alt="AI 使用长报，从累计曲线到模型偏好、连续使用和项目二维码"></a>

</details>

## 在桌面上看今天

![Mac 副屏用量面板，含多账号额度、七档热力图、近十四天趋势和来源占比](docs/images/dashboard-demo.png)

示例日合计用了 8420 万 Token，Codex 占 56%，Anti-Gravity 占 32%，Cursor 占 12%。左侧的 235% 是三个 Codex 账号剩余额度之和，每个账号满额计 100%。

| 你想知道 | 在哪里看 |
| --- | --- |
| 哪天用得最猛？ | 在 Mac 的 26 周热力图点选日期，查看当日汇总、近 14 天柱状图和来源占比。固定色阶从粗糙、普通、优秀、精良、史诗、传说到神话。图例列出每档 Token 门槛，日期按 UTC+8 统计。 |
| 哪个模型用了最多 Token？ | 在 Mac 主窗口或副屏卡片将鼠标移到来源扇区，查看该来源的模型名称与 Token 数。来源占比和模型占比都以当天所有来源的 Token 总和为分母。原生 Mac 小组件可点选来源查看明细。左侧圆环显示账号剩余百分比，悬停可看每个账号的额度窗口与重置时间。 |
| 怎么把常看的额度放在前面？ | 在 Mac 主窗口或副屏卡片里上下拖动左侧额度圆环，顺序会自动保存。也可以右键置顶、置底或恢复默认顺序。Devin 默认排在最后。 |
| 三个 Codex 账号怎么区分？ | 一个账号用整圈，两个各占半圈，三个各占 120°。设置中还能切换同心圆或横条，并用金色标记区分套餐。 |
| 出门以后怎么看？ | iPhone 提供小号和大号小组件。Mac 每小时发布快照，保留最近两份。手机可手动更新，小组件的实际刷新时间由 iOS 安排。 |

七档从 100 万、500 万、1000 万、5000 万、1 亿、5 亿、10 亿 Token 起算，依次为灰、白、绿、蓝、紫、橙、红。深灰表示当天用量为 0，浅一档的灰色表示已有记录、尚未达到 100 万。彩色色块的饱和度取原色的 75%，不透明度为 70%。

## 接入你的 Agent

Mac 后台约每分钟读取一次本机用量。打开 **「数据来源」**，即使刚换过订阅，也能从三组记录认出最近用过什么。

| 设置中的分组 | 判定依据 |
| --- | --- |
| 近30天使用过 | 从今天往前数 30 个自然日，含今天，按 UTC+8 计算。有正数 Token 或可核实的本地交互日期，就能看到最后使用日。 |
| 历史使用过 | 最近一次可核实的使用早于这个窗口。例如六周前最后用过 Cursor，换到 Claude 后，以前的 Cursor 用量仍计入历史累计。 |
| 已检测到，暂无使用记录 | 找到了客户端、数据目录或额度样本，但尚无可核实的使用日期。正在运行的受支持 Mac 图形客户端会另标「客户端已打开」。 |

每天的图和历史累计都只加已计量的 Token。只有日期的交互可以更新「最后使用」，有效余额可以点亮额度环。展开「可接入的来源」可查看其他支持的工具。Codex 在「多账号…」中添加独立目录，其他来源在「数据位置…」中添加目录或文件。

| 来源 | TokenAtlas 可以读取什么 |
| --- | --- |
| Codex | 本机会话、归档和有精确用量的桌面活动。独立的 `CODEX_HOME` 可单独添加。GPT Work 云端会话只有活动记录时，卡片提示「GPT Work 用量未计入」。 |
| Anti-Gravity | App、CLI 会话及本机已有的日报。它调用的 Gemini 模型归在 Anti-Gravity 名下。 |
| Claude Code、Gemini CLI | 各自保存在本机的会话用量，分别计入 Claude、Gemini，支持默认位置和自选的项目目录。 |
| Cursor | 本地有计量的请求，或官方用量 CSV。有导出的日期优先采用导出值，其他日期保留本地用量。 |
| Devin、DeepSeek 及其他预留来源 | 有效的本地额度记录，或通过提供方 JSON 导入的用量和余额。金额、积分和 Token 分别按原单位展示。 |

本地记录和你添加的目录路径保留在 Mac。iPhone 通过自己的 iCloud 接收汇总快照，其中包含会话排行前五的标题、ID 和 Token 数。分享长报展示汇总统计；自托管排行榜需单独加入。[来源目录、提供方 JSON 与导入示例](work/src/Provider-API.md)

## 在自己的设备上运行

Mac 版需要 macOS 14+、完整 Xcode、Python 3 和 libzstd。iPhone 小组件需要 iOS 17+。以下命令从仓库根目录运行。

**只用 Mac**，两条命令即可构建。

```sh
brew install zstd
python3 work/deploy.py
```

把生成的 `work/build/Agent用量.app` 拖到「应用程序」并打开，在「数据来源」查看采集结果或添加自定义记录目录。已有 libzstd 时可以用 `ZSTD_LIBRARY` 指定其路径。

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
python3 work/verify_source_discovery.py
python3 work/verify_local_usage.py
python3 work/verify_native_paths.py
python3 work/verify_retained_usage.py
python3 work/verify_accounts.py
python3 work/verify_codex_activity.py
python3 work/verify_codex_desktop_usage.py
python3 work/verify_work_coverage.py
```

以上检查使用临时生成的数据。`verify_source_discovery.py` 检查跨月更换订阅和 30 天窗口滚动。`verify_retained_usage.py` 检查数据库移除、日报更新和完整导出修正后的历史累计。海报计算也可独立验证。

```sh
swiftc -D POSTER_MATH_TEST work/phone/SharePosterData.swift work/verify_share_poster.swift -o /tmp/tokenatlas-verify-poster
/tmp/tokenatlas-verify-poster
```

## 许可证

TokenAtlas 的项目代码采用 [MIT 许可证](LICENSE)。使用或分发时请保留版权和许可声明。第三方图标和 Zstandard 保留各自的许可。[图标许可](work/src/marks/LICENSE.txt) · [Zstandard 许可](work/third-party/Zstandard-LICENSE.txt)
