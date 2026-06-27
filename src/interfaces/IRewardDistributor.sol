// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title  IRewardDistributor
/// @notice Interface StakingPool uses to snapshot rewards before share changes.
interface IRewardDistributor {
    function updateReward(address user) external;
}
