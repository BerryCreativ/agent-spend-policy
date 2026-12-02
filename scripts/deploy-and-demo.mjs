/**
 * Deploy AgentSpendPolicy + MockToken to Arbitrum Sepolia and run a short on-chain demo.
 * Reads the testnet-only key from disk; never prints or logs the key.
 * Refuses to send if the RPC chain id is not 421614 (Arbitrum Sepolia).
 */
import { readFileSync, writeFileSync } from "fs";
import { dirname, join } from "path";
import { fileURLToPath } from "url";
import {
  createWalletClient,
  createPublicClient,
  http,
  parseEther,
  encodeFunctionData,
  decodeErrorResult,
} from "viem";
import { privateKeyToAccount, generatePrivateKey } from "viem/accounts";
import { arbitrumSepolia } from "viem/chains";

// Usage (testnet only):  DEPLOYER_KEY_FILE=/path/to/32-byte-raw.key npx hardhat build && node scripts/deploy-and-demo.mjs
// The key file is read from disk (raw 32 bytes), never printed, never stored in this repo.
const KEY_PATH = process.env.DEPLOYER_KEY_FILE;
if (!KEY_PATH) throw new Error("Set DEPLOYER_KEY_FILE to a raw 32-byte testnet key file (never a mainnet key)");
const EXPECTED_OWNER = process.env.EXPECTED_OWNER; // optional safety check
const RPC = process.env.ARB_SEPOLIA_RPC ?? "https://arbitrum-sepolia-rpc.publicnode.com";
const SHOP = "0x0000000000000000000000000000000000005409";
const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");

function loadArtifact(rel) {
  return JSON.parse(readFileSync(join(ROOT, "artifacts/contracts", rel), "utf8"));
}

function loadOwnerAccount() {
  const raw = readFileSync(KEY_PATH);
  if (raw.length !== 32) throw new Error("bad key length");
  const account = privateKeyToAccount(`0x${raw.toString("hex")}`);
  if (EXPECTED_OWNER && account.address.toLowerCase() !== EXPECTED_OWNER.toLowerCase()) {
    throw new Error("key does not match EXPECTED_OWNER");
  }
  return account;
}

const policyArt = loadArtifact("AgentSpendPolicy.sol/AgentSpendPolicy.json");
const tokenArt = loadArtifact("MockToken.sol/MockToken.json");

const owner = loadOwnerAccount();
const publicClient = createPublicClient({ chain: arbitrumSepolia, transport: http(RPC) });
const wallet = createWalletClient({ account: owner, chain: arbitrumSepolia, transport: http(RPC) });

const out = { network: "Arbitrum Sepolia", chainId: 421614, owner: owner.address, txs: {} };

function explorerTx(h) { return `https://sepolia.arbiscan.io/tx/${h}`; }
function explorerAddr(a) { return `https://sepolia.arbiscan.io/address/${a}`; }

async function send(account, tx) {
  const client = account.address.toLowerCase() === owner.address.toLowerCase()
    ? wallet
    : createWalletClient({ account, chain: arbitrumSepolia, transport: http(RPC) });
  const hash = await client.sendTransaction(tx);
  const receipt = await publicClient.waitForTransactionReceipt({ hash, timeout: 180_000 });
  return { hash, receipt };
}

function revertName(data) {
  try {
    const d = decodeErrorResult({ abi: policyArt.abi, data });
    return d.errorName;
  } catch {
    return data;
  }
}

const cid = await publicClient.getChainId();
if (cid !== 421614) {
  console.error("Refusing to send: RPC chain id is", cid, "not Arbitrum Sepolia (421614)");
  process.exit(1);
}
const bal = await publicClient.getBalance({ address: owner.address });
console.log("chainId", cid, "owner", owner.address, "balance_ETH", Number(bal) / 1e18);
if (bal === 0n) {
  console.error("No testnet ETH");
  process.exit(1);
}

// 1. Deploy MockToken (test-only)
{
  const hash = await wallet.deployContract({ abi: tokenArt.abi, bytecode: tokenArt.bytecode, args: [] });
  const receipt = await publicClient.waitForTransactionReceipt({ hash, timeout: 180_000 });
  if (receipt.status !== "success") throw new Error("MockToken deploy failed");
  out.token = receipt.contractAddress;
  out.txs.deployMockToken = hash;
  console.log("MockToken", out.token, explorerTx(hash));
}

// 2. Deploy AgentSpendPolicy(owner)
{
  const hash = await wallet.deployContract({
    abi: policyArt.abi,
    bytecode: policyArt.bytecode,
    args: [owner.address],
  });
  const receipt = await publicClient.waitForTransactionReceipt({ hash, timeout: 180_000 });
  if (receipt.status !== "success") throw new Error("AgentSpendPolicy deploy failed");
  out.vault = receipt.contractAddress;
  out.txs.deployPolicy = hash;
  console.log("AgentSpendPolicy", out.vault, explorerTx(hash));
}

const vault = out.vault;
const token = out.token;
const agentKey = generatePrivateKey();
const agent = privateKeyToAccount(agentKey);
out.agent = agent.address;
out.shop = SHOP;

