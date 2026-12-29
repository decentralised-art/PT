// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

/// @notice Reads a connector from its code. A connector is an EIP-1167 clone of ConnectorBase whose
/// code ends with immutable args (OpenZeppelin `Clones` layout); ConnectorBase documents the args.
/// Every reader takes the connector's address and copies at most 32 bytes into scratch memory, so
/// reading allocates nothing.
library ConnectorLayout
{
    uint256 internal constant NONE = 0xFF;
    uint256 internal constant CLONE_PREFIX = 45;

    uint256 internal constant H_CONTENT = 0;
    uint256 internal constant H_AUTHOR = 32;
    uint256 internal constant H_CONDITION_AT = 52;
    uint256 internal constant H_DIMS_AT = 54;
    uint256 internal constant H_RI_AT = 56;
    uint256 internal constant H_LABELS_AT = 58;
    uint256 internal constant H_SCALARS = 60;
    uint256 internal constant H_DIM_COUNT = 62;
    uint256 internal constant H_NAME_LENGTH = 63;
    uint256 internal constant H_DEPTH = 64;
    uint256 internal constant HEADER = 65;

    /// The largest depth a connector has: connectors nest at most 256 levels.
    uint256 internal constant MAX_DEPTH = 255;

    // ------------------------------------------------------------------ raw reads

    /// The 32 args bytes of `c` from `offset`; bytes past the code read as zero.
    function word(address c, uint256 offset) internal view returns (uint256 w)
    {
        assembly ("memory-safe")
        {
            extcodecopy(c, 0, add(CLONE_PREFIX, offset), 32)
            w := mload(0)
        }
    }

    function u8(address c, uint256 offset) internal view returns (uint256) { return word(c, offset) >> 248; }
    function u16(address c, uint256 offset) internal view returns (uint256) { return word(c, offset) >> 240; }
    function uN(address c, uint256 offset, uint256 width) internal view returns (uint256) { return word(c, offset) >> (256 - 8 * width); }
    function addr(address c, uint256 offset) internal view returns (address) { return address(uint160(word(c, offset) >> 96)); }

    /// `length` args bytes of `c` from `offset`, in newly allocated memory.
    function copy(address c, uint256 offset, uint256 length) internal view returns (bytes memory out)
    {
        out = new bytes(length);
        assembly ("memory-safe") { extcodecopy(c, add(out, 0x20), add(CLONE_PREFIX, offset), length) }
    }

    // ------------------------------------------------------------------ identity

    function contentHash(address c) internal view returns (bytes32) { return bytes32(word(c, H_CONTENT)); }
    function author(address c) internal view returns (address) { return addr(c, H_AUTHOR); }

    function name(address c) internal view returns (string memory)
    {
        uint256 counts = u16(c, H_DIM_COUNT);
        return string(copy(c, HEADER + 2 * (counts >> 8), counts & 0xFF));
    }

    // ------------------------------------------------------------------ structure

    function scalars(address c) internal view returns (uint32) { return uint32(u16(c, H_SCALARS)); }
    function dimensions(address c) internal view returns (uint32) { return uint32(u8(c, H_DIM_COUNT)); }

    /// 0 for a connector with no connector dependency, else one more than its deepest one.
    function depth(address c) internal view returns (uint256) { return u8(c, H_DEPTH); }

    /// Args offset of dimension `dim`, which must be below dimensions(c).
    function dimensionAt(address c, uint256 dim) internal view returns (uint256) { return u16(c, HEADER + 2 * dim); }

    /// Address of dependency `index`; the dependency table follows the name.
    function dependency(address c, uint256 index) internal view returns (address)
    {
        uint256 counts = u16(c, H_DIM_COUNT);
        return addr(c, HEADER + 2 * (counts >> 8) + (counts & 0xFF) + 2 + 21 * index);
    }

    /// The connector of dimension `dim`, zero for a scalar dimension.
    function composite(address c, uint256 dim) internal view returns (address)
    {
        uint256 index = u8(c, dimensionAt(c, dim));
        return index == NONE ? address(0) : dependency(c, index);
    }

    struct Operation
    {
        address transformation;
        uint32[] args;
    }

    /// The transformations of dimension `dim`, applied in turn one step each.
    function operations(address c, uint256 dim) internal view returns (Operation[] memory ops)
    {
        uint256 o = dimensionAt(c, dim);
        ops = new Operation[](u8(c, o + 1));
        o += 2;
        for(uint256 i = 0; i < ops.length; ++i)
        {
            uint256 argc = u8(c, o + 1);
            uint32[] memory args = new uint32[](argc);
            for(uint256 j = 0; j < argc; ++j) args[j] = uint32(uN(c, o + 2 + 4 * j, 4));
            ops[i] = Operation({transformation: dependency(c, u8(c, o)), args: args});
            o += 2 + 4 * argc;
        }
    }

    /// Args offset of the binding count of the dimension at `o`.
    function bindingsAt(address c, uint256 o) internal view returns (uint256)
    {
        uint256 count = u8(c, o + 1);
        o += 2;
        for(uint256 i = 0; i < count; ++i) o += 2 + 4 * u8(c, o + 1);
        return o;
    }

    /// The connector bound to each of the `slots` slots of dimension `dim`'s composite, zero where
    /// none is. `slots` is the composite's scalar count, which every bound slot is below.
    function staticBindings(address c, uint256 dim, uint256 slots)
        internal view returns (address[] memory bound, uint256 count)
    {
        bound = new address[](slots);
        uint256 o = bindingsAt(c, dimensionAt(c, dim));
        count = u8(c, o);
        for(uint256 i = 0; i < count; ++i) bound[u16(c, o + 1 + 3 * i)] = dependency(c, u8(c, o + 3 + 3 * i));
    }

    /// Each running instance field occupies one to four bytes, encoded as its width minus one.
    function runningInstanceWidths(uint256 widths)
        internal pure returns (uint256 position, uint256 start, uint256 shift, uint256 size)
    {
        position = (widths & 3) + 1;
        start = ((widths >> 2) & 3) + 1;
        shift = ((widths >> 4) & 3) + 1;
        size = position + start + shift;
    }

    /// The static running instance at `position`, found by binary search.
    function staticRunningInstance(address c, uint256 position)
        internal view returns (bool hasValue, uint32 startPoint, uint32 transformShift)
    {
        uint256 at = u16(c, H_RI_AT);
        uint256 head = word(c, at);
        uint256 widths = (head >> 232) & 0xFF;
        (uint256 positionWidth, uint256 startWidth, uint256 shiftWidth, uint256 size) = runningInstanceWidths(widths);
        uint256 low = 0;
        uint256 high = head >> 240;
        while(low < high)
        {
            uint256 mid = (low + high) / 2;
            uint256 entry = word(c, at + 3 + size * mid);
            uint256 found = entry >> (256 - 8 * positionWidth);
            if(found == position)
            {
                entry <<= 8 * positionWidth;
                return (true, uint32(entry >> (256 - 8 * startWidth)), uint32((entry << (8 * startWidth)) >> (256 - 8 * shiftWidth)));
            }
            if(found < position) low = mid + 1;
            else high = mid;
        }
        return (false, 0, 0);
    }

    // ------------------------------------------------------------------ labels

    /// Every scalar's label: `labels` holds each distinct label once, and `ids[scalarId]` indexes it,
    /// or `ids` is empty when every label is distinct.
    function labelTable(address c) internal view returns (uint32 scalarCount, bytes32[] memory labels, uint16[] memory ids)
    {
        uint256 at = u16(c, H_LABELS_AT);
        scalarCount = scalars(c);
        bytes memory section = copy(c, at, c.code.length - CLONE_PREFIX - at);
        uint256 k = _m(section, 0, 2);
        labels = new bytes32[](k);
        for(uint256 i = 0; i < k; ++i) labels[i] = bytes32(_m(section, 2 + 32 * i, 32));
        if(k == scalarCount) return (scalarCount, labels, ids);
        ids = new uint16[](scalarCount);
        uint256 width = k <= 256 ? 1 : 2;
        for(uint256 i = 0; i < scalarCount; ++i) ids[i] = uint16(_m(section, 2 + 32 * k + width * i, width));
    }

    /// `width` bytes of `b` from `o`, big-endian.
    function _m(bytes memory b, uint256 o, uint256 width) private pure returns (uint256 v)
    {
        assembly ("memory-safe") { v := shr(sub(256, mul(8, width)), mload(add(add(b, 0x20), o))) }
    }
}
