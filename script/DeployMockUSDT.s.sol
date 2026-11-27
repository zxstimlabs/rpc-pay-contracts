// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Script, console} from "forge-std/Script.sol";
import {MockUSDT} from "../test/mocks/MockUSDT.sol";

/// Testnets only: deploys a token that behaves like Ethereum USDT (no return values, the
/// approve-from-non-zero quirk), because Tether publishes no testnet token. Anyone can mint.
///
///   forge script script/DeployMockUSDT.s.sol --rpc-url <testnet rpc> --broadcast …
contract DeployMockUSDT is Script {
    function run() external returns (MockUSDT usdt) {
        require(
            block.chainid == 11155111 || block.chainid == 84532 || block.chainid == 421614,
            "DeployMockUSDT: testnets only (Sepolia, Base Sepolia, Arbitrum Sepolia)"
        );
        vm.startBroadcast();
        usdt = new MockUSDT();
        vm.stopBroadcast();
        console.log("MockUSDT ", address(usdt));
    }
}
