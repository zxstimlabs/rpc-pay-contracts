-include .env

# RPCs default to our own keyless proxy; set them in .env to use another provider.
SEPOLIA_RPC_URL ?= https://rpc.zxstim.com/rpc/sepolia
BASE_SEPOLIA_RPC_URL ?= https://rpc.zxstim.com/rpc/base-sepolia
ARBITRUM_SEPOLIA_RPC_URL ?= https://rpc.zxstim.com/rpc/arbitrum-sepolia
ETHEREUM_RPC_URL ?= https://rpc.zxstim.com/rpc/ethereum
BASE_RPC_URL ?= https://rpc.zxstim.com/rpc/base
ARBITRUM_RPC_URL ?= https://rpc.zxstim.com/rpc/arbitrum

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
	verify-sepolia verify-basesep verify-arbsep \
	deploy-ethereum deploy-base deploy-arbitrum \
	verify-ethereum verify-base verify-arbitrum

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

# Mainnets: tokens are the defaults in script/Deploy.s.sol, checked against the issuers' pages
# (see the README). RpcPay gets the same address on every chain (CREATE3 through CreateX: it
# depends only on SENDER and the script's SALT_TAG); each chain has its own treasury variable,
# since a Safe's address can differ per chain. The deploy stops unless TOKEN_A/TOKEN_B are unset (so .env can't override the
# checked tokens) and <CHAIN>_TREASURY is a Safe on that chain: not an EOA, not an EIP-7702
# account, and answering getThreshold(), because the treasury can never be changed. It then
# prints the dry run's settings and broadcasts only after you type the chain name.
# MAINNET_TREASURY covers every mainnet; set <CHAIN>_TREASURY to use another Safe on one chain.
ETHEREUM_TREASURY ?= $(MAINNET_TREASURY)
BASE_TREASURY ?= $(MAINNET_TREASURY)
ARBITRUM_TREASURY ?= $(MAINNET_TREASURY)

# $(call mainnet_deploy,<ETHEREUM|BASE|ARBITRUM>,<chain name to type>)
define mainnet_deploy
	@set -e; \
	$(if $(TOKEN_A)$(TOKEN_B),echo "TOKEN_A or TOKEN_B is set: remove it from .env so mainnet uses the checked defaults"; exit 1;) \
	rpc='$($(1)_RPC_URL)'; treasury='$($(1)_TREASURY)'; \
	case "$$(cast code $$treasury --rpc-url $$rpc)" in \
		0x) echo "$(1)_TREASURY $$treasury has no code on $(2): it must be a Safe"; exit 1;; \
		0xef0100*) echo "$(1)_TREASURY $$treasury is an EIP-7702 account on $(2): it must be a Safe"; exit 1;; \
	esac; \
	threshold=$$(cast call $$treasury 'getThreshold()(uint256)' --rpc-url $$rpc 2>/dev/null) \
		|| { echo "$(1)_TREASURY $$treasury is not a Safe on $(2) (no getThreshold)"; exit 1; }; \
	owners=$$(cast call $$treasury 'getOwners()(address[])' --rpc-url $$rpc | tr -cd ',' | wc -c); \
	echo "Treasury $$treasury is a Safe on $(2): $$threshold of $$((owners + 1)) owners must sign."; \
	dry=$$(TREASURY=$$treasury forge script script/Deploy.s.sol:Deploy --rpc-url $$rpc \
		--sender $(SENDER) --skip-simulation 2>&1) || { echo "$$dry"; exit 1; }; \
	echo "$$dry" | grep -E '^  (chain id|RpcPay|treasury|token [AB]|deployer)'; \
	printf 'Deploy RpcPay on %s with these settings? They can never be changed. Type "%s" to go on: ' $(2) $(2); \
	read answer; [ "$$answer" = "$(2)" ] || { echo "Aborted: nothing was sent."; exit 1; }; \
	TREASURY=$$treasury forge script script/Deploy.s.sol:Deploy --rpc-url $$rpc $(BROADCAST)
endef

deploy-ethereum: guard-ACCOUNT guard-SENDER guard-ETHEREUM_TREASURY
	$(call mainnet_deploy,ETHEREUM,ethereum)

