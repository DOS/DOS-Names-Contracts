#!/usr/bin/env bash
set -euo pipefail

# Wrapper for DeployDOSDomainPolicyTestnet.s.sol on canonical DOS Testnet (chainId 3939 / JASJZyVT).
# Dry-run simulation is the default. Pass --broadcast with either --ledger or --account <keystore>.
# Raw PRIVATE_KEY env vars are intentionally not supported.

EXPECTED_RPC_URL="https://test.doschain.com"
EXPECTED_CHAIN_ID="3939"
EXPECTED_GENESIS_HASH="0x36f98b2e8b3084d57efc46622a065c2a96ed51aca86ac229bce998be6b8abd2c"
RETIRED_DEPLOYER="0x99999e454138f6be73e2be82c890bc5765749999"
ZERO_ADDRESS="0x0000000000000000000000000000000000000000"

RPC_URL="${DOS_TESTNET_RPC:-$EXPECTED_RPC_URL}"
OWNER="${DOS_DOMAIN_OWNER:-0x310Bc061214ee89aF5CfB28a6ebF96c5436fa3CD}"
BENEFICIARY="${DOS_DOMAIN_BENEFICIARY:-}"
SIGNER_MODE=""
KEYSTORE_ACCOUNT=""
BROADCAST="0"

if ! command -v cast &>/dev/null || ! command -v forge &>/dev/null; then
  if [[ -d "$HOME/.foundry/bin" ]]; then
    export PATH="$HOME/.foundry/bin:$PATH"
  fi
fi

if ! command -v cast &>/dev/null; then
  echo "Error: cast command not found. Please install Foundry or add it to your PATH." >&2
  exit 1
fi

if ! command -v forge &>/dev/null; then
  echo "Error: forge command not found. Please install Foundry or add it to your PATH." >&2
  exit 1
fi

usage() {
  cat <<'EOF'
Usage: invoke-deploy-dos-domain-policy-testnet.sh [options]

Options:
  --rpc-url <url>        DOS Testnet RPC URL (must be https://test.doschain.com)
  --owner <address>      Policy/registrar owner & broadcaster (default: 0x310Bc... Ledger)
  --beneficiary <addr>   Immutable registrar BENEFICIARY (default: same as --owner)
  --ledger               Sign broadcast with connected Ledger hardware wallet
  --account <name>       Sign broadcast with encrypted Foundry keystore account
  --broadcast            Broadcast transactions (requires --ledger or --account)
  -h, --help             Show this help message
EOF
}

require_value() {
  local flag="$1"
  local count="$2"
  local val="${3:-}"
  if [[ "$count" -lt 2 || -z "$val" ]]; then
    echo "Error: $flag requires a non-empty value" >&2
    exit 1
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rpc-url)
      require_value "$1" "$#" "${2:-}"
      RPC_URL="$2"
      shift 2
      ;;
    --owner)
      require_value "$1" "$#" "${2:-}"
      OWNER="$2"
      shift 2
      ;;
    --beneficiary)
      require_value "$1" "$#" "${2:-}"
      BENEFICIARY="$2"
      shift 2
      ;;
    --ledger)
      if [[ -n "$SIGNER_MODE" ]]; then
        echo "Error: specify either --ledger or --account, not both" >&2
        exit 1
      fi
      SIGNER_MODE="ledger"
      shift
      ;;
    --account)
      if [[ -n "$SIGNER_MODE" ]]; then
        echo "Error: specify either --ledger or --account, not both" >&2
        exit 1
      fi
      require_value "$1" "$#" "${2:-}"
      SIGNER_MODE="account"
      KEYSTORE_ACCOUNT="$2"
      shift 2
      ;;
    --broadcast)
      BROADCAST="1"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

