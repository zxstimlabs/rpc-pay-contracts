// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Script, console} from "forge-std/Script.sol";
import {RpcPay} from "../src/RpcPay.sol";

/// Deploys RpcPay with the treasury from `TREASURY` and the accepted stablecoins for the
/// chain being deployed to. `TOKEN_A` / `TOKEN_B` override the defaults below (set one to
/// 0x0000000000000000000000000000000000000000 to disable that slot).
///
///   TREASURY=0x… forge script script/Deploy.s.sol --rpc-url <rpc> --broadcast --verify …
///
/// VERIFY EVERY TOKEN ADDRESS against the issuer's official page before deploying. The
/// contract cannot be changed afterwards. Last checked on 2026-12-06 (see the README).
contract Deploy is Script {
    // Mainnets. USDC from developers.circle.com/stablecoins/usdc-contract-addresses, USDT on
    // Ethereum from tether.to/en/supported-protocols.
    address internal constant USDC_ETHEREUM = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant USDT_ETHEREUM = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address internal constant USDC_BASE = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant USDC_ARBITRUM = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    /// USD₮0 on Arbitrum: USDT bridged from Ethereum (1:1, locked there) by the USDT0 network
    /// (Everdawn Labs), not issued by Tether, which lists no Arbitrum USDT. Address from
    /// docs.usdt0.to/technical-documentation/deployments ("Token", Arbitrum One).
    address internal constant USDT0_ARBITRUM = 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9;

    // Testnets: Circle's testnet USDC. Tether has no official testnet token, so deploy
    // test/mocks/MockUSDT.sol with script/DeployMockUSDT.s.sol and pass it as TOKEN_B.
    address internal constant USDC_SEPOLIA = 0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238;
    address internal constant USDC_BASE_SEPOLIA = 0x036CbD53842c5426634e7929541eC2318f3dCF7e;
    address internal constant USDC_ARBITRUM_SEPOLIA = 0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d;

    function run() external returns (RpcPay rpcPay) {
        address treasury = vm.envAddress("TREASURY");
        (address tokenA, address tokenB) = defaultTokens(block.chainid);
        tokenA = vm.envOr("TOKEN_A", tokenA);
        tokenB = vm.envOr("TOKEN_B", tokenB);

        vm.startBroadcast();
        rpcPay = new RpcPay(treasury, tokenA, tokenB);
        vm.stopBroadcast();

        console.log("chain id ", block.chainid);
        console.log("RpcPay   ", address(rpcPay));
        console.log("treasury ", treasury);
        console.log("token A  ", tokenA);
        console.log("token B  ", tokenB);
    }

    /// Accepted stablecoins per chain, before `TOKEN_A` / `TOKEN_B` overrides.
    function defaultTokens(uint256 chainId) public pure returns (address, address) {
        if (chainId == 1) return (USDC_ETHEREUM, USDT_ETHEREUM);
        if (chainId == 8453) return (USDC_BASE, address(0));
        if (chainId == 42161) return (USDC_ARBITRUM, USDT0_ARBITRUM);
        if (chainId == 11155111) return (USDC_SEPOLIA, address(0));
        if (chainId == 84532) return (USDC_BASE_SEPOLIA, address(0));
        if (chainId == 421614) return (USDC_ARBITRUM_SEPOLIA, address(0));
        revert("Deploy: unsupported chain");
    }
}
