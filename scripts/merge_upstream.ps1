# 通过 Git Bash 执行 scripts/merge_upstream.sh，同步上游并固定锁定路径。
# 用法：pwsh ./scripts/merge_upstream.ps1 [upstream-ref]（默认 upstream/main）
param(
    [string]$Upstream = 'upstream/main'
)

$ErrorActionPreference = 'Stop'
# git merge 的冲突提示走 stderr，不应被 PowerShell 当成致命错误中断。
$PSNativeCommandUseErrorActionPreference = $false

$RepoRoot = Split-Path -Parent $PSScriptRoot
$ShellScript = ((Join-Path $RepoRoot 'scripts/merge_upstream.sh') -replace '\\', '/')
if (-not (Test-Path -LiteralPath $ShellScript -PathType Leaf)) {
    throw "未找到 $ShellScript"
}

# 优先使用 Git for Windows 自带的 bash.exe，避免误用 WSL/MSYS2 的 bash。
$bashCandidates = @()
if ($env:ProgramFiles) { $bashCandidates += Join-Path $env:ProgramFiles 'Git\bin\bash.exe' }
if (${env:ProgramFiles(x86)}) { $bashCandidates += Join-Path ${env:ProgramFiles(x86)} 'Git\bin\bash.exe' }
if ($env:LOCALAPPDATA) { $bashCandidates += Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe' }

$bashExe = $bashCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
if (-not $bashExe) {
    $cmd = Get-Command bash -CommandType Application -ErrorAction SilentlyContinue
    if ($cmd) { $bashExe = $cmd.Source }
    else { throw '未找到 Git Bash（bash.exe），请先安装 Git for Windows 或把 bash.exe 加入 PATH。' }
}

Push-Location $RepoRoot
try {
    & $bashExe $ShellScript $Upstream
    $code = $LASTEXITCODE
}
finally {
    Pop-Location
}
exit $code
