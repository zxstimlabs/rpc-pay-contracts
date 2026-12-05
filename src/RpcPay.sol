// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title RpcPay
/// @notice Prepaid credits for zxstim-rpc. A customer pays one fixed tier in ETH or in a
///         6-decimal stablecoin, tagged with a one-time `memo`. The funds go straight to
///         `TREASURY`, and the payment is stored under its memo in `payments`. The RPC server
///         reads `payments(memo)` and credits whichever account proves it knows the memo's
///         preimage. A memo can be paid only once.
/// @dev Memo model. The customer's wallet computes, for its n-th payment:
///
///          secret_n = keccak256(abi.encodePacked(account_secret, "zxstim-rpc/pay/v1", uint256(n)))
///          memo_n   = keccak256(abi.encodePacked(secret_n))
///
///      Only `memo_n` is ever on-chain. The wallet claims the credits off-chain by revealing
///      `secret_n` to the server. This contract never sees a secret, and two payments from
///      the same account look unrelated.
///
///      No owner and no upgrades. The only state is the record of each payment. The treasury,
///      the accepted tokens and the tiers are fixed at deployment. To change any of them,
///      deploy a new contract. Make the treasury a Safe so its signers can rotate without
///      changing this contract.
contract RpcPay {
    using SafeERC20 for IERC20;

    /// @notice A recorded payment, in one storage slot. `token` is `address(0)` for ETH, and
    ///         `amount` is in the token's base units. Every tier is nonzero, so `amount == 0`
    ///         means the memo is unpaid.
    struct Payment {
        address token;
        uint96 amount;
    }

    /// @notice Receives every payment. Fixed at deployment.
    address public immutable TREASURY;
    /// @notice First accepted stablecoin (6 decimals), or `address(0)` if unused.
    address public immutable TOKEN_A;
    /// @notice Second accepted stablecoin (6 decimals), or `address(0)` if unused.
    address public immutable TOKEN_B;

    /// @notice Every payment, by memo. The RPC server reads `payments(memo)` with `eth_call`.
    mapping(bytes32 memo => Payment) public payments;

    /// @notice One per payment. `token` is `address(0)` for ETH; `amount` is in its base units.
    event Paid(bytes32 indexed memo, address indexed token, uint256 amount);

    error ZeroTreasury();
    error DuplicateToken();
    error WrongDecimals(address token);
    error ZeroMemo();
    error NotATier(uint256 amount);
    error TokenNotAccepted(address token);
    error ForwardFailed();
    error MemoUsed(bytes32 memo);

    /// @param treasury Receives every payment (use a Safe).
    /// @param tokenA First accepted stablecoin, or `address(0)`.
    /// @param tokenB Second accepted stablecoin, or `address(0)`.
    // A zero token slot is intentional (unused) and never accepted by `isAccepted`.
    // forge-lint: disable-next-item(missing-zero-check)
    constructor(address treasury, address tokenA, address tokenB) {
        if (treasury == address(0)) revert ZeroTreasury();
        if (tokenA != address(0) && tokenA == tokenB) revert DuplicateToken();
        _requireSixDecimals(tokenA);
        _requireSixDecimals(tokenB);
        TREASURY = treasury;
        TOKEN_A = tokenA;
        TOKEN_B = tokenB;
    }

    /// @notice Pay one ETH tier. The whole `msg.value` is forwarded to the treasury.
    function pay(bytes32 memo) external payable {
        if (memo == bytes32(0)) revert ZeroMemo();
        if (!isEthTier(msg.value)) revert NotATier(msg.value);
        _record(memo, address(0), msg.value);
        emit Paid(memo, address(0), msg.value);
        (bool ok,) = TREASURY.call{value: msg.value}("");
        if (!ok) revert ForwardFailed();
    }

    /// @notice Pay one stablecoin tier. Needs an allowance of `amount` for this contract.
    function payToken(bytes32 memo, address token, uint256 amount) external {
        if (memo == bytes32(0)) revert ZeroMemo();
        if (!isAccepted(token)) revert TokenNotAccepted(token);
        if (!isStableTier(amount)) revert NotATier(amount);
        _record(memo, token, amount);
        emit Paid(memo, token, amount);
        IERC20(token).safeTransferFrom(msg.sender, TREASURY, amount);
    }

    /// @notice Move stray funds (ETH if `token` is zero, else any ERC-20) to the treasury.
    ///         Anyone may call it; the funds can only go to `TREASURY`.
    function sweep(address token) external {
        if (token == address(0)) {
            (bool ok,) = TREASURY.call{value: address(this).balance}("");
            if (!ok) revert ForwardFailed();
        } else {
            IERC20(token).safeTransfer(TREASURY, IERC20(token).balanceOf(address(this)));
        }
    }

    function isAccepted(address token) public view returns (bool) {
        return token != address(0) && (token == TOKEN_A || token == TOKEN_B);
    }

    /// @notice 0.001, 0.002, 0.005, 0.01, 0.02 or 0.05 ETH.
    function isEthTier(uint256 amount) public pure returns (bool) {
        return amount == 0.001 ether || amount == 0.002 ether || amount == 0.005 ether
            || amount == 0.01 ether || amount == 0.02 ether || amount == 0.05 ether;
    }

    /// @notice $2, $5, $10, $50 or $100 in a 6-decimal stablecoin.
    function isStableTier(uint256 amount) public pure returns (bool) {
        return amount == 2e6 || amount == 5e6 || amount == 10e6 || amount == 50e6 || amount == 100e6;
    }

    /// @dev Called after the tier check and before any external call. A memo is paid at most
    ///      once, in any token.
    function _record(bytes32 memo, address token, uint256 amount) private {
        if (payments[memo].amount != 0) revert MemoUsed(memo);
        // Safe: every tier is far below 2^96 (the largest, 0.05 ether, is about 5.6e16).
        // forge-lint: disable-next-line(unsafe-typecast)
        payments[memo] = Payment({token: token, amount: uint96(amount)});
    }

    function _requireSixDecimals(address token) private view {
        if (token != address(0) && IERC20Metadata(token).decimals() != 6) {
            revert WrongDecimals(token);
        }
    }
}
