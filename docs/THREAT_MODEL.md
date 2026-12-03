# Threat model: AgentSpendPolicy

Scope: `contracts/AgentSpendPolicy.sol` (about 170 lines, no imports). Not audited. Testnet only.

## Trust assumptions
- The **owner** key (ideally a multisig) is the root of trust. It can set limits, edit allowlists, pause, revoke and withdraw everything.
- The **agent** key is untrusted: assume it can be stolen or the agent prompt-injected.
- The **token** is assumed to be a real ERC-20 chosen by the owner.

## Threats and mitigations
| # | Threat | Mitigation | Tested |
|---|---|---|---|
| 1 | Agent key stolen: attacker drains the vault | Loss bounded by `perTxCap`, `dailyCap`, and the allowlist (attacker cannot send to a new address). Owner can `setPaused(true)` or `revokePolicy` at once. | yes |
| 2 | Agent raises its own limits, adds a recipient, withdraws, pauses or changes ownership | All admin functions are `onlyOwner` | yes |
| 3 | Agent pays a non-allowlisted address | `RecipientNotAllowed`; allowlist is per agent, so agent B cannot use agent A's recipients | yes (unit and fuzz) |
| 4 | Splitting a large payment into many small ones | The daily cap counts all payments in the window; `paid + remaining == dailyCap` is fuzzed | yes (fuzz) |
| 5 | Re-entrancy through a malicious token | Budget is written before the transfer; a token that re-enters `pay()` cannot exceed the daily cap | yes |
| 6 | Token returns `false` or nothing | `false` is treated as failure; empty return data is accepted (USDT-style) | yes |
| 7 | Integer overflow in accounting | Solidity 0.8 checked math; caps are `uint128`, sums are done in `uint256`; fuzzed at `uint128` max | yes (fuzz) |
| 8 | Ownership taken by a mistaken transfer | Two-step `transferOwnership` / `acceptOwnership`; only the pending owner can accept | yes |
| 9 | A failed payment still consumes budget | Revert undoes the budget write; tested | yes |
| 10 | Owner lowers a cap below what was already spent | Payments are blocked until the window resets; the view `remainingToday` would underflow in that state and revert (documented in a test, low impact; planned fix: clamp to 0) | yes |

## Known limitations (not fixed yet)
- **Window-edge burst**: fixed 24h windows allow up to 2x `dailyCap` across a boundary (bound pinned by `test_windowEdgeBurstIsBoundedByTwiceDailyCap`).
- **Non-contract token address**: `pay()` does not check that `token` has code. Owners must only configure real tokens.
- **Owner compromise** is total loss; use a multisig and a timelock for anything real.
- No expiry on policies, no per-recipient caps, no native-ETH support. Candidates for the event window.
- Fee-on-transfer and rebasing tokens are unsupported (accounting is by requested amount).

## Out of scope
Front-ends, the agent runtime, key management for the agent, and off-chain monitoring.
