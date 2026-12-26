# 签名更新源发布/回滚（维护者操作，未部署）
## 当前确凿卡点
2026-12-26 云机只读 GET https://example.com/your-server/api/v1/update-manifest 返回 HTTP 404 / NOT_FOUND。无正式签名、两条长期发布地址或生产服务器写入权限；没有伪造更新清单，也没有改变激活或双通道绑定接口。
方案 A（推荐）：现有服务器增加只读 GET，使用维护者现存 Ed25519 信任根并做域分离；上传 ZIP 到主源和独立国内 HTTPS 镜像，经双方测试才启用。方案 B：不开放自动更新，私下发送验收过的完整签名 ZIP，先备份，原安装目录不覆盖数据。若不希望复用现有签名根，维护者离线生成独立 Ed25519 密钥，将公钥替换到 signed_update.py 和服务端只读校验后重新交付第一版；轮换需旧签名根签名的新版本携新公钥过渡，不能接受公钥由未签名公告下发。
## 已提供可执行实现
runtime/update-maintainer/patch_server.py 对**已核对的服务器源码副本**新增只读接口，输出独立文件（不原地修改）；路由只读取 BP_UPDATE_MANIFEST 指定的公开签名清单，并验证域分离签名。保留既有 API；部署前用原有 activation/bind-channel 测试套件回归。未操作正式服。
维护者仅在安全环境拥有现有 32 字节 Ed25519 seed。不得发送给客户、不得放在安装目录、不得把签名私钥加入任何 ZIP。publish_manifest.py 检查公钥与固定客户端 PIN 一致；签名内容为字节串 BotPilotUpdateManifest-v1+NUL+UTF8 JSON。字段 schema/version/minimum/published/size/sha256/urls/notes/mandatory。外层 manifest、signature 为 base64url 无填充。
## 发布步骤
1. 验收新版完整 ZIP 和内部文件 SHA256，冻结后计算外层哈希。准备用于发布的两个不同 HTTPS 主机 URL；不能用短期 Muse 链接。
2. 在维护者受保护环境运行：
   python runtime/update-maintainer/publish_manifest.py --seed /你的保密目录/现有seed --zip /你的发行包.zip --version 20261226-App2-Opt5 --minimum 20261226-App2-Opt5 --url https://你的主源/发行包.zip --url https://你的独立镜像/发行包.zip --notes "变更说明" --output /维护目录/manifest.json
   上述为示意地址，**不可直接作为实际源**。若当前旧版本是 Opt3/Opt4，则这些版本尚没有新自动更新器，需要先通过作者核验的整包迁移到 Opt5（原数据保留）；最小可升级版本按真实客户端功能填写。
3. 对服务端回滚准备：备份现行 server.py 与数据，先用 patch_server.py 生成新的副本，设置 BP_UPDATE_MANIFEST 指向发布清单，配置 TLS/限流。仅待维护者审核部署，客户端默认不相信未签名清单。
4. 上传 ZIP、镜像、真实清单；验证 HTTP GET、签名、大小、Range、两个完整 SHA。用私测 Windows 从 Opt5 升到测试更高版本；禁造客户邀请码或真实登录态。检查成功、故障回滚并用国内朋友实测后再发售。启动检查最多每六小时，手动检查可重试。 
5. 回滚发布：不要签名更低版本号，客户端拒绝回退。将回滚代码重新打包为更高版本并签名；故障机器可用本机已校验备份或恢复脚本。撤下清单后返回 404，无自动覆盖。
## 客户端恢复说明
下载先缓存，签名和完整文件 SHA 双校验；仅签名包中已知程序路径覆盖。已存在非程序数据如 AstrBot、.runtime、组件、授权缓存、Key、人设和插件不覆盖。现有授权服务器校验机制不变。升级前执行 Opt4 完整校验本地备份；不要上传备份。进度文件仅字节/速度。升级时关闭原界面，工作目录有锁，同目录重复启动会提示等待。若中断有 journal，先确认后台已停止，双击升级恢复.cmd，再打开主入口。未能恢复时从受保护备份联系维护者。
Windows 自检使用独立合成 profile（无真实用户账号、API、插件或聊天），验证新代码语法、原生引擎版本/端口归属及合成后台登录；真实客户数据从未用于此项自检，升级提交后按升级前运行状态重新启动原引擎。Windows 真实用户登录与 QQ/微信实际收发未实测。涉及引擎版本变动需要独立迁移方案，当前拒绝跨引擎升级。
