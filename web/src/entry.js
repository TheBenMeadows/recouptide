// The one file bundled into web/vendor/zama-sdk.js by web/build-vendor.sh. The page itself has no build step.
import { createPublicClient, createWalletClient, custom, http } from "viem";
import { bscTestnet as viemBscTestnet } from "viem/chains";
import { ZamaSDK, memoryStorage } from "@zama-fhe/sdk";
import { createConfig } from "@zama-fhe/sdk/viem";
import { web } from "@zama-fhe/sdk/web";
import { bscTestnet } from "@zama-fhe/sdk/chains";

globalThis.RecouptideKit = { createPublicClient, createWalletClient, custom, http, viemBscTestnet, ZamaSDK, memoryStorage, createConfig, web, bscTestnet };
