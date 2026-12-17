# AgentSpendPolicy

**Hard, on-chain spending limits for AI agents, on Arbitrum.** A human owner funds a vault. An agent address can call exactly one function, `pay()`, and only within limits the agent cannot change:

- a **per-transaction cap**,
- a **daily cap** (24h window),
- a **recipient allowlist** (per agent),
- an owner **pause** (everything) and per-agent **revoke**.

The agent can never withdraw, raise its own limits or add recipients. Every payment emits `Paid(agent, token, to, amount, memo)`, so the audit trail is readable straight from logs. If an agent's key leaks or its prompt is hijacked, the loss is bounded by the caps and the allowlist, not by the wallet balance.

MIT licensed. Testnet only today (Arbitrum Sepolia). No keys, mnemonics or `.env` files in this repo.

## Architecture

```mermaid
flowchart LR
    Owner([Owner<br/>human / multisig]) -- "fund, setPolicy, setRecipient,<br/>setPaused, revokePolicy, withdraw" --> Vault
    Agent([Agent key<br/>AI process]) -- "pay(token, to, amount, memo)" --> Vault
    subgraph Vault [AgentSpendPolicy vault on Arbitrum]
      P[policies agent x token<br/>perTxCap, dailyCap, spent, windowStart]
      A[allowedRecipient agent x to]
      Z[paused flag]
    end
    Vault -- "ERC-20 transfer" --> Shop([Allowlisted recipient])
    Vault -. "Paid event: agent, token, to, amount, memo" .-> Log[(Logs / explorer / event viewer)]
```

```
  Owner ──(fund, policy, allowlist, pause, revoke, withdraw)──┐
                                                              v
  Agent ──pay(token,to,amount,memo)──> [ checks, in order ]──> ERC-20 transfer ──> Recipient
                                       1. not paused
                                       2. agent has a policy for this token
                                       3. recipient is on this agent's allowlist
                                       4. amount > 0 and <= perTxCap
                                       5. spent today + amount <= dailyCap
                                       (state is written BEFORE the transfer)
```

### Contract surface
| Caller | Function | Effect |
|---|---|---|
| owner | `setPolicy(agent, token, perTxCap, dailyCap)` | create or update limits (`0 < perTx <= daily`) |
| owner | `setRecipient(agent, to, allowed)` | edit that agent's allowlist |
| owner | `setPaused(bool)` / `revokePolicy(agent, token)` | emergency stop / remove one agent |
| owner | `withdraw`, `transferOwnership` + `acceptOwnership` | recover funds; two-step ownership |
| anyone | `fund(token, amount)` | top up the vault (needs ERC-20 approval) |
| agent | `pay(token, to, amount, memo)` | the only agent power |
| anyone | `remainingToday(agent, token)` | how much the agent may still spend now |

