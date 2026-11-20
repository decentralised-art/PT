// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

error TransformationAlreadyRegistered(bytes32 name);
error TransformationArgumentsMismatch(bytes32 name);
error TransformationMissing(bytes32 name);

error ConditionAlreadyRegistered(bytes32 name);
error ConditionArgumentsMismatch(bytes32 name);
error ConditionMissing(bytes32 name);

error ConnectorAlreadyRegistered(bytes32 name);
error ConnectorMissing(bytes32 name);
error ConnectorDimensionsMismatch(bytes32 name);

error ConditionNotMet(bytes32 name);
error RunningInstanceDuplicate(uint32 position);
error RunningInstanceNotSorted(uint32 previousPosition, uint32 position);
error RunningInstanceStaticOverride(uint32 position);

error EmptyEntityName();
error ZeroContentHash();
error ZeroMetadataHash();
error EmptyCreationCode();
error EntityDeploymentFailed();
error EmptyRuntimeCode();
error EntityKindMismatch();
error EntityProtocolVersionMismatch();
error EntityNameMismatch();
error EntityContentHashMismatch();
error EntityMetadataHashMismatch();
error NotEntityOwner();
error ConnectorRegistryMismatch();
error ConnectorHasNoScalars();
error ConnectorScalarsOpenSlotsMismatch();
error ZeroOwner();
error EntityMissing();
error PublishingClosed();
error NotOwner();

error ZeroRegistry();
error ZeroDimensions();
error ConnectorAlreadyFinalized();
error ConnectorCreationCodeMismatch();
error ConnectorDefinitionMismatch();
error ConnectorDependencyMismatch();
error InvalidDimensions();
error ChildScalarsOpenSlotsMismatch();
error BindingScalarsOpenSlotsMismatch();
error InvalidScalarHashes();
error ScalarIdOutOfRange();
error InvalidDimensionId();
error ArgumentCountMismatch();
error InvalidParticlesCount();
error RunnerConnectorMissing();
