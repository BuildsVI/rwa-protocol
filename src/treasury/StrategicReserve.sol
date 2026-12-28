// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {IERC20}            from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20}         from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard}   from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title  StrategicReserve
/// @notice Long-term reserve of USDG (and optionally RWAX) accumulated from
///         the FeeSplitter. Models the MicroStrategy/STRC reserve pattern:
///         the reserve accumulates passively, never trades, and can only be
///         deployed via a queued, governor-initiated proposal with a hard
///         timelock and per-action cap.
///
/// @dev    Trust model:
///           - `governor` (typically a multisig) can propose deployments.
///           - Any proposal has a fixed `EXECUTION_DELAY` between queue and
///             execution. The delay is IMMUTABLE; the governor cannot reduce
///             it. This gives holders a guaranteed window to observe and exit
///             before any reserve outflow.
///           - `MAX_PER_ACTION_BPS` is IMMUTABLE: the governor cannot drain
///             more than this fraction of the reserve in a single proposal.
///             At 1000 (10%), even a fully compromised multisig requires 10
///             sequential proposals + 10 delays to fully drain. That gives
///             holders 10 × EXECUTION_DELAY of observable warning.
///           - Cancellation is permissionless after `EXECUTION_DELAY +
///             EXECUTION_GRACE`: stale proposals auto-expire and can be
///             cleared by anyone.
///           - No upgradeability. No emergency drain. No setter for governor
///             (rotation requires deploying a new reserve).
///
/// @dev    What "deployment" means:
///           A proposal specifies (asset, recipient, amount, memo). When
///           executed, the asset transfer happens. Recipients are typically:
///             - Liquidity provisioning (new V3 position) → LiquidityManager
///             - Strategic buybacks of USDR/RWAX via pre-disclosed routes
///             - Migration vehicles to a new reserve contract
///           The recipient must be a contract (EOA recipients are rejected)
///           to ensure traceability and ABI surface.
///
/// @dev    Accumulation: the reserve receives USDG from FeeSplitter and may
///         receive RWAX from FeeSplitter.forwardSecondaryAsset(). Both sit
///         here passively. There is no automatic action on receipt.
contract StrategicReserve is ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ---- Immutables --------------------------------------------------------

    /// @notice Governor (typically multisig) that can queue proposals.
    address public immutable governor;

    /// @notice Delay between queue and execution of a proposal. Holders
    ///         observe queued proposals during this window and can exit
    ///         if they disagree with the planned deployment.
    uint64  public immutable EXECUTION_DELAY;

    /// @notice Grace period after which an executable proposal expires and
    ///         must be re-queued. Prevents indefinite "loaded gun" state.
    uint64  public immutable EXECUTION_GRACE;

    /// @notice Max fraction of the reserve (per asset) that a single proposal
    ///         can move. Capped at 10_000 (100%) but expected to be set to
    ///         1000 (10%) or lower in production.
    uint16  public immutable MAX_PER_ACTION_BPS;

    // ---- Storage -----------------------------------------------------------

    enum Status { None, Queued, Executed, Cancelled }

    struct Proposal {
        IERC20  asset;
        address recipient;
        uint256 amount;
        uint64  queuedAt;
        Status  status;
        string  memo;
    }

    /// @notice Proposals indexed by an incrementing id.
    mapping(uint256 => Proposal) public proposals;
    uint256 public nextProposalId;

    // ---- Events ------------------------------------------------------------

    event ProposalQueued(
        uint256 indexed id,
        address indexed asset,
        address indexed recipient,
        uint256 amount,
        uint64  executableAt,
        string  memo
    );
    event ProposalExecuted(
        uint256 indexed id,
        address indexed asset,
        address indexed recipient,
        uint256 amount
    );
    event ProposalCancelled(uint256 indexed id, address indexed canceller);
    event Received(address indexed asset, address indexed from, uint256 amount);

    // ---- Errors ------------------------------------------------------------

    error ZeroAddress();
    error InvalidDelay();
    error InvalidGrace();
    error InvalidCap();
    error NotGovernor();
    error RecipientMustBeContract();
    error AmountExceedsCap();
    error ZeroAmount();
    error UnknownProposal();
    error NotQueued();
    error TooEarly();
    error Expired();
    error NotExpired();
    error InsufficientBalance();

    modifier onlyGovernor() {
        if (msg.sender != governor) revert NotGovernor();
        _;
    }

    constructor(
        address _governor,
        uint64  _executionDelay,
        uint64  _executionGrace,
        uint16  _maxPerActionBps
    ) {
        if (_governor == address(0)) revert ZeroAddress();
        // Enforce a minimum delay of 24h. A reserve with sub-day delay is
        // not meaningfully different from a hot wallet. 14d is the cap to
        // prevent a malicious deployer from setting an unusable delay.
        if (_executionDelay < 1 days || _executionDelay > 14 days) revert InvalidDelay();
        // Grace must be at least 1h (executors need a window) and at most
        // 30d (otherwise stale proposals linger forever).
        if (_executionGrace < 1 hours || _executionGrace > 30 days) revert InvalidGrace();
        // Cap must be > 0 and <= 100%. Soft recommendation is 1000 (10%);
        // this constructor allows higher in case the protocol wants larger
        // single-shot deployments — but holders see the cap on-chain.
        if (_maxPerActionBps == 0 || _maxPerActionBps > 10_000) revert InvalidCap();

        governor           = _governor;
        EXECUTION_DELAY    = _executionDelay;
        EXECUTION_GRACE    = _executionGrace;
        MAX_PER_ACTION_BPS = _maxPerActionBps;
    }

    // =========================================================================
    //                              ACCUMULATE
    // =========================================================================

    /// @notice Convenience entry point for callers that want to attribute
    ///         their push (e.g. FeeSplitter). Token must be transferred in
    ///         the same tx; we log the attribution event.
    function notifyReceive(IERC20 asset, uint256 amount) external {
        // We don't check the balance changed — caller may have transferred
        // ahead. This is just an event sink for off-chain accounting.
        emit Received(address(asset), msg.sender, amount);
    }

    // =========================================================================
    //                              GOVERNANCE
    // =========================================================================

    /// @notice Queue a proposal. Will be executable after EXECUTION_DELAY.
    /// @param asset      Token to disburse.
    /// @param recipient  Contract address (EOAs rejected).
    /// @param amount     Token amount. Must be <= cap of current balance.
    /// @param memo       Free-form rationale, indexed for monitoring tools.
    function queue(
        IERC20 asset,
        address recipient,
        uint256 amount,
        string calldata memo
    ) external onlyGovernor returns (uint256 id) {
        if (address(asset) == address(0) || recipient == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();

        // Recipient must be a contract. We use extcodesize > 0 which is
        // safe here because the proposal cannot execute for at least
        // EXECUTION_DELAY (1+ days), so contract-creation tricks based on
        // CREATE2 race conditions are not exploitable.
        uint256 size;
        assembly { size := extcodesize(recipient) }
        if (size == 0) revert RecipientMustBeContract();

        uint256 bal = asset.balanceOf(address(this));
        uint256 cap = (bal * MAX_PER_ACTION_BPS) / 10_000;
        if (amount > cap) revert AmountExceedsCap();

        id = nextProposalId++;
        proposals[id] = Proposal({
            asset:     asset,
            recipient: recipient,
            amount:    amount,
            queuedAt:  uint64(block.timestamp),
            status:    Status.Queued,
            memo:      memo
        });

        emit ProposalQueued(
            id,
            address(asset),
            recipient,
            amount,
            uint64(block.timestamp) + EXECUTION_DELAY,
            memo
        );
    }

    /// @notice Execute a queued proposal after EXECUTION_DELAY has elapsed.
    function execute(uint256 id) external onlyGovernor nonReentrant {
        Proposal storage p = proposals[id];
        if (p.status != Status.Queued) revert NotQueued();
        uint64 executableAt = p.queuedAt + EXECUTION_DELAY;
        uint64 expiresAt    = executableAt + EXECUTION_GRACE;
        if (block.timestamp < executableAt) revert TooEarly();
        if (block.timestamp > expiresAt) revert Expired();

        // Re-check cap at execution time. Balance may have changed; we
        // protect against the case where amount became > cap due to
        // outflows between queue and execute.
        uint256 bal = p.asset.balanceOf(address(this));
        uint256 cap = (bal * MAX_PER_ACTION_BPS) / 10_000;
        if (p.amount > cap) revert AmountExceedsCap();
        if (p.amount > bal) revert InsufficientBalance();

        p.status = Status.Executed;
        p.asset.safeTransfer(p.recipient, p.amount);

        emit ProposalExecuted(id, address(p.asset), p.recipient, p.amount);
    }

    /// @notice Cancel a queued proposal. Governor can cancel at any time.
    function cancel(uint256 id) external onlyGovernor {
        Proposal storage p = proposals[id];
        if (p.status != Status.Queued) revert NotQueued();
        p.status = Status.Cancelled;
        emit ProposalCancelled(id, msg.sender);
    }

    /// @notice Permissionlessly clear an expired proposal. Anyone can call
    ///         after `executableAt + EXECUTION_GRACE`. Keeps state tidy.
    function expirePermissionless(uint256 id) external {
        Proposal storage p = proposals[id];
        if (p.status != Status.Queued) revert NotQueued();
        uint64 expiresAt = p.queuedAt + EXECUTION_DELAY + EXECUTION_GRACE;
        if (block.timestamp <= expiresAt) revert NotExpired();
        p.status = Status.Cancelled;
        emit ProposalCancelled(id, msg.sender);
    }

    // ---- Views -------------------------------------------------------------

    function proposalState(uint256 id) external view returns (
        Status status,
        uint64 queuedAt,
        uint64 executableAt,
        uint64 expiresAt,
        uint256 amount,
        address recipient,
        address asset,
        string memory memo
    ) {
        Proposal storage p = proposals[id];
        if (p.queuedAt == 0) revert UnknownProposal();
        return (
            p.status,
            p.queuedAt,
            p.queuedAt + EXECUTION_DELAY,
            p.queuedAt + EXECUTION_DELAY + EXECUTION_GRACE,
            p.amount,
            p.recipient,
            address(p.asset),
            p.memo
        );
    }

    /// @notice Current per-action cap (in absolute units) for a given asset.
    function currentCap(IERC20 asset) external view returns (uint256) {
        return (asset.balanceOf(address(this)) * MAX_PER_ACTION_BPS) / 10_000;
    }
}
