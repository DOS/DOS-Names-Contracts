[CmdletBinding()]
param(
    [string]$RpcUrl = "https://main.doschain.com",
    [string]$Sender = $(if ($env:OWNER) { $env:OWNER } else { "0x310Bc061214ee89aF5CfB28a6ebF96c5436fa3CD" }),
    [string]$Owner = $(if ($env:OWNER) { $env:OWNER } else { "0x310Bc061214ee89aF5CfB28a6ebF96c5436fa3CD" }),
    [string]$Beneficiary = $(if ($env:BENEFICIARY) { $env:BENEFICIARY } else { "" }),
    [string]$Account = "",
    [switch]$Ledger,
    [switch]$Broadcast
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$expectedRpcUrl = "https://main.doschain.com"
$expectedChainId = 7979
$expectedGenesisHash = "0x3b5fbd6089c79e21843f16384316ad75de4951f8bb2d0f26e3ce12e984e2e82b"
$retiredDeployer = "0x99999e454138f6be73e2be82c890bc5765749999"
$zeroAddress = "0x0000000000000000000000000000000000000000"
$expectedOwner = "0x310bc061214ee89af5cfb28a6ebf96c5436fa3cd"
$expectedPaymentToken = "0x1111111111111111111111111111111111111111"
$minimumBalanceWei = [System.Numerics.BigInteger]::Parse("1000000000000000000")

function Resolve-FoundryCommand {
    param([Parameter(Mandatory)][string]$Name)

    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($null -ne $command) {
        return $command.Source
    }

    $bundled = Join-Path $env:USERPROFILE ".foundry\bin\$Name.exe"
    if (Test-Path -LiteralPath $bundled) {
        return $bundled
    }

    throw "$Name was not found in PATH or the Foundry installation directory"
}

function Assert-SafeAddress {
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$Value
    )

    $trimmed = $Value.Trim()
    if ($trimmed -notmatch "^0x[0-9a-fA-F]{40}$") {
        throw "$Label must be a 20-byte hexadecimal address"
    }
    $lower = $trimmed.ToLowerInvariant()
    if ($lower -eq $zeroAddress) {
        throw "$Label must not be the zero address"
    }
    if ($lower -eq $retiredDeployer) {
        throw "$Label must not be the retired compromised deployer ($retiredDeployer)"
    }
    return $trimmed
}

$rpcUrlTrimmed = $RpcUrl.TrimEnd("/")
if ($rpcUrlTrimmed -ne $expectedRpcUrl) {
    throw "RPC URL must be $expectedRpcUrl"
}

$resolvedSender = Assert-SafeAddress -Label "Sender" -Value $Sender
$resolvedOwner = Assert-SafeAddress -Label "Owner" -Value $Owner
$resolvedBeneficiary = if ([string]::IsNullOrWhiteSpace($Beneficiary)) {
    $resolvedOwner
} else {
    Assert-SafeAddress -Label "Beneficiary" -Value $Beneficiary
}

if ($resolvedOwner.ToLowerInvariant() -ne $expectedOwner) {
    throw "OWNER does not match the canonical DOS Names owner"
}
if ($resolvedBeneficiary.ToLowerInvariant() -ne $expectedOwner) {
    throw "BENEFICIARY does not match the canonical DOS Names beneficiary"
}

if ($Broadcast -and (-not $Ledger) -and [string]::IsNullOrWhiteSpace($Account)) {
    throw "Specify -Ledger or -Account <keystore> when using -Broadcast (raw PRIVATE_KEY is not supported)"
}
if ($Ledger -and (-not [string]::IsNullOrWhiteSpace($Account))) {
    throw "Specify either -Ledger or -Account, not both"
}

$cast = Resolve-FoundryCommand -Name "cast"
$forge = Resolve-FoundryCommand -Name "forge"

