# Safe, fixed public artifact download/cache helper; does NOT execute packages.
param([Parameter(Mandatory=$true)][string]$ComponentsDir,[ValidateSet('uv','python','astrbot','all','deps')][string]$Component='all',[switch]$Confirmed,[switch]$UseMirrors,[switch]$OfflineOnly)
$ErrorActionPreference='Stop'
$catalog=@(
  @{id='uv';name='uv-x86_64-pc-windows-msvc.zip';size=16144625;sha='36f0b1614657755db8782842a627bc56f293a6275cfc5d14fa2d62b215646a55';official=@('https://releases.astral.sh/github/uv/releases/download/0.13.17/uv-x86_64-pc-windows-msvc.zip','https://github.com/astral-sh/uv/releases/download/0.13.17/uv-x86_64-pc-windows-msvc.zip');mirrors=@()},
  @{id='python';name='cpython-3.12.16+20261211-x86_64-pc-windows-msvc-install_only_stripped.tar.gz';size=22405108;sha='7e10570ab4d0c7b21560f86ddf8b2214f4192a9ec4428c57b8250adab68755cd';official=@('https://releases.astral.sh/github/python-build-standalone/releases/download/20261211/cpython-3.12.16%2B20261211-x86_64-pc-windows-msvc-install_only_stripped.tar.gz','https://github.com/astral-sh/python-build-standalone/releases/download/20261211/cpython-3.12.16%2B20261211-x86_64-pc-windows-msvc-install_only_stripped.tar.gz');mirrors=@('https://mirrors.ustc.edu.cn/github-release/astral-sh/python-build-standalone/20261211/cpython-3.12.16%2B20261211-x86_64-pc-windows-msvc-install_only_stripped.tar.gz','https://mirrors.nju.edu.cn/github-release/astral-sh/python-build-standalone/20261211/cpython-3.12.16%2B20261211-x86_64-pc-windows-msvc-install_only_stripped.tar.gz','https://registry.npmmirror.com/-/binary/python-build-standalone/20261211/cpython-3.12.16%2B20261211-x86_64-pc-windows-msvc-install_only_stripped.tar.gz')},
  @{id='astrbot';name='astrbot-4.30.3-py3-none-any.whl';size=9763826;sha='d0a5e7e9c6cc769e709f6977d5856e890b345b4ed5e0939a4b5f3f6b8c9844ac';official=@('https://files.pythonhosted.org/packages/92/34/4b7220f3e71cd1f7ef572724eff928b46eb053b272240d2afed1221503cf/astrbot-4.30.3-py3-none-any.whl');mirrors=@('https://mirrors.aliyun.com/pypi/packages/92/34/4b7220f3e71cd1f7ef572724eff928b46eb053b272240d2afed1221503cf/astrbot-4.30.3-py3-none-any.whl','https://pypi.tuna.tsinghua.edu.cn/packages/92/34/4b7220f3e71cd1f7ef572724eff928b46eb053b272240d2afed1221503cf/astrbot-4.30.3-py3-none-any.whl','https://pypi.mirrors.ustc.edu.cn/packages/92/34/4b7220f3e71cd1f7ef572724eff928b46eb053b272240d2afed1221503cf/astrbot-4.30.3-py3-none-any.whl','https://mirrors.cloud.tencent.com/pypi/packages/92/34/4b7220f3e71cd1f7ef572724eff928b46eb053b272240d2afed1221503cf/astrbot-4.30.3-py3-none-any.whl')}
)
$baseCache=[IO.Path]::GetFullPath($ComponentsDir)
$dir=$baseCache
[IO.Directory]::CreateDirectory($baseCache)|Out-Null
$log=Join-Path $baseCache 'component-download.jsonl'
$progressFile=Join-Path $baseCache 'component-progress.json'
function Publish-Progress($item,[int]$pct,[double]$speed,[int]$eta,[string]$status,[long]$received=0){
 try{$tmp=$progressFile+'.tmp';$j=@{component=[string]$item.id;source=$sourceHost;summary=$summary;percent=$pct;size=[long]$item.size;bytes=$(if($pct -eq 100){$item.size}else{$received});speed_kib=[Math]::Round($speed/1KB,1);eta_seconds=$eta;status=$status;index=$count;total=$catalog.Count}|ConvertTo-Json -Compress;[IO.File]::WriteAllText($tmp,$j,[Text.UTF8Encoding]::new($false));if([IO.File]::Exists($progressFile)){[IO.File]::Replace($tmp,$progressFile,[NullString]::Value)}else{[IO.File]::Move($tmp,$progressFile)}}catch{}
}
if($Component -eq 'deps'){
 $dir=Join-Path $baseCache 'wheelhouse';[IO.Directory]::CreateDirectory($dir)|Out-Null
 $seen=@{};$catalog=@()
 foreach($file in @('windows-artifact-catalog.json','build-tools-catalog.json')){
  $p=Join-Path $PSScriptRoot $file
  if(-not (Test-Path -LiteralPath $p -PathType Leaf)){Write-Host '缺少固定依赖制品清单，停止。';exit 3}
  foreach($x in (Get-Content -LiteralPath $p -Raw -Encoding UTF8|ConvertFrom-Json)){
   if($x.name -notmatch '^[a-zA-Z0-9_.-]{1,100}$' -or $x.filename -notmatch '^[A-Za-z0-9_.+-]{1,250}\.(whl|tar\.gz|zip)$' -or $x.sha256 -notmatch '^[a-f0-9]{64}$' -or [long]$x.size -le 0 -or [long]$x.size -gt 1GB -or $x.url -notmatch '^https://files\.pythonhosted\.org/packages/[a-zA-Z0-9/_.+%-]+$'){
    Write-Host '固定依赖制品清单有异常字段，停止。';exit 3
   }
   if([Uri]::UnescapeDataString(([Uri]$x.url).Segments[-1]) -ne $x.filename){Write-Host '固定依赖文件名不一致，停止。';exit 3}
   if($seen.ContainsKey($x.filename)){if($seen[$x.filename] -ne $x.sha256){Write-Host '固定依赖哈希冲突，停止。';exit 3};continue}
   $seen[$x.filename]=$x.sha256
   $urls=@(foreach($m in @('https://mirrors.aliyun.com/pypi/packages/','https://pypi.tuna.tsinghua.edu.cn/packages/','https://pypi.mirrors.ustc.edu.cn/packages/','https://mirrors.cloud.tencent.com/pypi/packages/')){$x.url.Replace('https://files.pythonhosted.org/packages/',$m)})
   $catalog+=@{id=('dep_'+$x.name);name=$x.filename;size=[long]$x.size;sha=$x.sha256;official=@($x.url);mirrors=$urls}
  }
 }
 if($catalog.Count -ne 156){Write-Host ('依赖数量异常：'+$catalog.Count+'，停止。');exit 3}
}

