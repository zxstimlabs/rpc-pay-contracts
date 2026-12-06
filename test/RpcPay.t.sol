// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {RpcPay} from "../src/RpcPay.sol";
import {MockUSDT} from "./mocks/MockUSDT.sol";
import {Mock18Decimals, MockUSDC, RejectingTreasury} from "./mocks/Mocks.sol";

contract RpcPayTest is Test {
    RpcPay internal rpcPay;
    MockUSDC internal usdc;
    MockUSDT internal usdt;

    address internal treasury = makeAddr("treasury");
    address internal payer = makeAddr("payer");
    bytes32 internal constant MEMO = keccak256("memo");

    uint256[6] internal ethTiers =
        [uint256(0.001 ether), 0.002 ether, 0.005 ether, 0.01 ether, 0.02 ether, 0.05 ether];
    uint256[5] internal stableTiers = [uint256(2e6), 5e6, 10e6, 50e6, 100e6];

    function setUp() public {
        usdc = new MockUSDC();
        usdt = new MockUSDT();
        rpcPay = new RpcPay(treasury, address(usdc), address(usdt));
    }

    // --- constructor -------------------------------------------------------

    function test_constructor_setsImmutables() public view {
        assertEq(rpcPay.TREASURY(), treasury);
        assertEq(rpcPay.TOKEN_A(), address(usdc));
        assertEq(rpcPay.TOKEN_B(), address(usdt));
        assertTrue(rpcPay.isAccepted(address(usdc)));
        assertTrue(rpcPay.isAccepted(address(usdt)));
    }

    function test_constructor_revertsOnZeroTreasury() public {
        vm.expectRevert(RpcPay.ZeroTreasury.selector);
        new RpcPay(address(0), address(usdc), address(0));
    }

    function test_constructor_revertsOnDuplicateToken() public {
        vm.expectRevert(RpcPay.DuplicateToken.selector);
        new RpcPay(treasury, address(usdc), address(usdc));
    }

    function test_constructor_revertsOnWrongDecimals() public {
        Mock18Decimals e18 = new Mock18Decimals();
        vm.expectRevert(abi.encodeWithSelector(RpcPay.WrongDecimals.selector, address(e18)));
        new RpcPay(treasury, address(e18), address(0));
        vm.expectRevert(abi.encodeWithSelector(RpcPay.WrongDecimals.selector, address(e18)));
        new RpcPay(treasury, address(usdc), address(e18));
    }

    function test_constructor_ethOnlyAndSingleToken() public {
        RpcPay ethOnly = new RpcPay(treasury, address(0), address(0));
        assertFalse(ethOnly.isAccepted(address(0)));
        assertFalse(ethOnly.isAccepted(address(usdc)));

        RpcPay single = new RpcPay(treasury, address(0), address(usdc));
        assertTrue(single.isAccepted(address(usdc)));
        assertFalse(single.isAccepted(address(0)));
    }

    // --- pay (ETH) ---------------------------------------------------------

    function test_pay_everyEthTier() public {
        uint256 total;
        for (uint256 i; i < ethTiers.length; i++) {
            uint256 amount = ethTiers[i];
            bytes32 memo = keccak256(abi.encode("eth", i));
            vm.deal(payer, amount);

            vm.expectEmit(true, true, false, true, address(rpcPay));
            emit RpcPay.Paid(memo, address(0), amount);
            vm.prank(payer);
            rpcPay.pay{value: amount}(memo);

            total += amount;
            assertEq(treasury.balance, total);
            assertEq(address(rpcPay).balance, 0);
            assertEq(payer.balance, 0);
            _assertPayment(memo, address(0), amount);
        }
    }

    function testFuzz_pay_recordsPayment(bytes32 memo, uint256 seed) public {
        vm.assume(memo != bytes32(0));
        (, uint256 amount) = _pick(0, seed);
        _fund(address(0), amount);
        _pay(memo, address(0), amount);
        _assertPayment(memo, address(0), amount);
        assertEq(treasury.balance, amount);
    }

    function testFuzz_pay_rejectsNonTier(uint256 amount) public {
        vm.assume(!rpcPay.isEthTier(amount));
        vm.deal(payer, amount);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(RpcPay.NotATier.selector, amount));
        rpcPay.pay{value: amount}(MEMO);
    }

    function test_pay_revertsOnZeroMemo() public {
        vm.deal(payer, 0.001 ether);
        vm.prank(payer);
        vm.expectRevert(RpcPay.ZeroMemo.selector);
        rpcPay.pay{value: 0.001 ether}(bytes32(0));
    }

    function test_pay_revertsWhenTreasuryRejectsEth() public {
        RpcPay picky = new RpcPay(address(new RejectingTreasury()), address(0), address(0));
        vm.deal(payer, 0.001 ether);
        vm.prank(payer);
        vm.expectRevert(RpcPay.ForwardFailed.selector);
        picky.pay{value: 0.001 ether}(MEMO);
        assertEq(payer.balance, 0.001 ether);
        (, uint64 recorded,) = picky.payments(MEMO);
        assertEq(recorded, 0, "a failed payment left a record");
    }

    function test_plainEthSend_reverts() public {
        vm.deal(payer, 1 ether);
        vm.startPrank(payer);
        (bool ok,) = address(rpcPay).call{value: 0.001 ether}("");
        assertFalse(ok, "plain send accepted");
        (ok,) = address(rpcPay).call{value: 0.001 ether}(hex"deadbeef");
        assertFalse(ok, "unknown selector accepted");
        vm.stopPrank();
        assertEq(payer.balance, 1 ether);
        assertEq(address(rpcPay).balance, 0);
    }

    // --- payToken ----------------------------------------------------------

    function test_payToken_everyStableTier_usdc() public {
        _payEveryStableTier(address(usdc));
    }

    function test_payToken_everyStableTier_usdtLike() public {
        _payEveryStableTier(address(usdt));
    }

    function _payEveryStableTier(address token) internal {
        uint256 total;
        for (uint256 i; i < stableTiers.length; i++) {
            uint256 amount = stableTiers[i];
            bytes32 memo = keccak256(abi.encode(token, i));
            _mintAndApprove(token, amount);

            vm.expectEmit(true, true, false, true, address(rpcPay));
            emit RpcPay.Paid(memo, token, amount);
            vm.prank(payer);
            rpcPay.payToken(memo, token, amount);

            total += amount;
            assertEq(_balanceOf(token, treasury), total);
            assertEq(_balanceOf(token, address(rpcPay)), 0);
            assertEq(_balanceOf(token, payer), 0);
            _assertPayment(memo, token, amount);
        }
    }

    function testFuzz_payToken_recordsPayment(bytes32 memo, uint256 seed, bool tokenB) public {
        vm.assume(memo != bytes32(0));
        (address token, uint256 amount) = _pick(tokenB ? 2 : 1, seed);
        _fund(token, amount);
        _pay(memo, token, amount);
        _assertPayment(memo, token, amount);
        assertEq(_balanceOf(token, treasury), amount);
    }

    function testFuzz_payToken_rejectsNonTier(uint256 amount) public {
        vm.assume(!rpcPay.isStableTier(amount));
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(RpcPay.NotATier.selector, amount));
        rpcPay.payToken(MEMO, address(usdc), amount);
    }

    function test_payToken_revertsOnZeroMemo() public {
        _mintAndApprove(address(usdc), 2e6);
        vm.prank(payer);
        vm.expectRevert(RpcPay.ZeroMemo.selector);
        rpcPay.payToken(bytes32(0), address(usdc), 2e6);
    }

    function test_payToken_revertsOnUnacceptedToken() public {
        MockUSDC other = new MockUSDC();
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(RpcPay.TokenNotAccepted.selector, address(other)));
        rpcPay.payToken(MEMO, address(other), 2e6);

        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(RpcPay.TokenNotAccepted.selector, address(0)));
        rpcPay.payToken(MEMO, address(0), 2e6);
    }

    function test_payToken_revertsWithoutAllowance() public {
        usdc.mint(payer, 2e6);
        usdt.mint(payer, 2e6);
        vm.startPrank(payer);
        vm.expectRevert();
        rpcPay.payToken(MEMO, address(usdc), 2e6);
        vm.expectRevert("MockUSDT: allowance");
        rpcPay.payToken(MEMO, address(usdt), 2e6);
        vm.stopPrank();
        assertEq(usdc.balanceOf(treasury), 0);
        assertEq(usdt.balanceOf(treasury), 0);
    }

    // --- payments record --------------------------------------------------

    function test_payments_unpaidIsZero() public view {
        _assertPayment(MEMO, address(0), 0);
    }

    /// The server calls exactly `payments(bytes32)` and decodes
    /// `(address token, uint64 amount, uint32 paidAt)`.
    function test_payments_getterAbi() public {
        vm.warp(1_800_000_000);
        _fund(address(usdt), 5e6);
        _pay(MEMO, address(usdt), 5e6);

        (bool ok, bytes memory ret) =
            address(rpcPay).staticcall(abi.encodeWithSignature("payments(bytes32)", MEMO));
        assertTrue(ok);
        assertEq(ret.length, 96);
        (address token, uint64 amount, uint32 paidAt) = abi.decode(ret, (address, uint64, uint32));
        assertEq(token, address(usdt));
        assertEq(amount, 5e6);
        assertEq(paidAt, 1_800_000_000);
    }

    /// `paidAt` is the timestamp of the paying block and doesn't change afterwards.
    function test_payments_recordsPaidAt() public {
        bytes32 early = keccak256("early");
        bytes32 late = keccak256("late");

        vm.warp(1_800_000_000);
        _fund(address(0), 0.001 ether);
        _pay(early, address(0), 0.001 ether);

        vm.warp(1_800_086_400);
        _fund(address(usdc), 2e6);
        _pay(late, address(usdc), 2e6);

        (,, uint32 earlyAt) = rpcPay.payments(early);
        (,, uint32 lateAt) = rpcPay.payments(late);
        assertEq(earlyAt, 1_800_000_000);
        assertEq(lateAt, 1_800_086_400);
    }

    function testFuzz_payments_paidAt(uint32 timestamp, uint256 kind, uint256 seed) public {
        vm.warp(timestamp);
        (address token, uint256 amount) = _pick(kind, seed);
        _fund(token, amount);
        _pay(MEMO, token, amount);
        (address recordedToken, uint64 recordedAmount, uint32 paidAt) = rpcPay.payments(MEMO);
        assertEq(recordedToken, token);
        assertEq(recordedAmount, amount);
        assertEq(paidAt, timestamp);
    }

    /// The record's casts revert instead of truncating: past 2106 a uint32 timestamp overflows.
    function test_payments_revertsAfterUint32Timestamps() public {
        uint256 tooLate = uint256(type(uint32).max) + 1;
        vm.warp(tooLate);
        _fund(address(0), 0.001 ether);
        vm.expectRevert(
            abi.encodeWithSelector(SafeCast.SafeCastOverflowedUintDowncast.selector, 32, tooLate)
        );
        _pay(MEMO, address(0), 0.001 ether);
    }

    /// Every tier fits in the record's uint64 amount, so SafeCast never rejects a valid payment.
    function test_tiers_fitUint64() public view {
        for (uint256 i; i < ethTiers.length; i++) {
            assertLe(ethTiers[i], type(uint64).max);
        }
        for (uint256 i; i < stableTiers.length; i++) {
            assertLe(stableTiers[i], type(uint64).max);
        }
    }

    // --- paymentsBatch -----------------------------------------------------

    /// Same order as asked, unpaid memos all zero, repeats allowed; called exactly as
    /// `paymentsBatch(bytes32[])`.
    function test_paymentsBatch_mixed() public {
        bytes32 ethMemo = keccak256("batch-eth");
        bytes32 unpaid = keccak256("batch-unpaid");
        bytes32 usdcMemo = keccak256("batch-usdc");

        vm.warp(1_800_000_000);
        _fund(address(0), 0.02 ether);
        _pay(ethMemo, address(0), 0.02 ether);
        vm.warp(1_800_000_600);
        _fund(address(usdc), 50e6);
        _pay(usdcMemo, address(usdc), 50e6);

        bytes32[] memory memos = new bytes32[](4);
        memos[0] = ethMemo;
        memos[1] = unpaid;
        memos[2] = usdcMemo;
        memos[3] = ethMemo;

        (bool ok, bytes memory ret) =
            address(rpcPay).staticcall(abi.encodeWithSignature("paymentsBatch(bytes32[])", memos));
        assertTrue(ok);
        RpcPay.Payment[] memory batch = abi.decode(ret, (RpcPay.Payment[]));

        assertEq(batch.length, 4);
        _assertRecord(batch[0], address(0), 0.02 ether, 1_800_000_000);
        _assertRecord(batch[1], address(0), 0, 0);
        _assertRecord(batch[2], address(usdc), 50e6, 1_800_000_600);
        _assertRecord(batch[3], address(0), 0.02 ether, 1_800_000_000);
    }

    function test_paymentsBatch_empty() public view {
        assertEq(rpcPay.paymentsBatch(new bytes32[](0)).length, 0);
    }

    function testFuzz_paymentsBatch_matchesPayments(bytes32[] calldata memos, uint256 paidMask)
        public
    {
        vm.assume(memos.length <= 32);
        for (uint256 i; i < memos.length; i++) {
            if (memos[i] == bytes32(0) || (paidMask >> i) & 1 == 0) continue;
            (, uint64 already,) = rpcPay.payments(memos[i]);
            if (already != 0) continue; // a repeated memo in the input
            (address token, uint256 amount) = _pick(i, i);
            _fund(token, amount);
            _pay(memos[i], token, amount);
        }
        RpcPay.Payment[] memory batch = rpcPay.paymentsBatch(memos);
        assertEq(batch.length, memos.length);
        for (uint256 i; i < memos.length; i++) {
            (address token, uint64 amount, uint32 paidAt) = rpcPay.payments(memos[i]);
            _assertRecord(batch[i], token, amount, paidAt);
        }
    }

    /// A memo is paid once, whatever token either payment uses (ETH, TOKEN_A, TOKEN_B).
    function test_memoUsed_everyTokenPair() public {
        for (uint256 first; first < 3; first++) {
            for (uint256 second; second < 3; second++) {
                bytes32 memo = keccak256(abi.encode("reuse", first, second));
                (address token1, uint256 amount1) = _pick(first, 0);
                _fund(token1, amount1);
                _pay(memo, token1, amount1);

                (address token2, uint256 amount2) = _pick(second, 1);
                _fund(token2, amount2);
                vm.expectRevert(abi.encodeWithSelector(RpcPay.MemoUsed.selector, memo));
                _pay(memo, token2, amount2);

                _assertPayment(memo, token1, amount1);
                assertEq(_balanceOf(token2, payer), amount2, "rejected payment moved funds");
                _drain(token2);
            }
        }
    }

    function testFuzz_memoUsed_anyToken(
        bytes32 memo,
        uint256 kind1,
        uint256 seed1,
        uint256 kind2,
        uint256 seed2
    ) public {
        vm.assume(memo != bytes32(0));
        (address token1, uint256 amount1) = _pick(kind1, seed1);
        _fund(token1, amount1);
        _pay(memo, token1, amount1);

        (address token2, uint256 amount2) = _pick(kind2, seed2);
        _fund(token2, amount2);
        vm.expectRevert(abi.encodeWithSelector(RpcPay.MemoUsed.selector, memo));
        _pay(memo, token2, amount2);

        _assertPayment(memo, token1, amount1);
        assertEq(_balanceOf(token2, payer), amount2, "rejected payment moved funds");
    }

    // --- sweep -------------------------------------------------------------

    function test_sweep_eth() public {
        vm.deal(address(rpcPay), 1.5 ether); // e.g. from a selfdestruct or block reward
        rpcPay.sweep(address(0));
        assertEq(treasury.balance, 1.5 ether);
        assertEq(address(rpcPay).balance, 0);
    }

    function test_sweep_tokens() public {
        MockUSDC stray = new MockUSDC();
        usdc.mint(address(rpcPay), 7e6); // someone used transfer() instead of payToken()
        usdt.mint(address(rpcPay), 3e6);
        stray.mint(address(rpcPay), 1e6);

        vm.startPrank(makeAddr("anyone"));
        rpcPay.sweep(address(usdc));
        rpcPay.sweep(address(usdt));
        rpcPay.sweep(address(stray));
        vm.stopPrank();

        assertEq(usdc.balanceOf(treasury), 7e6);
        assertEq(usdt.balanceOf(treasury), 3e6);
        assertEq(stray.balanceOf(treasury), 1e6);
        assertEq(usdc.balanceOf(address(rpcPay)), 0);
    }

    function test_sweep_ethRevertsWhenTreasuryRejectsEth() public {
        RpcPay picky = new RpcPay(address(new RejectingTreasury()), address(0), address(0));
        vm.deal(address(picky), 1 ether);
        vm.expectRevert(RpcPay.ForwardFailed.selector);
        picky.sweep(address(0));
    }

    // --- tiers -------------------------------------------------------------

    function test_tiers_exact() public view {
        for (uint256 i; i < ethTiers.length; i++) {
            assertTrue(rpcPay.isEthTier(ethTiers[i]));
            assertFalse(rpcPay.isEthTier(ethTiers[i] - 1));
            assertFalse(rpcPay.isEthTier(ethTiers[i] + 1));
        }
        for (uint256 i; i < stableTiers.length; i++) {
            assertTrue(rpcPay.isStableTier(stableTiers[i]));
            assertFalse(rpcPay.isStableTier(stableTiers[i] - 1));
            assertFalse(rpcPay.isStableTier(stableTiers[i] + 1));
        }
        assertFalse(rpcPay.isEthTier(0));
        assertFalse(rpcPay.isStableTier(0));
    }

    // --- memo model v2 test vectors (the server's and wallet's tests hard-code these) ---

    bytes32 internal constant VECTOR_SECRET =
        0x1111111111111111111111111111111111111111111111111111111111111111;

    function test_memoVectors() public pure {
        bytes32 viewKey = _viewKey(VECTOR_SECRET);
        assertEq(viewKey, 0x1cdf374baadd05bb90fcae2a504ad851382abcdfd94f5aaf1386c6c7471aef0a);

        // Testnets.
        assertEq(
            _memo(viewKey, 11155111, 0),
            0x96d8ae9f552b95d88e676aca85fd396bc8b5e54ed9fb1b5c23e718ae189fcf9d
        );
        assertEq(
            _memo(viewKey, 11155111, 1),
            0xa0fa9baf5150828a23254e61828038f23215806476391ddb1dc6a0845d1224c0
        );
        assertEq(
            _memo(viewKey, 84532, 0),
            0x50670ddd154eaf8220c9a94e8c7929eed839aa2bdca4ec41b6777fb069ac2d8c
        );
        assertEq(
            _memo(viewKey, 84532, 1),
            0xd40b33bbe0a64d9a429acfe2914ec13c0337f91d0dfac51c2648dfa63c6b4980
        );
        assertEq(
            _memo(viewKey, 421614, 0),
            0xfc3aeaac76b9477a6d1d24d909a97ed6f59f6045a9985306b46a023fa7030f5f
        );
        assertEq(
            _memo(viewKey, 421614, 1),
            0x9ed79cd3567cf60112c21d861216d94df5e73004e05ae5b7ac34b6777f192837
        );

        // Mainnets.
        assertEq(
            _memo(viewKey, 1, 0), 0x5e9642ccd51a3646fc92804d8dfb206c99fbbb89987aff9adeddf84f2b6f885b
        );
        assertEq(
            _memo(viewKey, 8453, 0),
            0x54a73d6891420ecadbdea4efc913a009346bdd63106434bb5f0e691c8f2fafb7
        );
        assertEq(
            _memo(viewKey, 42161, 0),
            0x903fb0a3dbac7fbebb4192145ba44151c649d808f0368055787ffa384cf3f1b5
        );
    }

    /// The wallet's flow: derive this chain's memos, find the next unused one with
    /// `paymentsBatch`, pay it, and the next scan moves on. The server reads the same batch.
    function test_memoFlow_nextUnusedMemo() public {
        vm.chainId(84532);
        bytes32 viewKey = _viewKey(VECTOR_SECRET);

        assertEq(_nextUnused(viewKey), 0);
        bytes32 memo0 = _memo(viewKey, block.chainid, 0);
        assertEq(memo0, 0x50670ddd154eaf8220c9a94e8c7929eed839aa2bdca4ec41b6777fb069ac2d8c);
        _fund(address(0), 0.001 ether);
        _pay(memo0, address(0), 0.001 ether);

        assertEq(_nextUnused(viewKey), 1);
        _fund(address(usdc), 5e6);
        _pay(_memo(viewKey, block.chainid, 1), address(usdc), 5e6);

        assertEq(_nextUnused(viewKey), 2);
        RpcPay.Payment[] memory found = rpcPay.paymentsBatch(_memos(viewKey, 0, 20));
        _assertRecord(found[0], address(0), 0.001 ether, block.timestamp);
        _assertRecord(found[1], address(usdc), 5e6, block.timestamp);
        _assertRecord(found[2], address(0), 0, 0);
    }

    function _viewKey(bytes32 accountSecret) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("zxstim-rpc/view/v1", accountSecret));
    }

    function _memo(bytes32 viewKey, uint256 chainId, uint256 n) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("zxstim-rpc/pay/v2", viewKey, chainId, n));
    }

    /// Memos `from` .. `from + count - 1` on this chain.
    function _memos(bytes32 viewKey, uint256 from, uint256 count)
        internal
        view
        returns (bytes32[] memory memos)
    {
        memos = new bytes32[](count);
        for (uint256 i; i < count; i++) {
            memos[i] = _memo(viewKey, block.chainid, from + i);
        }
    }

    /// The first n whose memo is unpaid, scanning in batches of 20.
    function _nextUnused(bytes32 viewKey) internal view returns (uint256) {
        for (uint256 from;; from += 20) {
            RpcPay.Payment[] memory batch = rpcPay.paymentsBatch(_memos(viewKey, from, 20));
            for (uint256 i; i < batch.length; i++) {
                if (batch[i].amount == 0) return from + i;
            }
        }
    }

    // --- helpers -----------------------------------------------------------

    function _mintAndApprove(address token, uint256 amount) internal {
        if (token == address(usdc)) {
            usdc.mint(payer, amount);
            vm.prank(payer);
            usdc.approve(address(rpcPay), amount);
        } else {
            usdt.mint(payer, amount);
            // USDT-style approve: the previous allowance was fully spent (0), so this passes.
            vm.prank(payer);
            usdt.approve(address(rpcPay), amount);
        }
    }

    /// ETH balance for `address(0)`, else the USDC or USDT balance.
    function _balanceOf(address token, address who) internal view returns (uint256) {
        if (token == address(0)) return who.balance;
        return token == address(usdc) ? usdc.balanceOf(who) : usdt.balanceOf(who);
    }

    /// Kind 0 is ETH, 1 is TOKEN_A (USDC), 2 is TOKEN_B (USDT-like); `seed` picks the tier.
    function _pick(uint256 kind, uint256 seed) internal view returns (address, uint256) {
        kind %= 3;
        if (kind == 0) return (address(0), ethTiers[seed % ethTiers.length]);
        return (kind == 1 ? address(usdc) : address(usdt), stableTiers[seed % stableTiers.length]);
    }

    function _fund(address token, uint256 amount) internal {
        if (token == address(0)) vm.deal(payer, amount);
        else _mintAndApprove(token, amount);
    }

    function _pay(bytes32 memo, address token, uint256 amount) internal {
        vm.prank(payer);
        if (token == address(0)) rpcPay.pay{value: amount}(memo);
        else rpcPay.payToken(memo, token, amount);
    }

    /// Empties the payer after a rejected payment: no balance left over, and an allowance of 0
    /// so the next USDT-style approve passes.
    function _drain(address token) internal {
        if (token == address(0)) {
            vm.deal(payer, 0);
            return;
        }
        address sink = makeAddr("sink");
        vm.startPrank(payer);
        if (token == address(usdc)) {
            assertTrue(usdc.transfer(sink, usdc.balanceOf(payer)));
            usdc.approve(address(rpcPay), 0);
        } else {
            usdt.transfer(sink, usdt.balanceOf(payer));
            usdt.approve(address(rpcPay), 0);
        }
        vm.stopPrank();
    }

    /// For a payment made in the current block (or an unpaid memo, when `amount` is 0).
    function _assertPayment(bytes32 memo, address token, uint256 amount) internal view {
        (address recordedToken, uint64 recordedAmount, uint32 paidAt) = rpcPay.payments(memo);
        assertEq(recordedToken, token, "recorded token");
        assertEq(recordedAmount, amount, "recorded amount");
        assertEq(paidAt, amount == 0 ? 0 : block.timestamp, "recorded paidAt");
    }

    function _assertRecord(
        RpcPay.Payment memory record,
        address token,
        uint256 amount,
        uint256 paidAt
    ) internal pure {
        assertEq(record.token, token, "batch token");
        assertEq(record.amount, amount, "batch amount");
        assertEq(record.paidAt, paidAt, "batch paidAt");
    }
}

/// The mock must reproduce the USDT quirks the contract is meant to survive.
contract MockUSDTTest is Test {
    function test_mockUsdt_quirks() public {
        MockUSDT usdt = new MockUSDT();
        address owner = makeAddr("owner");
        address spender = makeAddr("spender");
        usdt.mint(owner, 10e6);

        vm.startPrank(owner);
        usdt.approve(spender, 5e6);
        vm.expectRevert("MockUSDT: reset to 0 first");
        usdt.approve(spender, 6e6);
        usdt.approve(spender, 0);
        usdt.approve(spender, 6e6);
        vm.stopPrank();

        // transfer returns no data at all.
        vm.prank(owner);
        (bool ok, bytes memory ret) =
            address(usdt).call(abi.encodeWithSignature("transfer(address,uint256)", spender, 1e6));
        assertTrue(ok);
        assertEq(ret.length, 0);
    }
}
