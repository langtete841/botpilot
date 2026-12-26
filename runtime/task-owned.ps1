# Entry barrier: do not execute anything until UI assigned this process to its private Job Object.
param([Parameter(Mandatory)][string]$Gate,[Parameter(Mandatory)][ValidateSet('install.ps1','start.ps1','diagnostics.ps1','upgrade-backup.ps1')][string]$Task,[string]$Mode='')
$ErrorActionPreference='Stop'
try{
 if($Gate -notmatch '^Local\\BPTask_[a-f0-9]{32}$'){exit 88}
 $event=[Threading.EventWaitHandle]::OpenExisting($Gate)
 try{if(-not $event.WaitOne(15000)){exit 88}}finally{$event.Dispose()}
 . (Join-Path $PSScriptRoot 'task-arguments.ps1')
 $params=Get-BPTaskParameters $Task $Mode
 & (Join-Path $PSScriptRoot $Task) @params
 if($null -ne $LASTEXITCODE){exit $LASTEXITCODE}
 exit 0
}catch{Write-Host E_TASK_START;exit 88}
