// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

struct ConnectorOperation {
    string name;
    uint32[] args;
}

struct ConnectorDependency {
    uint8 kind;
    string name;
    bytes32 contentHash;
    bytes32 executionHash;
}

struct ConnectorDefinition {
    string name;
    ConnectorOperation[][] transformations;
    uint32[] compositeDimIds;
    string[] compositeNames;
    uint32[] bindingDimIds;
    uint32[] bindingSlotIds;
    string[] bindingNames;
    uint32[] staticRiPositions;
    uint32[] staticRiStartPoints;
    uint32[] staticRiTransformShifts;
    string conditionName;
    int32[] conditionArgs;
    ConnectorDependency[] dependencies;
}
