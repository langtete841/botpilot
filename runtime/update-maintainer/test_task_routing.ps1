# Pure PowerShell tests. No license mutation, no real engine or Windows Job API.
$ErrorActionPreference='Stop'
$runtime=Split-Path $PSScriptRoot -Parent
. (Join-Path $runtime 'task-arguments.ps1')
. (Join-Path $runtime 'install-flow.ps1')
function Stub([ValidateSet('Start','Initialize','Reset','SetCustom')][string]$Mode='Start',[switch]$ConfirmedReset,[switch]$NoPause,[switch]$NoBrowser){return "$Mode/$ConfirmedReset/$NoPause/$NoBrowser"}
foreach($n in @('Reset','SetCustom')){
 $z=Get-BPTaskParameters 'start.ps1' "-Mode $n -ConfirmedReset -NoPause";$r=Stub @z
 if($r -ne "$n/True/True/False"){throw 'password route'}
}
$z=Get-BPTaskParameters 'start.ps1' '-NoBrowser -NoPause'
if((Stub @z) -ne 'Start/False/True/True'){throw 'normal route'}
try{Get-BPTaskParameters 'start.ps1' '-Mode Reset';throw 'expected rejection'}catch{if($_.Exception.Message -ne 'E_TASK_ARGS'){throw}}
Write-Host 'PASS reset/custom and normal startup routing with actual PowerShell parameter splat'
# Safe isolated fixture, only locally started disposable sleep process. On Windows
# this intentionally bypasses Job creation and never tests native process-tree kill.
$dir=Join-Path ([IO.Path]::GetTempPath()) ('BotPilot-watch-fixture-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory((Join-Path $dir components))
$proc=$null
try{
 $si=New-Object Diagnostics.ProcessStartInfo;$si.FileName=if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){Join-Path $PSHOME 'powershell.exe'}else{Join-Path $PSHOME 'pwsh'};$si.Arguments='-NoProfile -Command "Start-Sleep -Seconds 90"';$si.UseShellExecute=$false;$si.CreateNoWindow=$true
 $proc=[Diagnostics.Process]::Start($si);$now=[datetime]::UtcNow
 $task=@{process=$proc;job=[IntPtr]::Zero;dir=$dir;begin=$now.AddMinutes(-91);last=$now.AddMinutes(-4);ready=$false;warned=$false;done=$false;stage='test';progressBytes=@{};eventCodes=@{};lastTransfer=$null;totalWarned=$false;policy=@{idle=10;total=90;activeGrace=2}}
 $file=Join-Path $dir 'components/component-progress.json'
 [IO.File]::WriteAllText($file,'{"component":"uv","size":1000000,"bytes":1000}')
 $r=Get-BPFeedback $task $false
 if($r -or -not $task.totalWarned -or $task.warned){throw 'active slow download incorrectly stopped'}
 $transfer=$task.lastTransfer;$task.lastTransfer=$now.AddMinutes(-3);$task.last=$now.AddMinutes(-3)
 [IO.File]::WriteAllText($file,'{"component":"uv","size":1000000,"bytes":1000}')
 $r=Get-BPFeedback $task $false
 if($r.code -ne 124 -or $task.lastTransfer -ne $now.AddMinutes(-3)){throw 'same bytes falsely counted'}
 Write-Host 'PASS actual byte growth defers total watchdog; repeated same bytes do not'
}finally{
 if($proc){if(-not $proc.HasExited){$proc.Kill();$proc.WaitForExit()};$proc.Dispose()}
 Remove-Item -LiteralPath $dir -Recurse -Force
}
