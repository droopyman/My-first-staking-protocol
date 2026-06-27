// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    SafeERC20
} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {
    ReentrancyGuard
} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IDUSD} from "./interfaces/IDusd.sol";
import {IRewardDistributor} from "./interfaces/IRewardDistributor.sol";

/// @title  StakingPool
/// @notice Users deposit stakingToken and receive:
///         1. Virtual shares  — track proportional cut of the pool
///         2. DUSD tokens     — 1:1 receipt token, burned on unstake
///
///         Before ANY share change, updateReward(user) is called on
///         RewardDistributor to snapshot the user's earned external rewards.
///
///         RewardDistributor is NOT set in the constructor — it is set via
///         setRewardDistributor() after deployment to break the circular
///         dependency (StakingPool needs RewardDistributor address,
///         RewardDistributor needs StakingPool address).
///         It can only be set once — enforced by RewardDistributorAlreadySet.
contract StakingPool is ReentrancyGuard, AccessControl {
    using SafeERC20 for IERC20;

    // -------------------------------------------------------------------------
    // Roles
    // -------------------------------------------------------------------------

    bytes32 public constant MANAGER_ROLE = keccak256("MANAGER_ROLE");

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error ZeroAmount();
    error ZeroAddress();
    error InsufficientShares(uint256 requested, uint256 available);
    error NothingToWithdraw();
    error LockPeriodNotExpired(uint256 unlocksAt, uint256 currentTime);
    error LockPeriodTooLong(uint256 requested, uint256 max);
    error RewardDistributorNotSet();
    error RewardDistributorAlreadySet();

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    event Staked(
        address indexed user,
        uint256 amount,
        uint256 sharesIssued,
        uint256 stakedAt
    );
    event Unstaked(
        address indexed user,
        uint256 shares,
        uint256 amount,
        uint256 unlocksAt
    );
    event Withdrawn(address indexed user, uint256 amount);
    event LockPeriodUpdated(uint256 oldPeriod, uint256 newPeriod);
    event ManagerTransfer(address indexed to, uint256 amount);
    event RewardDistributorSet(address indexed rewardDistributor);

    // -------------------------------------------------------------------------
    // Virtual share constants
    // -------------------------------------------------------------------------

    /// @dev Applied to every ratio so the denominator is never zero.
    ///      Prevents share inflation attack — attacker would need to donate
    ///      VIRTUAL_SHARES × the deposit amount to round a victim's shares to
    ///      zero. At 1e3 that cost is economically irrational.
    uint256 private constant VIRTUAL_SHARES = 1e3;
    uint256 private constant VIRTUAL_ASSETS = 1;

    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------

    IERC20 public immutable stakingToken;
    IDUSD public immutable dusd;

    /// @dev NOT immutable — set once after deployment via setRewardDistributor().
    ///      Settable only once to break the circular deployment dependency while
    ///      preserving the immutability guarantee post-setup.
    IRewardDistributor public rewardDistributor;

    uint256 public totalShares;
    uint256 public totalStaked;

    mapping(address => uint256) public sharesOf;

    /// @dev Timestamp of each user's most recent stake().
    ///      RewardDistributor can read this for time-weighted bonuses.
    mapping(address => uint256) public stakedAt;

    uint256 public lockPeriod = 7 days;
    uint256 public constant MAX_LOCK_PERIOD = 30 days;

    struct PendingWithdrawal {
        uint256 amount;
        uint256 unlocksAt;
    }
    mapping(address => PendingWithdrawal) public pendingWithdrawals;

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    /// @param _stakingToken  Token users deposit
    /// @param _dusd          Deployed DUSD contract
    /// @param _admin         Receives DEFAULT_ADMIN_ROLE — should be multisig
    /// @dev   RewardDistributor is wired separately via setRewardDistributor()
    constructor(IERC20 _stakingToken, IDUSD _dusd, address _admin) {
        if (address(_stakingToken) == address(0)) revert ZeroAddress();
        if (address(_dusd) == address(0)) revert ZeroAddress();
        if (_admin == address(0)) revert ZeroAddress();

        stakingToken = _stakingToken;
        dusd = _dusd;

        _grantRole(DEFAULT_ADMIN_ROLE, _admin);
    }

    // -------------------------------------------------------------------------
    // One-time setup: wire RewardDistributor
    // -------------------------------------------------------------------------

    /// @notice Set the RewardDistributor address. Can only be called once.
    /// @dev    Called immediately after RewardDistributor is deployed.
    ///         The one-time enforcement means this effectively becomes immutable
    ///         after the deploy script runs — no future admin can swap it out.
    function setRewardDistributor(
        IRewardDistributor _rewardDistributor
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (address(rewardDistributor) != address(0))
            revert RewardDistributorAlreadySet();
        if (address(_rewardDistributor) == address(0)) revert ZeroAddress();
        rewardDistributor = _rewardDistributor;
        emit RewardDistributorSet(address(_rewardDistributor));
    }

    // -------------------------------------------------------------------------
    // Core: stake
    // -------------------------------------------------------------------------

    /// @notice Deposit `amount` of stakingToken. Mints virtual shares + DUSD.
    /// @dev    ORDER IS CRITICAL:
    ///         1. updateReward(user)        — snapshot rewards at current shares
    ///         2. share state update        — EFFECTS
    ///         3. safeTransferFrom + mint   — INTERACTIONS
    ///
    ///         If step 1 came after step 2, the new share count would be used
    ///         to calculate rewards the user hadn't earned yet — stealing from
    ///         existing stakers.
    function stake(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (address(rewardDistributor) == address(0))
            revert RewardDistributorNotSet();

        // REWARD SNAPSHOT — must fire before shares change
        rewardDistributor.updateReward(msg.sender);

        uint256 shares = _convertToShares(amount);

        // EFFECTS
        totalShares += shares;
        totalStaked += amount;
        sharesOf[msg.sender] += shares;
        stakedAt[msg.sender] = block.timestamp;

        // INTERACTIONS
        stakingToken.safeTransferFrom(msg.sender, address(this), amount);
        dusd.mint(msg.sender, amount);

        emit Staked(msg.sender, amount, shares, block.timestamp);
    }

    // -------------------------------------------------------------------------
    // Core: unstake
    // -------------------------------------------------------------------------

    /// @notice Burn `shares` and queue underlying tokens for withdrawal.
    ///         Burns equivalent DUSD from caller.
    ///         Queued tokens unlock after lockPeriod.
    function unstake(uint256 shares) external nonReentrant {
        if (shares == 0) revert ZeroAmount();
        if (address(rewardDistributor) == address(0))
            revert RewardDistributorNotSet();
        if (sharesOf[msg.sender] < shares) {
            revert InsufficientShares(shares, sharesOf[msg.sender]);
        }

        // REWARD SNAPSHOT — must fire before shares change
        rewardDistributor.updateReward(msg.sender);

        uint256 amount = _convertToAssets(shares);

        // EFFECTS
        sharesOf[msg.sender] -= shares;
        totalShares -= shares;
        totalStaked -= amount;

        uint256 unlocksAt = block.timestamp + lockPeriod;
        pendingWithdrawals[msg.sender].amount += amount;
        pendingWithdrawals[msg.sender].unlocksAt = unlocksAt;

        // INTERACTIONS
        dusd.burn(msg.sender, amount);

        emit Unstaked(msg.sender, shares, amount, unlocksAt);
    }

    // -------------------------------------------------------------------------
    // Core: withdraw
    // -------------------------------------------------------------------------

    /// @notice Release queued tokens after lock period expires.
    /// @dev    State cleared BEFORE transfer — reentrancy safe even with
    ///         malicious ERC20 transfer hooks. nonReentrant is second layer.
    function withdraw() external nonReentrant {
        PendingWithdrawal memory pending = pendingWithdrawals[msg.sender];

        if (pending.amount == 0) revert NothingToWithdraw();
        if (block.timestamp < pending.unlocksAt) {
            revert LockPeriodNotExpired(pending.unlocksAt, block.timestamp);
        }

        // EFFECTS
        delete pendingWithdrawals[msg.sender];

        // INTERACTION
        stakingToken.safeTransfer(msg.sender, pending.amount);

        emit Withdrawn(msg.sender, pending.amount);
    }

    // -------------------------------------------------------------------------
    // Manager: transfer staking tokens
    // -------------------------------------------------------------------------

    /// @notice Transfer staking tokens to an external address (e.g. strategy).
    ///         totalStaked is NOT decremented — tokens assumed to return.
    ///         If this is a permanent transfer, handle accounting externally.
    function managerTransfer(
        address to,
        uint256 amount
    ) external onlyRole(MANAGER_ROLE) nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        stakingToken.safeTransfer(to, amount);
        emit ManagerTransfer(to, amount);
    }

    // -------------------------------------------------------------------------
    // Admin
    // -------------------------------------------------------------------------

    function setLockPeriod(
        uint256 newPeriod
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (newPeriod > MAX_LOCK_PERIOD) {
            revert LockPeriodTooLong(newPeriod, MAX_LOCK_PERIOD);
        }
        emit LockPeriodUpdated(lockPeriod, newPeriod);
        lockPeriod = newPeriod;
    }

    // -------------------------------------------------------------------------
    // Internal: virtual share math
    // -------------------------------------------------------------------------

    function _convertToShares(uint256 assets) internal view returns (uint256) {
        return
            (assets * (totalShares + VIRTUAL_SHARES)) /
            (totalStaked + VIRTUAL_ASSETS);
    }

    function _convertToAssets(uint256 shares) internal view returns (uint256) {
        return
            (shares * (totalStaked + VIRTUAL_ASSETS)) /
            (totalShares + VIRTUAL_SHARES);
    }

    // -------------------------------------------------------------------------
    // View helpers
    // -------------------------------------------------------------------------

    function sharesToTokens(uint256 shares) external view returns (uint256) {
        return _convertToAssets(shares);
    }

    function tokensToShares(uint256 amount) external view returns (uint256) {
        return _convertToShares(amount);
    }

    function stakedBalanceOf(address user) external view returns (uint256) {
        return _convertToAssets(sharesOf[user]);
    }

    function stakingDuration(address user) external view returns (uint256) {
        if (stakedAt[user] == 0) return 0;
        return block.timestamp - stakedAt[user];
    }
}
