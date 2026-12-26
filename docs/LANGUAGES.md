# 界面、转写和生成语言

引导首页和「设置 → 通用 → 界面语言」共用选择器。默认跟随系统，支持简体中文、繁體中文和 English。界面文案分批迁移，现已接入引导、上手清单、主导航、部分日期和设置入口。未迁移的界面仍显示中文。

- **显示**　`entry/src/main/ets/i18n/UiLanguage.ets` 在窗口加载后应用偏好。界面通过原生资源刷新，保留页面和录音会话。文案按功能存放在 `resources/{base,zh_Hant,en}/element/ui_*.json`。日期的存储键不随显示语言变化。
- **语音**　SenseVoice 默认自动识别，保留社区版自动模式的加速条件。选择「跟随界面」后，按目录中的 `voice` 提示识别器，也可单独选普通话、粤语、英语、日语、韩语。显式指定语种使用 CPU。轻量模型仅识别普通话。繁体界面下，新转写的本机中文片段使用可用的系统字形转换，按分段语言判断，无法确认时保留原文。云端转写能力由相应服务提供。录音不因界面语言变化而发往其他服务。
- **生成**　整理、合并、回顾、问问、专题和技能按任务读取 `PromptPack`。简中原始的 `digest.md`、`merge.md`、`review.md`、`ask.md` 沿用社区版路径，其余内置指令与译文放在 `resources/rawfile/prompts/<语言标签>/`。这些模板保留[社区初始实现](https://github.com/taosheng-app/taosheng-harmony/tree/community-initial)的证据、外放、情境与行动判断规则。译文保持相同协议。对话工具名、枚举、来源编号、原话及用户自定义指令保持原样。历史结果不会自动重新生成。具体输出仍取决于模型和用户自定义指令。

## 增加一种语言

1. 在 `i18n/LocaleCatalog.ets` 注册 BCP 47 标签、资源目录、语言自称、别名以及对应的语音识别代码。没有相应的本机语种时填 `auto`。不用改各个业务页。
2. 在 `AppScope/resources` 和 `entry/src/main/resources` 对应语言目录中补齐系统元数据及 `ui_*.json`。保留 `{0}` 等编号并按语序调整位置。拼接动态内容时使用 `UiLanguage.text`，避免把翻译结果用作数据库键。
3. 翻译 `rawfile/prompts/<语言标签>/` 下的模板与 `expressions.json`。保留 `{{TODAY}}`、`{{CALENDAR}}` 等占位符和机器可读标记，包括 `[无需记录]`。译文保留原协议中的分类名称，显示层单独本地化。
4. 运行 `python3 -B scripts/check_i18n.py` 和 `node --test tests/*.test.mjs`。打包后 `scripts/check_hap.py` 会逐项比较包内模板与源文件。真机上检查窄屏、系统语言切换、录音中切换、冷启动、混合语言以及自定义指令恢复。
