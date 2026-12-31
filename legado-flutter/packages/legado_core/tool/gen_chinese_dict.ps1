# 重新生成 `lib/src/text/chinese_dict_data.dart` 的内置繁简字典。
#
# 数据源：Maven Central 上的 com.github.liuyueyi:quick-transfer-core（上游 legado
# 的 java.t2s/java.s2t 即基于该库）。下载 jar 后抽取 `tc/t2s.txt`、`tc/s2t.txt`，
# 以 gzip + base64 内嵌为 Dart 常量，运行期首次调用时解压加载，不依赖网络。
param(
    [string]$Version = '0.2.18',
    [string]$OutFile = (Join-Path $PSScriptRoot '..\lib\src\text\chinese_dict_data.dart')
)

$ErrorActionPreference = 'Stop'

$baseUrl = "https://repo1.maven.org/maven2/com/github/liuyueyi/quick-transfer-core/$Version"
$jarName = "quick-transfer-core-$Version.jar"
$workDir = Join-Path ([IO.Path]::GetTempPath()) "legado-chinese-dict-$Version"

New-Item -ItemType Directory -Force -Path $workDir | Out-Null
$jarPath = Join-Path $workDir $jarName
$zipPath = Join-Path $workDir 'quick-transfer-core.zip'

if (-not (Test-Path $jarPath)) {
    Write-Host "下载 $baseUrl/$jarName ..."
    Invoke-WebRequest -Uri "$baseUrl/$jarName" -OutFile $jarPath
}

Copy-Item -Force $jarPath $zipPath
$extractDir = Join-Path $workDir 'extracted'
if (Test-Path $extractDir) { Remove-Item -Recurse -Force $extractDir }
Expand-Archive -Path $zipPath -DestinationPath $extractDir

$t2sBytes = [IO.File]::ReadAllBytes((Join-Path $extractDir 'tc/t2s.txt'))
$s2tBytes = [IO.File]::ReadAllBytes((Join-Path $extractDir 'tc/s2t.txt'))

function Compress-GzipBase64 {
    param([byte[]]$Bytes)

    $ms = [IO.MemoryStream]::new()
    $gz = [IO.Compression.GZipStream]::new(
        $ms,
        [IO.Compression.CompressionLevel]::SmallestSize,
        $true
    )
    try {
        $gz.Write($Bytes, 0, $Bytes.Length)
        $gz.Dispose()
        $gz = $null
        return [Convert]::ToBase64String($ms.ToArray())
    } finally {
        if ($null -ne $gz) { $gz.Dispose() }
        $ms.Dispose()
    }
}

function Format-Base64Literal {
    param([string]$Text, [int]$Width = 96)

    $parts = [Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $Text.Length; $i += $Width) {
        $len = [Math]::Min($Width, $Text.Length - $i)
        $parts.Add("    '$($Text.Substring($i, $len))'")
    }
    return ($parts -join "`n")
}

function Get-Sha256Prefix {
    param([byte[]]$Bytes)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($Bytes)
        return ([Convert]::ToHexString($hash).ToLowerInvariant().Substring(0, 16)) + '…'
    } finally {
        $sha.Dispose()
    }
}

$t2sB64 = Compress-GzipBase64 -Bytes $t2sBytes
$s2tB64 = Compress-GzipBase64 -Bytes $s2tBytes
$t2sGz = [Convert]::FromBase64String($t2sB64)
$s2tGz = [Convert]::FromBase64String($s2tB64)

$content = @"
// 本文件由 ``tool/gen_chinese_dict.ps1`` 生成，请勿手改。
//
// 数据来源：com.github.liuyueyi:quick-transfer-core:$Version
//   $baseUrl/$jarName
//   jar 内资源 tc/t2s.txt（繁→简）、tc/s2t.txt（简→繁），UTF-8 原文
//   https://github.com/liuyueyi/quick-chinese-transfer
// 上游 legado 的 java.t2s/java.s2t 即基于该库；此处以 gzip+base64 内置，
// 运行期首次调用时解压加载，不依赖网络与 file 系统。
//
// 两份字典都是 ``源=目标`` 每行一条：单字与词组混排，按最长前缀匹配。
// 压缩后体积：
//   t2s: $($t2sBytes.Length) B -> $($t2sGz.Length) B（sha256 $(Get-Sha256Prefix -Bytes $t2sBytes)）
//   s2t: $($s2tBytes.Length) B -> $($s2tGz.Length) B（sha256 $(Get-Sha256Prefix -Bytes $s2tBytes)）

part of 'chinese_converter.dart';

/// 繁→简字典（quick-transfer-core tc/t2s.txt）的 gzip+base64 内置数据。
const String chineseT2sGzipBase64 =
$(Format-Base64Literal -Text $t2sB64);

/// 简→繁字典（quick-transfer-core tc/s2t.txt）的 gzip+base64 内置数据。
const String chineseS2tGzipBase64 =
$(Format-Base64Literal -Text $s2tB64);
"@

$resolvedOut = [IO.Path]::GetFullPath($OutFile)
[IO.File]::WriteAllText($resolvedOut, ($content -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
Write-Host "已生成 $resolvedOut（t2s gz $($t2sGz.Length) B, s2t gz $($s2tGz.Length) B）"
