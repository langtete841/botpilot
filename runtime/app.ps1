# QQ / WeChat Bot - Windows GUI
 # Open 机器人部署.exe; private WinForms runtime. No QQ/WeChat password is ever asked: scan to log in.
# Keys you type stay in bot-config.json on THIS computer only. Do not share that file.
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$base = [IO.Path]::GetFullPath($PSScriptRoot)
if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){
 $tr=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
 if(($base+'\').StartsWith($tr,[StringComparison]::OrdinalIgnoreCase)){[Windows.Forms.MessageBox]::Show('请先完整解压软件到普通文件夹，再双击 机器人部署.exe。','机器人部署')|Out-Null;exit 2}
}
$release = (Get-Content -LiteralPath (Join-Path (Split-Path $base -Parent) 'VERSION.txt') -Encoding UTF8 -TotalCount 1).Trim()
$engineRelease='20261226-R7'
$edition = (Get-Content -LiteralPath (Join-Path $base 'edition.txt') -Raw -Encoding UTF8).Trim().ToLowerInvariant()
if($edition -notin @('basic','pro')){[Windows.Forms.MessageBox]::Show('软件版本文件无效，请重新完整安装。','机器人部署')|Out-Null;exit 2}
$appRoot=Split-Path $base -Parent
$launcher=Join-Path $appRoot '机器人部署.exe'
$oldEntry=Join-Path $appRoot ('BotPilot'+'.exe')
if($env:BOTPILOT_EXE -and $env:BOTPILOT_EXE -ieq $oldEntry){
 [Windows.Forms.MessageBox]::Show('旧入口已停用，请双击同目录的机器人部署.exe。','机器人部署')|Out-Null
 exit 2
}
if(Test-Path -LiteralPath $oldEntry){[Windows.Forms.MessageBox]::Show('检测到旧入口。请只用机器人部署.exe，旧文件可在备份后移出。','机器人部署')|Out-Null}
$isPro = ($edition -ne 'basic')
$cfgPath = Join-Path $base 'bot-config.json'
$dataDir = Join-Path $base 'astrbot-data'
 . (Join-Path $base 'credentials.ps1')
. (Join-Path $base 'license-guard.ps1')
. (Join-Path $base 'install-flow.ps1')
$script:launchProcess=$null
$script:lastReopen=[DateTime]::MinValue

$guiSha=[Security.Cryptography.SHA256]::Create()
try{$guiKey=[BitConverter]::ToString($guiSha.ComputeHash([Text.Encoding]::UTF8.GetBytes($base.ToLowerInvariant()))).Replace('-','')}finally{$guiSha.Dispose()}
$guiMutex=New-Object Threading.Mutex($false,('Local\BotPilotGUI_'+$guiKey))
$guiOwned=$false
try{$guiOwned=$guiMutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$guiOwned=$true}
if(-not $guiOwned){try{(New-Object -ComObject WScript.Shell).AppActivate('机器人部署 ·')|Out-Null}catch{};[System.Windows.Forms.MessageBox]::Show('软件已经打开，请回到原来的窗口。','机器人部署')|Out-Null;$guiMutex.Dispose();exit 0}
$updateDir=Join-Path $appRoot '.bp-update'
$updateJournal=Join-Path $updateDir 'journal.json'
$script:updatePathSafe=(-not (Test-BPLink $updateDir))
$updateLock=Join-Path $updateDir 'lock'
if($script:updatePathSafe -and (Test-Path -LiteralPath $updateLock -PathType Leaf) -and -not (Test-BPLink $updateLock)){
 try{$probe=[IO.File]::Open($updateLock,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None);$probe.Dispose()}
 catch{[Windows.Forms.MessageBox]::Show('已有签名升级任务，等待完成后软件会重新打开。','机器人部署')|Out-Null;try{$guiMutex.ReleaseMutex()}catch{};$guiMutex.Dispose();exit 2}
}
$updatePython=Join-Path $base '.runtime/venv/Scripts/python.exe'
if($script:updatePathSafe -and (Test-Path -LiteralPath $updateJournal -PathType Leaf)){
 try{
  if(-not(Test-Path -LiteralPath $updatePython -PathType Leaf)){throw 'missing'}
  $recoverScript=Join-Path $updateDir 'recovery.py'
  if(-not(Test-Path -LiteralPath $recoverScript -PathType Leaf) -or (Test-BPLink $recoverScript)){throw 'missing'}
  $raw=& $updatePython $recoverScript recover --root $appRoot 2>$null
  $recovery=$raw|ConvertFrom-Json
  if($recovery.ok -ne $true){throw 'recover'}
  [Windows.Forms.MessageBox]::Show('发现上次升级中断，已按校验备份恢复程序文件。请重新打开软件。','升级恢复')|Out-Null
 }catch{[Windows.Forms.MessageBox]::Show('升级尚未完成，或另一个更新任务仍在运行。请等待它退出，再双击“升级恢复.cmd”；不要覆盖原目录。','升级恢复')|Out-Null}
 try{$guiMutex.ReleaseMutex()}catch{};$guiMutex.Dispose();exit 2
}
$ghMirrors = @()
$pypiMirrors = @('https://pypi.tuna.tsinghua.edu.cn/simple','https://mirrors.aliyun.com/pypi/simple/','https://pypi.mirrors.ustc.edu.cn/simple/','https://mirrors.cloud.tencent.com/pypi/simple/','https://pypi.org/simple')

# ---------------- helpers ----------------
function New-Label($parent,$text,$x,$y,$w){
  $l = New-Object System.Windows.Forms.Label
  $l.Text=$text; $l.Location=New-Object System.Drawing.Point($x,$y); $l.Size=New-Object System.Drawing.Size($w,22)
  $parent.Controls.Add($l); return $l
}
function New-Text($parent,$x,$y,$w,$h,$multi){
  $t = New-Object System.Windows.Forms.TextBox
  $t.Location=New-Object System.Drawing.Point($x,$y); $t.Size=New-Object System.Drawing.Size($w,$h)
  if($multi){ $t.Multiline=$true; $t.ScrollBars='Vertical'; $t.WordWrap=$true }
  $parent.Controls.Add($t); return $t
}
function New-Button($parent,$text,$x,$y,$w,$h){
  $b = New-Object System.Windows.Forms.Button
  $b.Text=$text; $b.Location=New-Object System.Drawing.Point($x,$y); $b.Size=New-Object System.Drawing.Size($w,$h)
  $parent.Controls.Add($b); return $b
}
function New-Check($parent,$text,$x,$y,$w,$checked){
  $c = New-Object System.Windows.Forms.CheckBox
  $c.Text=$text; $c.Location=New-Object System.Drawing.Point($x,$y); $c.Size=New-Object System.Drawing.Size($w,24); $c.Checked=$checked
  $parent.Controls.Add($c); return $c
}
function Msg($text){ [System.Windows.Forms.MessageBox]::Show($text,'机器人软件') | Out-Null }
function Port-Open($port){
  $c=New-Object Net.Sockets.TcpClient
  try { $t=$c.ConnectAsync('127.0.0.1',[int]$port); return ($t.Wait(400) -and $c.Connected) }
  catch { return $false }
  finally { $c.Dispose() }
}
function Open-RootScript([ValidateSet('install.ps1','start.ps1','diagnostics.ps1')][string]$name,[string]$mode=''){
  if($script:backupTask){Msg '请等待备份核验结束。';return}
  $p = Join-Path $base $name
  try {
    if(-not (Test-Path -LiteralPath $p -PathType Leaf)){ throw 'missing' }
    if($name -ne 'diagnostics.ps1' -and $script:launchProcess -and -not $script:launchProcess.HasExited){Msg '已有安装或启动窗口正在工作，请等它完成；不用重复点击。';return}
    if($name -ne 'diagnostics.ps1' -and -not $script:licenseActive){[void](Show-Activation -Force);return}
    if($name -eq 'install.ps1' -and $mode -eq '-Confirmed'){
      $ask=[Windows.Forms.MessageBox]::Show('允许从官方及国内镜像下载并安装机器人引擎？下载可能需要几分钟。','安装确认',[Windows.Forms.MessageBoxButtons]::YesNo)
      if($ask -ne [Windows.Forms.DialogResult]::Yes){$lblStatus.Text='已取消安装，可点①重试。';return}
    }
    if($name -in @('install.ps1','start.ps1')){$mode+=' -NoPause'}
    $job=Start-BPTask $base $name $mode
    if($name -eq 'diagnostics.ps1'){$script:diagTask=$job}
    else{$script:bpTask=$job;$script:launchProcess=$job.process;$btnInstall.Enabled=$false;$homeButtons[0].Enabled=$false;$lblStatus.Text='正在启动并复核授权…'}
  }catch{[void](Write-BPEvent $base E_LAUNCH '无法启动脚本。');$lblStatus.Text='启动失败，请检查路径、权限与系统防护记录。';Msg $lblStatus.Text}
}
function Open-Url($url){ Start-Process $url }


$script:licenseActive=$false
$script:licenseBusy=$false
$script:licenseCooldownUntil=[DateTime]::MinValue
function Invoke-License([ValidateSet('status','activate','refresh','support','bind-robot','support-status','support-delete','public-config')][string]$op,[hashtable]$req=@{}){
 if($script:licenseBusy){return @{ok=$false;active=$false;message='已有请求，请稍候。'}}
 if($op -ne 'status' -and [DateTime]::UtcNow -lt $script:licenseCooldownUntil){return @{ok=$false;active=$false;error_code='RATE_LIMIT';message='操作过于频繁，请等待约一分钟后再试。'}}
 if(-not (Test-Path -LiteralPath $launcher -PathType Leaf)){return @{ok=$false;active=$false;message='授权组件未完成部署，请联系维护者。'}}
 $script:licenseBusy=$true;$p=$null
 try{
  $si=New-Object Diagnostics.ProcessStartInfo
  $si.FileName=$launcher;$si.Arguments=('--license '+$op);$si.WorkingDirectory=$appRoot
  $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardInput=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
  $si.StandardOutputEncoding=[Text.Encoding]::UTF8;$si.StandardErrorEncoding=[Text.Encoding]::UTF8
  $p=[Diagnostics.Process]::Start($si)
  $out=$p.StandardOutput.ReadToEndAsync();$err=$p.StandardError.ReadToEndAsync()
  $bytes=[Text.Encoding]::UTF8.GetBytes(($req|ConvertTo-Json -Compress -Depth 8)+"`n")
  try{if($op -notin @('status','refresh','public-config')){$p.StandardInput.BaseStream.Write($bytes,0,$bytes.Length)};$p.StandardInput.Close()}finally{[Array]::Clear($bytes,0,$bytes.Length)}
  if(-not $p.WaitForExit(30000)){try{$p.Kill()}catch{};return @{ok=$false;active=$false;message='服务器响应超时，请检查网络后重试。请先查询记录，避免重复。'}}
  if($p.ExitCode -ne 0){throw 'license process'}
  $res=$out.Result|ConvertFrom-Json -ErrorAction Stop
  if([string]$res.error_code -in @('RATE_LIMIT','RATE_LIMITED','TOO_MANY_REQUESTS')){$script:licenseCooldownUntil=[DateTime]::UtcNow.AddSeconds(60)}
  return $res
 }catch{return @{ok=$false;active=$false;message='服务器连接失败或授权组件未部署。请检查网络，或回闲鱼订单联系客服。'}}
 finally{if($p){$p.Dispose()};$script:licenseBusy=$false;$req=$null}
}
function Show-Support {
 $d=New-Object Windows.Forms.Form;$d.Text='机器人部署 售后说明 / 机器人客服';$d.StartPosition='CenterScreen';$d.Size=New-Object Drawing.Size(810,810);$d.AutoScroll=$true;try{$d.Icon=[Drawing.Icon]::ExtractAssociatedIcon($launcher)}catch{};$d.Font=New-Object Drawing.Font('Microsoft YaHei UI',10)
 $faq=New-Text $d 20 20 750 232 $true;$faq.ReadOnly=$true
 $faq.Text=@'
售后说明（交易规则以闲鱼订单为准）
提供安装、设置、软件故障与掉线重扫指导。封号、客户 API 欠费、服务商故障和违规用途不在承诺范围内。退款、升级和时限请回闲鱼订单确认。不承诺终身服务。
常见问题：
下载慢：等待换源，失败后点①重试，保留已核验缓存。
扫码过期或掉线：退出原扫码窗口，点③重扫。
不回复：查③连接和回执、④服务商和余额。群聊需 @。
后台登不上：用原 Windows 用户点②找回已保存账密；端口占用先关旧后台，不必重置。
安全软件拦截：暂停并核实来源和哈希，不关闭防护。
微信扫码回复暂未开放。不要发送密钥或验证码。
机器人客服 24 小时回复。交易和退款问题请回闲鱼订单联系卖家。
'@
 $history=New-Text $d 20 264 750 155 $true;$history.ReadOnly=$true
 New-Label $d '在这里输入问题（发送前可预览）' 20 425 750|Out-Null
 $inputBox=New-Text $d 20 456 750 72 $true
 New-Label $d '勿填写手机号、QQ号、密码、API Key、验证码、订单或支付信息。' 20 535 750|Out-Null
 $send=New-Button $d '发送给机器人客服' 20 568 220 42
 $diag=New-Button $d '预览脱敏诊断' 250 568 240 42
 $clear=New-Button $d '清空本机聊天' 500 568 220 42
 $receipt=New-Text $d 20 623 320 31 $false
 $receipt.UseSystemPasswordChar=$true
 $getTicket=New-Button $d '查询记录' 350 620 180 36
 $deleteTicket=New-Button $d '删除服务端记录' 540 620 230 36
 New-Label $d '记录凭证（可粘贴旧凭证查询或删除；请勿公开分享）' 20 662 520|Out-Null
 $copyReceipt=New-Button $d '复制凭证' 600 658 165 30
 $copyReceipt.Add_Click({if($receipt.Text.Trim()){[Windows.Forms.Clipboard]::SetText($receipt.Text);Msg '已复制私密记录凭证，请自行妥善保存。'}})
 $aiChoice=New-Check $d '机器人客服，可联网刷新公告。' 20 690 750 $false
 $aiChoice.Enabled=$false;$aiChoice.Visible=$false
 $fetchFAQ=New-Button $d '联网刷新售后说明与公告' 20 724 280 36
 $fetchFAQ.Add_Click({
   $aiChoice.Enabled=Get-BPAIFlag;$aiChoice.Visible=$aiChoice.Enabled;$aiChoice.Checked=$aiChoice.Enabled
   $aiChoice.Text=if($aiChoice.Enabled){'同意机器人客服回复我的问题（已脱敏，回答可能有误）'}else{'机器人客服暂不可用，仅显示常见问题'}
   $r=Invoke-License 'public-config'
   if($r.ok -eq $true){
     $label=if($r.after_sales){[string]$r.after_sales}else{'售后说明暂未下发'}
     $items=@();if($r.faq){$r.faq.PSObject.Properties|ForEach-Object{$items+=($_.Name+'：'+[string]$_.Value)}}
     $faq.Text=($label+"

"+($items -join "
")+"
公告："+[string]$r.announcement+"



本机微信状态：官方扫码联调，未通过真机回复验收；不索要微信密码或验证码。")
   }else{Msg '未连接到正式服务器，继续使用本地售后说明。'}
 })

 $clear.Add_Click({$history.Clear();$inputBox.Clear();$receipt.Clear()})
 $getTicket.Add_Click({
  if(-not $receipt.Text.Trim() -or $receipt.Text.Length -gt 512){Msg '请填写记录凭证。';return}
  $r=Invoke-License 'support-status' @{receipt=$receipt.Text.Trim()}
  if($r.ok -eq $true){
   $status=if($r.status){[string]$r.status}elseif($r.ticket.status){[string]$r.ticket.status}else{'查询成功'}
   $reply=if($r.reply){[string]$r.reply}elseif($r.ticket.reply){[string]$r.ticket.reply}else{''}
   $history.AppendText(("记录状态："+$status+[Environment]::NewLine+$reply+[Environment]::NewLine))
  }else{Msg '无法查询该记录；请核对凭证，或回闲鱼订单联系卖家。'}
 })
 $deleteTicket.Add_Click({
  if(-not $receipt.Text.Trim() -or $receipt.Text.Length -gt 512){Msg '请填写记录凭证。';return}
  $yes=[Windows.Forms.MessageBox]::Show('确认删除该记录在客服服务端的记录？此操作不可撤销。','删除记录记录',[Windows.Forms.MessageBoxButtons]::YesNo)
  if($yes -ne [Windows.Forms.DialogResult]::Yes){return}
  $r=Invoke-License 'support-delete' @{receipt=$receipt.Text.Trim()}
  if($r.ok -eq $true){$receipt.Clear();$history.Clear();Msg '服务器已确认删除该记录记录。'}else{Msg '服务器没有确认删除，请稍后重试。'}
 })
 $send.Add_Click({
  $q=$inputBox.Text.Trim()
  if(-not $q -or $q.Length -gt 1000){Msg '请填写 1–1000 字的普通问题。';return}
  $q=Protect-BPQuestion $q
  $allowAI=($aiChoice.Enabled -and $aiChoice.Checked -and (Get-BPAIFlag))

  $route=if($allowAI){'机器人客服会直接回复。'}else{'机器人客服暂不可用，将显示常见问题指引。'}
  $yes=[Windows.Forms.MessageBox]::Show(('将发送以下问题给机器人客服。' + $route + '不会上传本机聊天记录。'+[Environment]::NewLine+$q),'发送前确认',[Windows.Forms.MessageBoxButtons]::YesNo)
  if($yes -ne [Windows.Forms.DialogResult]::Yes){return}
  $history.AppendText("你：$q`r`n");$inputBox.Clear()
  $send.Enabled=$false;$history.AppendText("正在提交，请稍候（最多 30 秒）…`r`n");$history.Refresh()
  $r=Invoke-License 'support' @{message=$q;step='support';error_code='';consent=$true;model_consent=$allowAI}
  $send.Enabled=$true
  if(-not $r.ok){$inputBox.Text=$q;$history.AppendText("机器人客服暂时没回上，请稍后再试。`r`n");return}
  if($r.ticket_id -and $r.receipt){$history.AppendText("已收到，机器人客服回复如下。`r`n")}
  $reply=if($r.ok -eq $true -and $r.reply){[string]$r.reply}else{'在线客服当前无法确认已接单，请使用上方 FAQ 或回闲鱼订单联系。'}
  $mode='机器人客服'
  $history.AppendText("${mode}：$reply`r`n");if($r.receipt){$receipt.Text=[string]$r.receipt};if($r.ticket_id){$history.AppendText(('记录：'+[string]$r.ticket_id+"`r`n"))}
 })
 $diag.Add_Click({
  $codes=@()
  foreach($name in @('install.log','startup.log','setup-status.log','wechat-preflight.log')){
   try{Get-Content -LiteralPath (Join-Path $base $name) -Tail 20 -ErrorAction Stop|ForEach-Object{if($_ -match '\b[IEW]_[A-Z0-9_]{2,40}\b'){$codes+=$Matches[0]}}}catch{}
  }
  $safe=@{version=$release;os=[Environment]::OSVersion.Version.ToString();codes=@($codes|Select-Object -Last 20)}
  $preview=$safe|ConvertTo-Json -Depth 3
  $yes=[Windows.Forms.MessageBox]::Show(("仅以下诊断字段将上传；没有路径、账号、Key、手机号、聊天记录。`r`n"+$preview),'脱敏预览',[Windows.Forms.MessageBoxButtons]::YesNo)
  if($yes -eq [Windows.Forms.DialogResult]::Yes){$r=Invoke-License 'support' @{message='请帮助分析脱敏诊断。';step='support';error_code='';diagnostic=$preview;model_consent=($aiChoice.Enabled -and $aiChoice.Checked);consent=$true};if($r.ok -eq $true -and $r.reply){$mode='机器人客服';$history.AppendText("${mode}："+[string]$r.reply+"`r`n");if($r.receipt){$receipt.Text=[string]$r.receipt}}else{Msg '暂未确认服务器收到诊断；请通过闲鱼订单联系。'}}
 })
 try{[void]$d.ShowDialog()}finally{$d.Dispose()}
}
function Show-Activation([switch]$Force){
 $script:licenseActive=$false
 $r=if($Force){@{message='请重新输入邀请码，或关闭后重新打开软件。'}}else{Invoke-License 'status'}
 if(Test-LicenseResult $r){$script:licenseTier=[string]$r.tier;$script:proEnabled=($r.pro_enabled -eq $true);$script:licenseActive=$true;return $true}
 [void](Write-BPEvent $base E_LICENSE_REQUIRED '未激活或授权无效，退出码 41。请填邀请码。')
 $d=New-Object Windows.Forms.Form;$d.Text='机器人部署 · 邀请码激活';$d.Size=New-Object Drawing.Size(620,410);try{$d.Icon=[Drawing.Icon]::ExtractAssociatedIcon($launcher)}catch{};$d.StartPosition='CenterScreen';$d.Font=New-Object Drawing.Font('Microsoft YaHei UI',10)
 $heading=New-Label $d '欢迎使用 机器人部署' 24 22 550;$heading.Font=New-Object Drawing.Font('Microsoft YaHei UI',22,[Drawing.FontStyle]::Bold);$heading.Height=46
 New-Label $d ('全功能版 · 一码一机一机器人账号，换机请联系售后。') 24 79 560|Out-Null
 New-Label $d '激活会传邀请码、设备指纹、版本和档位；不传密码、Key、手机号。' 24 115 560|Out-Null
 $code=New-Text $d 24 153 552 36 $false;$code.UseSystemPasswordChar=$true
 $activate=New-Button $d '激活软件' 24 203 260 48
 $support=New-Button $d '售后说明 / 在线客服' 300 203 276 48
 $status=New-Label $d '请输入购买后获得的邀请码。未激活不能安装或登录机器人。' 24 268 552;$status.Height=76
 if($r.message){$status.Text=[string]$r.message}
 $support.Add_Click({Show-Support})
 $activate.Add_Click({
  if(-not $code.Text.Trim() -or $code.Text.Length -gt 200){$status.Text='请输入有效邀请码。';return}
  $activate.Enabled=$false;$status.Text='正在联网激活，请稍候（最多 30 秒）…';$status.Refresh()
  try{$r=Invoke-License 'activate' @{code=$code.Text.Trim()};$code.Clear()
   if(Test-LicenseResult $r){$script:licenseTier=[string]$r.tier;$script:proEnabled=($r.pro_enabled -eq $true);$script:licenseActive=$true;$d.DialogResult=[Windows.Forms.DialogResult]::OK}else{$status.Text=switch -Regex ([string]$r.error_code){
    '^(DEVICE_BOUND|DEVICE_MISMATCH|MACHINE_BOUND|ALREADY_BOUND)$' {'已绑定其他设备，请回原设备或联系售后。'}
    '^(INVALID_CODE|CODE_INVALID|INVALID_INVITE|INVITE_INVALID)$' {'邀请码无效，请核对后重新输入。'}
    'TIMEOUT' {'服务器响应超时，请稍后重试。'}
    'NETWORK|CONNECT' {'连接失败，请检查网络后重试。'}
    default {if($r.message){[string]$r.message}else{'激活失败，请核对邀请码与版本。'}}
   }}
  }finally{$activate.Text='重新激活';$activate.Enabled=$true}
 })
 try{[void]$d.ShowDialog();return $script:licenseActive}finally{$code.Clear();$d.Dispose()}
}

if(-not (Show-Activation)){if($guiOwned){$guiMutex.ReleaseMutex()};$guiMutex.Dispose();exit 0}
$isPro=$script:proEnabled
# ---------------- form ----------------
$form = New-Object System.Windows.Forms.Form
try{$form.Icon=[Drawing.Icon]::ExtractAssociatedIcon($launcher)}catch{}
$form.Text = '机器人部署 · 全功能版（文字/人设/语音/表情包/生图）'
$form.Text += ' | '+$release
$form.Size = New-Object System.Drawing.Size(900,760)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI',10)

$tabs = New-Object System.Windows.Forms.TabControl
$tabs.Dock = 'Fill'
$form.Controls.Add($tabs)
function New-Tab($title){
  $p = New-Object System.Windows.Forms.TabPage; $p.Text=$title; $p.AutoScroll=$true
  $tabs.TabPages.Add($p); return $p
}
$tabHome = New-Tab '首页'
$tabAccount=New-Tab '账号密码'
$tabCfg  = New-Tab 'API与人设'
$tabQQ   = New-Tab 'QQ扫码登录'
$script:wechatOpen=$false # Opt11: not released; preserve implementation for future authorized testing.
$tabWX   = New-Tab '微信扫码绑定'
$tabPlug = New-Tab '插件与扩展'
$tabHelp = New-Tab '日志与帮助'
if(-not $isPro -or -not $script:wechatOpen){$tabs.TabPages.Remove($tabWX)}
if(-not $isPro){$tabs.TabPages.Remove($tabPlug)}

# ---------------- home ----------------
New-Label $tabAccount ('机器人部署 '+$release+' | 自动准备并打开机器人后台') 20 12 820 | Out-Null
$lu=New-Label $tabAccount '用户名：' 20 45 100;$lu.Font=New-Object System.Drawing.Font('Microsoft YaHei UI',14,[System.Drawing.FontStyle]::Bold);$lu.Size=New-Object System.Drawing.Size(100,32)
$txtDashUser=New-Text $tabAccount 125 40 425 34 $false;$txtDashUser.ReadOnly=$true;$txtDashUser.Font=New-Object System.Drawing.Font('Consolas',17)
$btnCopyUser=New-Button $tabAccount '复制用户名' 565 40 130 34
$btnCustomDash=New-Button $tabAccount '自定义账号密码' 705 38 135 38
$btnCustomDash.Font=New-Object System.Drawing.Font('Microsoft YaHei UI',11,[System.Drawing.FontStyle]::Bold)
$btnCustomDash.BackColor=[System.Drawing.Color]::LightSkyBlue
$lp=New-Label $tabAccount '密码：' 20 91 105;$lp.Font=New-Object System.Drawing.Font('Microsoft YaHei UI',14,[System.Drawing.FontStyle]::Bold);$lp.Size=New-Object System.Drawing.Size(100,32)
$txtDashPassword=New-Text $tabAccount 125 86 455 35 $false;$txtDashPassword.ReadOnly=$true;$txtDashPassword.UseSystemPasswordChar=$true;$txtDashPassword.Font=New-Object System.Drawing.Font('Consolas',15)
$btnCopyDash=New-Button $tabAccount '复制密码' 590 86 110 35
$btnResetDash=New-Button $tabAccount '重置后台密码' 705 86 135 35
$btnResetDash.BackColor=[System.Drawing.Color]::LightGoldenrodYellow
$lblPassword=New-Label $tabAccount '首次安装会自动生成强密码；截图请打码。' 20 132 820
$lblPassword.ForeColor=[System.Drawing.Color]::DarkRed
New-Label $tabAccount '后台地址：http://127.0.0.1:6185   用原 Windows 用户在本页找回，不写明文文件。' 20 160 820|Out-Null
$btnCredFolder=New-Button $tabAccount '找回说明文件夹' 655 192 185 34
$lblStatus=New-Label $tabAccount '尚未启动，点①安装或启动。' 20 199 625
$lblStatus.Font=New-Object System.Drawing.Font('Microsoft YaHei UI',13,[System.Drawing.FontStyle]::Bold)
$lblStatus.Size=New-Object System.Drawing.Size(625,32)
$btnInstall=New-Button $tabAccount '安装 / 一键重启' 20 244 165 40
$btnWeb=New-Button $tabAccount '重新打开后台' 195 244 185 40
$btnSpeed=New-Button $tabAccount '离线安装' 390 244 145 40
$btnDiag=New-Button $tabAccount '一键诊断' 545 244 185 40
$btnFolder=New-Button $tabAccount '文件夹' 740 244 95 40
New-Label $tabAccount '进度与诊断（请勿发送原始配置、账密或二维码）' 20 305 820 | Out-Null
$txtLog=New-Text $tabAccount 20 334 820 280 $true;$txtLog.ReadOnly=$true
$script:lastCredStamp=''
$script:localCred=$null
$script:credentialChangeUntil=[DateTime]::MinValue
$script:credentialChangeStamp=''
function Get-CredentialChangeBusy {
 $paths=Get-BPCredentialPaths $dataDir
 $control=Join-Path $base 'botpilot-control.request'
 $saved=Get-BPCredential $dataDir
 # A submitted change remains busy until a different disk-verified stamp is committed.
 if($script:credentialChangeUntil -gt [DateTime]::UtcNow){
  if($saved -and $saved.nativeStamp -ne $script:credentialChangeStamp -and -not (Test-Path -LiteralPath $paths.custom) -and -not (Test-Path -LiteralPath $paths.pending)){$script:credentialChangeUntil=[DateTime]::MinValue}
  else{return $true}
 }
 # Covers closing/reopening UI while a staged request is being applied. An old
 # abandoned staging file cannot prevent explicit recovery forever.
 foreach($p in @($control,$paths.custom,$paths.pending)){
  try{$item=Get-Item -LiteralPath $p -ErrorAction Stop;if(([DateTime]::UtcNow-$item.LastWriteTimeUtc).TotalSeconds -lt 180){return $true}}catch{}
 }
 if($script:launchProcess -and -not $script:launchProcess.HasExited -and -not (Get-OwnerRunning)){return $true}
 return $false
}
function Begin-CredentialChange {
 $c=Get-BPCredential $dataDir
 $script:credentialChangeStamp=if($c){$c.nativeStamp}else{''}
 $script:credentialChangeUntil=[DateTime]::UtcNow.AddMinutes(3)
 $btnResetDash.Enabled=$false;$btnCustomDash.Enabled=$false
 if($restoreInitial){$restoreInitial.Enabled=$false}
}
function Refresh-CredentialView([switch]$Force){
 $paths=Get-BPCredentialPaths $dataDir
 $stamp=''
 foreach($p in @($paths.saved,$paths.pending,$paths.custom,(Join-Path $dataDir 'data/cmd_config.json'),(Join-Path $base 'botpilot-running.json'))){
  try{$item=Get-Item -LiteralPath $p -ErrorAction Stop;$stamp+=($item.LastWriteTimeUtc.Ticks.ToString()+';')}catch{$stamp+='missing;'}
 }
 $busy=Get-CredentialChangeBusy
 $btnResetDash.Enabled=-not $busy;$btnCustomDash.Enabled=-not $busy
 if($restoreInitial){$restoreInitial.Enabled=-not $busy}
 if($busy){$btnResetDash.Text='正在保存…'}else{$btnResetDash.Text='重置后台密码'}
 if(-not $Force -and $script:lastCredStamp -eq $stamp -and (-not $script:localCred -or (Get-OwnerRunning))){return}
 $script:lastCredStamp=$stamp
 # Display disk-native verified and DPAPI-unsealed data, independent of live login.
 $script:localCred=Get-BPCredential $dataDir
 $hasConfig=Test-Path -LiteralPath (Join-Path $dataDir 'data/cmd_config.json') -PathType Leaf
 $txtDashUser.Text=if($hasConfig){Get-BPConfigUsername $dataDir}else{''}
 if($script:localCred){$txtDashUser.Text=$script:localCred.username}
 $btnCopyUser.Enabled=-not [string]::IsNullOrWhiteSpace($txtDashUser.Text)
 if($script:localCred){
  $txtDashPassword.Text=$script:localCred.password;$btnCopyDash.Enabled=$true
  $lblPassword.Text='磁盘已核验并安全保存；运行中登录尚未核验。截图请打码。'
  if(Get-BPVerifiedCredential $dataDir){
   $lblPassword.Text='已通过运行中后台真实登录核验。截图请打码。'
   try{$liveState=Get-Content -LiteralPath (Join-Path $base 'botpilot-running.json') -Raw -Encoding UTF8|ConvertFrom-Json;if($liveState.auth -eq 'totp_required'){$lblPassword.Text='账号密码已核验，仍需在浏览器完成双重验证。'}elseif($liveState.auth -eq 'setup_required'){$lblPassword.Text='账号密码已核验，浏览器仍要求首次安全设置。'}elseif($liveState.owner -eq 'owner_probable'){$lblPassword.Text='后台登录成功；系统监听信息不全，已通过本次引擎挑战辅助核验。截图请打码。'}}catch{}
  }else{
   try{$liveState=Get-Content -LiteralPath (Join-Path $base 'botpilot-running.json') -Raw -Encoding UTF8|ConvertFrom-Json
    switch($liveState.auth){
     'owner_foreign' {$lblPassword.Text='密码已保存；端口被其他服务占用。关闭旧后台后点①，不必重置。'}
     'owner_dead' {$lblPassword.Text='密码已保存；引擎已退出，点①重启。'}
     'owner_time' {$lblPassword.Text='密码已保存；启动记录不符，正常关闭旧后台后点①。'}
     'owner_unknown' {$lblPassword.Text='密码已保存；监听归属待确认。点①重启或导出诊断，不必重置。'}
     'auth_rate_limited' {$lblPassword.Text='密码已保存；原生登录限流，稍等即可重试，不需重置。'}
     'auth_rejected' {$lblPassword.Text='密码已保存；后台拒绝登录。先手动试用，确实无效再确认重置。'}
    }
   }catch{}
  }
 }else{
  $txtDashPassword.Text='';$btnCopyDash.Enabled=$false
  if($hasConfig){$lblPassword.Text='未找到与磁盘配置相符的本机凭据。首选找回；原 Windows 用户可确认重置。'}
  else{$lblPassword.Text='首次安装会自动生成强密码并显示在这里。截图请打码。'}
 }
}
function Get-OwnerRunning {
 try{
  $statePath=Join-Path $base 'botpilot-running.json'
  if(-not (Test-Path -LiteralPath $statePath -PathType Leaf)){return $false}
  $state=Get-Content -LiteralPath $statePath -Raw -Encoding UTF8|ConvertFrom-Json
  if($state.release -ne $engineRelease){return $false}
  $proc=Get-Process -Id ([int]$state.pid) -ErrorAction Stop
  if(-not (Test-BPProcessStamp $proc ([string]$state.started))){return $false}
  $child=Get-Process -Id ([int]$state.child) -ErrorAction Stop
  if(-not (Test-BPProcessStamp $child ([string]$state.childTicks))){return $false}
  return (Port-Open 6185)
 }catch{return $false}
}
function Request-Backend {
 if(([DateTime]::UtcNow-$script:lastReopen).TotalSeconds -lt 4){return}
 $script:lastReopen=[DateTime]::UtcNow
 if(Get-OwnerRunning){
  [IO.File]::WriteAllText((Join-Path $base 'botpilot-open.request'),'open')
  $lblStatus.Text='正在重新打开后台……'
 }elseif(Port-Open 6185){
  Msg '6185 已有其他版本或其他进程的后台，软件不会把本机密码交给未知服务。请正常关闭旧窗口后再打开本软件。'
 }else{
  $lblStatus.Text='正在准备并启动机器人……'
  Open-RootScript 'install.ps1' '-Confirmed'
 }
}
function Request-Reset {
 if((Get-CredentialChangeBusy) -or $script:actionProcess){Msg '已有账密或设置操作正在进行，请等待；不要重复重置。';return $false}
 if(-not (Test-BPOwner $dataDir)){Msg '请先完成安装并使用原 Windows 用户。无法核验原凭据时请联系售后，不会覆盖密码。';return $false}
 $choice=[System.Windows.Forms.MessageBox]::Show('原密码如已显示，请先使用。确认重复重置会生成新密码？只改后台密码，不改机器人配置、人设、API 或聊天记录，保留双重验证。','重置后台密码',[System.Windows.Forms.MessageBoxButtons]::YesNo,[System.Windows.Forms.MessageBoxIcon]::Question)
 if($choice -ne [System.Windows.Forms.DialogResult]::Yes){return $false}
 if(Get-OwnerRunning){
  Begin-CredentialChange
  try{Set-BPCredential $dataDir (Get-BPConfigUsername $dataDir) (New-BotPilotPassword) -Custom
   [IO.File]::WriteAllText((Join-Path $base 'botpilot-control.request'),'custom')
  }catch{$script:credentialChangeUntil=[DateTime]::MinValue;Msg '无法安全提交新密码，请检查目录权限。';return $false}
  $lblStatus.Text='正在正常重启并验证新密码……';return $true}
 if(Port-Open 6185){Msg '检测到不是本版能控制的旧后台；请正常关闭旧窗口，再点重置。不强杀。';return $false}
 $lblStatus.Text='正在安全重置后台密码……'
 Begin-CredentialChange
 Open-RootScript 'start.ps1' '-Mode Reset -ConfirmedReset'
 return $true
}
$btnCopyDash.Add_Click({
 Refresh-CredentialView -Force
 if($script:localCred){[System.Windows.Forms.Clipboard]::SetText($script:localCred.password);$lblStatus.Text='密码已复制；请勿发给别人。'}
})
function Request-CustomPassword {
 if((Get-CredentialChangeBusy) -or $script:actionProcess){Msg '已有账密或设置任务，请等待。';return}
 if(-not (Test-BPOwner $dataDir)){Msg '请先完成安装并使用原 Windows 用户。无法核验原凭据时请联系售后，不会覆盖密码。';return $false}
 if((Port-Open 6185) -and -not (Get-OwnerRunning)){Msg '检测到旧版/未知后台，请先正常关闭旧窗口，再设置。';return}
 if($script:launchProcess -and -not $script:launchProcess.HasExited -and -not (Get-OwnerRunning)){Msg '请先等待后台安装结束，再自定义账密。';return}
 if(-not (Test-Path -LiteralPath (Join-Path $dataDir 'data/cmd_config.json') -PathType Leaf)){Msg '请先完成首次自动安装；自动生成的账密会显示在首页，然后可以改成自己的。';return}
 $dialog=New-Object System.Windows.Forms.Form
 $dialog.Text='自定义用户名和密码';$dialog.Size=New-Object System.Drawing.Size(520,345)
 $dialog.StartPosition='CenterParent';$dialog.Font=New-Object System.Drawing.Font('Microsoft YaHei UI',11)
 $dialog.FormBorderStyle='FixedDialog';$dialog.MaximizeBox=$false;$dialog.MinimizeBox=$false
 New-Label $dialog '用户名（1–32 个字符，支持中文）' 20 16 450|Out-Null
 $u=New-Text $dialog 20 42 465 30 $false;$u.Text=Get-BPConfigUsername $dataDir
 New-Label $dialog '新密码（至少12位，含大写、小写、数字）' 20 82 450|Out-Null
 $pw=New-Text $dialog 20 108 465 30 $false;$pw.UseSystemPasswordChar=$true
 New-Label $dialog '再输入一次新密码' 20 148 450|Out-Null
 $confirm=New-Text $dialog 20 174 465 30 $false;$confirm.UseSystemPasswordChar=$true
 $ok=New-Button $dialog '确认并启动' 20 224 225 46
 $cancel=New-Button $dialog '取消' 260 224 225 46
 $cancel.DialogResult=[System.Windows.Forms.DialogResult]::Cancel;$dialog.CancelButton=$cancel
 $ok.Add_Click({
  if($pw.Text -cne $confirm.Text){Msg '两次密码不同，请重新输入。';return}
  if(-not (Test-BPCustomInput $u.Text $pw.Text)){Msg '用户名1–32字符；密码12–128位、含大写小写字母和数字，不可含换行。';return}
  $dialog.DialogResult=[System.Windows.Forms.DialogResult]::OK
 })
 $dialog.AcceptButton=$ok
 try{
  if($dialog.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK){return}
  if((Port-Open 6185) -and -not (Get-OwnerRunning)){Msg '检测到其他后台；未修改账号。';return}
  if(Get-CredentialChangeBusy){Msg '已有账密任务正在进行。';return}
  Begin-CredentialChange
  Set-BPCredential $dataDir $u.Text $pw.Text -Custom
  $lblStatus.Text='正在应用自定义账号密码……'
  if(Get-OwnerRunning){[IO.File]::WriteAllText((Join-Path $base 'botpilot-control.request'),'custom')}else{Open-RootScript 'start.ps1' '-Mode SetCustom -ConfirmedReset'}
 }catch{$script:credentialChangeUntil=[DateTime]::MinValue;Msg '自定义账密无法安全保存；旧账密未静默覆盖，请一键诊断。'}
 finally{$pw.Text='';$confirm.Text='';$dialog.Dispose()}
}
$btnCustomDash.Add_Click({Request-CustomPassword})
$btnCopyUser.Add_Click({Refresh-CredentialView -Force;if($txtDashUser.Text){[System.Windows.Forms.Clipboard]::SetText($txtDashUser.Text);$lblStatus.Text='用户名已复制。'}})
$btnCredFolder.Add_Click({if(Test-BPLink (Split-Path -LiteralPath (Get-BPReadablePath $dataDir))){Msg '说明目录是链接，已停止。';return};Clear-BPReadableCredential $dataDir;Start-Process explorer.exe -ArgumentList ('"{0}"' -f (Split-Path -LiteralPath (Get-BPReadablePath $dataDir)))})
$btnResetDash.Add_Click({[void](Request-Reset)})
function Request-Install {
 $lblStatus.Text='已点击安装，正在检查环境…';$txtLog.Text='正在检查环境与授权…';$lblStatus.Refresh();$txtLog.Refresh()
 if(-not (Write-BPEvent $base I_CLICK '已点击安装或重启。')){$lblStatus.Text='无法写入安装日志，检查目录权限。';Msg $lblStatus.Text;return}
 if(-not $script:licenseActive){$lblStatus.Text='需要激活，完成后请再点①。';if(Show-Activation -Force){$lblStatus.Text='已激活，请点①重试。'};return}
 if(Get-OwnerRunning){
  try{[IO.File]::WriteAllText((Join-Path $base 'botpilot-control.request'),'restart');$lblStatus.Text='已请求正常重启…'}catch{Msg '无法提交重启，请检查写权限。'}
 }elseif(Port-Open 6185){
  $lblStatus.Text='6185 已占用，请正常退出旧后台再试。';[void](Write-BPEvent $base E_PORT_BUSY $lblStatus.Text);Msg $lblStatus.Text
 }else{Open-RootScript 'install.ps1' '-Confirmed'}
}
$btnInstall.Add_Click({Request-Install})
$btnWeb.Add_Click({Request-Backend})
$btnSpeed.Add_Click({if(Port-Open 6185){Msg '后台运行中，请正常退出后再做离线安装。'}else{Open-RootScript 'install.ps1' '-OfflineOnly'}})
function Export-Diagnostic {
 if([Windows.Forms.MessageBox]::Show('将生成桌面 ZIP，含系统与版本、路径特征、固定事件代码、文件存在性、登录与端口检查结果。不含配置正文、密码、Key 或聊天记录。仅在桌面保存，检查后可发售后。','诊断预览',[Windows.Forms.MessageBoxButtons]::OKCancel) -eq [Windows.Forms.DialogResult]::OK){Open-RootScript 'diagnostics.ps1'}
}
$btnDiag.Add_Click({Export-Diagnostic})
$btnFolder.Add_Click({Start-Process explorer.exe -ArgumentList ('"{0}"' -f $base)})
$timer=New-Object System.Windows.Forms.Timer;$timer.Interval=1500
$script:lastLogWrite=''
$script:raisedReady=$false
$script:frontUntil=[DateTime]::MinValue
function Refresh-Status {
 if($form.TopMost -and [DateTime]::UtcNow -gt $script:frontUntil){$form.TopMost=$false}
 Refresh-CredentialView
 $rows=@()
 foreach($name in @('install.log','startup.log')){
  $p=Join-Path $base $name
  if(Test-Path -LiteralPath $p -PathType Leaf){try{$rows+=@(Get-Content -LiteralPath $p -Encoding UTF8 -Tail 40)}catch{}}
 }
 $rows=@($rows|Sort-Object {($_ -split '\]')[0]})
 if($rows.Count -gt 0){
  $last=($rows|Select-Object -Last 1)
  $stamp=$last+'|'+$rows.Count
  if($stamp -ne $script:lastLogWrite){
   $script:lastLogWrite=$stamp
   $txtLog.Text=(@($rows|ForEach-Object {if($_ -match "\b[IEW]_[A-Z0-9_]{2,40}\b"){$Matches[0]}}) -join [Environment]::NewLine);$txtLog.SelectionStart=$txtLog.Text.Length;$txtLog.ScrollToCaret()
   switch -Regex ($last){
    'E_OPT_BACKUP' {$lblStatus.Text='旧配置备份失败，请检查权限和可用空间。';break}
    'I_LOGIN_OK' {$lblStatus.Text='好了，已经帮你登录后台。';if($script:localCred){$lblPassword.Text='已自动登录，下次手动登录用这个。截图请打码。'};if(-not $script:raisedReady){$script:raisedReady=$true;$form.TopMost=$true;$script:frontUntil=[DateTime]::UtcNow.AddSeconds(4);$form.BringToFront();[void]$form.Activate()};break}
    'I_LOGIN_BEGIN' {$lblStatus.Text='正在打开浏览器并登录后台……';break}
    'W_LOGIN_TOTP' {$lblStatus.Text='请在浏览器完成双重验证。';break}
    'W_LOGIN_SETUP' {$lblStatus.Text='已验证登录，请完成后台首次安全设置。';break}
    'W_LOGIN|W_PASSWORD_UNKNOWN|W_PASSWORD_RECOVERY' {$lblStatus.Text='查看②保存的账密和核验状态，不必重复重置。';break}
    'I_BACKEND_READY' {$lblStatus.Text='机器人后台已就绪，正在准备登录……';break}
    'I_RUN_BEGIN|I_CLI' {$lblStatus.Text='正在启动机器人……';break}
    'I_CUSTOM_PASSWORD' {$lblStatus.Text='自定义账号密码已生效。';break}
    'I_LIVE_AUTH_OK|I_LIVE_REPAIRED' {$lblStatus.Text='已验证当前账密可以登录。';break}
    'W_OWNER_FOREIGN|E_PORT_BUSY' {$lblStatus.Text='端口被占用，请正常退出旧版再点①。';break}
    'W_OWNER_DEAD|W_OWNER_TIME|W_OWNER_TABLE' {$lblStatus.Text='核验归属未通过，重启后台或诊断，不必重置。';break}
    'W_OWNER_PROBABLE' {$lblStatus.Text='本次后台挑战已核验，可以继续配置。';break}
    'W_LIVE_MANUAL_RESET' {$lblStatus.Text='先查看②已保存账密；确实无效才确认重置。';break}
    'W_LIVE_AUTH|W_LIVE_OWNER|W_LIVE_RETRY' {$lblStatus.Text='保存账密仍可查看，运行核验另行进行。';break}
    'I_PASSWORD' {$lblStatus.Text='已准备或保存账密，正在核验后台……';break}
    'I_DOWNLOAD|I_DEPS|I_RUNTIME' {$lblStatus.Text='正在安装机器人引擎（首次需要几分钟）……';break}
    'E_PORT_BUSY' {$lblStatus.Text='后台端口被占用。请正常退出旧版后重试。';break}
    'E_INSTALL_STOP' {$lblStatus.Text='安装停止。检查网络与磁盘后重试，或点一键诊断。';break}
    'E_CHILD_EXIT|E_WAIT_TIMEOUT|E_LICENSE_REQUIRED|E_LAUNCH' {break}
    'I_UV|I_PYTHON|I_ASTRBOT|I_DEP|I_INITIALIZE' {$lblStatus.Text='安装进行中，请查看进度与诊断。';break}
    'E_' {$lblStatus.Text='操作未完成，请点一键诊断查看错误代码。';break}
    default {}
   }
  }
 }
}
$timer.Add_Tick({Refresh-Status})
# User-facing setup, no manual address/port.
New-Label $tabCfg '只粘贴 Key，本机识别来源；多义格式请选择候选，不向多家试探。' 20 16 820|Out-Null
$providers=[ordered]@{'DeepSeek'='deepseek';'通义千问'='qwen';'智谱'='glm';'Kimi'='kimi';'硅基流动'='siliconflow';'腾讯混元 TokenHub'='tencent'}
$helpUrls=@{'DeepSeek'='https://platform.deepseek.com/';'通义千问'='https://help.aliyun.com/zh/model-studio/get-api-key';'智谱'='https://open.bigmodel.cn/';'Kimi'='https://platform.moonshot.cn/';'硅基流动'='https://cloud.siliconflow.cn/account/ak';'腾讯混元 TokenHub'='https://console.cloud.tencent.com/tokenhub'}
New-Label $tabCfg 'Key 所属服务商：' 20 52 200|Out-Null
$cmbProvider=New-Object System.Windows.Forms.ComboBox;$cmbProvider.Location=New-Object System.Drawing.Point(245,48);$cmbProvider.Size=New-Object System.Drawing.Size(250,30);$cmbProvider.DropDownStyle='DropDownList'
foreach($n in $providers.Keys){[void]$cmbProvider.Items.Add($n)};$tabCfg.Controls.Add($cmbProvider)
$btnHelpKey=New-Button $tabCfg '没有 Key？官方入口' 510 47 220 35
$btnHelpKey.Add_Click({if($cmbProvider.SelectedItem){Start-Process $helpUrls[[string]$cmbProvider.SelectedItem]}else{Msg '请先选择服务商。'}})
New-Label $tabCfg '粘贴自己的 API Key：' 20 100 220|Out-Null
$txtApiKey=New-Text $tabCfg 245 96 525 32 $false;$txtApiKey.UseSystemPasswordChar=$true
$keyRules=Get-Content -LiteralPath (Join-Path $base 'api-key-rules.json') -Raw -Encoding UTF8|ConvertFrom-Json
$lblKeyGuess=New-Label $tabCfg '粘贴 Key 后自动识别；确认来源才发送一次测试。' 20 137 820
$script:keyGuess=$null
$script:keyUpdating=$false
$btnShowKey=New-Button $tabCfg '显隐' 775 96 60 32
$btnShowKey.Add_Click({$txtApiKey.UseSystemPasswordChar=-not $txtApiKey.UseSystemPasswordChar})
$pickerModel=New-Object Windows.Forms.ComboBox;$pickerModel.Location=New-Object Drawing.Point(735,48);$pickerModel.Size=New-Object Drawing.Size(100,30);$pickerModel.DropDownStyle='DropDownList';$pickerModel.DropDownWidth=360;$tabCfg.Controls.Add($pickerModel)
$cmbProvider.Add_SelectedIndexChanged({
 $pickerModel.Items.Clear()
 $id=if($cmbProvider.SelectedItem){$providers[[string]$cmbProvider.SelectedItem]}else{''}
 $rule=@($keyRules.rules|Where-Object {$_.id -eq $id})|Select-Object -First 1
 if($rule){[void]$pickerModel.Items.Add('自动推荐');foreach($m in $rule.models){[void]$pickerModel.Items.Add($m)};$pickerModel.SelectedIndex=0;if($apiURL){$apiURL.Text=[string]$rule.url;$apiModel.Text=[string]$rule.models[0]}}
})
$txtApiKey.Add_TextChanged({
 if($script:keyUpdating){return}
 $guess=Get-BPKeyGuess $txtApiKey.Text $keyRules
 $script:keyGuess=$guess
 $cmbProvider.SelectedIndex=-1
 if($guess.status -in @('label','distinct')){
  foreach($n in $providers.Keys){if($providers[$n] -eq $guess.ids[0]){$cmbProvider.SelectedItem=$n;break}}
  $lblKeyGuess.Text='已按本机格式识别：'+[string]$cmbProvider.SelectedItem+'（发送前可更正确认）。'
 }elseif($guess.status -eq 'ambiguous'){
  $names=@($providers.Keys|Where-Object {$providers[$_] -in $guess.ids})
  $lblKeyGuess.Text='这类 Key 多家通用，请确认来源：'+($names -join '、')
 }elseif($guess.status -eq 'unknown'){$lblKeyGuess.Text='来源未识别，请选择服务商或高级 HTTPS 地址。'}
 else{$lblKeyGuess.Text='请粘贴原始 Key，不要粘贴网址或其他内容。'}
 if($guess.extracted){$lblKeyGuess.Text+=' · 已发现配置中的 Key，验证前需确认。'}
})
$templates=[ordered]@{
 '温柔陪聊'=@('warm','你是温柔、体贴的助手，先听对方说完，自然简洁回答。')
 '幽默损友'=@('witty','你是幽默友善的聊天助手，可以善意调侃，尊重对方边界。')
 '学习助手'=@('study','你是耐心学习助手，解释思路并举例，不编造资料。')
 '群聊助手'=@('group','你是友善群聊助手，不泄露他人私密消息，不刷屏。')
 '客服助手'=@('service','你是礼貌客服助手，确认问题并逐步解释，不擅自承诺。')
}
New-Label $tabCfg '选择人设模板：' 20 180 210|Out-Null
$cmbTemplate=New-Object System.Windows.Forms.ComboBox;$cmbTemplate.Location=New-Object System.Drawing.Point(245,176);$cmbTemplate.Size=New-Object System.Drawing.Size(250,30);$cmbTemplate.DropDownStyle='DropDownList'
foreach($n in $templates.Keys){[void]$cmbTemplate.Items.Add($n)};$tabCfg.Controls.Add($cmbTemplate)
$btnRestore=New-Button $tabCfg '恢复模板' 510 175 145 35
$txtPersona=New-Text $tabCfg 20 220 800 145 $true
$cmbTemplate.Add_SelectedIndexChanged({if($cmbTemplate.SelectedItem){$txtPersona.Text=$templates[[string]$cmbTemplate.SelectedItem][1]}})
$cmbTemplate.SelectedIndex=0
$btnRestore.Add_Click({$txtPersona.Text=$templates[[string]$cmbTemplate.SelectedItem][1]})
$btnApply=New-Button $tabCfg '验证并保存（一次测试）' 20 385 250 42
$btnPersona=New-Button $tabCfg '只保存人设' 290 385 180 42
$btnChangeKey=New-Button $tabCfg '更换 Key' 490 385 160 42
$lblSetup=New-Label $tabCfg '等后台启动后即可配置。' 20 445 820;$lblSetup.Size=New-Object System.Drawing.Size(820,50)
$btnChangeKey.Add_Click({$txtApiKey.Text='';$txtApiKey.Focus()})
$chkAutoWizard=New-Check $tabCfg '验证保存成功后启用本机开机自启（可取消，之后可关闭）' 20 505 780 $false
$script:actionProcess=$null;$script:actionOut=$null;$script:actionErr=$null;$script:actionName='';$script:actionStarted=[DateTime]::MinValue;$script:inspectStarted=$false;$script:mediaStarted=$false
function Start-LocalAction([string]$kind,[hashtable]$request,[string]$name){
 if($script:actionProcess){Msg '已有操作，请稍等。';return $false}
 if(-not (Get-OwnerRunning)){Msg '本软件后台尚未启动或旧版占用端口，请点①或正常退出旧版后重试。';return $false}
 $c=Get-BPCredential $dataDir
 if(-not $c){Msg '本机保存的凭据与磁盘配置不符，无法安全配置。请在②找回或在后台完成安全设置；无需反复重置。';return $false}
 try{
  $state=Get-Content -LiteralPath (Join-Path $base 'botpilot-running.json') -Raw -Encoding UTF8|ConvertFrom-Json
  if(-not $state.python -or -not (Test-Path -LiteralPath $state.python -PathType Leaf)){throw 'missing'}
  $si=New-Object Diagnostics.ProcessStartInfo;$si.FileName=$state.python;$si.Arguments=('"{0}"' -f (Join-Path $base 'local_actions.py'));$si.WorkingDirectory=$base
  $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardInput=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true;$si.EnvironmentVariables['PYTHONIOENCODING']='utf-8'
  $script:actionProcess=[Diagnostics.Process]::Start($si);$script:actionOut=$script:actionProcess.StandardOutput.ReadToEndAsync();$script:actionErr=$script:actionProcess.StandardError.ReadToEndAsync()
  $j=@{action=$kind;request=$request;username=$c.username;password=$c.password}|ConvertTo-Json -Compress -Depth 10
  $bytes=[Text.Encoding]::UTF8.GetBytes($j+[Environment]::NewLine);$script:actionProcess.StandardInput.BaseStream.Write($bytes,0,$bytes.Length);$script:actionProcess.StandardInput.BaseStream.Flush();$script:actionProcess.StandardInput.Close();[Array]::Clear($bytes,0,$bytes.Length)
  $j=$null;$c=$null;$script:actionName=$name;$script:actionStarted=[DateTime]::UtcNow;return $true
 }catch{Msg '设置组件未打开，请一键诊断。';return $false}
}
$customAPI=New-Check $tabCfg '高级 · 使用已核实的自定义 OpenAI 兼容 HTTPS 地址和模型（覆盖上方服务商）' 20 545 805 $false
$apiURL=New-Text $tabCfg 20 580 505 30 $false
$apiModel=New-Text $tabCfg 535 580 280 30 $false
$apiURL.Enabled=$false;$apiModel.Enabled=$false
New-Label $tabCfg '左侧为官方 API 根地址（含版本路径），右侧为模型 ID。请勿填写第三方中转地址。' 20 618 830|Out-Null
$customAPI.Add_CheckedChanged({$apiURL.Enabled=$customAPI.Checked;$apiModel.Enabled=$customAPI.Checked;$cmbProvider.Enabled=-not $customAPI.Checked})
$btnApply.Add_Click({
 if(-not $customAPI.Checked -and -not $cmbProvider.SelectedItem){Msg '请选择 Key 属于哪个服务商，防止发送错地方。';return}
 if([string]::IsNullOrWhiteSpace($txtApiKey.Text)){Msg '请粘贴自己的 API Key。';return}
 $guess=Get-BPKeyGuess $txtApiKey.Text $keyRules; if($guess.status -eq 'invalid'){Msg 'Key 格式无效，请重新粘贴。';return}
 if($guess.extracted -and [Windows.Forms.MessageBox]::Show('识别到配置文本中的一个 Key（不显示密文），确定使用它？','提取确认',[Windows.Forms.MessageBoxButtons]::YesNo) -ne [Windows.Forms.DialogResult]::Yes){return}
 $choice=[string]$cmbProvider.SelectedItem
 $extra=@{}
 if($customAPI.Checked){
  $choice=$apiURL.Text.Trim()
  if($choice -cnotmatch '^https://[a-z0-9.-]+[.][a-z]{2,63}(/[A-Za-z0-9._~-]+)*/?$' -or $apiModel.Text.Trim() -notmatch '^[A-Za-z0-9_./:-]{1,128}$'){Msg '请核对 HTTPS 地址及模型名，不接受参数、端口或账户信息。';return}
  $extra=@{custom_url=$choice;model=$apiModel.Text.Trim()};$service='custom'
 }else{$service=$providers[$choice];if($pickerModel.SelectedIndex -gt 0){$extra=@{model=[string]$pickerModel.SelectedItem}}}
 if([Windows.Forms.MessageBox]::Show(('只向 '+$choice+' 发送 Key 和测试请求，可能计费。已有的人设不变，修改人设请点⑤。是否继续？'),'核对来源',[Windows.Forms.MessageBoxButtons]::YesNo) -ne [Windows.Forms.DialogResult]::Yes){return}
 $lblSetup.Text='正在测试并保存……'
 if(-not (Start-LocalAction 'wizard' ($extra+@{op='configure';provider=$service;api_key=$guess.key;template=$templates[[string]$cmbTemplate.SelectedItem][0];persona=$txtPersona.Text;confirm_test=$true}) 'configure')){$lblSetup.Text='本次设置尚未启动，请按刚才提示处理；未消耗外部模型请求。'}
})
$btnPersona.Add_Click({[void](Start-LocalAction 'wizard' @{op='persona';template=$templates[[string]$cmbTemplate.SelectedItem][0];persona=$txtPersona.Text} 'persona')})
# Private QQ reply pilot; retain genuine native QR, never manufacture pixels.
$script:qqProcess=$null
$script:qqModelState='未检查'
$script:qqReceiptCount=0
$script:qqHumanConfirmed=$false
$script:qqAutorecover=$false
$script:qqRestoreAttempts=0
$script:qqRestoreAfter=[DateTime]::MinValue
function Start-NapCatQr {
  if(-not $script:licenseActive){Msg '请先激活机器人部署。';return}
  if(-not(Test-Path -LiteralPath (Join-Path $dataDir 'data/cmd_config.json') -PathType Leaf)){Msg '请先点①安装机器人；初始化后继续③。';$tabs.SelectedTab=$tabAccount;return}
  if($script:qqProcess -and -not $script:qqProcess.HasExited){
    $previous=([string](Get-Content -LiteralPath (Join-Path $base 'qq-reply-stage.txt') -Raw -ErrorAction SilentlyContinue)).Trim()
    if($previous -in @('shell_exit','shell_missing','offline','error')){Stop-QQWeb '扫码已停止；关闭旧窗口后重试。';Msg '请在旧扫码窗口按回车关闭，再点击③。';return}
    if($script:qqWeb -and -not $script:qqWeb.HasExited){$script:qqWeb.StandardInput.WriteLine('refresh');$script:qqWeb.StandardInput.Flush();$lblQQStage.Text='正在向本机组件申请新码。'}else{Msg '组件正在准备或需要原生安全确认，请查看本机原生窗口；不重复启动。'};return
  }
  $ask=[Windows.Forms.MessageBox]::Show('仅本人非商业联调，必须小号低频，封号不包售后，禁止群发、营销、刷量和诈骗。将从第三方存档或代理获取 NapCat v4.18.42 并核验固定哈希，商用许可未确认，真实登录后由授权服务器绑定 QQ 账号摘要（不发送原号码）；模型可能产生您自己的 API 费用。群聊仅明确 @ 时触发。是否继续？','本人回复链联调',[Windows.Forms.MessageBoxButtons]::YesNo)
  if($ask -ne [Windows.Forms.DialogResult]::Yes){return}
  try{
    $p=Join-Path $base 'napcat-qr-personal.ps1'
    if(-not (Test-Path -LiteralPath $p -PathType Leaf)){Msg '扫码联调组件缺失，请完整解压。';return}
    $exe=Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    Stop-QQWeb '正在准备新扫码会话。'
    $script:qqHumanConfirmed=$false;$script:qqReceiptCount=0
    $script:qqProcess=Start-Process -FilePath $exe -WorkingDirectory $base -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $p) -PassThru
    $lblQQStage.Text='准备本机回复链，等待真正二维码。';$script:qqWebAttempted=$false
  }catch{Msg '扫码窗口打不开，请确认完整解压并重试。'}
}
New-Label $tabQQ 'QQ 扫码登录 · 本人回复链联调（真实二维码由 QQ 组件生成）' 20 20 820|Out-Null
New-Label $tabQQ '先正常退出旧电脑 QQ/旧扫码窗口。优先本窗口扫码；原生窗口作为安全确认备选。' 20 55 820|Out-Null
$btnScan=New-Button $tabQQ '生成 QQ 扫码二维码 / 重扫' 20 92 360 48
$btnScan.Add_Click({Start-NapCatQr})
$btnQQRestart=New-Button $tabQQ '重启机器人 / 重新连接' 400 92 350 48
$btnQQRestart.Add_Click({
 if(Get-OwnerRunning){[IO.File]::WriteAllText((Join-Path $base 'botpilot-control.request'),'restart');$lblQQStage.Text='仅重启 机器人部署 自有后台；等待连接恢复。'}
 elseif(Port-Open 6185){Msg '6185 被其他程序占用；请正常关闭冲突后台，不强制结束。'}
 else{Open-RootScript 'start.ps1' '-NoBrowser';$lblQQStage.Text='正在启动本机后台。'}
})
$lblQQStage=New-Label $tabQQ '等待生成二维码。' 20 152 820;$lblQQStage.Height=45
$lblQQLogin=New-Label $tabQQ 'NapCat 登录：待本人扫码' 20 206 820
$lblQQWire=New-Label $tabQQ 'OneBot 连接：待实际握手及授权绑定' 20 245 820
$lblQQReply=New-Label $tabQQ 'AstrBot 回复：待另一个 QQ 发消息实测' 20 284 820
foreach($l in @($lblQQLogin,$lblQQWire,$lblQQReply)){$l.Font=New-Object Drawing.Font('Microsoft YaHei UI',13,[Drawing.FontStyle]::Bold);$l.Height=34;$l.ForeColor=[Drawing.Color]::DarkRed}
$lblQQModel=New-Label $tabQQ '模型 API：未检查（请先在④验证并保存）' 20 328 820;$lblQQModel.Height=42
$lblQQExplain=New-Label $tabQQ '自检：登录→摘要绑定→本机连接→客户 API→用另一 QQ 发“你好”测试；群聊请 @ 机器人。' 20 380 820;$lblQQExplain.Height=58
$btnReceived=New-Button $tabQQ '已收到回复（本人确认）' 20 447 300 42
$btnReceived.Add_Click({Poll-QQReply;if($script:qqReceiptCount -le 0){Msg '尚未检测到真实发送成功回执，请先用另一账号测试。'}else{$script:qqHumanConfirmed=$true;Msg '本人已确认收到回复。请再测群聊 @ 和重启。'}})
$btnQQApi=New-Button $tabQQ '前往④填写 / 测试 API' 335 447 320 42;$btnQQApi.Add_Click({$tabs.SelectedTab=$tabCfg})
$chkQQRecover=New-Check $tabQQ '允许本机自动恢复引擎（最多两次；扫码登录仍需本人确认）' 20 510 800 $false
$chkQQRecover.Add_CheckedChanged({$script:qqAutorecover=$chkQQRecover.Checked;$script:qqRestoreAttempts=0})
New-Label $tabQQ '当前仅本人联调；本窗口过期刷新，无法安全取得码时使用原生窗口。微信扫码回复暂未开放。' 20 549 820|Out-Null
# Native QR is still available for required phone/2FA confirmation. Never substitute a fabricated QR.
$qqPicture=New-Object Windows.Forms.PictureBox;$qqPicture.Location=New-Object Drawing.Point(550,205);$qqPicture.Size=New-Object Drawing.Size(270,270);$qqPicture.SizeMode='Zoom';$qqPicture.BackColor=[Drawing.Color]::White;$tabQQ.Controls.Add($qqPicture)
$qqPicture.Visible=$false
$lblQQQR=New-Label $tabQQ '二维码待获取 / 原生窗口备选' 550 478 280
foreach($label in @($lblQQLogin,$lblQQWire,$lblQQReply,$lblQQModel,$lblQQExplain)){$label.Width=520}
$btnQQApi.Width=195
$script:qqWeb=$null;$script:qqWebRead=$null;$script:qqWebAttempted=$false
function Clear-QQPicture {if($qqPicture.Image){$qqPicture.Image.Dispose();$qqPicture.Image=$null};$qqPicture.Visible=$false}
function Stop-QQWeb([string]$message){
 if($script:qqWeb){try{$script:qqWeb.StandardInput.Close()}catch{};$script:qqWeb=$null}
 $script:qqWebRead=$null;Clear-QQPicture
 if($lblQQQR){$lblQQQR.Text=$message}
}
function Poll-QQWeb([string]$stage){
 if($stage -in @('shell_exit','shell_missing','offline','error')){Stop-QQWeb '扫码已停止；关闭旧窗口后重试。';return}
 if(-not $script:qqProcess -or $script:qqProcess.HasExited){Stop-QQWeb '二维码待获取。';return} 
 if($stage -eq 'scan' -and -not $script:qqWeb -and -not $script:qqWebAttempted){
  try{
   if(-not (Get-OwnerRunning)){return}
   $st=Get-Content -LiteralPath (Join-Path $base 'botpilot-running.json') -Raw -Encoding UTF8|ConvertFrom-Json
   $si=New-Object Diagnostics.ProcessStartInfo;$si.FileName=[string]$st.python;$si.WorkingDirectory=$base
   $si.Arguments='"{0}" {1} {2}' -f (Join-Path $base 'qq_webui.py'),$script:qqProcess.Id,([DateTimeOffset]$script:qqProcess.StartTime).ToUnixTimeSeconds()
   $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardInput=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true;$si.EnvironmentVariables['PYTHONIOENCODING']='utf-8'
   $script:qqWeb=[Diagnostics.Process]::Start($si);$script:qqWebRead=$script:qqWeb.StandardOutput.ReadLineAsync();$script:qqWebErr=$script:qqWeb.StandardError.ReadToEndAsync()
   $script:qqWebAttempted=$true
  }catch{$lblQQQR.Text='内嵌接口暂不可用，请看原生窗口。';$script:qqWebAttempted=$true}
 }
 if($script:qqWebRead -and $script:qqWebRead.IsCompleted){
  try{
   $line=$script:qqWebRead.Result
   if(-not $line){$script:qqWebRead=$null;Clear-QQPicture;$lblQQQR.Text='请看原生窗口，未显示假二维码。';return}
   $r=$line|ConvertFrom-Json
   switch($r.state){
    'waiting'{
     if($r.qr -and ([string]$r.qr).Length -le 270000){
      $bytes=[Convert]::FromBase64String([string]$r.qr);$ms=New-Object IO.MemoryStream(,$bytes)
      try{$img=[Drawing.Image]::FromStream($ms);$copy=New-Object Drawing.Bitmap($img);Clear-QQPicture;$qqPicture.Image=$copy;$qqPicture.Visible=$true;$img.Dispose()}finally{$ms.Dispose();[Array]::Clear($bytes,0,$bytes.Length)}
     };$lblQQQR.Text='等待本人扫码，过期自动申请。'
    }
    'confirm'{Clear-QQPicture;$lblQQQR.Text='已扫码，请在手机确认。'}
    'login'{Clear-QQPicture;$lblQQQR.Text='原生登录就绪，等待独立绑定。'}
    'refresh'{Clear-QQPicture;$lblQQQR.Text='二维码过期，重新获取中。'}
    'owner'{Clear-QQPicture;$lblQQQR.Text='尚无法核验 WebUI 归属；原生窗口备选。'}
    '2fa'{Clear-QQPicture;$lblQQQR.Text='需原生双重验证，不绕过。'}
    'error'{Clear-QQPicture;$lblQQQR.Text='内嵌取码失败，请看原生窗口。'}
    default{$lblQQQR.Text='正在准备真码。'}
   }
  }catch{Clear-QQPicture;$lblQQQR.Text='二维码响应异常，请使用原生窗口。'}
  if($script:qqWeb){$script:qqWebRead=$script:qqWeb.StandardOutput.ReadLineAsync()}
 }
}
$script:qrStarted=$false
$qrTimer=New-Object System.Windows.Forms.Timer;$qrTimer.Interval=2500
function Poll-QQReply {
 try{
  $stage=Get-Content -LiteralPath (Join-Path $base 'qq-reply-stage.txt') -Raw -ErrorAction SilentlyContinue
  $stage=([string]$stage).Trim()
  $msg=switch($stage){
   'preflight' {'正在检查本机端口及固定组件。'}
   'download' {'正在核验/下载固定组件；原生窗口显示速度与进度。'}
   'shell_start' {'正在启动固定独立组件，不使用电脑 QQ 版本目录。'}
   'shell_wait' {'组件尚未开放扫码端口，请查看当前窗口；不会回退旧路线。'}
   'shell_missing' {'固定独立组件文件缺失或异常；未启动。请核对原包。'}
   'shell_exit' {'固定独立组件启动失败或提前退出；请查看 runtime/qq-reply-launch.log。'}
   'engine' {'正在启动/重启本机 AstrBot 和回复平台。'}
   'scan' {'本机扫码接口准备中；请本人扫码确认。'}
   'offline' {'扫码组件退出。若需重扫，请正常退出原窗口后点击③。'}
   'error' {'回复链准备失败；查看 runtime/qq-reply-launch.log 或原生窗口。'}
   default {'等待生成二维码。'}
  }
  $lblQQStage.Text=$msg
  Poll-QQWeb $stage
  $live=$false;$q=$null
  try{
   $path=Join-Path $base 'qq-reply-status.json'
   $q=Get-Content -LiteralPath $path -Raw -Encoding UTF8|ConvertFrom-Json -ErrorAction Stop
   $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
   $live=($stage -eq 'scan' -and $q.session -match '^[a-f0-9]{16}$' -and $q.version -eq 1 -and ($now-[long]$q.updated) -ge -3 -and ($now-[long]$q.updated) -le 12 -and [bool](Get-Process -Id ([int]$q.pid) -ErrorAction Stop))
  }catch{$live=$false;$q=$null}
  if($script:qqSession -ne $q.session){$script:qqHumanConfirmed=$false;$script:qqSession=$q.session}
  $login=$live -and $q.qq_online -eq $true
  $wire=$login -and $q.bound -eq $true -and $q.onebot_connected -eq $true
  $script:qqReceiptCount=if($wire){[int]$q.reply_receipts}else{0}
  if(-not $wire){$script:qqHumanConfirmed=$false}
  $lblQQLogin.Text=if($login){'NapCat 登录：已核验 '+[string]$q.account_mask}else{'NapCat 登录：待扫码 / 已断线'}
  $lblQQLogin.ForeColor=if($login){[Drawing.Color]::DarkGreen}else{[Drawing.Color]::DarkRed}
  $detail=if($live){switch([string]$q.phase){
   'robot_bound' {'该邀请码已绑定其他机器人，请联系售后。'}
   'binding_unavailable' {'绑定网络/授权未通过，尚未转发；联网后重试。'}
   'engine_owner_unverified' {'本机回复引擎归属未核验，请点重启机器人。'}
   'identity_unverified' {'QQ 登录身份未核验，请重新扫码。'}
   'checking_identity' {'正在读取真实登录账号。'}
   'binding' {'正在向授权服务器确认账号摘要。'}
   'connecting_engine' {'正在连接本机 AstrBot。'}
   'heartbeat_timeout' {'QQ 心跳超时，请重扫。'}
   'qq_offline' {'QQ 已掉线，请重扫。'}
   'engine_or_adapter_error' {'引擎或 QQ 连接断开，等待重新连接。'}
   'timeout' {'联调超时，请重新扫码。'}
   default {'等待实际连接。'}
  }}else{'等待本机回复组件。'}
  $lblQQWire.Text=if($wire){'OneBot 连接：已核验账号绑定、已连接 AstrBot'}else{'OneBot 连接：'+$detail}
  $lblQQWire.ForeColor=if($wire){[Drawing.Color]::DarkGreen}else{[Drawing.Color]::DarkRed}
  $waitingModel=($wire -and [long]$q.events_received -gt [long]$q.ack_event -and ($now-[long]$q.last_event_at) -gt 45)
  if($waitingModel -or [long]$q.events_received -gt [long]$q.ack_event){$script:qqReceiptCount=0;$script:qqHumanConfirmed=$false}
  $lblQQReply.Text=if($waitingModel){'AstrBot 回复：已收到消息但等待回复超时，请测试 API 或重启机器人'}elseif($wire -and $script:qqReceiptCount -gt 0){'AstrBot 回复：收到真实发送成功回执 '+$script:qqReceiptCount+' 次'+$(if($script:qqHumanConfirmed){' · 本人确认'}else{' · 请确认已收到'})}else{'AstrBot 回复：待实测消息及真实发送成功回执'}
  $lblQQReply.ForeColor=if(-not $waitingModel -and $wire -and $script:qqReceiptCount -gt 0){[Drawing.Color]::DarkGreen}else{[Drawing.Color]::DarkRed}
  $lblQQModel.Text='模型 API：'+$script:qqModelState
  $btnReceived.Enabled=($wire -and $script:qqReceiptCount -gt 0)
  if($script:qqAutorecover -and $live -and -not (Get-OwnerRunning) -and -not (Port-Open 6185) -and $script:qqRestoreAttempts -lt 2 -and [DateTime]::UtcNow -ge $script:qqRestoreAfter){
   if(-not $script:launchProcess -or $script:launchProcess.HasExited){$script:qqRestoreAttempts++;$script:qqRestoreAfter=[DateTime]::UtcNow.AddSeconds(30*$script:qqRestoreAttempts);Open-RootScript 'start.ps1' '-NoBrowser'}
  }
 }catch{
  $script:qqReceiptCount=0;$script:qqHumanConfirmed=$false;$btnReceived.Enabled=$false
  $lblQQLogin.Text='登录状态待核验';$lblQQWire.Text='连接状态待核验';$lblQQReply.Text='回执状态待核验'
  foreach($l in @($lblQQLogin,$lblQQWire,$lblQQReply)){$l.ForeColor=[Drawing.Color]::DarkRed}
 }
}
$qrTimer.Add_Tick({Poll-QQReply})
if($isPro){
 # Explicit official personal WeChat opt-in; no automatic login or unknown protocol.
 $script:wxScanning=$false;$script:wxRegistration=$null;$script:wxDeadline=[DateTime]::MinValue;$script:wxNext=[DateTime]::MinValue
 $script:wxLastStatus=[DateTime]::MinValue
 function Write-WXCode([string]$code){
  if($code -notmatch '^[IEW]_WX_[A-Z0-9_]{2,32}$'){return}
  try{Add-Content -LiteralPath (Join-Path $base 'wechat-preflight.log') -Encoding UTF8 -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$code)}catch{}
 }
 $wxHead=New-Label $tabWX '微信扫码绑定 · ClawBot 独立会话' 20 15 820
 $wxHead.Font=New-Object Drawing.Font('Microsoft YaHei UI',18,[Drawing.FontStyle]::Bold);$wxHead.Height=44
 $wxRisk=New-Text $tabWX 20 66 816 64 $true;$wxRisk.ReadOnly=$true
 $wxRisk.Text='可选官方 ClawBot 接入（本人联调）。只接 ClawBot 独立会话，不接普通好友私聊或普通微信群。手机需支持 ClawBot，真机未验收；不索要密码。QQ 独立授权。'
 $btnWXScan=New-Button $tabWX '开始微信扫码绑定 / 重绑' 20 145 350 55
 $btnWXScan.BackColor=[Drawing.Color]::FromArgb(20,145,88);$btnWXScan.ForeColor=[Drawing.Color]::White
 $btnWXPrep=New-Button $tabWX '检查本机 / 刷新状态' 382 145 215 55
 $btnWXCancel=New-Button $tabWX '停止等待' 610 145 225 55
 $btnWXCancel.Enabled=$false
 $lblWXLogin=New-Label $tabWX '状态：尚未检查' 20 216 480;$lblWXLogin.Height=62
 $lblWXLogin.Font=New-Object Drawing.Font('Microsoft YaHei UI',13,[Drawing.FontStyle]::Bold)
 $lblWXEngine=New-Label $tabWX '请先完成①安装启动、④模型、⑤人设。' 20 278 470;$lblWXEngine.Height=74
 $lblWXPlan=New-Text $tabWX 20 358 470 118 $true;$lblWXPlan.ReadOnly=$true
 $lblWXPlan.Text='1. 点绿色按钮申请微信真实二维码。2. 手机扫码并确认。3. 独立授权绑定通过后启动微信消息接收。4. 发送测试消息并看真实回执。二维码过期或掉线，重新点击绿色按钮。'
 $wxImage=New-Object Windows.Forms.PictureBox;$wxImage.Location=New-Object Drawing.Point(515,215);$wxImage.Size=New-Object Drawing.Size(320,320);$wxImage.SizeMode='Zoom';$wxImage.BackColor=[Drawing.Color]::White;$wxImage.BorderStyle='FixedSingle';$tabWX.Controls.Add($wxImage)
 $btnWXAPI=New-Button $tabWX '④ 模型 / API 设置' 20 494 225 42
 $btnWXRestart=New-Button $tabWX '启动 / 重启后台' 257 494 233 42
 $btnWXHelp=New-Button $tabWX '售后 / 脱敏诊断' 20 550 225 42
 $btnWXPause=New-Button $tabWX '暂停微信（不影响 QQ）' 257 550 233 42
 New-Label $tabWX '仅 ClawBot 独立会话；扫码成功不等于回复成功，普通微信群不支持。' 20 609 800|Out-Null
 function Clear-WXImage { if($wxImage.Image){$wxImage.Image.Dispose();$wxImage.Image=$null} }
 function Stop-WXWait {
  $script:wxScanning=$false;$script:wxRegistration=$null;$btnWXScan.Enabled=$true;$btnWXCancel.Enabled=$false;Clear-WXImage
 }
 function Start-WXAction([string]$op,[hashtable]$fields=@{}){
  if(-not $script:wechatOpen){Msg '微信扫码回复暂未开放。';return $false}
  if(-not $script:licenseActive){Msg '请先激活软件。';return $false}
  if($script:actionProcess){return $false}
  if(-not (Get-OwnerRunning)){$lblWXLogin.Text='状态：请启动本软件后台';return $false}
  $r=@{op=$op};foreach($k in $fields.Keys){$r[$k]=$fields[$k]}
  return (Start-LocalAction 'wizard' $r $op)
 }
 function Apply-WXPreparation($r){
  if(-not $r.ok){$lblWXEngine.Text=[string]$r.message;Write-WXCode 'E_WX_PREFLIGHT';return}
  if($r.wx_plan_ready){$lblWXEngine.Text='模型与人设已读回。原生微信适配器文件：'+$(if($r.wx_backup_present){'存在'}else{'未核验'})}
  else{$lblWXEngine.Text='模型 / 人设尚未就绪，请先完成④⑤。'}
 }
 function Apply-WXResult($name,$r){
  if(-not $r.ok){
   Stop-WXWait;$lblWXPlan.Text='账号、连接和回复待重新检查。';$lblWXLogin.Text='操作未通过：'+[string]$r.message;$lblWXLogin.ForeColor=[Drawing.Color]::DarkRed
   $wxStatusHome.Text='微信：操作未通过，请查看⑦';Write-WXCode 'E_WX_ACTION';return
  }
  $state=[string]$r.wx_state
  if($state -eq 'expired' -and $name -eq 'wechat-poll' -and $script:wxScanning -and -not $script:wxRetried){
   Clear-WXImage;$script:wxRegistration=$null;$script:wxRetried=$true;$script:wxRenew=$true
   $lblWXLogin.Text='二维码已过期，正在重新申请一次…';return
  }
  $login=if($state -in @('configured','bound','connected')){'已绑定'}else{'待确认'}
  $wire=if($state -eq 'connected'){'最近轮询成功'}else{'未确认'}
  $ack=if($state -eq 'connected' -and $r.wx_reply -is [bool] -and $r.wx_reply){'有回执'}else{'未确认'}
  $lblWXPlan.Text="账号：$login    连接：$wire`r`n回复：$ack`r`n连接后请从微信发送测试消息并检查实际收件。"
  $lblWXLogin.Text=[string]$r.message
  $lblWXLogin.ForeColor=[Drawing.Color]::DarkSlateGray
  switch($state){
   'pending' {
    if(-not $script:wxScanning){return}
    if($name -eq 'wechat-start'){
     if(-not $r.wx_registration -or -not $r.wx_qr_png){Stop-WXWait;$lblWXLogin.Text='未获得有效二维码。';return}
     try{
      $bytes=[Convert]::FromBase64String([string]$r.wx_qr_png);$stream=New-Object IO.MemoryStream(,$bytes)
      try{$img=[Drawing.Image]::FromStream($stream);$copy=New-Object Drawing.Bitmap($img);$img.Dispose();Clear-WXImage;$wxImage.Image=$copy}finally{$stream.Dispose();[Array]::Clear($bytes,0,$bytes.Length)}
      $script:wxRegistration=[string]$r.wx_registration
     }catch{Stop-WXWait;$lblWXLogin.Text='二维码显示失败，请重新申请。';return}
    }
    $script:wxNext=[DateTime]::UtcNow.AddSeconds(2)
    $wxStatusHome.Text='微信：等待本人扫码确认';return
   }
   'bound' {Stop-WXWait;$lblWXLogin.ForeColor=[Drawing.Color]::DarkGreen;$wxStatusHome.Text='微信：授权绑定通过，待连接';$script:wxLastStatus=[DateTime]::MinValue}
   'connected' {Stop-WXWait;$lblWXLogin.ForeColor=[Drawing.Color]::DarkGreen;$wxStatusHome.Text=if($r.wx_reply){'微信：连接正常 · 有回复回执'}else{'微信：连接正常 · 待测试回复'}}
   'configured' {Stop-WXWait;$wxStatusHome.Text='微信：配置已保存，待真实连接'}
   'unbound' {Stop-WXWait;$wxStatusHome.Text='微信：尚未绑定'}
   'paused' {Stop-WXWait;$wxStatusHome.Text='微信：已暂停'}
   default {Stop-WXWait;$lblWXLogin.ForeColor=[Drawing.Color]::DarkRed;$wxStatusHome.Text='微信：需要扫码或刷新授权'}
  }
  Write-WXCode 'I_WX_RESULT'
 }
 function Poll-WXPreparation {
  if($script:wxScanning){
   if($script:wxRegistration -and -not $script:wxRetried -and [DateTime]::UtcNow -ge $script:wxDeadline.AddSeconds(-90) -and -not $script:actionProcess -and $tabs.SelectedTab -eq $tabWX -and $lblWXLogin.Text -notlike '已扫码*'){Clear-WXImage;$script:wxRegistration=$null;$script:wxRenew=$true;$script:wxRetried=$true;$lblWXLogin.Text='即将过期，重新申请一次…'}
   if($script:wxRenew -and -not $script:actionProcess -and $tabs.SelectedTab -eq $tabWX -and [DateTime]::UtcNow -lt $script:wxDeadline){
    $script:wxRenew=$false
    if(-not (Start-WXAction 'wechat-start' @{confirm=$true})){Stop-WXWait}
    return
   }
   if([DateTime]::UtcNow -ge $script:wxDeadline){Stop-WXWait;$lblWXLogin.Text='二维码已超时，请重新申请。';return}
   if($script:wxRegistration -and -not $script:actionProcess -and [DateTime]::UtcNow -ge $script:wxNext){
    if(-not (Start-WXAction 'wechat-poll' @{confirm=$true;registration=$script:wxRegistration})){Stop-WXWait}
   }
   return
  }
  if($tabs.SelectedTab -eq $tabWX -and -not $script:actionProcess -and (Get-OwnerRunning) -and $script:licenseActive -and ([DateTime]::UtcNow-$script:wxLastStatus).TotalSeconds -ge 12){
   $script:wxLastStatus=[DateTime]::UtcNow;[void](Start-WXAction 'wechat-status')
  }
 }
 $btnWXPrep.Add_Click({
  if($script:wxScanning){return}
  if(-not (Get-OwnerRunning)){Msg '请先点启动 / 重启后台。';return}
  [void](Start-WXAction 'wechat-preflight')
 })
 $btnWXScan.Add_Click({
  if($script:actionProcess){Msg '后台操作尚未结束，请稍候。';return}
  if(-not (Get-OwnerRunning)){Msg '请先启动本机后台并完成模型设置。';return}
  $c=[Windows.Forms.MessageBox]::Show('是否使用官方个人微信 ClawBot 备选线路？请用本人小号低频测试，禁止群发营销，平台限制或封号不在售后保障范围。请用本人测试号扫码，绑定时只发送账号摘要给本软件授权服务器。如果该微信已绑定其他 ClawBot，会话可能失效。'+[Environment]::NewLine+'扫码确认后会保存本机微信登录态并尝试接收消息；配置模型可能按你的服务商计费。不接普通好友私聊/普通微信群自动回复。','微信真实扫码',[Windows.Forms.MessageBoxButtons]::YesNo)
  if($c -ne [Windows.Forms.DialogResult]::Yes){return}
  $script:wxRenew=$false;$script:wxRetried=$false;$script:wxScanning=$true;$script:wxRegistration=$null;$script:wxDeadline=[DateTime]::UtcNow.AddMinutes(5);$btnWXScan.Enabled=$false;$btnWXCancel.Enabled=$true;Clear-WXImage
  $lblWXLogin.Text='正在向微信官方接口申请二维码……'
  if(-not(Start-WXAction 'wechat-start' @{confirm=$true})){Stop-WXWait}
 })
 $btnWXCancel.Add_Click({Stop-WXWait;$lblWXLogin.Text='已停止后续等待；若手机已经确认且请求正在处理，请刷新状态。'})
 $btnWXAPI.Add_Click({$tabs.SelectedTab=$tabCfg;$cmbProvider.Focus()})
 $btnWXRestart.Add_Click({
  if($script:wxScanning){Msg '先停止扫码，再重启。';return}
  if(Get-OwnerRunning){[IO.File]::WriteAllText((Join-Path $base 'botpilot-control.request'),'restart');$lblWXEngine.Text='已请求重启，保留微信和 QQ 凭据。'}
  else{Open-RootScript 'start.ps1' '-NoBrowser'}
 })
 $btnWXHelp.Add_Click({Show-Support})
 $btnWXPause.Add_Click({
  if($script:wxScanning -or $script:actionProcess){Msg '请先等待当前操作结束。';return}
  $c=[Windows.Forms.MessageBox]::Show('仅暂停 BotPilot 自己绑定的微信平台（保留授权），不影响 QQ。是否确认？','暂停微信',[Windows.Forms.MessageBoxButtons]::YesNo)
  if($c -eq [Windows.Forms.DialogResult]::Yes){[void](Start-WXAction 'wechat-disable' @{confirm=$true})}
 })
 New-Label $tabPlug '全功能媒体：原创表情默认开启；语音/生图需要各自授权 Key。' 20 18 820|Out-Null
 $lblMedia=New-Label $tabPlug '等待本机媒体扩展检查。' 20 56 820
 $removeMedia=New-Button $tabPlug '卸载自带媒体插件' 500 94 220 40
 $removeMedia.Add_Click({
  if([Windows.Forms.MessageBox]::Show('卸载整套自带媒体插件？保留配置和数据，语音、表情与生图将一并停用。','确认卸载',[Windows.Forms.MessageBoxButtons]::YesNo) -eq [Windows.Forms.DialogResult]::Yes){[void](Start-LocalAction 'media' @{action='uninstall';confirm=$true} 'media-uninstall')}
 })
 $btnMediaRepair=New-Button $tabPlug '安装 / 修复媒体插件' 20 94 220 40
 $btnSticker=New-Button $tabPlug '试一下原创表情' 260 94 220 40
 $btnMediaRepair.Add_Click({[void](Start-LocalAction 'media' @{action='repair';confirm=$true} 'media-repair')})
 $btnSticker.Add_Click({[void](Start-LocalAction 'media' @{action='test-sticker'} 'media-sticker')})
 $chkMeme=New-Check $tabPlug '原创表情开关' 20 150 240 $true
 $btnSaveMedia=New-Button $tabPlug '保存表情开关' 280 147 180 36
 $btnSaveMedia.Add_Click({[void](Start-LocalAction 'media' @{action='configure';confirm=$true;config=@{meme=[bool]$chkMeme.Checked}} 'media-config')})
 $btnVoice=New-Button $tabPlug '语音/生图使用条件' 500 147 220 36
 $btnVoice.Add_Click({Msg '语音、生图需要客户自己的授权付费服务 Key。测试需确认费用，实际账号投递未验收。'})
 $chkVoice=New-Check $tabPlug '语音（Azure）' 20 205 175 $false
 $txtVoiceKey=New-Text $tabPlug 205 200 300 32 $false;$txtVoiceKey.UseSystemPasswordChar=$true
 $cmbRegion=New-Object System.Windows.Forms.ComboBox;$cmbRegion.Location=New-Object System.Drawing.Point(515,200);$cmbRegion.Size=New-Object System.Drawing.Size(140,30);$cmbRegion.DropDownStyle='DropDownList'
 foreach($region in @('eastasia','southeastasia','eastus','westus2','japaneast','westeurope')){[void]$cmbRegion.Items.Add($region)};$cmbRegion.SelectedIndex=0;$tabPlug.Controls.Add($cmbRegion)
 $btnVoiceTest=New-Button $tabPlug '试听（确认费用）' 665 197 160 36
 $chkImage=New-Check $tabPlug '生图（百炼）' 20 252 175 $false
 $txtImageKey=New-Text $tabPlug 205 247 300 32 $false;$txtImageKey.UseSystemPasswordChar=$true
 $btnImageTest=New-Button $tabPlug '生图测试（确认费用）' 515 244 220 36
 $btnMediaApply=New-Button $tabPlug '保存本次媒体开关' 20 298 220 38
 $btnVoiceTest.Add_Click({
  if(-not $txtVoiceKey.Text){Msg '请先输入你自己的 Azure 语音 Key，并选择资源区域。';return}
  $c=[System.Windows.Forms.MessageBox]::Show('确认只发送一条固定试听句到 Azure 全球 S0，可能产生费用？','语音试听',[System.Windows.Forms.MessageBoxButtons]::YesNo)
  if($c -eq [System.Windows.Forms.DialogResult]::Yes){[void](Start-LocalAction 'media' @{action='test-voice';confirm=$true;config=@{azure_tts_key=$txtVoiceKey.Text;azure_tts_region=[string]$cmbRegion.SelectedItem;azure_tts_paid_confirmed=$true}} 'media-voice')}
 })
 $btnImageTest.Add_Click({
  if(-not $txtImageKey.Text){Msg '请先输入你自己的百炼生图 Key。';return}
  $c=[System.Windows.Forms.MessageBox]::Show('确认生成一张固定测试图，可能产生图片费用？','生图测试',[System.Windows.Forms.MessageBoxButtons]::YesNo)
  if($c -eq [System.Windows.Forms.DialogResult]::Yes){[void](Start-LocalAction 'media' @{action='test-image';confirm=$true;config=@{image_key=$txtImageKey.Text}} 'media-image')}
 })
 $btnMediaApply.Add_Click({
  if(($chkVoice.Checked -and -not $txtVoiceKey.Text) -or ($chkImage.Checked -and -not $txtImageKey.Text)){Msg '启用对应功能需要自己的授权 Key；没有时请保持关闭。';return}
  if($chkVoice.Checked -or $chkImage.Checked){
   $c=[System.Windows.Forms.MessageBox]::Show('确认开启的媒体功能可能产生服务商费用？会话 Key 只保留本机进程，重启后需要重新确认。','媒体设置',[System.Windows.Forms.MessageBoxButtons]::YesNo)
   if($c -ne [System.Windows.Forms.DialogResult]::Yes){return}
  }
  [void](Start-LocalAction 'media' @{action='configure';confirm=$true;config=@{meme=[bool]$chkMeme.Checked;voice=[bool]$chkVoice.Checked;image=[bool]$chkImage.Checked;azure_tts_key=$(if($chkVoice.Checked){$txtVoiceKey.Text}else{''});azure_tts_region=[string]$cmbRegion.SelectedItem;azure_tts_paid_confirmed=[bool]$chkVoice.Checked;image_key=$(if($chkImage.Checked){$txtImageKey.Text}else{''})}} 'media-config')
 })
 New-Label $tabPlug '独立服务 Key 的有效性和费用需客户确认；缺 Key 不影响文字。媒体只在本机预览。' 20 344 800|Out-Null
 $mediaPicture=New-Object System.Windows.Forms.PictureBox;$mediaPicture.Location=New-Object System.Drawing.Point(20,382);$mediaPicture.Size=New-Object System.Drawing.Size(200,200);$mediaPicture.SizeMode='Zoom';$tabPlug.Controls.Add($mediaPicture)
}
function Test-BackendSettled {
 try{$state=Get-Content -LiteralPath (Join-Path $base 'botpilot-running.json') -Raw -Encoding UTF8|ConvertFrom-Json;return ($state.auth -ne 'pending')}catch{return $false}
}
function Poll-LocalAction{
 if($script:actionProcess){
  if(-not $script:actionProcess.HasExited){
   if(([DateTime]::UtcNow-$script:actionStarted).TotalSeconds -gt 115){try{$script:actionProcess.Kill()}catch{};$lblSetup.Text='设置请求超时。'}
   return
  }
  try{
   $r=$script:actionOut.Result|ConvertFrom-Json -ErrorAction Stop
   try{$code=if($r.ok){'I_SETUP_OK'}elseif([string]$r.code -match '^E_[A-Z0-9_]{2,40}$'){[string]$r.code}else{'E_SETUP_ACTION'};Add-Content -LiteralPath (Join-Path $base 'setup-status.log') -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$code) -Encoding UTF8}catch{}
   $msg=if($r.message){[string]$r.message}else{'设置操作结束。'}
   switch($script:actionName){
    'inspect'{if($r.ok -and $r.model_configured){$script:qqModelState='已读取模型配置；尚未重新测试可用性';$lblSetup.Text='已有模型配置，不用重新输入 Key。'}elseif($r.ok){$script:qqModelState='未配置，请先填 API 并测试';$lblSetup.Text='请选择服务商并粘贴一次 Key。';$tabs.SelectedTab=$tabCfg}else{$lblSetup.Text=$msg}}
    'configure'{$lblSetup.Text=$msg;if($r.ok -and $r.config_applied -and $r.model_verified){$script:qqModelState=if($r.model_verified){'已收到服务商真实测试回复，已读回配置'}else{'已保存，待验证模型'};$txtApiKey.Text='';if($chkAutoWizard.Checked){$chkAuto.Checked=$true};$lblSetup.Text=([string]$r.provider+' / '+[string]$r.model+' · 模型已就绪。'+$msg)}else{$script:qqModelState='最近测试未成功；原保存模型如存在仍保留，查看④中文提示'}}
    'persona'{$lblSetup.Text=$msg}
    'wechat-preflight'{Apply-WXPreparation $r}
    {$_ -in @('wechat-start','wechat-poll','wechat-status','wechat-disable')}{Apply-WXResult $script:actionName $r}
    default{if($isPro){$lblMedia.Text=$msg;if($r.config){$chkMeme.Checked=[bool]$r.config.meme;$chkVoice.Checked=[bool]$r.config.voice;$chkImage.Checked=[bool]$r.config.image};if($r.media_type -eq 'audio/wav' -and $r.media_b64){$aud=[Convert]::FromBase64String([string]$r.media_b64);$script:previewAudio=New-Object IO.MemoryStream(,$aud);$script:previewPlayer=New-Object Media.SoundPlayer($script:previewAudio);$script:previewPlayer.Play()};if($r.media_type -eq 'image/png' -and $r.media_b64){$bytes=[Convert]::FromBase64String([string]$r.media_b64);$ms=New-Object IO.MemoryStream(,$bytes);try{$img=[Drawing.Image]::FromStream($ms);$copy=New-Object Drawing.Bitmap($img);$img.Dispose();if($mediaPicture.Image){$mediaPicture.Image.Dispose()};$mediaPicture.Image=$copy}finally{$ms.Dispose()}}}}
   }
  }catch{$lblSetup.Text='设置组件未返回可识别结果。';if($script:actionName -like 'wechat-*'){Stop-WXWait;$lblWXLogin.Text='微信组件未返回有效结果，请重试。';Write-WXCode 'E_WX_RESPONSE'}}finally{$script:actionProcess.Dispose();$script:actionProcess=$null;$script:actionOut=$null;$script:actionErr=$null}
 }
 if(-not $script:inspectStarted -and (Test-BackendSettled) -and (Get-OwnerRunning) -and (Get-BPCredential $dataDir)){$script:inspectStarted=Start-LocalAction 'wizard' @{op='inspect'} 'inspect';return}
 if($isPro -and $script:inspectStarted -and -not $script:mediaStarted -and (Test-BackendSettled) -and (Get-OwnerRunning) -and (Get-BPCredential $dataDir)){$script:mediaStarted=Start-LocalAction 'media' @{action='status'} 'media-status'}
}
$timer.Add_Tick({Poll-LocalAction;if($isPro -and $script:wechatOpen){Poll-WXPreparation}})
$runKey='HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';$runName='BotPilot_'+$guiKey.Substring(0,16)
$chkAuto=New-Check $tabHelp '开机自动启动本机机器人（建议开启；可随时关闭）' 20 20 700 $false
try{
 $oldCmd=Get-ItemPropertyValue -LiteralPath $runKey -Name $runName -ErrorAction Stop
 if($oldCmd -ieq ('"{0}"' -f $oldEntry)){Set-ItemProperty -LiteralPath $runKey -Name $runName -Value ('"{0}"' -f $launcher) -ErrorAction Stop}
}catch{}
try{$chkAuto.Checked=([string](Get-ItemPropertyValue -LiteralPath $runKey -Name $runName -ErrorAction Stop) -ne '')}catch{}
$chkAuto.Add_CheckedChanged({
 try{
  if($chkAuto.Checked){$cmd=('"{0}"' -f $launcher);if(-not (Test-Path -LiteralPath $runKey)){New-Item -Path $runKey -Force|Out-Null};New-ItemProperty -LiteralPath $runKey -Name $runName -Value $cmd -PropertyType String -Force|Out-Null}
  else{Remove-ItemProperty -LiteralPath $runKey -Name $runName -ErrorAction SilentlyContinue}
 }catch{Msg '无法修改当前用户自启动，检查 Windows 组织策略。'}
})
$txtHelp=New-Text $tabHelp 20 72 820 450 $true;$txtHelp.ReadOnly=$true
$txtHelp.Text=('完整解压并双击，等待后台。点②账号密码查看、复制或找回。文件夹只有说明，没有明文密码。'+[Environment]::NewLine+'API Key 只发送到客户选择的正规服务商。'+[Environment]::NewLine+'QQ 本人回复链入口：内嵌二维码（原生窗口备选）、实际身份摘要绑定、本机消息链和真实回执分段显示；仅本人联调，商业发行未验收；微信扫码回复暂未开放。'+[Environment]::NewLine+'开机自动启动需客户确认开启，关闭后移除当前用户对应项目。'+[Environment]::NewLine+'失败时点首页一键诊断。不要发送配置、密码、API Key、二维码或登录态。')
$headline=New-Label $tabHome '机器人部署' 24 20 820
$headline.Font=New-Object Drawing.Font('Microsoft YaHei UI',24,[Drawing.FontStyle]::Bold);$headline.Height=52
$homeStatus=New-Label $tabHome '尚未启动，点①安装或启动。' 26 78 820
$homeStatus.Font=New-Object Drawing.Font('Microsoft YaHei UI',12,[Drawing.FontStyle]::Bold)
$steps=@(
 @('① 安装机器人','首次安装 / 修复引擎 · 保留个人数据'),
 @('② 自定义账号密码 / 找回','复制、修改、直接找回，无需手机号'),
 @('③ QQ 扫码登录','生成真实登录二维码 / 个人联调'),
 @('④ 填写 API 密钥','选择服务商 / 验证保存'),
 @('⑤ 选择人设','模板编辑'+$(if($isPro){' / 媒体扩展'}else{''})),
 @('⑥ 售后说明 / 在线客服','机器人客服 24 小时回复')
)
$homeButtons=@()
for($i=0;$i -lt 6;$i++){
 $x=24+($i%2)*410;$y=120+[Math]::Floor($i/2)*132
 $b=New-Button $tabHome ($steps[$i][0]) $x $y 392 78
 $b.Font=New-Object Drawing.Font('Microsoft YaHei UI',17,[Drawing.FontStyle]::Bold);$b.FlatStyle='Flat';$b.BackColor=[Drawing.Color]::FromArgb(225,238,251)
 $homeButtons+= $b
 New-Label $tabHome $steps[$i][1] $x ($y+83) 392|Out-Null
}
$homeButtons[0].Add_Click({$tabs.SelectedTab=$tabAccount;Request-Install})
$homeButtons[1].Add_Click({$tabs.SelectedTab=$tabAccount})
$homeButtons[2].Add_Click({$tabs.SelectedTab=$tabQQ})
$homeButtons[3].Add_Click({$tabs.SelectedTab=$tabCfg;$cmbProvider.Focus()})
$homeButtons[4].Add_Click({$tabs.SelectedTab=$tabCfg;$cmbTemplate.Focus()})
$homeButtons[5].Add_Click({Show-Support})
$homeWX=New-Button $tabHome '⑦ 微信暂未开放' 24 516 392 78
$homeWX.Font=New-Object Drawing.Font('Microsoft YaHei UI',17,[Drawing.FontStyle]::Bold);$homeWX.FlatStyle='Flat';$homeWX.BackColor=[Drawing.Color]::FromArgb(225,238,251)
New-Label $tabHome '微信扫码回复暂未开放' 24 599 392|Out-Null
$homeWX.Enabled=($isPro -and $script:wechatOpen)
$homeWX.Add_Click({if($script:wechatOpen){$tabs.SelectedTab=$tabWX}})
$wxStatusHome=New-Label $tabHome '微信：暂未开放' 435 548 392;$wxStatusHome.ForeColor=[Drawing.Color]::DarkRed;$wxStatusHome.Height=46

