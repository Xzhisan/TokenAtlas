# TokenAtlas

![TokenAtlas 原版红色封面](docs/images/tokenatlas-cover.jpg)

**今天用了多少 Token？哪个模型用得最多？** TokenAtlas 把多个 AI Agent 的用量和剩余额度汇到 Mac 看板。离开电脑，可在 iPhone 小组件查看，或把使用历史保存成一张长图。

[在自己的设备上运行](#在自己的设备上运行) · [数据来源](work/src/Provider-API.md) · [查看长报样张](docs/images/tokenatlas-overview-demo.png)

## 看板

![Mac 副屏看板示例，含账号额度、每日热力图和来源占比](docs/images/dashboard-demo.png)

- 点选日期看当天用量，悬停来源扇区看每个模型的 Token 和占比。
- 副屏可固定显示看板，Codex 多账号额度集中查看。
- 一键保存 AI 使用长报。长报包含累计用量、常用模型和连续使用天数。[长报文案模板](docs/usage-report-template.md)

示例图片使用虚构数据。

## 在自己的设备上运行

Mac 版需要 macOS 14+、Xcode、Python 3 和 libzstd。从源码目录运行下面两条命令，将生成的 `work/build/Agent用量.app` 拖入「应用程序」。打开 App，在「数据来源」查看检测结果或导入用量。

```sh
brew install zstd
python3 work/deploy.py
```

<details>
<summary>配置 iPhone 和 iCloud 同步</summary>

iPhone 版需要 iOS 17+。在自己的 Apple 开发者团队配置 App Group 和 iCloud Documents 容器，两端构建时使用相同标识。将示例中的前缀换成自己的。

```sh
export TOKENATLAS_BUNDLE_PREFIX=com.yourname.TokenAtlas
export TOKENATLAS_APP_GROUP=group.com.yourname.TokenAtlas.phone
export TOKENATLAS_ICLOUD_CONTAINER=iCloud.com.yourname.TokenAtlas
python3 work/deploy.py
python3 work/make_phone_project.py
open work/phone/AgentUsagePhone.xcodeproj
```

在 Xcode 中为 iPhone App 和小组件选择团队并安装到手机。两台设备登录同一个 iCloud 云盘账号，Mac 生成快照后，即可在手机主屏添加「Agent 用量」小组件。

</details>

## 许可证

[MIT](LICENSE) · [第三方图标许可](work/src/marks/LICENSE.txt) · [Zstandard 许可](work/third-party/Zstandard-LICENSE.txt)
