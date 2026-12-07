/**
 * Read-only check of the Arbitrum Sepolia demo. No key, no transactions, no wallet.
 *   npx hardhat build && node scripts/verify-onchain.mjs
 * Confirms: chain id, deployed bytecode == the recorded Dec 2 baseline runtime,
 * policy state, the shop's balance, and each recorded tx's status and gas used.
 * Current compiled source may differ from that baseline after later fixes.
 */
import { readFileSync } from "fs";
import { dirname, join } from "path";
import { fileURLToPath } from "url";
import { createPublicClient, http, keccak256 } from "viem";
import { arbitrumSepolia } from "viem/chains";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const RPC = process.env.ARB_SEPOLIA_RPC ?? "https://arbitrum-sepolia-rpc.publicnode.com";
const demo = JSON.parse(readFileSync(join(ROOT, "scripts/demo-results.json"), "utf8"));
const art = JSON.parse(readFileSync(join(ROOT, "artifacts/contracts/AgentSpendPolicy.sol/AgentSpendPolicy.json"), "utf8"));
const tokenArt = JSON.parse(readFileSync(join(ROOT, "artifacts/contracts/MockToken.sol/MockToken.json"), "utf8"));

const client = createPublicClient({ chain: arbitrumSepolia, transport: http(RPC) });
let failed = 0;
const check = (name, ok, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${name}${detail ? "  " + detail : ""}`);
  if (!ok) failed++;
};

check("RPC is Arbitrum Sepolia (421614)", (await client.getChainId()) === 421614);

const strip = (hex) => hex.toLowerCase().replace(/a264697066735822[0-9a-f]{68}64736f6c6343[0-9a-f]{6}0033$/, "");
const onchain = await client.getCode({ address: demo.vault });
check("deployed AgentSpendPolicy runtime matches the recorded Dec 2 baseline (metadata hash ignored)",
  keccak256(strip(onchain)) === demo.vaultRuntimeBaselineKeccak.toLowerCase());
if (keccak256(strip(art.deployedBytecode)) !== demo.vaultRuntimeBaselineKeccak.toLowerCase()) {
  console.log("NOTE  compiled HEAD runtime differs from the Dec 2 baseline (expected after later source fixes). Demo checks use the recorded baseline.");
}
const tokenCode = await client.getCode({ address: demo.token });
check("deployed MockToken runtime == compiled runtime", strip(tokenCode) === strip(tokenArt.deployedBytecode));

const [owner, paused] = await Promise.all([
  client.readContract({ address: demo.vault, abi: art.abi, functionName: "owner" }),
  client.readContract({ address: demo.vault, abi: art.abi, functionName: "paused" }),
]);
check("owner matches the recorded demo owner", owner.toLowerCase() === demo.owner.toLowerCase(), owner);
check("vault is paused (demo ended paused)", paused === true);

const policy = await client.readContract({ address: demo.vault, abi: art.abi, functionName: "policies", args: [demo.agent, demo.token] });
check("policy: per-tx 50 mUSD, daily 120 mUSD", policy[0] === true && policy[1] === 50_000_000n && policy[2] === 120_000_000n);
check("recipient allowlisted", await client.readContract({ address: demo.vault, abi: art.abi, functionName: "allowedRecipient", args: [demo.agent, demo.shop] }));
const shopBal = await client.readContract({ address: demo.token, abi: tokenArt.abi, functionName: "balanceOf", args: [demo.shop] });
check("shop received exactly 40 mUSD", shopBal === 40_000_000n, String(shopBal));

const expected = {
  deployMockToken: "success", deployPolicy: "success", fundAgentGas: "success", mint: "success", approve: "success",
  fund: "success", setPolicy: "success", setRecipient: "success", payWithinCap: "success",
  payOverCap: "reverted", pause: "success", payWhilePaused: "reverted",
};
for (const [name, want] of Object.entries(expected)) {
  const r = await client.getTransactionReceipt({ hash: demo.txs[name] });
  check(`tx ${name} is ${want}`, r.status === want, `gasUsed ${r.gasUsed}`);
}
console.log(failed === 0 ? "\nAll checks passed." : `\n${failed} check(s) failed.`);
process.exit(failed === 0 ? 0 : 1);
