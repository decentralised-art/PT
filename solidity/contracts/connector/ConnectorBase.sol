// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

import "./IConnector.sol";
import "./ConnectorDefinition.sol";

import "../registry/IRegistry.sol";
import "../transformation/ITransformation.sol";
import "../condition/ICondition.sol";

import "../entity/PTEntity.sol";
import "../error/Error.sol";
import "../utils/FormatHashLib.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";

contract ConnectorBase is IConnector, PTEntityBase
{
    /// One storage slot per entry; `present` tells a stored instance from an absent position.
    struct StaticRunningInstance
    {
        uint32 startPoint;
        uint32 transformShift;
        bool present;
    }

    IRegistry                private _registry;

    ITransformation[][]      private _transformations;
    uint32[][][]             private _transformationArgs;
    bytes32                  private _definitionHash;

    IConnector[]             private _composites;
    uint32[][]               private _bindingSlotIds;
    IConnector[][]           private _bindingComposites;
    mapping(uint32 => StaticRunningInstance) private _staticRunningInstances;

    uint32                   private _scalars;
    uint32                   private _openSlots;
    // Shares the slot of _scalars, so telling the identity index apart costs no extra read.
    uint32                   private _distinctLabels;
    // Each distinct scalar label once, in first-seen order.
    bytes32[]                private _scalarLabels;
    // Per scalar, the index of its label in _scalarLabels; not stored when every label is distinct.
    uint16[]                 private _scalarLabelIds;
    bytes32                  private _formatHash;

    ICondition               private _condition;
    int32[]                  private _conditionCheckArgs;

    bool                     private _finalized;

    constructor() PTEntityBase("PTConnectorImplementation", bytes32(uint256(1)), bytes32(uint256(1)))
    {
        _registry = IRegistry(address(this));
    }

    function initialize(
        address registryAddr,
        bytes32 contentHash_,
        bytes32 metadataHash_,
        ConnectorDefinition memory definition
    ) external
    {
        if(address(_registry) != address(0)) revert ConnectorAlreadyFinalized();
        if(registryAddr == address(0)) revert ZeroRegistry();
        if(msg.sender != registryAddr) revert ConnectorRegistryMismatch();
        uint32 dimensionsCount = uint32(definition.transformations.length);
        if(dimensionsCount == 0) revert ZeroDimensions();
        if(definition.transformations.length != dimensionsCount) revert InvalidDimensions();

        _registry = IRegistry(registryAddr);
        _initializeEntity(definition.name, contentHash_, metadataHash_);
        _definitionHash = keccak256(abi.encode(definition));
        _transformations = new ITransformation[][](dimensionsCount);
        _transformationArgs = new uint32[][][](dimensionsCount);
        bool[] memory usedDependencies = new bool[](definition.dependencies.length);
        for(uint32 dimId = 0; dimId < dimensionsCount; ++dimId)
        {
            for(uint256 opId = 0; opId < definition.transformations[dimId].length; ++opId)
            {
                ConnectorOperation memory operation = definition.transformations[dimId][opId];
                ITransformation transformation = ITransformation(_resolveDependency(
                    IRegistry.EntityKind.Transformation, operation.name, definition.dependencies, usedDependencies));
                if(operation.args.length != transformation.getArgsCount())
                    revert TransformationArgumentsMismatch(keccak256(bytes(operation.name)));
                _transformations[dimId].push(transformation);
                _transformationArgs[dimId].push(operation.args);
            }
        }
        _finalizeInit(definition, usedDependencies);
        for(uint256 i = 0; i < usedDependencies.length; ++i)
            if(!usedDependencies[i]) revert ConnectorDependencyMismatch();
    }

    function ptKind() external pure virtual override returns (uint8)
    {
        return PTEntityKind.CONNECTOR;
    }

    function registry() external view returns (address)
    {
        return address(_registry);
    }

    function definitionHash() external view returns (bytes32)
    {
        return _definitionHash;
    }

    function executionHash() external view returns (bytes32)
    {
        return keccak256(abi.encode(_definitionHash, ERC1967Utils.getImplementation().codehash));
    }

    function _resolveDependency(
        IRegistry.EntityKind kind,
        string memory name,
        ConnectorDependency[] memory dependencies,
        bool[] memory usedDependencies
    ) private view returns (address entity)
    {
        entity = _registry.resolve(kind, name);
        if(entity == address(0))
        {
            if(kind == IRegistry.EntityKind.Transformation) revert TransformationMissing(keccak256(bytes(name)));
            if(kind == IRegistry.EntityKind.Condition) revert ConditionMissing(keccak256(bytes(name)));
            revert ConnectorMissing(keccak256(bytes(name)));
        }
        for(uint256 i = 0; i < dependencies.length; ++i)
        {
            if(dependencies[i].kind == uint8(kind) && keccak256(bytes(dependencies[i].name)) == keccak256(bytes(name)))
            {
                if(dependencies[i].contentHash == bytes32(0) || IPTEntity(entity).contentHash() != dependencies[i].contentHash)
                    revert ConnectorDependencyMismatch();
                bytes32 execution = _registry.executionHash(kind, name);
                if(dependencies[i].executionHash == bytes32(0) || dependencies[i].executionHash != execution)
                    revert ConnectorDependencyMismatch();
                usedDependencies[i] = true;
                return entity;
            }
        }
        revert ConnectorDependencyMismatch();
    }

    function _findBindingComposite(uint32 dimId, uint32 slotId) internal view returns (IConnector)
    {
        for(uint32 i = 0; i < _bindingSlotIds[dimId].length; ++i)
        {
            if(_bindingSlotIds[dimId][i] == slotId)
            {
                return _bindingComposites[dimId][i];
            }
        }

        return IConnector(address(0));
    }

    function _finalizeInit(ConnectorDefinition memory definition, bool[] memory usedDependencies) private
    {
        if(_finalized) revert ConnectorAlreadyFinalized();
        uint32[] memory compositeDimIds = definition.compositeDimIds;
        string[] memory compositeNames = definition.compositeNames;
        uint32[] memory bindingDimIds = definition.bindingDimIds;
        uint32[] memory bindingSlotIds = definition.bindingSlotIds;
        string[] memory bindingNames = definition.bindingNames;
        uint32[] memory staticRiPositions = definition.staticRiPositions;
        uint32[] memory staticRiStartPoints = definition.staticRiStartPoints;
        uint32[] memory staticRiTransformShifts = definition.staticRiTransformShifts;
        string memory conditionName = definition.conditionName;
        int32[] memory conditionCheckArgs = definition.conditionArgs;
        if(bytes(conditionName).length == 0 && conditionCheckArgs.length != 0)
            revert ConditionArgumentsMismatch(keccak256(bytes(conditionName)));

        if(compositeDimIds.length != compositeNames.length)
        {
            revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
        }

        if(bindingDimIds.length != bindingSlotIds.length || bindingDimIds.length != bindingNames.length)
        {
            revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
        }

        if(
            staticRiPositions.length != staticRiStartPoints.length ||
            staticRiPositions.length != staticRiTransformShifts.length)
        {
            revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
        }

        uint32 dimensionsCount = uint32(_transformations.length);
        _composites = new IConnector[](dimensionsCount);
        _bindingSlotIds = new uint32[][](dimensionsCount);
        _bindingComposites = new IConnector[][](dimensionsCount);

        for(uint32 i = 0; i < compositeNames.length; ++i)
        {
            uint32 dimId = compositeDimIds[i];
            if(dimId >= dimensionsCount)
            {
                revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
            }

            if(address(_composites[dimId]) != address(0))
            {
                revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
            }

            if(bytes(compositeNames[i]).length == 0)
            {
                revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
            }

            IConnector composite = IConnector(_resolveDependency(IRegistry.EntityKind.Connector, compositeNames[i], definition.dependencies, usedDependencies));
            if(address(composite) == address(0)) revert ConnectorMissing(keccak256(bytes(compositeNames[i])));
            _composites[dimId] = composite;
        }

        _scalars = 0;
        _openSlots = 0;
        for(uint32 dimId = 0; dimId < dimensionsCount; ++dimId)
        {
            IConnector composite = _composites[dimId];
            if(address(composite) == address(0))
            {
                _scalars += 1;
                _openSlots += 1;
                continue;
            }

            _scalars += composite.getScalarsCount();
            _openSlots += composite.getOpenSlotsCount();
        }

        for(uint32 i = 0; i < bindingNames.length; ++i)
        {
            uint32 dimId = bindingDimIds[i];
            if(dimId >= dimensionsCount)
            {
                revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
            }

            IConnector composite = _composites[dimId];
            if(address(composite) == address(0))
            {
                revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
            }

            uint32 slotId = bindingSlotIds[i];
            if(slotId >= composite.getOpenSlotsCount())
            {
                revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
            }

            if(bytes(bindingNames[i]).length == 0)
            {
                revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
            }

            if(address(_findBindingComposite(dimId, slotId)) != address(0))
            {
                revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
            }

            IConnector bindingComposite = IConnector(_resolveDependency(IRegistry.EntityKind.Connector, bindingNames[i], definition.dependencies, usedDependencies));
            if(address(bindingComposite) == address(0)) revert ConnectorMissing(keccak256(bytes(bindingNames[i])));
            _bindingSlotIds[dimId].push(slotId);
            _bindingComposites[dimId].push(bindingComposite);

            _openSlots += bindingComposite.getOpenSlotsCount();
            assert(_openSlots > 0);
            _openSlots -= 1;

            _scalars += bindingComposite.getScalarsCount();
            assert(_scalars > 0);
            _scalars -= 1;
        }

        for(uint32 i = 0; i < staticRiPositions.length; ++i)
        {
            uint32 localPosId = staticRiPositions[i];

            if(_staticRunningInstances[localPosId].present)
            {
                revert ConnectorDimensionsMismatch(keccak256(bytes(_name)));
            }

            _staticRunningInstances[localPosId] = StaticRunningInstance({
                startPoint: staticRiStartPoints[i],
                transformShift: staticRiTransformShifts[i],
                present: true
            });
        }

        if(bytes(conditionName).length != 0)
        {
            _condition = ICondition(_resolveDependency(IRegistry.EntityKind.Condition, conditionName, definition.dependencies, usedDependencies));
            if(address(_condition) == address(0)) revert ConditionMissing(keccak256(bytes(conditionName)));

            if(conditionCheckArgs.length != _condition.getArgsCount())
            {
                revert ConditionArgumentsMismatch(keccak256(bytes(conditionName)));
            }

            _conditionCheckArgs = conditionCheckArgs;
        }


        // Calculating format hash as a set of merged scalar hashes.
        // Duplicate labels do not affect the resulting format hash.
        // Tail-only rule: path prefixes are ignored.
        bytes32[] memory labels = new bytes32[](_scalars);
        uint16[] memory labelIds = new uint16[](_scalars);
        uint256 distinctLabels = 0;

        uint32 scalarHashId = 0;
        bytes32 localScalarHash = keccak256(bytes(_name));
        for(uint32 dimId = 0; dimId < dimensionsCount; ++dimId)
        {
            bytes32 dimPathHash = FormatHashLib.dimPathHash(dimId);
            IConnector composite = _composites[dimId];
            if(address(composite) == address(0))
            {
                // Case 1: local leaf dimension (no composite).
                // Produced label = H(local scalar kind, local tail path).
                bytes32 labelHash = FormatHashLib.scalarPathLabelHash(localScalarHash, dimPathHash);

                distinctLabels = _recordLabel(labelHash, scalarHashId, labels, labelIds, distinctLabels);
                scalarHashId += 1;
                continue;
            }

            uint32 childOpenSlots = composite.getOpenSlotsCount();
            uint32 childScalars = composite.getScalarsCount();
            if(childOpenSlots != childScalars) revert ChildScalarsOpenSlotsMismatch();

            for(uint32 childSlotId = 0; childSlotId < childOpenSlots; ++childSlotId)
            {
                // getScalarHash now returns merged label hash.
                bytes32 childLabelHash = composite.getScalarHash(childSlotId);

                IConnector bindingComposite = _findBindingComposite(dimId, childSlotId);
                if(address(bindingComposite) == address(0))
                {
                    // Case 2: composite slot without binding.
                    // Tail-only rule: parent prefix is ignored, so child label is reused.
                    distinctLabels = _recordLabel(childLabelHash, scalarHashId, labels, labelIds, distinctLabels);
                    scalarHashId += 1;
                    continue;
                }

                // Case 3: composite slot with binding.
                // Replace this child slot by the bound subtree.
                // Tail-only rule: parent and slot prefixes are ignored.
                uint32 bindingScalars = bindingComposite.getScalarsCount();
                uint32 bindingOpenSlots = bindingComposite.getOpenSlotsCount();
                if(bindingScalars != bindingOpenSlots) revert BindingScalarsOpenSlotsMismatch();
                for(uint32 bindingScalarId = 0; bindingScalarId < bindingScalars; ++bindingScalarId)
                {
                    bytes32 bindingLabelHash = bindingComposite.getScalarHash(bindingScalarId);

                    distinctLabels = _recordLabel(bindingLabelHash, scalarHashId, labels, labelIds, distinctLabels);
                    scalarHashId += 1;
                }
            }
        }

        if(scalarHashId != _scalars) revert InvalidScalarHashes();

        bytes32[] memory distinct = new bytes32[](distinctLabels);
        for(uint256 i = 0; i < distinctLabels; ++i)
        {
            distinct[i] = labels[i];
        }
        _scalarLabels = distinct;
        _distinctLabels = uint32(distinctLabels);
        // With every label distinct the index is the identity, so it is not stored.
        if(distinctLabels < _scalars)
        {
            _scalarLabelIds = labelIds;
        }
        _formatHash = FormatHashLib.computeFormatHash(distinct);

        _finalized = true;
    }

    /// @dev Records the label of scalar `scalarId`: `labels` holds each distinct label once in its
    /// first `distinctLabels` entries and `labelIds[scalarId]` points into it. Returns the new count.
    function _recordLabel(
        bytes32 label,
        uint32 scalarId,
        bytes32[] memory labels,
        uint16[] memory labelIds,
        uint256 distinctLabels
    ) private pure returns (uint256)
    {
        uint256 labelId = 0;
        while(labelId < distinctLabels && labels[labelId] != label)
        {
            ++labelId;
        }
        if(labelId == distinctLabels)
        {
            if(distinctLabels > type(uint16).max) revert InvalidScalarHashes();
            labels[distinctLabels] = label;
            ++distinctLabels;
        }
        labelIds[scalarId] = uint16(labelId);
        return distinctLabels;
    }

    function getScalarsCount() external view returns (uint32)
    {
        return _scalars;
    }

    // Returns merged scalar label hash H(scalar-kind-hash, tail-path-hash).
    function getScalarHash(uint32 scalarId) external view returns (bytes32)
    {
        uint32 scalars = _scalars;
        if(scalarId >= scalars) revert ScalarIdOutOfRange();
        return _scalarLabels[_distinctLabels == scalars ? scalarId : _scalarLabelIds[scalarId]];
    }

    function getFormatHash() external view returns (bytes32)
    {
        return _formatHash;
    }

    function getOpenSlotsCount() external view returns (uint32)
    {
        return _openSlots;
    }

    function getDimensionsCount() external view returns (uint32)
    {
        return uint32(_transformations.length);
    }

    function transform(uint32 dimId, uint32 txId, uint32 x) external view returns (uint32)
    {
        if(dimId >= _transformations.length) revert InvalidDimensionId();
        if(_transformations[dimId].length == 0)
        {
            return x;
        }

        txId %= uint32(_transformations[dimId].length);
        return _transformations[dimId][txId].run(x, _transformationArgs[dimId][txId]);
    }

    /// @dev Batched contiguous evaluation.
    ///
    /// For a dimension with a single transformation (the common case)
    /// we forward the entire range to that transformation's `runRange`
    /// in one CALL, letting the transformation contract execute the
    /// per-step loop internally.
    ///
    /// For a dimension whose transformation list cycles per step
    /// (txId = opId % len), each step must dispatch to a different
    /// transformation. We still cannot use a single `runRange` CALL,
    /// but we hoist transformation and argument reads out of the loop so
    /// each iteration pays only one warm external CALL.
    function transformRange(uint32 dimId, uint32 startOp, uint32 startX, uint32 count)
        external view returns (uint32[] memory)
    {
        if(dimId >= _transformations.length) revert InvalidDimensionId();

        uint32[] memory space = new uint32[](count);
        if(count == 0)
        {
            return space;
        }

        uint32 dimLength = uint32(_transformations[dimId].length);

        if(dimLength == 0)
        {
            for(uint32 i = 0; i < count; ++i)
            {
                space[i] = startX;
            }
            return space;
        }

        if(dimLength == 1)
        {
            ITransformation transformation = _transformations[dimId][0];
            uint32[] memory args = _transformationArgs[dimId][0];
            return transformation.runRange(startX, startOp, count, args);
        }

        // Multi-transformation cycle: resolve once, then iterate.
        (ITransformation[] memory txs, uint32[][] memory argsList) =
            _cacheDimensionTransformations(dimId, dimLength);

        uint32 x = startX;
        space[0] = x;
        for(uint32 i = 1; i < count; ++i)
        {
            uint32 txId = (startOp + i - 1) % dimLength;
            x = txs[txId].run(x, argsList[txId]);
            space[i] = x;
        }
        return space;
    }

    /// @dev Batched sparse evaluation. Output length equals
    /// opOffsets.length; we never materialize a space[0..max(offset)+1]
    /// at the runner level. Like `transformRange`, this honors per-step
    /// transformation cycling for dimensions with len > 1.
    function transformAt(uint32 dimId, uint32 startOp, uint32 startX, uint32[] calldata opOffsets)
        external view returns (uint32[] memory)
    {
        if(dimId >= _transformations.length) revert InvalidDimensionId();

        uint32 length = uint32(opOffsets.length);
        uint32[] memory out = new uint32[](length);
        if(length == 0)
        {
            return out;
        }

        uint32 dimLength = uint32(_transformations[dimId].length);

        if(dimLength == 0)
        {
            for(uint32 i = 0; i < length; ++i)
            {
                out[i] = startX;
            }
            return out;
        }

        if(dimLength == 1)
        {
            ITransformation transformation = _transformations[dimId][0];
            uint32[] memory args = _transformationArgs[dimId][0];
            return transformation.runAt(startX, startOp, opOffsets, args);
        }

        // Multi-transformation cycle: iterate up to max offset, dispatch
        // per step, and emit at the requested offsets. opOffsets MUST be
        // sorted in non-decreasing order (Runner guarantees this on the
        // sorted path).
        (ITransformation[] memory txs, uint32[][] memory argsList) =
            _cacheDimensionTransformations(dimId, dimLength);

        uint32 maxOffset = opOffsets[length - 1];
        uint32 x = startX;
        uint32 nextOutIndex = 0;
        while(nextOutIndex < length && opOffsets[nextOutIndex] == 0)
        {
            out[nextOutIndex] = x;
            ++nextOutIndex;
        }
        for(uint32 step = 1; step <= maxOffset && nextOutIndex < length; ++step)
        {
            uint32 txId = (startOp + step - 1) % dimLength;
            x = txs[txId].run(x, argsList[txId]);
            while(nextOutIndex < length && opOffsets[nextOutIndex] == step)
            {
                out[nextOutIndex] = x;
                ++nextOutIndex;
            }
        }
        return out;
    }

    function _cacheDimensionTransformations(uint32 dimId, uint32 dimLength)
        private view returns (ITransformation[] memory txs, uint32[][] memory argsList)
    {
        txs = new ITransformation[](dimLength);
        argsList = new uint32[][](dimLength);
        for(uint32 t = 0; t < dimLength; ++t)
        {
            txs[t] = _transformations[dimId][t];
            argsList[t] = _transformationArgs[dimId][t];
        }
    }

    function getCompositesCount() external view returns (uint32)
    {
        return uint32(_composites.length);
    }

    function getComposite(uint32 dimId) external view returns (IConnector)
    {
        if(dimId >= _composites.length) revert InvalidDimensionId();
        return _composites[dimId];
    }

    function getBindingComposite(uint32 dimId, uint32 slotId) external view returns (IConnector)
    {
        if(dimId >= _bindingSlotIds.length) revert InvalidDimensionId();
        return _findBindingComposite(dimId, slotId);
    }

    function getStaticRunningInstance(uint32 localPosId) external view returns (bool hasValue, uint32 startPoint, uint32 transformShift)
    {
        StaticRunningInstance memory runningInstance = _staticRunningInstances[localPosId];
        return (runningInstance.present, runningInstance.startPoint, runningInstance.transformShift);
    }

    function getCondition() external view returns (ICondition)
    {
        return _condition;
    }

    function getConditionArgs() external view returns (int32[] memory)
    {
        return _conditionCheckArgs;
    }

    function checkCondition() external view override returns(bool)
    {
        if(address(_condition) == address(0))
        {
            return true;
        }

        return _condition.check(_conditionCheckArgs);
    }
}
