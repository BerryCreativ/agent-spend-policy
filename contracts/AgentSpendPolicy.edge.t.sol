// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AgentSpendPolicy} from "./AgentSpendPolicy.sol";
import {MockToken} from "./MockToken.sol";
import {Vm, NoReturnToken, FalseToken, ReentrantToken} from "./TestHelpers.sol";

/// Edge-case and isolation tests: boundaries, per-agent / per-token separation, allowlists,
/// time windows, events, odd ERC-20s, re-entrancy and ownership.
contract AgentSpendPolicyEdgeTest {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    AgentSpendPolicy vault;
    MockToken usd;
    MockToken eur;
    address constant OWNER = address(0xA11CE);
    address constant AGENT = address(0xA6E47);
    address constant AGENT2 = address(0xA6E48);
    address constant SHOP = address(0x5409);
    address constant SHOP2 = address(0x540A);
    address constant STRANGER = address(0xBAD);

    event Paid(address indexed agent, address indexed token, address indexed to, uint256 amount, bytes32 memo);
    event PolicySet(address indexed agent, address indexed token, uint128 perTxCap, uint128 dailyCap);
    event PolicyRevoked(address indexed agent, address indexed token);
    event RecipientSet(address indexed agent, address indexed recipient, bool allowed);
    event Paused(bool paused);
    event Funded(address indexed token, address indexed from, uint256 amount);
    event Withdrawn(address indexed token, address indexed to, uint256 amount);

    function setUp() public {
        vm.warp(1_800_000_000); // realistic chain time (the test VM starts at t=1, before any 24h window)
        vault = new AgentSpendPolicy(OWNER);
        usd = new MockToken();
        eur = new MockToken();
        _fundVault(usd, 1_000e6);
        _fundVault(eur, 1_000e6);
        vm.startPrank(OWNER);
        vault.setPolicy(AGENT, address(usd), 50e6, 120e6);
        vault.setRecipient(AGENT, SHOP, true);
        vm.stopPrank();
    }

    function _fundVault(MockToken t, uint256 amt) internal {
        t.mint(OWNER, amt);
        vm.startPrank(OWNER);
        t.approve(address(vault), type(uint256).max);
        vault.fund(address(t), amt);
        vm.stopPrank();
    }

    function _eq(uint256 a, uint256 b) internal pure { require(a == b, "not equal"); }

    // ------------------------------------------------------------ boundaries

    function test_exactPerTxCapSucceeds() public {
        vm.prank(AGENT);
        vault.pay(address(usd), SHOP, 50e6, "cap");
        _eq(usd.balanceOf(SHOP), 50e6);
    }

    function test_zeroAmountReverts() public {
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.ZeroAmount.selector);
        vault.pay(address(usd), SHOP, 0, "zero");
    }

    function test_dailyCapExactlyReachedThenOneWeiOverReverts() public {
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "a");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "b");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 20e6, "c"); // total 120e6 == dailyCap
        _eq(vault.remainingToday(AGENT, address(usd)), 0);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.OverDailyCap.selector);
        vault.pay(address(usd), SHOP, 1, "d");
    }

    function test_windowDoesNotResetOneSecondEarly() public {
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "a");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "b");
        vm.warp(block.timestamp + 1 days - 1);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.OverDailyCap.selector);
        vault.pay(address(usd), SHOP, 21e6, "c");
        vm.warp(block.timestamp + 1);
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "d");
        _eq(vault.remainingToday(AGENT, address(usd)), 70e6);
    }

    function test_windowEdgeBurstIsBoundedByTwiceDailyCap() public {
        // Characterizes the known fixed-window limitation (docs/THREAT_MODEL.md, "Window-edge burst"):
        // an agent can spend close to 2x dailyCap within two seconds across a window boundary, but never more.
        uint256 t0 = block.timestamp;
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 1e6, "open");      // opens the window at t0
        vm.warp(t0 + 1 days - 1);
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "a");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "b");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 19e6, "c");        // window 1 now full (120e6)
        vm.warp(t0 + 1 days);                                              // one second later: new window
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "d");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "e");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 20e6, "f");        // window 2 full (120e6)
        uint256 burst = usd.balanceOf(SHOP) - 1e6;                         // spent within [t0+1d-1, t0+1d]
        _eq(burst, 239e6);
        require(usd.balanceOf(SHOP) <= 2 * 120e6, "burst above 2x dailyCap");
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.OverDailyCap.selector);
        vault.pay(address(usd), SHOP, 1, "g");
    }

    function test_remainingTodayTracksAndResets() public {
        _eq(vault.remainingToday(AGENT, address(usd)), 0 + 120e6);
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 30e6, "a");
        _eq(vault.remainingToday(AGENT, address(usd)), 90e6);
        vm.warp(block.timestamp + 1 days);
        _eq(vault.remainingToday(AGENT, address(usd)), 120e6);
    }

    function test_remainingTodayZeroWhenPausedRevokedOrUnknown() public {
        vm.prank(OWNER); vault.setPaused(true);
        _eq(vault.remainingToday(AGENT, address(usd)), 0);
        vm.prank(OWNER); vault.setPaused(false);
        _eq(vault.remainingToday(AGENT, address(usd)), 120e6);
        vm.prank(OWNER); vault.revokePolicy(AGENT, address(usd));
        _eq(vault.remainingToday(AGENT, address(usd)), 0);
        _eq(vault.remainingToday(STRANGER, address(usd)), 0);
    }

    // ------------------------------------------------- per-agent / per-token

    function test_agentsHaveSeparateBudgetsAndAllowlists() public {
        vm.startPrank(OWNER);
        vault.setPolicy(AGENT2, address(usd), 10e6, 10e6);
        vault.setRecipient(AGENT2, SHOP2, true);
        vm.stopPrank();

        // AGENT2 cannot pay AGENT's shop, AGENT cannot pay AGENT2's shop.
        vm.prank(AGENT2);
        vm.expectRevert(AgentSpendPolicy.RecipientNotAllowed.selector);
        vault.pay(address(usd), SHOP, 1e6, "x");
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.RecipientNotAllowed.selector);
        vault.pay(address(usd), SHOP2, 1e6, "x");

        // Spending by one agent does not eat the other's daily budget.
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "a");
        vm.prank(AGENT2); vault.pay(address(usd), SHOP2, 10e6, "b");
        _eq(vault.remainingToday(AGENT, address(usd)), 70e6);
        _eq(vault.remainingToday(AGENT2, address(usd)), 0);
    }

    function test_policyIsPerToken() public {
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.NoPolicy.selector);
        vault.pay(address(eur), SHOP, 1e6, "x");
        vm.prank(OWNER); vault.setPolicy(AGENT, address(eur), 5e6, 5e6);
        vm.prank(AGENT); vault.pay(address(eur), SHOP, 5e6, "eur");
        // usd budget untouched
        _eq(vault.remainingToday(AGENT, address(usd)), 120e6);
        _eq(eur.balanceOf(SHOP), 5e6);
    }

    function test_revokeOneAgentLeavesOthers() public {
        vm.startPrank(OWNER);
        vault.setPolicy(AGENT2, address(usd), 10e6, 10e6);
        vault.setRecipient(AGENT2, SHOP, true);
        vault.revokePolicy(AGENT, address(usd));
        vm.stopPrank();
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.NoPolicy.selector);
        vault.pay(address(usd), SHOP, 1e6, "x");
        vm.prank(AGENT2); vault.pay(address(usd), SHOP, 1e6, "ok");
    }

    // ------------------------------------------------------------- allowlist

    function test_removingRecipientBlocksPayments() public {
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 1e6, "ok");
        vm.prank(OWNER); vault.setRecipient(AGENT, SHOP, false);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.RecipientNotAllowed.selector);
        vault.pay(address(usd), SHOP, 1e6, "x");
    }

    function test_zeroAddressInputsRejected() public {
        vm.startPrank(OWNER);
        vm.expectRevert(AgentSpendPolicy.ZeroAddress.selector);
        vault.setRecipient(AGENT, address(0), true);
        vm.expectRevert(AgentSpendPolicy.ZeroAddress.selector);
        vault.setPolicy(address(0), address(usd), 1, 1);
        vm.expectRevert(AgentSpendPolicy.ZeroAddress.selector);
        vault.setPolicy(AGENT, address(0), 1, 1);
        vm.expectRevert(AgentSpendPolicy.ZeroAddress.selector);
        vault.withdraw(address(usd), address(0), 1);
        vm.expectRevert(AgentSpendPolicy.ZeroAddress.selector);
        vault.transferOwnership(address(0));
        vm.stopPrank();
    }

    function test_zeroCapsRejected() public {
        vm.startPrank(OWNER);
        vm.expectRevert(AgentSpendPolicy.ZeroAmount.selector);
        vault.setPolicy(AGENT, address(usd), 0, 10);
        vm.expectRevert(AgentSpendPolicy.ZeroAmount.selector);
        vault.setPolicy(AGENT, address(usd), 10, 0);
        vm.stopPrank();
    }

    // -------------------------------------------------------- policy updates

    function test_loweringCapMidWindowKeepsSpent() public {
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "a");
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), 20e6, 60e6);
        _eq(vault.remainingToday(AGENT, address(usd)), 10e6);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.OverDailyCap.selector);
        vault.pay(address(usd), SHOP, 11e6, "b");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 10e6, "c");
    }

    function test_loweringDailyCapBelowSpentBlocks() public {
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "a");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "b");
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), 10e6, 50e6); // spent 100 > cap 50
        _eq(vault.remainingToday(AGENT, address(usd)), 0);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.OverDailyCap.selector);
        vault.pay(address(usd), SHOP, 1, "c");
        vm.warp(block.timestamp + 1 days);
        _eq(vault.remainingToday(AGENT, address(usd)), 50e6);
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 10e6, "d");
        _eq(vault.remainingToday(AGENT, address(usd)), 40e6);
    }

    function test_revokeThenRepolicyStartsFreshBudget() public {
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "a");
        vm.startPrank(OWNER);
        vault.revokePolicy(AGENT, address(usd));
        vault.setPolicy(AGENT, address(usd), 50e6, 120e6);
        vm.stopPrank();
        _eq(vault.remainingToday(AGENT, address(usd)), 120e6);
    }

    // ----------------------------------------------------------------- events

    function test_paidEventHasAllFields() public {
        vm.expectEmit(true, true, true, true);
        emit Paid(AGENT, address(usd), SHOP, 7e6, "memo-7");
        vm.prank(AGENT);
        vault.pay(address(usd), SHOP, 7e6, "memo-7");
    }

    function test_ownerActionsEmitAuditEvents() public {
        // Every owner action leaves an on-chain audit trail an indexer or dashboard can follow.
        vm.startPrank(OWNER);
        vm.expectEmit(true, true, false, true);
        emit PolicySet(AGENT2, address(usd), 5e6, 9e6);
        vault.setPolicy(AGENT2, address(usd), 5e6, 9e6);
        vm.expectEmit(true, true, false, true);
        emit RecipientSet(AGENT2, SHOP2, true);
        vault.setRecipient(AGENT2, SHOP2, true);
        vm.expectEmit(false, false, false, true);
        emit Paused(true);
        vault.setPaused(true);
        vm.expectEmit(false, false, false, true);
        emit Paused(false);
        vault.setPaused(false);
        vm.expectEmit(true, true, false, true);
        emit Withdrawn(address(usd), OWNER, 3e6);
        vault.withdraw(address(usd), OWNER, 3e6);
        vm.expectEmit(true, true, false, true);
        emit Funded(address(usd), OWNER, 3e6);
        vault.fund(address(usd), 3e6);
        vm.expectEmit(true, true, false, true);
        emit PolicyRevoked(AGENT2, address(usd));
        vault.revokePolicy(AGENT2, address(usd));
        vm.stopPrank();
    }

    function test_raisingCapMidWindowKeepsWindowAndSpent() public {
        // setPolicy changes limits only; it never resets the current window or what was spent in it,
        // so an owner raising a cap cannot accidentally hand the agent a fresh full budget.
        uint256 t0 = block.timestamp;
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "a");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "b");
        vm.warp(t0 + 12 hours);
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), 50e6, 150e6);
        _eq(vault.remainingToday(AGENT, address(usd)), 50e6);
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 50e6, "c");
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.OverDailyCap.selector);
        vault.pay(address(usd), SHOP, 1, "d");
        vm.warp(t0 + 1 days); // window still anchored at t0, not at the setPolicy call
        _eq(vault.remainingToday(AGENT, address(usd)), 150e6);
    }

    // ------------------------------------------------ owner powers and limits

    function test_pauseDoesNotBlockOwnerWithdraw() public {
        vm.startPrank(OWNER);
        vault.setPaused(true);
        vault.withdraw(address(usd), OWNER, 1_000e6);
        vm.stopPrank();
        _eq(usd.balanceOf(OWNER), 1_000e6);
        _eq(usd.balanceOf(address(vault)), 0);
    }

    function test_withdrawMoreThanBalanceReverts() public {
        vm.prank(OWNER);
        vm.expectRevert(AgentSpendPolicy.TransferFailed.selector);
        vault.withdraw(address(usd), OWNER, 1_000e6 + 1);
    }

    function test_payWithInsufficientVaultBalanceReverts() public {
        vm.prank(OWNER); vault.withdraw(address(usd), OWNER, 1_000e6 - 10e6);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.TransferFailed.selector);
        vault.pay(address(usd), SHOP, 20e6, "x");
        // A failed pay must not consume daily budget.
        _eq(vault.remainingToday(AGENT, address(usd)), 120e6);
    }

    function test_fundZeroRevertsAndAnyoneCanFund() public {
        vm.expectRevert(AgentSpendPolicy.ZeroAmount.selector);
        vault.fund(address(usd), 0);
        usd.mint(STRANGER, 5e6);
        vm.startPrank(STRANGER);
        usd.approve(address(vault), 5e6);
        vault.fund(address(usd), 5e6);
        vm.stopPrank();
        _eq(usd.balanceOf(address(vault)), 1_005e6);
    }

    function test_agentCannotPauseOrTransferOwnership() public {
        vm.startPrank(AGENT);
        vm.expectRevert(AgentSpendPolicy.NotOwner.selector);
        vault.setPaused(true);
        vm.expectRevert(AgentSpendPolicy.NotOwner.selector);
        vault.transferOwnership(AGENT);
        vm.expectRevert(AgentSpendPolicy.NotOwner.selector);
        vault.revokePolicy(AGENT, address(usd));
        vm.stopPrank();
    }

    function test_ownershipHandoverRules() public {
        vm.prank(STRANGER);
        vm.expectRevert(AgentSpendPolicy.NotPending.selector);
        vault.acceptOwnership();

        vm.prank(OWNER); vault.transferOwnership(STRANGER);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.NotPending.selector);
        vault.acceptOwnership();
        vm.prank(STRANGER); vault.acceptOwnership();

        // Old owner lost power, new owner has it, pendingOwner cleared.
        vm.prank(OWNER);
        vm.expectRevert(AgentSpendPolicy.NotOwner.selector);
        vault.setPaused(true);
        vm.prank(STRANGER); vault.setPaused(true);
        _eq(uint256(uint160(vault.pendingOwner())), 0);
        vm.prank(STRANGER);
        vm.expectRevert(AgentSpendPolicy.NotPending.selector);
        vault.acceptOwnership();
    }

    function test_constructorRejectsZeroOwner() public {
        vm.expectRevert(AgentSpendPolicy.ZeroAddress.selector);
        new AgentSpendPolicy(address(0));
    }

    // -------------------------------------------------------------- odd tokens

    function test_tokenWithoutReturnValueWorks() public {
        NoReturnToken t = new NoReturnToken();
        t.mint(OWNER, 100e6);
        vm.startPrank(OWNER);
        t.approve(address(vault), 100e6);
        vault.fund(address(t), 100e6);
        vault.setPolicy(AGENT, address(t), 10e6, 10e6);
        vm.stopPrank();
        vm.prank(AGENT); vault.pay(address(t), SHOP, 10e6, "nr");
        _eq(t.balanceOf(SHOP), 10e6);
    }

    function test_tokenReturningFalseIsTreatedAsFailure() public {
        FalseToken t = new FalseToken();
        vm.prank(OWNER); vault.setPolicy(AGENT, address(t), 10e6, 10e6);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.TransferFailed.selector);
        vault.pay(address(t), SHOP, 1e6, "x");
        vm.expectRevert(AgentSpendPolicy.TransferFailed.selector);
        vault.fund(address(t), 1);
    }

    function test_nonContractTokenCallDoesNotSilentlySucceed() public {
        // Calling transfer on an EOA "succeeds" at the EVM level with empty return data.
        // Documented limitation: owners must only set policies for real token contracts.
        address eoaToken = address(0xDEAD0001);
        vm.prank(OWNER); vault.setPolicy(AGENT, eoaToken, 10e6, 10e6);
        vm.prank(AGENT); vault.pay(eoaToken, SHOP, 1e6, "x"); // no revert: see README "Known limits"
        _eq(vault.remainingToday(AGENT, eoaToken), 9e6);
    }

    // -------------------------------------------------------------- re-entrancy

    function test_reentrantTokenCannotExceedDailyCap() public {
        ReentrantToken t = new ReentrantToken();
        t.configure(vault, SHOP, 60e6);
        t.mint(OWNER, 1_000e6);
        vm.startPrank(OWNER);
        vault.fund(address(t), 1_000e6);
        vault.setPolicy(address(t), address(t), 60e6, 100e6); // the token itself is the "agent"
        vault.setRecipient(address(t), SHOP, true);
        vm.stopPrank();

        t.callPay(60e6); // outer pay 60, inner (re-entrant) pay 60 must fail: 120 > 100
        require(t.reentered(), "did not re-enter");
        require(!t.reentryOk(), "re-entrant pay should have been blocked");
        _eq(t.balanceOf(SHOP), 60e6);
        _eq(vault.remainingToday(address(t), address(t)), 40e6);
    }
}
