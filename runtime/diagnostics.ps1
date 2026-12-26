# Export only fixed event identifiers. Never copy arbitrary CLI text, paths, URLs, keys, config or login data.
param([switch]$NoOpen)
$ErrorActionPreference='Stop'
$base=[IO.Path]::GetFullPath($PSScriptRoot)
if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){
 $tr=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
 if(($base+'\').StartsWith($tr,[StringComparison]::OrdinalIgnoreCase)){Write-Host '请先完整解压软件到普通文件夹，再双击运行。' -ForegroundColor Yellow;try{Read-Host '按回车关闭'|Out-Null}catch{};exit 2}
}
$version='20261226-R7'
$ed='unknown'
try{$v=(Get-Content -LiteralPath (Join-Path $base 'edition.txt') -Raw).Trim();if($v -in @('basic','pro')){$ed=$v}}catch{}
$records=New-Object 'System.Collections.Generic.List[string]'
. (Join-Path $base 'license-guard.ps1')
$records.Add("机器人部署 20261226-App2-Opt7 / engine=$version edition=$ed")
$records.Add('license_active='+[string](Test-BPAppEntitlement))
$records.Add('targets=uv 0.13.17 / Python 3.12.16 / AstrBot 4.30.3')
foreach($port in @(6185,6199,6200)){
 $client=New-Object Net.Sockets.TcpClient
 try{$connection=$client.ConnectAsync('127.0.0.1',$port);$open=($connection.Wait(300) -and $client.Connected)}catch{$open=$false}finally{$client.Dispose()}
 $records.Add(('loopback_{0}={1}' -f $port,$open))
}
$records.Add('wx_guard_marker_present='+[string](Test-Path -LiteralPath (Join-Path $base 'wx-guard-ready.json') -PathType Leaf))
$records.Add(('PowerShell={0}.{1}; windows={2}; x64={3}' -f $PSVersionTable.PSVersion.Major,$PSVersionTable.PSVersion.Minor,([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT),[Environment]::Is64BitOperatingSystem))
foreach($name in @('startup.log','install.log','download.log','setup-status.log','wechat-preflight.log')){
  $records.Add('=== '+$name+' ===')
  $p=Join-Path $base $name
  if(-not (Test-Path -LiteralPath $p -PathType Leaf)){$records.Add('missing');continue}
  foreach($line in (Get-Content -LiteralPath $p -Encoding UTF8 -Tail 150)){
    if($line -match '^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}|\d{2}:\d{2}:\d{2})\]\s+([IEW]_[A-Z0-9_]{2,40})(?:\s|$)') {
      $records.Add(('{0} {1}' -f $Matches[1],$Matches[2]))
    }
  }
}
$records.Add('=== component-download ===')
$componentLog=Join-Path $base 'components/component-download.jsonl'
if(Test-Path -LiteralPath $componentLog -PathType Leaf){
 foreach($line in (Get-Content -LiteralPath $componentLog -Encoding UTF8 -Tail 100)){
  try{
   $x=$line|ConvertFrom-Json -ErrorAction Stop
   if(($x.component -in @('uv','python','astrbot') -or $x.component -match '^dep_[A-Za-z0-9_.-]{1,100}$') -and $x.source -in @('bundled','manual_cache','mirrors.ustc.edu.cn','mirrors.nju.edu.cn','registry.npmmirror.com','github.com','release-assets.githubusercontent.com','releases.astral.sh','files.pythonhosted.org','mirrors.aliyun.com','pypi.tuna.tsinghua.edu.cn','pypi.mirrors.ustc.edu.cn','mirrors.cloud.tencent.com') -and $x.result -match '^(verified|failed|network_error|timeout|unsafe_redirect|redirect_limit|http_error|http_[0-9]{3}|size_mismatch|hash_or_size_mismatch|invalid_range|probe_sample_received|probe_unavailable|slow_source)$'){
    $records.Add(('{0} {1} {2} attempt={3} bytes={4} ms={5}' -f $x.component,$x.source,$x.result,[int]$x.attempt,[long]$x.bytes,[long]$x.elapsed_ms))
   }
  }catch{}
 }
}else{$records.Add('missing')}
$data=Join-Path $base 'astrbot-data'
$records.Add(('marker={0}; config={1}' -f (Test-Path -LiteralPath (Join-Path $data '.astrbot') -PathType Leaf),(Test-Path -LiteralPath (Join-Path $data 'data/cmd_config.json') -PathType Leaf)))
$records.Add(('pathFeatures space={0}; parentheses={1}; nonAscii={2}' -f ($base -match ' '),($base -match '[()]'),($base -match '[^\x00-\x7F]')))
$records.Add('=== live-auth ===')
try{
 . (Join-Path $base 'credentials.ps1')
 $paths=Get-BPCredentialPaths $data
 $saved=Read-BPProtected $paths.saved
 $records.Add(('backend_password_saved={0}; disk_stamp_matches={1}' -f [bool]$saved,[bool](Test-BPCredentialMatch $data $saved)))
 $records.Add('credential_export=disabled')
 $statePath=Join-Path $base 'botpilot-running.json'
 if(Test-Path -LiteralPath $statePath -PathType Leaf){
  $state=Get-Content -LiteralPath $statePath -Raw -Encoding UTF8|ConvertFrom-Json
  if($state.release -eq $version){
   $parent=Get-Process -Id ([int]$state.pid) -ErrorAction Stop
   $child=Get-Process -Id ([int]$state.child) -ErrorAction Stop
   if((Test-BPProcessStamp $parent ([string]$state.started)) -and (Test-BPProcessStamp $child ([string]$state.childTicks))){
    if($state.auth -in @('pending','authenticated','totp_required','setup_required','auth_rejected','auth_rate_limited','auth_unconfirmed','credential_missing','owner_unverified','owner_foreign','owner_dead','owner_time','owner_unknown')){
     $records.Add('startup_live_auth='+$state.auth)
     if($state.owner -in @('owner_verified','owner_probable','owner_unknown','owner_foreign','owner_dead','owner_time','pending')){$records.Add('startup_owner='+$state.owner)}
    }
    function Invoke-BPDiagHelper([string]$Name,[string]$Arguments,[string]$Json){
     $p=$null;$bytes=$null
     try{
      if(-not [IO.Path]::IsPathRooted([string]$state.python) -or -not (Test-Path -LiteralPath $state.python -PathType Leaf)){return @{code=91;value='unavailable'}}
      $si=New-Object Diagnostics.ProcessStartInfo;$si.FileName=$state.python;$si.Arguments=('"{0}" {1}' -f (Join-Path $base $Name),$Arguments);$si.WorkingDirectory=$data
      $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardInput=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
      $si.EnvironmentVariables['ASTRBOT_ROOT']=$data;$si.EnvironmentVariables['PYTHONIOENCODING']='utf-8'
      $si.EnvironmentVariables.Remove('ASTRBOT_RESET_DASHBOARD_PASSWORD');$si.EnvironmentVariables.Remove('ASTRBOT_DASHBOARD_INITIAL_PASSWORD')
      $p=[Diagnostics.Process]::Start($si);$o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
      if($Json){$bytes=[Text.Encoding]::UTF8.GetBytes($Json+"`n");$p.StandardInput.BaseStream.Write($bytes,0,$bytes.Length);$p.StandardInput.BaseStream.Flush()}
      $p.StandardInput.Close()
      if(-not $p.WaitForExit(35000)){try{$p.Kill()}catch{};return @{code=93;value='timeout'}}
      $v='unavailable';if($o.Wait(1000) -and $o.Result.Trim() -in @('authenticated','totp_required','setup_required','auth_rejected','auth_rate_limited','owner_unverified','owner_verified','owner_probable','owner_foreign','owner_dead','owner_time','owner_unknown','auth_unconfirmed','credential_missing')){$v=$o.Result.Trim()}
      return @{code=[int]$p.ExitCode;value=$v}
     }catch{return @{code=94;value='unavailable'}}finally{if($p){$p.Dispose()};if($bytes){[Array]::Clear($bytes,0,$bytes.Length)};$Json=$null}
    }
    $epoch=([DateTimeOffset]$child.StartTime).ToUnixTimeSeconds()
    $args0=('--pid {0} --started {1}' -f $child.Id,$epoch)
    $o0=Invoke-BPDiagHelper 'live_auth.py' ('owner '+$args0) ''
    $records.Add('owned_loopback_listener='+$o0.value)
    if($saved){
     $j=@{username=$saved.username;password=$saved.password}|ConvertTo-Json -Compress
     $disk=Invoke-BPDiagHelper 'set_dashboard_password.py' 'verify-custom' $j
     $records.Add('native_disk_code='+[int]$disk.code)
     if($o0.value -in @('owner_verified','owner_probable')){
      $live=Invoke-BPDiagHelper 'live_auth.py' ('login '+$args0) $j
      $records.Add('actual_live_auth='+$live.value)
     }
     $j=$null
    }
   }else{$records.Add('owned_loopback_listener=state_not_current')}
  }else{$records.Add('owned_loopback_listener=old_release')}
 }else{$records.Add('owned_loopback_listener=not_running')}
}catch{$records.Add('live_diag=unavailable')}
$saved=$null;$lines=$null
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$folder=if($NoOpen){$base}else{[Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory)}
$dest=Join-Path $folder ('机器人部署-诊断-'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'.zip')
$zip=[IO.Compression.ZipFile]::Open($dest,[IO.Compression.ZipArchiveMode]::Create)
try{
 $writer=[IO.StreamWriter]::new($zip.CreateEntry('diagnostics.txt').Open(),[Text.UTF8Encoding]::new($true))
 try{foreach($row in $records){$writer.WriteLine($row)}}finally{$writer.Dispose()}
}finally{$zip.Dispose()}
if(-not $NoOpen){Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $dest)}
