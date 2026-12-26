# Local dashboard credential storage. Windows CurrentUser DPAPI; Unix-only equivalent tests use mode 0600.
function New-BotPilotPassword {
 $bytes=New-Object byte[] 24
 $rng=[Security.Cryptography.RandomNumberGenerator]::Create()
 try{$rng.GetBytes($bytes)}finally{$rng.Dispose()}
 return ('Bp1!'+[BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant())
}
function Get-BPCredentialPaths([string]$DataDir){
 return @{saved=(Join-Path $DataDir '.botpilot-local-credential');pending=(Join-Path $DataDir '.botpilot-local-credential.pending');custom=(Join-Path $DataDir '.botpilot-custom-credential.pending')}
}
function Set-BPCredential([string]$DataDir,[string]$Username,[string]$Password,[switch]$Pending,[string]$NativeStamp="",[switch]$Custom,[switch]$Initial){
 $ErrorActionPreference='Stop'
 if([string]::IsNullOrWhiteSpace($Username) -or $Password.Length -lt 12 -or $Password -notmatch '[A-Z]' -or $Password -notmatch '[a-z]' -or $Password -notmatch '[0-9]'){throw 'E_CREDENTIAL_POLICY'}
 $paths=Get-BPCredentialPaths $DataDir
 $dest=if($Initial){Join-Path $DataDir '.botpilot-initial-credential'}elseif($Custom){$paths.custom}elseif($Pending){$paths.pending}else{$paths.saved}
 if($Initial -and (Test-Path -LiteralPath $dest)){return}
 $tmp=$dest+'.'+[Guid]::NewGuid().ToString('N')+'.tmp'
 $backup=$dest+'.'+[Guid]::NewGuid().ToString('N')+'.bak'
 $payload=@{username=$Username;password=$Password;nativeStamp=$NativeStamp}|ConvertTo-Json -Compress
 try{
  if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){
   $secure=ConvertTo-SecureString $payload -AsPlainText -Force
   $blob=ConvertFrom-SecureString $secure
   [IO.File]::WriteAllText($tmp,('dpapi-v1:'+$blob),[Text.UTF8Encoding]::new($false))
   try{
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl=New-Object Security.AccessControl.FileSecurity
    $acl.SetOwner($sid);$acl.SetAccessRuleProtection($true,$false)
    $rule=New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','Allow')
    $acl.AddAccessRule($rule)
    Set-Acl -LiteralPath $tmp -AclObject $acl -ErrorAction Stop
   }catch{
    # DPAPI still binds ciphertext to the current user. Never use plaintext.
   }
  }else{
   # This product is Windows-only. A user-owned restricted file supports repeatable Linux test runs.
   $stream=[IO.File]::Open($tmp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None);$stream.Dispose()
   & /usr/bin/chmod 600 -- $tmp
   if($LASTEXITCODE -ne 0){throw 'E_CREDENTIAL_ACL'}
   [IO.File]::WriteAllText($tmp,('posix-test-v1:'+$payload),[Text.UTF8Encoding]::new($false))
  }
  if([IO.File]::Exists($dest)){[IO.File]::Replace($tmp,$dest,$backup);if([IO.File]::Exists($backup)){[IO.File]::Delete($backup)}}else{[IO.File]::Move($tmp,$dest)}
 }finally{
  if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)}
  $payload=$null;$blob=$null;$secure=$null
 }
}
function Read-BPProtected([string]$Path){
 if(-not [IO.File]::Exists($Path)){return $null}
 try{
  $raw=[IO.File]::ReadAllText($Path)
  if($raw.StartsWith('dpapi-v1:') -and [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){
   $sec=ConvertTo-SecureString $raw.Substring(9)
   $ptr=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
   try{$plain=[Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)}finally{[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)}
  }elseif($raw.StartsWith('posix-test-v1:') -and [Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT){$plain=$raw.Substring(14)}
  else{return $null}
  $x=$plain|ConvertFrom-Json -ErrorAction Stop
  if([string]::IsNullOrWhiteSpace($x.username) -or $x.password.Length -lt 12){return $null}
  return @{username=[string]$x.username;password=[string]$x.password;nativeStamp=[string]$x.nativeStamp}
 }catch{return $null}finally{$raw=$null;$plain=$null}
}
function Get-BPConfigUsername([string]$DataDir){
 try{
  $cfg=Get-Content -LiteralPath (Join-Path $DataDir 'data/cmd_config.json') -Raw -Encoding UTF8|ConvertFrom-Json
  if(-not [string]::IsNullOrWhiteSpace($cfg.dashboard.username)){return [string]$cfg.dashboard.username}
 }catch{}
 return 'astrbot'
}
# This fingerprint identifies the native-verified dashboard fields, not the password.
# After Python verifies using upstream auth code we seal it with the existing DPAPI token.
function Get-BPNativeStamp([string]$DataDir){
 try{
  $cfg=Get-Content -LiteralPath (Join-Path $DataDir 'data/cmd_config.json') -Raw -Encoding UTF8|ConvertFrom-Json -ErrorAction Stop
  $d=$cfg.dashboard
  if(-not $d.username -or -not ($d.pbkdf2_password -or $d.password)){return ''}
  $raw=@([string]$d.username,[string]$d.pbkdf2_password,[string]$d.password,[string]$d.password_change_required,[string]$d.password_storage_upgraded)|ConvertTo-Json -Compress
  $sha=[Security.Cryptography.SHA256]::Create()
  try{return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($raw))).Replace('-','')}finally{$sha.Dispose()}
 }catch{return ''}
}
function Test-BPCredentialMatch([string]$DataDir,$Credential){
 if(-not $Credential -or -not $Credential.nativeStamp){return $false}
 $stamp=Get-BPNativeStamp $DataDir
 return ($stamp -and $stamp -ceq $Credential.nativeStamp -and $Credential.username -ceq (Get-BPConfigUsername $DataDir))
}
function Get-BPCredential([string]$DataDir){
 $paths=Get-BPCredentialPaths $DataDir
 if((Test-BPLink $DataDir) -or (Test-BPLink $paths.saved)){return $null}
 $c=Read-BPProtected $paths.saved
 if(Test-BPCredentialMatch $DataDir $c){return $c}
 return $null
}
function Commit-BPCredential([string]$DataDir,$Credential){
 # Only call immediately after native helper returned verified.
 $stamp=Get-BPNativeStamp $DataDir
 if(-not $stamp){throw 'E_CREDENTIAL_STAMP'}
 Set-BPCredential $DataDir $Credential.username $Credential.password -NativeStamp $stamp
 $paths=Get-BPCredentialPaths $DataDir
 if([IO.File]::Exists($paths.pending)){[IO.File]::Delete($paths.pending)}
}
function Get-BPReadablePath([string]$DataDir){
 $base=[IO.Directory]::GetParent($DataDir).FullName
 $appRoot=Split-Path -Parent $base
 return Join-Path (Join-Path $appRoot '后台账号密码') '用户名密码.txt'
}
function Protect-BPReadablePath([string]$Path,[switch]$Directory){
 if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){
  $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
  if($Directory){$acl=New-Object Security.AccessControl.DirectorySecurity;$rule=New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow')}
  else{$acl=New-Object Security.AccessControl.FileSecurity;$rule=New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','Allow')}
  $acl.SetOwner($sid);$acl.SetAccessRuleProtection($true,$false);$acl.AddAccessRule($rule)
  Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
 }else{
  if($Directory){& /usr/bin/chmod 700 -- $Path}else{& /usr/bin/chmod 600 -- $Path}
  if($LASTEXITCODE -ne 0){throw 'E_READABLE_ACL'}
 }
}
function Test-BPLink([string]$Path){
 if(-not (Test-Path -LiteralPath $Path)){return $false}
 return [bool]((Get-Item -LiteralPath $Path -Force -ErrorAction Stop).Attributes -band [IO.FileAttributes]::ReparsePoint)
}
function Clear-BPReadableCredential([string]$DataDir){
 try{
  $f=Get-BPReadablePath $DataDir;$d=Split-Path -LiteralPath $f
  if((Test-BPLink $d) -or (Test-BPLink $f)){return}
  [IO.Directory]::CreateDirectory($d)|Out-Null
  Protect-BPReadablePath $d -Directory
  [IO.File]::WriteAllText($f,'后台地址 http://127.0.0.1:6185 。请用原 Windows 用户打开机器人部署，点②账号密码 / 找回。磁盘核验保存后即可查看，后台登录核验状态单独显示。此文件不保存密码。',[Text.UTF8Encoding]::new($true))
  Protect-BPReadablePath $f
 }catch{Write-Host "无法清空或保护账密文件；请勿使用旧文件中的密码，回软件首页查看实际验证结果。" -ForegroundColor Yellow}
}
function Test-BPProcessStamp($Process,[string]$ExpectedTicks){
 try{
  $t=[long]$ExpectedTicks
  $actual=[long]$Process.StartTime.ToUniversalTime().Ticks
  # Windows and Linux process APIs can report start time at different resolution.
  # PID + start time window prevents stale state; live_auth.py additionally verifies executable and exact listener ownership before sending credentials.
  return ([Math]::Abs($actual-$t) -le [TimeSpan]::FromSeconds(2).Ticks)
 }catch{return $false}
}
function Get-BPVerifiedCredential([string]$DataDir){
 try{
  $base=[IO.Directory]::GetParent($DataDir).FullName
  $state=Get-Content -LiteralPath (Join-Path $base 'botpilot-running.json') -Raw -Encoding UTF8|ConvertFrom-Json -ErrorAction Stop
  if($state.release -ne '20261226-R7' -or $state.auth -notin @('authenticated','totp_required','setup_required')){return $null}
  $parent=Get-Process -Id ([int]$state.pid) -ErrorAction Stop
  if(-not (Test-BPProcessStamp $parent ([string]$state.started))){return $null}
  $child=Get-Process -Id ([int]$state.child) -ErrorAction Stop
  if(-not (Test-BPProcessStamp $child ([string]$state.childTicks))){return $null}
  $c=Get-BPCredential $DataDir
  if($c -and $c.nativeStamp -ceq [string]$state.stamp){return $c}
 }catch{}
 return $null
}
function Test-BPOwner([string]$DataDir){
 try{
  if(Test-BPLink $DataDir){return $false}
  $paths=Get-BPCredentialPaths $DataDir
  if(Test-BPLink $paths.saved){return $false}
  return [bool]((Get-BPCredential $DataDir) -or (Get-BPInitialCredential $DataDir))
 }catch{return $false}
}
function Backup-BPConfig([string]$DataDir){
 $src=Join-Path $DataDir 'data/cmd_config.json'
 if(-not [IO.File]::Exists($src)){return}
 $dest=Join-Path $DataDir '.opt1-backup' 
 foreach($p in @($DataDir,(Split-Path -LiteralPath $src),$src,$dest)){if(Test-BPLink $p){throw 'E_BACKUP_LINK'}}
 [IO.Directory]::CreateDirectory($dest)|Out-Null
 Protect-BPReadablePath $dest -Directory
 $done=Join-Path $dest 'complete'
 if(Test-BPLink $done){throw 'E_BACKUP_LINK'}
 if([IO.File]::Exists($done)){
  $id=[IO.File]::ReadAllText($done)
  if($id -notmatch '^[0-9a-f]{32}$' -or -not [IO.File]::Exists((Join-Path (Join-Path $dest $id) 'cmd_config.json'))){throw 'E_BACKUP_MISSING'}
  return
 }
 $stage=Join-Path $dest ([guid]::NewGuid().ToString('N'))
 [IO.Directory]::CreateDirectory($stage)|Out-Null
 foreach($p in @($src,(Get-BPCredentialPaths $DataDir).saved,(Join-Path $DataDir '.botpilot-initial-credential'))){
  if(Test-BPLink $p){throw 'E_BACKUP_LINK'}
  if([IO.File]::Exists($p)){
   $to=Join-Path $stage ([IO.Path]::GetFileName($p))
   [IO.File]::Copy($p,$to)
   if((Get-FileHash -LiteralPath $p).Hash -ne (Get-FileHash -LiteralPath $to).Hash){throw 'E_BACKUP_HASH'}
  }
 }
 [IO.File]::WriteAllText($done,[IO.Path]::GetFileName($stage))
}

function Get-BPApprovedNapCat([string]$BaseDir){
 try{
  $p=Join-Path $BaseDir 'napcat-source.json'
  $x=Get-Content -LiteralPath $p -Raw -Encoding UTF8|ConvertFrom-Json -ErrorAction Stop
  if($x.authorized_for_use -isnot [bool] -or -not $x.authorized_for_use -or [string]$x.official_release_tag -notmatch '^v?[0-9][0-9A-Za-z._-]{0,63}$' -or [string]$x.sha256 -notmatch '^[A-Fa-f0-9]{64}$' -or [string]::IsNullOrWhiteSpace($x.authorization_reference)){return $null}
  return $x
 }catch{return $null}
}

function Test-BPCustomInput([string]$Username,[string]$Password){
 return ($Username.Length -ge 1 -and $Username.Length -le 32 -and $Username -ceq $Username.Trim() -and $Username -notmatch '[\x00-\x1F\x7F]' -and $Password.Length -ge 12 -and $Password.Length -le 128 -and $Password -notmatch '[\x00-\x1F\x7F]' -and $Password -cmatch '[A-Z]' -and $Password -cmatch '[a-z]' -and $Password -match '[0-9]')
}

function Get-BPInitialCredential([string]$DataDir){$f=Join-Path $DataDir '.botpilot-initial-credential';if(Test-BPLink $f){return $null};return (Read-BPProtected $f)}
