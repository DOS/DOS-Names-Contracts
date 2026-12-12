[CmdletBinding()]
param(
    [string]$RpcUrl = "https://test.doschain.com",
    [string]$Owner = $(if ($env:DOS_DOMAIN_OWNER) { $env:DOS_DOMAIN_OWNER } else { "0x310Bc061214ee89aF5CfB28a6ebF96c5436fa3CD" }),
    [string]$Beneficiary = $(if ($env:DOS_DOMAIN_BENEFICIARY) { $env:DOS_DOMAIN_BENEFICIARY } else { "" }),
    [string]$Account = "",
    [switch]$Ledger,
    [switch]$Broadcast
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$expectedRpcUrl = "https://test.doschain.com"
$expectedChainId = 3939
$expectedGenesisHash = "0x36f98b2e8b3084d57efc46622a065c2a96ed51aca86ac229bce998be6b8abd2c"
$retiredDeployer = "0x99999e454138f6be73e2be82c890bc5765749999"
$zeroAddress = "0x0000000000000000000000000000000000000000"
$minimumBalanceWei = [System.Numerics.BigInteger]::Parse("1000000000000000000")
$requiredEnvironmentVariables = @(
    "DOS_DOMAIN_VOUCHER_SIGNER",
    "DOS_DOMAIN_REGISTRY",
    "DOS_DOMAIN_PRICE_ORACLE",
    "DOS_DOMAIN_LEGACY_REGISTRAR"
)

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

foreach ($name in $requiredEnvironmentVariables) {
    $environmentItem = Get-Item -Path "Env:$name" -ErrorAction SilentlyContinue
    if ($null -eq $environmentItem -or [string]::IsNullOrWhiteSpace($environmentItem.Value)) {
        throw "$name is required"
    }
}

$resolvedOwner = Assert-SafeAddress -Label "Owner" -Value $Owner
$resolvedBeneficiary = if ([string]::IsNullOrWhiteSpace($Beneficiary)) {
    $resolvedOwner
} else {
    Assert-SafeAddress -Label "Beneficiary" -Value $Beneficiary
}
[void](Assert-SafeAddress -Label "DOS_DOMAIN_VOUCHER_SIGNER" -Value $env:DOS_DOMAIN_VOUCHER_SIGNER)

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
    throw "RPC chain ID does not match DOS Testnet"
}

$genesis = (& $cast block 0 --rpc-url $rpcUrlTrimmed --json | ConvertFrom-Json).hash.ToLowerInvariant()
if ($LASTEXITCODE -ne 0 -or $genesis -ne $expectedGenesisHash) {
    throw "RPC genesis hash does not match DOS Testnet"
}

$balanceOutput = & $cast balance $resolvedOwner --rpc-url $rpcUrlTrimmed
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($balanceOutput)) {
    throw "Unable to read the owner balance"
}
$balance = [System.Numerics.BigInteger]::Parse($balanceOutput.Trim())
if ($balance -lt $minimumBalanceWei) {
    throw "Owner balance is below the 1 DOS deployment floor"
}

$previousOwnerEnv = $env:DOS_DOMAIN_OWNER
$previousBeneficiaryEnv = $env:DOS_DOMAIN_BENEFICIARY
$env:DOS_DOMAIN_OWNER = $resolvedOwner
$env:DOS_DOMAIN_BENEFICIARY = $resolvedBeneficiary

$contractsRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..")
Push-Location $contractsRoot
try {
    & $forge script "script/foundry/DeployDOSDomainPolicyTestnet.s.sol:DeployDOSDomainPolicyTestnet" `
        --rpc-url $rpcUrlTrimmed `
        --sender $resolvedOwner `
        --slow
    if ($LASTEXITCODE -ne 0) {
        throw "Foundry simulation failed"
    }

    if (-not $Broadcast) {
        Write-Output "DOS_TESTNET_DOMAIN_POLICY_SIMULATION_OK"
        return
    }

    $signerArgs = @("--sender", $resolvedOwner)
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

    if ($signerAddress -ne $resolvedOwner.ToLowerInvariant()) {
        throw "Signer address ($signerAddress) does not match Owner ($($resolvedOwner.ToLowerInvariant()))"
    }

    & $forge script "script/foundry/DeployDOSDomainPolicyTestnet.s.sol:DeployDOSDomainPolicyTestnet" `
        --rpc-url $rpcUrlTrimmed `
        @signerArgs `
        --broadcast `
        --slow
    if ($LASTEXITCODE -ne 0) {
        throw "Foundry broadcast failed"
    }
    Write-Output "DOS_TESTNET_DOMAIN_POLICY_BROADCAST_OK"
}
finally {
    Pop-Location
    if ($null -eq $previousOwnerEnv) {
        Remove-Item Env:DOS_DOMAIN_OWNER -ErrorAction SilentlyContinue
    } else {
        $env:DOS_DOMAIN_OWNER = $previousOwnerEnv
    }
    if ($null -eq $previousBeneficiaryEnv) {
        Remove-Item Env:DOS_DOMAIN_BENEFICIARY -ErrorAction SilentlyContinue
    } else {
        $env:DOS_DOMAIN_BENEFICIARY = $previousBeneficiaryEnv
    }
}
