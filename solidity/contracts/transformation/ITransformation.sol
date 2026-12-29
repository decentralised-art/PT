// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

import "../entity/PTEntity.sol";

interface ITransformation is IPTCallable
{
    /// @notice Run an operator.
    ///
    /// @param x The index value to be processed.
    /// @param args Array containing arguments for this operator.
    function run(uint32 x, uint32[] calldata args) external view returns (uint32);

    /// @notice Iterated values from `startX`, where x_0 = startX and x_{i+1} = run(x_i, args).
    /// With no `opOffsets`, returns [x_0, ..., x_{count-1}]. Otherwise returns x at each of the
    /// non-decreasing `opOffsets` and ignores `count`.
    function runAt(uint32 startX, uint32 count, uint32[] calldata opOffsets, uint32[] calldata args)
        external view returns (uint32[] memory);
}
