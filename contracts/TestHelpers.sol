// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AgentSpendPolicy} from "./AgentSpendPolicy.sol";

/// @dev Test-only helpers. Never deployed by this repo.

interface Vm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function warp(uint256) external;
    function expectRevert(bytes4) external;
    function expectRevert() external;
    function expectEmit(bool, bool, bool, bool) external;
    function assume(bool) external;
}

/// ERC-20 that returns no bool (like USDT on some chains).
contract NoReturnToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external { allowance[msg.sender][s] = a; }
    function transfer(address to, uint256 a) external { balanceOf[msg.sender] -= a; balanceOf[to] += a; }
    function transferFrom(address f, address to, uint256 a) external {
        allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[to] += a;
    }
}

/// ERC-20 that always returns false instead of reverting.
contract FalseToken {
    function transfer(address, uint256) external pure returns (bool) { return false; }
    function transferFrom(address, address, uint256) external pure returns (bool) { return false; }
}

/// Token that is also the agent: its transfer() re-enters vault.pay() once.
/// Proves the daily cap holds under re-entrancy (state is written before the transfer).
contract ReentrantToken {
    AgentSpendPolicy public vault;
    address public sink;
    uint256 public reentryAmount;
    bool public reentered;
    bool public reentryOk;
    mapping(address => uint256) public balanceOf;

    function configure(AgentSpendPolicy v, address s, uint256 amt) external { vault = v; sink = s; reentryAmount = amt; }
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address, uint256) external pure returns (bool) { return true; }

    function transferFrom(address f, address to, uint256 a) external returns (bool) {
        balanceOf[f] -= a; balanceOf[to] += a; return true;
    }

    function transfer(address to, uint256 a) external returns (bool) {
        if (!reentered) {
            reentered = true;
            try vault.pay(address(this), sink, reentryAmount, "reenter") { reentryOk = true; } catch { reentryOk = false; }
        }
        balanceOf[msg.sender] -= a; balanceOf[to] += a; return true;
    }

    function callPay(uint256 amt) external { vault.pay(address(this), sink, amt, "outer"); }
}
