# Restart exact managed R7 instance or use normal startup. Never stop unknown process.
$ErrorActionPreference='Stop'
$base=[IO.Path]::GetFullPath($PSScriptRoot)
. (Join-Path $base 'credentials.ps1')
try{
 $st=Get-Content -LiteralPath (Join-Path $base 'botpilot-running.json') -Raw -Encoding UTF8|ConvertFrom-Json
 if($st.release -eq '20261226-R7'){
  $p=Get-Process -Id ([int]$st.pid) -ErrorAction Stop
  $c=Get-Process -Id ([int]$st.child) -ErrorAction Stop
  if((Test-BPProcessStamp $p ([string]$st.started)) -and (Test-BPProcessStamp $c ([string]$st.childTicks))){
   [IO.File]::WriteAllText((Join-Path $base 'botpilot-control.request'),'restart')
   Write-Host '已请求当前机器人正常重启，返回软件首页看验证结果。'
   exit 0
  }
 }
}catch{}
$ps=if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'}else{Join-Path $PSHOME 'pwsh'}
& $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $base 'start.ps1') -Mode Start -NoPause
exit $LASTEXITCODE
