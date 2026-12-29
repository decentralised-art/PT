// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;
import "../transformation/ITransformation.sol";
import "../condition/ICondition.sol";
import "../connector/IConnector.sol";
interface IRegistry {
    enum EntityKind { Connector, Transformation, Condition }
    /// @notice What the sender publishes. The sender becomes the author. A name is published once:
    /// its entity and author never change.
    struct Publication {
        EntityKind kind;
        string name;
        bytes32 contentHash;
    }
    event EntityPublished(address indexed author,EntityKind kind,string name,address entity,bytes32 contentHash);
    function protocolId() external pure returns(bytes32);
    function protocolVersion() external pure returns(uint64);
    function connectorImplementation() external view returns(address);
    function publish(bytes calldata creationCode,Publication calldata publication) external returns(address);
    function publishConnector(Publication calldata publication,bytes calldata definition,string[] calldata dependencyNames) external returns(address);
    function resolve(EntityKind kind,string calldata name) external view returns(address);
    function authorOf(EntityKind kind,string calldata name) external view returns(address);
}
