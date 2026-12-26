function Test-LicenseResult($r){
 return ($null -ne $r -and $r.ok -is [bool] -and $r.ok -and $r.active -is [bool] -and $r.active -and $r.tier -is [string] -and $r.tier -cin @('pro','server'))
}
# Local guard for BotPilot desktop runtime. Never accepts unsigned data or a server secret from an environment variable.
function Get-BPAppEntitlement {
 $p=$null
 try {
  $root=Split-Path -Parent $PSScriptRoot
  $exe=Join-Path $root '机器人部署.exe'
  if([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT){$exe=Join-Path $root 'BotPilot'}
  if(-not (Test-Path -LiteralPath $exe -PathType Leaf)){return $null}
  $si=New-Object Diagnostics.ProcessStartInfo
  $si.FileName=$exe;$si.Arguments='--license status';$si.WorkingDirectory=$root
  $si.StandardOutputEncoding=[Text.Encoding]::UTF8;$si.StandardErrorEncoding=[Text.Encoding]::UTF8
  $si.UseShellExecute=$false;$si.CreateNoWindow=$true
  $si.RedirectStandardInput=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
  $p=[Diagnostics.Process]::Start($si)
  $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
  $p.StandardInput.Close()
  if(-not $p.WaitForExit(30000)){try{$p.Kill()}catch{};return $null}
  if($p.ExitCode -ne 0 -or -not $o.Wait(1000)){return $null}
  $j=$o.Result|ConvertFrom-Json -ErrorAction Stop
  if(-not (Test-LicenseResult $j)){return $null}
  return $j
 }catch{return $null}finally{if($p){$p.Dispose()}}
}
function Test-BPAppEntitlement([switch]$Pro){
 $j=Get-BPAppEntitlement
 return [bool]($j -and (-not $Pro -or $j.tier -in @('pro','server')))
}
