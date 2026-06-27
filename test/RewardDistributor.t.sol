// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {RewardDistributor} from "../src/RewardDistributor.sol";
import {IStakingPool} from "../src/interfaces/IStaking.sol";

contract MockStakingPool is IStakingPool {
    IERC20 public immutable override stakingToken;
    uint256 public override totalShares;
    uint256 public override totalStaked;
    uint256 public override lockPeriod;

    mapping(address => uint256) public override sharesOf;
    mapping(address => PendingWithdrawal) internal withdrawals;

    struct PendingWithdrawal {
        uint256 amount;
        uint256 unlocksAt;
    }

    constructor(IERC20 _stakingToken) {
        stakingToken = _stakingToken;
    }

    function setShares(address user, uint256 shares) external {
        totalShares = totalShares - sharesOf[user] + shares;
        sharesOf[user] = shares;
    }

    function setTotalStaked(uint256 amount) external {
        totalStaked = amount;
    }

    function pendingWithdrawals(address user) external view override returns (uint256 amount, uint256 unlocksAt) {
        PendingWithdrawal memory pending = withdrawals[user];
        return (pending.amount, pending.unlocksAt);
    }

    function stake(uint256) external override {}
    function unstake(uint256) external override {}
    function withdraw() external override {}

    function sharesToTokens(uint256 shares) external pure override returns (uint256) {
        return shares;
    }

    function tokensToShares(uint256 amount) external pure override returns (uint256) {
        return amount;
    }

    function stakedBalanceOf(address user) external view override returns (uint256) {
        return sharesOf[user];
    }

    function setLockPeriod(uint256 newPeriod) external override {
        lockPeriod = newPeriod;
    }

    function recoverStakingTokens() external override {}
}

    contract RewardDistributorTest is Test {
        ERC20Mock internal stakingToken;
        ERC20Mock internal rewardToken;
        MockStakingPool internal stakingPool;
        RewardDistributor internal distributor;

        address internal manager = address(0xA11CE);
        address internal alice = address(0xB0B);
        address internal bob = address(0xCAFE);

        function setUp() public {
            stakingToken = new ERC20Mock();
            rewardToken = new ERC20Mock();
            stakingPool = new MockStakingPool(stakingToken);
            distributor = new RewardDistributor(rewardToken, stakingPool, address(this));

            distributor.grantRole(distributor.MANAGER_ROLE(), manager);

            stakingPool.setShares(alice, 700 ether);
            stakingPool.setShares(bob, 300 ether);
            stakingPool.setTotalStaked(1000 ether);

            rewardToken.mint(manager, 1000 ether);
        }

        function testManagerDepositsRealRewardTokenAndUserClaimsIt() public {
            vm.startPrank(manager);
            rewardToken.approve(address(distributor), 1000 ether);
            distributor.notifyRewardAmount(1000 ether);
            vm.stopPrank();

            assertEq(rewardToken.balanceOf(address(distributor)), 1000 ether);
            assertEq(distributor.earned(alice), 700 ether);
            assertEq(distributor.earned(bob), 300 ether);

            vm.prank(alice);
            distributor.getReward();

            assertEq(rewardToken.balanceOf(alice), 700 ether);
            assertEq(distributor.earned(alice), 0);
            assertEq(rewardToken.balanceOf(address(distributor)), 300 ether);
        }
    }
