// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

import "../connector/ConnectorLayout.sol";
import "../registry/IRegistry.sol";
import "../transformation/ITransformation.sol";
import "../condition/ICondition.sol";
import "../error/Error.sol";
import "../ownable/OwnableBase.sol";
import "../types/RunningInstance.sol";

import "@openzeppelin/contracts/utils/Strings.sol";

struct PositionedRunningInstance {
    uint32 position;
    uint32 startPoint;
    uint32 transformShift;
}

struct Binding
{
    uint32 slotId;
    address composite;
    Binding[] forwarded;
}

struct DecomposeContext
{
    PositionedRunningInstance[] dynamicRi;
    uint32 dynamicRiIndex;
    address staticScopeConnector;
    // The connectors whose condition held, by open addressing; empty until the first condition.
    address[] passed;
    // Whether particles are generated: conditions, running instances and transformations are
    // evaluated only then.
    bool evaluate;
    // The particles of each scalar, written when evaluating.
    uint32[][] outBuffer;
    // The path of each scalar; empty when paths are not built.
    string[] paths;
    // The next scalar written and the next running instance position.
    uint32 dest;
    uint32 positionId;
}

/// One connector being walked: the next dimension to walk and what its parent passed it.
struct Frame
{
    address connector;
    uint32[] indexes;
    Binding[] bindings;
    uint32 dimId;
    uint32 dimensions;
    uint32 openSlotId;
    uint256 nextBinding;
    // "<path of the parent's dimension>/<connector name>:", when paths are built.
    string label;
}

interface IRunner
{
    function protocolId() external pure returns (bytes32);
    function protocolVersion() external pure returns (uint64);
    /// @notice The particles of every scalar of connector `name`: element s is scalar s, in the
    /// order of `scalarPaths` and of the connector's label table.
    function gen(address registryAddr, string memory name, uint32 particlesCount, PositionedRunningInstance[] memory dynamicRi) external view returns (uint32[][] memory);
    /// @notice What `gen` and `scalarPaths` return, from one walk of the connector.
    function genWithPaths(address registryAddr, string memory name, uint32 particlesCount, PositionedRunningInstance[] memory dynamicRi) external view returns (uint32[][] memory particles, string[] memory paths);
    /// @notice The path of every scalar of connector `name`, "/<connector>:<dimension>" per level.
    function scalarPaths(address registryAddr, string memory name) external view returns (string[] memory);
}

