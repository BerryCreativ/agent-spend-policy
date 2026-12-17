// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AgentSpendPolicy} from "./AgentSpendPolicy.sol";
import {MockToken} from "./MockToken.sol";
import {Vm} from "./TestHelpers.sol";

/// Property tests. Hardhat runs any test function with parameters as a fuzz test.
contract AgentSpendPolicyFuzzTest {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    AgentSpendPolicy vault;
    MockToken usd;
    address constant OWNER = address(0xA11CE);
    address constant AGENT = address(0xA6E47);
    address constant SHOP = address(0x5409);

    function setUp() public {
        vm.warp(1_800_000_000); // realistic chain time (the test VM starts at t=1, before any 24h window)
        vault = new AgentSpendPolicy(OWNER);
        usd = new MockToken();
        usd.mint(OWNER, type(uint128).max);
        vm.startPrank(OWNER);
        usd.approve(address(vault), type(uint256).max);
        vault.fund(address(usd), type(uint128).max);
        vault.setRecipient(AGENT, SHOP, true);
        vm.stopPrank();
    }

    function _bound(uint256 x, uint256 lo, uint256 hi) internal pure returns (uint256) {
        if (hi == lo) return lo;
        return lo + (x % (hi - lo + 1));
    }

    /// Any amount above the per-tx cap reverts; any amount up to the cap (and daily cap) succeeds.
    function testFuzz_perTxCapIsExact(uint128 perTx, uint128 extra) public {
        uint256 cap = _bound(perTx, 1, type(uint64).max);
        uint256 over = cap + _bound(extra, 1, type(uint64).max);
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), uint128(cap), uint128(cap * 4));
        vm.prank(AGENT); vault.pay(address(usd), SHOP, cap, "ok");
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.OverPerTxCap.selector);
        vault.pay(address(usd), SHOP, over, "over");
    }

    /// Across a random sequence of payments inside one window, total paid never exceeds dailyCap,
    /// and paid + remainingToday always equals dailyCap.
    function testFuzz_dailyCapNeverExceeded(uint64 a, uint64 b, uint64 c, uint64 d, uint64 e) public {
        uint128 perTx = 1_000e6;
        uint128 daily = 2_500e6;
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), perTx, daily);
        uint256[5] memory amts = [uint256(a), uint256(b), uint256(c), uint256(d), uint256(e)];
        uint256 paid;
        for (uint256 i = 0; i < 5; i++) {
            uint256 amt = _bound(amts[i], 1, perTx);
            vm.prank(AGENT);
            try vault.pay(address(usd), SHOP, amt, "f") {
                paid += amt;
            } catch {}
            require(paid <= daily, "paid exceeded daily cap");
            require(paid + vault.remainingToday(AGENT, address(usd)) == daily, "accounting drift");
        }
        require(usd.balanceOf(SHOP) == paid, "shop balance != sum of successful pays");
    }

    /// After a full 24h the budget is whole again, whatever was spent.
    function testFuzz_budgetResetsAfterWindow(uint64 spend, uint32 extraTime) public {
        uint256 amt = _bound(spend, 1, 100e6);
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), 100e6, 100e6);
        vm.prank(AGENT); vault.pay(address(usd), SHOP, amt, "a");
        vm.warp(block.timestamp + 1 days + uint256(extraTime));
        require(vault.remainingToday(AGENT, address(usd)) == 100e6, "not reset");
        vm.prank(AGENT); vault.pay(address(usd), SHOP, 100e6, "full");
    }

    /// A stranger with no policy and an agent with a policy but no allowlisted recipient can never move funds.
    function testFuzz_nonAllowlistedRecipientAlwaysReverts(address to, uint64 amount) public {
        vm.assume(to != SHOP);
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), 100e6, 100e6);
        uint256 amt = _bound(amount, 1, 100e6);
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.RecipientNotAllowed.selector);
        vault.pay(address(usd), to, amt, "x");
    }

    function testFuzz_strangerCanNeverPay(address who, uint64 amount) public {
        vm.assume(who != AGENT);
        vm.prank(who);
        vm.expectRevert(AgentSpendPolicy.NoPolicy.selector);
        vault.pay(address(usd), SHOP, _bound(amount, 1, 100e6), "x");
    }

    /// Only the owner can change policy, whoever calls.
    function testFuzz_onlyOwnerSetsPolicy(address who, uint128 perTx, uint128 daily) public {
        vm.assume(who != OWNER);
        vm.prank(who);
        vm.expectRevert(AgentSpendPolicy.NotOwner.selector);
        vault.setPolicy(AGENT, address(usd), perTx, daily);
    }

    /// Caps up to uint128 max do not overflow the accounting.
    function testFuzz_largeCapsDoNotOverflow(uint128 perTx) public {
        uint256 cap = _bound(perTx, 1, type(uint128).max);
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), uint128(cap), type(uint128).max);
        vm.prank(AGENT); vault.pay(address(usd), SHOP, cap, "big");
        require(vault.remainingToday(AGENT, address(usd)) == type(uint128).max - cap, "bad remaining");
    }

    /// remainingToday returns 0 (and does not revert) when the owner lowers dailyCap below spent.
    function testFuzz_remainingTodayClampsWhenCapLowered(uint64 spend, uint64 newDailyRaw) public {
        uint256 spentAmt = _bound(spend, 2, 100e6);
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), 100e6, 100e6);
        vm.prank(AGENT); vault.pay(address(usd), SHOP, spentAmt, "s");
        uint256 newDaily = _bound(newDailyRaw, 1, spentAmt - 1);
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), uint128(newDaily), uint128(newDaily));
        require(vault.remainingToday(AGENT, address(usd)) == 0, "should clamp to 0");
        vm.prank(AGENT);
        vm.expectRevert(AgentSpendPolicy.OverDailyCap.selector);
        vault.pay(address(usd), SHOP, 1, "x");
    }

    /// perTxCap > dailyCap is always rejected.
    function testFuzz_capOrder(uint128 perTx, uint128 daily) public {
        vm.assume(perTx > daily && daily > 0);
        vm.prank(OWNER);
        vm.expectRevert(AgentSpendPolicy.CapOrder.selector);
        vault.setPolicy(AGENT, address(usd), perTx, daily);
    }

    /// Accounting is conserved: across random pays (some reverting) and an owner withdraw,
    /// vault balance == funded - paid - withdrawn, the recipient receives exactly what was paid,
    /// and a reverted pay never moves tokens or consumes budget.
    function testFuzz_balanceConservedAcrossPaysAndWithdraw(uint64 a, uint64 b, uint64 c, uint64 w) public {
        uint128 perTx = 1_000e6;
        uint128 daily = 1_500e6;
        vm.prank(OWNER); vault.setPolicy(AGENT, address(usd), perTx, daily);
        uint256 vaultStart = usd.balanceOf(address(vault));
        uint256 shopStart = usd.balanceOf(SHOP);
        uint256[3] memory amts = [uint256(a), uint256(b), uint256(c)];
        uint256 paid;
        for (uint256 i = 0; i < 3; i++) {
            uint256 amt = _bound(amts[i], 1, uint256(perTx) * 2); // about half exceed perTx
            uint256 remBefore = vault.remainingToday(AGENT, address(usd));
            uint256 vaultBefore = usd.balanceOf(address(vault));
            vm.prank(AGENT);
            try vault.pay(address(usd), SHOP, amt, "c") {
                paid += amt;
                require(vault.remainingToday(AGENT, address(usd)) == remBefore - amt, "budget not debited");
            } catch {
                require(vault.remainingToday(AGENT, address(usd)) == remBefore, "reverted pay used budget");
                require(usd.balanceOf(address(vault)) == vaultBefore, "reverted pay moved tokens");
            }
        }
        uint256 withdrawn = _bound(w, 0, 1_000_000e6);
        if (withdrawn > 0) { vm.prank(OWNER); vault.withdraw(address(usd), OWNER, withdrawn); }
        require(paid <= daily, "paid exceeded daily cap");
        require(usd.balanceOf(SHOP) - shopStart == paid, "recipient amount mismatch");
        require(usd.balanceOf(address(vault)) == vaultStart - paid - withdrawn, "vault balance not conserved");
    }
}
