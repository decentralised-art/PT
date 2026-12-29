// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

import "./IConnector.sol";
import "./ConnectorLayout.sol";

import "../registry/IRegistry.sol";
import "../entity/PTEntity.sol";
import "../error/Error.sol";
import "../utils/FormatHashLib.sol";

/// @notice The shared implementation of every connector. A connector is an EIP-1167 clone of this
/// contract whose code ends with immutable args (OpenZeppelin `Clones` layout) holding its whole
/// definition, so a connector has no storage. The registry builds the args with `build` and deploys
/// the clone. The Runner, the registry and these getters read the clone's code through ConnectorLayout.
///
/// Args, big-endian:
///   bytes32 contentHash | address author
///   | u16 conditionAt | u16 dimsAt | u16 riAt | u16 labelsAt | u16 scalars | u8 dimCount | u8 nameLength
///   | u8 depth | u16 dimensionAt[dimCount] | name | definition (as published) | u16 distinct
///   | bytes32 labels[distinct] | ids[scalars], only when distinct < scalars: one byte each when
///   distinct <= 256, else two
/// The `*At` fields are offsets into the args, and dimensionAt[d] is the args offset of dimension d,
/// so a reader finds any field with a few 32-byte code reads. `depth` is 0 for a connector with no
/// connector dependency, else one more than its deepest one; it is at most ConnectorLayout.MAX_DEPTH.
///
/// Definition:
///   u8 depCount | (u8 kind, address)[depCount]
///   | u8 condition (dependency index, 0xFF for none) | u8 argc | i32 args[argc]
///   | u8 dimCount | dimension[dimCount]
///   | u16 riCount | u8 widths | (position, startPoint, transformShift)[riCount]
/// A dimension is
///   u8 composite (dependency index, 0xFF for none) | u8 opCount | (u8 dep, u8 argc, u32 args[argc])[opCount]
///   | u8 bindingCount | (u16 slot, u8 dep)[bindingCount]
/// Static running instance fields take wPos, wStart and wShift bytes, where
/// widths = (wPos - 1) | (wStart - 1) << 2 | (wShift - 1) << 4.
contract ConnectorBase is IConnector
{
    uint256 private constant NONE = ConnectorLayout.NONE;
    uint256 private constant HEADER = ConnectorLayout.HEADER;
    uint256 private constant MAX_ARGS = 24531;

    struct Table
    {
        bool loaded;
        uint256 scalars;
        bytes32[] labels;
        uint16[] ids;
    }

    /// State of one `build`: offsets are into the definition.
    struct Build
    {
        address registry;
        bytes32 nameHash;
        uint256 depCount;
        uint256 dimsAt;
        uint256 riAt;
        uint256 dimCount;
        uint256 scalars;
        uint256 depth;
        Table[] tables;
        uint256[] argc;
        bool[] used;
        uint256[] dimStart;
        uint256[] dimComposite;
        uint256[] dimBindings;
    }

    // ------------------------------------------------------------------ build

    /// @notice The clone args of the connector `definition` describes, as `registry` publishes it
    /// for `author_`. Dependency i is `dependencyNames[i]` and must be the entity `registry`
    /// resolves that name to. A zero registry rebuilds the immutable pins without name lookups,
    /// for verification of a published clone. Reverts on any definition the connector could not run.
    function build(
        address registry,
        address author_,
        string calldata name,
        bytes32 contentHash_,
        bytes calldata definition,
        string[] calldata dependencyNames
    ) external view returns (bytes memory)
    {
        uint256 nameLength = bytes(name).length;
        if(nameLength == 0) revert EmptyEntityName();
        if(nameLength > 255) revert ConnectorDefinitionMalformed();

        Build memory b;
        b.registry = registry;
        b.nameHash = keccak256(bytes(name));
        b.depCount = _c8(definition, 0);
        if(dependencyNames.length != b.depCount) revert ConnectorDependencyMismatch();
        _checkDependencies(b, definition, dependencyNames);

        uint256 conditionAt = 1 + 21 * b.depCount;
        uint256 o = _checkCondition(b, definition, dependencyNames, conditionAt);
        o = _checkDimensions(b, definition, dependencyNames, o);
        o = _checkRunningInstances(b, definition, o);
        if(o != definition.length) revert ConnectorDefinitionMalformed();
        for(uint256 i = 0; i < b.depCount; ++i)
            if(!b.used[i]) revert ConnectorDependencyMismatch();
        if(b.scalars == 0 || b.scalars > type(uint16).max) revert InvalidScalarHashes();

        uint256 base = HEADER + 2 * b.dimCount + nameLength;
        // The label section holds a u16 count and at least one label, plus at least a byte per scalar
        // unless every label is distinct, which with two or more scalars takes more. A connector
        // past this bound is refused before its labels are computed.
        uint256 labelsAt = base + definition.length;
        if(labelsAt + 2 + 32 + (b.scalars > 1 ? b.scalars : 0) > MAX_ARGS) revert ConnectorTooLarge();
        bytes memory dimensionAt = new bytes(2 * b.dimCount);
        for(uint256 d = 0; d < b.dimCount; ++d)
        {
            dimensionAt[2 * d] = bytes1(uint8((base + b.dimStart[d]) >> 8));
            dimensionAt[2 * d + 1] = bytes1(uint8(base + b.dimStart[d]));
        }
        bytes memory args = bytes.concat(
            abi.encodePacked(contentHash_, author_,
                uint16(base + conditionAt), uint16(base + b.dimsAt), uint16(base + b.riAt),
                uint16(labelsAt), uint16(b.scalars), uint8(b.dimCount), uint8(nameLength),
                uint8(b.depth)),
            dimensionAt,
            bytes(name),
            definition,
            _labelSection(b, definition, (MAX_ARGS - labelsAt - 2) / 32));
        if(args.length > MAX_ARGS) revert ConnectorTooLarge();
        return args;
    }

    /// Verifies each address against the registry, when given, and refuses duplicate dependencies.
    function _checkDependencies(Build memory b, bytes calldata def, string[] calldata names) private view
    {
        b.tables = new Table[](b.depCount);
        b.argc = new uint256[](b.depCount);
        b.used = new bool[](b.depCount);
        for(uint256 i = 0; i < b.depCount; ++i)
        {
            uint256 kind = _c8(def, 1 + 21 * i);
            address dependency = _caddr(def, 2 + 21 * i);
            if(kind > uint8(IRegistry.EntityKind.Condition)) revert ConnectorDefinitionMalformed();
            if(dependency == address(0)
               || (b.registry != address(0) && IRegistry(b.registry).resolve(IRegistry.EntityKind(kind), names[i]) != dependency))
                revert ConnectorDependencyMismatch();
            for(uint256 j = 0; j < i; ++j)
                if(_caddr(def, 2 + 21 * j) == dependency) revert ConnectorDependencyMismatch();
        }
    }

    function _checkCondition(Build memory b, bytes calldata def, string[] calldata names, uint256 o) private view returns (uint256)
    {
        uint256 condition = _c8(def, o);
        uint256 argc = _c8(def, o + 1);
        if(condition == NONE)
        {
            if(argc != 0) revert ConditionArgumentsMismatch(keccak256(""));
        }
        else if(_argsCount(b, def, condition, uint8(IRegistry.EntityKind.Condition)) != argc)
        {
            revert ConditionArgumentsMismatch(keccak256(bytes(names[condition])));
        }
        return o + 2 + 4 * argc;
    }

    function _checkDimensions(Build memory b, bytes calldata def, string[] calldata names, uint256 o) private view returns (uint256)
    {
        b.dimsAt = o;
        uint256 dimCount = _c8(def, o);
        if(dimCount == 0) revert ZeroDimensions();
        b.dimCount = dimCount;
        b.dimStart = new uint256[](dimCount);
        b.dimComposite = new uint256[](dimCount);
        b.dimBindings = new uint256[](dimCount);
        o += 1;
        for(uint256 d = 0; d < dimCount; ++d)
        {
            b.dimStart[d] = o;
            uint256 composite = _c8(def, o);
            uint256 opCount = _c8(def, o + 1);
            o += 2;
            b.dimComposite[d] = composite;
            for(uint256 i = 0; i < opCount; ++i)
            {
                uint256 dep = _c8(def, o);
                uint256 argc = _c8(def, o + 1);
                if(_argsCount(b, def, dep, uint8(IRegistry.EntityKind.Transformation)) != argc)
                    revert TransformationArgumentsMismatch(keccak256(bytes(names[dep])));
                o += 2 + 4 * argc;
            }
            uint256 bindingCount = _c8(def, o);
            b.dimBindings[d] = o;
            o += 1;
            if(composite == NONE)
            {
                if(bindingCount != 0) revert ConnectorDimensionsMismatch(b.nameHash);
                b.scalars += 1;
                continue;
            }
            uint256 childScalars = _table(b, def, composite).scalars;
            b.scalars += childScalars;
            for(uint256 i = 0; i < bindingCount; ++i)
            {
                uint256 slot = _c16(def, o);
                if(slot >= childScalars || (i > 0 && slot <= _c16(def, o - 3))) revert ConnectorDimensionsMismatch(b.nameHash);
                b.scalars = b.scalars + _table(b, def, _c8(def, o + 2)).scalars - 1;
                o += 3;
            }
        }
        return o;
    }

    function _checkRunningInstances(Build memory b, bytes calldata def, uint256 o) private pure returns (uint256)
    {
        b.riAt = o;
        uint256 count = _c16(def, o);
        uint256 widths = _c8(def, o + 2);
        if(widths > 0x3F) revert ConnectorDefinitionMalformed();
        (uint256 positionWidth, , , uint256 size) = ConnectorLayout.runningInstanceWidths(widths);
        o += 3;
        for(uint256 i = 1; i < count; ++i)
            if(_cN(def, o + size * i, positionWidth) <= _cN(def, o + size * (i - 1), positionWidth))
                revert ConnectorDimensionsMismatch(b.nameHash);
        return o + size * count;
    }

    function _useDependency(Build memory b, bytes calldata def, uint256 dep, uint256 kind) private pure returns (address)
    {
        if(dep >= b.depCount || _c8(def, 1 + 21 * dep) != kind) revert ConnectorDependencyMismatch();
        b.used[dep] = true;
        return _caddr(def, 2 + 21 * dep);
    }

    /// The argument count of dependency `dep`, read once, after checking it is of `kind`.
    function _argsCount(Build memory b, bytes calldata def, uint256 dep, uint256 kind) private view returns (uint256)
    {
        address dependency = _useDependency(b, def, dep, kind);
        if(b.argc[dep] == 0) b.argc[dep] = uint256(IPTCallable(dependency).getArgsCount()) + 1;
        return b.argc[dep] - 1;
    }

    /// The label table of connector dependency `dep`, read once. Every connector dependency passes
    /// here, so the connector's depth follows from theirs.
    function _table(Build memory b, bytes calldata def, uint256 dep) private view returns (Table memory t)
    {
        address child = _useDependency(b, def, dep, uint8(IRegistry.EntityKind.Connector));
        t = b.tables[dep];
        if(!t.loaded)
        {
            uint256 childDepth = ConnectorLayout.depth(child);
            if(childDepth == ConnectorLayout.MAX_DEPTH) revert ConnectorTooDeep();
            if(childDepth >= b.depth) b.depth = childDepth + 1;
            uint32 scalars;
            (scalars, t.labels, t.ids) = ConnectorLayout.labelTable(child);
            t.scalars = scalars;
            t.loaded = true;
            b.tables[dep] = t;
        }
    }

    /// Labels every scalar: a local leaf dimension gets H(name, dimension); a composite slot keeps
    /// its child's label, or takes the labels of the connector bound to it. More than `maxDistinct`
    /// distinct labels would not fit the args, so the next one reverts ConnectorTooLarge.
    function _labelSection(Build memory b, bytes calldata def, uint256 maxDistinct) private pure returns (bytes memory)
    {
        bytes32[] memory distinct = new bytes32[](maxDistinct < b.scalars ? maxDistinct : b.scalars);
        uint16[] memory ids = new uint16[](b.scalars);
        uint256[][] memory maps = new uint256[][](b.depCount);
        uint256 k = 0;
        uint256 s = 0;
        for(uint256 d = 0; d < b.dimComposite.length; ++d)
        {
            uint256 composite = b.dimComposite[d];
            if(composite == NONE)
            {
                (ids[s], k) = _find(distinct, k, FormatHashLib.scalarPathLabelHash(b.nameHash, FormatHashLib.dimPathHash(uint32(d))));
                ++s;
                continue;
            }
            uint256 o = b.dimBindings[d];
            uint256 bindingCount = _c8(def, o);
            uint256 bound = 0;
            Table memory child = b.tables[composite];
            for(uint256 slot = 0; slot < child.scalars; ++slot)
            {
                if(bound < bindingCount && _c16(def, o + 1 + 3 * bound) == slot)
                {
                    uint256 dep = _c8(def, o + 3 + 3 * bound);
                    Table memory replacement = b.tables[dep];
                    for(uint256 j = 0; j < replacement.scalars; ++j)
                    {
                        (ids[s], k) = _mapped(distinct, k, maps, dep, replacement, j);
                        ++s;
                    }
                    ++bound;
                    continue;
                }
                (ids[s], k) = _mapped(distinct, k, maps, composite, child, slot);
                ++s;
            }
        }

        bytes memory section = abi.encodePacked(uint16(k));
        assembly ("memory-safe") { mstore(distinct, k) }
        section = bytes.concat(section, abi.encodePacked(distinct));
        if(k == b.scalars) return section;
        bytes memory packed = new bytes(k <= 256 ? b.scalars : 2 * b.scalars);
        for(uint256 i = 0; i < b.scalars; ++i)
        {
            if(k <= 256)
            {
                packed[i] = bytes1(uint8(ids[i]));
                continue;
            }
            packed[2 * i] = bytes1(uint8(ids[i] >> 8));
            packed[2 * i + 1] = bytes1(uint8(ids[i]));
        }
        return bytes.concat(section, packed);
    }

    /// This connector's id of a child's label; each child label is searched for once.
    function _mapped(bytes32[] memory distinct, uint256 k, uint256[][] memory maps, uint256 dep, Table memory t, uint256 slot)
        private pure returns (uint16, uint256)
    {
        uint256 local = t.ids.length == 0 ? slot : t.ids[slot];
        if(maps[dep].length == 0) maps[dep] = new uint256[](t.labels.length);
        uint256 mapped = maps[dep][local];
        if(mapped != 0) return (uint16(mapped - 1), k);
        uint16 id;
        (id, k) = _find(distinct, k, t.labels[local]);
        maps[dep][local] = uint256(id) + 1;
        return (id, k);
    }

    function _find(bytes32[] memory distinct, uint256 k, bytes32 label) private pure returns (uint16, uint256)
    {
        for(uint256 i = 0; i < k; ++i)
            if(distinct[i] == label) return (uint16(i), k);
        if(k == distinct.length) revert ConnectorTooLarge();
        distinct[k] = label;
        return (uint16(k), k + 1);
    }

    // ------------------------------------------------------------------ identity

    function identity() external view override returns (uint8, uint64, string memory, bytes32)
    {
        return (PTEntityKind.CONNECTOR, PT_ENTITY_VERSION, ConnectorLayout.name(address(this)), ConnectorLayout.contentHash(address(this)));
    }

    function author() external view returns (address)
    {
        return ConnectorLayout.author(address(this));
    }

    // ------------------------------------------------------------------ labels

    function labelTable() public view returns (uint32 scalars, bytes32[] memory labels, uint16[] memory ids)
    {
        return ConnectorLayout.labelTable(address(this));
    }

    function getScalarsCount() external view returns (uint32)
    {
        return ConnectorLayout.scalars(address(this));
    }

    // Merged scalar label hash H(scalar-kind-hash, tail-path-hash).
    function getScalarHash(uint32 scalarId) external view returns (bytes32)
    {
        (uint32 scalars, bytes32[] memory labels, uint16[] memory ids) = labelTable();
        if(scalarId >= scalars) revert ScalarIdOutOfRange();
        return labels[ids.length == 0 ? scalarId : ids[scalarId]];
    }

    function getFormatHash() external view returns (bytes32)
    {
        (, bytes32[] memory labels, ) = labelTable();
        return FormatHashLib.computeFormatHash(labels);
    }

    // ------------------------------------------------------------------ calldata reads

    function _c8(bytes calldata b, uint256 o) private pure returns (uint256 v) { assembly { v := byte(0, calldataload(add(b.offset, o))) } }
    function _c16(bytes calldata b, uint256 o) private pure returns (uint256 v) { assembly { v := shr(240, calldataload(add(b.offset, o))) } }
    function _cN(bytes calldata b, uint256 o, uint256 width) private pure returns (uint256 v) { assembly { v := shr(sub(256, mul(8, width)), calldataload(add(b.offset, o))) } }
    function _caddr(bytes calldata b, uint256 o) private pure returns (address v) { assembly { v := shr(96, calldataload(add(b.offset, o))) } }
}