## Why Arbitrum
- **Per-payment enforcement is only practical when each call is cheap.** An agent that makes many small payments needs the policy check on every one; on Arbitrum a `pay()` is one L2 transaction (recorded cost below).
- **Same Solidity and tooling as Ethereum**, with fast finality and an event stream a dashboard or auditor can read, so the vault is verifiable with standard explorers.
- **Stablecoin-native target.** The intended payment rail is a USD stablecoin on Arbitrum One (the buildathon's prize token is USDG). The vault is token-agnostic (any ERC-20, including tokens that return no boolean), so a USDG path is a deployment and config step; it is not done yet and nothing here claims it.
- Not used: Stylus. This repo is plain Solidity 0.8.28.

## On-chain evidence (Arbitrum Sepolia, chain id 421614)
| What | Address | Explorer |
|---|---|---|
| AgentSpendPolicy | `0x660B3609D15A81a06cf7ec4ee0524b681CF36394` | https://sepolia.arbiscan.io/address/0x660B3609D15A81a06cf7ec4ee0524b681CF36394 |
| MockToken (test-only mUSD, 6 decimals) | `0x2f6B1374eF6e4Cd8Fa50011C242c7d3803045889` | https://sepolia.arbiscan.io/address/0x2f6B1374eF6e4Cd8Fa50011C242c7d3803045889 |
| Owner (testnet only) | `0x449D6713765ee3F87C1AC5ed73993b1c4E713dCc` | https://sepolia.arbiscan.io/address/0x449D6713765ee3F87C1AC5ed73993b1c4E713dCc |

### On-chain demo (Dec 2, 2026)
Policy: per-tx cap 50 mUSD, daily cap 120 mUSD, shop `0x0000…5409` allowlisted. Verified on the public Arbitrum Sepolia RPC (`eth_getTransactionReceipt` and a `balanceOf` call). The shop received exactly 40 mUSD after the in-cap payment. Arbiscan links are below; the explorer itself is behind a bot check from this box, so status was confirmed on RPC.

| Step | Result | Tx | Block |
|---|---|---|---|
| Deploy MockToken | success | [0x9a4a258ae64a2fa752ccf153c70e776696e731705ea5d28af4213864f30c3d25](https://sepolia.arbiscan.io/tx/0x9a4a258ae64a2fa752ccf153c70e776696e731705ea5d28af4213864f30c3d25) | 334498165 |
| Deploy AgentSpendPolicy | success | [0x3b01ef4b5fda0a2204f29f1741392b4eb1cda1830557c80646b3e9bef94720a4](https://sepolia.arbiscan.io/tx/0x3b01ef4b5fda0a2204f29f1741392b4eb1cda1830557c80646b3e9bef94720a4) | 334498167 |
| setPolicy + allowlist | success | [policy](https://sepolia.arbiscan.io/tx/0x9300dba718281fd2cad5a426036dfab5c9eac2fee194d263f8e94bd250701547), [recipient](https://sepolia.arbiscan.io/tx/0xf2b5de5602cdd553cdcfbf3f083984822002094c36e44c251cb151214cf6a96e) | 334498175–177 |
| Agent pays 40 mUSD (within cap) | success | [0x5a6be8580cd28f53b076cf15d278dc3002289cda69b092a2def386a93e2757aa](https://sepolia.arbiscan.io/tx/0x5a6be8580cd28f53b076cf15d278dc3002289cda69b092a2def386a93e2757aa) | 334498178 |
| Agent pays 51 mUSD (over cap) | reverted | [0xbecf070f3be37932057eb7797c293b74ff499e1b21553429c5e195fee75dce58](https://sepolia.arbiscan.io/tx/0xbecf070f3be37932057eb7797c293b74ff499e1b21553429c5e195fee75dce58) | 334498180 |
| Owner pauses, agent pays 1 mUSD | pause success; pay reverted | [pause](https://sepolia.arbiscan.io/tx/0x248b8a15845fb1c695e5eb8f57dff480bbc11a02fc7e4bddb7d17b0fd779cb30), [pay](https://sepolia.arbiscan.io/tx/0x07b223731d848b043600edff5b823a57787d6af920161cb4331ce01afab02d8f) | 334498182–184 |

The in-memory agent used for the demo was `0x6fD2AAE005144C0328547B66D74D259fe193a295` (throwaway, testnet gas only, not a desk wallet). Full hash list: `scripts/demo-results.json`.

## Reproduce

```
npm install
npm test                 # 50 Solidity tests: unit, edge cases, fuzz (256 runs each), re-entrancy
npm run test:gas         # same tests with a gas table
npm run build && npm run verify:onchain
```

`verify:onchain` is read-only (public RPC, no key, no wallet). It checks that the deployed bytecode matches the recorded Dec 2 baseline (current source may be ahead of that deployment), the on-chain policy and shop balance, and that each recorded transaction has the expected status (success or reverted). Override the RPC with `ARB_SEPOLIA_RPC`.

To re-run the full demo on your own testnet account: `DEPLOYER_KEY_FILE=/path/to/raw-32-byte-testnet-key npm run build && node scripts/deploy-and-demo.mjs`. It refuses to send unless the RPC reports chain id 421614, reads the key from disk and never prints it, and writes `scripts/demo-results.new.json` (it does not overwrite the recorded results). Use a throwaway testnet key only.

## Tests (50 passing)
| File | Count | What it covers |
|---|---|---|
| `AgentSpendPolicy.t.sol` | 10 | core limits, pause, revoke, admin lock-out, two-step ownership |
| `AgentSpendPolicy.edge.t.sol` | 30 | exact-cap boundaries, window reset 1 second early vs on time, per-agent and per-token isolation, allowlist add/remove, mid-window policy edits (raising a cap never resets the window or spent), zero inputs, `Paid` event fields and an audit event for every owner action, failed pay does not spend budget, tokens with no return value or returning `false`, **re-entrant token cannot exceed the daily cap**, ownership hand-over |
| `AgentSpendPolicy.fuzz.t.sol` | 10 | property tests: per-tx cap is exact, total paid never exceeds the daily cap and `paid + remaining == dailyCap`, budget resets after 24h, non-allowlisted recipients and strangers always revert, only the owner can set policy, uint128-sized caps do not overflow, `remainingToday` returns 0 when a lowered cap is below spent, token balances are conserved (vault = funded - paid - withdrawn) and a reverted pay never moves tokens or uses budget |

## Gas
From the Hardhat gas table (mock token, includes first-write storage costs; local EVM units, not Arbitrum fees): `pay` 56k to 94k, `setPolicy` 38k to 73k, `setRecipient` 32k to 49k, `setPaused` 30k to 47k, `fund` 45k to 63k, `withdraw` ~59k, contract deployment ~1.9M.

Measured on Arbitrum Sepolia (`gasUsed` in the receipts, includes Arbitrum's L1 data component): successful `pay` 159,807; reverted over-cap `pay` 96,461; `setPolicy` 139,099; `setRecipient` 106,777; deploy 2,760,066.

## Design notes and known limits (stated honestly)
- Small audit surface: no imports; handles ERC-20s that return no bool or return `false`.
- State is written before the token transfer (checks-effects-interactions); a re-entrant token is tested.
- **Fixed 24h windows**: a burst at a window edge can spend up to 2x `dailyCap` across the boundary. A rolling window is a candidate improvement.
- If the owner lowers `dailyCap` below the amount already spent in the current window, `remainingToday` returns 0 (it does not revert) and further payments stay blocked until the window resets.
- One policy per (agent, token). The owner key is the trust root: use a multisig for real funds.
- `pay()` to a token address that is not a contract would not revert at the EVM level (empty return data). Only set policies for real token contracts. This is covered by a test that documents the behaviour.
- The test VM starts at timestamp 1, before any 24h window, so tests warp to a realistic time first.
- Not audited. Testnet only.

See `docs/THREAT_MODEL.md` for the full threat table.

## Status of this work
- Contract, mock token and deploy/demo scripts: written and deployed on Dec 2, 2026, **before** the Arbitrum Open House São Paulo Buildathon event period (Feb 8 to Feb 28, 2027). This is disclosed in the submission.
- Tests (fuzz, edge, re-entrancy), verifier, docs and threat model: added Dec 2, 2026.
- `remainingToday` clamp (returns 0 when spent exceeds a lowered daily cap): Dec 7, 2026. The Arbitrum Sepolia demo is still the Dec 2 baseline deployment; this change is in source and tests. A redeploy is planned in the event window.
- Owner audit-event coverage and the raise-cap-mid-window test (tests only, no contract change): Dec 10, 2026.
- Work planned inside the event window is listed in `docs/ROADMAP.md`.
