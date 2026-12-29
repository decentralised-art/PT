// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

error TransformationAlreadyRegistered(bytes32 name);
error TransformationArgumentsMismatch(bytes32 name);

error ConditionAlreadyRegistered(bytes32 name);
error ConditionArgumentsMismatch(bytes32 name);

error ConnectorAlreadyRegistered(bytes32 name);
error ConnectorDimensionsMismatch(bytes32 name);

error ConditionNotMet(bytes32 name);
error RunningInstanceDuplicate(uint32 position);
error RunningInstanceNotSorted(uint32 previousPosition, uint32 position);
error RunningInstanceStaticOverride(uint32 position);

error EmptyEntityName();
error ZeroContentHash();
error EmptyCreationCode();
error EntityDeploymentFailed();
error EmptyRuntimeCode();
error EntityKindMismatch();
error EntityProtocolVersionMismatch();
error EntityNameMismatch();
error EntityContentHashMismatch();
error ZeroOwner();
error NotOwner();

error ZeroDimensions();
error ConnectorDependencyMismatch();
error ConnectorDefinitionMalformed();
error ConnectorTooLarge();
error ConnectorTooDeep();
error InvalidScalarHashes();
error ScalarIdOutOfRange();
error ArgumentCountMismatch();
error InvalidParticlesCount();
error ParticleIndexOutOfRange();
error TransformationOutputMismatch();
error RunnerConnectorMissing();
