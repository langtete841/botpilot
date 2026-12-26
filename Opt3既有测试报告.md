# 20261226-App2-Opt3 回归
## 模拟与等效测试
1. 启动仅静态检查。入口与界面逐字节未改。窗口标题由根 VERSION.txt 读取。中文、空格、括号路径实际运行了缓存脚本。
2. 使用 .NET HTTP 事件监听器，先用本地探测确认能计数，再清零。对实际 download-bootstrap.ps1 运行 uv 分支，首次允许联网、重复 OfflineOnly 均返回 0，HTTP=0，进度 100，source=bundled。进度文件含中文说明，原界面可能仅短暂显示来源代码。未做全系统抓包。
3. 同长度翻转一位、截短和缺失，OfflineOnly 均返回 3，HTTP=0。前两次产生两个独立 .invalid 文件，旁边测试文件不变。输出“uv 大小或 SHA256 不符，已隔离，未执行”或“未找到包内 uv 文件”。
4. 仅新增 uv 条件分支。移除此块后下载脚本哈希与 Opt2 相同。其他组件候选、排序、低速切换、续传和校验未改，未重复测镜像。
5. 在 Opt2 临时目录写入模拟配置、凭据占位和缓存，合并 Opt3 后逐个读回未改变。使用安装器的 all 参数连续两次复用 uv 和测试目录另备的 Python、AstrBot 缓存。此结果仅覆盖文件合并和缓存，未模拟真实登录。
## Linux 实测
Debian 13，PowerShell 7.4.19。GitHub 固定版原包大小及 SHA256 匹配，ZIP CRC 正常。Expand-Archive 解得 uv.exe 33937712 字节、uvw.exe 339248、uvx.exe 338736。缺失和单字节损坏分别跑允许联网的脚本，直连失败后通过系统代理由 releases.astral.sh 恢复，两个文件均与官方原包逐字节相同。后续 OfflineOnly 均输出“uv 使用包内离线文件，大小和 SHA256 已校验”。日志来源由 releases.astral.sh verified 变为 bundled verified。
6. 两份许可证和测试夹具 NOTICE 已用固定标签 Git 树中的文件标识复核。原始资产原样嵌入。
7–8. 白名单差异、归档 CRC、全量清单与敏感信息规则扫描见变更清单和脱敏扫描报告。
## Windows 真机未测
未运行 Windows EXE，未取得 uv --version 实际输出。解压前哈希、版本正则、已有目录复用与异常拒绝逻辑均在未改的 install.ps1 中。压缩包拦截、重复双击、旧数据升级、授权、密码、QQ、SmartScreen 和 Defender 须真机确认。微信仍仅预检。
## 中国大陆网络未测
未测整包下载、激活、uv 官方兜底及其他组件。只有 uv 获取能靠随包原文件离线完成。
