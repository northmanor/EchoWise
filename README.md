[English](README.en.md) | **中文**

# EchoWise

> 越用越懂你的离线会议助手

EchoWise 是一个 macOS 会议助手（界面支持简体中文 / English）：**录音 → 本机离线转录 → 纠错词库 → 会议纪要**。
录音和转录全程在你的 Mac 上完成；整理纪要用你自己选择、自己配置的大模型（也可以用本机 Ollama，做到完全不出本机）。
你确认过的专有名词、人名会被记进本机的纠错词库，用得越久，识别越准。

当前版本：**v0.01**（早期版本，欢迎反馈问题）

---

## 目录

- [主要功能](#主要功能)
- [系统要求](#系统要求)
- [安装](#安装)
- [新用户使用指南](#新用户使用指南)
- [配置大模型](#配置大模型)
- [隐私与数据](#隐私与数据)
- [常见问题](#常见问题)
- [从源码构建](#从源码构建)
- [代码结构](#代码结构)
- [参与贡献](#参与贡献)
- [许可证](#许可证)

---

## 主要功能

- **录音**：麦克风录音，可同时录制电脑播放的声音（线上会议里其他人的声音），支持暂停 / 继续；也可以导入已有音频，或从「语音备忘录」导入。
- **本机离线转录**：内置 whisper.cpp 引擎，默认使用 `large-v3-turbo` 模型。不联网、不上传音频，转录结果带时间戳。
- **纠错词库**（核心功能）：
  1. 转录时把词库里的正确写法提示给转录引擎，从源头提高识别率；
  2. 已确认过的错写自动替换；
  3. 大模型找出新的可疑词，由你逐题决定：采纳建议 / 保持原样 / 自己输入 / 本次跳过，还可以播放这个词所在的原音片段；
  4. 你的决定会写进词库，下次不再询问。手动编辑纪要时改掉的错字，也会被建议加入词库。
- **会议纪要**：可生成纠错还原稿、会议纪要完整版、会议纪要精要，导出为 md / txt / docx，也可以带格式复制到 Word / Outlook。
- **纪要问答**：针对一场会议的纪要提问，可附加文本、Word、PDF、图片（图片在本机识别文字）；也可以直接让它修改纪要，改完可撤销。
- **双语翻译**：把纪要翻译成中文 / 英文。
- **自动模式**（可选）：读取 Mac「日历」里你已接受的 Teams 会议，入会后自动录音，会后自动转录、纠错、生成纪要。
- **项目与标签**：按项目文件夹整理会议，纪要和项目文件放在一起；支持标签、彩色标签、置顶、按标签筛选、全文搜索。

## 系统要求

- macOS 14（Sonoma）或更高版本，Apple 芯片或 Intel 均可
- 建议 8 GB 以上内存（转录模型运行时约占用 2 GB）
- 约 2 GB 可用磁盘空间（转录模型约 1.6 GB）

## 安装

### 方式一：一行命令安装（推荐）

打开「终端」（启动台 → 其他 → 终端），粘贴下面这一行并回车：

```bash
curl -fsSL https://raw.githubusercontent.com/northmanor/EchoWise/main/install.sh | bash
```

脚本会从 [Releases](https://github.com/northmanor/EchoWise/releases) 下载最新安装包、校验 SHA-256、装进「应用程序」并打开。用这种方式安装，**不会出现「无法验证开发者」的提示**。想先看看脚本做了什么，可以先打开 [install.sh](install.sh) 阅读。

### 方式二：下载安装包

1. 到 [Releases](https://github.com/northmanor/EchoWise/releases) 下载最新的 `EchoWise-<版本>.dmg`。
2. 打开 dmg，把 **EchoWise** 拖进「应用程序」。
3. 第一次打开时，macOS 会提示「无法验证开发者」或「Apple 无法检查其是否包含恶意软件」（目前的安装包没有经过 Apple 公证，只需处理一次）：
   - **macOS 15（Sequoia）及以后**：
     1. 双击 EchoWise，在提示框里点「完成」（不要点「移到废纸篓」）。
     2. 打开 **系统设置 → 隐私与安全性**，滚动到页面最下方，在「已阻止使用 EchoWise」旁点 **「仍要打开」**，输入开机密码。
     3. 再次双击 EchoWise，点「打开」。
   - **macOS 14（Sonoma）**：在「应用程序」里**右键点 EchoWise → 打开**，在提示框里再点「打开」。

### 更新

EchoWise 每天会自动检查一次 GitHub 上的新版本（可在 **设置 → 关于** 关闭）；也可以随时点菜单 **EchoWise → 检查更新…**。发现新版本后点「下载并更新」，EchoWise 会下载、校验、退出、替换并重新打开，会议、设置和权限都会保留，**不需要再点「仍要打开」**。

连不上 GitHub 时（比如在内网），可以把别处下载好的 `EchoWise-x.y.z.dmg` 放进「下载」文件夹（或在 **设置 → 关于** 里换成别的文件夹），再点「检查更新」。

### 方式三：从源码构建

见 [从源码构建](#从源码构建)。

## 新用户使用指南

### 第 1 步：完成首次设置（约 2 分钟）

第一次打开 EchoWise 会进入首次设置向导：

1. **欢迎**：转录模型（约 1.6 GB）会在这一步开始在后台下载，你可以继续往下设置，不用等它。
2. **权限与自动模式**：
   - **麦克风**：录音必需，点「允许」即可。
   - **电脑声音**（可选）：要录下线上会议里其他人的声音时打开。macOS 会请求「系统录音」权限（需要 macOS 14.2+），EchoWise 只录声音，不录屏幕画面。
   - **自动模式与日历**（可选）：需要先在 **系统设置 → 互联网账户** 里添加你的 Microsoft Exchange / Outlook 账户，并打开「日历」。EchoWise 只读取日历，不会修改。
3. **选择大模型**：选一个大模型服务，用来纠错和整理纪要（详见 [配置大模型](#配置大模型)）。暂时没有也可以点「跳过，先只用录音和转录」。
4. **填写配置**：填写 API Key、服务地址和模型名称。
5. **测试连接**：EchoWise 会发一条测试消息，确认服务可用。

### 第 2 步：录第一场会议

1. 点工具栏的 **录音** 按钮开始录音，可以随时暂停 / 继续，点 **结束录音** 停止。
   - 已经有录音文件？用 **导入音频…（⌘O）**，或直接把音频文件拖进左侧列表。
2. 录音结束后，EchoWise 会依次执行三步（可在设置里改为手动）：
   - **转录**：在本机把语音转成文字；
   - **纠错**：大模型找出可能识别错的词，弹框请你确认；
   - **生成纪要**：按你选择的类型生成纪要。

### 第 3 步：确认纠错，让它越用越准

纠错弹框里每道题是一个可能识别错的词：

| 操作 | 效果 |
| --- | --- |
| 采纳建议 | 用大模型建议的写法，并记进词库 |
| 保持原样 | 这个词本来就是对的，以后不再问 |
| 自己输入 | 填写正确写法，并记进词库 |
| 本次跳过 | 这次不改，下次还会问 |

可以点播放按钮听这个词所在的原音片段。确认过的写法以后会自动纠正。在 **设置 → 纠错词库** 里可以查看、修改、分组启用、导入导出词库。

> 提示：在 **设置 → 纪要默认 → 人名识别** 里填写你的名字，以及转录时它常被识别成的写法（例如 Alex 常被识别成 Alec），纪要里就会统一写成你的名字。

### 第 4 步：查看、编辑和分享纪要

- 会议页上方可以切换 **纪要精要 / 完整版 / 纠错稿 / 原始稿**。
- 可以直接在页面上编辑纪要。
- **复制全文** 会保留标题、颜色和表格，粘贴到 Word / Outlook 格式不变；也可以导出为 md / txt / docx。
- 在 **问答** 页可以针对纪要提问，例如「这次会议有哪些待办，分别谁负责？」。

### 第 5 步（可选）：打开自动模式

在 **设置 → 录音与自动模式** 里打开自动模式后，EchoWise 会：

- 只在你**已接受**的 Teams 会议进行中、并且你已入会且开着音频时才开始录音；
- 关闭音频时暂停，离开会议后停止；
- 会后按你的设置自动转录、纠错（只自动采纳把握高的词，把握低的留给你复核）、生成纪要。

可以设置白名单 / 黑名单关键词（例如不录标题里带「Lunch」「OOO」的会议）、最长录音时长和不录制的日期。

> 请遵守当地法律和所在组织关于会议录音的规定，需要时提前告知参会人。

## 配置大模型

EchoWise 支持任何 **OpenAI 兼容**的接口（`/v1/chat/completions`）。在 **设置 → 模型** 里选择或添加：

| 服务 | 服务地址 | 示例模型 | 说明 |
| --- | --- | --- | --- |
| **DeepSeek** | `https://api.deepseek.com/v1` | `deepseek-flash` | 云端，只需一个 API Key，性价比高 |
| **OpenAI** | `https://api.openai.com/v1` | `gpt-4.1-mini` | 云端 |
| **Ollama**（本机） | `http://127.0.0.1:11434/v1` | `qwen2.5:7b` | 完全离线，不需要 Key |
| **自定义服务** | 你的服务地址 | 你的模型名 | 通义千问、Kimi、企业网关、本机代理等 |

### 使用 DeepSeek（推荐新手）

1. 到 DeepSeek 开放平台注册并创建一个 API Key。
2. 在 EchoWise 里选择 **DeepSeek**，粘贴 Key，点 **测试连接**。

### 使用 Ollama（完全离线）

```bash
brew install ollama          # 或到 ollama.com 下载安装
ollama serve                 # 启动服务（安装版会自动启动）
ollama pull qwen2.5:7b       # 下载模型（约 4.7 GB）
```

然后在 EchoWise 里选择 **Ollama（本机）**，模型名填 `qwen2.5:7b`。本机模型越大效果越好，也越吃内存。

### 添加自定义服务

在 **设置 → 模型** 点 **添加自定义服务**，填写：

- **名称**：例如「通义千问」「公司网关」，会写在纪要开头的来源行里；
- **服务地址**：以 `/v1` 结尾的 OpenAI 兼容地址；
- **模型**：可点「获取可用模型」从服务读取，也可以手动填写；
- **API Key**：服务需要时填写。

可以添加多个自定义服务，随时切换。生成纪要时也可以临时换用别的服务。

> API Key 只保存在 macOS 钥匙串里，不会写进任何文件。第一次向某个外部服务发送内容前，EchoWise 会征得你的同意。

## 隐私与数据

- **录音和转录**只保存在本机，转录全程不联网。
- **发送给大模型的只有转录后的文字**，从不发送音频；选用本机 Ollama 时，所有数据都不出本机。
- **纠错词库**由你在本机逐步积累，仓库里不包含任何预置的组织词库。
- EchoWise **不收集任何使用数据**，没有统计或遥测。

数据位置：

| 内容 | 位置 |
| --- | --- |
| 应用数据（会议、词库、转录模型） | `~/Library/Application Support/EchoWise/` |
| 默认项目文件夹（纪要等） | `~/Documents/EchoWise/主页/` |
| API Key | macOS 钥匙串（服务名 `app.echowise.provider`） |

想清理旧数据，可在 **设置 → 清除历史** 里按日期删除录音或整场会议。

## 常见问题

**打开时提示「无法验证开发者」/「Apple 无法检查其是否包含恶意软件」？**
安装包还没有经过 Apple 公证，第一次打开需要手动允许一次：macOS 15 及以后在 **系统设置 → 隐私与安全性** 页面最下方点「仍要打开」；macOS 14 右键点 EchoWise → 打开。详见 [安装](#安装)。用 [一行命令安装](#方式一一行命令安装推荐) 不会出现这个提示，之后在应用里更新也不会再出现。

**右键 → 打开 没有「打开」按钮？**
macOS 15 起取消了这个方式，请按上一条到 **隐私与安全性** 里点「仍要打开」。

**录不到线上会议里其他人的声音？**
在 **设置 → 录音与自动模式** 打开「同时录制电脑播放的声音」，并在 **系统设置 → 隐私与安全性** 里允许 EchoWise 录制系统声音（需要 macOS 14.2 或更新版本）。

**自动模式不录音？**
检查三点：日历权限已允许；macOS「日历」App 里能看到你的 Exchange / Outlook 会议；会议已接受，并且你已入会、开着音频。工具栏上的自动模式状态会提示具体原因。

**转录很慢 / 内存不够？**
在 **设置 → 转录** 里改用 `medium` 模型；转录时尽量关掉其他占内存的程序。

**转录模型下载失败？**
在 **设置 → 转录** 里把下载源切换为国内镜像（hf-mirror.com）后重试。下载完成后会自动校验文件完整性。

**连不上大模型服务？**
点 **测试连接**，EchoWise 会给出具体原因和建议（Key 无效、地址错误、模型不存在、超时等）。

**从旧版 iNotes 升级？**
第一次打开 EchoWise 时，旧版的会议、词库、设置和 API Key 会自动迁移，原来的项目文件夹继续使用。

## 从源码构建

需要 macOS 14+、Xcode 16+（Swift 6 工具链）；构建内置转录引擎还需要 `brew install cmake`。最终用户不需要安装这些。

```bash
git clone https://github.com/northmanor/EchoWise.git
cd EchoWise

swift test                         # 运行单元测试
bash scripts/check_l10n.sh         # 双语检查：每条中文界面文字都要有英文
bash scripts/build_whisper.sh      # 编译内置 whisper-cli（通用二进制，静态链接）-> Vendor/
bash scripts/build_app.sh          # 生成 dist/EchoWise.app（本机自签名）
open dist/EchoWise.app
```

发布新版本：

1. 拉分支 `chore/release-<版本>`，修改 `VERSION`，在 `CHANGELOG.md` 和 `CHANGELOG.en.md` 顶部写好新版本的说明（例如「## 0.03（2026-12-30）」），开 PR，标题 `chore(release): v<版本>`。
2. 检查通过并合并后，给 `main` 上的合并提交打标签，只推送标签：

   ```bash
   git switch main && git pull --ff-only
   git tag -a v<版本> -m "EchoWise v<版本>" && git push origin v<版本>
   ```

3. GitHub 上的 Release 工作流会用 `scripts/release.sh` 构建通用二进制 dmg，并发布 Release（附 SHA-256，应用内更新会校验它）。

本机试打包（不提交、不打标签）：`bash scripts/release.sh <版本>` 输出到 `dist/release/`；或 `bash scripts/package_dmg.sh` 交互式升级版本号并打包。已发布的标签和安装包不能修改或替换，发错了就发下一个版本。

### 签名与公证（维护者）

公证过的安装包，新用户双击就能打开，不会出现「无法验证开发者」。一次性准备：

1. 加入 [Apple Developer Program](https://developer.apple.com/programs/)（每年 99 美元）。
2. 在 Xcode → Settings → Accounts → Manage Certificates 里创建 **Developer ID Application** 证书（「Apple Development」证书不能用于分发）。
3. 在 [appleid.apple.com](https://appleid.apple.com) 生成一个 App 专用密码，然后保存公证凭据：

   ```bash
   xcrun notarytool store-credentials echowise-notary \
     --apple-id <Apple ID> --team-id <TEAMID> --password <App 专用密码>
   ```

之后每次发布：

```bash
bash scripts/notarize.sh           # 签名 → 打包 dmg → 提交公证 → 装订票据 → Gatekeeper 自检
gh release upload v<版本> dist/EchoWise-<版本>.dmg --clobber
```

> 如果项目放在 OneDrive / iCloud 等同步文件夹里，编译时可能出现「文件在编译中被修改」的错误。请加上 `--scratch-path /tmp/echowise-build`，或把项目放到不同步的目录。

## 代码结构

```
Sources/EchoWiseCore/   核心逻辑（不依赖界面）
  Glossary              纠错词库引擎
  Suspects              可疑词过滤与合并
  CorrectionLearning    从确认和手动编辑中学习
  LLMProvider           OpenAI 兼容模型适配、内置与自定义服务
  NotesPipeline         提示词、检测、纪要生成
  Transcriber           whisper.cpp 转录、AVFoundation 转码
  AutoRecord            自动模式规则（日历、Teams、关键词）
  Store                 会议 / 词库 / 决策历史持久化、钥匙串
  Exporter              md / txt / docx 导出
Sources/EchoWise/       SwiftUI 界面
Tests/EchoWiseCoreTests 单元测试（真实音频集成测试需设置 ECHOWISE_IT_AUDIO）
scripts/                构建、打包、图标、转录引擎编译脚本
```

## 参与贡献

欢迎提 [Issue](https://github.com/northmanor/EchoWise/issues) 和 Pull Request。

流程遵循 northmanor 的[共享规范](https://github.com/northmanor/.github/blob/main/CONTRIBUTING.md)：从最新 `main` 拉分支 → 本地检查 → 开 PR（标题如 `feat(notes): 导出 PDF`）→ `ci / Checks` 和 `ci / PR title` 通过 → 压缩合并。`main` 受保护，不能直接推送。

- 推送前运行 `bash scripts/ci.sh`（双语检查 + 单元测试），这就是 CI 运行的命令。
- 新增或修改界面文字时，把 `scripts/check_l10n.sh` 列出的缺失条目补进 `Localization/en.lproj/Localizable.strings`。
- 用户能感知的改动，在 `CHANGELOG.md` 和 `CHANGELOG.en.md` 里各写一条。
- **请不要提交**组织内部词库、真实会议录音、转录稿或纪要，也不要提交任何 API Key。
- 测试用例里请使用虚构的项目名和人名。

## 许可证

[MIT](LICENSE) © 2026 northmanor