// 3. Fund agent with a little gas
{
  const { hash, receipt } = await send(owner, { to: agent.address, value: parseEther("0.0002") });
  if (receipt.status !== "success") throw new Error("agent gas transfer failed");
  out.txs.fundAgentGas = hash;
  console.log("funded agent gas", agent.address, explorerTx(hash));
}

// 4. Mint, approve, fund vault: 1000 mUSD (6 decimals)
const amount = 1000n * 10n ** 6n;
{
  const { hash, receipt } = await send(owner, {
    to: token,
    data: encodeFunctionData({ abi: tokenArt.abi, functionName: "mint", args: [owner.address, amount] }),
  });
  if (receipt.status !== "success") throw new Error("mint failed");
  out.txs.mint = hash;
  console.log("mint", explorerTx(hash));
}
{
  const { hash, receipt } = await send(owner, {
    to: token,
    data: encodeFunctionData({ abi: tokenArt.abi, functionName: "approve", args: [vault, amount] }),
  });
  if (receipt.status !== "success") throw new Error("approve failed");
  out.txs.approve = hash;
}
{
  const { hash, receipt } = await send(owner, {
    to: vault,
    data: encodeFunctionData({ abi: policyArt.abi, functionName: "fund", args: [token, amount] }),
  });
  if (receipt.status !== "success") throw new Error("fund failed");
  out.txs.fund = hash;
  console.log("funded vault", explorerTx(hash));
}

// 5. setPolicy: per-tx 50 mUSD, daily 120 mUSD
{
  const { hash, receipt } = await send(owner, {
    to: vault,
    data: encodeFunctionData({
      abi: policyArt.abi,
      functionName: "setPolicy",
      args: [agent.address, token, 50n * 10n ** 6n, 120n * 10n ** 6n],
    }),
  });
  if (receipt.status !== "success") throw new Error("setPolicy failed");
  out.txs.setPolicy = hash;
  console.log("setPolicy", explorerTx(hash));
}

// 6. allowlist shop
{
  const { hash, receipt } = await send(owner, {
    to: vault,
    data: encodeFunctionData({
      abi: policyArt.abi,
      functionName: "setRecipient",
      args: [agent.address, SHOP, true],
    }),
  });
  if (receipt.status !== "success") throw new Error("setRecipient failed");
  out.txs.setRecipient = hash;
  console.log("setRecipient", explorerTx(hash));
}

// 7. Agent pays 40 mUSD (within cap) — should succeed
{
  const { hash, receipt } = await send(agent, {
    to: vault,
    data: encodeFunctionData({
      abi: policyArt.abi,
      functionName: "pay",
      args: [token, SHOP, 40n * 10n ** 6n, "0x6f726465722d3100000000000000000000000000000000000000000000000000"],
    }),
  });
  out.txs.payWithinCap = hash;
  out.txs.payWithinCapStatus = receipt.status;
  console.log("pay within cap", receipt.status, explorerTx(hash));
  if (receipt.status !== "success") throw new Error("in-cap pay should succeed");
}

// 8. Agent pays 51 mUSD (over per-tx cap) — should revert on-chain
{
  const { hash, receipt } = await send(agent, {
    to: vault,
    data: encodeFunctionData({
      abi: policyArt.abi,
      functionName: "pay",
      args: [token, SHOP, 51n * 10n ** 6n, "0x6f76657263617000000000000000000000000000000000000000000000000000"],
    }),
    gas: 250000n,
  });
  out.txs.payOverCap = hash;
  out.txs.payOverCapStatus = receipt.status;
  console.log("pay over cap", receipt.status, explorerTx(hash));
  if (receipt.status !== "reverted") throw new Error("over-cap pay should revert");
}

// 9. Owner pauses
{
  const { hash, receipt } = await send(owner, {
    to: vault,
    data: encodeFunctionData({ abi: policyArt.abi, functionName: "setPaused", args: [true] }),
  });
  if (receipt.status !== "success") throw new Error("pause failed");
  out.txs.pause = hash;
  console.log("pause", explorerTx(hash));
}

// 10. Agent pays 1 mUSD while paused — should revert
{
  const { hash, receipt } = await send(agent, {
    to: vault,
    data: encodeFunctionData({
      abi: policyArt.abi,
      functionName: "pay",
      args: [token, SHOP, 1n * 10n ** 6n, "0x7061757365640000000000000000000000000000000000000000000000000000"],
    }),
    gas: 250000n,
  });
  out.txs.payWhilePaused = hash;
  out.txs.payWhilePausedStatus = receipt.status;
  console.log("pay while paused", receipt.status, explorerTx(hash));
  if (receipt.status !== "reverted") throw new Error("paused pay should revert");
}

out.explorers = {
  vault: explorerAddr(vault),
  token: explorerAddr(token),
  owner: explorerAddr(owner.address),
};
const dest = join(ROOT, process.env.OUT ?? "scripts/demo-results.new.json"); // does not overwrite the recorded demo-results.json
writeFileSync(dest, JSON.stringify(out, null, 2) + "\n");
console.log("wrote", dest);
console.log(JSON.stringify(out, null, 2));