$chainId = [int]((& $cast chain-id --rpc-url $rpcUrlTrimmed).Trim())
if ($LASTEXITCODE -ne 0 -or $chainId -ne $expectedChainId) {
    throw "RPC chain ID does not match DOS Mainnet"
}

$genesis = (& $cast block 0 --rpc-url $rpcUrlTrimmed --json | ConvertFrom-Json).hash.ToLowerInvariant()
if ($LASTEXITCODE -ne 0 -or $genesis -ne $expectedGenesisHash) {
    throw "RPC genesis hash does not match DOS Mainnet"
}

$paymentTokenCode = (& $cast code $expectedPaymentToken --rpc-url $rpcUrlTrimmed).Trim()
if ($LASTEXITCODE -ne 0 -or $paymentTokenCode -eq "0x" -or $paymentTokenCode -eq "0x0") {
    throw "Canonical WDOS has no Mainnet bytecode"
}
$paymentTokenDecimals = [int]((& $cast call $expectedPaymentToken "decimals()(uint8)" --rpc-url $rpcUrlTrimmed).Trim())
if ($LASTEXITCODE -ne 0 -or $paymentTokenDecimals -ne 18) {
    throw "Canonical WDOS must use 18 decimals"
}

$balanceOutput = & $cast balance $resolvedSender --rpc-url $rpcUrlTrimmed
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($balanceOutput)) {
    throw "Unable to read the broadcaster balance"
}
$balance = [System.Numerics.BigInteger]::Parse($balanceOutput.Trim())
if ($balance -lt $minimumBalanceWei) {
    throw "Broadcaster balance is below the 1 DOS deployment floor"
}

$previousOwnerEnv = $env:OWNER
$previousBeneficiaryEnv = $env:BENEFICIARY
$env:OWNER = $resolvedOwner
$env:BENEFICIARY = $resolvedBeneficiary

$contractsRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..")
Push-Location $contractsRoot
try {
    & $forge script "script/foundry/DeployDOSMainnet.s.sol:DeployDOSMainnet" `
        --rpc-url $rpcUrlTrimmed `
        --sender $resolvedSender `
        --slow
    if ($LASTEXITCODE -ne 0) {
        throw "Foundry simulation failed"
    }

    if (-not $Broadcast) {
        Write-Output "DOS_MAINNET_ENSV2_SIMULATION_OK"
        return
    }

    $signerArgs = @("--sender", $resolvedSender)
    if ($Ledger) {
        $signerAddress = (& $cast wallet address --ledger).Trim().ToLowerInvariant()
        if ($LASTEXITCODE -ne 0) {
            throw "Unable to read Ledger wallet address"
        }
        $signerArgs += "--ledger"
    } else {
        $signerAddress = (& $cast wallet address --account $Account).Trim().ToLowerInvariant()
        if ($LASTEXITCODE -ne 0) {
            throw "Unable to read Foundry keystore account address"
        }
        $signerArgs += @("--account", $Account)
    }

    if ($signerAddress -ne $resolvedSender.ToLowerInvariant()) {
        throw "Signer address ($signerAddress) does not match Sender ($($resolvedSender.ToLowerInvariant()))"
    }

    & $forge script "script/foundry/DeployDOSMainnet.s.sol:DeployDOSMainnet" `
        --rpc-url $rpcUrlTrimmed `
        @signerArgs `
        --broadcast `
        --slow
    if ($LASTEXITCODE -ne 0) {
        throw "Foundry broadcast failed"
    }
    Write-Output "DOS_MAINNET_ENSV2_BROADCAST_OK"
}
finally {
    Pop-Location
    if ($null -eq $previousOwnerEnv) {
        Remove-Item Env:OWNER -ErrorAction SilentlyContinue
    } else {
        $env:OWNER = $previousOwnerEnv
    }
    if ($null -eq $previousBeneficiaryEnv) {
        Remove-Item Env:BENEFICIARY -ErrorAction SilentlyContinue
    } else {
        $env:BENEFICIARY = $previousBeneficiaryEnv
    }
}
