#requires -Version 7.0
# 跨端契约校验脚本：按 Scope 运行 backend、android、ops 三端契约样例测试。
param([ValidateSet('all', 'backend', 'android', 'ops')][string]$Scope = 'all')

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path

function Invoke-Check([string]$Directory, [string]$Command, [string[]]$Arguments, [string]$FailureMessage) {
    Push-Location (Join-Path $root $Directory)
    try {
        & $Command @Arguments
        if ($LASTEXITCODE -ne 0) { throw $FailureMessage }
    }
    finally { Pop-Location }
}

if ($Scope -in @('all', 'backend')) {
    Invoke-Check 'backend' 'go' @('test', './internal/repository', './internal/service/ai', '-run', '^Test(UserDataContract|OnlineSyncRejectsStaleSnapshotAtomically|ProgressDoesNotProbe)$') 'Go 契约检查失败'
}

if ($Scope -in @('all', 'android')) {
    Invoke-Check 'android' 'flutter' @('test', '--no-pub', 'test/user_data_contract_test.dart') 'Android 契约检查失败'
}

if ($Scope -in @('all', 'ops')) {
    Invoke-Check '.' 'node' @('--test', 'ops/tests/contracts.mjs') 'Ops 契约检查失败'
}
