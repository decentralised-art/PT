// SPDX-License-Identifier: GPL-3.0

pragma solidity >=0.8.2 <0.9.0;

import "../entity/PTEntity.sol";

/// @notice What a connector answers when called. Its structure (dimensions, composites, bindings,
/// running instances, condition, transformations) is read from its code through ConnectorLayout.
interface IConnector is IPTEntity
{
    /// @notice The account that published this connector, its author.
    function author() external view returns (address);

    /// @notice Every scalar's label: `labels` holds each distinct label once, and `ids[scalarId]`
    /// indexes it, or `ids` is empty when every label is distinct.
    function labelTable() external view returns (uint32 scalars, bytes32[] memory labels, uint16[] memory ids);
    function getScalarsCount() external view returns (uint32);
    function getScalarHash(uint32 scalarId) external view returns (bytes32);
    function getFormatHash() external view returns (bytes32);
}
