// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

import "./ConnectorBase.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

interface IConnectorFactory {
    function connectorImplementation() external view returns (address);
}

/// A connector's implementation is pinned at publication and has no upgrade entry point.
contract ConnectorInstance is ERC1967Proxy {
    constructor(
        address registryAddr,
        bytes32 contentHash_,
        bytes32 metadataHash_,
        ConnectorDefinition memory definition
    ) ERC1967Proxy(
        IConnectorFactory(registryAddr).connectorImplementation(),
        abi.encodeCall(ConnectorBase.initialize, (registryAddr, contentHash_, metadataHash_, definition))
    ) {
        if(msg.sender != registryAddr) revert ConnectorRegistryMismatch();
    }
}
