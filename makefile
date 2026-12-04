-include .env

# Testnet RPCs default to our own keyless proxy; set them in .env to use another provider.
SEPOLIA_RPC_URL ?= https://rpc.zxstim.com/rpc/sepolia
BASE_SEPOLIA_RPC_URL ?= https://rpc.zxstim.com/rpc/base-sepolia
ARBITRUM_SEPOLIA_RPC_URL ?= https://rpc.zxstim.com/rpc/arbitrum-sepolia

# ACCOUNT is a cast keystore (`cast wallet list`) and SENDER its address.
# --skip-simulation takes gas limits from the node's eth_estimateGas rather than forge's local
# EVM, which can trail a chain's fork: on Sepolia since Oct 2026, forge 1.5.1 put RpcPay's
# deploy at 649k gas against the node's 4.4M, and the transaction ran out of gas.
# No --verify: it often fails while the explorer is still indexing the new contract, so run
# `make verify-<chain>` once the deploy is confirmed.
BROADCAST = --account $(ACCOUNT) --sender $(SENDER) --broadcast --skip-simulation -vvvv

.PHONY: build test-all fmt \
	deploy-mockusdt-sepolia deploy-mockusdt-basesep deploy-mockusdt-arbsep \
	deploy-sepolia deploy-basesep deploy-arbsep \
	verify-mockusdt-sepolia verify-mockusdt-basesep verify-mockusdt-arbsep \
	verify-sepolia verify-basesep verify-arbsep

build:
	forge build

test-all:
	forge test -vvvv

fmt:
	forge fmt

# Tether publishes no testnet token. Deploy MockUSDT first if you want a second token, then
# put its address in <CHAIN>_TOKEN_B in .env.
deploy-mockusdt-sepolia: guard-ACCOUNT guard-SENDER
	forge script script/DeployMockUSDT.s.sol:DeployMockUSDT --rpc-url $(SEPOLIA_RPC_URL) $(BROADCAST)

deploy-mockusdt-basesep: guard-ACCOUNT guard-SENDER
	forge script script/DeployMockUSDT.s.sol:DeployMockUSDT --rpc-url $(BASE_SEPOLIA_RPC_URL) $(BROADCAST)

deploy-mockusdt-arbsep: guard-ACCOUNT guard-SENDER
	forge script script/DeployMockUSDT.s.sol:DeployMockUSDT --rpc-url $(ARBITRUM_SEPOLIA_RPC_URL) $(BROADCAST)

# RpcPay: TREASURY from .env, token A = Circle's testnet USDC, token B = <CHAIN>_TOKEN_B if set.
deploy-sepolia: guard-ACCOUNT guard-SENDER guard-TREASURY
	$(if $(SEPOLIA_TOKEN_B),TOKEN_B=$(SEPOLIA_TOKEN_B)) forge script script/Deploy.s.sol:Deploy --rpc-url $(SEPOLIA_RPC_URL) $(BROADCAST)

deploy-basesep: guard-ACCOUNT guard-SENDER guard-TREASURY
	$(if $(BASE_SEPOLIA_TOKEN_B),TOKEN_B=$(BASE_SEPOLIA_TOKEN_B)) forge script script/Deploy.s.sol:Deploy --rpc-url $(BASE_SEPOLIA_RPC_URL) $(BROADCAST)

deploy-arbsep: guard-ACCOUNT guard-SENDER guard-TREASURY
	$(if $(ARBITRUM_SEPOLIA_TOKEN_B),TOKEN_B=$(ARBITRUM_SEPOLIA_TOKEN_B)) forge script script/Deploy.s.sol:Deploy --rpc-url $(ARBITRUM_SEPOLIA_RPC_URL) $(BROADCAST)

# Mainnets are left out until the token addresses are verified (see script/Deploy.s.sol).

# Verification, after a deploy: takes the contract address and constructor arguments from the
# chain's latest broadcast log, so it needs no wallet. ETHERSCAN_API_KEY is read by forge from
# .env itself (so it's never in argv or make's echo); one Etherscan V2 key covers Etherscan,
# Basescan and Arbiscan. --retries/--delay wait up to 10 minutes for the explorer to index it.
RPCPAY_SCRIPT = Deploy.s.sol
RPCPAY_SOURCE = src/RpcPay.sol:RpcPay
RPCPAY_CTOR = constructor(address,address,address)
MOCKUSDT_SCRIPT = DeployMockUSDT.s.sol
MOCKUSDT_SOURCE = test/mocks/MockUSDT.sol:MockUSDT
MOCKUSDT_CTOR =

# $(call verify,<RPCPAY|MOCKUSDT>,<chain id>,<forge chain name>)
define verify
	@log=broadcast/$($(1)_SCRIPT)/$(2)/run-latest.json; \
	[ -f $$log ] || { echo "No deploy to verify: $$log not found"; exit 1; }; \
	create='[.transactions[] | select(.transactionType == "CREATE")][-1]'; \
	addr=$$(jq -r "$$create.contractAddress" $$log); \
	$(if $($(1)_CTOR),args=$$(cast abi-encode '$($(1)_CTOR)' $$(jq -r "$$create.arguments[]" $$log)) &&) \
	forge verify-contract $$addr $($(1)_SOURCE) --chain $(3) \
		$(if $($(1)_CTOR),--constructor-args $$args) --retries 20 --delay 30 --watch
endef

verify-mockusdt-sepolia: guard-ETHERSCAN_API_KEY
	$(call verify,MOCKUSDT,11155111,sepolia)

verify-mockusdt-basesep: guard-ETHERSCAN_API_KEY
	$(call verify,MOCKUSDT,84532,base-sepolia)

verify-mockusdt-arbsep: guard-ETHERSCAN_API_KEY
	$(call verify,MOCKUSDT,421614,arbitrum-sepolia)

verify-sepolia: guard-ETHERSCAN_API_KEY
	$(call verify,RPCPAY,11155111,sepolia)

verify-basesep: guard-ETHERSCAN_API_KEY
	$(call verify,RPCPAY,84532,base-sepolia)

verify-arbsep: guard-ETHERSCAN_API_KEY
	$(call verify,RPCPAY,421614,arbitrum-sepolia)

# Checked by make itself, so the value never reaches a shell.
guard-%:
	@$(if $($*),:,echo "$* is not set; add it to .env (see .env.example)" && exit 1)
