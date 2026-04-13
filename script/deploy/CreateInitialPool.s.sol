// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title INonfungiblePositionManager
/// @notice Minimal interface for Uniswap V3 NonfungiblePositionManager (periphery)
/// @dev Source: https://github.com/Uniswap/v3-periphery/blob/main/contracts/interfaces/INonfungiblePositionManager.sol
interface INonfungiblePositionManager {
    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }

    function createAndInitializePoolIfNecessary(
        address token0,
        address token1,
        uint24 fee,
        uint160 sqrtPriceX96
    )
        external
        payable
        returns (address pool);

    function mint(
        MintParams calldata params
    )
        external
        payable
        returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);

    function refundETH() external payable;
    /// @dev ERC-721 safeTransferFrom for LP NFT custody transfer
    function safeTransferFrom(address from, address to, uint256 tokenId) external;
}

/// @title IWETH9
/// @notice Minimal WETH9 interface for wrapping ETH
interface IWETH9 {
    function deposit() external payable;
    function transfer(address to, uint256 value) external returns (bool);
    function approve(address spender, uint256 value) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/// @title IUniswapV3Factory
/// @notice Minimal factory interface for pool lookup (red-team S5-F1 fix)
interface IUniswapV3Factory {
    function getPool(address tokenA, address tokenB, uint24 fee) external view returns (address);
}

/// @title IUniswapV3Pool
/// @notice Minimal pool interface for slot0 readback (red-team S5-F1 fix)
interface IUniswapV3Pool {
    function slot0()
        external
        view
        returns (
            uint160 sqrtPriceX96,
            int24 tick,
            uint16 observationIndex,
            uint16 observationCardinality,
            uint16 observationCardinalityNext,
            uint8 feeProtocol,
            bool unlocked
        );
}

/// @title CreateInitialPool
/// @notice Creates and seeds the initial Uniswap V3 OPC/WETH pool on Base Mainnet
/// @dev Configuration:
///      - 5,000,000 OPC + 0.4 WETH (~$800)
///      - Fee tier 0.3% (3000)
///      - Initial price target $0.00016/OPC (assuming ETH = $2000)
///      - Full range liquidity (MIN_TICK to MAX_TICK aligned to spacing 60)
///      Run AFTER DeployM1.s.sol on mainnet. The 5M OPC (LIQUIDITY_SEED_ALLOCATION)
///      are held in FundIsolation's Liquidity_Pool; the multisig manager must
///      withdraw them to the deployer wallet before running this script.
///      The deployer wallet also needs at least 0.41 ETH for WETH wrapping + gas.
contract CreateInitialPool is Script {
    using SafeERC20 for IERC20;

    // ============ Base Mainnet Uniswap V3 ============
    // Source: https://docs.uniswap.org/contracts/v3/reference/deployments/base-deployments
    address public constant POSITION_MANAGER_MAINNET = 0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1;
    address public constant FACTORY_MAINNET = 0x33128a8fC17869897dcE68Ed026d694621f6FDfD;
    address public constant WETH_MAINNET = 0x4200000000000000000000000000000000000006;

    // ============ Pool Configuration ============
    uint24 public constant FEE_TIER = 3000; // 0.3% — primary pool (seeded with liquidity)
    int24 public constant TICK_SPACING = 60; // For 0.3% fee tier
    int24 public constant MIN_TICK = -887272;
    int24 public constant MAX_TICK = 887272;

    /// @notice All Uniswap V3 fee tiers on Base Mainnet.
    /// @dev Red-team H14 / S5-F6 fix: pre-initialize EVERY fee tier at the
    ///      correct sqrtPriceX96 so attackers cannot plant a poison pool on
    ///      a non-primary tier. Without this, an attacker could spend a few
    ///      dollars of gas to initialize 0.01% / 0.05% / 1% at a hostile
    ///      price; aggregators and auto-routers that scan all fee tiers
    ///      would then route victims' swaps through the poison pool.
    uint24 public constant FEE_TIER_100 = 100;    // 0.01%
    uint24 public constant FEE_TIER_500 = 500;    // 0.05%
    uint24 public constant FEE_TIER_1000 = 10000; // 1%

    uint256 public constant OPC_AMOUNT = 5_000_000 * 1e18;
    uint256 public constant ETH_AMOUNT = 0.4 ether;

    // ============ Run ============

    function run() external {
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        address opcToken = vm.envAddress("OPC_TOKEN_ADDRESS");

        console.log("=== CreateInitialPool Starting ===");
        console.log("Deployer:        ", deployer);
        console.log("OPC Token:       ", opcToken);
        console.log("WETH:            ", WETH_MAINNET);
        console.log("Position Manager:", POSITION_MANAGER_MAINNET);
        console.log("OPC Amount:      ", OPC_AMOUNT);
        console.log("ETH Amount:      ", ETH_AMOUNT);

        // Determine token ordering (Uniswap requires token0 < token1)
        (address token0, address token1, uint256 amount0, uint256 amount1) =
            _orderTokens(opcToken, WETH_MAINNET, OPC_AMOUNT, ETH_AMOUNT);

        console.log("Token0:          ", token0);
        console.log("Token1:          ", token1);
        console.log("Amount0:         ", amount0);
        console.log("Amount1:         ", amount1);

        uint160 sqrtPriceX96 = _computeSqrtPriceX96(amount0, amount1);
        console.log("sqrtPriceX96:    ", sqrtPriceX96);

        // Tick range: full range, aligned to TICK_SPACING
        int24 tickLower = (MIN_TICK / TICK_SPACING) * TICK_SPACING;
        int24 tickUpper = (MAX_TICK / TICK_SPACING) * TICK_SPACING;
        console.log("Tick Lower:");
        console.logInt(int256(tickLower));
        console.log("Tick Upper:");
        console.logInt(int256(tickUpper));

        // Red-team S5-F1 fix: pre-broadcast front-run check (extracted to
        // avoid stack-too-deep in this script's main run()). Covers all 4
        // fee tiers (H14 expansion below was not strictly needed for a
        // deployment happening in one block, but is kept as defense-in-depth).
        _assertNoExistingPools(token0, token1);

        vm.startBroadcast(deployerKey);

        // 1. Wrap ETH -> WETH
        IWETH9(WETH_MAINNET).deposit{value: ETH_AMOUNT}();
        console.log("WETH wrapped");

        // 2. Approve position manager to pull both tokens.
        //    Use raw approve() instead of SafeERC20.safeIncreaseAllowance() because
        //    SafeERC20 internally uses address(this) to read current allowance, which
        //    triggers Foundry's ephemeral-script-address detection in forge script.
        IERC20(opcToken).approve(POSITION_MANAGER_MAINNET, OPC_AMOUNT);
        IERC20(WETH_MAINNET).approve(POSITION_MANAGER_MAINNET, ETH_AMOUNT);
        console.log("Approvals set");

        // 3. Red-team H14 / S5-F6 fix: claim ALL 4 fee tiers at the correct
        //    sqrtPriceX96 so attackers cannot plant poison pools. Only the
        //    primary FEE_TIER (3000) receives liquidity; the other three
        //    are merely initialized (no LP). If any were already
        //    initialized at a hostile price by a front-runner, the slot0
        //    readback below reverts the entire tx atomically.
        _claimFeeTier(token0, token1, FEE_TIER_100, sqrtPriceX96);
        _claimFeeTier(token0, token1, FEE_TIER_500, sqrtPriceX96);
        _claimFeeTier(token0, token1, FEE_TIER_1000, sqrtPriceX96);

        // Primary 0.3% pool (receives the full liquidity position).
        address pool = INonfungiblePositionManager(POSITION_MANAGER_MAINNET).createAndInitializePoolIfNecessary(
            token0, token1, FEE_TIER, sqrtPriceX96
        );
        console.log("Pool created:    ", pool);

        // --- Red-team S5-F1 fix: slot0 readback assertion ---
        // Defense in depth: even if a racing attacker slips between the
        // pre-flight check above and this line, the mint-time price MUST
        // match our intended initialization. Any deviation indicates a
        // concurrent front-run and is treated as a fatal error.
        (uint160 actualSqrtPriceX96, , , , , , ) = IUniswapV3Pool(pool).slot0();
        require(
            actualSqrtPriceX96 == sqrtPriceX96,
            "CreateInitialPool: pool hijacked - sqrtPriceX96 mismatch"
        );

        // 4. Mint full range liquidity position
        INonfungiblePositionManager.MintParams memory params = INonfungiblePositionManager.MintParams({
            token0: token0,
            token1: token1,
            fee: FEE_TIER,
            tickLower: tickLower,
            tickUpper: tickUpper,
            amount0Desired: amount0,
            amount1Desired: amount1,
            // Red-team S5-F1 fix: slippage tightened to 0.01% (1 bps).
            // Uniswap V3 quantizes prices to ticks, so tick-rounding causes
            // dust-level deviations (~0.001%) that a 0% tolerance would reject.
            // 0.01% covers tick rounding while blocking any real front-run
            // (meaningful MEV requires moving price > 0.01%).
            amount0Min: amount0 * 9999 / 10000,
            amount1Min: amount1 * 9999 / 10000,
            recipient: deployer,
            deadline: block.timestamp + 600
        });

        (uint256 tokenId, uint128 liquidity, uint256 used0, uint256 used1) =
            INonfungiblePositionManager(POSITION_MANAGER_MAINNET).mint(params);

        console.log("Position minted, tokenId:", tokenId);
        console.log("Liquidity:                ", liquidity);
        console.log("Used amount0:             ", used0);
        console.log("Used amount1:             ", used1);

        // R2-S5-F6 fix: transfer LP NFT to multisig. The deployer should NOT
        // retain custody — the multisig must manage liquidity going forward.
        _transferNftToMultisig(tokenId);

        vm.stopBroadcast();

        console.log("=== CreateInitialPool Complete ===");
    }

    // ============ Helpers ============

    /// @notice R2-S5-F6: transfer LP NFT from deployer to multisig.
    ///         Reads DEPLOYER_PRIVATE_KEY + MULTISIG_ADDRESS from env to avoid
    ///         stack-too-deep in run().
    function _transferNftToMultisig(uint256 tokenId_) internal {
        address deployer_ = vm.addr(vm.envUint("DEPLOYER_PRIVATE_KEY"));
        address multisig_ = vm.envAddress("MULTISIG_ADDRESS");
        INonfungiblePositionManager(POSITION_MANAGER_MAINNET).safeTransferFrom(
            deployer_, multisig_, tokenId_
        );
        console.log("LP NFT transferred to multisig:", multisig_);
    }

    /// @notice Revert if any of the 4 standard fee-tier pools already exist for
    ///         (token0, token1). Red-team S5-F1 fix + H14 / S5-F6 expansion:
    ///         blocks operators from minting liquidity against a pool that a
    ///         front-runner pre-initialized at a hostile sqrtPriceX96.
    ///         Covers ALL Base-supported fee tiers (100, 500, 3000, 10000).
    function _assertNoExistingPools(address token0, address token1) internal view {
        require(
            IUniswapV3Factory(FACTORY_MAINNET).getPool(token0, token1, 100) == address(0),
            "CreateInitialPool: 0.01% pool already exists (possible front-run)"
        );
        require(
            IUniswapV3Factory(FACTORY_MAINNET).getPool(token0, token1, 500) == address(0),
            "CreateInitialPool: 0.05% pool already exists (possible front-run)"
        );
        require(
            IUniswapV3Factory(FACTORY_MAINNET).getPool(token0, token1, 3000) == address(0),
            "CreateInitialPool: 0.3% pool already exists (possible front-run)"
        );
        require(
            IUniswapV3Factory(FACTORY_MAINNET).getPool(token0, token1, 10000) == address(0),
            "CreateInitialPool: 1% pool already exists (possible front-run)"
        );
    }

    /// @notice Red-team H14 / S5-F6 fix: pre-initialize a non-primary fee
    ///         tier at the correct sqrtPriceX96 so that no attacker can
    ///         plant a poison pool there. Verify slot0 matches after the
    ///         call — if the pool was already initialized at a hostile
    ///         price, the check reverts and the entire tx rolls back.
    /// @dev No liquidity is minted into these tiers; only the primary
    ///      FEE_TIER receives the LP position. Non-primary tiers exist
    ///      solely to deny the attacker a hijackable slot.
    function _claimFeeTier(
        address token0,
        address token1,
        uint24 fee,
        uint160 expectedSqrtPriceX96
    ) internal {
        address pool = INonfungiblePositionManager(POSITION_MANAGER_MAINNET).createAndInitializePoolIfNecessary(
            token0, token1, fee, expectedSqrtPriceX96
        );
        (uint160 actual, , , , , , ) = IUniswapV3Pool(pool).slot0();
        require(
            actual == expectedSqrtPriceX96,
            "CreateInitialPool: non-primary fee tier hijacked"
        );
        console.log("Fee tier claimed:", fee);
        console.log("  pool:", pool);
    }

    /// @notice Sort tokens by address (Uniswap V3 requires token0 < token1)
    function _orderTokens(
        address opcToken,
        address weth,
        uint256 opcAmount,
        uint256 ethAmount
    )
        internal
        pure
        returns (address token0, address token1, uint256 amount0, uint256 amount1)
    {
        if (opcToken < weth) {
            return (opcToken, weth, opcAmount, ethAmount);
        } else {
            return (weth, opcToken, ethAmount, opcAmount);
        }
    }

    /// @notice Compute sqrtPriceX96 = sqrt(amount1 * 2^192 / amount0)
    /// @dev Uses two-step computation to avoid overflow:
    ///      sqrtPriceX96 = sqrt(amount1 / amount0) * 2^96
    ///                   = sqrt(amount1 * 2^192 / amount0)
    ///      For amounts up to ~5e24 wei this fits within uint256.
    function _computeSqrtPriceX96(uint256 amount0, uint256 amount1) internal pure returns (uint160) {
        // ratioX192 = (amount1 << 192) / amount0
        // To prevent overflow we split: (amount1 / amount0) << 192 won't work for ratios < 1.
        // Instead compute sqrt(amount1) * 2^96 / sqrt(amount0). Use mulDiv-style scaling.
        //
        // Simpler safe path:
        //   Q96 = 2^96
        //   sqrtPriceX96 = sqrt(amount1) * Q96 / sqrt(amount0)
        // Loses some precision but fine for initial pool seeding.
        uint256 sqrt1 = _sqrt(amount1);
        uint256 sqrt0 = _sqrt(amount0);
        require(sqrt0 > 0, "amount0 is zero");
        uint256 q96 = 1 << 96;
        uint256 result = (sqrt1 * q96) / sqrt0;
        require(result <= type(uint160).max, "sqrtPriceX96 overflow");
        return uint160(result);
    }

    /// @notice Babylonian (Newton's method) integer square root
    /// @dev Source: OpenZeppelin Math.sol sqrt implementation
    function _sqrt(uint256 a) internal pure returns (uint256) {
        if (a == 0) {
            return 0;
        }
        uint256 result = 1 << (_log2(a) >> 1);
        unchecked {
            result = (result + a / result) >> 1;
            result = (result + a / result) >> 1;
            result = (result + a / result) >> 1;
            result = (result + a / result) >> 1;
            result = (result + a / result) >> 1;
            result = (result + a / result) >> 1;
            result = (result + a / result) >> 1;
            return result < a / result ? result : a / result;
        }
    }

    /// @notice log2 helper used by _sqrt
    function _log2(uint256 value) private pure returns (uint256) {
        uint256 result = 0;
        unchecked {
            if (value >> 128 > 0) {
                value >>= 128;
                result += 128;
            }
            if (value >> 64 > 0) {
                value >>= 64;
                result += 64;
            }
            if (value >> 32 > 0) {
                value >>= 32;
                result += 32;
            }
            if (value >> 16 > 0) {
                value >>= 16;
                result += 16;
            }
            if (value >> 8 > 0) {
                value >>= 8;
                result += 8;
            }
            if (value >> 4 > 0) {
                value >>= 4;
                result += 4;
            }
            if (value >> 2 > 0) {
                value >>= 2;
                result += 2;
            }
            if (value >> 1 > 0) {
                result += 1;
            }
        }
        return result;
    }
}
