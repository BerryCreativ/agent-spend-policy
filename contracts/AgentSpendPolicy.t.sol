// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AgentSpendPolicy} from "./AgentSpendPolicy.sol";
import {MockToken} from "./MockToken.sol";
import {Vm} from "./TestHelpers.sol";

contract AgentSpendPolicyTest {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    AgentSpendPolicy vault;
    MockToken usd;
    address constant OWNER = address(0xA11CE);
    address constant AGENT = address(0xA6E47);
    address constant SHOP = address(0x5409);
    address constant STRANGER = address(0xBAD);

    function setUp() public {
        vault = new AgentSpendPolicy(OWNER);
        usd = new MockToken();
        usd.mint(OWNER, 1_000e6);
        vm.prank(OWNER);
        usd.approve(address(vault), type(uint256).max);
        vm.prank(OWNER);
        vault.fund(address(usd), 1_000e6);
        vm.prank(OWNER);
        vault.setPolicy(AGENT, address(usd), 50e6, 120e6);
        vm.prank(OWNER);
        vault.setRecipient(AGENT, SHOP, true);
    }

    function _eq(uint256 a, uint256 b) internal pure { require(a == b, "not equal"); }

    function test_payWithinLimits() public {
        vm.prank(AGENT);
        vault.pay(address(usd), SHOP, 40e6, "order-1");
        _eq(usd.balanceOf(SHOP), 40e6);
        _eq(vault.remainingToday(AGENT, address(usd)), 80e6);
    }

    function test_overPerTxCapReverts() public {
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.OverPerTxCap.selector);
        vault.pay(address(usd), SHOP, 51e6, "x");
    }

    function test_dailyCapThenNextWindow() public {
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "a");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "b");
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.OverDailyCap.selector);
        vault.pay(address(usd), SHOP, 21e6, "c");
        vm.warp(block.timestamp + 1 days);
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "d");
        _eq(usd.balanceOf(SHOP), 150e6);
    }

    function test_unlistedRecipientReverts() public {
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.RecipientNotAllowed.selector);
        vault.pay(address(usd), STRANGER, 1e6, "x");
    }

    function test_strangerHasNoPolicy() public {
        vm.prank(STRANGER);
        vm.expectRevert(AgentSpendPolicy.NoPolicy.selector);
        vault.pay(address(usd), SHOP, 1e6, "x");
    }

    function test_pauseAndRevoke() public {
        vm.prank(OWNER); vault.setPaused(true);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.IsPaused.selector);
        vault.pay(address(usd), SHOP, 1e6, "x");
        vm.prank(OWNER); vault.setPaused(false);
        vm.prank(OWNER); vault.revokePolicy(AGENT, address(usd));
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.NoPolicy.selector);
        vault.pay(address(usd), SHOP, 1e6, "x");
    }

    function test_agentCannotAdminister() public {
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.NotOwner.selector);
        vault.setPolicy(AGENT, address(usd), 1e12, 1e12);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.NotOwner.selector);
        vault.withdraw(address(usd), AGENT, 1);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.NotOwner.selector);
        vault.setRecipient(AGENT, STRANGER, true);
    }

    function test_capOrderEnforced() public {
        vm.prank(OWNER);
        vm.expectRevert(AgentSpendPolicy.CapOrder.selector);
        vault.setPolicy(AGENT, address(usd), 100e6, 10e6);
    }

    function test_twoStepOwnership() public {
        vm.prank(OWNER); vault.transferOwnership(STRANGER);
        _eq(uint256(uint160(vault.owner())), uint256(uint160(OWNER)));
        vm.prank(STRANGER); vault.acceptOwnership();
        _eq(uint256(uint160(vault.owner())), uint256(uint160(STRANGER)));
    }

    function test_ownerCanWithdraw() public {
        vm.prank(OWNER); vault.withdraw(address(usd), OWNER, 300e6);
        _eq(usd.balanceOf(OWNER), 300e6);
    }
}
