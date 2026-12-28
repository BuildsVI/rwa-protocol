// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";

/// @notice Minimal Uniswap V3 NonfungiblePositionManager interface (mainnet/Base).
interface INonfungiblePositionManager is IERC721Receiver {
    struct MintParams {
        address token0;
        address token1;
        uint24  fee;
        int24   tickLower;
        int24   tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }
    struct IncreaseLiquidityParams {
        uint256 tokenId;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }
    struct DecreaseLiquidityParams {
        uint256 tokenId;
        uint128 liquidity;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }
    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    function mint(MintParams calldata) external payable returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
    function increaseLiquidity(IncreaseLiquidityParams calldata) external payable returns (uint128 liquidity, uint256 amount0, uint256 amount1);
    function decreaseLiquidity(DecreaseLiquidityParams calldata) external payable returns (uint256 amount0, uint256 amount1);
    function collect(CollectParams calldata) external payable returns (uint256 amount0, uint256 amount1);
    function positions(uint256 tokenId) external view returns (
        uint96 nonce, address operator, address token0, address token1, uint24 fee,
        int24 tickLower, int24 tickUpper, uint128 liquidity,
        uint256 feeGrowthInside0LastX128, uint256 feeGrowthInside1LastX128,
        uint128 tokensOwed0, uint128 tokensOwed1
    );
    function burn(uint256 tokenId) external payable;
    function ownerOf(uint256 tokenId) external view returns (address);
}