assert_safe_address() {
  local label="$1"
  local value="$2"
  if [[ ! "$value" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
    echo "Error: $label must be a 20-byte hex address" >&2
    exit 1
  fi
  local lower
  lower="$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')"
  if [[ "$lower" == "$ZERO_ADDRESS" ]]; then
    echo "Error: $label must not be the zero address" >&2
    exit 1
  fi
  if [[ "$lower" == "$RETIRED_DEPLOYER" ]]; then
    echo "Error: $label must not be the retired compromised deployer ($RETIRED_DEPLOYER)" >&2
    exit 1
  fi
}

RPC_URL_TRIMMED="${RPC_URL%/}"
if [[ "$RPC_URL_TRIMMED" != "$EXPECTED_RPC_URL" ]]; then
  echo "Error: RPC URL must be $EXPECTED_RPC_URL (got $RPC_URL)" >&2
  exit 1
fi

for var in DOS_DOMAIN_VOUCHER_SIGNER DOS_DOMAIN_REGISTRY DOS_DOMAIN_PRICE_ORACLE DOS_DOMAIN_LEGACY_REGISTRAR; do
  if [[ -z "${!var:-}" ]]; then
    echo "Error: $var is required" >&2
    exit 1
  fi
done

if [[ -z "$BENEFICIARY" ]]; then
  BENEFICIARY="$OWNER"
fi

assert_safe_address "DOS_DOMAIN_OWNER" "$OWNER"
assert_safe_address "DOS_DOMAIN_BENEFICIARY" "$BENEFICIARY"
assert_safe_address "DOS_DOMAIN_VOUCHER_SIGNER" "$DOS_DOMAIN_VOUCHER_SIGNER"

if [[ "$BROADCAST" == "1" && -z "$SIGNER_MODE" ]]; then
  echo "Error: --broadcast requires either --ledger or --account <keystore>" >&2
  exit 1
fi

export DOS_DOMAIN_OWNER="$OWNER"
export DOS_DOMAIN_BENEFICIARY="$BENEFICIARY"

CHAIN_ID="$(cast chain-id --rpc-url "$RPC_URL_TRIMMED" | tr -d '[:space:]')"
if [[ "$CHAIN_ID" != "$EXPECTED_CHAIN_ID" ]]; then
  echo "Error: RPC chain ID $CHAIN_ID does not match DOS Testnet ($EXPECTED_CHAIN_ID)" >&2
  exit 1
fi

GENESIS_HASH="$(cast block 0 --rpc-url "$RPC_URL_TRIMMED" -f hash | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
if [[ "$GENESIS_HASH" != "$EXPECTED_GENESIS_HASH" ]]; then
  echo "Error: RPC genesis hash $GENESIS_HASH does not match canonical JASJ Testnet ($EXPECTED_GENESIS_HASH)" >&2
  exit 1
fi

# 1 DOS = 10^18 wei (19 digits, no leading zeros from `cast balance`).
BALANCE_WEI="$(cast balance "$OWNER" --rpc-url "$RPC_URL_TRIMMED" | awk '{print $1}' | tr -d '[:space:]')"
if [[ ! "$BALANCE_WEI" =~ ^[0-9]+$ || ${#BALANCE_WEI} -lt 19 ]]; then
  echo "Error: owner balance ($BALANCE_WEI wei) is below the 1 DOS deployment floor" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTRACTS_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

pushd "$CONTRACTS_ROOT" >/dev/null
trap 'popd >/dev/null' EXIT

forge script "script/foundry/DeployDOSDomainPolicyTestnet.s.sol:DeployDOSDomainPolicyTestnet" \
  --rpc-url "$RPC_URL_TRIMMED" \
  --sender "$OWNER" \
  --slow

if [[ "$BROADCAST" != "1" ]]; then
  echo "DOS_TESTNET_DOMAIN_POLICY_SIMULATION_OK"
  exit 0
fi

OWNER_LOWER="$(printf '%s' "$OWNER" | tr '[:upper:]' '[:lower:]')"
SIGNER_ARGS=(--sender "$OWNER")
if [[ "$SIGNER_MODE" == "ledger" ]]; then
  SIGNER_ADDR="$(cast wallet address --ledger | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
  SIGNER_ARGS+=(--ledger)
else
  SIGNER_ADDR="$(cast wallet address --account "$KEYSTORE_ACCOUNT" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
  SIGNER_ARGS+=(--account "$KEYSTORE_ACCOUNT")
fi

if [[ "$SIGNER_ADDR" != "$OWNER_LOWER" ]]; then
  echo "Error: signer address ($SIGNER_ADDR) does not match --owner ($OWNER_LOWER)" >&2
  exit 1
fi

forge script "script/foundry/DeployDOSDomainPolicyTestnet.s.sol:DeployDOSDomainPolicyTestnet" \
  --rpc-url "$RPC_URL_TRIMMED" \
  "${SIGNER_ARGS[@]}" \
  --broadcast \
  --slow

echo "DOS_TESTNET_DOMAIN_POLICY_BROADCAST_OK"
