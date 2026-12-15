# Nova 星语输入法 Windows 更新脚本。
#
# Nova 本身不联网。这个脚本由你自己（或你的 agent）运行，用来检查、下载、安装新版本。
# 它只访问 GitHub：
#   https://api.github.com/repos/nova-ime/nova-windows/releases/latest   读最新版本号和下载地址
#   https://api.github.com/repos/nova-ime/nova-windows/releases          （只在 -Beta 时）读最近的版本列表
#   https://github.com/nova-ime/nova-windows/releases/download/...       下载安装包和 SHA256SUMS
#   （GitHub 会把下载跳转到 release-assets.githubusercontent.com 或 objects.githubusercontent.com）
# 不发送任何统计信息，不读你的词库和设置。
#
# 注意：Windows 安装包没有代码签名，脚本只能核对 SHA-256。SHA-256 和安装包来自同一个 Release，
# 能发现下载损坏或被中途篡改，但如果 GitHub 上的 Release 本身被替换，这个校验挡不住。
#
# 用法（PowerShell 5.1 或 7）：
#   .\nova-update.ps1 [check]      只检查。已是最新退出码 0，有新版本退出码 10，出错退出码 1
#   .\nova-update.ps1 download     有新版本就下载到「下载」文件夹，并校验 SHA-256
#   .\nova-update.ps1 install      download 之后运行安装程序（会弹出 UAC）
#   -Json    在标准输出打印一行 JSON，方便 agent 读
#   -Force   已是最新也照样下载、安装（用于重装）
#   -Silent  install 时静默安装（安装程序的 /S，沿用上次选的输入方式）
#   -Beta    也考虑测试版（GitHub 上标成 prerelease 的版本），在全部版本里取版本号最高的那个。
#            不加时只看正式版，行为和以前一样
param(
  [ValidateSet('check', 'download', 'install')][string]$Command = 'check',
  [switch]$Json, [switch]$Force, [switch]$Silent, [switch]$Beta
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo = 'nova-ime/nova-windows'
$Dest = if ($env:NOVA_UPDATE_DIR) { $env:NOVA_UPDATE_DIR } else { Join-Path $env:USERPROFILE 'Downloads' }
$state = [ordered]@{ status = ''; installed = ''; latest = ''; url = ''; file = '' }

function Say($msg) { if (-not $Json) { Write-Host $msg } }
function Emit($status, $file = '') {
  $state.status = $status; $state.file = $file
  if ($Json) { $state | ConvertTo-Json -Compress | Write-Output }
}
function Fail($msg) {
  if ($Json) { [ordered]@{ status = 'error'; message = $msg } | ConvertTo-Json -Compress | Write-Output }
  else { Write-Host "错误：$msg" -ForegroundColor Red }
  exit 1
}
# 版本号：数字.数字… 后面可以跟 -alpha.N、-beta.N、-rc.N（测试版）。
# Compare-Ver a b 返回 -1 / 0 / 1。先逐段比数字（少的段当 0）；数字一样时
# alpha < beta < rc < 正式版，再比序号：1.1.0-beta.2 < 1.1.0-rc.1 < 1.1.0 < 1.1.0.1。
# 和 nova-update.sh、Nova 里的版本比较一样。
function Split-Ver($s) {
  $s = $s -replace '^v', ''
  $core, $pre = $s -split '-', 2
  $nums = @($core -split '\.' | ForEach-Object { [long]$_ })
  $rank = 3; $n = 0
  if ($pre) {
    if ($pre -match '^(alpha|beta|rc)\.?(\d*)$') {
      $rank = @{ alpha = 0; beta = 1; rc = 2 }[$Matches[1]]
      if ($Matches[2]) { $n = [long]$Matches[2] }
    }
  }
  return @{ nums = $nums; rank = $rank; n = $n }
}
function Compare-Ver($a, $b) {
  $x = Split-Ver $a; $y = Split-Ver $b
  $len = [Math]::Max($x.nums.Count, $y.nums.Count)
  for ($i = 0; $i -lt $len; $i++) {
    $p = if ($i -lt $x.nums.Count) { $x.nums[$i] } else { 0 }
    $q = if ($i -lt $y.nums.Count) { $y.nums[$i] } else { 0 }
    if ($p -ne $q) { return [Math]::Sign($p - $q) }
  }
  if ($x.rank -ne $y.rank) { return [Math]::Sign($x.rank - $y.rank) }
  return [Math]::Sign($x.n - $y.n)
}

# 已安装的版本：安装程序写在卸载信息里，32 位和 64 位注册表视图都查。
foreach ($key in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Nova',
                 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Nova') {
  $v = (Get-ItemProperty -Path $key -Name DisplayVersion -ErrorAction SilentlyContinue).DisplayVersion
  if ($v) { $state.installed = $v; break }
}

$VerPattern = '^v?\d+(\.\d+)*(-(alpha|beta|rc)\.?\d*)?$'
$Headers = @{ Accept = 'application/vnd.github+json'; 'User-Agent' = 'nova-update' }
if ($Beta) {
  # 在最近的版本里取号码最高的（按 Compare-Ver）：1.1.0-beta.3 之后出了 1.1.0 就拿 1.1.0。
  try {
    $all = Invoke-RestMethod -UseBasicParsing -Headers $Headers -Uri "https://api.github.com/repos/$Repo/releases?per_page=30"
  } catch { Fail "读不到 GitHub 上的版本列表：$($_.Exception.Message)" }
  $rel = $null
  foreach ($r in @($all)) {
    $t = $r.tag_name -replace '^v', ''
    if ($r.draft -or $t -notmatch $VerPattern) { continue }
    if (-not $rel -or (Compare-Ver $t $rel.tag_name) -gt 0) { $rel = $r }
  }
  if (-not $rel) { Fail 'GitHub 上没有可用的版本' }
} else {
  try {
    $rel = Invoke-RestMethod -UseBasicParsing -Headers $Headers -Uri "https://api.github.com/repos/$Repo/releases/latest"
  } catch { Fail "读不到 GitHub 上的最新版本：$($_.Exception.Message)" }
}
$state.latest = $rel.tag_name -replace '^v', ''
$state.url = $rel.html_url
if (-not $state.latest) { Fail 'GitHub 返回的数据里没有版本号' }
if ($state.latest -notmatch $VerPattern) { Fail "看不懂的版本号：$($state.latest)" }
if ($state.installed -and $state.installed -notmatch $VerPattern) { $state.installed = '' }
$channel = if ($rel.prerelease) { '测试版' } else { '正式版' }

$exe = $rel.assets | Where-Object { $_.name -like 'Nova-*-installer.exe' } | Select-Object -First 1
$sums = $rel.assets | Where-Object { $_.name -eq 'SHA256SUMS' } | Select-Object -First 1

if ($state.installed) { Say "已安装：$($state.installed)  最新：$($state.latest)（$channel）" }
else { Say "本机没有安装 Nova。最新版本：$($state.latest)" }

if ($state.installed -and -not $Force -and (Compare-Ver $state.latest $state.installed) -le 0) {
  Say '已是最新版本。'; Emit 'up-to-date'; exit 0
}
if ($Command -eq 'check') { Say "有新版本：$($state.url)"; Emit 'update-available'; exit 10 }

# ---- 下载并校验 ----
if (-not $exe) { Fail '这个版本没有安装程序' }
if (-not $exe.browser_download_url.StartsWith("https://github.com/$Repo/releases/download/")) {
  Fail "下载地址不是 $Repo 的 Release：$($exe.browser_download_url)"
}
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("nova-update-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
  $file = Join-Path $tmp $exe.name
  Say "下载 $($exe.name) ..."
  # 用 WebClient 下载：PowerShell 5.1 的 Invoke-WebRequest 下大文件极慢。
  $wc = New-Object Net.WebClient
  $wc.Headers.Add('User-Agent', 'nova-update')
  try { $wc.DownloadFile($exe.browser_download_url, $file) } catch { Fail "下载失败：$($_.Exception.Message)" } finally { $wc.Dispose() }

  # SHA-256：优先用 Release 里的 SHA256SUMS 文件；没有的话，从 Release 说明里找唯一的校验值。
  $want = ''
  if ($sums) {
    $text = (Invoke-WebRequest -UseBasicParsing -Uri $sums.browser_download_url).Content
    if ($text -is [byte[]]) { $text = [Text.Encoding]::UTF8.GetString($text) }
    foreach ($line in $text -split "`n") {
      $f = $line.Trim() -split '\s+', 2
      if ($f.Count -eq 2 -and $f[1].TrimStart('*') -eq $exe.name) { $want = $f[0].ToLower() }
    }
  } else {
    $found = @([regex]::Matches($rel.body, '\b[0-9a-f]{64}\b') | ForEach-Object { $_.Value } | Sort-Object -Unique)
    if ($found.Count -eq 1) { $want = $found[0] }
  }
  if (-not $want) { Fail "找不到 $($exe.name) 的 SHA-256" }
  $got = (Get-FileHash -Algorithm SHA256 -Path $file).Hash.ToLower()
  if ($got -ne $want) { Fail "SHA-256 不符：应为 $want，实际 $got" }
  Say 'SHA-256 一致。'

  New-Item -ItemType Directory -Force -Path $Dest | Out-Null
  $out = Join-Path $Dest $exe.name
  Move-Item -Force -Path $file -Destination $out
  Say "已保存：$out"
} finally { Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $tmp }

if ($Command -eq 'download') { Emit 'downloaded' $out; exit 0 }

# ---- 安装 ----
$instArgs = @(); if ($Silent) { $instArgs += '/S' }
Say '运行安装程序（会弹出 UAC）...'
try {
  $p = if ($instArgs.Count) { Start-Process -FilePath $out -ArgumentList $instArgs -Verb RunAs -Wait -PassThru }
       else { Start-Process -FilePath $out -Verb RunAs -Wait -PassThru }
} catch { Fail "安装程序没有运行：$($_.Exception.Message)" }
if ($p.ExitCode -ne 0) { Fail "安装程序退出码 $($p.ExitCode)" }
Say '安装完成。如果输入法没有切到新版本，注销并重新登录一次。'
Emit 'installed' $out