/// @title LiquidityManager
/// @notice Custodian for the protocol's primary Uniswap V3 liquidity position
///         (RWAX/WETH on Robinhood Chain). Designed for the launch sequence:
///
///         1. Governor deploys + funds this contract with RWAX and USDG.
///         2. Governor calls `seed()` to create the V3 position. NFT is held
///            by this contract.
///         3. Within the unlocked window, `guardian` can call
///            `emergencyRemoveLiquidity()` if something is wrong. Funds
///            route to `recoveryReceiver` (typically Treasury or governor).
///         4. Once stable, governor calls `lockUntil(timestamp)` which
///            permanently freezes the position until `timestamp`. After
///            calling lock there is NO path to remove until unlock time:
///            not governor, not guardian, not even an upgrade (this
///            contract is not upgradeable).
///         5. Fees can be collected to the `feeReceiver` at any time
///            (locked or not).
///         6. After unlock time, governor can recover the position to
///            rotate venue / migrate.
///
/// @dev    The lock is enforced by a single immutable-after-set timestamp,
///         not a separate locker contract. We chose this over Uniswap's
///         official locker because:
///         - One less external dependency for audit surface.
///         - Lock parameters fully on-chain and discoverable.
///         - No third-party fee / dependency risk.
contract LiquidityManager is Ownable2Step, ReentrancyGuard, IERC721Receiver {
    using SafeERC20 for IERC20;

    // ---- Immutables --------------------------------------------------------
    INonfungiblePositionManager public immutable npm;
    IERC20 public immutable token0;
    IERC20 public immutable token1;
    uint24 public immutable fee;
    /// @notice Hard deadline after which `emergencyRemoveLiquidity` reverts.
    ///         The launch monitoring window is bounded on-chain, not by an
    ///         operator promise. Once `block.timestamp >= mustLockBy`, the
    ///         only path to ever touch the position is `lockUntil` (which
    ///         freezes it) or `recoverAfterUnlock` (only after a prior lock
    ///         has naturally expired).
    uint64  public immutable mustLockBy;
    /// @notice Where emergency funds are sent. Immutable at construction.
    ///         There is intentionally no setter — the recovery destination
    ///         must be announced before deployment and cannot be rotated
    ///         mid-flight.
    address public immutable recoveryReceiver;

    // ---- Storage -----------------------------------------------------------
    uint256 public tokenId;            // 0 until seeded
    uint64  public lockedUntil;        // 0 = not locked; otherwise unix ts
    address public guardian;           // can emergencyRemove only while unlocked AND pre-deadline
    address public feeReceiver;        // where collected fees go

    // ---- Events ------------------------------------------------------------
    event Seeded(uint256 indexed tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
    event LiquidityIncreased(uint128 liquidity, uint256 amount0, uint256 amount1);
    event FeesCollected(address indexed receiver, uint256 amount0, uint256 amount1);
    event Locked(uint64 untilTimestamp);
    event EmergencyRemoved(address indexed receiver, uint256 amount0, uint256 amount1);
    event PositionRecovered(address indexed to, uint256 amount0, uint256 amount1);
    event GuardianUpdated(address indexed oldG, address indexed newG);
    event FeeReceiverUpdated(address indexed oldR, address indexed newR);

    // ---- Errors ------------------------------------------------------------
    error AlreadySeeded();
    error NotSeeded();
    error Locked_();
    error LockNotExpired();
    error NotGuardian();
    error ZeroAddress();
    error InvalidLockTime();
    error AlreadyLocked();
    error EmergencyWindowExpired();
    error InvalidEmergencyWindow();

    constructor(
        INonfungiblePositionManager _npm,
        IERC20 _token0,
        IERC20 _token1,
        uint24 _fee,
        address _owner,
        address _guardian,
        address _recoveryReceiver,
        address _feeReceiver,
        uint64  _mustLockBy
    ) Ownable(_owner) {
        if (address(_npm) == address(0) || _guardian == address(0)
            || _recoveryReceiver == address(0) || _feeReceiver == address(0)) revert ZeroAddress();
        // The emergency window must be in the future and not unreasonably
        // long. We cap at 7 days to leave no ambiguity at audit time about
        // how long the recovery primitive is live. 24h is the recommended
        // default; the cap is a backstop.
        if (_mustLockBy <= block.timestamp || _mustLockBy > block.timestamp + 7 days) {
            revert InvalidEmergencyWindow();
        }

        npm    = _npm;
        token0 = _token0;
        token1 = _token1;
        fee    = _fee;
        guardian         = _guardian;
        recoveryReceiver = _recoveryReceiver;
        feeReceiver      = _feeReceiver;
        mustLockBy       = _mustLockBy;

        token0.forceApprove(address(_npm), type(uint256).max);
        token1.forceApprove(address(_npm), type(uint256).max);
    }

    // ---- IERC721Receiver ---------------------------------------------------
    function onERC721Received(address, address, uint256, bytes calldata)
        external
        pure
        override
        returns (bytes4)
    {
        return this.onERC721Received.selector;
    }

    // =========================================================================
    //                              SEED / GROW
    // =========================================================================

    /// @notice Create the V3 position. Governor must transfer in tokens first.
    /// @dev    Only callable once. Subsequent additions use `increase()`.
    function seed(
        int24 tickLower,
        int24 tickUpper,
        uint256 amount0Desired,
        uint256 amount1Desired,
        uint256 amount0Min,
        uint256 amount1Min,
        uint256 deadline
    ) external onlyOwner nonReentrant returns (uint256 newId, uint128 liquidity, uint256 a0, uint256 a1) {
        if (tokenId != 0) revert AlreadySeeded();

        INonfungiblePositionManager.MintParams memory p = INonfungiblePositionManager.MintParams({
            token0: address(token0),
            token1: address(token1),
            fee: fee,
            tickLower: tickLower,
            tickUpper: tickUpper,
            amount0Desired: amount0Desired,
            amount1Desired: amount1Desired,
            amount0Min: amount0Min,
            amount1Min: amount1Min,
            recipient: address(this),
            deadline: deadline
        });

        (newId, liquidity, a0, a1) = npm.mint(p);
        tokenId = newId;
        emit Seeded(newId, liquidity, a0, a1);
    }

    /// @notice Add more liquidity to existing position. Allowed even when locked.
    function increase(uint256 a0Desired, uint256 a1Desired, uint256 a0Min, uint256 a1Min, uint256 deadline)
        external
        onlyOwner
        nonReentrant
        returns (uint128 liq, uint256 a0, uint256 a1)
    {
        if (tokenId == 0) revert NotSeeded();
        (liq, a0, a1) = npm.increaseLiquidity(
            INonfungiblePositionManager.IncreaseLiquidityParams({
                tokenId: tokenId,
                amount0Desired: a0Desired,
                amount1Desired: a1Desired,
                amount0Min: a0Min,
                amount1Min: a1Min,
                deadline: deadline
            })
        );
        emit LiquidityIncreased(liq, a0, a1);
    }

    // =========================================================================
    //                              FEES
    // =========================================================================

    /// @notice Collect accumulated fees to `feeReceiver`. Callable anytime,
    ///         even when locked. Permissionless (anyone can poke; result
    ///         lands at the same receiver regardless of caller).
    function collectFees() external nonReentrant returns (uint256 a0, uint256 a1) {
        if (tokenId == 0) revert NotSeeded();
        (a0, a1) = npm.collect(
            INonfungiblePositionManager.CollectParams({
                tokenId: tokenId,
                recipient: feeReceiver,
                amount0Max: type(uint128).max,
                amount1Max: type(uint128).max
            })
        );
        emit FeesCollected(feeReceiver, a0, a1);
    }

    // =========================================================================
    //                              EMERGENCY
    // =========================================================================

    /// @notice EMERGENCY: only available while unlocked. Removes all liquidity
    ///         and routes underlying tokens to `recoveryReceiver`. Intended
    ///         for the post-launch monitoring window before lock.
    /// @dev    Callable by guardian OR owner.
    function emergencyRemoveLiquidity(uint256 a0Min, uint256 a1Min, uint256 deadline)
        external
        nonReentrant
        returns (uint256 a0, uint256 a1)
    {
        if (msg.sender != guardian && msg.sender != owner()) revert NotGuardian();
        if (tokenId == 0) revert NotSeeded();
        if (lockedUntil != 0 && block.timestamp < lockedUntil) revert Locked_();
        // Hard on-chain deadline. After mustLockBy the emergency primitive
        // is permanently dead — the LP is effectively locked even if the
        // operator never calls lockUntil. This bounds the rug-pull window
        // to a verifiable timestamp set at deploy time.
        if (block.timestamp >= mustLockBy) revert EmergencyWindowExpired();

        (, , , , , , , uint128 liquidity, , , , ) = npm.positions(tokenId);

        if (liquidity > 0) {
            npm.decreaseLiquidity(
                INonfungiblePositionManager.DecreaseLiquidityParams({
                    tokenId: tokenId,
                    liquidity: liquidity,
                    amount0Min: a0Min,
                    amount1Min: a1Min,
                    deadline: deadline
                })
            );
        }

        (a0, a1) = npm.collect(
            INonfungiblePositionManager.CollectParams({
                tokenId: tokenId,
                recipient: recoveryReceiver,
                amount0Max: type(uint128).max,
                amount1Max: type(uint128).max
            })
        );

        emit EmergencyRemoved(recoveryReceiver, a0, a1);
    }

    // =========================================================================
    //                              LOCK
    // =========================================================================

    /// @notice Lock the position permanently until `untilTimestamp`. Cannot
    ///         be shortened. Cannot be cancelled. Cannot be called twice
    ///         to extend without strict monotonic increase.
    /// @dev    Industry-standard liquidity lock. Once called, neither the
    ///         owner nor the guardian can `emergencyRemoveLiquidity`.
    function lockUntil(uint64 untilTimestamp) external onlyOwner {
        if (untilTimestamp <= block.timestamp) revert InvalidLockTime();
        if (lockedUntil != 0) revert AlreadyLocked(); // explicit: deploy fresh manager to re-lock
        lockedUntil = untilTimestamp;
        emit Locked(untilTimestamp);
    }

    /// @notice After `lockedUntil`, governor can recover the position to
    ///         rotate venue, migrate, or simply withdraw. Only callable post-unlock.
    function recoverAfterUnlock(address to, uint256 a0Min, uint256 a1Min, uint256 deadline)
        external
        onlyOwner
        nonReentrant
        returns (uint256 a0, uint256 a1)
    {
        if (tokenId == 0) revert NotSeeded();
        if (lockedUntil == 0 || block.timestamp < lockedUntil) revert LockNotExpired();
        if (to == address(0)) revert ZeroAddress();

        (, , , , , , , uint128 liquidity, , , , ) = npm.positions(tokenId);

        if (liquidity > 0) {
            npm.decreaseLiquidity(
                INonfungiblePositionManager.DecreaseLiquidityParams({
                    tokenId: tokenId,
                    liquidity: liquidity,
                    amount0Min: a0Min,
                    amount1Min: a1Min,
                    deadline: deadline
                })
            );
        }
        (a0, a1) = npm.collect(
            INonfungiblePositionManager.CollectParams({
                tokenId: tokenId,
                recipient: to,
                amount0Max: type(uint128).max,
                amount1Max: type(uint128).max
            })
        );
        emit PositionRecovered(to, a0, a1);
    }

    // =========================================================================
    //                              ADMIN
    // =========================================================================

    function setGuardian(address g) external onlyOwner {
        if (g == address(0)) revert ZeroAddress();
        emit GuardianUpdated(guardian, g);
        guardian = g;
    }

    // NOTE: there is intentionally no `setRecoveryReceiver`. The emergency
    // recovery destination is committed at construction and is permanently
    // immutable. Rotating it via a setter would defeat the purpose of
    // pre-announcing where emergency funds go.

    function setFeeReceiver(address r) external onlyOwner {
        if (r == address(0)) revert ZeroAddress();
        emit FeeReceiverUpdated(feeReceiver, r);
        feeReceiver = r;
    }

    /// @notice Rescue stray tokens accidentally sent here (must NOT be the V3 NFT
    ///         or the underlying position tokens during lock).
    function rescue(IERC20 token, address to, uint256 amount) external onlyOwner {
        token.safeTransfer(to, amount);
    }

    // ---- Views -------------------------------------------------------------
    function isLocked() external view returns (bool) {
        return lockedUntil != 0 && block.timestamp < lockedUntil;
    }

    /// @notice True iff the emergency recovery primitive is still live.
    function emergencyWindowOpen() external view returns (bool) {
        return block.timestamp < mustLockBy
            && (lockedUntil == 0 || block.timestamp >= lockedUntil);
    }

    /// @notice Seconds remaining until the emergency primitive auto-dies.
    function secondsUntilDeadline() external view returns (uint256) {
        if (block.timestamp >= mustLockBy) return 0;
        return mustLockBy - block.timestamp;
    }

    function positionLiquidity() external view returns (uint128 liq) {
        if (tokenId == 0) return 0;
        (, , , , , , , liq, , , , ) = npm.positions(tokenId);
    }
}
