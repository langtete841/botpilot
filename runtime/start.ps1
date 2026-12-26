# Single AstrBot 4.30.3 startup path. Windows PowerShell 5.1 compatible.
[CmdletBinding()]
param(
  [ValidateSet('Start','Initialize','Reset','SetCustom')][string]$Mode = 'Start',
  [switch]$ConfirmedReset,
  [switch]$NoPause,
  [switch]$NoBrowser
)
$ErrorActionPreference = 'Stop'
$script:base = [IO.Path]::GetFullPath($PSScriptRoot)
. (Join-Path $PSScriptRoot 'license-guard.ps1')
. (Join-Path $PSScriptRoot 'install-flow.ps1')
if(-not (Test-BPAppEntitlement)){[void](Write-BPEvent $script:base E_LICENSE_REQUIRED '启动授权失败，退出码 41。');Write-Host 'E_LICENSE_REQUIRED 请先打开机器人部署并完成邀请码激活。';exit 41}
if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){
 $tr=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
 if(($script:base+'\').StartsWith($tr,[StringComparison]::OrdinalIgnoreCase)){Write-Host '请先完整解压软件到普通文件夹，再双击运行。' -ForegroundColor Yellow;try{Read-Host '按回车关闭'|Out-Null}catch{};exit 2}
}
$script:dataDir = Join-Path $script:base 'astrbot-data'
$script:logFile = Join-Path $script:base 'startup.log'
$script:result = 1
$script:release = '20261226-R7'
$script:cliVersion = '4.30.3'
$mutex = $null
$owned = $false
$locationPushed = $false
$script:python=$null
$script:freshCredential=$null
$script:distReady=$false
$script:runningState=Join-Path $script:base 'botpilot-running.json'
$script:openRequest=Join-Path $script:base 'botpilot-open.request'
$script:controlRequest=Join-Path $script:base 'botpilot-control.request'
$script:liveAuth='pending'
$script:ownerStatus='pending'
$script:activeEngine=$null
. (Join-Path $script:base 'credentials.ps1')

function Note([string]$Code,[string]$Message) {
  $line = '[{0}] {1} {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$Code,$Message
  Write-Host $line
  try {
    if ([IO.File]::Exists($script:logFile) -and ([IO.FileInfo]$script:logFile).Length -gt 256KB) {
      [IO.File]::WriteAllText($script:logFile,'',[Text.UTF8Encoding]::new($true))
    }
    Add-Content -LiteralPath $script:logFile -Value $line -Encoding UTF8 -ErrorAction Stop
  } catch { Write-Host '日志无法写入，请检查文件夹写入权限。' -ForegroundColor Yellow }
}
function Fail([string]$Code,[string]$Message) {
  Note $Code $Message
  throw [InvalidOperationException]::new($Code)
}
function Resolve-Cli {
  $candidates = New-Object 'System.Collections.Generic.List[string]'
  $candidates.Add((Join-Path $script:base '.runtime\venv\Scripts\astrbot.exe'))
  $candidates.Add((Join-Path $script:base '.runtime\venv\bin\astrbot'))
  if ($env:UV_TOOL_BIN_DIR) { $candidates.Add((Join-Path $env:UV_TOOL_BIN_DIR 'astrbot.exe')) }
  if ($env:XDG_BIN_HOME) { $candidates.Add((Join-Path $env:XDG_BIN_HOME 'astrbot.exe')) }
  if ($env:XDG_DATA_HOME) { $candidates.Add((Join-Path (Join-Path $env:XDG_DATA_HOME '..\bin') 'astrbot.exe')) }
  if ($env:USERPROFILE) { $candidates.Add((Join-Path $env:USERPROFILE '.local\bin\astrbot.exe')) }
  if ($env:APPDATA) { $candidates.Add((Join-Path $env:APPDATA 'uv\tools\astrbot\Scripts\astrbot.exe')) }
  if ($env:UV_TOOL_DIR) { $candidates.Add((Join-Path $env:UV_TOOL_DIR 'astrbot\Scripts\astrbot.exe')) }
  if ($env:LOCALAPPDATA) { $candidates.Add((Join-Path $env:LOCALAPPDATA 'uv\tools\astrbot\Scripts\astrbot.exe')) }
  $uv = Get-Command uv -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $uv -and $env:USERPROFILE) {
    $uvPath = Join-Path $env:USERPROFILE '.local\bin\uv.exe'
    if (Test-Path -LiteralPath $uvPath -PathType Leaf) { $uv = Get-Item -LiteralPath $uvPath }
  }
  if ($uv) {
    try {
      $up = if ($uv.Source) { $uv.Source } else { $uv.FullName }
      $bin = @(& $up tool dir --bin 2>$null)
      if ($LASTEXITCODE -eq 0 -and $bin.Count -eq 1 -and [IO.Path]::IsPathRooted(([string]$bin[0]).Trim())) {
        $candidates.Add((Join-Path ([string]$bin[0]).Trim() 'astrbot.exe'))
      }
    } catch { }
  }
  $onPath = Get-Command astrbot -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($onPath) { $candidates.Add($onPath.Source) }
  foreach ($p in $candidates) {
    try {
      if ([IO.Path]::IsPathRooted($p) -and (Test-Path -LiteralPath $p -PathType Leaf)) {
        $resolved = (Get-Item -LiteralPath $p -ErrorAction Stop).FullName
        if ([IO.Path]::GetFileName($resolved) -in @('astrbot.exe','astrbot')) { return $resolved }
      }
    } catch { }
  }
  return $null
}
function Port-Open([int]$Port) {
  $client = New-Object Net.Sockets.TcpClient
  try { $task=$client.ConnectAsync('127.0.0.1',$Port); return ($task.Wait(300) -and $client.Connected) }
  catch { return $false }
  finally { $client.Dispose() }
}
function Start-Cli([string]$Exe,[string]$Arguments,[string]$InitialPassword='') {
  # FileName and WorkingDirectory are separate, absolute values, never shell interpolation.
  $current = [IO.Path]::GetFullPath((Get-Location).ProviderPath)
  if ($current -ne [IO.Path]::GetFullPath($script:dataDir)) {
    Fail 'E_CWD' '当前目录不是 astrbot-data，已停止；请重新打开软件。'
  }
  $si = New-Object System.Diagnostics.ProcessStartInfo
  $si.FileName = $Exe
  $si.Arguments = $Arguments
  $si.WorkingDirectory = $script:dataDir
  $si.UseShellExecute = $false
  # Only child environment; do not rewrite existing user config.
  $si.EnvironmentVariables['ASTRBOT_ROOT'] = $script:dataDir
  $si.EnvironmentVariables['DASHBOARD_HOST'] = '127.0.0.1'
  $si.EnvironmentVariables['DASHBOARD_PORT'] = '6185'
  $si.EnvironmentVariables['ASTRBOT_DISABLE_METRICS'] = '1'
  $si.EnvironmentVariables.Remove('ASTRBOT_RESET_DASHBOARD_PASSWORD')
  $si.EnvironmentVariables.Remove('ASTRBOT_DASHBOARD_INITIAL_PASSWORD')
  if ($InitialPassword) { $si.EnvironmentVariables['ASTRBOT_DASHBOARD_INITIAL_PASSWORD'] = $InitialPassword }
  $child = [Diagnostics.Process]::Start($si)
  if ($null -eq $child) { Fail 'E_PROCESS' '无法启动 AstrBot 进程，请检查系统权限。' }
  return $child
}
# Version check uses the exact same executable and OS working directory as init/run.
function Confirm-CliVersion([string]$Exe) {
  $si = New-Object Diagnostics.ProcessStartInfo
  $si.FileName=$Exe; $si.Arguments='--version'; $si.WorkingDirectory=$script:dataDir
  $si.UseShellExecute=$false; $si.RedirectStandardOutput=$true; $si.RedirectStandardError=$true
  $si.EnvironmentVariables['ASTRBOT_ROOT']=$script:dataDir
  $si.EnvironmentVariables.Remove('ASTRBOT_RESET_DASHBOARD_PASSWORD')
  $si.EnvironmentVariables.Remove('ASTRBOT_DASHBOARD_INITIAL_PASSWORD')
  if($script:freshCredential){$si.EnvironmentVariables['ASTRBOT_DASHBOARD_INITIAL_PASSWORD']=$script:freshCredential.password}
  $p=$null
  try {
    $p=[Diagnostics.Process]::Start($si)
    if(-not $p){return $false}
    $out=$p.StandardOutput.ReadToEndAsync();$err=$p.StandardError.ReadToEndAsync()
    if(-not $p.WaitForExit(15000)){try{$p.Kill()}catch{};Note 'E_CLI_TIMEOUT' 'CLI 版本检查超时。';return $false}
    if($p.ExitCode -ne 0){Note 'E_CLI_EXIT' ('CLI 版本检查退出码 {0}，可能是 Python/依赖缺失。' -f $p.ExitCode);return $false}
    if(-not $out.Wait(2000)){return $false}
    if($out.Result -notmatch '(?im)^AstrBot(?: CLI)?[,]? (?:version[: ]+)4\.30\.3\s*$'){Note 'E_CLI_VERSION' 'CLI 版本不匹配；此包只验收 AstrBot 4.30.3。';return $false}
    Note 'I_CLI_VERSION' '实际 CLI 返回 AstrBot 4.30.3。'
    return $true
  } catch {Note 'E_CLI_EXEC' 'CLI 无法执行（可能缺依赖或目标 Python 已移动）。';return $false}
  finally {if($p){$p.Dispose()}}
}
function Check-Config([string]$Cfg) {
  if (-not (Test-Path -LiteralPath $Cfg -PathType Leaf)) { return $false }
  try {
    $v = Get-Content -LiteralPath $Cfg -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $v -or -not ($v -is [pscustomobject]) -or $null -eq $v.dashboard) { return $false }
    return $true
  } catch { return $false }
}
function Resolve-Python([string]$Exe){
 $c=New-Object 'System.Collections.Generic.List[string]'
 $c.Add((Join-Path (Split-Path -Parent $Exe) 'python.exe'))
 $c.Add((Join-Path (Split-Path -Parent $Exe) 'python'))
 $c.Add((Join-Path $script:base '.runtime/venv/Scripts/python.exe'))
 $c.Add((Join-Path $script:base '.runtime/venv/bin/python'))
 foreach($v in @($env:UV_TOOL_DIR,$(if($env:APPDATA){Join-Path $env:APPDATA 'uv/tools'}),$(if($env:LOCALAPPDATA){Join-Path $env:LOCALAPPDATA 'uv/tools'}))){
  if($v){$c.Add((Join-Path $v 'astrbot/Scripts/python.exe'));$c.Add((Join-Path $v 'astrbot/bin/python'))}
 }
 $uv=Get-Command uv -CommandType Application -ErrorAction SilentlyContinue|Select-Object -First 1
 if(-not $uv -and $env:USERPROFILE){$u=Join-Path $env:USERPROFILE '.local/bin/uv.exe';if(Test-Path -LiteralPath $u -PathType Leaf){$uv=Get-Item -LiteralPath $u}}
 if($uv){try{$up=if($uv.Source){$uv.Source}else{$uv.FullName};$paths=@(& $up tool dir 2>$null);if($LASTEXITCODE -eq 0 -and $paths.Count -eq 1 -and [IO.Path]::IsPathRooted(([string]$paths[0]).Trim())){$c.Add((Join-Path ([string]$paths[0]).Trim() 'astrbot/Scripts/python.exe'));$c.Add((Join-Path ([string]$paths[0]).Trim() 'astrbot/bin/python'))}}catch{}}
 foreach($x in $c){
  if(-not (Test-Path -LiteralPath $x -PathType Leaf)){continue}
  $q=$null
  try{
   $si=New-Object Diagnostics.ProcessStartInfo;$si.FileName=$x;$si.Arguments='-c "import astrbot; print(astrbot.__version__)"';$si.WorkingDirectory=$script:dataDir;$si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
   $si.EnvironmentVariables['ASTRBOT_ROOT']=$script:dataDir;$si.EnvironmentVariables.Remove('ASTRBOT_RESET_DASHBOARD_PASSWORD');$si.EnvironmentVariables.Remove('ASTRBOT_DASHBOARD_INITIAL_PASSWORD');if($script:freshCredential){$si.EnvironmentVariables['ASTRBOT_DASHBOARD_INITIAL_PASSWORD']=$script:freshCredential.password}
   $q=[Diagnostics.Process]::Start($si);$o=$q.StandardOutput.ReadToEndAsync();$e=$q.StandardError.ReadToEndAsync()
   if(-not $q.WaitForExit(10000)){try{$q.Kill()}catch{};continue}
   if($q.ExitCode -eq 0 -and $o.Wait(1000) -and $o.Result.Trim() -ceq '4.30.3'){return (Get-Item -LiteralPath $x).FullName}
  }catch{}finally{if($q){$q.Dispose()}}
 }
 return $null
}
function Run-BPHelper([string]$Name,[string]$Arguments,[string]$InputValue='', [int]$Timeout=60000){
 if(-not $script:python){return @{code=91;value='unavailable'}}
 $file=Join-Path $script:base $Name
 if(-not (Test-Path -LiteralPath $file -PathType Leaf)){return @{code=92;value='unavailable'}}
 $si=New-Object Diagnostics.ProcessStartInfo;$si.FileName=$script:python
 $si.Arguments=('"{0}" {1}' -f $file,$Arguments);$si.WorkingDirectory=$script:dataDir
 $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardInput=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
 $si.EnvironmentVariables['ASTRBOT_ROOT']=$script:dataDir
 $si.EnvironmentVariables['PYTHONIOENCODING']='utf-8'
 $si.EnvironmentVariables.Remove('ASTRBOT_RESET_DASHBOARD_PASSWORD')
 $si.EnvironmentVariables.Remove('ASTRBOT_DASHBOARD_INITIAL_PASSWORD')
 # Avoid environment proxies for loopback authentication.
 foreach($v in @('HTTP_PROXY','HTTPS_PROXY','ALL_PROXY','http_proxy','https_proxy','all_proxy')){$si.EnvironmentVariables.Remove($v)}
 $si.EnvironmentVariables['NO_PROXY']='127.0.0.1,localhost'
 $q=$null
 try{
  $q=[Diagnostics.Process]::Start($si)
  $o=$q.StandardOutput.ReadToEndAsync();$e=$q.StandardError.ReadToEndAsync()
  if($InputValue){$bytes=[Text.Encoding]::UTF8.GetBytes($InputValue+"
");$q.StandardInput.BaseStream.Write($bytes,0,$bytes.Length);$q.StandardInput.BaseStream.Flush();[Array]::Clear($bytes,0,$bytes.Length)}
  $q.StandardInput.Close()
  if(-not $q.WaitForExit($Timeout)){try{$q.Kill();$q.WaitForExit(2000)|Out-Null}catch{};return @{code=93;value='timeout'}}
  $value='unavailable';if($o.Wait(1000)){$x=$o.Result.Trim();if($x -in @('authenticated','setup_required','totp_required','timeout','unavailable','browser_failed','failed','already_authenticated','owner_verified','owner_probable','owner_foreign','owner_dead','owner_time','owner_unknown','owner_unverified','credential_missing','auth_rejected','auth_rate_limited','auth_unconfirmed')){$value=$x}elseif($Arguments.StartsWith('owner-details ')){try{$obj=$x|ConvertFrom-Json -ErrorAction Stop;$value=$obj}catch{}}}
  return @{code=$q.ExitCode;value=$value}
 }catch{return @{code=94;value='unavailable'}}finally{if($q){$q.Dispose()};$InputValue=$null}
}
function Test-NativePassword($Credential){
 if(-not $Credential){return 11}
 $j=@{username=$Credential.username;password=$Credential.password}|ConvertTo-Json -Compress
 $r=Run-BPHelper 'set_dashboard_password.py' 'verify-custom' $j 35000
 return [int]$r.code
}
function Set-NativePassword($Credential){
 $j=@{username=$Credential.username;password=$Credential.password}|ConvertTo-Json -Compress
 $r=Run-BPHelper 'set_dashboard_password.py' 'set-custom' $j 35000
 if($r.code -ne 0){return $false}
 return ((Test-NativePassword $Credential) -eq 0)
}
function Save-VerifiedPassword($Credential){
 try{
  $Credential.username=Get-BPConfigUsername $script:dataDir
  Commit-BPCredential $script:dataDir $Credential
  $stored=Get-BPCredential $script:dataDir
  if(-not $stored){throw 'E_CREDENTIAL_READBACK'}
  try{Set-BPCredential $script:dataDir $stored.username $stored.password -Initial -NativeStamp $stored.nativeStamp}catch{Note 'W_INITIAL_RECOVERY' '初始恢复凭据暂无法保存。'}
  Note 'I_PASSWORD_SAVED' '磁盘原生核验通过，账号密码已安全保存，可立即查看；运行中登录另行核验。'
  return $true
 }catch{Note 'W_PASSWORD_STORE' '密码保存未核实；保留后台启动，软件不显示未经确认的密码。';return $false}
}
function Repair-BPPassword($Candidate,[bool]$MayReset){
 try{
  if(-not $Candidate){return $false}
  $Candidate.username=Get-BPConfigUsername $script:dataDir
  $code=Test-NativePassword $Candidate
  if($code -eq 0){return (Save-VerifiedPassword $Candidate)}
  # If the helper itself is unavailable, a sealed previously native-verified stamp
  # still proves the unchanged config; it is not a second password hash calculation.
  if($code -notin @(10,11) -and (Test-BPCredentialMatch $script:dataDir $Candidate)){
   Note 'W_PASSWORD_HELPER' '原生核验助手暂不可用；保留与上次原生核验完全一致的本机凭据。'
   return $true
  }
  if(-not $MayReset){return $false}
  # Pending first-run credential or explicit confirmed reset only.
  Note 'W_PASSWORD_REPAIR' ('原生密码确认需要修复（状态 '+$code+'），正在尝试。')
  if(Set-NativePassword $Candidate){
   Note 'I_PASSWORD_REPAIRED' '已用原生函数修复磁盘密码；保存后直接显示。'
   return (Save-VerifiedPassword $Candidate)
  }
  # Do not generate a second password after a failed native write. Keep the pending value.
  Note 'W_PASSWORD_REPAIR' '原生写入未通过；保留待处理凭据，不连续生成密码。'
 }catch{}
 Note 'W_PASSWORD_RECOVERY' '本次原生密码修复未通过，后台仍将启动；可正常关闭后用首页的重置按钮重试。不会显示未核验的密码。'
 return $false
}
function Reset-BPPassword {
 if(-not $ConfirmedReset -or -not (Test-BPOwner $script:dataDir)){Note 'W_PASSWORD_CONFIRM' '重置密码需先在软件确认；保持原密码。';return}
 try{
  $c=@{username=(Get-BPConfigUsername $script:dataDir);password=(New-BotPilotPassword)}
  Set-BPCredential $script:dataDir $c.username $c.password -Pending
  if(-not (Repair-BPPassword $c $true)){Note 'W_PASSWORD_RECOVERY' '本次重置未核实；后台继续启动。'}
 }catch{Note 'W_PASSWORD_RECOVERY' '本次重置未核实；后台继续启动。'}
 if(-not (Get-BPCredential $script:dataDir)){Clear-BPReadableCredential $script:dataDir}
}
function Complete-BPCustomPassword {
 # Custom names/passwords travel via local protected staging and UTF-8 stdin only.
 # Never auto-replay an unconfirmed change while starting normally.
 $paths=Get-BPCredentialPaths $script:dataDir
 $c=Read-BPProtected $paths.custom
 if(-not $c -or -not (Test-BPCustomInput $c.username $c.password)){return $false}
 $inputJson=@{username=$c.username;password=$c.password}|ConvertTo-Json -Compress
 $ok=$false
 try{
  if($Mode -eq 'SetCustom' -and $ConfirmedReset){
   if(-not (Test-BPOwner $script:dataDir)){return $false}
   $set=Run-BPHelper 'set_dashboard_password.py' 'set-custom' $inputJson 35000
   if($set.code -ne 0){Note 'W_CUSTOM_PASSWORD' ('自定义账密未确认（状态 '+$set.code+'）；后台继续启动。');return $false}
  }
  $verify=Run-BPHelper 'set_dashboard_password.py' 'verify-custom' $inputJson 35000
  if($verify.code -eq 0 -and (Save-VerifiedPassword $c)){
   if([IO.File]::Exists($paths.custom)){[IO.File]::Delete($paths.custom)}
   Note 'I_CUSTOM_STAGED' '自定义用户名和密码已原生写入，可查看；待后台实际登录验证。'
   $ok=$true
  }
 }catch{Note 'W_CUSTOM_PASSWORD' '自定义账密未确认；后台继续启动，不显示未经核验的密码。'}
 finally{$inputJson=$null;$c=$null}
 return $ok
}
function Show-BPConsoleCredential { return }
function Open-BPBrowser {
 if($NoBrowser){return}
 $c=Get-BPVerifiedCredential $script:dataDir
 if(-not $c){
  Note 'W_PASSWORD_UNKNOWN' '自动登录未核验；②可查看磁盘已保存账密。若端口归属失败，请先退出旧后台并重启，不必重置密码。'
  return
 }
 if(-not $script:distReady){
  Note 'W_LOGIN_FALLBACK' '后台已启动，自动登录环境未准备；密码可在软件中复制粘贴。'
  try{Start-Process 'http://127.0.0.1:6185/' -ErrorAction Stop}catch{Note 'W_BROWSER' '浏览器未能自动打开。'}
  return
 }
 Note 'I_LOGIN_BEGIN' '正在打开浏览器并通过后台正常登录接口登录。'
 $dist=Join-Path $script:dataDir 'data/dist'
 $ownerArgs=Get-BPOwnerArguments $script:activeEngine
 $args=('--dist "{0}" --owned-root "{1}" --ttl 35 {2}' -f $dist,$script:base,$ownerArgs)
 $inputJson=$c|ConvertTo-Json -Compress
 $r=Run-BPHelper 'auto_login.py' $args $inputJson 45000
 $inputJson=$null;$c=$null
 switch($r.value){
  'authenticated'{Note 'I_LOGIN_OK' '浏览器原生登录已通过，正在进入后台。'}
  'already_authenticated'{Note 'I_LOGIN_OK' '浏览器已登录后台。'}
  'setup_required'{Note 'W_LOGIN_SETUP' '已通过账号验证；后台还要求原生首次安全设置，请按页面完成。'}
  'totp_required'{Note 'W_LOGIN_TOTP' '后台启用了双重验证，请在浏览器完成验证；不会绕过。'}
  'timeout'{Note 'W_LOGIN_TIMEOUT' '自动登录未收到确认；请在软件复制密码粘贴到登录页。'}
  'failed'{Note 'W_LOGIN_FALLBACK' '自动登录未成功，请复制软件显示的密码粘贴到登录页。'}
  default{Note 'W_LOGIN_FALLBACK' '自动登录环境不可用，请复制密码粘贴到登录页。';try{Start-Process 'http://127.0.0.1:6185/' -ErrorAction Stop}catch{Note 'W_BROWSER' '浏览器未能自动打开。'}}
 }
}
function Get-BPOwnerArguments($Engine){
 $start=([DateTimeOffset]$Engine.StartTime).ToUnixTimeSeconds()
 return ('--pid {0} --started {1}' -f $Engine.Id,$start)
}
function Start-VerifiedEngine {
 if(-not $script:python){Fail 'E_RUNTIME' '找不到匹配的 Python；请点安装重试。'}
 $si=New-Object Diagnostics.ProcessStartInfo
 $si.FileName=$script:python;$si.Arguments=('"{0}"' -f (Join-Path $script:base 'bp_engine.py'))
 $si.WorkingDirectory=$script:dataDir;$si.UseShellExecute=$false;$si.RedirectStandardInput=$true
 $si.EnvironmentVariables['ASTRBOT_ROOT']=$script:dataDir
 $si.EnvironmentVariables['DASHBOARD_HOST']='127.0.0.1';$si.EnvironmentVariables['DASHBOARD_PORT']='6185';$si.EnvironmentVariables['ASTRBOT_DISABLE_METRICS']='1'
 $si.EnvironmentVariables.Remove('ASTRBOT_RESET_DASHBOARD_PASSWORD');$si.EnvironmentVariables.Remove('ASTRBOT_DASHBOARD_INITIAL_PASSWORD')
 $keyBytes=New-Object byte[] 32;$rng=[Security.Cryptography.RandomNumberGenerator]::Create()
 try{$rng.GetBytes($keyBytes)}finally{$rng.Dispose()}
 $proofKey=[BitConverter]::ToString($keyBytes).Replace('-','').ToLowerInvariant();[Array]::Clear($keyBytes,0,$keyBytes.Length)
 $si.EnvironmentVariables['BP_OWNER_PROOF_KEY']=$proofKey
 $proof=Join-Path $script:dataDir '.botpilot-owner-proof'
 $tmp=$proof+'.'+[Guid]::NewGuid().ToString('N')+'.tmp'
 $engine=[Diagnostics.Process]::Start($si)
 try{
  if((Test-BPLink $script:dataDir) -or (Test-BPLink $proof)){throw 'E_PROOF_LINK'}
  $stream=[IO.File]::Open($tmp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None);$stream.Dispose()
  Protect-BPReadablePath $tmp
  $j=@{pid=$engine.Id;started=([DateTimeOffset]$engine.StartTime).ToUnixTimeSeconds();key=$proofKey}|ConvertTo-Json -Compress
  $proofBlob=$j
  if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){$proofBlob='dpapi-proof-v1:'+(ConvertFrom-SecureString (ConvertTo-SecureString $j -AsPlainText -Force))}
  [IO.File]::WriteAllText($tmp,$proofBlob,[Text.UTF8Encoding]::new($false))
  if([IO.File]::Exists($proof)){[IO.File]::Delete($proof)};[IO.File]::Move($tmp,$proof)
 }catch{Note 'W_OWNER_PROOF_STORE' '运行归属辅助凭据不可保存，仅使用进程归属核验。'}
 finally{try{if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)}}catch{};$proofKey=$null;$j=$null;$proofBlob=$null;$si.EnvironmentVariables.Remove('BP_OWNER_PROOF_KEY')}
 return $engine
}
function Stop-BPEngine($Engine){
 try{
  if($Engine.HasExited){return $true}
  $Engine.StandardInput.WriteLine('STOP');$Engine.StandardInput.Flush()
  if($Engine.WaitForExit(20000)){return $true}
 }catch{}
 Note 'W_STOP_PENDING' '原后台未正常结束，不会强杀或启动第二份；请关闭原黑窗口后重试。'
 return $false
}
function Publish-RunningState($Engine,[string]$Auth='pending',[string]$Stamp=''){
 $tmp=$script:runningState+'.tmp'
 try{
  $parent=[Diagnostics.Process]::GetCurrentProcess()
  $json=@{release=$script:release;pid=$parent.Id;started=$parent.StartTime.ToUniversalTime().Ticks.ToString();child=$Engine.Id;childTicks=$Engine.StartTime.ToUniversalTime().Ticks.ToString();python=$script:python;auth=$Auth;stamp=$Stamp;owner=$script:ownerStatus}|ConvertTo-Json -Compress
  [IO.File]::WriteAllText($tmp,$json,[Text.UTF8Encoding]::new($false))
  if([IO.File]::Exists($script:runningState)){[IO.File]::Replace($tmp,$script:runningState,[NullString]::Value)}else{[IO.File]::Move($tmp,$script:runningState)}
 }catch{}finally{if([IO.File]::Exists($tmp)){try{[IO.File]::Delete($tmp)}catch{}}}
}
function Test-BPLivePassword($Engine,$Candidate){
 if($Engine.HasExited){return 'owner_dead'}
 $ownerArgs=Get-BPOwnerArguments $Engine
 $owner=Run-BPHelper 'live_auth.py' ('owner '+$ownerArgs) '' 20000
 $script:ownerStatus=$owner.value
 $detail=Run-BPHelper 'live_auth.py' ('owner-details '+$ownerArgs) '' 20000
 foreach($code in @($detail.value.codes)){if($code -match '^[IW]_OWNER_[A-Z_]{2,40}$'){Note $code '监听归属诊断（仅固定事件码）。'}}
 if($owner.value -notin @('owner_verified','owner_probable')){Note 'W_LIVE_OWNER' '无法确认6185属于本次运行，不向未知服务传入密码。';if($owner.value -in @('owner_foreign','owner_dead','owner_time','owner_unknown')){return $owner.value};return 'owner_unknown'}
 if($owner.value -eq 'owner_probable'){Note 'W_OWNER_PROBABLE' '系统监听信息不全，但本次引擎私有挑战通过；允许继续。'}
 else{Note 'I_LIVE_OWNER' '至少一个有效监听属于本次原生引擎进程树。'}
 if(-not $Candidate){return 'credential_missing'}
 $j=@{username=$Candidate.username;password=$Candidate.password}|ConvertTo-Json -Compress
 $result=Run-BPHelper 'live_auth.py' ('login '+$ownerArgs) $j 40000
 $j=$null
 if($result.value -in @('authenticated','totp_required','setup_required','auth_rejected','auth_rate_limited','owner_unverified','owner_foreign','owner_dead','owner_time','owner_unknown','auth_unconfirmed')){return $result.value}
 return 'auth_unconfirmed'
}
function Commit-BPLiveCredential($Engine,$Candidate,[string]$Status){
 try{
  if(-not $Candidate -or $Candidate.username -cne (Get-BPConfigUsername $script:dataDir)){return $false}
  Commit-BPCredential $script:dataDir $Candidate
  $actual=Get-BPCredential $script:dataDir
  if(-not $actual){return $false}
  Publish-RunningState $Engine $Status $actual.nativeStamp
  $verified=Get-BPVerifiedCredential $script:dataDir
  if(-not $verified){return $false}
  try{Set-BPCredential $script:dataDir $verified.username $verified.password -Initial -NativeStamp $verified.nativeStamp}catch{Note 'W_INITIAL_RECOVERY' '初始账密无法安全保存；恢复初始功能暂不可用。'}
  if($Status -eq 'authenticated'){Note 'I_LIVE_AUTH_OK' '已通过正在运行的后台真实登录接口及受保护版本接口；当前账密可登录。'}
  elseif($Status -eq 'totp_required'){Note 'W_LIVE_TOTP' '账号密码通过，后台启用双重验证；必须在浏览器完成。'}
  else{Note 'W_LIVE_SETUP' '账号密码通过，后台仍要求原生安全设置。'}
  return $true
 }catch{return $false}
}
function Wait-BPEngine($Engine){
 $last=[DateTime]::UtcNow
 $licenseCheck=[DateTime]::UtcNow
 while(-not $Engine.HasExited){
  if(([DateTime]::UtcNow-$licenseCheck).TotalMinutes -ge 10){$licenseCheck=[DateTime]::UtcNow;if(-not (Test-BPAppEntitlement)){Note 'E_LICENSE_REQUIRED' '授权已失效，正在正常停止本机引擎；保留全部数据。';if(Stop-BPEngine $Engine){return 'license-stop'}}}
  if([IO.File]::Exists($script:controlRequest)){
   try{$action=[IO.File]::ReadAllText($script:controlRequest).Trim();[IO.File]::Delete($script:controlRequest)}catch{$action=''}
   if($action -in @('custom','restart','stop')){
    if(Stop-BPEngine $Engine){return $action}
   }
  }
  if($script:backendReady -and -not $NoBrowser -and [IO.File]::Exists($script:openRequest)){
   try{[IO.File]::Delete($script:openRequest)}catch{}
   if(([DateTime]::UtcNow-$last).TotalSeconds -gt 3){Open-BPBrowser;Show-BPConsoleCredential;$last=[DateTime]::UtcNow}
  }
  $Engine.WaitForExit(400)|Out-Null
 }
 return 'exit'
}
function Finalize-BPInitial {
 # Password failure must never block a valid init/run. No silent reset of an existing
 # manually changed password: only a pending first-run/confirmed-reset credential is eligible.
 try{
  $paths=Get-BPCredentialPaths $script:dataDir
  $saved=Read-BPProtected $paths.saved
  $pending=Read-BPProtected $paths.pending
  $done=$false
  if($script:freshCredential){$done=Repair-BPPassword $script:freshCredential $true}
  elseif($saved){$done=Repair-BPPassword $saved $false}
  if(-not $done -and $pending){
   $done=Repair-BPPassword $pending $true
  }
  if(-not $done -and $Mode -ne 'SetCustom'){$done=Complete-BPCustomPassword}
  if(-not $done){
   Clear-BPReadableCredential $script:dataDir
   Note 'W_PASSWORD_UNKNOWN' '未取得已确认的本机密码，后台继续启动；使用原密码或在首页确认重置。'
  }
 }catch{Note 'W_PASSWORD_RECOVERY' '密码核验未完成；后台继续启动，原数据保留。'}
 finally{$script:freshCredential=$null}
}
function Ensure-Initialized([string]$Exe) {
  $marker = Join-Path $script:dataDir '.astrbot'
  $cfg = Join-Path $script:dataDir 'data\cmd_config.json'
  # Existing config must never be erased or overwritten by init.
  $cfgExists = Test-Path -LiteralPath $cfg -PathType Leaf
  if ($cfgExists -and -not (Check-Config $cfg)) {
    Fail 'E_CONFIG' '已有配置 JSON 无法读取。原文件已保留；请用本机备份恢复或联系维护者。'
  }
  if ((Test-Path -LiteralPath $marker -PathType Leaf) -and $cfgExists) {
    Note 'I_INIT_SKIPPED' '已确认 .astrbot 与有效配置，跳过初始化，不改现有配置。'
    Finalize-BPInitial
    return
  }
  if ((Test-Path -LiteralPath $marker) -and -not (Test-Path -LiteralPath $marker -PathType Leaf)) {
    Fail 'E_MARKER' '初始化标记不是普通文件；未修改现有数据。'
  }
  if ((Test-Path -LiteralPath $cfg) -and -not $cfgExists) {
    Fail 'E_CONFIG' '配置路径不是普通文件；未修改现有数据。'
  }
  $password=''
  if($script:freshCredential){$password=$script:freshCredential.password}
  elseif(-not $cfgExists){
   $script:freshCredential=@{username='astrbot';password=(New-BotPilotPassword)}
   $password=$script:freshCredential.password
   try{Set-BPCredential $script:dataDir 'astrbot' $password -Pending}catch{Note 'W_PASSWORD_STORE' '本机凭据暂不能持久保存，仍继续初始化。'}
  }
  Note 'I_INIT_BEGIN' '在已核对的 astrbot-data 中执行 astrbot init --yes。'
  $p = $null
  try {
    $p = Start-Cli $Exe 'init --yes' $password
    if (-not $p.WaitForExit(180000)) {
      # Only the exact init child owned by this invocation; no name-based process kill.
      try { $p.Kill(); $p.WaitForExit(5000) | Out-Null } catch {}
      Fail 'E_INIT_TIMEOUT' '初始化超过三分钟，已停止本次启动。请检查本机权限和依赖；保留原数据。'
    }
    if ($p.ExitCode -ne 0) { Fail 'E_INIT_EXIT' ('初始化失败（退出码 {0}），不能继续 run。请查看本窗口及 startup.log。' -f $p.ExitCode) }
    if (-not (Test-Path -LiteralPath $marker -PathType Leaf)) { Fail 'E_INIT_MARKER' '初始化退出但没有生成 .astrbot 标记，停止启动。' }
    if (-not (Check-Config $cfg)) { Fail 'E_INIT_CONFIG' '初始化退出但配置文件未生成或无效，停止启动。' }
    Note 'I_INIT_OK' '已验证 .astrbot 和 data/cmd_config.json。'
    Note 'I_INIT_FILES' ('标记=1 配置=1 config目录='+[int](Test-Path -LiteralPath (Join-Path $script:dataDir 'data/config') -PathType Container)+' plugins目录='+[int](Test-Path -LiteralPath (Join-Path $script:dataDir 'data/plugins') -PathType Container)+' temp目录='+[int](Test-Path -LiteralPath (Join-Path $script:dataDir 'data/temp') -PathType Container))
    Finalize-BPInitial
  } finally {
    $password = $null
    if ($p) { $p.Dispose() }
  }
}
function Open-WhenReady($Child) {
  $deadline=[DateTime]::UtcNow.AddSeconds(75)
  $ready=$false
  while ([DateTime]::UtcNow -lt $deadline -and -not $Child.HasExited) {
    if (Port-Open 6185) {
      try {
        $req=[Net.WebRequest]::Create('http://127.0.0.1:6185/')
        $req.Proxy=$null
        $req.AllowAutoRedirect=$false
        $req.Timeout=2000
        $req.ReadWriteTimeout=2000
        $res=$req.GetResponse()
        try {
          $reader=New-Object IO.StreamReader($res.GetResponseStream())
          try {
            $buf=New-Object char[] 65536
            $n=$reader.ReadBlock($buf,0,$buf.Length)
            $html=[string]::new($buf,0,$n)
            if ([int]$res.StatusCode -eq 200 -and $n -gt 0 -and $html -match '(?i)AstrBot') { $ready=$true; break }
          } finally { $reader.Dispose() }
        } finally { $res.Dispose() }
      } catch { }
    }
    Start-Sleep -Milliseconds 350
  }
  if ($ready) {
    $script:backendReady=$true
    Note 'I_BACKEND_READY' '本机 6185 返回 AstrBot 后台页面。未验证账号或消息回复。'
    Publish-RunningState $Child
    return
  } elseif ($Child.HasExited) {
    if($Child.ExitCode -eq 41){$script:result=41;Fail 'E_LICENSE_REQUIRED' '引擎授权失败，退出码 41。'}
    Fail 'E_BACKEND_EARLY_EXIT' '后台未就绪时进程已退出，没有宣称启动成功。'
  } elseif (-not $Child.HasExited) {
    Note 'W_BACKEND_WAIT' '后台尚未确认就绪；进程仍在运行。保留窗口，检查 AstrBot 输出，不会重复启动。'
  }
}
try {
  # Directory creation and switching are fail-closed, including spaces, parentheses and Chinese.
  Note 'I_RELEASE' ('机器人部署 '+$script:release+' PowerShell '+$PSVersionTable.PSVersion.Major+'.'+$PSVersionTable.PSVersion.Minor+' OS '+[Environment]::OSVersion.Platform+' x64 '+[Environment]::Is64BitOperatingSystem)
  [IO.Directory]::CreateDirectory($script:dataDir) | Out-Null
  Push-Location -LiteralPath $script:dataDir -ErrorAction Stop
  $locationPushed=$true
  if ([IO.Path]::GetFullPath((Get-Location).ProviderPath) -ne [IO.Path]::GetFullPath($script:dataDir)) { Fail 'E_CWD' '切换到数据目录失败，停止。' }
  Note 'I_CWD_OK' '已核对当前工作目录是本软件 astrbot-data。'
  $sha = [Security.Cryptography.SHA256]::Create()
  try {$id=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($script:dataDir.ToLowerInvariant()))).Replace('-','')}finally{$sha.Dispose()}
  $mutexName='BotPilotAstrBot_'+$id
  if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { $mutexName='Local\'+$mutexName }
  $mutex=New-Object Threading.Mutex($false,$mutexName)
  try { $owned=$mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned=$true;Note 'W_LOCK_RECOVER' '上次后台已异常退出，已接管旧锁。' }
  if (-not $owned) { Fail 'E_DUPLICATE' '相同数据目录已有任务，请回到原窗口。' }
  else {
    $exe=Resolve-Cli
    if (-not $exe) { $script:result=3;Fail 'E_CLI_MISSING' '未找到已有 AstrBot CLI。请先核验安装状态；当前没有执行任何下载或启动。' }
    Note 'I_CLI_OK' '已定位本机 AstrBot CLI（绝对路径）。'
    if (Port-Open 6185) {
      Fail 'E_PORT_BUSY' '6185 已被占用，未运行版本检查或修改任何配置。请回原软件窗口，或正常关闭旧后台再启动。'
    }
    foreach($old in @($script:runningState,$script:controlRequest,$script:openRequest)){if([IO.File]::Exists($old)){try{[IO.File]::Delete($old)}catch{}}}
    try{Backup-BPConfig $script:dataDir}catch{Fail 'E_OPT_BACKUP' '旧配置备份未完成，已停止。请检查目录权限和磁盘空间。'}
    Clear-BPReadableCredential $script:dataDir
    $bpPaths=Get-BPCredentialPaths $script:dataDir
    $pending=Read-BPProtected $bpPaths.pending
    $cfgNow=Join-Path $script:dataDir 'data/cmd_config.json'
    if(-not (Test-Path -LiteralPath $cfgNow -PathType Leaf)){
      $script:freshCredential=$pending
      if(-not $script:freshCredential){$script:freshCredential=@{username='astrbot';password=(New-BotPilotPassword)}}
      try{Set-BPCredential $script:dataDir $script:freshCredential.username $script:freshCredential.password -Pending}catch{Note 'W_PASSWORD_STORE' '本机凭据暂不能持久保存，仍继续初始化。'}
      Note 'I_PASSWORD_PREPARED' '本机随机强密码已安全准备，先于任何引擎版本检查。'
    }elseif($pending -and -not (Read-BPProtected $bpPaths.saved)){
      $script:freshCredential=$pending
      Note 'I_PASSWORD_RECOVER' '恢复本机上次尚未完成的凭据准备。'
    }

    if(-not (Confirm-CliVersion $exe)){$script:result=3;Fail 'E_CLI_UNUSABLE' '已有 CLI 不可用或版本错误，不能继续 init/run。请点击一键安装，准备独立运行目录。'}
    $script:python=Resolve-Python $exe
    if(-not $script:python){$script:result=3;Fail 'E_PYTHON_MATCH' '找不到当前引擎的匹配 Python；需要安装固定运行环境。'}
    if (Port-Open 6185) {
      Fail 'E_PORT_BUSY' '6185 已被占用；未修改引擎配置或启动第二个进程。请确认已有后台，或正常退出原窗口后再启动。'
    }
    Ensure-Initialized $exe
    $previousCandidate=Get-BPCredential $script:dataDir
    if($Mode -eq 'Reset'){Reset-BPPassword}
    if($Mode -eq 'SetCustom'){if(-not (Complete-BPCustomPassword)){Note 'W_CUSTOM_PASSWORD' '自定义未完成；可使用之前有效账密或在首页重试。';if(-not (Get-BPCredential $script:dataDir)){Clear-BPReadableCredential $script:dataDir}}}
    if($Mode -ne 'Initialize' -and (Get-BPApprovedNapCat $script:base)){
      $qr=Run-BPHelper 'set_dashboard_password.py' 'prepare-qq' '' 35000
      if($qr.code -eq 0){Note 'I_QQ_CONFIG' '已核对本机 OneBot 平台配置（不在运行时写配置）。'}
      else{Note 'W_QQ_CONFIG' 'OneBot 平台预配未完成；后台继续启动；扫码需等待 6199。'}
    }

    if ($Mode -eq 'Initialize') { $script:result=0;Note 'I_INITIALIZED' '初始化检查完成。' }
    else {
      if (Port-Open 6185) { Fail 'E_PORT_BUSY' '启动前 6185 被其他服务占用，已停止。' }
      if($script:python){$distResult=Run-BPHelper 'set_dashboard_password.py' 'prepare-dist' '' 60000;$script:distReady=($distResult.code -eq 0);if($script:distReady){Note 'I_LOGIN_BRIDGE_READY' '已准备本实例专用的本地后台页面。'}else{Note 'W_LOGIN_BRIDGE' ('本机后台页面准备未通过（'+$distResult.code+'），将显示密码兜底。')}}else{Note 'W_LOGIN_BRIDGE' '找不到匹配 Python，自动登录将显示密码兜底。'}
      $launchAction=if($Mode -eq 'SetCustom'){'custom'}elseif($Mode -eq 'Reset'){'reset'}else{'start'}
      $continue=$true;$autoRestarts=0
      while($continue){
       $candidate=Get-BPCredential $script:dataDir
       $retry=0;$repaired=$false;$engine=$null
       # For each explicit action, at most one repair attempt, and at most one rollback of a known prior custom credential.
       while($true){
        if(Test-Path -LiteralPath (Join-Path $script:base 'qq-reply-enable.request') -PathType Leaf){
          if(Port-Open 6200){Note 'E_QQ_PORT' '内部回复端口 6200 已占用；不改未知程序。'}
          else{
            $qr=Run-BPHelper 'set_dashboard_password.py' 'prepare-qq-personal' '' 35000
            if($qr.code -eq 0){Note 'I_QQ_CONFIG' '本人回复联调平台已配置（本机隔离鉴权）。'}
            else{Note 'E_QQ_CONFIG' '本人回复平台无法预配；原配置保留，检查已有 QQ 平台。'}
          }
        }
        Note 'I_RUN_BEGIN' '启动与账密校验相同的 Python 原生引擎，仅监听 127.0.0.1。'
        $script:ownerStatus='pending';$engine=Start-VerifiedEngine;$script:activeEngine=$engine;$script:backendReady=$false
        Open-WhenReady $engine
        $script:liveAuth=if($script:backendReady){Test-BPLivePassword $engine $candidate}else{'auth_unconfirmed'}
        $ok=$false
        if($script:liveAuth -in @('authenticated','totp_required','setup_required')){
          $ok=Commit-BPLiveCredential $engine $candidate $script:liveAuth
        }
        if($ok){
          if($repaired){Note 'I_LIVE_REPAIRED' '后台密码已自动修复，三处仅显示实际验证过的账密。'}
          if($launchAction -eq 'custom'){Note 'I_CUSTOM_PASSWORD' '自定义账密已经运行中后台验证通过。'}
          break
        }
        Publish-RunningState $engine $script:liveAuth ''
        Clear-BPReadableCredential $script:dataDir
        Note 'W_LIVE_AUTH' '运行中登录尚未核验；磁盘已核验的账密仍显示。'
        # Only a locally saved, disk-verified candidate is eligible for automatic reset; unknown/manual old password not overwritten.
        if($script:liveAuth -eq 'auth_rejected' -and $candidate -and $retry -lt 1){
          if(-not (Stop-BPEngine $engine)){break}
          $engine.Dispose();$engine=$null;$retry++
          Note 'W_LIVE_REPAIR' '已正常停止本次引擎，尝试原生重设本机软件已确认的强密码。'
          if(-not (Set-NativePassword $candidate)){
            if($launchAction -eq 'custom' -and $previousCandidate){$candidate=$previousCandidate;$launchAction='rollback';if(-not (Set-NativePassword $candidate)){$candidate=$null}}
            else{$candidate=Get-BPCredential $script:dataDir}
          }
          if($candidate){[void](Save-VerifiedPassword $candidate);$repaired=$true}
          continue
        }
        # Roll back to last known account after failed custom change; no guessing an unknown old password.
        if($launchAction -eq 'custom' -and $previousCandidate -and $retry -lt 2 -and $script:liveAuth -eq 'auth_rejected'){
          if(-not (Stop-BPEngine $engine)){break}
          $engine.Dispose();$engine=$null;$retry=2
          $candidate=$previousCandidate
          if(Set-NativePassword $candidate){[void](Save-VerifiedPassword $candidate);Note 'W_CUSTOM_ROLLBACK' '自定义实际登录未通过，已恢复原账密，重新启动核验。';$launchAction='rollback'}else{$candidate=$null}
          continue
        }
        switch($script:liveAuth){
          'owner_foreign' {Note 'W_OWNER_FOREIGN' '端口属于其他进程，正常关闭旧版或停止未知服务后点①；不需要重置密码。'}
          'owner_dead' {Note 'W_OWNER_DEAD' '原引擎已退出，请点①重启；不需要重置密码。'}
          'owner_time' {Note 'W_OWNER_TIME' '启动时间记录不符，请安全关闭旧后台再点①。'}
          'owner_unknown' {Note 'W_OWNER_TABLE' '暂不能证实监听归属；请正常关闭后台后点①，或导出脱敏诊断；不要重置密码。'}
          'credential_missing' {Note 'W_LIVE_MANUAL_RESET' '未找到与本机磁盘配置一致的凭据；原 Windows 用户可确认重置。'}
          'auth_rate_limited' {Note 'W_LIVE_RETRY' '原生登录限流，请稍等后手动登录；不需要重置。'}
          'auth_rejected' {Note 'W_LIVE_MANUAL_RESET' '后台明确拒绝当前账密；先用显示密码手动登录，确实错误时确认重置。'}
          default {Note 'W_LIVE_RETRY' '运行核验未完成；磁盘已保存密码仍显示，可先重启后台或手动登录，不要重复重置。'}
        }
        break
       }
       try{
        # Only verified credential can open the browser bridge and display.
        Open-BPBrowser;Show-BPConsoleCredential
        $action=Wait-BPEngine $engine
        if($engine.HasExited -and $engine.ExitCode -ne 0){Note 'W_RUN_EXIT' '引擎已结束；可在首页点启动重试。'}
       }finally{
        if([IO.File]::Exists($script:runningState)){try{[IO.File]::Delete($script:runningState)}catch{}}
        if($engine){if($engine.HasExited){try{[IO.File]::Delete((Join-Path $script:dataDir '.botpilot-owner-proof'))}catch{}};$engine.Dispose()}
        $script:activeEngine=$null
       }
       if($action -in @('custom','restart') -and -not (Port-Open 6185) -and (Test-BPAppEntitlement)){
        $previousCandidate=Get-BPCredential $script:dataDir
        Clear-BPReadableCredential $script:dataDir
        $launchAction=$action
        if($action -eq 'custom'){$Mode='SetCustom';$ConfirmedReset=$true;[void](Complete-BPCustomPassword)}
        continue
       }
       if($action -eq 'exit' -and $autoRestarts -lt 2 -and (Test-Path -LiteralPath (Join-Path $script:base 'qq-reply-enable.request') -PathType Leaf) -and -not (Port-Open 6185) -and (Test-BPAppEntitlement)){
        $autoRestarts++;Note 'W_QQ_RESTART' ('引擎异常退出，自动恢复 '+$autoRestarts+'/2。')
        Start-Sleep -Seconds (4*$autoRestarts)
        continue
       }
       if($action -eq 'license-stop'){$script:result=41;Fail 'E_LICENSE_REQUIRED' '授权复核未通过，退出码 41。'}
       if($action -eq 'exit'){Fail 'E_ENGINE_EXIT' '引擎意外退出，请点①重启，重复出现请导出诊断。'}
       $continue=$false
      }
      $script:result=0

    }
  }
} catch {
  if ($_.Exception.Message -notmatch '^E_[A-Z_]+$') {
    Note 'E_START' ('启动流程失败（'+$_.Exception.GetType().Name+'），已停止。请查看日志或导出诊断。')
  }
} finally {
  if ($owned -and $mutex) { try { $mutex.ReleaseMutex() } catch {} }
  if ($mutex) {$mutex.Dispose()}
  if ($locationPushed) { Pop-Location }
}
if (-not $NoPause) { try { Read-Host '按回车关闭窗口' | Out-Null } catch {} }
exit $script:result
