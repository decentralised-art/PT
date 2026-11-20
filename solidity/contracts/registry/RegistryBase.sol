// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;
import "./IRegistry.sol";
import "../error/Error.sol";
import "../entity/PTEntity.sol";
import "../ownable/OwnableBase.sol";
import "../connector/ConnectorInstance.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract RegistryBase is IRegistry, OwnableBase, ReentrancyGuard {
    bytes32 private constant _PROTOCOL_ID = keccak256("decentralised.art.pt");
    uint64 private constant _PROTOCOL_VERSION = 3;
    address private immutable _connectorImplementation = address(new ConnectorBase());
    struct Entry { address entity; address owner; }
    mapping(bytes32 => Entry) private _entries;
    bool private _publishingOpen;
    function initialize() external initializer { __OwnableBase_init(msg.sender); }
    function protocolId() external pure returns(bytes32) { return _PROTOCOL_ID; }
    function protocolVersion() external pure returns(uint64) { return _PROTOCOL_VERSION; }
    function connectorImplementation() external view returns(address) { return _connectorImplementation; }
    function publishingOpen() external view returns(bool) { return _publishingOpen; }
    function _key(EntityKind kind, string calldata name) private pure returns(bytes32) {
        return keccak256(abi.encode(kind,keccak256(bytes(name))));
    }
    function resolve(EntityKind kind, string calldata name) external view returns(address) { return _entries[_key(kind,name)].entity; }
    function ownerOf(EntityKind kind, string calldata name) external view returns(address) { return _entries[_key(kind,name)].owner; }

    /// @dev A connector of this protocol version identifies its execution by its definition
    /// and implementation. Every other entity, a connector reporting another protocol
    /// version included, is identified by its runtime code.
    function executionHash(EntityKind kind, string calldata name) external view returns(bytes32) {
        address entity = _entries[_key(kind,name)].entity;
        if(entity == address(0)) return bytes32(0);
        if(kind == EntityKind.Connector && IPTEntity(entity).ptVersion() == _PROTOCOL_VERSION)
            return IConnector(entity).executionHash();
        return entity.codehash;
    }

    function _revertRegistered(EntityKind kind, string calldata name) private pure {
        bytes32 nameHash = keccak256(bytes(name));
        if(kind == EntityKind.Connector) revert ConnectorAlreadyRegistered(nameHash);
        if(kind == EntityKind.Transformation) revert TransformationAlreadyRegistered(nameHash);
        revert ConditionAlreadyRegistered(nameHash);
    }

    /// @dev Deploys the entity with CREATE2 and proves that the deployed runtime carries the
    /// published identity. Nothing here trusts the constructor: every check runs after
    /// CREATE2 returns, when the runtime code exists and the getters are callable.
    function _deployEntity(
        bytes calldata creationCode,
        Publication calldata publication
    ) private returns (address entityAddr)
    {
        if(creationCode.length == 0) revert EmptyCreationCode();
        if(publication.kind == EntityKind.Connector) _validateConnectorCreationCode(creationCode);

        bytes32 salt = keccak256(abi.encode(
            address(this),
            uint8(publication.kind),
            keccak256(bytes(publication.name)),
            msg.sender,
            publication.contentHash,
            publication.salt));

        bytes memory code = creationCode;
        // Reads only the bytes Solidity allocated for `code`, which lets the via-IR
        // pipeline move stack variables to memory where the ABI encoder needs it.
        assembly ("memory-safe") {
            entityAddr := create2(0, add(code, 0x20), mload(code), salt)
        }

        if(entityAddr == address(0)) revert EntityDeploymentFailed();
        if(entityAddr.code.length == 0) revert EmptyRuntimeCode();

        IPTEntity entity = IPTEntity(entityAddr);
        if(entity.ptKind() != uint8(publication.kind)) revert EntityKindMismatch();
        if(entity.ptVersion() != _PROTOCOL_VERSION) revert EntityProtocolVersionMismatch();
        if(keccak256(bytes(entity.getName())) != keccak256(bytes(publication.name))) revert EntityNameMismatch();
        if(entity.contentHash() != publication.contentHash) revert EntityContentHashMismatch();
        if(entity.metadataHash() != publication.metadataHash) revert EntityMetadataHashMismatch();
    }

    function _validateConnectorCreationCode(bytes calldata creationCode) private view
    {
        bytes memory prefix = type(ConnectorInstance).creationCode;
        if(creationCode.length < prefix.length || keccak256(creationCode[:prefix.length]) != keccak256(prefix))
            revert ConnectorCreationCodeMismatch();
        (address registryAddr, bytes32 content, bytes32 metadata, ConnectorDefinition memory definition) =
            abi.decode(creationCode[prefix.length:], (address, bytes32, bytes32, ConnectorDefinition));
        if(registryAddr != address(this)) revert ConnectorRegistryMismatch();
        if(keccak256(creationCode[prefix.length:]) != keccak256(abi.encode(registryAddr, content, metadata, definition)))
            revert ConnectorDefinitionMismatch();
    }

    /// @notice Deploys `creationCode` with CREATE2 and registers it under the publication's
    /// kind and name, owned by the sender. The entity address is
    /// CREATE2(this, keccak256(abi.encode(this, kind, keccak256(name), sender, contentHash, salt)), keccak256(creationCode)).
    function publish(bytes calldata creationCode, Publication calldata publication)
        external nonReentrant returns(address entityAddr) {
        if(!_publishingOpen) revert PublishingClosed();
        bytes32 key = _key(publication.kind,publication.name);
        if(_entries[key].entity != address(0)) _revertRegistered(publication.kind,publication.name);
        if(bytes(publication.name).length == 0) revert EmptyEntityName();
        if(publication.contentHash == bytes32(0)) revert ZeroContentHash();
        if(publication.metadataHash == bytes32(0)) revert ZeroMetadataHash();
        entityAddr = _deployEntity(creationCode,publication);
        if(publication.kind == EntityKind.Connector) {
            IConnector connector = IConnector(entityAddr);
            if(connector.registry() != address(this)) revert ConnectorRegistryMismatch();
            uint32 scalars = connector.getScalarsCount();
            if(scalars == 0) revert ConnectorHasNoScalars();
            if(scalars != connector.getOpenSlotsCount()) revert ConnectorScalarsOpenSlotsMismatch();
            connector.getScalarHash(0);
        }
        _entries[key] = Entry(entityAddr,msg.sender);
        emit EntityPublished(msg.sender,publication.kind,publication.name,entityAddr,
            publication.contentHash,publication.metadataHash,entityAddr.codehash,publication.salt);
    }

    /// @notice Registers entities deployed outside this registry, each under a name that is
    /// still free. Each entity must report the kind and name it is registered under.
    function importEntities(ImportedEntity[] calldata entities) external isOwner {
        for(uint256 i = 0; i < entities.length; ++i) {
            ImportedEntity calldata imported = entities[i];
            if(imported.owner == address(0)) revert ZeroOwner();
            bytes32 key = _key(imported.kind,imported.name);
            if(_entries[key].entity != address(0)) _revertRegistered(imported.kind,imported.name);
            IPTEntity entity = IPTEntity(imported.entity);
            if(entity.ptKind() != uint8(imported.kind)) revert EntityKindMismatch();
            if(keccak256(bytes(entity.getName())) != keccak256(bytes(imported.name))) revert EntityNameMismatch();
            _entries[key] = Entry(imported.entity,imported.owner);
            emit EntityImported(imported.kind,imported.name,imported.entity,imported.owner,imported.origin);
        }
    }

    /// @notice Opens publish. One-way: names registered by importEntities before it cannot
    /// be taken by a publication racing the import.
    function openPublishing() external isOwner { _publishingOpen = true; }

    function clear(EntityKind kind, string calldata name) external {
        bytes32 key = _key(kind,name);
        Entry memory entry = _entries[key];
        if(entry.entity == address(0)) revert EntityMissing();
        if(msg.sender != entry.owner) revert NotEntityOwner();
        delete _entries[key];
        emit EntityCleared(kind,name,entry.entity,msg.sender,entry.owner);
    }
    function changeEntityOwner(EntityKind kind, string calldata name, address newOwner) external {
        if(newOwner == address(0)) revert ZeroOwner();
        Entry storage entry = _entries[_key(kind,name)];
        if(entry.entity == address(0)) revert EntityMissing();
        if(msg.sender != entry.owner) revert NotEntityOwner();
        address oldOwner = entry.owner;
        entry.owner = newOwner;
        emit EntityOwnerChanged(kind,name,entry.entity,oldOwner,newOwner);
    }
}
