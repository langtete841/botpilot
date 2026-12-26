# Read-only port status, not account health
function Port-Open($p){
 $c=New-Object Net.Sockets.TcpClient
 try{$t=$c.ConnectAsync('127.0.0.1',[int]$p);return ($t.Wait(500) -and $c.Connected)}catch{return $false}finally{$c.Dispose()}
}
foreach($p in @(6185,6099,6199)){Write-Host ('端口 {0}: {1}' -f $p,$(if(Port-Open $p){'有响应'}else{'未响应'}))}
$log=Join-Path $PSScriptRoot 'startup.log'
if(Test-Path -LiteralPath $log){Write-Host ('启动日志更新：'+(Get-Item -LiteralPath $log).LastWriteTime)}
Write-Host '仅检查端口，不证明账号已登录或消息已回复。'
try{Read-Host '按回车关闭'|Out-Null}catch{}
