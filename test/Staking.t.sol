// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {DUSD} from "../src/Dusd.sol";
import {StakingPool} from "../src/staking.sol";
import {IDUSD} from "../src/interfaces/IDusd.sol";
import {IRewardDistributor} from "../src/interfaces/IRewardDistributor.sol";

contract MockRewardDistributor is IRewardDistributor {
    function updateReward(address) external {}
}

contract StakingPoolTest is Test {
    ERC20Mock internal token;
    DUSD internal dusd;
    MockRewardDistributor internal rewardDistributor;
    StakingPool internal pool;

    address internal owner = address(0xA11CE);
    address internal alice = address(0xB0B);

    function setUp() public {
        token = new ERC20Mock();
        dusd = new DUSD(address(this));
        rewardDistributor = new MockRewardDistributor();
        pool = new StakingPool(token, IDUSD(address(dusd)), address(this));
        pool.setRewardDistributor(rewardDistributor);

        dusd.grantRole(dusd.MINTER_ROLE(), address(pool));
        dusd.grantRole(dusd.BURNER_ROLE(), address(pool));

        token.mint(alice, 100 ether);
    }

    function testFirstDepositUsesVirtualSharesRate() public {
        uint256 amount = 10 ether;
        uint256 expectedShares = amount * 1e3;

        assertEq(pool.tokensToShares(amount), expectedShares);

        vm.startPrank(alice);
        token.approve(address(pool), amount);
        pool.stake(amount);
        vm.stopPrank();

        assertEq(pool.totalStaked(), amount);
        assertEq(pool.totalShares(), expectedShares);
        assertEq(pool.sharesOf(alice), expectedShares);
        assertEq(pool.stakedBalanceOf(alice), amount);
        assertEq(dusd.balanceOf(alice), amount);
    }

    function testUnstakeConvertsVirtualSharesBackToAssets() public {
        uint256 amount = 10 ether;

        vm.startPrank(alice);
        token.approve(address(pool), amount);
        pool.stake(amount);

        uint256 shares = pool.sharesOf(alice);
        pool.unstake(shares);
        vm.stopPrank();

        (uint256 pendingAmount, uint256 unlocksAt) = pool.pendingWithdrawals(alice);

        assertEq(pendingAmount, amount);
        assertEq(unlocksAt, block.timestamp + pool.lockPeriod());
        assertEq(pool.totalStaked(), 0);
        assertEq(pool.totalShares(), 0);
        assertEq(pool.sharesOf(alice), 0);
        assertEq(dusd.balanceOf(alice), 0);
    }
}
