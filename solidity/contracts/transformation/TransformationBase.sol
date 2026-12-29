// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

import "./ITransformation.sol";
import "../entity/PTEntity.sol";

/// @notice Base of every generated transformation. The generated contract supplies `identity`,
/// the argument count and the step `_runImpl`; its kind, name and argument count are constants
/// of its code.
///
/// @dev A transformation whose author knows it to be linear or affine (e.g. `return x + K;`)
/// could evaluate `runAt` in O(outputs) instead of O(steps) by overriding it. The base does not
/// infer linearity from the user's body, which may be arbitrary EVM code.
abstract contract TransformationBase is ITransformation, PTEntityBase
{
    constructor(bytes32 contentHash_) PTEntityBase(contentHash_) {}

    /// @dev The argument count; the generated contract returns it as a literal.
    function getArgsCount() public pure virtual override returns (uint32);

    /// @dev Concrete transformation body. Generated contracts override this with the
    /// user-supplied `sol_src`. Internal so the loop in runAt pays no per-step CALL.
    function _runImpl(uint32 x, uint32[] memory args) internal view virtual returns (uint32);

    function run(uint32 x, uint32[] calldata args) external view virtual returns (uint32)
    {
        if(args.length != getArgsCount()) revert ArgumentCountMismatch();
        return _runImpl(x, args);
    }

    /// @dev Evaluates within this CALL frame. An offset that goes backwards or lies past the last
    /// offset stops evaluation at the last offset, and the remaining outputs stay zero.
    function runAt(uint32 startX, uint32 count, uint32[] calldata opOffsets, uint32[] calldata args)
        external view virtual returns (uint32[] memory out)
    {
        if(args.length != getArgsCount()) revert ArgumentCountMismatch();
        uint32[] memory argsMem = args;
        uint32 x = startX;
        uint256 length = opOffsets.length;
        if(length == 0)
        {
            out = new uint32[](count);
            for(uint256 i = 0; i < count; ++i)
            {
                if(i != 0) x = _runImpl(x, argsMem);
                out[i] = x;
            }
            return out;
        }
        out = new uint32[](length);
        uint256 maxOffset = opOffsets[length - 1];
        uint256 step = 0;
        for(uint256 i = 0; i < length; ++i)
        {
            uint256 offset = opOffsets[i];
            uint256 stop = offset < step || offset > maxOffset ? maxOffset : offset;
            for(; step < stop; ++step) x = _runImpl(x, argsMem);
            if(offset != step) break;
            out[i] = x;
        }
    }
}
