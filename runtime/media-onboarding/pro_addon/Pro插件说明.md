# BotPilot Pro 原创媒体扩展 · 0.4.1 候选
**有实际 AstrBot 插件源码、固定版 ZIP、本机 OpenAPI 上传/配置/内存会话接入；未执行真实 Windows、真实 QQ/微信、供应商付费测试，实际媒体送达仍待验收。** Basic 不随包分发本目录和插件安装入口；本工具不是防破解 DRM，也不能限制客户另行安装独立 AstrBot 插件。

## 安装与安全升级
AstrBot 4.30.3，官方后台创建 OpenAPI Key 时勾选 **plugin** 权限（模型和人设另需 provider、persona、config）。只在本机 BotPilot 工作台中使用。安装通过 `POST /api/v1/plugins/install/upload` 上传本机固定 SHA256 ZIP，随后 GET 实际读回版本与开关。三项效果默认关闭。
旧 BotPilot 0.3.0 → 0.4.0：仅在用户主动确认安装/升级时替换，保留同名同作者旧版非敏感插件配置、复核启停状态；旧版曾在 AstrBot 保存百炼 Key，升级清除该**当前配置字段**且不恢复旧 Key，保留其他字段，并默认关闭旧版 Windows 语音效果。重新输入媒体会话 Key 后可恢复；过去的备份、上游日志或另存文件不保证擦除，应检查和轮换旧 Key。未知版本、重名或异常旧版本无法可靠备份时拒绝覆盖。

## 三项功能
1. **语音（Azure 全球付费层）**：Microsoft Azure 产品条款明确付费层 TTS 客户可以将标准预建神经网络语音输出用于商业用途。固定使用 `zh-CN-XiaoxiaoNeural`，普通话预建音色，不克隆、不模拟真人；播报前有“AI合成语音”披露，用户需拥有内容和数据处理权利，接受服务价格、付费层条款和跨境/地区数据处理政策。使用客户自己的 S0 付费 Azure Speech 资源、Key 及资源地域（eastasia/southeastasia/japaneast/eastus/westeurope）；不支持自定义域名/自定义声音/Azure 中国世纪互联资源（独立许可未核实）。固定 HTTPS 官方区域端点，XML 纯文本转义，最多 500 字、全局每日最多 20 次尝试、10 秒冷却，实际费用随供应商，未做真实付费调用。只有启用、确认付费及数据条款、会话 Key 齐备且符合概率时才调用。QQ 官方适配器先取 WAV 再使用 AstrBot MediaResolver 转 Tencent SILK，缺编码器/失败保留文字。ClawBot 不发送语音；不会用图片或文字冒充语音。Windows 自带普通语音仅保留 **非商业私测** 选项，音色商业输出权利未核实，不使用它作为商业交付承诺。
2. **原创表情**：默认由几何代码生成原创 PNG，不含第三方 IP。支持用户拥有使用和发送权的自备 **静态 PNG**，最多 128 KiB/512×512，8 位非交错 RGB/RGBA；拒绝动画、透明表、陌生关键块、CRC 错误、尾部数据、超限解压，剥离其他附属元数据并规范化重压缩；仅存于 AstrBot 本机插件配置、不进入 BotPilot 资料/诊断/发布包。用户确认拥有权利后才导入，清空可回默认笑脸。非流式纯文本回复最多附加一图；关闭即停止。需实际微信/QQ 账号验收，权限与群发送能力因渠道而异。
3. **百炼生图**：客户自己有合法生产 API 的北京业务空间，固定模型 wan2.6-t2i。Key 仅存当前插件进程内存，重新输入后才生效。显式触发「画一张海边夕阳」「发张自拍」，后一项采用原创虚拟角色的默认提示词。不上传聊天历史或账号；固定一张、AI 水印、关闭提示词自动改写，等待提示和中文错误；HTTPS 仅官方区域或共享端点、下载严格限百炼 OSS HTTPS域名无鉴权头。每日 1–20 次尝试，固定 10–3600 秒冷却，单插件实例并发 1；SQLite 仅存全局计数、日期及上次请求时间。热重载期间不要重复提交；并发阻塞仅对当前实例有效。**不自动制造付费测试**，只有客户明确启用并真实消息触发才调用。

