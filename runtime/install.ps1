# BotPilot 20261226-R7; no admin/global PATH changes; does not install account bridges.
param([switch]$NoPause,[switch]$NoBrowser,[switch]$Confirmed,[switch]$OfflineOnly)
$ErrorActionPreference='Stop'
$base=[IO.Path]::GetFullPath($PSScriptRoot)
$log=Join-Path $base 'install.log'
$release='20261226-R7'
$launcher=Join-Path $base 'start.ps1'
$ps=if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'}else{Join-Path $PSHOME 'pwsh'}
$script:result=1
$mutex=$null;$owned=$false
function Log([string]$code,[string]$msg){
 $line='[{0}] {1} {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$code,$msg
 Write-Host $line
 try {
  if((Test-Path -LiteralPath $log -PathType Leaf) -and (Get-Item -LiteralPath $log).Length -gt 256KB){[IO.File]::WriteAllText($log,'')}
  Add-Content -LiteralPath $log -Value $line -Encoding UTF8 -ErrorAction Stop
 } catch {}
}
function Fail([string]$code,[string]$msg){Log $code $msg;throw [InvalidOperationException]::new($code)}
Log 'I_INSTALL_BEGIN' '已启动安装，正在复核本机授权。'
try{
. (Join-Path $PSScriptRoot 'license-guard.ps1')
if(-not (Test-BPAppEntitlement)){Log 'E_LICENSE_REQUIRED' '授权复核失败，退出码 41。请返回软件输入邀请码或同步授权。';exit 41}
if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){
 $tr=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
 if(($base+'\').StartsWith($tr,[StringComparison]::OrdinalIgnoreCase)){Log 'E_TEMP' '请先完整解压到普通目录，退出码 2。';exit 2}
}
}catch{Log 'E_LICENSE_REQUIRED' '授权模块不可用，退出码 41。请核验完整性。';exit 41}
Log 'I_LICENSE_OK' '本机授权复核通过。'
function Invoke-Start([string]$mode){
 $a=@('-NoProfile','-ExecutionPolicy','Bypass','-File',$launcher,'-Mode',$mode,'-NoPause')
 if($NoBrowser -or $mode -eq 'Initialize'){$a+='-NoBrowser'}
 & $ps @a | Out-Host
 $rc=$LASTEXITCODE
 if($rc -eq 41){$script:result=41;Fail E_LICENSE_REQUIRED "启动授权复核失败，退出码 41。"}
 return $rc
}
function Check-Hash([string]$p,[string]$hash){return ((Test-Path -LiteralPath $p -PathType Leaf) -and ((Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() -eq $hash))}
function Prepare-VerifiedRuntime {
 if([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or -not [Environment]::Is64BitOperatingSystem -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64'){Fail 'E_PLATFORM' '此独立运行环境只支持 Windows x64；已有同版 CLI 可使用统一启动。'}
 $comp=Join-Path $base 'components'
 $runtime=Join-Path $base '.runtime'
 [IO.Directory]::CreateDirectory($comp)|Out-Null
 [IO.Directory]::CreateDirectory($runtime)|Out-Null
 $helper=Join-Path $base 'download-bootstrap.ps1'
 if(-not (Test-Path -LiteralPath $helper -PathType Leaf)){Fail 'E_PACKAGE' '安装包缺少固定下载模块。'}
 $importer=Join-Path $base 'offline-import.ps1'
 if(Test-Path -LiteralPath $importer -PathType Leaf){
  Log 'I_OFFLINE_CHECK' '检查本机或相邻本人准备的完整固定离线缓存。'
  & $ps -NoProfile -ExecutionPolicy Bypass -File $importer -Base $base | Out-Host
  if($LASTEXITCODE -eq 0){$OfflineOnly=$true;Log 'I_OFFLINE_AUTO' '159 项完整离线缓存已验证；不联网安装。'}
 }
 $a=@('-NoProfile','-ExecutionPolicy','Bypass','-File',$helper,'-ComponentsDir',$comp,'-Component','all')
 if($OfflineOnly){$a+='-OfflineOnly'}else{$a+=@('-Confirmed','-UseMirrors')}
 Log 'I_DOWNLOAD_BEGIN' '准备固定 uv、Python、AstrBot wheel；不校验成功不执行。'
 & $ps @a | Out-Host
 if($LASTEXITCODE -ne 0){Fail 'E_DOWNLOAD' '组件下载失败或缺失。请看窗口组件名，或把原始文件放入 components 后点离线安装。'}
 $uvzip=Join-Path $comp 'uv-x86_64-pc-windows-msvc.zip'
 $pyzip=Join-Path $comp 'cpython-3.12.16+20261211-x86_64-pc-windows-msvc-install_only_stripped.tar.gz'
 $wheel=Join-Path $comp 'astrbot-4.30.3-py3-none-any.whl'
 if(-not (Check-Hash $uvzip '36f0b1614657755db8782842a627bc56f293a6275cfc5d14fa2d62b215646a55')){Fail 'E_UV_HASH' 'uv 校验失败。'}
 if(-not (Check-Hash $pyzip '7e10570ab4d0c7b21560f86ddf8b2214f4192a9ec4428c57b8250adab68755cd')){Fail 'E_PY_HASH' 'Python 校验失败。'}
 if(-not (Check-Hash $wheel 'd0a5e7e9c6cc769e709f6977d5856e890b345b4ed5e0939a4b5f3f6b8c9844ac')){Fail 'E_WHEEL_HASH' 'AstrBot wheel 校验失败。'}
 Log 'I_DOWNLOAD_VERIFIED' '三项固定组件真实 SHA256 校验通过，开始准备本产品独立运行环境。'
 $uvRoot=Join-Path $runtime 'uv'
 $uv=Join-Path $uvRoot 'uv.exe'
 if((Test-Path -LiteralPath $uvRoot -PathType Container) -and -not (Test-Path -LiteralPath $uv -PathType Leaf)){
  $prior=@(Get-ChildItem -LiteralPath $uvRoot -Filter uv.exe -Recurse -File);if($prior.Count -eq 1){$uv=$prior[0].FullName}
 }
 if(-not (Test-Path -LiteralPath $uv -PathType Leaf)){
  $tmp=Join-Path $runtime ('uv-tmp-'+[Guid]::NewGuid().ToString('N'))
  try {
   Expand-Archive -LiteralPath $uvzip -DestinationPath $tmp -ErrorAction Stop
   $matches=@(Get-ChildItem -LiteralPath $tmp -Filter uv.exe -Recurse -File)
   if($matches.Count -ne 1){Fail 'E_UV_ARCHIVE' 'uv 压缩包结构异常。'}
   if(Test-Path -LiteralPath $uvRoot){Fail 'E_UV_PARTIAL' '检测到不完整的独立 uv 目录；请联系维护者，未覆盖现有文件。'}
   [IO.Directory]::Move($tmp,$uvRoot)
   $found=@(Get-ChildItem -LiteralPath $uvRoot -Filter uv.exe -Recurse -File)
   if($found.Count -ne 1){Fail 'E_UV_ARCHIVE' '缺少唯一 uv.exe。'}
   $uv=$found[0].FullName
  } finally {if(Test-Path -LiteralPath $tmp){Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue}}
 } else {$uv=(Get-Item -LiteralPath $uv).FullName}
 if(-not (Test-Path -LiteralPath $uv -PathType Leaf)){
  $found=@(Get-ChildItem -LiteralPath $uvRoot -Filter uv.exe -Recurse -File)
  if($found.Count -eq 1){$uv=$found[0].FullName}else{Fail 'E_UV_ARCHIVE' '无法找到 uv.exe。'}
 }
 $ver=(& $uv --version 2>$null | Out-String).Trim()
 if($LASTEXITCODE -ne 0 -or $ver -notmatch '^uv 0\.13\.17(\s|$)'){Fail 'E_UV_VERSION' '独立 uv 实际版本检查失败。'}
 $pyRoot=Join-Path $runtime 'python-dist'
 $py=Join-Path $pyRoot 'python\python.exe'
 if(-not (Test-Path -LiteralPath $py -PathType Leaf)){
  $tar=Join-Path $env:SystemRoot 'System32\tar.exe'
  if(-not (Test-Path -LiteralPath $tar -PathType Leaf)){Fail 'E_TAR_MISSING' '当前 Windows 缺少系统 tar.exe，未尝试执行其他工具。请联系维护者。'}
  $tmp=Join-Path $runtime ('python-tmp-'+[Guid]::NewGuid().ToString('N'))
  try {
    [IO.Directory]::CreateDirectory($tmp)|Out-Null
    $entries=@(& $tar -tzf $pyzip)
    if($LASTEXITCODE -ne 0 -or $entries.Count -eq 0){Fail 'E_PY_ARCHIVE' 'Python 压缩包读取失败。'}
    foreach($n in $entries){
     if($n -notmatch '^python(?:/|$)' -or $n -match '(^|/)\.\.(/|$)' -or $n -match '[:\\]'){Fail 'E_PY_ARCHIVE' 'Python 压缩包内路径异常。'}
    }
    & $tar -xzf $pyzip -C $tmp | Out-Host
    if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $tmp 'python\python.exe') -PathType Leaf)){Fail 'E_PY_EXTRACT' 'Python 解压未完成。'}
    if(Test-Path -LiteralPath $pyRoot){Fail 'E_PY_PARTIAL' '检测到不完整 Python 目录；不覆盖现有数据。请联系维护者。'}
    [IO.Directory]::Move($tmp,$pyRoot)
  } finally {if(Test-Path -LiteralPath $tmp){Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue}}
 }
 $pyver=(& $py --version 2>$null | Out-String).Trim()
 if($LASTEXITCODE -ne 0 -or $pyver -ne 'Python 3.12.16'){Fail 'E_PY_VERSION' '独立 Python 实际版本检查失败。'}
 Log 'I_RUNTIME_OK' '独立 uv 0.13.17 / Python 3.12.16 实际版本检查通过。'
 $venv=Join-Path $runtime 'venv'
 $venvPy=Join-Path $venv 'Scripts\python.exe'
 $venvCli=Join-Path $venv 'Scripts\astrbot.exe'
 $env:UV_CACHE_DIR=Join-Path $runtime 'cache'
 $env:UV_NO_CONFIG='1';$env:UV_PYTHON_DOWNLOADS='never';$env:UV_HTTP_TIMEOUT='30';$env:UV_HTTP_RETRIES='2';$env:UV_CONCURRENT_DOWNLOADS='4'
 # Never pick up a caller-provided registry, credential or custom Python configuration.
 foreach($n in @('UV_INDEX','UV_DEFAULT_INDEX','UV_INDEX_URL','UV_EXTRA_INDEX_URL','UV_FIND_LINKS','UV_NO_INDEX','UV_OFFLINE','UV_INSECURE_HOST','UV_CONFIG_FILE','PIP_INDEX_URL','PIP_EXTRA_INDEX_URL','PYTHONPATH','PYTHONHOME')){
   [Environment]::SetEnvironmentVariable($n,$null,'Process')
 }
 if(-not (Test-Path -LiteralPath $venvPy -PathType Leaf)){
  & $uv venv --python $py --no-python-downloads --no-config $venv | Out-Host
  if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $venvPy -PathType Leaf)){Fail 'E_VENV' '独立虚拟环境创建失败。'}
 }
 $lock=Join-Path $base 'requirements-win312.txt'
 if(-not (Test-Path -LiteralPath $lock -PathType Leaf)){Fail 'E_LOCK' '缺少固定 Windows 依赖清单。'}
 $wheelhouse=Join-Path $comp 'wheelhouse'
 [IO.Directory]::CreateDirectory($wheelhouse)|Out-Null
 $buildLock=Join-Path $base 'build-requirements-win312.txt'
 if(-not (Test-Path -LiteralPath $buildLock -PathType Leaf)){Fail 'E_BUILD_LOCK' '缺少固定构建工具清单。'}
 $common=@('pip','install','--python',$venvPy,'--require-hashes','--no-deps','--no-config','--no-python-downloads','--find-links',$comp,'--find-links',$wheelhouse)
 # Two upstream packages are sdist-only. The build backend itself is pinned and hashed first.
 $toolsArgs=$common+@('--only-binary',':all:','-r',$buildLock)
 $depsArgs=$common+@('--no-build-isolation','-r',$lock)
 Log 'I_DEPS_OFFLINE' '先检查本地缓存和完整固定构建工具，不联网尝试依赖安装。'
 & $uv @toolsArgs --offline --no-index | Out-Host
 $ok=($LASTEXITCODE -eq 0)
 if($ok){& $uv @depsArgs --offline --no-index | Out-Host;$ok=($LASTEXITCODE -eq 0)}
 if(-not $ok -and -not $OfflineOnly){
   Log 'I_DEPS_SOURCE' '缺少完整离线缓存；按固定制品清单逐个下载，阿里/清华/中科大/腾讯/官方逐件自动切换、校验和续传。'
   & $ps -NoProfile -ExecutionPolicy Bypass -File $helper -ComponentsDir $comp -Component deps -Confirmed -UseMirrors | Out-Host
   if($LASTEXITCODE -eq 0){
    Log 'I_DEPS_CACHE_OK' '156 个固定依赖及构建工具文件缓存通过，开始离线安装。'
    & $uv @toolsArgs --offline --no-index | Out-Host
    $ok=($LASTEXITCODE -eq 0)
    if($ok){& $uv @depsArgs --offline --no-index | Out-Host;$ok=($LASTEXITCODE -eq 0)}
   }else{Log 'W_DEPS_SOURCE' '有组件全部来源失败；保留已校验缓存和未完成分片，未启动。'}
 }
 if(-not $ok -and $OfflineOnly){
   Log 'W_OFFLINE_CACHE' '离线依赖安装尚未通过；检查具体缺少或校验失败的文件。'
   & $ps -NoProfile -ExecutionPolicy Bypass -File $helper -ComponentsDir $comp -Component deps -OfflineOnly | Out-Host
 }
 if(-not $ok){Fail 'E_DEPS_INSTALL' '依赖仍未装全。保留缓存；请将完整固定依赖文件放入 components/wheelhouse 后点离线安装，或导出诊断联系维护者。'}
 & $uv pip check --python $venvPy --no-config | Out-Host
 if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $venvCli -PathType Leaf)){Fail 'E_DEPS_CHECK' '依赖完整性或 CLI 路径检查失败，不能 init/run。'}
 Log 'I_DEPS_OK' '固定依赖安装结束，uv pip check 通过且本地 CLI 存在。'
}
try {
 Log 'I_RELEASE' ('机器人部署 '+$release)
 $sha=[Security.Cryptography.SHA256]::Create();try{$id=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($base.ToLowerInvariant()))).Replace('-','')}finally{$sha.Dispose()}
 $name='BotPilotInstall_'+$id
 if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){$name='Local\'+$name}
 $mutex=New-Object Threading.Mutex($false,$name);try{$owned=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$owned=$true;Log W_LOCK_RECOVER '已接管异常退出的旧安装锁。'}
 if(-not $owned){Fail 'E_INSTALL_BUSY' '同一目录已有安装正在运行。'}
 Log 'I_INITIALIZE' '正在检查或初始化 AstrBot。'
 $code=Invoke-Start 'Initialize'
 if($code -eq 3){
   if(-not $OfflineOnly -and -not $Confirmed){$a=(Read-Host '允许从固定官方/国内 PyPI 来源下载并安装独立引擎？输入 Y 确认，N 取消').Trim().ToUpperInvariant();if($a -ne 'Y'){Fail 'E_CANCELLED' '已取消联网安装。'}}
   Prepare-VerifiedRuntime
   Log 'I_INITIALIZE' '正在检查或初始化 AstrBot。'
 $code=Invoke-Start 'Initialize'
 }
 if($code -ne 0){Fail 'E_INITIALIZE' ('统一初始化失败，退出码 '+$code+'；不会继续 run。')}
 Log 'I_INITIALIZED' '统一初始化通过；启动同一份 start.ps1。'
 $code=Invoke-Start 'Start'
 if($code -ne 0){Fail 'E_START_CHILD' ('统一启动失败，退出码 '+$code+'；查看 startup.log。')}
 $script:result=0
}catch {
 if($_.Exception.Message -notmatch '^E_[A-Z0-9_]+$'){Log 'E_INSTALL' ('安装失败（'+$_.Exception.GetType().Name+'）；未继续执行后续步骤。')}
 Log 'E_INSTALL_STOP' '已停止。点击「导出脱敏诊断」即可发给维护者；不要发配置、账号或密码。'
}finally{
 if($owned -and $mutex){try{$mutex.ReleaseMutex()}catch{}}
 if($mutex){$mutex.Dispose()}
}
if(-not $NoPause){try{Read-Host '按回车关闭窗口'|Out-Null}catch{}}
exit $script:result
