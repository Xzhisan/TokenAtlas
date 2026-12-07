# 我的 AI 使用报告 · 长图文案模板

这是一张 1080 × 4800 的中文长图。读者沿着累计曲线，依次看到用量来源、模型偏好、单日纪录、使用习惯和近期变化。App 在本机用 Swift 计算指标并绘图。下面的文案骨架可单独复制，用来编辑标题、说明或分享配文。[查看虚构数据生成的样张](images/tokenatlas-overview-demo.png)

## 可复制的文案骨架

将花括号替换为同一份统计快照里的数值，按实际数据选择括号说明中的分支。对外分享时只保留填写后的正文。

```text
我的 AI 使用报告
{起始日期} — {快照日期} · {全部记录／已同步区间}

累计消耗 · Token
{累计用量，按万或亿展示}
{累计用量，完整整数} Token
从 {起始日期} 到今天，共记录 {自然日数} 天。
{里程碑日期}，累计首次达到 {里程碑用量} Token。

用量来自哪里
Codex 用了 {Codex 用量} Token，占{范围}用量的 {Codex 占比}。
{其他来源名} · {来源用量} Token（逐项填写）

模型偏好
累计用量最多的是 {用量冠军}，共 {模型 Token} Token。
使用天数最多的是 {频率冠军}，在 {模型活跃天数} 个不同日期出现过。
（两项由同一模型居首时合并）{模型名} 同时拿下两项第一，累计 {模型 Token} Token，活跃 {模型活跃天数} 天。

高峰时刻
{全来源峰值日期} 是用量最高的一天，共 {单日总峰值} Token。
{模型峰值日期}，{模型名} 创下单模型单日纪录，达到 {单模型日峰值} Token。
用量最高的 {N} 天，合计占区间用量的 {高峰占比}。

使用节奏
{连续起始日} 至 {连续结束日}，我连续使用了 {最长连续天数} 天。
截至快照当天，当前连续 {当前连续天数} 天。
{自然日数} 天里有 {活跃天数} 个活跃日，占 {活跃日占比}。
活跃日用量中位数为 {中位数} Token，平均为 {平均数} Token。

最近七天
近七天共 {近七天用量} Token，{与前七天的比较}。今天的用量截至快照时刻。
累计 Token 构成 · 普通输入 {占比}，缓存读取 {占比}，输出 {占比}，未分类 {占比}。

TokenAtlas · 本机已计量用量 · UTC+8
https://github.com/Xzhisan/TokenAtlas
（图底二维码使用同一地址）
```

## 填写口径

| 指标 | 计算和表达 |
| --- | --- |
| 累计与范围 | 累计大数取 `lifetime`。曲线和来源明细覆盖可逐日核实的 `coveredTotal`。仅在逐日明细覆盖全部累计时写「全部记录」和首次跨过里程碑的日期。仅有部分明细时标「已同步区间」，范围内的来源占比用区间总量作分母。 |
| 模型偏好 | 累计冠军按已识别模型的 Token 总数选取，频率冠军按有用量的不同日期数选取。同一模型在同一天经多个来源使用只算一天。自动审核、自动路由及未注明模型的 Token 保留在总账中，具体模型的排名只统计可识别型号。 |
| 峰值 | 全来源峰值是某日所有来源的总和。单模型日峰值先合并同日各来源的同一模型，再找到最大值。高峰占比取用量最高的至多五个活跃日之和除以区间总量。 |
| 活跃与连续 | 日期统一按 UTC+8，日用量大于零即算活跃。中位数与平均数只取活跃日。活跃率的分母是首个活跃日至快照日之间的自然日数，包含首尾。 |
| 七天比较 | 以快照日为末日，对比连续两个七天。两段明细都齐且前段大于零时计算变化率。前段为零时写「上个七天已记录 0 Token」，日期不齐时写「两段日期明细未齐」。 |
| 构成与缺口 | 普通输入、缓存读取、输出和未分类占比以累计 Token 为分母。有未计量活动时，页脚用「仅含已确认的 Token」。缺少依据的纪录写「暂无记录」。 |

## 生成示例

在有 Xcode 的 Mac 上，从仓库根目录运行以下命令，可用虚构数据生成一张完整 PNG，也可修改示例输入来比较不同使用习惯。

```sh
swiftc -module-cache-path "${TMPDIR:-/tmp}/tokenatlas-module-cache" \
  -D POSTER_MATH_TEST work/phone/UsageRarity.swift \
  work/phone/SharePosterData.swift work/phone/SharePosterRenderer.swift \
  examples/RenderOverview.swift -o /tmp/tokenatlas-overview
/tmp/tokenatlas-overview /tmp/tokenatlas-overview.png
```

指标定义见 [SharePosterData.swift](../work/phone/SharePosterData.swift)，App 中实际使用的短句、排版和二维码见 [SharePosterRenderer.swift](../work/phone/SharePosterRenderer.swift)，自包含的示例入口见 [RenderOverview.swift](../examples/RenderOverview.swift)。
