// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Standard ERC-20 with 6 decimals, like USDC. Anyone can mint.
contract MockUSDC is ERC20 {
    constructor() ERC20("USD Coin (mock)", "USDC") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 value) external {
        _mint(to, value);
    }
}

/// @notice An 18-decimal token, which RpcPay must refuse to accept.
contract Mock18Decimals is ERC20 {
    constructor() ERC20("Eighteen", "E18") {}

    function mint(address to, uint256 value) external {
        _mint(to, value);
    }
}

/// @notice A treasury that refuses ETH (no receive or fallback).
contract RejectingTreasury {}
