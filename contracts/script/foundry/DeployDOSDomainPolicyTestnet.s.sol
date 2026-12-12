// SPDX-License-Identifier: MIT
pragma solidity >=0.8.20;

import {Script} from "forge-std/Script.sol";

import {DosDomainPolicy} from "~src/registrar/DosDomainPolicy.sol";
import {DOSPolicyRegistrar} from "~src/registrar/DOSPolicyRegistrar.sol";
import {StandardRentPriceOracle} from "~src/registrar/StandardRentPriceOracle.sol";
import {RegistryRolesLib} from "~src/registry/libraries/RegistryRolesLib.sol";
import {PermissionedRegistry} from "~src/registry/PermissionedRegistry.sol";

/// @title Deploy DOS ID Domain Policy on DOS Testnet
/// @notice Deploys a fresh DosDomainPolicy + DOSPolicyRegistrar pair and rotates registrar roles
///         away from the legacy registrar.
/// @dev Required env: DOS_DOMAIN_VOUCHER_SIGNER, DOS_DOMAIN_REGISTRY, DOS_DOMAIN_PRICE_ORACLE,
///      and DOS_DOMAIN_LEGACY_REGISTRAR.
///      Optional env: DOS_DOMAIN_OWNER (defaults to CANONICAL_LEDGER_ADMIN),
///      DOS_DOMAIN_BENEFICIARY (defaults to DOS_DOMAIN_OWNER),
///      DOS_DOMAIN_MINIMUM_SCORE (defaults to 20), and DOS_DOMAIN_DEFAULT_RESOLVER (defaults to 0).
///      Broadcasts using Foundry's signer flags (--ledger --sender <owner> or
///      --account <keystore> --sender <owner>); no raw PRIVATE_KEY env var is read.
contract DeployDOSDomainPolicyTestnet is Script {
    ////////////////////////////////////////////////////////////////////////
    // Types
    ////////////////////////////////////////////////////////////////////////

    /// @notice Contracts deployed by this policy deployment profile.
    struct Deployment {
        DosDomainPolicy policy;
        DOSPolicyRegistrar registrar;
    }

    /// @notice Existing DOS Name contracts and policy configuration for this deployment.
    struct DeploymentConfig {
        PermissionedRegistry registry;
        StandardRentPriceOracle priceOracle;
        address legacyRegistrar;
        address owner;
        address beneficiary;
        address voucherSigner;
        uint32 minimumScore;
        address defaultResolver;
    }

    ////////////////////////////////////////////////////////////////////////
    // Constants
    ////////////////////////////////////////////////////////////////////////

    /// @dev Expected DOS Testnet chain ID.
    uint256 internal constant EXPECTED_CHAIN_ID = 3939;

    /// @dev Default cold Ledger admin that holds dosRegistry registrar admin roles on DOS Testnet.
    address internal constant CANONICAL_LEDGER_ADMIN = 0x310Bc061214ee89aF5CfB28a6ebF96c5436fa3CD;

    /// @dev Compromised deployer retired under DOS/DOS-Chain#90; forbidden as broadcaster, owner,
    ///      beneficiary, or voucher signer.
    address internal constant RETIRED_COMPROMISED_DEPLOYER =
        0x99999e454138f6be73E2bE82c890bc5765749999;

    /// @dev Renewable period after a name expires.
    uint64 internal constant GRACE_PERIOD = 28 days;

    /// @dev Minimum age required before a commitment can register.
    uint64 internal constant MIN_COMMITMENT_AGE = 60;

    /// @dev Maximum age at which a commitment remains valid.
    uint64 internal constant MAX_COMMITMENT_AGE = 1 days;

    /// @dev Shortest duration permitted by the registrar.
    uint64 internal constant MIN_REGISTER_DURATION = 28 days;

    /// @dev Root roles moved from the legacy registrar to the policy registrar.
    uint256 internal constant REGISTRAR_ROLES =
        RegistryRolesLib.ROLE_REGISTRAR | RegistryRolesLib.ROLE_RENEW;

    /// @dev Root admin roles required to move the registrar permissions.
    uint256 internal constant REGISTRAR_ADMIN_ROLES =
        RegistryRolesLib.ROLE_REGISTRAR_ADMIN | RegistryRolesLib.ROLE_RENEW_ADMIN;

    /// @dev Minimum native DOS balance required before broadcasting policy deployment.
    uint256 internal constant MIN_DEPLOYMENT_BALANCE = 1 ether;

    ////////////////////////////////////////////////////////////////////////
    // Errors
    ////////////////////////////////////////////////////////////////////////

    /// @dev Error selector: `0xdb2dd806`
    error UnexpectedChain(uint256 actual, uint256 expected);
    /// @dev Error selector: `0x7e9c2f9d`
    error UnexpectedOwner(address actual, address expected);
    /// @dev Error selector: `0x4535258f`
    error MissingContractCode(address target);
    /// @dev Error selector: `0x7f1dd828`
    error LegacyRegistrarAlreadyRetired(address registrar);
    /// @dev Error selector: `0x16319300`
    error InvalidMinimumScore(uint256 value);
    error MissingRegistrarAdmin(address owner);
    error InsufficientDeploymentBalance(uint256 actual, uint256 required);
    error ZeroAddress();
    error RetiredAddress(address account);
    error PostDeployCheckFailed();

    ////////////////////////////////////////////////////////////////////////
    // Implementation
    ////////////////////////////////////////////////////////////////////////

    /// @notice Deploys the policy and registrar, then grants and revokes registrar roles in separate transactions.
    /// @dev Policy subsidy funding is intentionally separate: seed it only after address verification.
    /// @return deployment The deployed policy and policy-controlled registrar.
    function run() external returns (Deployment memory deployment) {
        DeploymentConfig memory config = deploymentConfig();
        preflight(msg.sender, config);

        vm.startBroadcast(config.owner);
        deployment = execute(config);
        vm.stopBroadcast();

        verifyDeployment(config, deployment);
    }

    /// @notice Executes the 5-step deployment and role-rotation sequence.
    /// @dev Exposed internally/publicly for deterministic unit testing and broadcast execution.
    function execute(DeploymentConfig memory config) public returns (Deployment memory deployment) {
        deployment.policy = deployPolicy(config);
        deployment.registrar = deployRegistrar(config, deployment.policy);
        config.registry.grantRootRoles(REGISTRAR_ROLES, address(deployment.registrar));
        config.registry.revokeRootRoles(REGISTRAR_ROLES, config.legacyRegistrar);
        deployment.policy.setRegistrar(deployment.registrar);
    }

    /// @notice Reads and validates the runtime-specific contract configuration.
    function deploymentConfig() internal view returns (DeploymentConfig memory config) {
        uint256 configuredMinimumScore = vm.envOr("DOS_DOMAIN_MINIMUM_SCORE", uint256(20));
        if (configuredMinimumScore > type(uint32).max) {
            revert InvalidMinimumScore(configuredMinimumScore);
        }

        address configuredOwner = vm.envOr("DOS_DOMAIN_OWNER", CANONICAL_LEDGER_ADMIN);
        address configuredBeneficiary = vm.envOr("DOS_DOMAIN_BENEFICIARY", configuredOwner);

        config = DeploymentConfig({registry: PermissionedRegistry(
            vm.envAddress("DOS_DOMAIN_REGISTRY")
        ), priceOracle: StandardRentPriceOracle(vm.envAddress("DOS_DOMAIN_PRICE_ORACLE")), legacyRegistrar: vm.envAddress(
            "DOS_DOMAIN_LEGACY_REGISTRAR"
        ), owner: configuredOwner, beneficiary: configuredBeneficiary, voucherSigner: vm.envAddress(
            "DOS_DOMAIN_VOUCHER_SIGNER"
        ), minimumScore: uint32(configuredMinimumScore), defaultResolver: vm.envOr(
            "DOS_DOMAIN_DEFAULT_RESOLVER",
            address(0)
        )});
    }

    /// @notice Deploys the score-gated policy contract.
    function deployPolicy(DeploymentConfig memory config) internal returns (DosDomainPolicy) {
        return
            new DosDomainPolicy(
                config.registry,
                config.owner,
                config.voucherSigner,
                config.minimumScore,
                config.defaultResolver
            );
    }

    /// @notice Deploys the registrar that enforces the policy contract.
    function deployRegistrar(DeploymentConfig memory config, DosDomainPolicy policy)
        internal
        returns (DOSPolicyRegistrar)
    {
        return
            new DOSPolicyRegistrar(
                config.owner,
                config.registry,
                config.beneficiary,
                config.priceOracle,
                GRACE_PERIOD,
                MIN_COMMITMENT_AGE,
                MAX_COMMITMENT_AGE,
                MIN_REGISTER_DURATION,
                address(policy)
            );
    }

    /// @notice Validates network, broadcaster, owner/beneficiary hygiene, existing contracts, and
    ///         legacy registrar roles before deployment.
    /// @param broadcaster The address signing and broadcasting the deployment transactions.
    function preflight(address broadcaster, DeploymentConfig memory config) public view {
        if (block.chainid != EXPECTED_CHAIN_ID) {
            revert UnexpectedChain(block.chainid, EXPECTED_CHAIN_ID);
        }
        if (
            config.owner == address(0) ||
            config.beneficiary == address(0) ||
            config.voucherSigner == address(0)
        ) {
            revert ZeroAddress();
        }
        if (broadcaster == RETIRED_COMPROMISED_DEPLOYER) {
            revert RetiredAddress(broadcaster);
        }
        if (config.owner == RETIRED_COMPROMISED_DEPLOYER) {
            revert RetiredAddress(config.owner);
        }
        if (config.beneficiary == RETIRED_COMPROMISED_DEPLOYER) {
            revert RetiredAddress(config.beneficiary);
        }
        if (config.voucherSigner == RETIRED_COMPROMISED_DEPLOYER) {
            revert RetiredAddress(config.voucherSigner);
        }
        if (broadcaster != config.owner) {
            revert UnexpectedOwner(broadcaster, config.owner);
        }
        if (broadcaster.balance < MIN_DEPLOYMENT_BALANCE) {
            revert InsufficientDeploymentBalance(broadcaster.balance, MIN_DEPLOYMENT_BALANCE);
        }
        if (address(config.registry).code.length == 0) {
            revert MissingContractCode(address(config.registry));
        }
        if (address(config.priceOracle).code.length == 0) {
            revert MissingContractCode(address(config.priceOracle));
        }
        if (config.legacyRegistrar.code.length == 0) {
            revert MissingContractCode(config.legacyRegistrar);
        }
        if (!config.registry.hasRootRoles(REGISTRAR_ROLES, config.legacyRegistrar)) {
            revert LegacyRegistrarAlreadyRetired(config.legacyRegistrar);
        }
        if (!config.registry.hasRootRoles(REGISTRAR_ADMIN_ROLES, broadcaster)) {
            revert MissingRegistrarAdmin(broadcaster);
        }
    }

    /// @notice Verifies post-deployment ownership, beneficiary, controller binding, and registry roles.
    function verifyDeployment(DeploymentConfig memory config, Deployment memory deployment)
        public
        view
    {
        if (
            deployment.policy.owner() != config.owner ||
            deployment.registrar.owner() != config.owner ||
            deployment.registrar.BENEFICIARY() != config.beneficiary ||
            deployment.registrar.BENEFICIARY() == RETIRED_COMPROMISED_DEPLOYER ||
            deployment.registrar.REGISTRATION_CONTROLLER() != address(deployment.policy) ||
            address(deployment.policy.registrar()) != address(deployment.registrar) ||
            !config.registry.hasRootRoles(REGISTRAR_ROLES, address(deployment.registrar)) ||
            config.registry.hasRootRoles(RegistryRolesLib.ROLE_REGISTRAR, config.legacyRegistrar) ||
            config.registry.hasRootRoles(RegistryRolesLib.ROLE_RENEW, config.legacyRegistrar)
        ) {
            revert PostDeployCheckFailed();
        }
    }
}
