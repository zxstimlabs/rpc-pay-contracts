# rpc-pay-contracts

The payment contract for [zxstim-rpc](https://github.com/zxstimlabs/eth-rpc): customers buy
prepaid RPC credits by paying a fixed tier in ETH, USDC or USDT on Ethereum, Base or Arbitrum.

`RpcPay` is deliberately tiny: it checks the tier, records the payment under its memo, forwards
the money straight to the treasury, and emits one event. It has **no owner and no upgrades**, and
its only state is one storage slot per payment. The RPC server reads that record with `eth_call`
and does all the accounting off-chain.

## How a payment works

1. The customer's wallet derives a one-time memo from its account secret (below).
2. It calls `pay(memo)` with an ETH tier, or `payToken(memo, token, amount)` with a stablecoin
   tier (after approving the contract; a 7702 wallet can batch approve + pay in one transaction).
3. The contract records the payment as `payments[memo] = (token, amount, paidAt)` (`token` =
   `address(0)` for ETH, `paidAt` = block timestamp), forwards the funds to `TREASURY` and emits
   `Paid(bytes32 indexed memo, address indexed token, uint256 amount)`. A memo can be paid only
   once, in any token: paying it again reverts with `MemoUsed(memo)`.
4. Once the payment is confirmed, the wallet claims it from the RPC server by revealing the
   memo's secret (see [Claiming](#claiming)). The server credits the account and forgets which
   payment it came from.

### Memo model

> The memo derivation and the claim flow below are being replaced by a design with no claim
> call, in which the server derives an account's memos itself and finds its payments with
> `paymentsBatch`. The contract doesn't depend on the derivation. This section will change once
> that design is final.

```
account_secret = 32 bytes (in the zxstim wallet: derived from the seed with BIP-85)
account_id     = keccak256(abi.encodePacked("zxstim-rpc/account/v1", account_secret))
secret_n       = keccak256(abi.encodePacked(account_secret, "zxstim-rpc/pay/v1", uint256(n)))
memo_n         = keccak256(abi.encodePacked(secret_n))        ← the only value on-chain
```

- A fresh `n` per payment, so payments from one account look unrelated on-chain.
- Claiming needs `secret_n`; copying a memo from the chain is useless.
- Everything is recoverable from the seed: re-derive the memos and claim them. No transaction
  hash is needed.
- Ethereum's Keccak-256 (Solidity `keccak256`, viem `keccak256`), **not** NIST SHA3-256.

Test vectors (`test_memoVectors`), with `account_secret = 0x11…11` (32 bytes of `0x11`):

| value | hex |
|---|---|
| `account_id` | `0x0363c4eebeccc707e44b819fa9dfe2df56f4e9ed7b656c8580c0611c22a9df5f` |
| `secret_0` | `0xac650f8aa93b37c10812ee360ce77fdf5d780b56f6341b946537505f9f67e445` |
| `memo_0` | `0xc5e67ffdd63e0e0ba0977564cf874f137c18fb138ea3153835c39a1c375d5541` |
| `secret_1` | `0x6d854620608c0a2a508bf60adfdb9e3825e166998fd676930491cc5bb9f30773` |
| `memo_1` | `0xc0956daae27e9aeed384c87421c18907c44371612ba8172b68ae707a96039115` |

### Claiming

1. The wallet reveals `secret_n` to the RPC server.
2. The server computes `memo = keccak256(secret_n)` and, on each chain, calls
   `payments(bytes32 memo) returns (address token, uint64 amount, uint32 paidAt)` at the `safe`
   block tag. `amount == 0` means unpaid. `token` is `address(0)` for ETH.
3. The server credits the account once per memo.

The claim takes one `eth_call` per chain, with no `eth_getLogs` and no transaction hash.
`paymentsBatch(bytes32[] memos) returns (Payment[])` reads many memos in one call, in the same
order, with unpaid ones all zero. A wallet can use it to find its next unused memo. The `Paid`
event is still emitted for explorers and for anyone who prefers logs.

**Front-running.** On Ethereum, someone watching the public mempool can copy a pending memo and
pay it first with the smallest tier ($2, or 0.001 ETH). The customer's transaction then reverts
with `MemoUsed`: they keep their funds and lose only gas. The copier's payment is recorded under
the customer's memo, so the customer can claim it. The wallet retries with the next memo.
Base and Arbitrum have no public mempool.

## Tiers

Only these exact amounts are accepted, so payment amounts don't single anyone out.

| | Tiers |
|---|---|
| Stablecoins (6 decimals) | $2, $5, $10, $50, $100 |
| ETH | 0.001, 0.002, 0.005, 0.01, 0.02, 0.05 ETH |

The server converts ETH payments to credits at the Chainlink ETH/USD price at the payment's
`paidAt` (its block timestamp).
Changing the tiers means deploying a new contract.

## Treasury

`TREASURY` is fixed at deployment. **Make it a Safe**: if a signer key is lost or leaked, rotate
the Safe's signers and the treasury address stays the same. Redeploying with a new treasury is
for planned changes only, because an old contract keeps forwarding to its old treasury for as
long as anyone pays it.

`sweep(token)` (callable by anyone) moves stray funds to the treasury, e.g. tokens someone sent
with a plain `transfer()` instead of `payToken`. Plain ETH sends revert (no `receive`).

## Accepted tokens per chain

Defaults in `script/Deploy.s.sol`; override with `TOKEN_A` / `TOKEN_B`.

| Chain | Chain ID | Tokens |
|---|---|---|
| Ethereum | 1 | USDC `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48`, USDT `0xdAC17F958D2ee523a2206206994597C13D831ec7` |
| Base | 8453 | USDC `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` |
| Arbitrum One | 42161 | USDT `0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9` (optional USDC `0xaf88d065e77c8cC2239327C5EDb3A432268e5831`) |
| Sepolia | 11155111 | Circle USDC `0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238` (+ MockUSDT) |
| Base Sepolia | 84532 | Circle USDC `0x036CbD53842c5426634e7929541eC2318f3dCF7e` (+ MockUSDT) |
| Arbitrum Sepolia | 421614 | Circle USDC `0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d` (+ MockUSDT) |

> **Verify every address against the issuer's official page (Circle, Tether) before deploying.**
> A wrong token address can't be fixed after deployment.

Tether publishes no testnet token. `test/mocks/MockUSDT.sol` reproduces Ethereum USDT's quirks
(no return values, `approve` reverts when changing a non-zero allowance); deploy it on testnets
with `script/DeployMockUSDT.s.sol` and pass it as `TOKEN_B`.

## Develop

```sh
forge build
forge test -vv
forge fmt
```

Fork tests run against the real Ethereum USDC/USDT and skip themselves unless `FORK_RPC_URL` is set:

```sh
FORK_RPC_URL=<ethereum mainnet rpc> forge test --match-path 'test/fork/*' -vv
```

Pinned: solc 0.8.39, EVM `cancun`, OpenZeppelin Contracts v5.7.0, forge-std v1.17.0.

## Deploy

Copy `.env.example` to `.env` and fill in `ACCOUNT`, `SENDER`, `ETHERSCAN_API_KEY` and
`TREASURY`. Then, per testnet (`sepolia`, `basesep`, `arbsep`):

```sh
make deploy-mockusdt-sepolia   # optional second token; put its address in SEPOLIA_TOKEN_B
make deploy-sepolia            # RpcPay with Circle's testnet USDC (+ SEPOLIA_TOKEN_B)
make verify-sepolia            # once the deploy is confirmed (verify-mockusdt-sepolia for MockUSDT)
```

Deploys don't verify: Etherscan often fails to verify a contract it hasn't indexed yet. The
`verify-*` targets read the address and constructor arguments from the chain's latest broadcast
log, so they need no wallet and can be rerun.

`ACCOUNT` is a cast keystore (`cast wallet import`), so the key is never on the command line;
forge asks for its password. Testnet RPCs default to `https://rpc.zxstim.com/rpc/<chain>`.
Then give the deployed address and its deployment block to the RPC server's configuration.

## License

MIT — see [LICENSE](LICENSE). Every source file carries `SPDX-License-Identifier: MIT`.
