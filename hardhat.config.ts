import type { HardhatUserConfig } from "hardhat/config";

// No network entries with keys. A testnet deploy is a separate, approved step
// (see docs/PLAN.md "Deploy gate"). Never put a private key in this file.
const config: HardhatUserConfig = {
  solidity: { version: "0.8.28" },
};
export default config;
