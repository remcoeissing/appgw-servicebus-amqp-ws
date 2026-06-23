@description('Azure region for all resources')
param location string

@description('Project name used as prefix for resource names')
param projectName string

@description('Resource ID of the Application Gateway subnet')
param appGatewaySubnetId string

@description('FQDN of the Service Bus namespace (e.g. myns.servicebus.windows.net)')
param serviceBusFqdn string

@description('Base64-encoded PFX certificate for TLS termination')
@secure()
param sslCertificateData string

@description('Password for the PFX certificate')
@secure()
param sslCertificatePassword string

var appGatewayName = '${projectName}-appgw-remco'
var publicIpName = '${projectName}-appgw-pip'

// ──────────────────────────────────────────────
// Public IP
// ──────────────────────────────────────────────
resource publicIp 'Microsoft.Network/publicIPAddresses@2024-01-01' = {
  name: publicIpName
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
    dnsSettings: {
      domainNameLabel: '${projectName}-appgw-remco'
    }
  }
}

// ──────────────────────────────────────────────
// Application Gateway
// ──────────────────────────────────────────────
resource appGateway 'Microsoft.Network/applicationGateways@2024-01-01' = {
  name: appGatewayName
  location: location
  properties: {
    sku: {
      name: 'Standard_v2'
      tier: 'Standard_v2'
    }
    autoscaleConfiguration: {
      minCapacity: 1
      maxCapacity: 2
    }

    // ── Gateway IP Configuration ──
    gatewayIPConfigurations: [
      {
        name: 'appgw-ip-config'
        properties: {
          subnet: {
            id: appGatewaySubnetId
          }
        }
      }
    ]

    // ── Frontend IP ──
    frontendIPConfigurations: [
      {
        name: 'appgw-frontend-ip'
        properties: {
          publicIPAddress: {
            id: publicIp.id
          }
        }
      }
    ]

    // ── Frontend Ports ──
    frontendPorts: [
      {
        name: 'port-443'
        properties: {
          port: 443
        }
      }
      {
        name: 'port-5671'
        properties: {
          port: 5671
        }
      }
    ]

    // ── SSL Certificates ──
    sslCertificates: [
      {
        name: 'appgw-ssl-cert'
        properties: {
          data: sslCertificateData
          password: sslCertificatePassword
        }
      }
    ]

    // ── Trusted Root Certificates ──
    // Service Bus uses Microsoft-trusted certs, so we use well-known CA roots.
    // For backend HTTPS, pickHostNameFromBackendAddress handles SNI.

    // ══════════════════════════════════════════
    // LAYER 7: AMQP-over-WebSockets (port 443)
    // ══════════════════════════════════════════

    // ── Backend Address Pools ──
    backendAddressPools: [
      {
        name: 'servicebus-backend-l7'
        properties: {
          backendAddresses: [
            {
              fqdn: serviceBusFqdn
            }
          ]
        }
      }
      {
        name: 'servicebus-backend-l4'
        properties: {
          backendAddresses: [
            {
              fqdn: serviceBusFqdn
            }
          ]
        }
      }
    ]

    // ── Backend HTTP Settings (L7) ──
    backendHttpSettingsCollection: [
      {
        name: 'servicebus-https-settings'
        properties: {
          port: 443
          protocol: 'Https'
          cookieBasedAffinity: 'Disabled'
          requestTimeout: 30
          pickHostNameFromBackendAddress: true
        }
      }
    ]

    // ── Health Probes ──
    probes: [
      {
        name: 'servicebus-health-probe'
        properties: {
          protocol: 'Https'
          host: serviceBusFqdn
          path: '/$namespaceinfo'
          interval: 30
          timeout: 30
          unhealthyThreshold: 3
          pickHostNameFromBackendHttpSettings: false
          match: {
            statusCodes: [
              '200-399'
            ]
          }
        }
      }
    ]

    // ── HTTP Listeners (L7) ──
    httpListeners: [
      {
        name: 'https-listener-443'
        properties: {
          frontendIPConfiguration: {
            id: resourceId('Microsoft.Network/applicationGateways/frontendIPConfigurations', appGatewayName, 'appgw-frontend-ip')
          }
          frontendPort: {
            id: resourceId('Microsoft.Network/applicationGateways/frontendPorts', appGatewayName, 'port-443')
          }
          protocol: 'Https'
          sslCertificate: {
            id: resourceId('Microsoft.Network/applicationGateways/sslCertificates', appGatewayName, 'appgw-ssl-cert')
          }
        }
      }
    ]

    // ── Request Routing Rules (L7) ──
    requestRoutingRules: [
      {
        name: 'websocket-routing-rule'
        properties: {
          priority: 100
          ruleType: 'Basic'
          httpListener: {
            id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGatewayName, 'https-listener-443')
          }
          backendAddressPool: {
            id: resourceId('Microsoft.Network/applicationGateways/backendAddressPools', appGatewayName, 'servicebus-backend-l7')
          }
          backendHttpSettings: {
            id: resourceId('Microsoft.Network/applicationGateways/backendHttpSettingsCollection', appGatewayName, 'servicebus-https-settings')
          }
        }
      }
    ]

    // ══════════════════════════════════════════
    // LAYER 4: Native AMQP (port 5671) via TCP/TLS proxy
    // ══════════════════════════════════════════

    listeners: [
      {
        name: 'tls-listener-5671'
        properties: {
          frontendIPConfiguration: {
            id: resourceId('Microsoft.Network/applicationGateways/frontendIPConfigurations', appGatewayName, 'appgw-frontend-ip')
          }
          frontendPort: {
            id: resourceId('Microsoft.Network/applicationGateways/frontendPorts', appGatewayName, 'port-5671')
          }
          protocol: 'Tls'
          sslCertificate: {
            id: resourceId('Microsoft.Network/applicationGateways/sslCertificates', appGatewayName, 'appgw-ssl-cert')
          }
        }
      }
    ]

    backendSettingsCollection: [
      {
        name: 'servicebus-tls-settings'
        properties: {
          port: 5671
          protocol: 'Tls'
          timeout: 30
          hostName: serviceBusFqdn
        }
      }
    ]

    routingRules: [
      {
        name: 'amqp-routing-rule'
        properties: {
          priority: 200
          ruleType: 'Basic'
          listener: {
            id: resourceId('Microsoft.Network/applicationGateways/listeners', appGatewayName, 'tls-listener-5671')
          }
          backendAddressPool: {
            id: resourceId('Microsoft.Network/applicationGateways/backendAddressPools', appGatewayName, 'servicebus-backend-l4')
          }
          backendSettings: {
            id: resourceId('Microsoft.Network/applicationGateways/backendSettingsCollection', appGatewayName, 'servicebus-tls-settings')
          }
        }
      }
    ]
  }
}

@description('Public IP address of the Application Gateway')
output publicIpAddress string = publicIp.properties.ipAddress

@description('FQDN of the Application Gateway public IP')
output publicFqdn string = publicIp.properties.dnsSettings.fqdn

@description('Application Gateway resource ID')
output appGatewayId string = appGateway.id
