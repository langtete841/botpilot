# Shared strict argument routing. These are the only GUI tasks and parameters.
function Get-BPTaskParameters([string]$Task,[string]$Mode=''){
 $allowed=switch($Task){
  'install.ps1' {@('Confirmed','NoPause','NoBrowser','OfflineOnly');break}
  'start.ps1' {@('Mode','ConfirmedReset','NoPause','NoBrowser');break}
  'diagnostics.ps1' {@('NoOpen');break}
  'upgrade-backup.ps1' {@();break}
  default {throw 'E_TASK_NAME'}
 }
 $parts=@($Mode.Split(' ')|Where-Object {$_})
 $params=@{}
 for($i=0;$i -lt $parts.Count;$i++){
  if($parts[$i] -notmatch '^-[A-Za-z]+$'){throw 'E_TASK_ARGS'}
  $key=$parts[$i].Substring(1)
  if($key -notin $allowed -or $params.ContainsKey($key)){throw 'E_TASK_ARGS'}
  if($key -eq 'Mode'){
   $i++;if($i -ge $parts.Count -or $parts[$i] -notin @('Start','Initialize','Reset','SetCustom')){throw 'E_TASK_ARGS'}
   $params[$key]=$parts[$i]
  }else{$params[$key]=$true}
 }
 if($params.Mode -in @('Reset','SetCustom') -and -not $params.ConfirmedReset){throw 'E_TASK_ARGS'}
 if($params.ConfirmedReset -and $params.Mode -notin @('Reset','SetCustom')){throw 'E_TASK_ARGS'}
 return $params
}
