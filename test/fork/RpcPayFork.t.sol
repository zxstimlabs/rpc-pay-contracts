// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {RpcPay} from "../../src/RpcPay.sol";

/// Against the real Ethereum USDC and USDT. Skipped unless FORK_RPC_URL is set:
///
///   FORK_RPC_URL=<ethereum mainnet rpc> forge test --match-path 'test/fork/*' -vv
contract RpcPayForkTest is Test {
    using SafeERC20 for IERC20;

    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;

    RpcPay internal rpcPay;
    bool internal forked;
    address internal treasury = makeAddr("treasury");
    address internal payer = makeAddr("payer");

    function setUp() public {
        string memory url = vm.envOr("FORK_RPC_URL", string(""));
        if (bytes(url).length == 0) return;
        vm.createSelectFork(url);
        forked = true;
        rpcPay = new RpcPay(treasury, USDC, USDT);
    }

    function test_fork_payToken_usdt() public {
        _pay(USDT, 100e6);
    }

    function test_fork_payToken_usdc() public {
        _pay(USDC, 50e6);
    }

    function test_fork_pay_eth() public {
        vm.skip(!forked);
        vm.deal(payer, 0.05 ether);
        vm.prank(payer);
        rpcPay.pay{value: 0.05 ether}(keccak256("fork-eth"));
        assertEq(treasury.balance, 0.05 ether);
        (address token, uint64 amount, uint32 paidAt) = rpcPay.payments(keccak256("fork-eth"));
        assertEq(token, address(0));
        assertEq(amount, 0.05 ether);
        assertEq(paidAt, block.timestamp);
    }

    function _pay(address token, uint256 amount) internal {
        vm.skip(!forked);
        deal(token, payer, amount);
        vm.startPrank(payer);
        // forceApprove copes with USDT's missing return value and its approve quirk.
        IERC20(token).forceApprove(address(rpcPay), amount);
        bytes32 memo = keccak256(abi.encode("fork", token));
        rpcPay.payToken(memo, token, amount);
        vm.stopPrank();
        assertEq(IERC20(token).balanceOf(treasury), amount);
        assertEq(IERC20(token).balanceOf(address(rpcPay)), 0);
        (address recordedToken, uint64 recordedAmount, uint32 paidAt) = rpcPay.payments(memo);
        assertEq(recordedToken, token);
        assertEq(recordedAmount, amount);
        assertEq(paidAt, block.timestamp);
    }
}
