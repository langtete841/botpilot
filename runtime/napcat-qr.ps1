# BotPilot - NapCat QQ 扫码登录
# 首次运行自动从 NapCat 官方 Release 下载 Windows 一体包（约数百 MB），解压后直接弹出二维码窗口。
# NapCat 本体不随本软件出售/打包，运行时从官方渠道获取；请用 QQ 小号扫码。
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$base = [IO.Path]::GetFullPath($PSScriptRoot)
. (Join-Path $PSScriptRoot 'license-guard.ps1')
if(-not (Test-BPAppEntitlement)){Write-Host 'E_LICENSE_REQUIRED 请先打开机器人部署并完成邀请码激活。';exit 41}
. (Join-Path $base 'credentials.ps1')
$approved=Get-BPApprovedNapCat $base
if(-not $approved){
 Write-Host '扫码入口已保留。缺维护者核实的授权、固定官方版本和 SHA256；不会自动下载或执行未知程序。' -ForegroundColor Yellow
 exit 2
}
function Test-ApprovedArchive {
 try{return ((Test-Path -LiteralPath $zipPath -PathType Leaf) -and ((Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash -ieq $approved.sha256))}catch{return $false}
}
$compDir = Join-Path $base 'components'
$napDir = Join-Path $compDir 'napcat'
$zipPath = Join-Path $compDir 'NapCat.Shell.Windows.Node.zip'
New-Item -ItemType Directory -Force -Path $compDir | Out-Null

function Port-Open($port){
  $c = New-Object Net.Sockets.TcpClient
  try { $t = $c.ConnectAsync('127.0.0.1',[int]$port); return ($t.Wait(500) -and $c.Connected) }
  catch { return $false } finally { $c.Dispose() }
}
function Find-Launcher {
  if(-not (Test-Path -LiteralPath $napDir)){ return $null }
  foreach($name in @('napcat.bat','launcher.bat','launcher-win10.bat','launcher-user.bat')){
    $hit = Get-ChildItem -LiteralPath $napDir -Recurse -Filter $name -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if($hit){ return $hit.FullName }
  }
  return $null
}

Write-Host ''
Write-Host '==== QQ 扫码登录 ====' -ForegroundColor Cyan
Write-Host '请准备好 QQ 小号手机，稍后窗口里会出现二维码，用手机 QQ 扫一扫。'
Write-Host '提醒：个人号接入有掉线/封号风险，不包封号售后；不要群发、刷量。'
Write-Host ''

if(Port-Open 6099){
  Write-Host 'NapCat 已在运行，打开管理页查看二维码/状态：http://127.0.0.1:6099'
  Start-Process 'http://127.0.0.1:6099'
  Read-Host '按回车关闭本窗口'
  exit 0
}

$launcher = $null
if((Test-ApprovedArchive) -and (Test-Path -LiteralPath (Join-Path $napDir '.bp-approved-sha256'))){
 try{if(([IO.File]::ReadAllText((Join-Path $napDir '.bp-approved-sha256'))).Trim() -ieq $approved.sha256){$launcher=Find-Launcher}}catch{}
}
if(-not $launcher){
  if(-not (Test-ApprovedArchive)){
    $asset = 'https://github.com/NapNeko/NapCatQQ/releases/download/'+$approved.official_release_tag+'/NapCat.Shell.Windows.Node.zip'
    $urls = @(
      ('https://gh-proxy.org/' + $asset),
      ('https://hk.gh-proxy.org/' + $asset),
      ('https://edgeone.gh-proxy.org/' + $asset),
      ('https://gh-proxy.com/' + $asset),
      ('https://ghproxy.io/' + $asset),
      ('https://ghfast.top/' + $asset),
      ('https://ghproxy.net/' + $asset),
      $asset
    )
    $ok = $false
    foreach($u in $urls){
      Write-Host ('正在下载 NapCat（首次约数百 MB，请耐心等）: ' + $u)
      try{
        $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
        if(Test-Path -LiteralPath $curl){
          & $curl -L --fail --progress-bar --retry 2 --connect-timeout 8 --speed-limit 40960 --speed-time 15 --continue-at - -o $zipPath $u
          if($LASTEXITCODE -ne 0){ throw 'curl failed' }
        } else {
          Invoke-WebRequest -Uri $u -OutFile $zipPath -UseBasicParsing
        }
        if(-not (Test-ApprovedArchive)){ throw 'SHA256 不匹配' }
        $ok = $true; break
      } catch {
        Write-Host ('这个源失败，换下一个…… ' + $_.Exception.Message) -ForegroundColor Yellow
        # keep partial file for resume on next source
      }
    }
    if(-not $ok){
      Write-Host '下载失败：请检查网络后重新双击「QQ扫码登录」，或把 NapCat.Shell.Windows.Node.zip 手动放进 components 文件夹再运行。' -ForegroundColor Red
      Read-Host '按回车关闭'
      exit 1
    }
  }
  if(-not (Test-ApprovedArchive)){Write-Host '固定资产校验失败；未执行。';exit 2}
  Write-Host '正在解压已校验 NapCat……'
  # Never merge an unverified/old executable tree. Keep previous cache for the owner.
  if(Test-Path -LiteralPath $napDir){$previous=$napDir+'.previous-'+[Guid]::NewGuid().ToString('N');Move-Item -LiteralPath $napDir -Destination $previous -ErrorAction Stop}
  New-Item -ItemType Directory -Force -Path $napDir | Out-Null
  Expand-Archive -LiteralPath $zipPath -DestinationPath $napDir -Force
  $launcher = Find-Launcher
  if($launcher){[IO.File]::WriteAllText((Join-Path $napDir '.bp-approved-sha256'),[string]$approved.sha256)}
  if(-not $launcher){
    Write-Host '解压后没找到启动文件，请重新运行；仍失败请导出脱敏诊断。' -ForegroundColor Red
    Read-Host '按回车关闭'
    exit 1
  }
}

# 预配 OneBot 反向 WS -> 本机 AstrBot 6199（文件不存在时才写，不覆盖已有配置）
try{
  $cfgDirs = Get-ChildItem -LiteralPath $napDir -Recurse -Directory -Filter 'config' -ErrorAction SilentlyContinue
  $onebot = [ordered]@{
    network = [ordered]@{
      httpServers = @(); httpClients = @(); websocketServers = @()
      websocketClients = @([ordered]@{
        name = 'BotPilot-AstrBot'; enable = $true
        url = 'ws://127.0.0.1:6199/ws'; messagePostFormat = 'array'
        reportSelfMessage = $false; reconnectInterval = 5000
        token = ''; debug = $false; heartInterval = 30000
      })
    }
    musicSignUrl = ''; enableLocalFile2Url = $false; parseMultMsg = $false
  }
  foreach($d in $cfgDirs){
    $p = Join-Path $d.FullName 'onebot11.json'
    if(-not (Test-Path -LiteralPath $p)){
      [IO.File]::WriteAllText($p, ($onebot | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
    }
  }
} catch { Write-Host ('OneBot 预配跳过：' + $_.Exception.Message) -ForegroundColor Yellow }

# Native config is prepared before engine start in start.ps1 under the data mutex.
# QR process must never overwrite cmd_config.json while native password setup or engine runs.
if(-not (Port-Open 6199)){
 Write-Host '本机 OneBot 6199 尚未就绪；先正常启动（必要时重启）机器人后台，再重扫。' -ForegroundColor Yellow
 exit 2
}

Write-Host ''
Write-Host '正在启动 NapCat，二维码马上出现，用手机 QQ 小号扫一扫并确认登录。' -ForegroundColor Green
Write-Host '扫码成功后不要关这个窗口，关掉机器人就下线。掉线时重新双击「QQ扫码登录」。'
Write-Host ''
Set-Location -LiteralPath (Split-Path -Parent $launcher)
& cmd.exe /c ('"{0}"' -f $launcher)
Write-Host ''
Write-Host 'NapCat 已退出。需要重新上线就再次双击「QQ扫码登录」。'
Read-Host '按回车关闭'
