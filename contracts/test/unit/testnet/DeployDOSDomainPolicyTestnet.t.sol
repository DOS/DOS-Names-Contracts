// SPDX-License-Identifier: MIT
pragma solidity >=0.8.20;

import {
    DeployDOSDomainPolicyTestnet
} from "../../../script/foundry/DeployDOSDomainPolicyTestnet.s.sol";

import {RegistryRolesLib} from "~src/registry/libraries/RegistryRolesLib.sol";
import {StandardRentPriceOracleFixture} from "~test/fixtures/StandardRentPriceOracleFixture.sol";
import {V2Fixture} from "~test/fixtures/V2Fixture.sol";

contract DeployDOSDomainPolicyTestnetTest is V2Fixture, StandardRentPriceOracleFixture {
    address internal constant CANONICAL_LEDGER_ADMIN = 0x310Bc061214ee89aF5CfB28a6ebF96c5436fa3CD;
    address internal constant RETIRED_9999 = 0x99999e454138f6be73E2bE82c890bc5765749999;
    uint256 internal constant REGISTRAR_ROLES =
        RegistryRolesLib.ROLE_REGISTRAR | RegistryRolesLib.ROLE_RENEW;
    uint256 internal constant REGISTRAR_ADMIN_ROLES =
        RegistryRolesLib.ROLE_REGISTRAR_ADMIN | RegistryRolesLib.ROLE_RENEW_ADMIN;

    DeployDOSDomainPolicyTestnet internal deployer;

    function setUp() external {
        deployV2Fixture();
        deployStandardRentPriceOracleFixture();

        deployer = new DeployDOSDomainPolicyTestnet();

        vm.chainId(3939);
        vm.deal(CANONICAL_LEDGER_ADMIN, 1 ether);
        ethRegistry.grantRootRoles(RegistryRolesLib.ROLE_RENEW, address(this));
        ethRegistry.grantRootRoles(REGISTRAR_ADMIN_ROLES, CANONICAL_LEDGER_ADMIN);
    }

    function test_preflightAcceptsCanonicalLedgerOwnerWithRegistrarAdminRoles() external {
        deployer.preflight(
            CANONICAL_LEDGER_ADMIN,
            _config(CANONICAL_LEDGER_ADMIN, CANONICAL_LEDGER_ADMIN)
        );
    }

    function test_preflightAcceptsCustomNonRetiredOwnerAndBeneficiary() external {
        address customOwner = makeAddr("customOwner");
        address customBeneficiary = makeAddr("customBeneficiary");
        vm.deal(customOwner, 1 ether);
        ethRegistry.grantRootRoles(REGISTRAR_ADMIN_ROLES, customOwner);

        deployer.preflight(customOwner, _config(customOwner, customBeneficiary));
    }

    function test_preflightRejectsRetiredDeployerAsBroadcaster() external {
        vm.deal(RETIRED_9999, 1 ether);
        ethRegistry.grantRootRoles(REGISTRAR_ADMIN_ROLES, RETIRED_9999);

        vm.expectRevert(
            abi.encodeWithSelector(
                DeployDOSDomainPolicyTestnet.RetiredAddress.selector,
                RETIRED_9999
            )
        );
        deployer.preflight(RETIRED_9999, _config(CANONICAL_LEDGER_ADMIN, CANONICAL_LEDGER_ADMIN));
    }

    function test_preflightRejectsRetiredDeployerAsOwner() external {
        vm.expectRevert(
            abi.encodeWithSelector(
                DeployDOSDomainPolicyTestnet.RetiredAddress.selector,
                RETIRED_9999
            )
        );
        deployer.preflight(CANONICAL_LEDGER_ADMIN, _config(RETIRED_9999, CANONICAL_LEDGER_ADMIN));
    }

    function test_preflightRejectsRetiredDeployerAsBeneficiary() external {
        vm.expectRevert(
            abi.encodeWithSelector(
                DeployDOSDomainPolicyTestnet.RetiredAddress.selector,
                RETIRED_9999
            )
        );
        deployer.preflight(CANONICAL_LEDGER_ADMIN, _config(CANONICAL_LEDGER_ADMIN, RETIRED_9999));
    }

    function test_preflightRejectsZeroBeneficiary() external {
        vm.expectRevert(DeployDOSDomainPolicyTestnet.ZeroAddress.selector);
        deployer.preflight(CANONICAL_LEDGER_ADMIN, _config(CANONICAL_LEDGER_ADMIN, address(0)));
    }

    function test_preflightRejectsZeroOwner() external {
        vm.expectRevert(DeployDOSDomainPolicyTestnet.ZeroAddress.selector);
        deployer.preflight(CANONICAL_LEDGER_ADMIN, _config(address(0), CANONICAL_LEDGER_ADMIN));
    }

    function test_preflightRejectsRetiredDeployerAsVoucherSigner() external {
        DeployDOSDomainPolicyTestnet.DeploymentConfig memory config =
            _config(CANONICAL_LEDGER_ADMIN, CANONICAL_LEDGER_ADMIN);
        config.voucherSigner = RETIRED_9999;

        vm.expectRevert(
            abi.encodeWithSelector(
                DeployDOSDomainPolicyTestnet.RetiredAddress.selector,
                RETIRED_9999
            )
        );
        deployer.preflight(CANONICAL_LEDGER_ADMIN, config);
    }

    function test_preflightRejectsZeroVoucherSigner() external {
        DeployDOSDomainPolicyTestnet.DeploymentConfig memory config =
            _config(CANONICAL_LEDGER_ADMIN, CANONICAL_LEDGER_ADMIN);
        config.voucherSigner = address(0);

        vm.expectRevert(DeployDOSDomainPolicyTestnet.ZeroAddress.selector);
        deployer.preflight(CANONICAL_LEDGER_ADMIN, config);
    }

    function test_verifyDeploymentRejectsLegacyRegistrarRetainingSingleRole() external {
        address treasury = makeAddr("treasuryBeneficiary");
        DeployDOSDomainPolicyTestnet.DeploymentConfig memory config =
            _config(address(deployer), treasury);
        vm.deal(address(deployer), 1 ether);
        ethRegistry.grantRootRoles(REGISTRAR_ADMIN_ROLES, address(deployer));

        DeployDOSDomainPolicyTestnet.Deployment memory deployment = deployer.execute(config);
        ethRegistry.grantRootRoles(RegistryRolesLib.ROLE_REGISTRAR, address(this));

        vm.expectRevert(DeployDOSDomainPolicyTestnet.PostDeployCheckFailed.selector);
        deployer.verifyDeployment(config, deployment);
    }

    function test_preflightRejectsOwnerWithoutRegistrarAdminRoles() external {
        ethRegistry.revokeRootRoles(REGISTRAR_ADMIN_ROLES, CANONICAL_LEDGER_ADMIN);

        vm.expectRevert(
            abi.encodeWithSelector(
                DeployDOSDomainPolicyTestnet.MissingRegistrarAdmin.selector,
                CANONICAL_LEDGER_ADMIN
            )
        );
        deployer.preflight(
            CANONICAL_LEDGER_ADMIN,
            _config(CANONICAL_LEDGER_ADMIN, CANONICAL_LEDGER_ADMIN)
        );
    }

    function test_preflightRejectsLegacyRegistrarWithoutActiveRoles() external {
        ethRegistry.revokeRootRoles(REGISTRAR_ROLES, address(this));

        vm.expectRevert(
            abi.encodeWithSelector(
                DeployDOSDomainPolicyTestnet.LegacyRegistrarAlreadyRetired.selector,
                address(this)
            )
        );
        deployer.preflight(
            CANONICAL_LEDGER_ADMIN,
            _config(CANONICAL_LEDGER_ADMIN, CANONICAL_LEDGER_ADMIN)
        );
    }

    function test_executeDeploysAndWiresPolicyWithNonRetiredBeneficiary() external {
        address treasury = makeAddr("treasuryBeneficiary");
        DeployDOSDomainPolicyTestnet.DeploymentConfig memory config =
            _config(address(deployer), treasury);
        vm.deal(address(deployer), 1 ether);
        ethRegistry.grantRootRoles(REGISTRAR_ADMIN_ROLES, address(deployer));

        deployer.preflight(address(deployer), config);
        DeployDOSDomainPolicyTestnet.Deployment memory deployment = deployer.execute(config);
        deployer.verifyDeployment(config, deployment);

        assertEq(deployment.policy.owner(), address(deployer));
        assertEq(deployment.registrar.owner(), address(deployer));
        assertEq(deployment.registrar.BENEFICIARY(), treasury);
        assertTrue(deployment.registrar.BENEFICIARY() != RETIRED_9999);
        assertEq(deployment.registrar.REGISTRATION_CONTROLLER(), address(deployment.policy));
        assertEq(address(deployment.policy.registrar()), address(deployment.registrar));
        assertTrue(ethRegistry.hasRootRoles(REGISTRAR_ROLES, address(deployment.registrar)));
        assertFalse(ethRegistry.hasRootRoles(REGISTRAR_ROLES, address(this)));
    }

    function _config(address owner, address beneficiary)
        internal
        returns (DeployDOSDomainPolicyTestnet.DeploymentConfig memory config)
    {
        config = DeployDOSDomainPolicyTestnet.DeploymentConfig({registry: ethRegistry, priceOracle: rentPriceOracle, legacyRegistrar: address(
            this
        ), owner: owner, beneficiary: beneficiary, voucherSigner: makeAddr("voucherSigner"), minimumScore: 20, defaultResolver: address(
            0
        )});
    }
}
