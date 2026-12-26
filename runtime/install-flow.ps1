# Shared by the desktop and process-level regression harness.
function Write-BPEvent($dir,$code,$message){
 try{
  $file=Join-Path $dir 'install.log'
  if([IO.File]::Exists($file) -and ((Get-Item -LiteralPath $file -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){return $false}
  Add-Content -LiteralPath $file -Encoding UTF8 -Value ('[{0}] {1} {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$code,$message) -ErrorAction Stop
  return $true
 }catch{return $false}
}
# Windows Job Object is the kernel-proven parent/child membership boundary; no name-based kills.
function Initialize-BPJobType {
 if('BPTaskJob' -as [type]){return}
 Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class BPTaskJob {
 [DllImport("kernel32.dll", SetLastError=true)] public static extern IntPtr CreateJobObject(IntPtr attrs, string name);
 [DllImport("kernel32.dll", SetLastError=true)] public static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
 [DllImport("kernel32.dll", SetLastError=true)] public static extern bool TerminateJobObject(IntPtr job, uint code);
 [DllImport("kernel32.dll", SetLastError=true)] public static extern bool IsProcessInJob(IntPtr process, IntPtr job, out bool result);
 [DllImport("kernel32.dll", SetLastError=true)] public static extern bool CloseHandle(IntPtr handle);
}
'@
}
function Read-BPWatchPolicy($dir){
 $default=@{idle=10;total=90;activeGrace=2}
 try{
  $file=Join-Path $dir 'watchdog-policy.json'
  if(-not (Test-Path -LiteralPath $file -PathType Leaf)){return $default}
  $d=Get-Content -LiteralPath $file -Raw -Encoding UTF8|ConvertFrom-Json
  if($d.idle_minutes -ge 3 -and $d.idle_minutes -le 30 -and $d.total_minutes -ge 30 -and $d.total_minutes -le 240 -and $d.active_grace_minutes -ge 1 -and $d.active_grace_minutes -le 10){
   return @{idle=[int]$d.idle_minutes;total=[int]$d.total_minutes;activeGrace=[int]$d.active_grace_minutes}
  }
 }catch{}
 return $default
}
function Start-BPTask($dir,$name,$mode){
 $win=[Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
 $exe=if($win){Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'}else{Join-Path $PSHOME 'pwsh'}
 if($win){. (Join-Path $dir 'task-arguments.ps1');[void](Get-BPTaskParameters $name $mode)}
 $si=New-Object Diagnostics.ProcessStartInfo
 $si.FileName=$exe;$si.WorkingDirectory=$dir
 $job=[IntPtr]::Zero;$gate=$null;$child=$null
 try{
  if($win){
   Initialize-BPJobType
   $job=[BPTaskJob]::CreateJobObject([IntPtr]::Zero,$null)
   if($job -eq [IntPtr]::Zero){throw 'E_TASK_JOB'}
   $gateName='Local\BPTask_'+[guid]::NewGuid().ToString('N')
   $gate=New-Object Threading.EventWaitHandle($false,[Threading.EventResetMode]::ManualReset,$gateName)
   $si.Arguments='-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Gate "{1}" -Task "{2}"' -f (Join-Path $dir 'task-owned.ps1'),$gateName,$name
   if($mode.Trim()){$si.Arguments+=' -Mode "'+$mode.Trim()+'"'}
  }else{$si.Arguments='-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" {1}' -f (Join-Path $dir $name),$mode}
  $si.UseShellExecute=$false;$si.CreateNoWindow=$true
  $si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
  $now=[datetime]::UtcNow
  $child=[Diagnostics.Process]::Start($si)
  $stamp=$child.StartTime.ToUniversalTime().Ticks
  $actualExe=if($win){$child.MainModule.FileName}else{$exe}
  if($win){
   if(-not [BPTaskJob]::AssignProcessToJobObject($job,$child.Handle)){throw 'E_TASK_JOB'}
   $inJob=$false
   if(-not [BPTaskJob]::IsProcessInJob($child.Handle,$job,[ref]$inJob) -or -not $inJob){throw 'E_TASK_JOB'}
   [void]$gate.Set()
  }
  $keepGate=$gate;$gate=$null
  return @{process=$child;gate=$keepGate;job=$job;rootTicks=$stamp;rootExe=$actualExe;out=$child.StandardOutput.ReadToEndAsync();err=$child.StandardError.ReadToEndAsync();dir=$dir;name=$name;begin=$now;last=$now;ready=$false;warned=$false;done=$false;stage='启动脚本';stopAt=$null;stopReason='';progressBytes=@{};eventCodes=@{};lastTransfer=$null;totalWarned=$false;policy=(Read-BPWatchPolicy $dir)}
 }catch{
  if($child -and -not $child.HasExited){try{$child.Kill()}catch{}}
  if($job -ne [IntPtr]::Zero){[void][BPTaskJob]::CloseHandle($job)}
  throw
 }finally{if($gate){$gate.Dispose()}}
}
function Request-BPTaskStop($task,[string]$reason){
 if(-not $task -or $task.done -or $task.ready -or $task.stopAt){return $false}
 if($task.job -eq [IntPtr]::Zero){return $false}
 try{
  $p=$task.process
  if(-not $p.HasExited){
   if($p.StartTime.ToUniversalTime().Ticks -ne $task.rootTicks -or [IO.Path]::GetFullPath($p.MainModule.FileName) -ine [IO.Path]::GetFullPath($task.rootExe)){return $false}
   $inside=$false;if(-not [BPTaskJob]::IsProcessInJob($p.Handle,$task.job,[ref]$inside) -or -not $inside){return $false}
   [void]$p.CloseMainWindow()
   try{
    $state=Get-Content -LiteralPath (Join-Path $task.dir 'botpilot-running.json') -Raw -Encoding UTF8|ConvertFrom-Json
    $engine=Get-Process -Id ([int]$state.child) -ErrorAction Stop
    $ownedEngine=$false
    if($engine.StartTime.ToUniversalTime().Ticks.ToString() -eq [string]$state.childTicks -and [BPTaskJob]::IsProcessInJob($engine.Handle,$task.job,[ref]$ownedEngine) -and $ownedEngine){
     [IO.File]::WriteAllText((Join-Path $task.dir 'botpilot-control.request'),'stop')
    }
   }catch{}
  }
  $task.stopAt=[datetime]::UtcNow.AddSeconds(10);$task.stopReason=$reason
  [void](Write-BPEvent $task.dir I_TASK_STOP_REQUEST ('请求安全停止自有任务 PID '+$p.Id))
  return $true
 }catch{return $false}
}
function Stop-BPJobIfDue($task){
 if(-not $task.stopAt -or [datetime]::UtcNow -lt $task.stopAt){return}
 if($task.job -eq [IntPtr]::Zero){return}
 # The private handle refers to exactly this job object, never a reused PID.
 if([BPTaskJob]::TerminateJobObject($task.job,124)){
  $task.warned=$true;$task.stopAt=$null
  [void](Write-BPEvent $task.dir I_TASK_TERMINATED ('已终止自有任务树 PID '+$task.process.Id))
 }else{
  $task.stopAt=$null;$task.warned=$true
  [void](Write-BPEvent $task.dir E_TASK_STOP_FAILED '终止失败；未按名称杀进程。')
 }
}
function Get-BPFeedback($task,[bool]$ready){
 if(-not $task -or $task.done){return}
 $proc=$task.process
 if($ready -and -not $task.stopAt){
  if($task.job -eq [IntPtr]::Zero){$task.ready=$true}
  else{
   try{
    $owner=Get-Content -LiteralPath (Join-Path $task.dir 'botpilot-running.json') -Raw -Encoding UTF8|ConvertFrom-Json
    $child=Get-Process -Id ([int]$owner.child) -ErrorAction Stop
    $inside=$false
    if([BPTaskJob]::IsProcessInJob($child.Handle,$task.job,[ref]$inside) -and $inside){$task.ready=$true}
   }catch{}
  }
 }
 Stop-BPJobIfDue $task
 # New bytes or a genuinely new stage count as activity; a log timestamp or
 # an unchanged repeated download progress does not reset the idle watchdog.
 foreach($n in @('install.log','startup.log','components/component-progress.json')){
  $path=Join-Path $task.dir $n
  if(-not [IO.File]::Exists($path)){continue}
  $date=[IO.File]::GetLastWriteTimeUtc($path)
  if($date -lt $task.begin){continue}
  try{
   if($n -like 'components*'){
    $q=Get-Content -LiteralPath $path -Raw -Encoding UTF8|ConvertFrom-Json
    if([string]$q.component -match '^[A-Za-z0-9_.-]{1,104}$' -and [long]$q.bytes -ge 0 -and [long]$q.bytes -le [long]$q.size){
     $key=[string]$q.component;$prev=$task.progressBytes[$key]
     if($null -eq $prev -or [long]$q.bytes -gt [long]$prev){$task.progressBytes[$key]=[long]$q.bytes;if($date -gt $task.last){$task.last=$date};if([long]$q.bytes -gt 0){$task.lastTransfer=$date};$task.stage='下载与校验'}
    }
   }else{
    $line=Get-Content -LiteralPath $path -Encoding UTF8 -Tail 1 -ErrorAction SilentlyContinue
    if($line -match '\] ([IEW]_[A-Z0-9_]{2,40}) '){
     $code=$Matches[1]
     if($code -ne $task.eventCodes[$n] -and $code -notin @('E_WAIT_TIMEOUT','I_TASK_TOTAL_ACTIVE','I_TASK_STOP_REQUEST','I_TASK_TERMINATED','E_TASK_STOP_FAILED')){
      $task.eventCodes[$n]=$code;if($date -gt $task.last){$task.last=$date};$task.stage=$code
     }
    }
   }
  }catch{}
 }
 $now=[datetime]::UtcNow
 if(-not $proc.HasExited){
  $policy=$task.policy
  if(-not $policy){$policy=@{idle=10;total=90;activeGrace=2}}
  $idle=($now-$task.last).TotalMinutes
  $total=($now-$task.begin).TotalMinutes
  $activeTransfer=($task.lastTransfer -and ($now-$task.lastTransfer).TotalMinutes -lt $policy.activeGrace)
  if(-not $task.ready -and -not $task.totalWarned -and $total -ge $policy.total -and $activeTransfer){
   $task.totalWarned=$true
   [void](Write-BPEvent $task.dir I_TASK_TOTAL_ACTIVE '总时长较长但仍有实际进展；不会中断，继续等待。')
  }
  if(-not $task.ready -and -not $task.warned -and ($idle -ge $policy.idle -or ($total -ge $policy.total -and -not $activeTransfer))){
   $task.warned=$true
   $requested=Request-BPTaskStop $task 'timeout'
   $msg=if($requested){'等待超时，正在安全停止自有任务；10 秒宽限后可重试。'}else{'等待超时，无法证明进程归属，未停止任何进程。请导出诊断。'}
   [void](Write-BPEvent $task.dir E_WAIT_TIMEOUT $msg)
   return @{code=124;message=$msg}
  }
  return
 }
 if($task.stopAt){return}
 $task.done=$true
 if($task.gate){$task.gate.Dispose();$task.gate=$null}
 $code=$proc.ExitCode
 if($task.job -ne [IntPtr]::Zero){[void][BPTaskJob]::CloseHandle($task.job);$task.job=[IntPtr]::Zero}
 if($task.stopReason){return @{code=124;message='自有任务已停止或退出。已校验缓存保留，可点①重试。'}}
 $captured=''
 foreach($key in 'out','err'){
  $stream=$task[$key]
  if($stream.Wait(300)){ $captured+="`n"+$stream.Result }
  $task[$key]=$null
 }
 # Only fixed codes survive redirection. Never persist raw keys, account data or tracebacks.
 $events=@([regex]::Matches($captured,'\b[IEW]_[A-Z0-9_]{2,40}\b')|ForEach-Object {$_.Value}|Select-Object -Last 40)
 $captured=$null
 if($code -eq 0){return}
 $reason=switch -Regex ($events -join ' '){
  'E_LICENSE_REQUIRED' {'授权复核失败，请重新激活。';break}
  'E_PORT_BUSY|E_QQ_PORT' {'端口被占用，请正常关闭旧后台后重试。';break}
  'E_INSTALL_BUSY|E_DUPLICATE' {'同目录已有任务，请回原窗口。';break}
  'E_ENGINE_EXIT|E_BACKEND_EARLY_EXIT' {'引擎意外退出，请检查安全软件记录，再点①启动。';break}
  'E_TEMP|E_CWD' {'请完整解压到可写的普通目录。';break}
  'E_CONFIG|E_MARKER|E_OPT_BACKUP|E_.*PARTIAL|E_.*CONFLICT' {'旧配置或组件冲突，请备份原目录并联系售后。';break}
  'E_.*HASH|E_.*ARCHIVE' {'文件校验失败，请重新取得完整安装包。';break}
  'E_DOWNLOAD|E_DEPS' {'下载或依赖安装失败，请检查网络与缓存。';break}
  default {'请检查解压路径、写权限和安全软件记录，保持防护开启。'}
 }
 if($code -eq 41){$reason='未激活或授权校验失败，请输入邀请码，已激活可重试同步。'}
 $msg='步骤 '+$task.stage+'，退出码 '+$code+'。'+$reason+' 可点①重试或一键诊断。'
 [void](Write-BPEvent $task.dir E_CHILD_EXIT ($msg+' '+($events -join ' ')))
 return @{code=$code;message=$msg}
}
function Test-BPAI($r){
 return ($r.ok -is [bool] -and $r.ok -and $r.ai_support -is [bool] -and $r.ai_support)
}
function Protect-BPQuestion([string]$text){
 return ($text -replace '(?i)(?:sk-[a-z0-9_-]{6,}|Bearer\s+\S+|(?:api.?key|password|token|authorization|密码|验证码|手机号|付款码|邀请码)\s*[:=：]?\s*[^\s,，;；]+|[0-9]{5,}|[a-z0-9_./+=-]{24,})','[已隐藏]')
}

function Get-BPAIFlag {
 try{
  $response=Invoke-WebRequest -Uri 'https://example.com/your-server/api/v1/public/config' -Method Get -UseBasicParsing -MaximumRedirection 0 -TimeoutSec 6 -ErrorAction Stop
  if($response.StatusCode -ne 200 -or $response.RawContentLength -gt 262144){return $false}
  return (Test-BPAI ($response.Content|ConvertFrom-Json -ErrorAction Stop))
 }catch{return $false}
}
function Get-BPKeyLabel($value,$providers){
 if($value -match '^\s*([^:：=]+)\s*[:：=]\s*([!-~]{12,2048})\s*$'){
  $label=$Matches[1].Trim();$key=$Matches[2]
  foreach($name in $providers.Keys){
   if($label -eq $name -or $label -eq $providers[$name]){return @{name=$name;key=$key}}
  }
 }
}

# Pure local recognition. Never opens a URL, never logs or returns a secret outside the GUI.
function Get-BPKeyGuess([string]$Value,$Rules){
 $v=$Value.Trim().Trim([char]34,[char]39).Trim()
 $label=$null;$extracted=$false
 if($v -match '^\s*([^:：=]+)\s*[:：=]\s*["'']?([A-Za-z0-9_.-]{12,512})["'']?\s*$'){
  $candidateLabel=$Matches[1].Trim();$candidateKey=$Matches[2]
  foreach($rule in $Rules.rules){if($candidateLabel -eq $rule.name -or $candidateLabel -eq $rule.id){$label=$rule.id;$v=$candidateKey;$extracted=$true;break}}
 }
 if(-not $label -and $v -match '(?i)(?:api[_ -]?key|authorization)\s*["'']?\s*[:=]\s*["'']?(?:Bearer\s+)?([A-Za-z0-9_.-]{12,512})'){
  $matchesAll=[regex]::Matches($v,'(?i)(?:api[_ -]?key|authorization)\s*["'']?\s*[:=]\s*["'']?(?:Bearer\s+)?([A-Za-z0-9_.-]{12,512})')
  if($matchesAll.Count -eq 1){$v=$matchesAll[0].Groups[1].Value;$extracted=$true}
 }
 if($v -notmatch '^[A-Za-z0-9_.-]{12,512}$' -or $v -match '^https?[.]'){return @{status='invalid';ids=@();extracted=$false}}
 if($label){return @{status='label';ids=@($label);key=$v;extracted=$extracted}}
 $ids=@($Rules.rules|Where-Object {$v -cmatch $_.pattern}|ForEach-Object {$_.id})
 $status=if($ids.Count -eq 1){'distinct'}elseif($ids.Count -gt 1){'ambiguous'}else{'unknown'}
 return @{status=$status;ids=$ids;key=$v;extracted=$extracted}
}
