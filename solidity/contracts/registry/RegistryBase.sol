// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;
import "./IRegistry.sol";
import "../error/Error.sol";
import "../entity/PTEntity.sol";
import "../ownable/OwnableBase.sol";
import "../connector/ConnectorBase.sol";
import "@openzeppelin/contracts/proxy/Clones.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract RegistryBase is IRegistry, OwnableBase, ReentrancyGuard {
    address private immutable _connectorImplementation = address(new ConnectorBase());
    /// A connector carries its author in its code, so its entry leaves `author` zero.
    struct Entry { address entity; address author; }
    // Internal, with _key, so a derived registry can manage entries.
    mapping(bytes32 => Entry) internal _entries;
    function protocolId() external pure returns(bytes32) { return PT_PROTOCOL_ID; }
    function protocolVersion() external pure returns(uint64) { return PT_ENTITY_VERSION; }
    function connectorImplementation() external view returns(address) { return _connectorImplementation; }
    /// @dev The entry key, which is also the CREATE2 salt of the entity published under it.
    function _key(EntityKind kind, string calldata name) internal pure returns(bytes32) {
        return keccak256(abi.encode(kind,keccak256(bytes(name))));
    }
    function resolve(EntityKind kind, string calldata name) external view returns(address) { return _entries[_key(kind,name)].entity; }

    /// @dev An unregistered connector name reads the empty code of the zero address, so its author is zero.
    function authorOf(EntityKind kind, string calldata name) external view returns(address) {
        Entry memory entry = _entries[_key(kind,name)];
        return kind == EntityKind.Connector ? ConnectorLayout.author(entry.entity) : entry.author;
    }

    function _revertRegistered(EntityKind kind, string calldata name) private pure {
        bytes32 nameHash = keccak256(bytes(name));
        if(kind == EntityKind.Connector) revert ConnectorAlreadyRegistered(nameHash);
        if(kind == EntityKind.Transformation) revert TransformationAlreadyRegistered(nameHash);
        revert ConditionAlreadyRegistered(nameHash);
    }

    /// @dev Deploys the entity with CREATE2 and proves that the deployed runtime carries the
    /// published identity. Nothing here trusts the constructor: the check runs after CREATE2
    /// returns, when the runtime code exists and `identity` is callable.
    function _deployEntity(
        bytes calldata creationCode,
        Publication calldata publication,
        bytes32 salt
    ) private returns (address entityAddr)
    {
        if(creationCode.length == 0) revert EmptyCreationCode();

        bytes memory code = creationCode;
        // Reads only the bytes Solidity allocated for `code`, which lets the via-IR
        // pipeline move stack variables to memory where the ABI encoder needs it.
        assembly ("memory-safe") {
            entityAddr := create2(0, add(code, 0x20), mload(code), salt)
        }

        if(entityAddr == address(0)) revert EntityDeploymentFailed();
        if(entityAddr.code.length == 0) revert EmptyRuntimeCode();

        (uint8 kind, uint64 version, string memory name, bytes32 content) = IPTEntity(entityAddr).identity();
        if(kind != uint8(publication.kind)) revert EntityKindMismatch();
        if(version != PT_ENTITY_VERSION) revert EntityProtocolVersionMismatch();
        if(keccak256(bytes(name)) != keccak256(bytes(publication.name))) revert EntityNameMismatch();
        if(content != publication.contentHash) revert EntityContentHashMismatch();
    }

    function _checkPublication(Publication calldata publication) private view returns(bytes32 key) {
        key = _key(publication.kind,publication.name);
        if(_entries[key].entity != address(0)) _revertRegistered(publication.kind,publication.name);
        if(bytes(publication.name).length == 0) revert EmptyEntityName();
        if(publication.contentHash == bytes32(0)) revert ZeroContentHash();
    }

    /// @notice Deploys a transformation or condition from `creationCode` with CREATE2 and registers
    /// it under the publication's kind and name, authored by the sender. The entity address is
    /// CREATE2(this, keccak256(abi.encode(kind, keccak256(name))), keccak256(creationCode)).
    function publish(bytes calldata creationCode, Publication calldata publication)
        external nonReentrant returns(address entityAddr) {
        if(publication.kind == EntityKind.Connector) revert EntityKindMismatch();
        bytes32 key = _checkPublication(publication);
        entityAddr = _deployEntity(creationCode,publication,key);
        _entries[key] = Entry(entityAddr,msg.sender);
        emit EntityPublished(msg.sender,publication.kind,publication.name,entityAddr,publication.contentHash);
    }

    /// @notice Publishes a connector authored by the sender: an EIP-1167 clone of the connector
    /// implementation whose code ends with the args the implementation's `build` returns for
    /// `definition` (see ConnectorBase). Dependency i of the definition must be the entity registered
    /// under `dependencyNames[i]`. The salt is the one `publish` uses. Like `publish` it is
    /// nonReentrant, so the constructor of an entity `publish` deploys cannot publish a connector.
    function publishConnector(Publication calldata publication, bytes calldata definition, string[] calldata dependencyNames)
        external nonReentrant returns(address entityAddr) {
        if(publication.kind != EntityKind.Connector) revert EntityKindMismatch();
        bytes32 key = _checkPublication(publication);
        bytes memory args = ConnectorBase(_connectorImplementation).build(address(this),msg.sender,
            publication.name,publication.contentHash,definition,dependencyNames);
        entityAddr = Clones.cloneDeterministicWithImmutableArgs(_connectorImplementation,args,key);
        _entries[key].entity = entityAddr;
        emit EntityPublished(msg.sender,publication.kind,publication.name,entityAddr,publication.contentHash);
    }
}
