// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;
import "../transformation/ITransformation.sol";
import "../condition/ICondition.sol";
import "../connector/IConnector.sol";
interface IRegistry {
    enum EntityKind { Connector, Transformation, Condition }
    /// @notice What the sender publishes. The sender becomes the owner. `salt` only makes
    /// the CREATE2 address unique, so a cleared name can be published again with the
    /// same content.
    struct Publication {
        EntityKind kind;
        string name;
        bytes32 contentHash;
        bytes32 metadataHash;
        uint256 salt;
    }
    /// @notice An entity deployed outside this registry, registered under `name`.
    /// `origin` names the contract that deployed it.
    struct ImportedEntity {
        EntityKind kind;
        string name;
        address entity;
        address owner;
        address origin;
    }
    event EntityPublished(address indexed owner,EntityKind kind,string name,address entity,bytes32 contentHash,bytes32 metadataHash,bytes32 runtimeCodeHash,uint256 salt);
    event EntityImported(EntityKind kind,string name,address entity,address owner,address origin);
    event EntityCleared(EntityKind kind,string name,address entity,address caller,address owner);
    event EntityOwnerChanged(EntityKind kind,string name,address entityAddr,address oldOwner,address newOwner);
    function protocolId() external pure returns(bytes32);
    function protocolVersion() external pure returns(uint64);
    function connectorImplementation() external view returns(address);
    function executionHash(EntityKind kind,string calldata name) external view returns(bytes32);
    function publish(bytes calldata creationCode,Publication calldata publication) external returns(address);
    function importEntities(ImportedEntity[] calldata entities) external;
    function openPublishing() external;
    function publishingOpen() external view returns(bool);
    function resolve(EntityKind kind,string calldata name) external view returns(address);
    function ownerOf(EntityKind kind,string calldata name) external view returns(address);
    function clear(EntityKind kind,string calldata name) external;
    function changeEntityOwner(EntityKind kind,string calldata name,address newOwner) external;
}
