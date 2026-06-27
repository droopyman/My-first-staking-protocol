// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IStakingPool {
    // --- Events ---
    event Staked(address indexed user, uint256 amount, uint256 sharesIssued);
    event Unstaked(address indexed user, uint256 shares, uint256 amount, uint256 unlocksAt);
    event Withdrawn(address indexed user, uint256 amount);
    event LockPeriodUpdated(uint256 oldPeriod, uint256 newPeriod);

    // --- Errors ---
    error ZeroAmount();
    error InsufficientShares(uint256 requested, uint256 available);
    error NothingToWithdraw();
    error LockPeriodNotExpired(uint256 unlocksAt, uint256 currentTime);
    error TransferFailed();

    // --- State ---
    function stakingToken() external view returns (IERC20);
    function totalShares() external view returns (uint256);
    function totalStaked() external view returns (uint256);
    function sharesOf(address user) external view returns (uint256);
    function lockPeriod() external view returns (uint256);
    function pendingWithdrawals(address user) external view returns (uint256 amount, uint256 unlocksAt);

    // --- Core Functions ---
    function stake(uint256 amount) external;
    function unstake(uint256 shares) external;
    function withdraw() external;

    // --- View Helpers ---
    function sharesToTokens(uint256 shares) external view returns (uint256);
    function tokensToShares(uint256 amount) external view returns (uint256);
    function stakedBalanceOf(address user) external view returns (uint256);

    // --- Admin Functions ---
    function setLockPeriod(uint256 newPeriod) external;
    function recoverStakingTokens() external;
}
