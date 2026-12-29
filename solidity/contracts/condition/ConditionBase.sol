// SPDX-License-Identifier: GPL-3.0

pragma solidity >=0.8.2 <0.9.0;
import "./ICondition.sol";
import "../entity/PTEntity.sol";

/// @notice Base of every generated condition. The generated contract supplies `identity`, the
/// argument count and `check`; its kind, name and argument count are constants of its code.
abstract contract ConditionBase is ICondition, PTEntityBase
{
    constructor(bytes32 contentHash_) PTEntityBase(contentHash_) {}
}
