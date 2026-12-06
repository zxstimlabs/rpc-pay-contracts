# rpc-pay-contracts

The payment contract for [zxstim-rpc](https://github.com/zxstimlabs/eth-rpc): customers buy
prepaid RPC credits by paying a fixed tier in ETH, USDC or USDT on Ethereum, Base or Arbitrum.

`RpcPay` is deliberately tiny: it checks the tier, records the payment under its memo, forwards
the money straight to the treasury, and emits one event. It has **no owner and no upgrades**, and
its only state is one storage slot per payment. The RPC server reads that record with `eth_call`
and does all the accounting off-chain.

## How a payment works

1. The customer's wallet takes the next unused memo for this chain (below).
2. It calls `pay(memo)` with an ETH tier, or `payToken(memo, token, amount)` with a stablecoin
   tier (after approving the contract; a 7702 wallet can batch approve + pay in one transaction).
3. The contract records the payment as `payments[memo] = (token, amount, paidAt)` (`token` =
   `address(0)` for ETH, `paidAt` = block timestamp), forwards the funds to `TREASURY` and emits
   `Paid(bytes32 indexed memo, address indexed token, uint256 amount)`. A memo can be paid only
   once, in any token: paying it again reverts with `MemoUsed(memo)`.
4. That's all the wallet does: it makes no claim call. The next time the account uses the RPC
   server, the server finds the payment and credits it (see [Crediting](#crediting)).

### Memo model (v2)

```
account_secret = 32 bytes, secret (in the zxstim wallet: derived from the seed with BIP-85)
view_key       = keccak256(abi.encodePacked("zxstim-rpc/view/v1", account_secret))
memo           = keccak256(abi.encodePacked("zxstim-rpc/pay/v2", view_key, uint256(chainId), uint256(n)))
```

`abi.encodePacked`: strings as raw UTF-8 bytes with no length prefix, `uint256` as 32 bytes
big-endian. `n` counts 0, 1, 2, … separately on each chain.

- Every payment uses a fresh memo, so payments from one account look unrelated on-chain.
- The wallet pays the next unused memo. It finds it by reading `paymentsBatch` for `n` = 0, 1,
  … in batches of 20 until one comes back unpaid. The server stops at the first batch of 20 with
  nothing paid, so a wallet must never leave 20 unused memos in a row.
- Everything is recoverable from the seed: re-derive `view_key` and scan. No transaction hash
  is needed.
- Ethereum's Keccak-256 (Solidity `keccak256`, viem `keccak256`), **not** NIST SHA3-256.

Test vectors (`test_memoVectors`), with `account_secret = 0x11…11` (32 bytes of `0x11`):

| value | hex |
|---|---|
| `view_key` | `0x1cdf374baadd05bb90fcae2a504ad851382abcdfd94f5aaf1386c6c7471aef0a` |
| Sepolia (11155111), n = 0 | `0x96d8ae9f552b95d88e676aca85fd396bc8b5e54ed9fb1b5c23e718ae189fcf9d` |
| Sepolia (11155111), n = 1 | `0xa0fa9baf5150828a23254e61828038f23215806476391ddb1dc6a0845d1224c0` |
| Base Sepolia (84532), n = 0 | `0x50670ddd154eaf8220c9a94e8c7929eed839aa2bdca4ec41b6777fb069ac2d8c` |
| Base Sepolia (84532), n = 1 | `0xd40b33bbe0a64d9a429acfe2914ec13c0337f91d0dfac51c2648dfa63c6b4980` |
| Arbitrum Sepolia (421614), n = 0 | `0xfc3aeaac76b9477a6d1d24d909a97ed6f59f6045a9985306b46a023fa7030f5f` |
| Arbitrum Sepolia (421614), n = 1 | `0x9ed79cd3567cf60112c21d861216d94df5e73004e05ae5b7ac34b6777f192837` |
| Ethereum (1), n = 0 | `0x5e9642ccd51a3646fc92804d8dfb206c99fbbb89987aff9adeddf84f2b6f885b` |
| Base (8453), n = 0 | `0x54a73d6891420ecadbdea4efc913a009346bdd63106434bb5f0e691c8f2fafb7` |
| Arbitrum One (42161), n = 0 | `0x903fb0a3dbac7fbebb4192145ba44151c649d808f0368055787ffa384cf3f1b5` |

The Base Sepolia n = 0 memo is the develop smoke test's payment: every throwaway develop stack
registers this account and must find exactly that payment.

### Crediting

The server never stores `view_key` in readable form:

- When an API key is registered, the server stores
  `view_key XOR keccak256("zxstim-rpc/seal/v1" ‖ api_key)`, and of the API key only
  `keccak256(api_key)`. A copy of the database can't derive any memo. The API key must be random
  and high-entropy (at least 128 bits), because a guessable key could be found from its stored
  hash and then used to unseal `view_key`.
- When a request arrives with the API key, the server unseals `view_key` in memory and, on each
  chain, calls `paymentsBatch(bytes32[] memos) returns (Payment[])` at the `safe` block tag for
  the account's next memos. It credits new payments once per (chain, memo), then forgets
  `view_key`.

`paymentsBatch` returns the records in the same order as the memos, with unpaid ones all zero.
`payments(bytes32 memo) returns (address token, uint64 amount, uint32 paidAt)` reads a single
memo. `amount == 0` means unpaid. Crediting takes one `eth_call` per chain, with no
`eth_getLogs`. The `Paid` event is still emitted for explorers and for anyone who prefers logs.

**Front-running.** On Ethereum, someone watching the public mempool can copy a pending memo and
pay it first with the smallest tier ($2, or 0.001 ETH). The customer's transaction then reverts
with `MemoUsed`: they keep their funds and lose only gas. The copier's payment is recorded under
the customer's memo, so it's credited to the customer's account. The wallet retries with the next
memo. Base and Arbitrum have no public mempool.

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

Defaults in `script/Deploy.s.sol`; on testnets, override with `TOKEN_A` / `TOKEN_B`.

| Chain | Chain ID | Tokens |
|---|---|---|
| Ethereum | 1 | USDC `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48`, USDT `0xdAC17F958D2ee523a2206206994597C13D831ec7` |
| Base | 8453 | USDC `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` |
| Arbitrum One | 42161 | USDC `0xaf88d065e77c8cC2239327C5EDb3A432268e5831`, USD₮0 `0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9` |
| Sepolia | 11155111 | Circle USDC `0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238` (+ MockUSDT) |
| Base Sepolia | 84532 | Circle USDC `0x036CbD53842c5426634e7929541eC2318f3dCF7e` (+ MockUSDT) |
| Arbitrum Sepolia | 421614 | Circle USDC `0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d` (+ MockUSDT) |

> **Verify every address against the issuer's official page before deploying.** A wrong token
> address can't be fixed after deployment.

Checked on 2026-12-06 against each issuer's page, and on-chain (name, symbol, 6 decimals):

- USDC, all chains: [Circle](https://developers.circle.com/stablecoins/usdc-contract-addresses).
- USDT on Ethereum: [Tether](https://tether.to/en/supported-protocols).
- USD₮0 on Arbitrum: the "Token" entry in [USDT0's deployments](https://docs.usdt0.to/technical-documentation/deployments).
  Tether lists no USDT on Arbitrum. USD₮0 is USDT locked 1:1 on Ethereum and bridged by the
  USDT0 network (Everdawn Labs), not Tether, so it adds that operator's trust on top of Tether's.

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
forge asks for its password. RPCs default to `https://rpc.zxstim.com/rpc/<chain>`.
Then give the deployed address and its deployment block to the RPC server's configuration.

### Mainnets

Set `MAINNET_TREASURY` to a Safe that exists at that address on every chain, or override one
chain with `<CHAIN>_TREASURY`. Then, per chain (`ethereum`, `base`, `arbitrum`):

```sh
make deploy-ethereum
make verify-ethereum
```

`deploy-<chain>` stops unless:

- the treasury is a Safe on that chain: it has code, isn't an EIP-7702 account, and answers
  `getThreshold()`
- `TOKEN_A` / `TOKEN_B` are unset, so the tokens are the checked defaults above

It then prints the treasury's owners and threshold and the dry run's exact settings, including
the address RpcPay will get. It broadcasts only after you type the chain name.

### One address on every chain

`script/Deploy.s.sol` deploys through [CreateX](https://github.com/pcaversaccio/createx)'s
CREATE3 (`0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed`, with the same code on every chain we
use), so RpcPay's address depends only on the deployer (`SENDER`) and the script's `SALT_TAG`,
not on the treasury or tokens. With `SENDER` `0x6FaFF29226219756aa40CE648dbc65FB41DE5F72` and
`SALT_TAG` `RpcPay.v1`, that address is **`0xA429f17A2402ceC6cBBec9253F0a636e2b09Bac2`** on
Ethereum, Base and Arbitrum and on their testnets.

- The salt is `deployer ‖ 0x00 ‖ SALT_TAG`. Because it starts with the deployer's address,
  CreateX accepts it only from the deployer, so nobody else can take the address on any chain.
  The `0x00` turns off CreateX's cross-chain redeploy protection, which would give each chain
  its own address.
- The address doesn't commit to the code, so check what's deployed there with the explorer's
  verified source. Keep the deployer key safe: it could deploy different code at this address on
  a chain where RpcPay isn't deployed yet.
- Each address can be used once per chain. To deploy a new version, change `SALT_TAG`: that
  gives a new address everywhere.
- The script checks that CreateX lands exactly on the predicted address.

The testnet contracts from before this change stay at their old addresses (see the git history
of `broadcast/`). The testnet targets now deploy at the shared address too, and need `TREASURY`
in `.env`.

## License

MIT — see [LICENSE](LICENSE). Every source file carries `SPDX-License-Identifier: MIT`.
