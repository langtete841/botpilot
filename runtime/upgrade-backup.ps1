# Upgrade preparation only. Never install from the unsigned announcement.
param()
$ErrorActionPreference='Stop'
$base=$PSScriptRoot
. (Join-Path $base 'credentials.ps1')
. (Join-Path $base 'install-flow.ps1')
. (Join-Path $base 'license-guard.ps1')
$root=Split-Path -Parent $base
function Copy-VerifiedTree($from,$to){
 foreach($node in (Get-ChildItem -LiteralPath $from -Force -ErrorAction Stop)){
  if($from -eq $root -and $node.Name -eq '.bp-update'){continue}
  if($node.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'E_LINK'}
  $target=Join-Path $to $node.Name
  if($node.PSIsContainer){
   [void][IO.Directory]::CreateDirectory($target)
   Copy-VerifiedTree $node.FullName $target
  }else{
   [IO.File]::Copy($node.FullName,$target,$false)
   if((Get-FileHash -LiteralPath $node.FullName -Algorithm SHA256).Hash -cne (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash){throw 'E_HASH'}
  }
 }
}
try{
 if(-not (Test-BPAppEntitlement)){exit 41}
 $dest=Join-Path (Split-Path $root -Parent) ('BotPilot-Backup-'+(Get-Date -Format yyyyMMdd-HHmmss)+'-'+[guid]::NewGuid().ToString('N').Substring(0,8))
 $pending=$dest+'.partial'
 if((Test-BPLink $root) -or (Test-Path -LiteralPath $pending)){throw 'E_LINK'}
 [void][IO.Directory]::CreateDirectory($pending)
 Protect-BPReadablePath $pending -Directory
 Copy-VerifiedTree $root $pending
 [IO.Directory]::Move($pending,$dest)
 [void](Write-BPEvent $base I_BACKUP_OK '升级前本地备份逐文件复核通过。')
}catch{
 [void](Write-BPEvent $base E_OPT_BACKUP '备份未完成。检查权限、空间及链接文件。请勿使用 partial 目录。')
 Write-Host E_OPT_BACKUP
 exit 2
}
