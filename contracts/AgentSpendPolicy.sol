// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IERC20Minimal {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address who) external view returns (uint256);
}

/// @title AgentSpendPolicy
/// @notice A vault where a human owner funds an AI agent's spending with hard on-chain limits:
///         per-transaction cap, rolling daily cap, a recipient allowlist, and an instant revoke/pause.
///         The agent can only call `pay`; it can never withdraw, change limits or add recipients.
/// @dev    Dependency-free on purpose (small audit surface). Handles tokens that return no bool.
contract AgentSpendPolicy {
    struct Policy {
        bool active;
        uint128 perTxCap;   // max token units per payment
        uint128 dailyCap;   // max token units per 24h window
        uint64 windowStart; // start of the current 24h window
        uint128 spent;      // spent in the current window
    }

    address public owner;
    address public pendingOwner;
    bool public paused;

    // agent => token => policy
    mapping(address => mapping(address => Policy)) public policies;
    // agent => recipient => allowed
    mapping(address => mapping(address => bool)) public allowedRecipient;

    event OwnerTransferStarted(address indexed from, address indexed to);
    event OwnerTransferred(address indexed from, address indexed to);
    event Paused(bool paused);
    event PolicySet(address indexed agent, address indexed token, uint128 perTxCap, uint128 dailyCap);
    event PolicyRevoked(address indexed agent, address indexed token);
    event RecipientSet(address indexed agent, address indexed recipient, bool allowed);
    event Funded(address indexed token, address indexed from, uint256 amount);
    event Withdrawn(address indexed token, address indexed to, uint256 amount);
    event Paid(address indexed agent, address indexed token, address indexed to, uint256 amount, bytes32 memo);

    error NotOwner();
    error NotPending();
    error IsPaused();
    error NoPolicy();
    error RecipientNotAllowed();
    error OverPerTxCap();
    error OverDailyCap();
    error ZeroAddress();
    error ZeroAmount();
    error CapOrder();
    error TransferFailed();

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(address initialOwner) {
        if (initialOwner == address(0)) revert ZeroAddress();
        owner = initialOwner;
        emit OwnerTransferred(address(0), initialOwner);
    }

    // ---------------------------------------------------------------- owner

    function setPolicy(address agent, address token, uint128 perTxCap, uint128 dailyCap) external onlyOwner {
        if (agent == address(0) || token == address(0)) revert ZeroAddress();
        if (perTxCap == 0 || dailyCap == 0) revert ZeroAmount();
        if (perTxCap > dailyCap) revert CapOrder();
        Policy storage p = policies[agent][token];
        p.active = true;
        p.perTxCap = perTxCap;
        p.dailyCap = dailyCap;
        emit PolicySet(agent, token, perTxCap, dailyCap);
    }

    function revokePolicy(address agent, address token) external onlyOwner {
        delete policies[agent][token];
        emit PolicyRevoked(agent, token);
    }

    function setRecipient(address agent, address recipient, bool allowed) external onlyOwner {
        if (recipient == address(0)) revert ZeroAddress();
        allowedRecipient[agent][recipient] = allowed;
        emit RecipientSet(agent, recipient, allowed);
    }

    function setPaused(bool value) external onlyOwner {
        paused = value;
        emit Paused(value);
    }

    function withdraw(address token, address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        _send(token, to, amount);
        emit Withdrawn(token, to, amount);
    }

    function transferOwnership(address next) external onlyOwner {
        if (next == address(0)) revert ZeroAddress();
        pendingOwner = next;
        emit OwnerTransferStarted(owner, next);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert NotPending();
        emit OwnerTransferred(owner, msg.sender);
        owner = msg.sender;
        pendingOwner = address(0);
    }

    // ---------------------------------------------------------------- funding

    /// @notice Anyone may top up. Caller must have approved this contract.
    function fund(address token, uint256 amount) external {
        if (amount == 0) revert ZeroAmount();
        _pull(token, msg.sender, amount);
        emit Funded(token, msg.sender, amount);
    }

    // ---------------------------------------------------------------- agent

    /// @notice The agent's only power: pay an allowlisted recipient within its limits.
    function pay(address token, address to, uint256 amount, bytes32 memo) external {
        if (paused) revert IsPaused();
        Policy storage p = policies[msg.sender][token];
        if (!p.active) revert NoPolicy();
        if (!allowedRecipient[msg.sender][to]) revert RecipientNotAllowed();
        if (amount == 0) revert ZeroAmount();
        if (amount > p.perTxCap) revert OverPerTxCap();

        if (block.timestamp >= uint256(p.windowStart) + 1 days) {
            p.windowStart = uint64(block.timestamp);
            p.spent = 0;
        }
        uint256 newSpent = uint256(p.spent) + amount;
        if (newSpent > p.dailyCap) revert OverDailyCap();
        p.spent = uint128(newSpent);

        _send(token, to, amount);
        emit Paid(msg.sender, token, to, amount, memo);
    }

    /// @notice How much `agent` may still spend right now in `token`.
    function remainingToday(address agent, address token) external view returns (uint256) {
        Policy memory p = policies[agent][token];
        if (!p.active || paused) return 0;
        if (block.timestamp >= uint256(p.windowStart) + 1 days) return p.dailyCap;
        if (p.spent >= p.dailyCap) return 0;
        return p.dailyCap - p.spent;
    }

    // ---------------------------------------------------------------- internals

    function _send(address token, address to, uint256 amount) private {
        (bool ok, bytes memory ret) = token.call(abi.encodeCall(IERC20Minimal.transfer, (to, amount)));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed();
    }

    function _pull(address token, address from, uint256 amount) private {
        (bool ok, bytes memory ret) =
            token.call(abi.encodeCall(IERC20Minimal.transferFrom, (from, address(this), amount)));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed();
    }
}