function Record([string]$id,[string]$source,[string]$outcome,[int]$attempt,[long]$bytes,[long]$ms) {
 try {
  if((Test-Path -LiteralPath $log -PathType Leaf) -and (Get-Item -LiteralPath $log).Length -gt 128KB){Remove-Item -LiteralPath $log -Force}
  @{component=$id;source=$source;result=$outcome;attempt=$attempt;bytes=$bytes;elapsed_ms=$ms}|ConvertTo-Json -Compress|Add-Content -LiteralPath $log -Encoding UTF8
 }catch{}
}
function Valid($item,[string]$path){
 if(-not (Test-Path -LiteralPath $path -PathType Leaf)){return $false}
 return ((Get-Item -LiteralPath $path).Length -eq $item.size -and (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -eq $item.sha)
}
function Fetch($item,[string]$url,[string]$tmp,[int]$attempt){
 $t=[Diagnostics.Stopwatch]::StartNew();[long]$n=0;$r=$null;$inputStream=$null;$output=$null;$result='failed'
 if(Test-Path -LiteralPath $tmp -PathType Leaf){$n=(Get-Item -LiteralPath $tmp).Length;if($n -ge $item.size){Remove-Item -LiteralPath $tmp -Force;$n=0}}
 [long]$offset=$n
 try {
  $uri=[Uri]$url
  $allow=@($uri.Host,'github.com','release-assets.githubusercontent.com','objects.githubusercontent.com','github-releases.githubusercontent.com','releases.astral.sh','files.pythonhosted.org')
  for($i=0;$i -lt 6;$i++){
   if($uri.Scheme -ne 'https' -or $uri.Port -ne 443 -or $uri.UserInfo -or $allow -notcontains $uri.Host){throw 'unsafe_redirect'}
   $request=[Net.HttpWebRequest]::Create($uri);$request.AllowAutoRedirect=$false;if(-not $viaProxy){$request.Proxy=$null};$request.Timeout=15000;$request.ReadWriteTimeout=15000;$request.UserAgent='BotPilot/1.0';if($offset -gt 0){$request.AddRange([long]$offset)}
   $r=$request.GetResponse()
   if([int]$r.StatusCode -in 301,302,303,307,308){
    $loc=$r.Headers['Location'];$r.Dispose();$r=$null
    if(-not $loc){throw 'unsafe_redirect'}
    $uri=[Uri]::new($uri,$loc);continue
   }
   if([int]$r.StatusCode -notin 200,206){throw 'http_error'}
   break
  }
  if($null -eq $r){throw 'redirect_limit'}
  if([int]$r.StatusCode -eq 206){
   if($offset -le 0 -or $r.Headers['Content-Range'] -notmatch '^bytes (\d+)-(\d+)/(\d+)$' -or [long]$Matches[1] -ne $offset -or [long]$Matches[2] -ne ($item.size-1) -or [long]$Matches[3] -ne $item.size){throw 'invalid_range'}
   if($r.ContentLength -ge 0 -and $r.ContentLength -ne ($item.size-$offset)){throw 'size_mismatch'}
   Write-Host ('断点续传：'+$offset+' bytes')
   $output=[IO.File]::Open($tmp,[IO.FileMode]::Append)
  } else {
   if($r.ContentLength -ge 0 -and $r.ContentLength -ne $item.size){throw 'size_mismatch'}
   $offset=0;$n=0
   $output=[IO.File]::Open($tmp,[IO.FileMode]::Create)
  }
  $inputStream=$r.GetResponseStream()
  $buff=New-Object byte[] 65536;$progressTick=-1000
  while(($b=$inputStream.Read($buff,0,$buff.Length)) -gt 0){
   $n+=$b
   if($n -gt $item.size){throw 'size_mismatch'}
   if($t.Elapsed.TotalSeconds -gt 300){throw 'timeout'}
   $output.Write($buff,0,$b)
   $speed=[Math]::Max(1,($n-$offset)/[Math]::Max(.1,$t.Elapsed.TotalSeconds))
   $eta=[Math]::Ceiling(($item.size-$n)/$speed)
   $pct=[int][Math]::Min(99,[Math]::Floor(100*$n/$item.size))
   if($t.ElapsedMilliseconds-$progressTick -ge 550){Publish-Progress $item $pct $speed $eta 'downloading' $n;$progressTick=$t.ElapsedMilliseconds}
   if($t.Elapsed.TotalSeconds -gt 20 -and ($item.size-$n) -gt 1MB -and $speed -lt 40KB){throw 'slow_source'}
   Write-Progress -Activity ('下载 '+$item.id) -Status ('{0} 第{1}/2次 {2} KiB/s ETA {3}秒（未校验）' -f ([Uri]$url).Host,$attempt,[Math]::Round($speed/1KB,1),$eta) -PercentComplete $pct
  }
  $output.Dispose();$output=$null
  if(-not (Valid $item $tmp)){throw 'hash_or_size_mismatch'}
  $result='verified';Publish-Progress $item 100 0 0 'verified'
 } catch {
  $cause=$_.Exception
  while($null -ne $cause.InnerException -and -not($cause -is [Net.WebException])){$cause=$cause.InnerException}
  if($cause -is [Net.WebException]){
   if($cause.Response -is [Net.HttpWebResponse]){$result='http_'+[int]$cause.Response.StatusCode;$cause.Response.Dispose()}
   elseif($cause.Status -eq [Net.WebExceptionStatus]::Timeout){$result='timeout'}else{$result='network_error'}
  } elseif($cause.Message -in 'timeout','unsafe_redirect','redirect_limit','http_error','size_mismatch','hash_or_size_mismatch','invalid_range','slow_source'){$result=$cause.Message}
 } finally {
  if($output){$output.Dispose()};if($inputStream){$inputStream.Dispose()};if($r){$r.Dispose()}
  Write-Progress -Activity ('下载 '+$item.id) -Completed
  Record $item.id (([Uri]$url).Host) $result $attempt $n $t.ElapsedMilliseconds
 }
 return $result
}
function Probe-Source($item,[string]$url){
 $r=$null;$stream=$null;$t=[Diagnostics.Stopwatch]::StartNew();$n=0;$result='unavailable';$rate=0
 try{
  $uri=[Uri]$url
  if($uri.Scheme -ne 'https' -or $uri.Port -ne 443 -or $uri.UserInfo){throw 'unsafe_redirect'}
  if($probeClock.ElapsedMilliseconds -ge 20000){throw "timeout"}
  $q=[Net.HttpWebRequest]::Create($uri);$q.AllowAutoRedirect=$false;$q.Proxy=$null;$q.Timeout=4000;$q.ReadWriteTimeout=2000;$q.UserAgent='BotPilot/1.0';$q.AddRange(0,65535)
  $r=$q.GetResponse()
  if([int]$r.StatusCode -notin 200,206){throw 'not_available'}
  $stream=$r.GetResponseStream();$buf=New-Object byte[] 65536
  while($n -lt $buf.Length){
   $got=$stream.Read($buf,$n,$buf.Length-$n)
   if($got -le 0){break}
   $n+=$got
   if($probeClock.ElapsedMilliseconds -gt 20000 -or $t.Elapsed.TotalSeconds -gt 6){throw 'timeout'}
  }
  if($item.id -eq 'python'){if($n -lt 2 -or $buf[0] -ne 31 -or $buf[1] -ne 139){throw 'not_gzip'}}
  elseif($n -lt 2 -or $buf[0] -ne 80 -or $buf[1] -ne 75){throw 'not_zip'}
  $result='sample_received';$rate=[double]$n/[Math]::Max(.001,$t.Elapsed.TotalSeconds)
 }catch{}finally{if($stream){$stream.Dispose()};if($r){$r.Dispose()}}
 Record $item.id (([Uri]$url).Host) ('probe_'+$result) 0 $n $t.ElapsedMilliseconds
 return @{url=$url;rate=$rate;result=$result}
}
function Retryable([string]$code){
 if($code -in 'network_error','timeout'){return $true}
 if($code -match '^http_(\d{3})$'){$s=[int]$Matches[1];return ($s -in 408,425,429 -or ($s -ge 500 -and $s -le 599))}
 return $false
}
$count=0
foreach($item in $catalog){
 if($Component -notin @('all','deps') -and $Component -ne $item.id){continue}
 $count++;if($Component -eq 'deps'){Write-Host ('依赖 '+$count+'/'+$catalog.Count+' '+$item.name)}
 try{
  $stage=if($item.id -eq 'uv'){'I_UV'}elseif($item.id -eq 'python'){'I_PYTHON'}elseif($item.id -eq 'astrbot'){'I_ASTRBOT'}else{'I_DEP'}
  if($baseCache -eq (Join-Path $PSScriptRoot 'components')){Add-Content -LiteralPath (Join-Path $PSScriptRoot 'install.log') -Encoding UTF8 -Value ('[{0}] {1} 检查组件 {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$stage,$item.id)}
 }catch{}
 $sourceHost='';$summary=''
 $target=Join-Path $dir $item.name
 $partial=$target+'.part'
 foreach($path in @($target,$partial)){
  if((Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){Write-Host '缓存链接异常，停止。';exit 3}
 }
 # Opt3: uv only. Keep the shared download path unchanged.
 if($item.id -eq 'uv'){
  if(Valid $item $target){
   $sourceHost='bundled';$summary='uv 使用包内离线文件，大小和 SHA256 已校验。'
   Publish-Progress $item 100 0 0 'verified'
   Write-Host $summary
   Record $item.id 'bundled' 'verified' 0 $item.size 0
   continue
  }
  if(Test-Path -LiteralPath $target){
   if(-not (Test-Path -LiteralPath $target -PathType Leaf)){Write-Host 'uv 文件位置被目录占用，已停止。';exit 3}
   $bad=$target+'.'+[DateTime]::UtcNow.ToString('yyyyMMddHHmmssfff')+'.'+[guid]::NewGuid().ToString('N')+'.invalid'
   try{[IO.File]::Move($target,$bad)}catch{Write-Host 'uv 校验失败，无法隔离。请检查权限后重试。';exit 3}
   $summary='uv 大小或 SHA256 不符，已隔离，未执行。'
   Record $item.id 'bundled' 'hash_or_size_mismatch' 0 0 0
  }else{$summary='未找到包内 uv 文件。'}
  if($OfflineOnly -or -not $Confirmed){
   $summary+='离线模式或未确认下载，已停止。请重新完整解压原包。'
   Publish-Progress $item 0 0 0 'failed'
   Write-Host $summary
   exit 3
  }
  Write-Host ($summary+'将优先恢复已校验的完整分片，否则从官方源下载。')
 }
 if(-not (Valid $item $target) -and (Valid $item $partial)){Move-Item -LiteralPath $partial -Destination $target -Force}
 if(Valid $item $target){Publish-Progress $item 100 0 0 'verified';Write-Host ('已验证缓存：'+$item.name);Record $item.id 'manual_cache' 'verified' 0 $item.size 0;continue}
 if($OfflineOnly -or -not $Confirmed){
  Write-Host ('缺少校验通过的固定文件：'+$item.name)
  Write-Host ('官方地址：'+$item.official[0])
  Write-Host '请将原文件放到 components，重新运行安装；未执行任何程序。'
  exit 3
 }
 $sourceHost="";$summary="";$reasons=@{};Publish-Progress $item 0 0 0 testing
 $urls=@()
 $probeClock=[Diagnostics.Stopwatch]::StartNew()
 if($UseMirrors -and @($item.mirrors).Count -gt 0){
  if($Component -eq 'deps'){
   if(-not $mirrorOrder){
    $sample=$catalog|Where-Object {$_.name -like '*.whl' -and $_.size -gt 65536}|Select-Object -First 1
    if($sample){
     $scores=foreach($url in $sample.mirrors){Probe-Source $sample $url}
     $mirrorOrder=@($scores|Sort-Object rate -Descending|ForEach-Object {([uri]$_.url).Host})
    }
   }
   $urls+=@($item.mirrors|Sort-Object {[array]::IndexOf($mirrorOrder,([uri]$_).Host)})
  }else{
   Write-Host '正在测试已明确授权的固定镜像（每个最多 64KiB，短样本不代表校验通过）'
   $rank=@(foreach($candidate in $item.mirrors){Probe-Source $item $candidate})
   $urls+=@($rank|Sort-Object rate -Descending|ForEach-Object {$_.url})
  }
 }
 $urls+=@($item.official)
 $ok=$false
 foreach($viaProxy in @($false,$true)){
 foreach($url in $urls){
  if($viaProxy){
   try{if(-not [Net.WebRequest]::DefaultWebProxy -or [Net.WebRequest]::DefaultWebProxy.IsBypassed([uri]$url)){continue}}catch{continue}
  }
  for($attempt=1;$attempt -le 2;$attempt++){
   $sourceHost=([uri]$url).Host
   Publish-Progress $item 0 0 0 connecting
   $tmp=$target+'.part'
   try {
    Write-Host ('尝试 '+$item.id+' 来源 '+([Uri]$url).Host+" 第 $attempt/2 次")
    $result=Fetch $item $url $tmp $attempt
    if($result -eq 'verified'){Move-Item -LiteralPath $tmp -Destination $target -Force;$ok=$true;break}
    Publish-Progress $item 0 0 0 'switching'
    $reasons[$sourceHost]=switch -Regex ($result){
      '^http_(\d+)$' {'HTTP '+$Matches[1]}
      'timeout' {'超时'}
      'slow_source' {'速度过低'}
      'size|hash' {'大小或哈希不符'}
      'range' {'续传响应异常'}
      'redirect' {'重定向异常'}
      default {'网络或文件读写失败'}
    }
    Write-Host ('下载或校验失败：'+$reasons[$sourceHost])
    if(-not(Retryable $result) -or $attempt -eq 2){break}
    Start-Sleep -Seconds $attempt
   } finally {if((Test-Path -LiteralPath $tmp) -and $result -in @('hash_or_size_mismatch','size_mismatch','invalid_range','unsafe_redirect')){Remove-Item -LiteralPath $tmp -Force}}
  }
  if($ok){break}
 }
 if($ok){break}
 }
 if(-not $ok -or -not(Valid $item $target)){
  $detail=@(foreach($domain in $reasons.Keys){$domain+' '+$reasons[$domain]})
  $summary=('组件 '+$item.id+' 下载失败，已尝试 '+$reasons.Count+' 个来源。'+[Environment]::NewLine+($detail -join [Environment]::NewLine)+[Environment]::NewLine+'请换网络后点①重试，或联系售后获取校验一致的离线文件。')
  Publish-Progress $item 0 0 0 failed
  Write-Host $summary
  Write-Host ('组件 '+$item.id+' 全部已确认来源失败；请手动放置 '+$item.name+' 后重试。未执行任何程序。')
  Write-Host ('官方地址：'+$item.official[0]);exit 3
 }
}
Write-Host '选定组件文件通过固定 SHA-256；仅缓存文件，尚未安装 CLI 或依赖，不表示机器人可用。'
exit 0
