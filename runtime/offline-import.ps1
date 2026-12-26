# Automatic import of a user-prepared complete pinned asset cache.
# No downloads, execution, or redistribution. Only copies fixed SHA256-verified filenames.
param([Parameter(Mandatory=$true)][string]$Base,[string]$CacheSource='')
$ErrorActionPreference='Stop'
function Check-Artifact($Path,$Item){
 try{return ((Test-Path -LiteralPath $Path -PathType Leaf) -and (Get-Item -LiteralPath $Path).Length -eq [long]$Item.size -and (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ieq $Item.sha256)}catch{return $false}
}
try{
 $baseRoot=[IO.Path]::GetFullPath($Base)
 $dest=Join-Path $baseRoot 'components'
 $manifest=New-Object System.Collections.Generic.List[object]
 $manifest.Add(@{filename='uv-x86_64-pc-windows-msvc.zip';size=16144625;sha256='36f0b1614657755db8782842a627bc56f293a6275cfc5d14fa2d62b215646a55';kind='base'})
 $manifest.Add(@{filename='cpython-3.12.16+20261211-x86_64-pc-windows-msvc-install_only_stripped.tar.gz';size=22405108;sha256='7e10570ab4d0c7b21560f86ddf8b2214f4192a9ec4428c57b8250adab68755cd';kind='base'})
 $manifest.Add(@{filename='astrbot-4.30.3-py3-none-any.whl';size=9763826;sha256='d0a5e7e9c6cc769e709f6977d5856e890b345b4ed5e0939a4b5f3f6b8c9844ac';kind='base'})
 $seen=@{}
 foreach($catalog in @('windows-artifact-catalog.json','build-tools-catalog.json')){
  foreach($item in (Get-Content -LiteralPath (Join-Path $baseRoot $catalog) -Raw -Encoding UTF8|ConvertFrom-Json)){
   if($item.filename -notmatch '^[A-Za-z0-9._+!-]+$' -or $item.sha256 -notmatch '^[0-9A-Fa-f]{64}$'){exit 2}
   if($seen.ContainsKey($item.filename)){
    if($seen[$item.filename] -ne $item.sha256){exit 2};continue
   }
   $seen[$item.filename]=$item.sha256
   $manifest.Add(@{filename=$item.filename;size=$item.size;sha256=$item.sha256;kind='wheelhouse'})
  }
 }
 if($manifest.Count -ne 159){exit 2}
 function ItemPath($root,$item){if($item.kind -eq 'wheelhouse'){return Join-Path (Join-Path $root 'wheelhouse') $item.filename};return Join-Path $root $item.filename}
 function Test-Complete($root){foreach($item in $manifest){if(-not (Check-Artifact (ItemPath $root $item) $item)){return $false}};return $true}
 if(Test-Complete $dest){Write-Host '已检测完整固定离线组件，全部 159 项哈希通过，不联网。';exit 0}
 $sources=@()
 if($CacheSource){$sources+=@([IO.Path]::GetFullPath($CacheSource))}
 else{
  $parent=[IO.Directory]::GetParent($baseRoot).FullName
  $grand=Split-Path -Parent $parent
  $sources+=@(Join-Path (Join-Path $grand '离线缓存准备工具') 'components')
  $sources+=@(Join-Path (Join-Path $parent '离线缓存准备工具') 'components')
  $sources+=@(Join-Path (Join-Path $baseRoot 'offline-cache') 'components')
 }
 foreach($source in $sources){
  if(-not (Test-Path -LiteralPath $source -PathType Container)){continue}
  if(-not (Test-Complete $source)){Write-Host '发现离线缓存但部分组件不完整或校验失败，保留原文件，不使用未知组件。';continue}
  [IO.Directory]::CreateDirectory($dest)|Out-Null;[IO.Directory]::CreateDirectory((Join-Path $dest 'wheelhouse'))|Out-Null
  $count=0
  foreach($item in $manifest){
   $target=ItemPath $dest $item
   if(-not (Check-Artifact $target $item)){
    $tmp=$target+'.bp-import-'+[Guid]::NewGuid().ToString('N')+'.tmp'
    try{
     [IO.File]::Copy((ItemPath $source $item),$tmp,$false)
     if(-not (Check-Artifact $tmp $item)){throw 'CACHE_CHANGED'}
     if([IO.File]::Exists($target)){[IO.File]::Replace($tmp,$target,[NullString]::Value)}else{[IO.File]::Move($tmp,$target)}
    }finally{if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)}}
   }
   $count++;if($count%20 -eq 0){Write-Host ('离线组件 '+$count+'/159 已核验')}
  }
  if(Test-Complete $dest){Write-Host '已自动导入本人准备的完整离线缓存，159 项校验通过，不联网。';exit 0}
 }
 exit 3
}catch{Write-Host '离线缓存准备未完成，原文件已保留；按固定官方和国内 PyPI 源重试。';exit 3}