/// @notice Generates particles. Connectors are read from their code (ConnectorLayout) and their
/// transformations are called directly, so a connector is never called during generation.
contract Runner is IRunner, OwnableBase
{
    uint256 private constant PASSED_TABLE_SIZE = 256;
    uint256 private constant INITIAL_FRAMES = 16;

    function protocolId() external pure returns (bytes32)
    {
        return PT_PROTOCOL_ID;
    }

    function protocolVersion() external pure returns (uint64)
    {
        return PT_ENTITY_VERSION;
    }

    // ------------------------------------------------------------------ transformations

    /// The values of dimension `dimId` of `connector` at `particleIndexes` steps of its running instance.
    function _collect(address connector, uint32 dimId, RunningInstance memory runningInstance, uint32[] memory particleIndexes) private view returns (uint32[] memory)
    {
        uint32 length = uint32(particleIndexes.length);
        if(length == 0)
        {
            return new uint32[](0);
        }

        // A zero-based range needs only a count. Sorted selections can use sparse offsets.
        bool dense = true;
        bool sorted = true;
        uint32 maxIndex = particleIndexes[0];
        for(uint32 i = 0; i < length; ++i)
        {
            uint32 index = particleIndexes[i];
            if(index != i) dense = false;
            if(index < maxIndex) sorted = false;
            else maxIndex = index;
        }

        if(sorted && !dense) return _evaluate(connector, dimId, runningInstance, 0, particleIndexes);
        if(maxIndex == type(uint32).max) revert ParticleIndexOutOfRange();
        uint32[] memory space = _evaluate(connector, dimId, runningInstance, maxIndex + 1, new uint32[](0));
        if(dense) return space;

        uint32[] memory elements = new uint32[](length);
        for(uint32 i = 0; i < length; ++i)
        {
            elements[i] = space[particleIndexes[i]];
        }
        return elements;
    }

    /// Evaluate a range or sorted offsets with the same selection rules as ITransformation.runAt.
    function _evaluate(
        address connector,
        uint32 dimId,
        RunningInstance memory instance,
        uint32 count,
        uint32[] memory offsets
    ) private view returns (uint32[] memory out)
    {
        uint256 outputs = offsets.length == 0 ? count : offsets.length;
        ConnectorLayout.Operation[] memory operations = ConnectorLayout.operations(connector, dimId);
        uint256 length = operations.length;
        uint32 x = instance.startPoint;
        if(length == 1)
        {
            ConnectorLayout.Operation memory op = operations[0];
            out = ITransformation(op.transformation).runAt(x, count, offsets, op.args);
            if(out.length != outputs) revert TransformationOutputMismatch();
            return out;
        }

        out = new uint32[](outputs);
        if(length == 0)
        {
            for(uint256 i = 0; i < outputs; ++i) out[i] = x;
            return out;
        }

        bytes[] memory calls = _runCalls(operations);
        uint256 step = 0;
        for(uint256 i = 0; i < outputs; ++i)
        {
            uint256 target = offsets.length == 0 ? i : offsets[i];
            for(; step < target; ++step)
            {
                uint256 op = (uint256(instance.transformShift) + step) % length;
                x = _step(operations[op].transformation, calls[op], x);
            }
            out[i] = x;
        }
    }

    /// The calldata of `run(x, args)` for each operation, with x left for `_step` to fill.
    function _runCalls(ConnectorLayout.Operation[] memory operations) private pure returns (bytes[] memory calls)
    {
        calls = new bytes[](operations.length);
        for(uint256 i = 0; i < operations.length; ++i)
        {
            calls[i] = abi.encodeCall(ITransformation.run, (0, operations[i].args));
        }
    }

    /// `transformation.run(x, args)` through `runCall`, its calldata from `_runCalls`. The calldata
    /// is reused for every step, so stepping allocates no memory. A revert bubbles up, and a result
    /// that is not one uint32 reverts, as a Solidity call would.
    function _step(address transformation, bytes memory runCall, uint32 x) private view returns (uint32 y)
    {
        assembly ("memory-safe")
        {
            mstore(add(runCall, 0x24), x)
            if iszero(staticcall(gas(), transformation, add(runCall, 0x20), mload(runCall), 0, 0x20))
            {
                let p := mload(0x40)
                returndatacopy(p, 0, returndatasize())
                revert(p, returndatasize())
            }
            if or(lt(returndatasize(), 0x20), gt(mload(0), 0xffffffff)) { revert(0, 0) }
            y := mload(0)
        }
    }

    // ------------------------------------------------------------------ running instances

    /// Position zero selects the root. A local static instance takes priority over the root's
    /// position table. A child root supplies a default only when the position has no instance.
    function resolveRunningInstance(
        address connector,
        uint32 localPosition,
        DecomposeContext memory context,
        address fallbackConnector
    ) private view returns (RunningInstance memory instance)
    {
        uint32 position = context.positionId;
        address root = context.staticScopeConnector;
        (bool hasStatic, uint32 start, uint32 shift) =
            ConnectorLayout.staticRunningInstance(connector, connector == root ? position : localPosition);
        if(!hasStatic && connector != root)
            (hasStatic, start, shift) = ConnectorLayout.staticRunningInstance(root, position);

        // The walk visits consecutive positions and dynamic entries are strictly increasing.
        uint32 i = context.dynamicRiIndex;
        if(i < context.dynamicRi.length && context.dynamicRi[i].position == position)
        {
            if(hasStatic) revert RunningInstanceStaticOverride(position);
            context.dynamicRiIndex = i + 1;
            return RunningInstance(context.dynamicRi[i].startPoint, context.dynamicRi[i].transformShift);
        }

        if(!hasStatic && fallbackConnector != address(0))
            (, start, shift) = ConnectorLayout.staticRunningInstance(fallbackConnector, 0);
        return RunningInstance(start, shift);
    }

    // ------------------------------------------------------------------ bindings

    /// Bindings are unique and ordered by slot, both in the definition and after forwarding.
    /// A static replacement exposes its scalar range to the parent. An open slot exposes one point.
    function buildChildBindings(Frame memory parent, uint32 dimId, address child)
        private view returns (Binding[] memory childBindings)
    {
        uint32 slots = ConnectorLayout.scalars(child);
        (address[] memory defaults, uint256 staticCount) = ConnectorLayout.staticBindings(parent.connector, dimId, slots);
        uint256 capacity = staticCount + parent.bindings.length - parent.nextBinding;
        if(capacity == 0)
        {
            parent.openSlotId += slots;
            return new Binding[](0);
        }
        childBindings = new Binding[](capacity < slots ? capacity : slots);
        uint256 count = 0;
        for(uint32 slot = 0; slot < slots; ++slot)
        {
            address composite = defaults[slot];
            uint32 start = parent.openSlotId;
            parent.openSlotId += composite == address(0) ? 1 : ConnectorLayout.scalars(composite);

            uint256 first = parent.nextBinding;
            while(parent.nextBinding < parent.bindings.length && parent.bindings[parent.nextBinding].slotId < parent.openSlotId)
                ++parent.nextBinding;

            if(composite == address(0))
            {
                if(first == parent.nextBinding) continue;
                Binding memory replacement = parent.bindings[first];
                childBindings[count++] = Binding(slot, replacement.composite, replacement.forwarded);
                continue;
            }

            Binding[] memory forwarded = new Binding[](parent.nextBinding - first);
            for(uint256 i = 0; i < forwarded.length; ++i)
            {
                Binding memory binding = parent.bindings[first + i];
                forwarded[i] = Binding(binding.slotId - start, binding.composite, binding.forwarded);
            }
            childBindings[count++] = Binding(slot, composite, forwarded);
        }
        // Only the first count slots received a binding.
        assembly ("memory-safe") { mstore(childBindings, count) }
    }

    // ------------------------------------------------------------------ generation

    /// Reverts ConditionNotMet unless the condition of `connector`, if it has one, holds for the
    /// arguments in its code. Each connector's condition is evaluated once per generation; with more
    /// than PASSED_TABLE_SIZE conditioned connectors, the rest are evaluated at every visit.
    function _checkCondition(address connector, DecomposeContext memory context) private view
    {
        uint256 at = ConnectorLayout.u16(connector, ConnectorLayout.H_CONDITION_AT);
        uint256 head = ConnectorLayout.word(connector, at);
        if((head >> 248) == ConnectorLayout.NONE) return;
        if(context.passed.length == 0) context.passed = new address[](PASSED_TABLE_SIZE);
        address[] memory passed = context.passed;
        uint256 slot = uint160(connector) % PASSED_TABLE_SIZE;
        for(uint256 probe = 0; probe < PASSED_TABLE_SIZE; ++probe)
        {
            address entry = passed[slot];
            if(entry == connector) return;
            if(entry == address(0)) break;
            slot = (slot + 1) % PASSED_TABLE_SIZE;
        }

        address condition = ConnectorLayout.dependency(connector, head >> 248);
        uint256 argc = (head >> 240) & 0xFF;
        uint256 argsAt = ConnectorLayout.CLONE_PREFIX + at + 2;
        bytes4 selector = ICondition.check.selector;
        bool holds;
        // The check(int32[]) calldata is written past the free memory pointer, which stays where it is.
        assembly ("memory-safe")
        {
            let p := mload(0x40)
            mstore(p, selector)
            mstore(add(p, 0x04), 0x20)
            mstore(add(p, 0x24), argc)
            for { let i := 0 } lt(i, argc) { i := add(i, 1) }
            {
                extcodecopy(connector, 0, add(argsAt, mul(4, i)), 4)
                mstore(add(add(p, 0x44), mul(0x20, i)), signextend(3, shr(224, mload(0))))
            }
            if iszero(staticcall(gas(), condition, p, add(0x44, mul(0x20, argc)), 0, 0x20))
            {
                returndatacopy(p, 0, returndatasize())
                revert(p, returndatasize())
            }
            if or(lt(returndatasize(), 0x20), gt(mload(0), 1)) { revert(0, 0) }
            holds := mload(0)
        }
        if(!holds) revert ConditionNotMet(keccak256(bytes(ConnectorLayout.name(connector))));
        if(passed[slot] == address(0)) passed[slot] = connector;
    }

    /// Walks `root` depth first, as a recursive decomposition would: a dimension's composite or
    /// bound connector is walked completely before the next dimension of its parent. Each scalar
    /// receives, in label table order, its particles when evaluating and its path when paths are
    /// built. Frames live in memory, so how deep the walk goes is bounded by gas alone; it can exceed
    /// the depth of the connector graph, since a binding puts its connector below the bound slot.
    function _walk(address root, uint32[] memory indexes, DecomposeContext memory context) private view
    {
        Frame[] memory stack = new Frame[](INITIAL_FRAMES);
        uint256 depth;
        (stack, depth) = _enter(stack, 0, root, indexes, new Binding[](0), "", context);
        bool withPaths = context.paths.length != 0;
        while(depth != 0)
        {
            Frame memory frame = stack[depth - 1];
            if(frame.dimId == frame.dimensions)
            {
                assert(frame.openSlotId == ConnectorLayout.scalars(frame.connector));
                --depth;
                continue;
            }
            address connector = frame.connector;
            uint32 dimId = frame.dimId;
            frame.dimId = dimId + 1;

            address child = ConnectorLayout.composite(connector, dimId);
            Binding[] memory childBindings;
            if(child != address(0))
            {
                childBindings = buildChildBindings(frame, dimId, child);
            }
            else
            {
                if(frame.nextBinding < frame.bindings.length && frame.bindings[frame.nextBinding].slotId == frame.openSlotId)
                {
                    Binding memory binding = frame.bindings[frame.nextBinding++];
                    child = binding.composite;
                    childBindings = binding.forwarded;
                }
                ++frame.openSlotId;
            }

            // Every dimension is evaluated: a scalar's values are its particles, a composite's
            // are the indexes its connector is decomposed at.
            uint32[] memory values;
            if(context.evaluate)
            {
                RunningInstance memory runningInstance = resolveRunningInstance(connector, dimId + 1, context, child);
                values = _collect(connector, dimId, runningInstance, frame.indexes);
            }
            context.positionId += 1;

            string memory path;
            if(withPaths) path = string.concat(frame.label, Strings.toString(dimId));

            if(child == address(0))
            {
                if(context.evaluate) context.outBuffer[context.dest] = values;
                if(withPaths) context.paths[context.dest] = path;
                ++context.dest;
                continue;
            }

            (stack, depth) = _enter(stack, depth, child, values, childBindings, path, context);
        }
    }

    /// Pushes `connector` onto `stack` at `depth`, after checking its condition when evaluating, and
    /// returns the stack and its new depth. A full stack is copied into one twice its size; the frame
    /// already at `depth` is reused.
    function _enter(
        Frame[] memory stack,
        uint256 depth,
        address connector,
        uint32[] memory indexes,
        Binding[] memory bindings,
        string memory prefix,
        DecomposeContext memory context
    ) private view returns (Frame[] memory, uint256)
    {
        if(context.evaluate) _checkCondition(connector, context);
        if(depth == stack.length)
        {
            Frame[] memory grown = new Frame[](2 * depth);
            for(uint256 i = 0; i < depth; ++i) grown[i] = stack[i];
            stack = grown;
        }
        Frame memory frame = stack[depth];
        frame.connector = connector;
        frame.indexes = indexes;
        frame.bindings = bindings;
        frame.dimId = 0;
        frame.dimensions = ConnectorLayout.dimensions(connector);
        frame.openSlotId = 0;
        frame.nextBinding = 0;
        if(context.paths.length != 0) frame.label = string.concat(prefix, "/", ConnectorLayout.name(connector), ":");
        return (stack, depth + 1);
    }

    /// The runner holds no registry of its own: the root connector is looked up in
    /// `registryAddr`, and every dependency is the one the connector pinned when it was published.
    function gen(address registryAddr, string memory name, uint32 particlesCount, PositionedRunningInstance[] memory dynamicRi) external view returns (uint32[][] memory particles)
    {
        (particles, ) = _generate(registryAddr, name, particlesCount, dynamicRi, false);
    }

    function genWithPaths(address registryAddr, string memory name, uint32 particlesCount, PositionedRunningInstance[] memory dynamicRi) external view returns (uint32[][] memory particles, string[] memory paths)
    {
        return _generate(registryAddr, name, particlesCount, dynamicRi, true);
    }

    function _generate(
        address registryAddr,
        string memory name,
        uint32 particlesCount,
        PositionedRunningInstance[] memory dynamicRi,
        bool withPaths
    ) private view returns (uint32[][] memory particles, string[] memory paths)
    {
        if(particlesCount == 0) revert InvalidParticlesCount();
        address connector = _resolve(registryAddr, name);

        for(uint32 i = 1; i < dynamicRi.length; ++i)
        {
            uint32 previousPosition = dynamicRi[i - 1].position;
            uint32 position = dynamicRi[i].position;
            if(previousPosition == position)
            {
                revert RunningInstanceDuplicate(position);
            }
            if(previousPosition > position)
            {
                revert RunningInstanceNotSorted(previousPosition, position);
            }
        }

        uint32 numberOfScalars = ConnectorLayout.scalars(connector);
        assert(numberOfScalars > 0);
        particles = new uint32[][](numberOfScalars);
        if(withPaths) paths = new string[](numberOfScalars);

        // The root's running instance gives the index of its first particle; the root is
        // decomposed at particlesCount consecutive indexes from there.
        DecomposeContext memory context;
        context.dynamicRi = dynamicRi;
        context.staticScopeConnector = connector;
        context.evaluate = true;
        context.outBuffer = particles;
        context.paths = paths;
        uint32 start = resolveRunningInstance(connector, 0, context, address(0)).startPoint;
        if(uint256(start) + particlesCount - 1 > type(uint32).max) revert ParticleIndexOutOfRange();

        uint32[] memory indexes = new uint32[](particlesCount);
        for(uint32 i = 0; i < particlesCount; ++i)
        {
            indexes[i] = i + start;
        }

        context.positionId = 1;
        _walk(connector, indexes, context);
        assert(context.dest == numberOfScalars);
    }

    /// The paths of `gen`'s scalars, from a walk that evaluates nothing.
    function scalarPaths(address registryAddr, string memory name) external view returns (string[] memory paths)
    {
        address connector = _resolve(registryAddr, name);
        paths = new string[](ConnectorLayout.scalars(connector));
        DecomposeContext memory context;
        context.paths = paths;
        context.positionId = 1;
        _walk(connector, new uint32[](0), context);
        assert(context.dest == paths.length);
    }

    function _resolve(address registryAddr, string memory name) private view returns (address connector)
    {
        connector = IRegistry(registryAddr).resolve(IRegistry.EntityKind.Connector, name);
        if(connector == address(0)) revert RunnerConnectorMissing();
    }
}
