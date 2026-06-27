// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {DUSD} from "../src/Dusd.sol";
import {RewardDistributor} from "../src/RewardDistributor.sol";
import {StakingPool} from "../src/staking.sol";
import {IDUSD} from "../src/interfaces/IDusd.sol";
import {IRewardDistributor} from "../src/interfaces/IRewardDistributor.sol";
import {IStakingPool} from "../src/interfaces/IStaking.sol";

contract DeployScript is Script {
    function run() external returns (DUSD dusd, StakingPool stakingPool, RewardDistributor rewardDistributor) {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPrivateKey);
        address stakingToken = vm.envAddress("STAKING_TOKEN");
        address rewardToken = vm.envAddress("REWARD_TOKEN");
        address finalAdmin = vm.envAddress("ADMIN");
        address manager = vm.envAddress("MANAGER");

        require(stakingToken != address(0), "STAKING_TOKEN is zero");
        require(rewardToken != address(0), "REWARD_TOKEN is zero");
        require(finalAdmin != address(0), "ADMIN is zero");
        require(manager != address(0), "MANAGER is zero");

        vm.startBroadcast(deployerPrivateKey);

        dusd = new DUSD(deployer);
        stakingPool = new StakingPool(IERC20(stakingToken), IDUSD(address(dusd)), deployer);
        rewardDistributor = new RewardDistributor(IERC20(rewardToken), IStakingPool(address(stakingPool)), deployer);

        stakingPool.setRewardDistributor(IRewardDistributor(address(rewardDistributor)));

        dusd.grantRole(dusd.MINTER_ROLE(), address(stakingPool));
        dusd.grantRole(dusd.BURNER_ROLE(), address(stakingPool));

        stakingPool.grantRole(stakingPool.MANAGER_ROLE(), manager);
        rewardDistributor.grantRole(rewardDistributor.MANAGER_ROLE(), manager);

        if (finalAdmin != deployer) {
            dusd.grantRole(dusd.DEFAULT_ADMIN_ROLE(), finalAdmin);
            stakingPool.grantRole(stakingPool.DEFAULT_ADMIN_ROLE(), finalAdmin);
            rewardDistributor.grantRole(rewardDistributor.DEFAULT_ADMIN_ROLE(), finalAdmin);

            dusd.revokeRole(dusd.DEFAULT_ADMIN_ROLE(), deployer);
            stakingPool.revokeRole(stakingPool.DEFAULT_ADMIN_ROLE(), deployer);
            rewardDistributor.revokeRole(rewardDistributor.DEFAULT_ADMIN_ROLE(), deployer);
        }

        vm.stopBroadcast();

        console2.log("DUSD:", address(dusd));
        console2.log("StakingPool:", address(stakingPool));
        console2.log("RewardDistributor:", address(rewardDistributor));
        console2.log("Staking token:", stakingToken);
        console2.log("Reward token:", rewardToken);
        console2.log("Admin:", finalAdmin);
        console2.log("Manager:", manager);
    }
}
