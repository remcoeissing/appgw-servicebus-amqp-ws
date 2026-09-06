@description('Azure region for all resources')
param location string = resourceGroup().location

@description('Unique project name used as prefix for all resources')
param projectName string

@secure()
@description('Base64-encoded PFX certificate')
param sslCertificateData string

@secure()
@description('PFX certificate password')
param sslCertificatePassword string

@description('Service Bus queue name')
param queueName string = 'demo-queue'

// ── Modules ─────────────────────────────────────────────────────────────────

@description('Virtual network with subnets for App Gateway and private endpoints')
module vnet './modules/vnet.bicep' = {
  name: 'vnet'
  params: {
    location: location
    projectName: projectName
  }
}

@description('Service Bus namespace with private endpoint and queue')
module servicebus './modules/servicebus.bicep' = {
  name: 'servicebus'
  params: {
    location: location
    projectName: projectName
    privateEndpointSubnetId: vnet.outputs.privateEndpointSubnetId
    vnetId: vnet.outputs.vnetId
    queueName: queueName
  }
}

@description('Managed identity with Service Bus role assignment')
module identity './modules/identity.bicep' = {
  name: 'identity'
  params: {
    location: location
    projectName: projectName
    serviceBusNamespaceId: servicebus.outputs.namespaceId
  }
}

@description('Application Gateway with SSL termination routing to Service Bus')
module appgateway './modules/appgateway.bicep' = {
  name: 'appgateway'
  params: {
    location: location
    projectName: projectName
    appGatewaySubnetId: vnet.outputs.appGatewaySubnetId
    serviceBusFqdn: servicebus.outputs.namespaceFqdn
    sslCertificateData: sslCertificateData
    sslCertificatePassword: sslCertificatePassword
  }
}

// ── Outputs ─────────────────────────────────────────────────────────────────

@description('Public IP address of the Application Gateway')
output appGatewayPublicIp string = appgateway.outputs.publicIpAddress

@description('FQDN of the Application Gateway')
output appGatewayFqdn string = appgateway.outputs.publicFqdn

@description('Service Bus namespace name')
output serviceBusNamespace string = servicebus.outputs.namespaceName

@description('Service Bus namespace resource ID')
output serviceBusNamespaceId string = servicebus.outputs.namespaceId

@description('Service Bus FQDN')
output serviceBusFqdn string = servicebus.outputs.namespaceFqdn

@description('Service Bus queue name')
output queueName string = servicebus.outputs.queueName

@description('Client ID of the managed identity')
output managedIdentityClientId string = identity.outputs.clientId
