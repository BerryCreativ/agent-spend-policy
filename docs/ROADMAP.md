# Roadmap

## Done before the Buildathon event period (Dec 2, 2026)
- `AgentSpendPolicy` and a test-only `MockToken`, deployed to Arbitrum Sepolia with a recorded on-chain demo (`scripts/demo-results.json`).
- 46 Solidity tests (unit, edge, fuzz, re-entrancy; the window-edge burst characterization test was added Dec 3, 2026), `docs/THREAT_MODEL.md`, a read-only on-chain verifier, README with architecture and gas notes.

## Planned inside the event window (Feb 8 to Feb 28, 2027)
Each item lands as dated commits with tests first. This list is a plan, not a claim of work done.
1. `remainingToday` returns 0 instead of reverting when spent exceeds a lowered cap; replace fixed windows with a rolling or two-bucket limiter to remove the window-edge burst.
2. Policy `expiresAt` (session-key style) and an optional per-recipient cap. Redeploy to Arbitrum Sepolia and record new addresses and transactions.
3. A small TypeScript agent loop (viem) that pays through the vault and handles each revert reason.
4. A static event-viewer page that reads `Paid` logs (no wallet connect).
5. A stablecoin path: test with a mock USDG-like token on Sepolia first; verify any real token address from the issuer's own docs before using it.

## Not planned
Mainnet deployment, token launches, or holding real user funds. This is an unaudited prototype.