deploy-base: guard-ACCOUNT guard-SENDER guard-BASE_TREASURY
	$(call mainnet_deploy,BASE,base)

deploy-arbitrum: guard-ACCOUNT guard-SENDER guard-ARBITRUM_TREASURY
	$(call mainnet_deploy,ARBITRUM,arbitrum)

# Verification, after a deploy, needs no wallet. The address is the script's return value in the
# chain's latest broadcast log (RpcPay is created inside CreateX's call, so the log has no CREATE
# of it), and RpcPay's constructor arguments are read back from its public immutables.
# ETHERSCAN_API_KEY is read by forge from .env itself (so it's never in argv or make's echo); one
# Etherscan V2 key covers Etherscan, Basescan and Arbiscan. --retries/--delay wait up to 10
# minutes for the explorer to index the contract.
RPCPAY_SCRIPT = Deploy.s.sol
RPCPAY_SOURCE = src/RpcPay.sol:RpcPay
RPCPAY_RETURN = rpcPay
RPCPAY_CTOR = constructor(address,address,address)
RPCPAY_CTOR_GETTERS = TREASURY TOKEN_A TOKEN_B
MOCKUSDT_SCRIPT = DeployMockUSDT.s.sol
MOCKUSDT_SOURCE = test/mocks/MockUSDT.sol:MockUSDT
MOCKUSDT_RETURN = usdt
MOCKUSDT_CTOR =

# $(call verify,<RPCPAY|MOCKUSDT>,<chain id>,<forge chain name>,<rpc url>)
define verify
	@log=broadcast/$($(1)_SCRIPT)/$(2)/run-latest.json; \
	[ -f $$log ] || { echo "No deploy to verify: $$log not found"; exit 1; }; \
	addr=$$(jq -r '.returns.$($(1)_RETURN).value // empty' $$log); \
	[ -n "$$addr" ] || { echo "No $($(1)_RETURN) address in $$log"; exit 1; }; \
	$(if $($(1)_CTOR),args=$$(cast abi-encode '$($(1)_CTOR)' $$(for getter in $($(1)_CTOR_GETTERS); do \
		cast call $$addr "$$getter()(address)" --rpc-url $(4); done)) &&) \
	forge verify-contract $$addr $($(1)_SOURCE) --chain $(3) \
		$(if $($(1)_CTOR),--constructor-args $$args) --retries 20 --delay 30 --watch
endef

verify-mockusdt-sepolia: guard-ETHERSCAN_API_KEY
	$(call verify,MOCKUSDT,11155111,sepolia,$(SEPOLIA_RPC_URL))

verify-mockusdt-basesep: guard-ETHERSCAN_API_KEY
	$(call verify,MOCKUSDT,84532,base-sepolia,$(BASE_SEPOLIA_RPC_URL))

verify-mockusdt-arbsep: guard-ETHERSCAN_API_KEY
	$(call verify,MOCKUSDT,421614,arbitrum-sepolia,$(ARBITRUM_SEPOLIA_RPC_URL))

verify-sepolia: guard-ETHERSCAN_API_KEY
	$(call verify,RPCPAY,11155111,sepolia,$(SEPOLIA_RPC_URL))

verify-basesep: guard-ETHERSCAN_API_KEY
	$(call verify,RPCPAY,84532,base-sepolia,$(BASE_SEPOLIA_RPC_URL))

verify-arbsep: guard-ETHERSCAN_API_KEY
	$(call verify,RPCPAY,421614,arbitrum-sepolia,$(ARBITRUM_SEPOLIA_RPC_URL))

verify-ethereum: guard-ETHERSCAN_API_KEY
	$(call verify,RPCPAY,1,mainnet,$(ETHEREUM_RPC_URL))

verify-base: guard-ETHERSCAN_API_KEY
	$(call verify,RPCPAY,8453,base,$(BASE_RPC_URL))

verify-arbitrum: guard-ETHERSCAN_API_KEY
	$(call verify,RPCPAY,42161,arbitrum,$(ARBITRUM_RPC_URL))

# Checked by make itself, so the value never reaches a shell.
guard-%:
	@$(if $($*),:,echo "$* is not set; add it to .env (see .env.example)" && exit 1)