$showLog=New-Button $tabHome '查看日志' 24 650 150 38
$showLog.Add_Click({$tabs.SelectedTab=$tabAccount;$txtLog.Focus()})
$diagnose=New-Button $tabHome '一键诊断' 185 650 150 38;$diagnose.Add_Click({Export-Diagnostic})
$check=New-Button $tabHome '检查更新' 346 650 150 38
$script:updateProcess=$null;$script:updateMode='';$script:updateExpected='';$script:updateRepair=$false;$script:updateAuto=$false;$script:updateResume=$false;$script:updateResumed=$false;$script:updateResumePending=$false;$script:updateResumeWarned=$false
function Update-Message($code){
 switch($code){
  'I_CURRENT' {'当前已是签名清单中的最新版本。'}
  'E_UPDATE_SOURCE' {'正式签名更新源暂不可用；未下载或覆盖程序，联系原订单获取私测整包。'}
  'E_SIGNATURE' {'更新清单签名不通过，未下载或覆盖，请联系维护者。'}
  'E_CHANGED' {'签名清单已变化，请重新检查新版后确认。'}
  'E_DOWNLOAD_HASH' {'下载中断或 SHA256 校验失败，保留可续传缓存，请重试。'}
  'E_SPACE' {'磁盘空间不足，未合并程序。'}
  'E_BACKUP' {'升级备份未成功，未覆盖原程序，请检查空间和授权。'}
  'E_RUNNING' {'仍有本软件窗口或引擎运行，未合并。关闭后重试。'}
  'E_SELF_CHECK' {'安全自检失败，已尝试恢复旧版程序。'}
  'E_RECOVER_FIRST' {'存在未完成升级，请等待原任务或运行升级恢复。'}
  'I_RECOVERED' {'上次升级中断，已恢复或核验原程序；正在按原运行状态恢复后台。'}
  'E_MIN_VERSION' {'当前版本太旧，请联系维护者取得完整包并保留原数据。'}
  'E_DOWNGRADE' {'不能自动降级，请联系维护者使用已验收的备份。'}
  'E_ENGINE_STILL_RUNNING' {'引擎未能正常退出，暂停回滚；保留备份，关闭本软件后运行升级恢复。'}
  default {'更新未完成；未确认成功，请查看脱敏诊断。'}
 }
}
function Start-UpdateProcess([string]$mode,[string]$expected=''){
 if($script:updateProcess){return $false}
 if(-not $script:updatePathSafe -or (Test-BPLink $updateDir)){Msg '升级目录存在链接或异常，已停止更新。';return $false}
 if(-not(Test-Path -LiteralPath $updatePython -PathType Leaf)){Msg '请先完成①引擎安装，才能使用签名更新工具。';return $false}
 if($mode -ne 'check' -and $expected -notmatch '^[a-f0-9]{64}$'){return $false}
 try{
  $si=New-Object Diagnostics.ProcessStartInfo;$si.FileName=$updatePython;$si.WorkingDirectory=$base
  $si.Arguments='"{0}" {1} --root "{2}"' -f (Join-Path $base 'signed_update.py'),$mode,$appRoot
  if($expected){$si.Arguments+=' --expected '+$expected}
  if($script:updateRepair){$si.Arguments+=' --repair'}
  if($mode -eq 'apply' -and $script:updateResume){$si.Arguments+=' --resume'}
  $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
  if($mode -eq 'apply'){$si.RedirectStandardOutput=$false;$si.RedirectStandardError=$false}
  $script:updateProcess=[Diagnostics.Process]::Start($si);$script:updateMode=$mode
  if($mode -ne 'apply'){$script:updateOut=$script:updateProcess.StandardOutput.ReadToEndAsync();$script:updateErr=$script:updateProcess.StandardError.ReadToEndAsync()}
  $check.Enabled=$false;$check.Text=if($mode -eq 'prepare'){'下载校验中…'}else{'检查更新中…'}
  return $true
 }catch{Msg '签名更新工具启动失败。';return $false}
}
$check.Add_Click({$script:updateAuto=$false;$script:updateRepair=$false;[void](Start-UpdateProcess 'check')})
$timer.Add_Tick({
 if(-not $script:updateProcess){return}
 if(-not $script:updateProcess.HasExited){
  if($script:updateMode -eq 'prepare'){
   try{$pr=Get-Content -LiteralPath (Join-Path $updateDir 'progress.json') -Raw -Encoding UTF8|ConvertFrom-Json
    if($pr.bytes -ge 0 -and $pr.total -gt 0){$check.Text=('校验下载 {0}%' -f [math]::Min(100,[math]::Floor(100*$pr.bytes/$pr.total)))}
   }catch{}
  }
  return
 }
 try{$res=$script:updateOut.Result|ConvertFrom-Json}catch{$res=@{ok=$false;code='E_UPDATE'}}
 $mode=$script:updateMode;$script:updateProcess.Dispose();$script:updateProcess=$null;$check.Enabled=$true;$check.Text='检查更新'
 if($res.ok -ne $true){
  if($script:updateAuto){$script:updateAuto=$false;return}
  if($res.code -eq 'I_CURRENT'){
   if([Windows.Forms.MessageBox]::Show('已是最新版本。是否下载同版签名包修复程序文件（个人数据保留）？','同版修复',[Windows.Forms.MessageBoxButtons]::YesNo) -eq [Windows.Forms.DialogResult]::Yes){$script:updateRepair=$true;[void](Start-UpdateProcess 'check')}
  }else{Msg (Update-Message $res.code)}
  return
 }
 if($mode -eq 'check'){
  $script:updateAuto=$false
  $desc='签名已验证的版本：'+[string]$res.version+' · '+[math]::Round([long]$res.size/1MB,1)+' MiB。'+[Environment]::NewLine+[string]$res.notes+[Environment]::NewLine+'确认下载？下载完成后才会请求关闭本软件并备份升级。'
  if([Windows.Forms.MessageBox]::Show($desc,'确认更新',[Windows.Forms.MessageBoxButtons]::YesNo) -eq [Windows.Forms.DialogResult]::Yes){$script:updateExpected=[string]$res.sha256;[void](Start-UpdateProcess 'prepare' $script:updateExpected)}
 }elseif($mode -eq 'prepare'){
  if($script:actionProcess -or $script:backupTask -or ($script:qqProcess -and -not $script:qqProcess.HasExited) -or ($script:bpTask -and -not $script:bpTask.done -and -not (Get-OwnerRunning))){Msg '下载校验已完成；请先结束设置、QQ 原生窗口及安装任务，再检查更新（缓存保留）。';return}
  if([Windows.Forms.MessageBox]::Show('下载校验通过。确认正常停止本机引擎、保存完整备份并关闭本界面进行升级？','确认应用',[Windows.Forms.MessageBoxButtons]::YesNo) -ne [Windows.Forms.DialogResult]::Yes){return}
  $script:updateResume=[bool](Get-OwnerRunning)
  # Persist the restart intent BEFORE stopping the engine. No customer credentials.
  try{
   $intent=Join-Path $updateDir 'resume.json'
   if(Test-BPLink $intent){throw 'link'}
   $tmp=$intent+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
   [IO.File]::WriteAllText($tmp,(@{resume=$script:updateResume}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
   if(Test-Path -LiteralPath $intent){[IO.File]::Replace($tmp,$intent,[NullString]::Value)}else{[IO.File]::Move($tmp,$intent)}
  }catch{Msg '无法写入恢复状态，未停止后台、未开始升级。';return}
  if(Start-UpdateProcess 'apply' $script:updateExpected){
   if($script:updateResume){[IO.File]::WriteAllText((Join-Path $base 'botpilot-control.request'),'stop')}
   $script:qqAutorecover=$false;$form.Close()
  }else{Remove-Item -LiteralPath $intent -Force -ErrorAction SilentlyContinue}
 }
})
$form.Add_Shown({
 $intent=Join-Path $updateDir 'resume.json'
 $result=Join-Path $updateDir 'result.json'
 if($script:updatePathSafe -and -not(Test-BPLink $intent) -and -not(Test-BPLink $result) -and ((Test-Path -LiteralPath $result) -or (Test-Path -LiteralPath $intent))){
  try{
   $r=if(Test-Path -LiteralPath $result){Get-Content -LiteralPath $result -Raw -Encoding UTF8|ConvertFrom-Json}else{
    $pending=Get-Content -LiteralPath $intent -Raw -Encoding UTF8|ConvertFrom-Json
    @{ok=$false;code='I_RECOVERED';resume=($pending.resume -is [bool] -and $pending.resume)}
   }
   # If apply crashed before journaling or after rollback, the persisted intent
   # restores the prior manual-running state on the next ordinary launch.
   if($r.ok -eq $true){Msg '程序校验和隔离引擎自检通过；即将按原运行状态恢复本机，QQ/微信实际收发需再次验证。'}else{Msg (Update-Message $r.code)}
   if($r.resume -is [bool] -and $r.resume){
    $script:updateResumePending=$true;$script:updateResumed=$true
    if(-not (Get-OwnerRunning)){
     if($script:licenseActive -and -not (Port-Open 6185)){Open-RootScript 'start.ps1' '-NoBrowser'}
     else{Msg '原后台尚未恢复；请核对授权或正常退出端口冲突程序，点①重试。'}
    }
   }elseif(Test-Path -LiteralPath $intent){Remove-Item -LiteralPath $intent -Force}
   if(Test-Path -LiteralPath $result){Remove-Item -LiteralPath $result -Force}
  }catch{}
 }
 try{
  $last=Join-Path $updateDir 'last-check.txt'
  if($script:updatePathSafe -and -not (Test-BPLink $last) -and $script:licenseActive -and (Test-Path -LiteralPath $updatePython -PathType Leaf) -and (-not(Test-Path -LiteralPath $last) -or ([DateTime]::UtcNow-(Get-Item -LiteralPath $last).LastWriteTimeUtc).TotalHours -ge 6)){
   [void][IO.Directory]::CreateDirectory($updateDir);[IO.File]::WriteAllText($last,'checked');$script:updateAuto=$true;[void](Start-UpdateProcess 'check')
  }
 }catch{}
})
$timer.Add_Tick({
 if($script:updateResumePending){
  $intent=Join-Path $updateDir 'resume.json'
  if(Get-OwnerRunning){
   if((Test-Path -LiteralPath $intent) -and -not(Test-BPLink $intent)){Remove-Item -LiteralPath $intent -Force -ErrorAction SilentlyContinue}
   $script:updateResumePending=$false;[void](Write-BPEvent $base I_UPDATE_RESUMED '按升级前状态恢复本机引擎。')
  }elseif(-not $script:updateResumeWarned -and $script:launchProcess -and $script:launchProcess.HasExited){
   $script:updateResumeWarned=$true;$lblStatus.Text='升级后后台尚未恢复，请点①重试；恢复意图保留。'
  }
 }
})
$stopTask=New-Button $tabHome '停止卡住任务' 670 650 150 38
$stopTask.Add_Click({$task=if($script:backupTask -and -not $script:backupTask.done){$script:backupTask}elseif($script:bpTask -and -not $script:bpTask.ready -and -not $script:bpTask.done){$script:bpTask}else{$script:diagTask};if(Request-BPTaskStop $task 'manual'){$lblStatus.Text='正在停止自有任务，稍候重试。'}else{Msg '没有待停止的已核验安装任务（不停止已就绪机器人或其他程序）。'}})
$about=New-Button $tabHome '关于' 507 650 150 38;$about.Add_Click({Msg ('机器人部署 '+$release+' / 全功能版。底层 AstrBot 4.30.3；QQ 本人回复联调，微信扫码回复暂未开放。许可证随发行包。')})
$reveal=New-Check $tabAccount '显示密码' 20 185 150 $false
$reveal.Add_CheckedChanged({$script:hideAt=[datetime]::UtcNow.AddSeconds(30);$txtDashPassword.UseSystemPasswordChar=-not $reveal.Checked})
$timer.Add_Tick({
 if($reveal.Checked -and [datetime]::UtcNow -ge $script:hideAt){$reveal.Checked=$false}
 if(Get-OwnerRunning){$homeStatus.Text='引擎已运行 ✓ · QQ 见③，微信暂未开放' ;$homeStatus.ForeColor=[Drawing.Color]::DarkGreen;$homeButtons[0].Text='① 机器人已安装 ✓'}
 else{$homeButtons[0].Text='① 安装 / 启动机器人';$homeStatus.Text=$(if($script:licenseActive){'已激活 · '}else{'待激活 · '})+$lblStatus.Text;$homeStatus.ForeColor=[Drawing.Color]::DarkRed}
})
$timer.Add_Tick({
 if($script:qqReceiptCount -gt 0){$homeButtons[2].Text='③ QQ 回复已获回执 ✓';$homeButtons[2].ForeColor=[Drawing.Color]::DarkGreen}
 elseif($lblQQWire.Text -like '*已连接 AstrBot*'){$homeButtons[2].Text='③ QQ 已连接 · 待回复';$homeButtons[2].ForeColor=[Drawing.Color]::DarkGreen}
 else{$homeButtons[2].Text='③ QQ 扫码登录';$homeButtons[2].ForeColor=[Drawing.Color]::Black}
})
$refresh=New-Button $tabHome '同步授权' 668 650 148 38
$refresh.Add_Click({
 $r=Invoke-License 'refresh'
 if(Test-LicenseResult $r){
  if([string]$r.tier -ne $script:licenseTier -or ($r.pro_enabled -eq $true) -ne $script:proEnabled){Msg '授权已更新，重新打开 机器人部署 即可同步，不需要重装。';$form.Close()}
  else{$script:licenseActive=$true;Msg '授权已同步。'}
 }else{
  # CLI status is the authoritative cached signed grant, not refresh network success.
  $current=Invoke-License 'status'
  if(-not (Test-LicenseResult $current)){Msg '当前授权无法验证，请重新打开软件或联系客服。';$script:licenseActive=$false;if(Get-OwnerRunning){[IO.File]::WriteAllText((Join-Path $base 'botpilot-control.request'),'stop')};$form.Close()}
  else{Msg '联网同步未完成；本机有效授权仍可使用。'}
 }
})
$backup=New-Button $tabHelp '升级前备份整个目录' 285 548 245 38
$backup.Add_Click({
 if((Port-Open 6185) -or (Port-Open 6199) -or ($script:launchProcess -and -not $script:launchProcess.HasExited) -or $script:actionProcess){Msg '请先正常退出后台和 QQ 组件，待本机操作结束再备份。';return}
 if([Windows.Forms.MessageBox]::Show('确认其他窗口已关闭？将在同级文件夹生成仅供本人恢复的完整副本，含本机配置和登录态。需足够磁盘空间，勿上传或分享。','升级前备份',[Windows.Forms.MessageBoxButtons]::YesNo) -ne [Windows.Forms.DialogResult]::Yes){return}
 try{$script:backupTask=Start-BPTask $base 'upgrade-backup.ps1' '';$backup.Enabled=$false;$backup.Text='正在备份并核验…';$homeButtons[0].Enabled=$false;$btnInstall.Enabled=$false}catch{Msg '备份无法启动，请检查写权限。'}
})
$shortcut=New-Button $tabHelp '创建桌面快捷方式' 20 548 240 38
$shortcut.Add_Click({
 try{
  $desktop=[Environment]::GetFolderPath('DesktopDirectory')
  $target=Join-Path $desktop '机器人部署.lnk'
  $sh=New-Object -ComObject WScript.Shell
  $link=$sh.CreateShortcut($target);$link.TargetPath=$launcher;$link.WorkingDirectory=(Split-Path $launcher -Parent);$link.Description='机器人部署';$link.Save()
  Msg '已创建桌面快捷方式。'
 }catch{Msg '无法创建快捷方式，请检查桌面权限。'}
})
$restoreInitial=New-Button $tabAccount '一键找回密码（无需手机）' 20 625 390 42
$restoreInitial.BackColor=[Drawing.Color]::LightSkyBlue
$restoreInitial.Font=New-Object Drawing.Font('Microsoft YaHei UI',13,[Drawing.FontStyle]::Bold)
$restoreInitial.Add_Click({
 if(Get-CredentialChangeBusy){Msg '正在应用账号密码，请等待完成。';return}
 $current=Get-BPCredential $dataDir
 if($current){Refresh-CredentialView -Force;$script:hideAt=[datetime]::UtcNow.AddSeconds(30);$reveal.Checked=$true;$lblStatus.Text='已找回，30 秒后隐藏。请勿截图。';$current=$null;return}
 if((Get-BPCredential $dataDir) -and -not (Port-Open 6185)){$lblStatus.Text='正在重新启动并核验原密码……';Open-RootScript 'start.ps1' '-NoBrowser';return}
 if(-not (Get-Command Get-BPInitialCredential -ErrorAction SilentlyContinue)){[void](Request-Reset);return}
 $initial=Get-BPInitialCredential $dataDir
 if(-not $initial){[void](Request-Reset);return}
 if((Port-Open 6185) -and -not (Get-OwnerRunning)){Msg '检测到其他后台，请正常关闭后重试。';return}
 if($script:launchProcess -and -not $script:launchProcess.HasExited -and -not (Get-OwnerRunning)){Msg '正在安装，请等待完成。';return}
 $yes=[Windows.Forms.MessageBox]::Show('确认恢复本机首次核验的账号密码？后台将安全重启并实测登录；不删除机器人配置。','恢复初始账号密码',[Windows.Forms.MessageBoxButtons]::YesNo)
 if($yes -ne [Windows.Forms.DialogResult]::Yes){return}
 try{
  Begin-CredentialChange
  Set-BPCredential $dataDir $initial.username $initial.password -Custom
  $lblStatus.Text='正在恢复初始账号密码并重新核验……'
  if(Get-OwnerRunning){[IO.File]::WriteAllText((Join-Path $base 'botpilot-control.request'),'custom')}else{Open-RootScript 'start.ps1' '-Mode SetCustom -ConfirmedReset'}
 }catch{Msg '无法安全提交初始账号密码，旧密码不会静默显示为成功。'}finally{$initial=$null}
})
$stopEngine=New-Button $tabHome '停止机器人' 24 698 188 36
$stopEngine.Add_Click({
 if(-not (Get-OwnerRunning)){Msg '没有本软件可安全控制的运行实例。';return}
 $yes=[Windows.Forms.MessageBox]::Show('确认停止当前机器人？不会删除账号、配置或记录。','停止机器人',[Windows.Forms.MessageBoxButtons]::YesNo)
 if($yes -eq [Windows.Forms.DialogResult]::Yes){$script:qqAutorecover=$false;$chkQQRecover.Checked=$false;$script:qqRestoreAttempts=2;[IO.File]::WriteAllText((Join-Path $base 'botpilot-control.request'),'stop');$homeStatus.Text='已请求停止，等待本机后台退出。'}
})
$progress=New-Object Windows.Forms.ProgressBar
$progress.Location=New-Object Drawing.Point(222,702);$progress.Size=New-Object Drawing.Size(590,24);$progress.Style='Marquee';$progress.Visible=$false;$tabHome.Controls.Add($progress)
$timer.Add_Tick({
 # No fabricated transfer percentage: log event codes show stage only.
 $running=Get-OwnerRunning
 if($script:backupTask){
  $b=Get-BPFeedback $script:backupTask $false
  if($script:backupTask.done){
   $script:backupTask=$null;$backup.Enabled=$true;$backup.Text='升级前备份整个目录';$btnInstall.Enabled=$true;$homeButtons[0].Enabled=$true
   if(-not $b){Msg '已在软件文件夹旁保存 BotPilot-Backup 副本。请保密，不要上传。'}
  }
  if($b){Msg $b.message}
 }
 $feedback=Get-BPFeedback $script:bpTask $running
 $diagnostic=Get-BPFeedback $script:diagTask $false
 if($diagnostic){Msg $diagnostic.message}
 if(-not $script:backupTask -and $script:bpTask -and ($script:bpTask.done -or $running)){$btnInstall.Enabled=$true;$homeButtons[0].Enabled=$true}
 $progress.Visible=($script:bpTask -and -not $script:bpTask.done -and -not $script:bpTask.warned -and -not $running)
 if($feedback){
  $lblStatus.Text=$feedback.message;$lblStatus.Refresh()
  $detail=''
  try{
   $file=Get-Item -LiteralPath (Join-Path $base 'components/component-progress.json') -ErrorAction Stop
   $failure=Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8|ConvertFrom-Json
   if($feedback.code -ne 41 -and $file.LastWriteTimeUtc -ge $script:bpTask.begin -and $failure.status -eq 'failed'){$detail=[Environment]::NewLine+[string]$failure.summary}
  }catch{}
  Msg ($feedback.message+$detail)
  if($feedback.code -eq 41){if(Show-Activation -Force){$lblStatus.Text='已激活，请点①重试。'}}
 }
 if($script:bpTask -and -not $script:bpTask.done -and -not $script:bpTask.warned -and -not $running){
  try{$pp=Join-Path $base 'components/component-progress.json';$f=Get-Item -LiteralPath $pp -ErrorAction Stop
   if($f.LastWriteTimeUtc -ge $script:bpTask.begin -and ([DateTime]::UtcNow-$f.LastWriteTimeUtc).TotalSeconds -lt 5){
    $q=Get-Content -LiteralPath $pp -Raw -Encoding UTF8|ConvertFrom-Json
    if([string]$q.component -match '^[A-Za-z0-9_.-]{1,104}$' -and [int]$q.percent -ge 0 -and [int]$q.percent -le 100){
     $progress.Style='Continuous';$progress.Value=[int]$q.percent
     $info=('{0}/{1} {2} · {3}/{4} MiB · {5} KiB/s · 约 {6} 秒' -f $q.index,$q.total,$q.component,[math]::Round($q.bytes/1MB,1),[math]::Round($q.size/1MB,1),$q.speed_kib,$q.eta_seconds)
     if($q.source -match '^[a-z0-9.-]+$'){$info+=' · '+$q.source}
     if($q.status -eq 'testing'){$info='正在测速 '+$q.component+'，稍后自动选择来源…'}
     if($q.status -eq 'connecting'){$info='正在连接 '+$q.component+' · '+$q.source}
     if($q.status -eq 'switching'){$info='当前来源慢或不可用，正在尝试其他来源…'}
     $homeStatus.Text=$info;$lblStatus.Text=$info;$lblStatus.Font=$tabAccount.Font
    }
   }else{$progress.Style='Marquee'}
  }catch{$progress.Style='Marquee'}
 }
})

try{
 $desktop=[Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory)
 if($desktop -and (Test-Path -LiteralPath $desktop -PathType Container)){
  $target=Join-Path $desktop '机器人部署.lnk'
  $shell=New-Object -ComObject WScript.Shell
  foreach($shortcutName in @('机器人部署.lnk','BotPilot 机器人.lnk','BotPilot.lnk')){
   $previous=Join-Path $desktop $shortcutName
   if(Test-Path -LiteralPath $previous -PathType Leaf){
    $prior=$shell.CreateShortcut($previous)
    if($prior.TargetPath -ieq $oldEntry -and -not $prior.Arguments){$prior.TargetPath=$launcher;$prior.WorkingDirectory=$appRoot;$prior.Description='机器人部署';$prior.Save()}
   }
  }
  if(-not(Test-Path -LiteralPath $target)){
   $sh=New-Object -ComObject WScript.Shell
   $link=$sh.CreateShortcut($target);$link.TargetPath=$launcher;$link.WorkingDirectory=(Split-Path $launcher -Parent);$link.Description='机器人部署';$link.Save()
  }
 }
}catch{}
$form.Add_Shown({
 if(-not $script:updateResumed -and $chkAuto.Checked -and $script:licenseActive -and -not (Port-Open 6185) -and (Test-Path -LiteralPath (Join-Path $dataDir '.astrbot') -PathType Leaf) -and (Test-BPOwner $dataDir)){
  Open-RootScript 'start.ps1' '-NoBrowser'
 }
})
try{$timer.Start();$qrTimer.Start();Refresh-Status;[void]$form.ShowDialog()}finally{if($script:qqWeb){try{$script:qqWeb.StandardInput.Close()}catch{}};if($timer){$timer.Stop();$timer.Dispose()};if($qrTimer){$qrTimer.Stop();$qrTimer.Dispose()};if($guiOwned){try{$guiMutex.ReleaseMutex()}catch{}};$guiMutex.Dispose()}
