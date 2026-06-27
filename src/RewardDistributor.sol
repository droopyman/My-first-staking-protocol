// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IStakingPool} from "./interfaces/IStaking.sol";

/// @title  RewardDistributor
/// @notice Distributes an external ERC20 reward token to stakers proportional
///         to their shares. DUSD remains only the staking receipt token.
///
///         HOW THE MATH WORKS (Synthetix model):
///         Instead of looping over every staker on each reward deposit
///         (which would cost infinite gas), we track a global accumulator
///         called rewardPerTokenStored. Every time rewards are added or a
///         user interacts, we update this number.
///
///         rewardPerTokenStored += rewardAmount * 1e18 / totalShares
///
///         Each user tracks the value of rewardPerTokenStored at the last
///         time their rewards were snapshotted (userRewardPerTokenPaid).
///
///         earned(user) = userShares
///                      × (rewardPerTokenStored - userRewardPerTokenPaid[user])
///                      / 1e18
///                      + rewards[user]
///
///         This means a user earns proportionally to their shares AND
///         proportionally to how many rewards were added while they were staked.
///         The higher your shares, the more you earn per reward distribution.
contract RewardDistributor is AccessControl, ReentrancyGuard {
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
    error NoRewardsToClaim();
    error NotStakingPool();

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    /// @notice Emitted when MANAGER deposits a new reward tranche.
    event RewardDeposited(uint256 amount, uint256 rewardPerTokenStored);

    /// @notice Emitted when a user claims their accumulated reward tokens.
    event RewardClaimed(address indexed user, uint256 amount);

    /// @notice Emitted when updateReward snapshots a user's pending rewards.
    event RewardUpdated(address indexed user, uint256 earned, uint256 rewardPerTokenPaid);

    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------

    IERC20 public immutable rewardToken;
    IStakingPool public immutable stakingPool;

    /// @dev Global accumulator: total reward tokens earned per share since deployment.
    ///      Scaled by 1e18 to preserve precision in integer division.
    ///
    ///      Grows monotonically — it only ever increases.
    ///      Every reward deposit adds: rewardAmount * 1e18 / totalShares
    ///
    ///      Example:
    ///        totalShares = 100_000e18
    ///        rewardAmount = 1_000e18 reward tokens
    ///        increase = 1_000e18 * 1e18 / 100_000e18 = 1e16
    ///        rewardPerTokenStored += 1e16
    uint256 public rewardPerTokenStored;

    /// @dev Snapshot of rewardPerTokenStored at the last time each user
    ///      interacted (stake, unstake, claim). Used to compute delta earned.
    mapping(address => uint256) public userRewardPerTokenPaid;

    /// @dev Pending claimable reward tokens per user. Accumulates until getReward().
    mapping(address => uint256) public rewards;

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    /// @param _rewardToken  ERC20 paid to users as rewards, e.g. USDC
    /// @param _stakingPool  StakingPool — source of totalShares and sharesOf
    /// @param _admin        Receives DEFAULT_ADMIN_ROLE
    constructor(IERC20 _rewardToken, IStakingPool _stakingPool, address _admin) {
        if (address(_rewardToken) == address(0)) revert ZeroAddress();
        if (address(_stakingPool) == address(0)) revert ZeroAddress();
        if (_admin == address(0)) revert ZeroAddress();

        rewardToken = _rewardToken;
        stakingPool = _stakingPool;

        _grantRole(DEFAULT_ADMIN_ROLE, _admin);
    }

    // -------------------------------------------------------------------------
    // Manager: deposit rewards
    // -------------------------------------------------------------------------

    /// @notice Deposit `amount` of rewardToken to be shared among stakers.
    /// @dev    Only MANAGER_ROLE can call this — you said only a manager can
    ///         distribute rewards.
    ///
    ///         HOW PROPORTIONAL REWARDS WORK with real numbers:
    ///
    ///         Setup: Alice staked 700 tokens, Bob staked 300 tokens.
    ///         totalShares ≈ 1_000_000e18 (virtual shares, but let's simplify
    ///         to 1000 for the example).
    ///         Alice shares = 700, Bob shares = 300.
    ///
    ///         Manager calls notifyRewardAmount(1000e18 reward tokens):
    ///           rewardPerTokenStored += 1000e18 * 1e18 / 1000 = 1e18
    ///
    ///         Alice earned = 700 * (1e18 - 0) / 1e18 = 700 reward tokens
    ///         Bob earned   = 300 * (1e18 - 0) / 1e18 = 300 reward tokens
    ///
    ///         The higher staker (Alice) gets more. Exactly proportional.
    ///         Total distributed = 700 + 300 = 1000 reward tokens. No dust left over.
    ///
    ///         SECURITY: if totalShares == 0, nobody is staking. We revert
    ///         instead of updating rewardPerTokenStored — otherwise those
    ///         rewards would be locked forever with no one to claim them.
    function notifyRewardAmount(uint256 amount) external onlyRole(MANAGER_ROLE) {
        if (amount == 0) revert ZeroAmount();

        uint256 totalShares = stakingPool.totalShares();
        if (totalShares == 0) revert ZeroAmount(); // nobody staking — don't deposit

        // Increase the global accumulator proportionally
        // Scaled by 1e18 to avoid precision loss in integer division
        rewardPerTokenStored += (amount * 1e18) / totalShares;

        // Pull real reward tokens from the manager. The manager must approve
        // this contract before calling notifyRewardAmount.
        rewardToken.safeTransferFrom(msg.sender, address(this), amount);

        emit RewardDeposited(amount, rewardPerTokenStored);
    }

    // -------------------------------------------------------------------------
    // Reward snapshot — called by StakingPool before any share change
    // -------------------------------------------------------------------------

    /// @notice Snapshot the caller's pending rewards before their shares change.
    /// @dev    THIS IS THE CRITICAL CONNECTION between StakingPool and RewardDistributor.
    ///
    ///         StakingPool calls this at the TOP of stake(), unstake(), and
    ///         any other function that changes sharesOf[user].
    ///
    ///         WHY it must come FIRST:
    ///         If shares update before this call, the earned() formula uses
    ///         the NEW share count to calculate rewards on the OLD delta —
    ///         a user who just staked would steal rewards from existing stakers.
    ///
    ///         Example of the bug if called AFTER:
    ///           Alice has 700 shares. Bob stakes 300 more.
    ///           updateReward(Bob) is called AFTER Bob's shares become 600.
    ///           earned(Bob) = 600 * (currentDelta) — Bob earns as if he
    ///           had 600 shares the whole time, stealing from Alice.
    ///
    ///         Called BEFORE:
    ///           Bob's shares are still 300 when we snapshot.
    ///           earned(Bob) = 300 * (currentDelta) — correct.
    ///
    ///         Only StakingPool should call this. Enforced by the notStakingPool
    ///         check — anybody else calling this is either a bug or an attack.
    function updateReward(address user) external nonReentrant {
        if (msg.sender != address(stakingPool)) revert NotStakingPool();
        _updateReward(user);
    }

    // -------------------------------------------------------------------------
    // User: claim rewards
    // -------------------------------------------------------------------------

    /// @notice Claim all accumulated reward tokens for the caller.
    /// @dev    CEI pattern:
    ///           CHECKS  — earned > 0
    ///           EFFECTS — zero out rewards[user] before transfer
    ///           INTERACTIONS — transfer rewardToken
    ///
    ///         nonReentrant because rewardToken.transfer() is an external call.
    ///         Even if rewardToken has a callback hook, rewards[user] == 0 on reentry.
    function getReward() external nonReentrant {
        // Snapshot before reading rewards
        _updateReward(msg.sender);

        uint256 reward = rewards[msg.sender];
        if (reward == 0) revert NoRewardsToClaim();

        // EFFECTS
        rewards[msg.sender] = 0;

        // INTERACTION — transfer claimable reward tokens to user
        rewardToken.safeTransfer(msg.sender, reward);

        emit RewardClaimed(msg.sender, reward);
    }

    // -------------------------------------------------------------------------
    // View: how much has a user earned?
    // -------------------------------------------------------------------------

    /// @notice Returns total claimable reward tokens for `user` right now.
    /// @dev    This is a pure view of what getReward() would give them.
    ///
    ///         Formula:
    ///           earned = userShares
    ///                  × (rewardPerTokenStored - userRewardPerTokenPaid[user])
    ///                  / 1e18
    ///                  + rewards[user]   ← previously snapshotted but unclaimed
    ///
    ///         The second term (rewards[user]) accumulates snapshots from past
    ///         interactions. Without it, switching from stake→unstake→stake
    ///         would lose previously earned rewards that weren't yet claimed.
    function earned(address user) public view returns (uint256) {
        uint256 userShares = stakingPool.sharesOf(user);
        uint256 delta = rewardPerTokenStored - userRewardPerTokenPaid[user];

        return ((userShares * delta) / 1e18) + rewards[user];
    }

    // -------------------------------------------------------------------------
    // Internal
    // -------------------------------------------------------------------------

    /// @dev Snapshot `user`'s earned rewards into rewards[user] and update
    ///      their paid-up-to marker so future earned() starts from here.
    function _updateReward(address user) internal {
        rewards[user] = earned(user);
        userRewardPerTokenPaid[user] = rewardPerTokenStored;

        emit RewardUpdated(user, rewards[user], rewardPerTokenStored);
    }
}