## 媒体密钥与状态
Azure 和百炼 Key 通过本机已鉴权 OpenAPI plugin scope、仅回环的插件自定义 session API，保留当前进程内存；热重载、停用、插件或引擎重启后重输。GET 只返回 key_set 布尔值；配置读取不输出 Key 和原始表情或聊天，日志不输出错误原文。当前 rc4 不将媒体 Key 写入 AstrBot 插件配置；第三方 AstrBot 模型提供商配置自身持久化行为另行说明，宿主日志/内存/恶意同机进程不由本软件全面控制。没有将音频素材、供应商代码、客户账号随包。
- 正常媒体装饰为非流式纯文字 LLM 回复，需关闭引擎其它同时生效的 TTS/文本转图等后处理。微信不发送语音。
- QQ 群仅在 @/唤醒后响应。仅适用于已允许使用本插件的授权官方渠道。
- 费用、地区可达性、数据权限、实际语音条播放与图片送达都须真实验收。

## 真机验收（当前未验证）
1. 完成干净 Windows 10/11 安装；从 BotPilot 安装 0.4.0 插件，后端真实读回，篡改 ZIP 后必须拒绝上传。覆盖 0.3.0 后验证原生图开关和限额保留、旧 Key 字段为空、旧版 Windows 语音关闭；不要将历史密钥出现在报告。
2. 客户有标准付费 Azure Speech 账户，在 Pro 启用并确认服务、地区和预算，输入一次会话 Key 后让真实 QQ 官方机器人收到可播放、标识 AI 的语音，无重复文字；停用、重启或故障时保持文字，重新输入 Key 后恢复。核对实际费用和真实主播/声音许可不被冒用。
3. 客户导入拥有权利的不同表情，概率设 1；真实 QQ/微信均实际看到正确图形随普通文字出现、最多一图，清空回默认。测试非法 PNG、超限拒绝、不发送客户原始配置。
4. 客户提供合法生产 API 的百炼 Key，生图上限 2、冷却 10 秒；实际发送画夕阳和自拍两张带 AI 标识的图，第三次阻止；重启计数仍保留。错 Key/断网/余额不足给中文提示且文字回复正常。微信不能发语音时必须诚实显示。
5. 真实国内两运营商下载和官方 API 可达性、账号风险和各媒体权限需实测；本地模拟通过不能代替。
6. 当前 Linux CPython 27 项 Pro 单元/模拟测试通过（PNG 安全验证、真实 hook 模拟选图、媒体 Key 内存接口和脱敏、预算持久、固定端点/XML 转义、后端上传/配置事务及 rc3 清除旧 Key），没有真实供应商、账号、语音编解码真机验证。

## 主要证据
- AstrBot 官方插件开发：https://docs.astrbot.app/dev/star/plugin-new.html
- AstrBot 消息装饰钩子：https://docs.astrbot.app/dev/star/guides/listen-message-event.html
- 已固定并校验的 AstrBot 4.30.3 PyPI wheel: `astrbot/dashboard/api/plugins.py`、`astrbot/api/web.py`、`core/star/context.py`，以及 QQ adapter、ClawBot source。
- Microsoft 全球付费 Azure 商用输出产品条款：https://www.microsoft.com/licensing/terms/product/MicrosoftAzure/all
- Azure REST API：https://learn.microsoft.com/en-us/azure/cognitive-services/speech-service/rest-text-to-speech
- Azure预建音色：https://learn.microsoft.com/zh-cn/azure/ai-services/speech-service/language-support
- Azure 区域与数据处理：https://learn.microsoft.com/azure/ai-services/speech-service/regions
- Windows TTS 技术文档（非商业权利证明）：https://learn.microsoft.com/en-us/dotnet/api/system.speech.synthesis.speechsynthesizer.setoutputtowavefile
- 百炼文生图及条款：https://help.aliyun.com/zh/model-studio/text-to-image-v2-api-reference ；https://terms.alicdn.com/legal-agreement/terms/common_platform_service/20230728213935489/20230728213935489.html
- 腾讯云 FAQ 虽载商用说明，其语音公有云 SLA §5.3 限制向第三方传播，存在冲突，本版不采用腾讯 TTS：https://cloud.tencent.com/document/product/301/38754
- 组合开源边界及 MIT 独立源文件声明见插件 ZIP LICENSES.md；正式发布前核对原创权属及署名。

R5 变体：0.4.1 只适配 4.30.3。新安装默认原创表情开启，语音/生图缺合法独立 Key 默认关闭；旧客户的已有开关不覆盖，密钥会话仍需重新设置。实际 Linux 引擎原生安装、配置读回和同版本修复均已通过，不等同 Windows 真机、个人号或实际媒体投递。
